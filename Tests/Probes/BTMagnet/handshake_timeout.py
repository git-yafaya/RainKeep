"""回环测试。首个连接不回应，第二个握手成功后延迟供片，验证握手与传输使用不同超时。"""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time


def string(data):
    return str(len(data)).encode() + b":" + data


def send(sock, payload):
    sock.sendall(struct.pack("!I", len(payload)) + payload)


class Tracker(BaseHTTPRequestHandler):
    def do_GET(self):
        peer = socket.inet_aton("127.0.0.1") + struct.pack("!H", listener.getsockname()[1])
        reply = b"d8:intervali120e5:peers" + string(peer) + b"e"
        self.send_response(200)
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def log_message(self, *args):
        pass


def serve():
    listener.settimeout(12)
    first, _ = listener.accept()
    with first:
        first.settimeout(3)
        assert first.recv(128), "没有发起加密握手"
        started = time.monotonic()
        listener.settimeout(28)
        try:
            second, _ = listener.accept()
        except socket.timeout:
            raise AssertionError("加密握手静默 28 秒后仍未尝试普通握手") from None
    with second, second.makefile("rb") as incoming:
        elapsed = time.monotonic() - started
        print(f"普通握手在 {elapsed:.1f} 秒后开始", flush=True)
        second.settimeout(8)
        header = incoming.read(68)
        assert header[:20] == b"\x13BitTorrent protocol" and header[28:48] == hashlib.sha1(info).digest()
        second.sendall(header[:20] + bytes(8) + header[28:48] + b"-RK0001-0123456789ab")
        # 握手成功后，即使超过 20 秒才有分片，也应复用同一个连接。
        time.sleep(22)
        send(second, b"\x05\x80")
        send(second, b"\x01")
        while True:
            size = incoming.read(4)
            assert len(size) == 4, "已完成握手的连接过早断开"
            msg = incoming.read(struct.unpack("!I", size)[0])
            if msg[:1] == b"\x06":
                index, start, count = struct.unpack("!III", msg[1:])
                assert index == start == 0 and count == len(data)
                send(second, b"\x07" + msg[1:9] + data)
                return


helper = Path(sys.argv[1]).resolve()
data = b"rainkeep" * 1024
info = (b"d6:lengthi8192e4:name8:test.bin12:piece lengthi16384e6:pieces20:"
        + hashlib.sha1(data).digest() + b"7:privatei1ee")
with tempfile.TemporaryDirectory() as tmp, socket.socket() as listener, ThreadingHTTPServer(("127.0.0.1", 0), Tracker) as tracker:
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    thread = threading.Thread(target=tracker.serve_forever, daemon=True)
    thread.start()
    root = Path(tmp)
    url = f"http://127.0.0.1:{tracker.server_port}/announce".encode()
    (root / "local.torrent").write_bytes(b"d8:announce" + string(url) + b"4:info" + info + b"e")
    proc = subprocess.Popen([
        helper, "--no-conf", "--no-netrc", "--no-proxy=127.0.0.1", "--interface=lo0", "--disable-ipv6",
        "--enable-dht=false", "--enable-dht6=false", "--enable-peer-exchange=false", "--seed-time=0",
        "--file-allocation=none", f"--stop-with-process={os.getpid()}", "local.torrent",
    ], cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        serve()
        assert proc.wait(timeout=8) == 0
        assert (root / "test.bin").read_bytes() == data
        print("握手后等待 22 秒，仍从原连接收齐并验片通过")
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        tracker.shutdown()
        thread.join()
