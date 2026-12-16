"""Drive two signed upgrades with the real launcher and three disposable readers."""
import hashlib
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import time

work = Path(sys.argv[1])
root = work / "release1" / "unpacked"
state = root / "state"
name = "fqapp-windows-portable-v1.0.207.zip"
entry = root / "fqapp.exe"
helper = root / "download.exe"
shutil.copyfile(work / "download.exe", helper)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def slot(path):
    return digest(path / "slot.signed")


class Assets(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path not in ("/" + name, "/" + name + ".signed"):
            self.send_error(404)
            return
        manifest = self.path.endswith(".signed")
        if mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "https://example.invalid/asset")
            self.end_headers()
            return
        data = (release / self.path[1:]).read_bytes()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if mode == "signature" and manifest or mode == "corrupt" and not manifest:
            data = data[:-1] + bytes([data[-1] ^ 1])
        if not manifest and mode == "cut":
            data = data[:20]
        if not manifest and mode == "cancel":
            self.wfile.write(data[:16])
            waiting.set()
            time.sleep(1)
            return
        self.wfile.write(data)


def launch(expected, action=""):
    if action:
        (root / "action").write_text(action)
    subprocess.run([entry], cwd=root, check=True, timeout=18)
    assert (root / "events").read_text().splitlines()[-1] == expected
    assert (state / "active").read_text() == expected[0]
    assert (state / "committed").read_text() == expected[0] + " " + slot(
        root / "versions" / expected[0]
    )


def transfer(target, op, fault=""):
    global release, mode
    mode = fault
    release = work / ("release" + str(target))
    source = "A" if target == 2 else "B"
    archive = release / name
    signed = release / (name + ".signed")
    current = root / "versions" / source
    before = slot(current)
    env = os.environ.copy()
    env.update(
        FQ_PORTABLE_ROOT=str(root),
        FQ_PORTABLE_SLOT=source,
        FQ_PORTABLE_ID=before,
        FQ_TEST_PORT=str(server.server_port),
    )
    args = [helper, op, "preview", str(target - 1) * 40, str(target) * 40,
            "1.0.207", digest(work / f"base{target}.zip"), digest(archive),
            str(archive.stat().st_size), digest(signed)]
    if fault == "moved":
        args[-1] = "0" * 64
    with subprocess.Popen(args, cwd=root, env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as process:
        if fault == "cancel":
            assert waiting.wait(10)
        output = process.communicate("cancel\n" if fault == "cancel" else "", timeout=20)[0]
        code = process.returncode
    assert before == slot(current) and (state / "active").read_text() == source
    assert not (state / "request").exists() and not list(state.glob("transfer-*"))
    if fault:
        assert code == (20 if fault == "cancel" else 21) and "STAGED" not in output, output
        print("PASS protected current slot on", fault)
    else:
        assert code == 0 and output.startswith("AVAILABLE "), output
        assert ("STAGED" in output) == (op == "--stage"), output


waiting = threading.Event()
original = digest(entry)
with ThreadingHTTPServer(("127.0.0.1", 0), Assets) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    launch("A1-")
    transfer(2, "--check")
    for failure in ("signature", "redirect", "cut", "corrupt", "moved", "cancel"):
        transfer(2, "--stage", failure)
        assert not (root / "versions" / "B").exists()
    transfer(2, "--stage")
    launch("B21", "go-1")
    launch("B21")
    transfer(3, "--check")
    transfer(3, "--stage")
    launch("A32", "go-2")
    launch("A32")
    assert digest(entry) == original
    print("PASS A -> B -> new A, same entry, same profile, signed ZIP and HTTP")
    (root / "versions" / "A" / "flutter_windows.dll").unlink()
    launch("B22")
    assert digest(entry) == original and (state / "rollback.txt").exists()
    print("PASS new A missing DLL -> previous B")
    transfer(3, "--stage")
    launch("A32", "go-2")
    assert digest(entry) == original
    print("PASS re-download after recovery")
    server.shutdown()
