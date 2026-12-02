import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/widgets/reader/reader_downloaded_illustration.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
    'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
    'AAAAAElFTkSuQmCC';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixtureRoot = Platform.environment['FQAPP_ACCEPTANCE_COLD_FIXTURE'];
  if (fixtureRoot == null) return;
  late ChapterCacheStore cache;
  setUp(() async {
    Hive.init(fixtureRoot);
    final storage = InMemorySecureKeyStorage();
    await storage.write(
      SecureKeyProvider.hiveBoxKeyName,
      base64Encode(List<int>.generate(32, (i) => i)),
    );
    cache = ChapterCacheStore(keys: SecureKeyProvider(storage: storage));
  });
  tearDown(Hive.close);

  test('online fixture saves a chapter and a real HTTP image', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      requests++;
      expect(request.uri.path, '/illustration.png');
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.add(base64Decode(_png));
      await request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/illustration.png';
    final chapter = Chapter(itemId: 'chapter', title: '示例章节', volumeName: '');
    final batch = ChapterDownload(
      cache: cache,
      book: CachedBook(id: 'fixture', title: '离线验收', chapters: [chapter]),
      loader: (_) async => ChapterContent(
        blocks: [
          const ChapterParagraph('离线验收正文'),
          ChapterImage(url: url),
        ],
      ).toCacheText(),
    );
    addTearDown(batch.dispose);
    await HttpOverrides.runZoned(
      () => batch.start(startIndex: 0, count: 1, includeIllustrations: true),
      createHttpClient: _FixtureHttp().createHttpClient,
    );
    expect(batch.value.completed, 1);
    expect(batch.value.incompleteImages, 0);
    expect(
      await cache.offlineIllustration('fixture', 'chapter', url),
      base64Decode(_png),
    );
    expect(requests, 1);
  });

  testWidgets('offline cold process renders inline and full screen', (
    tester,
  ) async {
    final text = await tester.runAsync(
      () => cache.read(bookId: 'fixture', chapterId: 'chapter'),
    );
    final content = ChapterContent.fromCacheText(text!);
    expect(content.legacyText, contains('离线验收正文'));
    final image = content.images.single;

    var attempts = 0;
    await HttpOverrides.runZoned(
      () async {
        expect(HttpClient.new, throwsA(isA<SocketException>()));
        attempts = 0;
        await tester.runAsync(
          () => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 320,
                  height: 260,
                  child: ReaderDownloadedIllustration(
                    image: image,
                    scope: (
                      cache: cache,
                      bookId: 'fixture',
                      chapterId: 'chapter',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await _expectPainted(tester, find.byType(RawImage));
        await tester.tap(find.byType(ReaderDownloadedIllustration));
        await tester.pumpAndSettle();
        final viewer = find.byKey(const ValueKey('reader-illustration-viewer'));
        expect(viewer, findsOneWidget);
        await _expectPainted(
          tester,
          find.descendant(of: viewer, matching: find.byType(RawImage)),
        );
        expect(attempts, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Hive.close().timeout(const Duration(seconds: 10)),
        );
      },
      createHttpClient: (_) {
        attempts++;
        throw const SocketException('isolated offline process');
      },
    );
  });
}

Future<void> _expectPainted(WidgetTester tester, Finder raw) async {
  bool ready() =>
      tester.widgetList<RawImage>(raw).any((item) => item.image != null);
  final timer = Stopwatch()..start();
  while (!ready() && timer.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 18)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}

class _FixtureHttp extends HttpOverrides {}
