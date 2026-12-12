"""验证 aria2 在 DHT 入口暂时无应答、其他节点先到时都能开始查找。"""
from contextlib import contextmanager
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


helper = Path(sys.argv[1]).resolve()
node = b"2:id20:" + b"A" * 20


@contextmanager
def client():
    with tempfile.TemporaryDirectory() as tmp, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as entry:
        entry.bind(("127.0.0.1", 0))
        process = subprocess.Popen([
            helper, "--no-conf", "--no-netrc", "--interface=lo0", "--disable-ipv6",
            "--enable-dht6=false", "--dht-message-timeout=1", f"--dht-file-path={tmp}/dht.dat",
            f"--dht-entry-point=127.0.0.1:{entry.getsockname()[1]}", f"--stop-with-process={os.getpid()}",
            "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
        ], cwd=tmp, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            yield entry
        finally:
            process.terminate()
            try:
                process.wait(timeout=6)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise


def query(sock, name, seconds, required=True):
    deadline = time.monotonic() + seconds
    key = b"1:q" + str(len(name)).encode() + b":" + name + b"1:t4:"
    while time.monotonic() < deadline:
        sock.settimeout(max(.01, deadline - time.monotonic()))
        try:
            packet, address = sock.recvfrom(4096)
        except socket.timeout:
            break
        if key in packet:
            return packet.split(key, 1)[1][:4], address
    if required:
        raise AssertionError(f"未在 {seconds} 秒内收到 {name.decode()}")


def respond(sock, request, fields):
    transaction, address = request
    sock.sendto(b"d1:rd" + fields + b"e1:t4:" + transaction + b"1:y1:re", address)


# 同一个空表进程连续三次收不到应答。第四次应该在超时及退避之后才到。
with client() as entry:
    for _ in range(3):
        query(entry, b"ping", 5)
    start = time.monotonic()
    transaction, address = query(entry, b"ping", 8)
    elapsed = time.monotonic() - start
    assert elapsed >= 2.5, f"入口重试未退避，间隔 {elapsed:.2f}s"
    respond(entry, (transaction, address), node)
    query(entry, b"find_node", 5)
    print(f"入口恢复后开始 find_node，重试间隔 {elapsed:.2f}s")

# 入口仍然静默，但第二个回环节点在此时主动联系客户端。
with client() as entry, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as other:
    other.bind(("127.0.0.1", 0))
    _, address = query(entry, b"ping", 5)
    other.sendto(b"d1:ad" + node + b"e1:q4:ping1:t2:aa1:y1:qe", address)
    query(other, b"find_node", 5)
    print("无需等待入口应答即可向其他节点发起 find_node")

# 回放只返回下一跳、没有发布 token 的入口。只有提供 token 的第二个节点能收到发布。
with client() as entry, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as other:
    other.bind(("127.0.0.1", 0))
    identity = b"B" * 20
    compact = identity + socket.inet_aton("127.0.0.1") + other.getsockname()[1].to_bytes(2, "big")
    respond(entry, query(entry, b"ping", 5), node)
    respond(entry, query(entry, b"find_node", 5), node + b"5:nodes0:")
    respond(entry, query(entry, b"get_peers", 10), node + b"5:nodes26:" + compact)
    respond(other, query(other, b"get_peers", 5), b"2:id20:" + identity + b"5:nodes0:5:token2:ok")
    query(other, b"announce_peer", 5)
    assert query(entry, b"announce_peer", 1, required=False) is None
    print("缺少 token 时只用下一跳，只有提供 token 的节点收到 announce_peer")
