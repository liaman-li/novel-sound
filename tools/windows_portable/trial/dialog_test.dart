// Point FQ_PORTABLE_ROOT at a disposable copy of the two trial manifests.
// Read the actual release metadata, but never stage files or restart Flutter.
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_build_info.dart';
import 'package:fqapp/services/windows_portable_update.dart';
import 'package:fqapp/services/windows_update_check.dart';
import 'package:fqapp/widgets/windows_portable_update_dialog.dart';
import 'package:material_ui/material_ui.dart';

class _Check extends WindowsUpdateCheck {
  _Check(this.plan);
  final WindowsUpdatePlan plan;
  @override
  Future<WindowsUpdatePlan> checkPortable() async => plan;
}

class _Update extends WindowsPortableUpdate {
  @override
  bool get recovered => false;
  bool reject = false;
  int restarts = 0;
  int checks = 0;
  int transfers = 0;

  @override
  Future<void> check(WindowsPortableCandidate candidate) async {
    checks++;
    if (reject) throw const UpdateFailure('VERIFY');
  }

  @override
  Future<void> stage(void Function(double?) onProgress) async {
    transfers++;
    onProgress(1);
    onProgress(null);
  }

  @override
  Future<void> restart() async {
    restarts++;
  }
}

void main() {
  late WindowsUpdatePlan plan;
  const stage = AppBuildInfo.trial;
  setUpAll(() async {
    expect(AppBuildInfo.bundled, isTrue);
    plan = await const WindowsUpdateCheck().checkPortable();
  });

  Future<void> show(WidgetTester t, _Update update) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsUpdateDialog(check: _Check(plan), portable: update),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('查看发布页'), findsNothing);
  }

  testWidgets('trial $stage checks exactly the next step', (t) async {
    final update = _Update();
    await show(t, update);
    expect(update.transfers, 0);
    expect(update.restarts, 0);
    if (stage == 3) {
      expect(plan.result.status, UpdateStatus.current);
      expect(find.textContaining('两次更新已完成'), findsOneWidget);
      expect(find.text('更新并重启'), findsNothing);
      expect(update.checks, 0);
    } else {
      expect(plan.candidate?.source, '$stage' * 40);
      expect(plan.candidate?.revision, '${stage + 1}' * 40);
      expect(update.checks, 1);
      expect(find.text('发现随包提供的下一版'), findsOneWidget);
      expect(find.textContaining(AppBuildInfo.channelLabel), findsOneWidget);
      final target = AppBuildInfo.stages[stage + 1];
      expect(find.text('下一版  便携体验版 $target'), findsOneWidget);
      await t.tap(find.text('更新并重启'));
      // The progress indicator only stops when a real process exits.
      await t.pump();
      expect(find.textContaining('正在保存数据并重启'), findsOneWidget);
      expect(update.transfers, 1);
      expect(update.restarts, 1);
    }
  });
  if (stage < 3) {
    testWidgets('failed verification forbids install and restart', (t) async {
      final update = _Update()..reject = true;
      await show(t, update);
      expect(find.textContaining('已停止更新'), findsOneWidget);
      expect(find.text('更新并重启'), findsNothing);
      expect(update.transfers, 0);
      expect(update.restarts, 0);
    });
  }
}
