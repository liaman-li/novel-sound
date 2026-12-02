import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a backup file restores all three reading mark types', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp(
      'fqapp-backup-roundtrip-',
    );
    const channel = MethodChannel('fqapp/library_backup');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      ReaderBookmarkStore.hiveReady = false;
      ReaderUnderlineStore.hiveReady = false;
      await Hive.close();
      await root.delete(recursive: true);
    });
    final file = File('${root.path}/reading-marks.json');
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'saveBackup':
          await file.writeAsBytes(
            (call.arguments as Map)['bytes'] as Uint8List,
            flush: true,
          );
          return true;
        case 'openBackup':
          return file.readAsBytes();
      }
      throw UnsupportedError(call.method);
    });
    const bookId = 'reader-acceptance-book';
    const chapterId = 'chapter';
    const bookmark = ReaderBookmark(
      bookId: bookId,
      chapterId: chapterId,
      title: '测试书签',
      text: '摘录',
      sourceOffset: 7,
      createdAt: 1,
    );
    const paragraph = ReaderUnderline(
      bookId: bookId,
      chapterId: chapterId,
      blockIndex: 1,
      paraIndex: 2,
      text: '段落',
      createdAt: 2,
    );
    const selection = ReaderRangeUnderline(
      bookId: bookId,
      chapterId: chapterId,
      start: 2,
      end: 5,
      text: '选区',
      createdAt: 3,
    );
    final bookmarks = ReaderBookmarkStore.instance;
    final underlines = ReaderUnderlineStore.instance;
    final service = LibraryBackupService();
    Hive.init(root.path);
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await bookmarks.add(bookmark);
    await underlines.add(paragraph);
    await underlines.addRange(selection);
    final snapshot = await service.capture(
      includeAi: false,
      includeReadingMarks: true,
    );
    expect(await service.export(snapshot), isTrue);
    expect(await file.length(), greaterThan(0));
    await bookmarks.remove(bookmark.key);
    await underlines.remove(paragraph.key);
    await underlines.remove(selection.key);
    expect(await bookmarks.loadBook(bookId), isEmpty);
    expect(await underlines.loadBook(bookId), isEmpty);
    expect(await underlines.loadBookRanges(bookId), isEmpty);
    final restored = (await service.pick())!;
    await service.restore(restored);
    expect(service.lastReadingMarksRestore, (bookmarks: 1, underlines: 2));
    expect((await bookmarks.loadBook(bookId)).single.toMap(), bookmark.toMap());
    expect(
      (await underlines.loadBook(bookId)).single.toMap(),
      paragraph.toMap(),
    );
    expect(
      (await underlines.loadBookRanges(bookId)).single.toMap(),
      selection.toMap(),
    );
    await service.restore(restored);
    expect(service.lastReadingMarksRestore, (bookmarks: 0, underlines: 0));
  });
}
