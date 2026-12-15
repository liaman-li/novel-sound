"""Hosted test runner only. Loopback has no directory listing or write endpoint."""
import http.server
import os
from pathlib import Path
import subprocess
import sys
import threading
import time

root = Path(sys.argv[1]).resolve()
assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
assert root.is_relative_to(Path(os.environ["RUNNER_TEMP"]).resolve())
assert (root / "probe").is_dir()
mode = "ok"


class Feed(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/feed.signed", "/B.zip"):
            self.send_error(404)
            return
        current = mode
        if current == "redirect":
            self.send_response(302)
            self.send_header("Location", "http://invalid.example/other")
            self.end_headers()
            return
        data = (root / "feed" / self.path[1:]).read_bytes()
        if current == "signature" or (current == "corrupt" and self.path == "/B.zip"):
            data = data[:-1] + bytes([data[-1] ^ 1])
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            if self.path == "/B.zip" and current == "cut":
                self.wfile.write(data[:131072])
            elif self.path == "/B.zip" and current == "cancel":
                for i in range(0, len(data), 65536):
                    self.wfile.write(data[i:i+65536])
                    time.sleep(0.02)
            else:
                self.wfile.write(data)
                if current == "ok" and self.path == "/B.zip":
                    (root / "probe/http-success").write_text(str(len(data)), encoding="ascii")
        except (ConnectionError, OSError):
            pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Feed) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(os.environ, FQ_TEST_PORT=str(server.server_port))
    (root / "state").mkdir(exist_ok=True)
    for mode in ("signature", "redirect", "cut", "corrupt", "cancel"):
        with subprocess.Popen([str(root / "fqapp.exe"), "--stage"], cwd=root,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, env=env) as proc:
            if mode == "cancel":
                assert proc.stdout.readline().startswith("AVAILABLE ")
                assert proc.stdout.readline().startswith("PROGRESS ")
                out, _ = proc.communicate("cancel\n", timeout=40)
                assert proc.returncode == 20, (mode, out, proc.returncode)
            else:
                out, _ = proc.communicate(timeout=50)
                assert proc.returncode == 21, (mode, out, proc.returncode)
            assert not (root / "versions/B").exists()
            assert not list((root / "state").glob("transfer-*"))
            print("HTTP", mode, "PASS old slot intact, no activation", flush=True)
    mode = "ok"
    # Keep the same server for the real application's retry/installation.
    (root / "probe/port").write_text(str(server.server_port), encoding="ascii")
    until = time.monotonic() + 300
    while time.monotonic() < until and not (root / "probe/stop").exists():
        time.sleep(0.2)
    server.shutdown()
