_ReaderPageState? _liveReader;

({String book, String chapter, int index, int chars, int blocks, bool visible})?
portableFrame() {
  final r = _liveReader;
  if (r == null || !r.mounted || r._loading || r._changingChapter) return null;
  if (r._error != null) throw StateError('chapter load failed');
  final layout = r._chapterLayout;
  if (layout == null || !r._progressReady || r._needsRestore) return null;
  final view = r.context.findRenderObject();
  return (
    book: r.widget.bookId,
    chapter: r._chapters[r._index].itemId,
    index: r._index,
    chars: r._chapterContent.legacyText.trim().length,
    blocks: layout.blocks.length,
    visible: view is RenderBox && view.attached && view.hasSize &&
        !view.size.isEmpty && layout.textLength > 0 &&
        ModalRoute.of(r.context)?.isCurrent == true,
  );
}

Future<void> portableNextChapter() => _liveReader!._next();
Future<void> portableSaveProgress() => _liveReader!._persistProgress(createHistory: true);
