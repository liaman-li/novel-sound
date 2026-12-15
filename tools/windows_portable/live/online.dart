// Injected only into the separate Windows validation payload.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/last_read_launcher.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/windows_portable_profile.dart';
import 'package:fqapp/services/windows_portable_update.dart';

Future<void> onlineReaderTrial() async {
  final home = WindowsPortableProfile.current;
  final marker = Directory(p.join(home.root, 'probe'));
  if (!marker.existsSync()) exit(80);
  File flag(String name) => File(p.join(marker.path, name));
  final step = flag('step').readAsStringSync().trim();
  final first = step == 'read';
  final hold = step == 'interrupt';
  final restored = step == 'rollback';
  final slot = Platform.environment['FQ_PORTABLE_SLOT'];
  final timer = Stopwatch()..start();
  var phase = 'start';
  void note(String label) {
    flag('observed.txt').writeAsStringSync(
      '$slot $pid $step ${timer.elapsedMilliseconds}ms $label\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  void check(bool ok) {
    if (!ok) throw StateError(phase);
  }

  Future<void> waitFor(bool Function() ready, int seconds) async {
    final deadline = timer.elapsed + Duration(seconds: seconds);
    while (!ready()) {
      check(timer.elapsed < deadline);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  try {
    check(['read', 'interrupt', 'rollback', 'resume', 'reopen'].contains(step));
    check((first || restored) ? portableBuild == 1 : portableBuild == 2);
    check(slot == (portableBuild == 1 ? 'A' : 'B'));
    if (!hold) home.confirm();
    final shelf = ShelfStore.instance;
    final library = LibraryStore.instance;
    if (first) {
      phase = 'empty profile';
      check(shelf.records().isEmpty && library.historySnapshot().isEmpty);
      phase = 'search';
      final api = ApiClient.instance;
      Future<void> addBook() async {
        final tabs = await api.searchTabs('西游记');
        final books = tabs
            .expand((t) => t.items)
            .where(
              (b) =>
                  b.kind == 'book' &&
                  b.title.contains('西游记') &&
                  b.author.contains('吴承恩'),
            );
        check(books.isNotEmpty);
        final book = books.firstWhere(
          (b) => b.title == '西游记',
          orElse: () => books.first,
        );
        note('real search OK matches=${books.length}');
        phase = 'add shelf';
        await shelf.add(book);
        await Hive.box<dynamic>('shelf').flush();
        check(shelf.containsItem(book));
        note('shelf saved');
      }

      try {
        await addBook();
      } catch (e) {
        if (phase != 'search') rethrow;
        note('search retry ${e.runtimeType}');
        await Future<void>.delayed(const Duration(seconds: 2));
        await addBook();
      }
    }
    phase = 'load shelf';
    final book = shelf.records().single.item;
    check(book.kind == 'book' && book.title.contains('西游记'));
    final expected = first ? 0 : (hold ? 1 : 2);
    if (!first) {
      phase = 'history';
      final last = await findLastReadBook();
      check(last?.id == book.id);
      final saved = await library.historyEntry(book.id);
      check(saved?['episode'] == expected);
      check(saved?['chapterId'] == flag('chapter').readAsStringSync());
      note('persistent shelf and saved chapter ${expected + 1} verified');
    }
    phase = 'open reader';
    await waitFor(
      () => DesktopPlatform.navigatorKey.currentState?.overlay != null,
      10,
    );
    final context = DesktopPlatform.navigatorKey.currentState!.overlay!.context;
    // Open from the saved shelf entry, then resume using the real last-read action.
    unawaited(openLastReadBook(context, item: first ? book : null));
    Future<void> verifyFrame(int index) async {
      phase = 'reader frame ${index + 1}';
      await waitFor(() {
        final frame = portableFrame();
        return frame != null && frame.visible && frame.index == index;
      }, 62);
      await WidgetsBinding.instance.endOfFrame;
      final frame = portableFrame()!;
      check(frame.visible && frame.book == book.id && frame.index == index);
      check(frame.chars > 25 && frame.blocks > 0 && frame.chapter.isNotEmpty);
      if (!first && index == expected) {
        check(frame.chapter == flag('chapter').readAsStringSync());
      }
      note(
        'rendered chapter ${index + 1} chars=${frame.chars} blocks=${frame.blocks}',
      );
    }

    await verifyFrame(expected);
    if (first || hold) {
      phase = 'switch chapter';
      final previous = portableFrame()!.chapter;
      await portableNextChapter();
      await verifyFrame(expected + 1);
      final current = portableFrame()!;
      check(current.chapter != previous);
      phase = 'save actual reader position';
      await portableSaveProgress();
      await Hive.box<dynamic>('history').flush();
      final saved = await library.historyEntry(book.id);
      check(
        saved?['chapterId'] == current.chapter &&
            saved?['episode'] == current.index,
      );
      flag('chapter').writeAsStringSync(current.chapter, flush: true);
      note('new chapter persisted');
    }
    if (first || restored) {
      phase = 'verified update';
      final update = WindowsPortableUpdate();
      check(await update.check() > 0);
      await update.stage((_) {});
      note('staged signed update; requesting restart');
      await update.restart();
    } else {
      flag(step + '.done').writeAsStringSync('$pid', flush: true);
    }
  } catch (e) {
    // No URLs, tokens, book data or exception bodies in public CI logs.
    flag(
      'error.txt',
    ).writeAsStringSync('$step $phase ${e.runtimeType}', flush: true);
    exit(82);
  }
}
