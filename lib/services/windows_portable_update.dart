import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_platform.dart';

const portableBuild = int.fromEnvironment('FQ_PORTABLE_BUILD');

/// The launcher is outside both replaceable application directories. The
/// child can request an update but cannot confirm its own installation.
class WindowsPortableUpdate {
  WindowsPortableUpdate();

  String get _root => Platform.environment['FQ_PORTABLE_ROOT']!;
  bool get bundled =>
      (Platform.environment['FQ_PORTABLE_TEST_TAG'] ?? '').isEmpty;
  bool get recovered =>
      File(p.join(_root, 'state', 'rollback.txt')).existsSync();

  Process? _helper;
  bool _cancelled = false;
  bool _prepared = false;

  void cancel() {
    _cancelled = true;
    _helper?.stdin.writeln('cancel');
  }

  Future<int> check() => _run(false, (_) {});

  Future<void> stage(void Function(double? progress) onProgress) async {
    _prepared = false;
    await _run(true, onProgress);
    _prepared = true;
  }

  Future<int> _run(bool stage, void Function(double?) progress) async {
    if (_helper != null) throw const UpdateFailure('BUSY');
    _cancelled = false;
    final process = await Process.start(p.join(_root, 'fqapp.exe'), [
      stage ? '--stage' : '--check',
    ], workingDirectory: _root);
    _helper = process;
    process.stdin.done.ignore();
    final errors = process.stderr.drain<void>();
    if (_cancelled) cancel();
    var bytes = 0;
    var staged = false;
    var failure = 'IO';
    try {
      await for (final line
          in process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())) {
        switch (line.split(' ')) {
          case ['AVAILABLE', final length]:
            bytes = int.tryParse(length) ?? 0;
          case ['PROGRESS', final done, final length]:
            final total = int.tryParse(length);
            if (total != null && total > 0) {
              progress(((int.tryParse(done) ?? 0) / total).clamp(0, 1));
            }
          case ['VERIFY']:
            progress(null);
          case ['STAGED']:
            staged = true;
          case ['ERROR', final reason]:
            failure = reason;
        }
      }
      final code = await process.exitCode;
      await errors;
      if (_cancelled || code == 20) throw const UpdateFailure('CANCELLED');
      if (code != 0 || bytes <= 0 || (stage && !staged)) {
        throw UpdateFailure(failure);
      }
      return bytes;
    } finally {
      _helper = null;
      process.stdin.close().ignore();
    }
  }

  Future<void> restart() async {
    if (!_prepared || _cancelled) throw const UpdateFailure('VERIFY');
    final request = File(p.join(_root, 'state', 'request'));
    final tmp = File('${request.path}.$pid');
    await tmp.create(exclusive: true);
    await tmp.writeAsString('$pid', flush: true);
    await tmp.rename(request.path);
    _prepared = false;
    // The normal desktop shutdown path drains stores and closes Hive. The
    // parent waits for the exact process to exit successfully before trial.
    DesktopPlatform.instance.onWindowClose();
  }
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.code);
  final String code;

  String get message => switch (code) {
    'NETWORK' => '更新下载中断，请检查网络后重试。',
    'ACCESS' => '没有写入权限，请把完整体验包解压到可写目录。',
    'BUSY' => '另一次更新正在进行，请稍后重试。',
    'VERIFY' => '签名、文件或兼容性校验未通过，已停止更新。',
    'CANCELLED' => '已取消更新，当前版本可继续使用。',
    _ => '无法读写更新文件，请检查文件占用、剩余空间及体验包是否完整。',
  };
}
