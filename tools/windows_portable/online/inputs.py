"""Read only artifacts from the two recorded builds of this test branch."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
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
        if run["head_sha"] != commit or run["head_branch"] != "verify/windows-online-lab":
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
        if sum(item.file_size for item in bundle.infolist()) > 240 * 1024**2:
            raise RuntimeError("Oversize package input")
        bundle.extractall(ROOT / name)
    print(f"Verified {name} from {commit} ({run_id}): {digest}", flush=True)


for stage in [1, 2, 3]:
    fetch(49772087744, "414ad7f63859223a710e0ff966009fde5a5df1a8",
          f"lab-native-{stage}", ["runtime.zip"])
    fetch(49772787830, "cd952a4302de3751767731218c87c812a9658423",
          f"lab-reader-{stage}", ["app.so"])
