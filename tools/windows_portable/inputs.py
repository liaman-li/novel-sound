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
    for _ in range(60):
        run = json.loads(api(f"runs/{run_id}"))
        if run["head_sha"] != commit or run["head_branch"] != "feat/windows-portable-updater-lab":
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


# The native archive excludes app.so. Both sets of AOT code must come from
# exactly the same reader revision, including the cold-search timeout fix.
runtime = "55b41d7f29da3dc818caccc3231748d728d42650"
reader = "b26d046dd178bd83a73bb0a7d1ad50d286065e4b"
fetch(49539574330, runtime, "portable-runtime", ["runtime.zip"])
if sys.argv[1:] == ["online"]:
    fetch(49542158859, reader,
          "portable-reader-live", ["live-1.so", "live-2.so"])
elif not sys.argv[1:]:
    fetch(49542158977, reader, "portable-payload",
          ["kit-1.so", "kit-2.so", "probe-1.so", "probe-2.so"])
else:
    raise ValueError("Unexpected test mode")
