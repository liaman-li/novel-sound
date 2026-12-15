// Only inserted into a separate CI payload, never the trial kit.
import 'dart:io';
import 'package:fqapp/services/windows_portable_update.dart';
import 'package:path/path.dart' as p;

Future<void> drivePortableCheck() async {
  if (Platform.environment['RUNNER_ENVIRONMENT'] != 'github-hosted' ||
      portableBuild != 1) {
    return;
  }
  final probe = p.join(Platform.environment['FQ_PORTABLE_ROOT']!, 'probe');
  final go = File(p.join(probe, 'go'));
  try {
    for (var i = 0; i < 1200; ++i) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (!go.existsSync()) continue;
      go.deleteSync();
      final update = WindowsPortableUpdate();
      final bytes = await update.check();
      var complete = false;
      var verifying = false;
      await update.stage((value) {
        if (value == 1) complete = true;
        if (value == null) verifying = true;
      });
      if (bytes <= 0 || !complete || !verifying) {
        throw StateError('Missing update progress or verification');
      }
      File(p.join(probe, 'staged')).writeAsStringSync('$bytes', flush: true);
      await update.restart();
      return;
    }
  } catch (e, stack) {
    File(
      p.join(probe, 'error.txt'),
    ).writeAsStringSync('$e\n$stack', flush: true);
    exit(89);
  }
}
