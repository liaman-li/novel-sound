import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'online_profile_probe.dart';
import 'services/app_build_info.dart';
import 'services/windows_portable_profile.dart';
import 'services/windows_portable_update.dart';
import 'services/windows_update_check.dart';

void requireHostedLab() {
  final env = Platform.environment;
  if (!Platform.isWindows ||
      env['GITHUB_REPOSITORY'] != 'liaman-li/novel-sound' ||
      env['GITHUB_REF_NAME'] != 'verify/windows-online-lab' ||
      env['RUNNER_ENVIRONMENT'] != 'github-hosted' ||
      !p.isWithin(env['RUNNER_TEMP']!, env['FQ_PORTABLE_ROOT']!)) exit(80);
}

Future<void> onlineTrial() async {
  requireHostedLab();
  final home = WindowsPortableProfile.current;
  File flag(String name) => File(p.join(home.root, 'probe', name));
  final phase = flag('step').readAsStringSync().trim();
  final fault = flag('scenario').readAsStringSync().trim() == 'interrupted';
  const stage = AppBuildInfo.trial;
  final active = File(p.join(home.root, 'state', 'active'));
  final slot = Platform.environment['FQ_PORTABLE_SLOT'];
  var point = 'identity';
  void require(bool ok) { if (!ok) throw StateError(point); }
  void note(String line) => flag('observed.txt').writeAsStringSync(
    '$pid $phase $line\n', mode: FileMode.append, flush: true);
  Future<void> until(bool Function() done) async {
    final elapsed = Stopwatch()..start();
    while (!done()) {
      require(elapsed.elapsed.inSeconds < 35);
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
  }
  try {
    require(const {'seed':1, 'advance':2, 'interrupt':3, 'rollback':2,
      'resume':3, 'reopen':3}[phase] == stage);
    require(slot == (stage == 2 ? 'B' : 'A'));
    note('version ${AppBuildInfo.version} revision ${AppBuildInfo.revision}');
    point = 'profile';
    await onlineProfileProbe(phase);
    note('verified shelf, history, marks, settings, offline text and image');
    if (phase == 'interrupt') {
      require(fault && !home.ready.existsSync() &&
          active.readAsStringSync().trim() == 'trial-B');
      flag('interrupt.done').writeAsStringSync('$pid', flush:true);
      return;
    }
    point = 'health';
    home.confirm();
    await until(() => active.readAsStringSync().trim() == slot);
    const check = WindowsUpdateCheck();
    if (stage == 3) {
      require((await check.checkPortable()).result.status == UpdateStatus.current);
      flag('$phase.done').writeAsStringSync('$pid', flush:true);
      return;
    }
    point = 'online manifest';
    final plan = await check.checkPortable();
    require(plan.result.status == UpdateStatus.available);
    final candidate = plan.candidate!;
    require(candidate.source == AppBuildInfo.revision);
    note('HTTPS offer ${candidate.revision} bytes=${candidate.bytes}');
    final interrupt = fault && phase == 'seed';
    var resumed = false;
    Process? worker;
    var cut = false;
    var cutoff = 0;
    final update = WindowsPortableUpdate(
      startHelper: (args) async {
        final helper = await Process.start(p.join(home.root,'fqapp.exe'),args,
          workingDirectory: home.root);
        if (args.first == '--stage') worker = helper;
        return helper;
      },
      onResume: (offset,total) {
        require(interrupt && cut && !resumed && offset >= cutoff &&
            total == candidate.bytes && offset < total);
        resumed = true;
        flag('resumed').writeAsStringSync('$offset $total',flush:true);
        note('HTTP 206 resumed offset=$offset total=$total remaining=${total-offset}');
      },
    );
    point = 'verify';
    await update.check(candidate);
    if (interrupt) {
      point = 'cut first transfer';
      var failed = false;
      try {
        await update.stage((progress) {
          if (progress == null || cut || progress < 0.08) return;
          cutoff = (progress * candidate.bytes).round();
          require(progress < 1 && worker != null && worker!.kill());
          cut = true;
          note('stopped live download at progress=$cutoff');
        });
      } on UpdateFailure {
        failed = true;
      }
      require(failed && cut && !resumed && active.readAsStringSync().trim() == slot &&
        !File(p.join(home.root,'state','request')).existsSync());
      point = 'fresh check after interruption';
      final retry = await check.checkPortable();
      require(retry.candidate == candidate);
      await update.check(retry.candidate!);
    }
    point = 'online transfer';
    await update.stage((_) {});
    require(resumed == interrupt);
    note('signed archive verified and staged');
    flag('$phase.staged').writeAsStringSync('$pid', flush:true);
    point = 'restart';
    await until(() => flag('$phase.allow').existsSync());
    flag('step').writeAsStringSync(stage == 1 ? 'advance' :
      (fault && phase == 'advance' ? 'interrupt' : 'resume'),flush:true);
    await update.restart();
  } catch (e, stack) {
    final error = e is UpdateFailure ? e.code :
        e is StateError && e.message.startsWith('portable probe:') ?
        e.message : e.runtimeType.toString();
    final lines = RegExp(r'(?:online_trial|online_profile_probe)\.dart:\d+')
      .allMatches(stack.toString()).map((m)=>m.group(0)).join(' ');
    flag('error.txt').writeAsStringSync('$phase $point $error $lines',flush:true);
    exit(82);
  }
}
