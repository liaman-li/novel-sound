import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:hive_ce/hive.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:shared_preferences/shared_preferences.dart';

import 'models/media_item.dart';
import 'services/app_build_info.dart';
import 'services/backend_service.dart';
import 'services/chapter_cache_store.dart';
import 'services/desktop_platform.dart';
import 'services/library_store.dart';
import 'services/reader_bookmark_store.dart';
import 'services/reader_underline_store.dart';
import 'services/shelf_store.dart';

void check(bool ok, String condition) {
  if (!ok) throw StateError(condition);
}

Future<void> playerTest(String root) async {
  final wave = ByteData(44 + 32000);
  void label(int offset, String s) {
    wave.buffer.asUint8List().setAll(offset, ascii.encode(s));
  }

  label(0, 'RIFF');
  wave.setUint32(4, wave.lengthInBytes - 8, Endian.little);
  label(8, 'WAVEfmt ');
  wave.setUint32(16, 16, Endian.little);
  wave.setUint16(20, 1, Endian.little);
  wave.setUint16(22, 1, Endian.little);
  wave.setUint32(24, 8000, Endian.little);
  wave.setUint32(28, 16000, Endian.little);
  wave.setUint16(32, 2, Endian.little);
  wave.setUint16(34, 16, Endian.little);
  label(36, 'data');
  wave.setUint32(40, 32000, Endian.little);
  final source = await File('$root/fixture.wav')
      .writeAsBytes(wave.buffer.asUint8List());
  kit.MediaKit.ensureInitialized();
  final player = kit.Player(
    configuration: const kit.PlayerConfiguration(vo: 'null'),
  );
  try {
    await (player.platform as kit.NativePlayer).setProperty('ao', 'null');
    await player.setVolume(0);
    await player.open(kit.Media(source.uri.toString()));
    for (int i = 0; i < 120; i++) {
      if (player.state.position.inMilliseconds >= 300 &&
          player.state.duration.inMilliseconds >= 1900)
        return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw StateError('WAV playback did not advance');
  } finally {
    await player.dispose();
  }
}

Future<void> observe(String slot) async {
  if (Platform.environment['RUNNER_ENVIRONMENT'] != 'github-hosted') exit(80);
  final dir = Platform.environment['AB_LAB']!;
  final report = File('$dir/lab-state/observed.txt');
  void note(String value) => report.writeAsStringSync(
    '$slot $pid $value\n',
    mode: FileMode.append,
    flush: true,
  );
  try {
    final step = File('$dir/lab-state/step').readAsStringSync();
    check(
      slot == (['seed', 'readback'].contains(step) ? 'A' : 'B'),
      'slot mismatch',
    );
    check(
      AppBuildInfo.shortRevision == (slot == 'A' ? '95dbdfc' : '2274ac5'),
      'wrong revision',
    );
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
    check(BackendService.instance.isRunning, 'backend');
    note('$step ${AppBuildInfo.shortRevision} root frame and backend ready');
    final shelf = ShelfStore.instance;
    final library = LibraryStore.instance;
    final preferences = await SharedPreferences.getInstance();
    final marks = ReaderBookmarkStore.instance;
    final lines = ReaderUnderlineStore.instance;
    final cache = ChapterCacheStore.instance;
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    const id = '987650001';
    const url = 'https://invalid.example/fixture.png';
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
        'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
        'AAAAAElFTkSuQmCC';
    Future<void> write(String stamp, double progress) async {
      await shelf.add(
        MediaItem(
          id: stamp == 'A' ? id : '987650002',
          title: 'Synthetic $stamp',
          cover: '',
          author: 'Test',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
      await library.addHistory({
        'id': id,
        'kind': 'book',
        'title': 'Synthetic',
        'time': DateTime.now().millisecondsSinceEpoch,
      });
      await library.updateProgress(id, 7, progress, chapterId: stamp);
      check(await preferences.setString('ab_probe', stamp), 'settings write');
      await marks.add(
        ReaderBookmark(
          bookId: id,
          chapterId: stamp,
          title: stamp,
          text: 'excerpt-$stamp',
          sourceOffset: 11,
          createdAt: 100,
        ),
      );
      await lines.add(
        ReaderUnderline(
          bookId: id,
          chapterId: stamp,
          blockIndex: 1,
          paraIndex: 2,
          text: 'underline-$stamp',
          createdAt: 101,
        ),
      );
      await cache.write(
        bookId: id,
        chapterId: stamp,
        title: 'Test',
        text: 'offline-$stamp',
        pinned: true,
      );
      check(
        await cache.saveOfflineIllustration(id, stamp, url, base64Decode(png)),
        'offline image write',
      );
      for (final name in [
        'shelf',
        'history',
        'reader_bookmarks_v1',
        'reader_underlines_v1',
        'chapter_cache_v1',
      ]) {
        await Hive.box<dynamic>('${name}_enc').flush();
      }
      await Hive.lazyBox<Uint8List>('chapter_offline_images_v1_enc').flush();
      note('flushed $stamp');
    }

    Future<void> verify(String latest, double progress) async {
      await preferences.reload();
      check(preferences.getString('ab_probe') == latest, 'settings');
      final item = (await library.history()).singleWhere((h) => h['id'] == id);
      check(
        item['progress'] == progress && item['chapterId'] == latest,
        'progress',
      );
      for (final stamp in ['A', if (latest == 'B') 'B']) {
        check(shelf.contains('book', stamp == 'A' ? id : '987650002'), 'shelf');
        check(
          (await marks.loadBook(id))
              .any((m) => m.text == 'excerpt-$stamp' && m.sourceOffset == 11),
          'bookmark',
        );
        check(
          (await lines.loadBook(id)).any((m) => m.text == 'underline-$stamp'),
          'underline',
        );
        check(
          await cache.read(bookId: id, chapterId: stamp) == 'offline-$stamp',
          'chapter',
        );
        final image = await cache.offlineIllustration(id, stamp, url);
        check(image != null && base64Encode(image) == png, 'image bytes');
      }
      note(
        'read $latest progress=$progress shelf bookmarks underlines preferences chapter image OK',
      );
    }

    if (step == 'seed') await write('A', 0.25);
    if (step == 'write') {
      await verify('A', 0.25);
      await write('B', 0.75);
    }
    await verify(step == 'seed' ? 'A' : 'B', step == 'seed' ? 0.25 : 0.75);
    if (step == 'write') {
      File('$dir/lab-state/written').writeAsStringSync('$pid', flush: true);
      await Future<void>.delayed(const Duration(minutes: 2));
      exit(82);
    }
    await playerTest(dir).timeout(const Duration(seconds: 18));
    note('$step WAV decoded and playback advanced');
    File(Platform.environment['AB_READY']!)
        .writeAsStringSync('$pid', flush: true);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    DesktopPlatform.instance.onWindowClose();
  } catch (error, stack) {
    note('FAIL $error $stack');
    exit(81);
  }
}
