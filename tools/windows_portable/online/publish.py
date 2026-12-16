"""Only a fork-specific, immutable, not-latest prerelease. Never replace an asset."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import zipfile

repo = "liaman-li/novel-sound"
tag = "win-online-lab-49772787830"
if (os.environ["GITHUB_REPOSITORY"] != repo or
        os.environ["GITHUB_REF_NAME"] != "verify/windows-online-lab" or
        os.environ["RUNNER_ENVIRONMENT"] != "github-hosted"):
    raise RuntimeError("Unexpected publication context")
root = Path(os.environ["RUNNER_TEMP"]) / "publish"
root.mkdir()
bundle = root / "artifacts.zip"
with bundle.open("xb") as stream:
    subprocess.run(["gh", "api", f"repos/{repo}/actions/artifacts/"
                    + os.environ["SIGNED_ID"] + "/zip"], stdout=stream, check=True)
if hashlib.sha256(bundle.read_bytes()).hexdigest() != os.environ["SIGNED_HASH"]:
    raise RuntimeError("Packaging artifact digest mismatch")
files = ["starter.zip", "proof.json"]
for i in [2, 3]:
    name = f"{i}-fqapp-windows-portable-v1.0.207.zip"
    files.extend([name, name + ".signed"])
with zipfile.ZipFile(bundle) as z:
    if sorted(z.namelist()) != sorted(files):
        raise RuntimeError("Refusing additional assets")
    z.extractall(root)
hashes = {n: "sha256:" + hashlib.sha256((root / n).read_bytes()).hexdigest() for n in files}
notes = """仅供此 fork 的 Windows x64 自动化验收，非官方版本，请勿安装或覆盖日用版。
程序仅在隔离的 GitHub 托管测试环境运行，使用临时测试密钥和合成数据。
验证 1.0.207 的 df3bb0a（213）→ 0712c0e（213）→ 99829af（216），包含在线断点续传、第二次升级中断与回滚后读写。"""
# A rerun can verify an existing release, never move a tag or overwrite uploads.
lookup = ["gh", "api", f"repos/{repo}/releases/tags/{tag}"]
check = subprocess.run(lookup, capture_output=True)
if check.returncode and b"404" in check.stderr + check.stdout:
    subprocess.run(["gh", "release", "create", tag, "-R", repo, "--prerelease",
                    "--latest=false", "--target", os.environ["GITHUB_SHA"],
                    "--title", "Windows 在线升级验收 · 仅限 CI · " + tag,
                    "--notes", notes, *[str(root / n) for n in files]], check=True)
item = json.loads(subprocess.check_output(lookup))
actual = {f["name"]: f["digest"] for f in item["assets"]}
if (actual != hashes or not item["prerelease"] or item["draft"] or item["tag_name"] != tag
        or item["target_commitish"] != os.environ["GITHUB_SHA"]):
    raise RuntimeError("Unexpected release state or published bytes")
print("Verified all six public asset digests", item["html_url"])
