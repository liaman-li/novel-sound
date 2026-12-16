// Hosted Windows acceptance only. Run once per process after the real startup
// sequence initializes the portable stores, before issuing a health receipt.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/windows_portable_profile.dart';

// Different valid 1x1 PNGs make aliasing or stale chapter data detectable.
const _images = [
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAEElEQVR4AQEFAPr/AGQyMv8DjgHIiIX+8gAAAABJRU5ErkJggg==',
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAEElEQVR4AQEFAPr/AFp4Mv8EOAIEHULyyQAAAABJRU5ErkJggg==',
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAEElEQVR4AQEFAPr/AHhatP8FWgKGxoPStQAAAABJRU5ErkJggg==',
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAEElEQVR4AQEFAPr/AB6WyP8EzgJ8uJQvhwAAAABJRU5ErkJggg==',
];

/// A and B write stages 1 and 2. C writes stage 3 on a normal upgrade, or
/// just before forced termination. Only a recovered B can write stage 4.
/// Each cold reopen must read the final stage without rewriting it.
Future<void> onlineProfileProbe(String phase) async {
  void require(bool value, String field) {
    if (!value) throw StateError('portable probe: $field');
  }

  final env = Platform.environment;
  require(
    Platform.isWindows &&
        WindowsPortableProfile.enabled &&
        env['RUNNER_ENVIRONMENT'] == 'github-hosted' &&
        env['GITHUB_REPOSITORY'] == 'liaman-li/novel-sound' &&
        env['RUNNER_TEMP'] != null,
    'hosted Windows',
  );
  final home = WindowsPortableProfile.current;
  require(
    p.isWithin(
          Directory(env['RUNNER_TEMP']!).resolveSymbolicLinksSync(),
          Directory(home.root).resolveSymbolicLinksSync(),
        ) &&
        p.isWithin(
          home.profile,
          (await getApplicationSupportDirectory()).path,
        ) &&
        p.isWithin(home.hive, Hive.box<dynamic>('shelf').path!) &&
        p.isWithin(home.hive, Hive.box<dynamic>('history').path!),
    'isolated profile',
  );
  final scenario = File(p.join(home.root, 'probe', 'scenario'))
      .readAsStringSync()
      .trim();
  final interrupted = scenario == 'interrupted';
  require(interrupted || scenario == 'continuous', 'scenario');
  final (before, after) = switch (phase) {
    'seed' => (0, 1),
    'advance' => (1, 2),
    'interrupt' when interrupted => (2, 3),
    'rollback' when interrupted => (3, 4),
    'resume' => interrupted ? (4, 4) : (2, 3),
    'reopen' => interrupted ? (4, 4) : (3, 3),
    _ => throw StateError('unexpected profile phase'),
  };

  final shelf = ShelfStore.instance;
  final library = LibraryStore.instance;
  final marks = ReaderBookmarkStore.instance;
  final lines = ReaderUnderlineStore.instance;
  final cache = ChapterCacheStore.instance;
  final prefs = await SharedPreferences.getInstance();
  const progress = [0.0, 0.25, 0.5, 0.75, 0.9];
  const id = '987650001';
  const marker = 'online_trial_profile_stage';
  String book(int n) => '98765000$n';
  String chapter(int n) => 'ABCD'[n - 1];
  String image(int n) => 'https://invalid.example/offline-$n.png';
  double font(int n) => 21.0 + n;

  Future<void> verify(int n) async {
    await prefs.reload();
    require(prefs.getInt(marker) == n, 'stage $n');
    require((await ReaderPreferences.load()).fontSize == font(n), 'font $n');
    final history = await library.historyEntry(id);
    require(
      history != null &&
          history['episode'] == n - 1 &&
          history['progress'] == progress[n] &&
          history['chapterId'] == chapter(n) &&
          history['position'] == progress[n] * 1000,
      'history $n',
    );
    final bookmarks = await marks.loadBook(id);
    final underlines = await lines.loadBook(id);
    for (var k = 1; k <= n; k++) {
      final stamp = chapter(k);
      require(shelf.contains('book', book(k)), 'shelf $k');
      require(
        bookmarks.any(
          (b) =>
              b.chapterId == stamp &&
              b.text == 'excerpt-$stamp' &&
              b.sourceOffset == k,
        ),
        'bookmark $k',
      );
      require(
        underlines.any(
          (u) =>
              u.chapterId == stamp &&
              u.text == 'underline-$stamp' &&
              u.note == 'note-$stamp',
        ),
        'underline $k',
      );
      require(
        await cache.read(bookId: id, chapterId: stamp) == 'offline-$stamp',
        'chapter $k',
      );
      final data = await cache.offlineIllustration(id, stamp, image(k));
      require(data != null && base64Encode(data) == _images[k - 1], 'image $k');
    }
  }

  await prefs.reload();
  // A fresh process may retry a transfer after this phase already finished.
  // In that case require a complete persisted stage, never re-seed it.
  if (prefs.getInt(marker) == after) return verify(after);
  if (before == after) throw StateError('missing final profile');
  if (before == 0) {
    require(
      !prefs.containsKey(marker) &&
          shelf.records().isEmpty &&
          library.historySnapshot().isEmpty,
      'empty seed',
    );
  } else {
    await verify(before);
  }

  final stamp = chapter(after);
  await shelf.add(
    MediaItem(
      id: book(after),
      title: 'Synthetic $stamp',
      cover: '',
      author: 'Test',
      badge: '',
      ep: '',
      kind: 'book',
    ),
  );
  if (before == 0) {
    await library.addHistory({
      'id': id,
      'kind': 'book',
      'title': 'Synthetic A',
      'time': DateTime.now().millisecondsSinceEpoch,
    });
  }
  await library.updateProgress(
    id,
    after - 1,
    progress[after],
    chapterId: stamp,
    position: progress[after] * 1000,
    maxScroll: 1000,
  );
  await marks.add(
    ReaderBookmark(
      bookId: id,
      chapterId: stamp,
      title: stamp,
      text: 'excerpt-$stamp',
      sourceOffset: after,
      createdAt: 100 + after,
    ),
  );
  await lines.add(
    ReaderUnderline(
      bookId: id,
      chapterId: stamp,
      blockIndex: 1,
      paraIndex: 2,
      text: 'underline-$stamp',
      note: 'note-$stamp',
      createdAt: 200 + after,
    ),
  );
  await cache.write(
    bookId: id,
    chapterId: stamp,
    title: 'Test',
    text: 'offline-$stamp',
    pinned: true,
  );
  require(
    await cache.saveOfflineIllustration(
      id,
      stamp,
      image(after),
      base64Decode(_images[after - 1]),
    ),
    'image save',
  );
  for (final name in [
    'shelf',
    'history',
    'reader_bookmarks_v1',
    'reader_underlines_v1',
    'chapter_cache_v1',
    'chapter_cache_catalog_v1',
  ]) {
    await Hive.box<dynamic>(name).flush();
  }
  await Hive.lazyBox<Uint8List>('chapter_offline_images_v1').flush();
  await (await ReaderPreferences.load()).copyWith(fontSize: font(after)).save();
  require(await prefs.setInt(marker, after), 'stage save');
  await verify(after);
}
