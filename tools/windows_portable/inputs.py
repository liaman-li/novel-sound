"""Read only artifacts from the two recorded builds of this test branch."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import zipfile

REPO = "liaman-li/novel-sound"
ROOT = Path(os.environ["RUNNER_TEMP"])
assert os.environ.get("GITHUB_REPOSITORY") == REPO
assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"


def api(path):
    return subprocess.check_output(["gh", "api", f"repos/{REPO}/actions/{path}"])


def fetch(run_id, commit, name, expected):
    for _ in range(90):
        run = json.loads(api(f"runs/{run_id}"))
        if run["head_sha"] != commit or run["head_branch"] != "verify/windows-portable-abc":
            raise RuntimeError("Unexpected artifact source")
        if run["status"] == "completed":
            if run["conclusion"] != "success":
                raise RuntimeError(f"Build {run_id} did not succeed")
            break
        time.sleep(15)
    else:
        raise RuntimeError("Timed out waiting for signed-off inputs")
    files = json.loads(api(f"runs/{run_id}/artifacts"))["artifacts"]
    item, = [f for f in files if f["name"] == name and not f["expired"]]
    archive = ROOT / (name + ".zip")
    archive.write_bytes(api(f"artifacts/{item['id']}/zip"))
    digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
    if digest != item["digest"]:
        raise RuntimeError("GitHub Actions artifact digest mismatch")
    with zipfile.ZipFile(archive) as bundle:
        if sorted(bundle.namelist()) != sorted(expected):
            raise RuntimeError("Unexpected artifact contents")
        bundle.extractall(ROOT / name)
    print(f"Verified {name} from {commit} ({run_id}): {digest}", flush=True)


kind, = sys.argv[1:]
if kind not in ("kit", "live"):
    raise ValueError("Unexpected mode")
fetch(49759293363, "58a46da3c7e889abaf97edfa544d7fb6b054ea58", "portable-runtime", ["runtime.zip"])
fetch(49761516452, "0d36d574b5064edac056642f3667f7ba78351ae5", "portable-" + kind,
      [f"{kind}-{n}.so" for n in (1, 2, 3)])
