"""Apply the lab transport, portable startup and probe to three authentic app trees."""
from pathlib import Path
import shutil
import sys

here = Path(__file__).resolve().parent
lab = here.parents[2] / "lib"
project = Path(sys.argv[1]).resolve()
stage = int(sys.argv[2])
lib = project / "lib"
if lib == lab or stage not in [1, 2, 3]:
    raise ValueError("Use a disposable source checkout")
build = 216 if stage == 3 else 213
if f"version: 1.0.207+{build}" not in (project / 'pubspec.yaml').read_text('utf-8'):
    raise ValueError("Mismatched application")
def read(path):
    return path.read_text(encoding="utf-8")
def write(path, value):
    path.write_text(value, encoding="utf-8", newline="\n")
def patch(value, before, after):
    if value.count(before) != 1:
        raise ValueError("Missing or ambiguous startup anchor " + before)
    return value.replace(before, after)

# Preserve the historical source for every store, page, native binary and API.
for name in ["services/windows_portable_profile.dart","services/windows_portable_update.dart",
             "widgets/windows_portable_update_dialog.dart","pages/about_page.dart"]:
    shutil.copyfile(lab / name, lib / name)
info = "services/app_build_info.dart"
write(lib / info, read(lab / info).replace("1.0.207 (216)", f"1.0.207 ({build})"))
check = "services/windows_update_check.dart"
src = read(lab / check).replace("import 'package:path/path.dart' as p;\n", "")
start = src.index("      final root = Platform.environment['FQ_PORTABLE_ROOT']")
end = src.index("      final build = lines[2]", start)
src = src[:start] + """      final raw = await _manifest(next, archive);
      final lines = utf8.decode(raw).split('\\n');
      const source = AppBuildInfo.revision;
      const target = String.fromEnvironment('FQ_NEXT_SOURCE');
""" + src[end:]
src = src.replace("liaman-li/novel-sound trial'", "liaman-li/novel-sound online'")
write(lib / check, src.replace("  Future<WindowsUpdatePlan> checkPortable()",
                              read(here / "check.inc") + "\n  Future<WindowsUpdatePlan> checkPortable()"))
shutil.copyfile(here / "profile.inc", lib / "online_profile_probe.dart")
shutil.copyfile(here / "drive.inc", lib / "online_trial.dart")
core = lib / "services/core_library_manager.dart"
write(core, patch(read(core), "Future<bool> restartNow() async {",
      "Future<bool> restartNow() async {\n    if (const bool.fromEnvironment('FQAPP_WINDOWS_PORTABLE')) return false;"))
main = lib / "main.dart"
text = "import 'online_trial.dart';\nimport 'services/windows_portable_profile.dart';\n" + read(main)
text = patch(text,"Future<void> main() async {","""Future<void> main() async {
  requireHostedLab();
  WindowsPortableProfile.install();""")
text = patch(text,"  await StartupFailure.run(StartupStage.hive, LegacyEncryptedHiveMigration.run);",
    "  if (!WindowsPortableProfile.enabled) await StartupFailure.run(StartupStage.hive, LegacyEncryptedHiveMigration.run);")
text = patch(text,"Future<void> _initializeHive() async {","""Future<void> _initializeHive() async {
  if (WindowsPortableProfile.enabled) {
    await Hive.initFlutter(WindowsPortableProfile.current.hive);
    return;
  }""")
anchor = "await (widget.backendStarter ?? BackendService.instance.start)();"
text = patch(text,anchor,anchor + """
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
      if (!mounted || !BackendService.instance.isRunning ||
          !LibraryStore.instance.isInitialized || !ShelfStore.instance.isReady) {
        throw StateError('Portable trial health check');
      }
      unawaited(onlineTrial());""")
write(main, text)
