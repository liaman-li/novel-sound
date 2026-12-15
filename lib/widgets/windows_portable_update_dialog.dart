import 'package:material_ui/material_ui.dart';

import '../services/windows_portable_update.dart';

enum _Phase {
  checking,
  available,
  copying,
  verifying,
  restarting,
  failed,
  current,
}

class WindowsPortableUpdateDialog extends StatefulWidget {
  const WindowsPortableUpdateDialog({
    super.key,
    required this.update,
    this.buildNumber = portableBuild,
  });

  final WindowsPortableUpdate update;
  final int buildNumber;

  @override
  State<WindowsPortableUpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<WindowsPortableUpdateDialog> {
  _Phase phase = _Phase.checking;
  double progress = 0;
  int bytes = 0;
  String error = '';
  bool cancelling = false;

  @override
  void initState() {
    super.initState();
    if (widget.buildNumber == 2) {
      phase = _Phase.current;
    } else {
      _check();
    }
  }

  void _failed(Object reason) {
    if (!mounted) return;
    setState(() {
      phase = _Phase.failed;
      error = reason is UpdateFailure
          ? reason.message
          : const UpdateFailure('IO').message;
    });
  }

  Future<void> _check() async {
    setState(() {
      phase = _Phase.checking;
      cancelling = false;
    });
    try {
      final size = await widget.update.check();
      if (!mounted) return;
      setState(() {
        bytes = size;
        phase = _Phase.available;
      });
    } catch (e) {
      _failed(e);
    }
  }

  Future<void> _install() async {
    setState(() {
      phase = _Phase.copying;
      progress = 0;
    });
    try {
      await widget.update.stage((value) {
        if (!mounted) return;
        setState(() {
          if (value == null) {
            phase = _Phase.verifying;
          } else {
            progress = value;
          }
        });
      });
      if (!mounted) return;
      if (cancelling) throw const UpdateFailure('CANCELLED');
      setState(() => phase = _Phase.restarting);
      await widget.update.restart();
    } catch (e) {
      _failed(e);
    }
  }

  @override
  void dispose() {
    if (phase == _Phase.copying ||
        phase == _Phase.checking ||
        phase == _Phase.verifying) {
      widget.update.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final transferring = phase == _Phase.copying || phase == _Phase.verifying;
    final busy = transferring || phase == _Phase.restarting;
    final message = switch (phase) {
      _Phase.checking => '正在核对体验版更新清单…',
      _Phase.current => '当前为体验版 B，已是本次测试的最新版本。',
      _Phase.available =>
        '体验版 A → B  ·  ${(bytes / 1048576).toStringAsFixed(1)} MB',
      _Phase.copying =>
        cancelling
            ? '正在取消…'
            : '${widget.update.bundled ? "正在读取随包更新" : "正在下载"}  ${(progress * 100).floor()}%',
      _Phase.verifying => cancelling ? '正在取消…' : '正在验证签名、解压并检查程序文件…',
      _Phase.restarting => '正在保存数据并重启…',
      _Phase.failed => error,
    };
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Windows 便携版更新'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.buildNumber == 1 && widget.update.recovered) ...[
              const Text('上次更新未完成，已恢复体验版 A。'),
              const SizedBox(height: 12),
            ],
            Text(message),
            if (phase == _Phase.available) ...[
              const SizedBox(height: 12),
              Text(
                widget.update.bundled
                    ? '使用随包提供的测试更新。校验通过后将退出并重启，保留独立书架和设置。'
                    : '从测试仓库下载。校验通过后将退出并重启，保留独立书架和设置。',
              ),
            ],
            if (busy || phase == _Phase.checking) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: phase == _Phase.copying ? progress : null,
              ),
            ],
          ],
        ),
        actions: [
          if (!busy)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          if (phase == _Phase.failed)
            TextButton(onPressed: _check, child: const Text('重试')),
          if (transferring)
            TextButton(
              onPressed: cancelling
                  ? null
                  : () {
                      setState(() => cancelling = true);
                      widget.update.cancel();
                    },
              child: const Text('取消更新'),
            ),
          if (phase == _Phase.available)
            FilledButton(onPressed: _install, child: const Text('更新并重启')),
        ],
      ),
    );
  }
}
