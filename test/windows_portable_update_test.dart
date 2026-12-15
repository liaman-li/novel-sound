import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/windows_portable_update.dart';
import 'package:fqapp/widgets/windows_portable_update_dialog.dart';
import 'package:material_ui/material_ui.dart';

class _TestUpdate extends WindowsPortableUpdate {
  @override
  bool recovered = false;
  @override
  bool bundled = true;
  int checks = 0;
  int stages = 0;
  int restarts = 0;
  bool failCheck = false;
  final done = Completer<void>();
  late void Function(double?) progress;

  @override
  Future<int> check() async {
    checks++;
    if (failCheck) throw const UpdateFailure('NETWORK');
    return 46137344;
  }

  @override
  Future<void> stage(void Function(double?) onProgress) {
    progress = onProgress;
    stages++;
    onProgress(0.5);
    return done.future;
  }

  @override
  void cancel() {
    if (!done.isCompleted) done.completeError(const UpdateFailure('CANCELLED'));
  }

  @override
  Future<void> restart() async {
    restarts++;
  }
}

void main() {
  Future<void> show(WidgetTester t, _TestUpdate update, {int build = 1}) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsPortableUpdateDialog(update: update, buildNumber: build),
        ),
      ),
    );
    await t.pump();
  }

  testWidgets(
    'only confirmation starts transfer, verified result restarts once',
    (t) async {
      final update = _TestUpdate();
      await show(t, update);
      expect(find.textContaining('44.0 MB'), findsOneWidget);
      expect(update.stages, 0);
      await t.tap(find.text('更新并重启'));
      await t.pump();
      expect(find.textContaining('50%'), findsOneWidget);
      expect(update.stages, 1);
      expect(find.text('关闭'), findsNothing);
      update.progress(null);
      await t.pump();
      expect(find.textContaining('正在验证签名'), findsOneWidget);
      expect(update.restarts, 0);
      update.done.complete();
      await t.pump();
      expect(update.restarts, 1);
    },
  );

  testWidgets('cancel leaves the previous version running', (t) async {
    final update = _TestUpdate()..bundled = false;
    await show(t, update);
    await t.tap(find.text('更新并重启'));
    await t.pump();
    expect(find.textContaining('正在下载'), findsOneWidget);
    await t.tap(find.text('取消更新'));
    await t.pumpAndSettle();
    expect(find.textContaining('已取消更新'), findsOneWidget);
    expect(update.restarts, 0);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets(
    'rollback warning and network retry, no restart on invalid signature',
    (t) async {
      final update = _TestUpdate()
        ..recovered = true
        ..failCheck = true;
      await show(t, update);
      expect(find.textContaining('已恢复体验版 A'), findsOneWidget);
      expect(find.textContaining('请检查网络'), findsOneWidget);
      update.failCheck = false;
      await t.tap(find.text('重试'));
      await t.pumpAndSettle();
      expect(update.checks, 2);
      await t.tap(find.text('更新并重启'));
      await t.pump();
      update.done.completeError(const UpdateFailure('VERIFY'));
      await t.pumpAndSettle();
      expect(find.textContaining('已停止更新'), findsOneWidget);
      expect(update.restarts, 0);
    },
  );

  testWidgets('current B never offers replay or downgrade', (t) async {
    final update = _TestUpdate();
    await show(t, update, build: 2);
    expect(find.textContaining('当前为体验版 B'), findsOneWidget);
    expect(update.checks, 0);
    expect(find.text('更新并重启'), findsNothing);
  });
}
