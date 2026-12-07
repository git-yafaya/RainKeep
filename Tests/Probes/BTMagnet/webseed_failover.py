"""用两个同站 HTTP 地址验证真实 aria2 能在首选地址失效后续传。"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

helper = Path(sys.argv[1]).resolve()
piece = b"x" * (256 * 1024)
piece_count = 32
length = len(piece) * piece_count
requests = []


class Mirror(BaseHTTPRequestHandler):
    def do_GET(self):
        # aria2 会打乱 URL 顺序，让第一个实际请求的地址始终返回 404。
        if not requests or self.path == requests[0][0]:
            requests.append((self.path, 404, None))
            self.send_error(404)
            return
        bounds = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        start = int(bounds[1]) if bounds else 0
        end = int(bounds[2]) if bounds and bounds[2] else length - 1
        assert 0 <= start <= end < length
        requests.append((self.path, 206, start))
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {start}-{end}/{length}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        self.wfile.write(b"x" * (end - start + 1))

    def log_message(self, *args):
        pass


def string(value):
    return str(len(value)).encode() + b":" + value


with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Mirror) as server:
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        root = Path(tmp)
        # 首个分片已在磁盘上，后续 HTTP 请求应从缺失分片开始。
        payload = root / "sample.iso"
        payload.write_bytes(piece)
        hashes = string(hashlib.sha1(piece).digest() * piece_count)
        info = b"d6:lengthi" + str(length).encode() + b"e4:name10:sample.iso12:piece lengthi262144e6:pieces" + hashes + b"7:privatei1ee"
        urls = [string(f"http://127.0.0.1:{server.server_port}/{name}".encode()) for name in ("one", "two")]
        torrent = root / "sample.torrent"
        torrent.write_bytes(b"d4:info" + info + b"8:url-listl" + b"".join(urls) + b"ee")
        run = subprocess.run([
            helper, "--no-conf", "--no-netrc", "--no-proxy=127.0.0.1", "--interface=lo0", "--disable-ipv6", "--enable-dht=false",
            "--enable-peer-exchange=false", "--seed-time=0", "--check-integrity=true", "--file-allocation=none",
            "--min-split-size=1M", "--stop=5", f"--stop-with-process={os.getpid()}", torrent,
        ], cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
        assert run.returncode == 0 and any(code == 206 for _, code, _ in requests), requests
        assert all(start >= len(piece) for _, code, start in requests if code == 206), requests
        assert payload.read_bytes() == piece * piece_count
    finally:
        server.shutdown()
        thread.join()
