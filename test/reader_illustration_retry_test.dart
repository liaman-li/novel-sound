import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_build_info.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/poster_cache.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

final _healthyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
  'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
  'AAAAAElFTkSuQmCC',
);
final _brokenPng = Uint8List.sublistView(_healthyPng, 0, 11);

void main() {
  for (final fromResizedCache in [false, true]) {
    final variant = fromResizedCache ? 'resized image' : 'original image';
    testWidgets('retry downloads once after a corrupt $variant', (
      tester,
    ) async {
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      const width = 128;
      const height = 256;
      final url = 'https://images.example.test/$fromResizedCache.png?sig=test';
      final resizedKey = 'resized_w128_h256_$url';
      final otherSizeKey = 'resized_w96_h96_$url';
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      final root = Directory.systemTemp.createTempSync('fqapp_reader_retry_');
      messenger.setMockMethodCallHandler(pathProvider, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(pathProvider, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        await root.delete(recursive: true);
      });

      var requests = 0;
      final transport = MockClient((request) async {
        expect(request.url.toString(), url);
        requests++;
        return http.Response.bytes(
          _healthyPng,
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      addTearDown(transport.close);
      final cache = await tester.runAsync(() async {
        final cache = PosterCache.withConfig(
          Config(
            'test_images',
            repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
            fileService: HttpFileService(httpClient: transport),
          ),
        );
        await cache.putFile(
          url,
          fromResizedCache ? _healthyPng : _brokenPng,
          fileExtension: 'png',
        );
        if (fromResizedCache) {
          await cache.putFile(
            url,
            _brokenPng,
            key: resizedKey,
            fileExtension: 'png',
          );
        }
        await cache.putFile(url, _healthyPng, key: otherSizeKey);
        return cache;
      });
      expect(cache, isNotNull);

      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 300,
                child: ReaderIllustration(
                  image: ChapterImage(url: url),
                  cacheManager: cache,
                  maxDecodeWidth: width,
                  maxDecodeHeight: height,
                ),
              ),
            ),
          ),
        ),
      );

      final retry = find.text('重试插图');
      await _waitFor(tester, () => retry.evaluate().isNotEmpty);
      expect(requests, 0);
      await tester.runAsync(() => tester.tap(find.text('复制诊断')));
      await _waitFor(tester, () => find.text('已复制诊断').evaluate().isNotEmpty);
      expect(copied, contains(AppBuildInfo.label));
      expect(copied, contains('尝试次数：1'));
      expect(copied, contains('地址后缀提示：PNG'));
      expect(copied, contains(fromResizedCache ? '缩放缓存：' : '原图缓存：'));
      expect(copied, contains('未过期（PNG，11 B）'));
      expect(copied, isNot(contains('sig=')));
      expect(copied, isNot(contains('images.example.test')));
      expect(copied, isNot(contains(root.path)));
      expect(requests, 0);

      await tester.runAsync(() => tester.tap(retry));
      await _waitFor(
        tester,
        () => tester
            .widgetList<RawImage>(find.byType(RawImage))
            .any((raw) => raw.image != null),
      );
      expect(requests, 1);
      expect(retry, findsNothing);

      await tester.runAsync(() async {
        final replacement = await cache!.getFileFromCache(url);
        expect(await replacement!.file.readAsBytes(), _healthyPng);
        expect(await cache.getFileFromCache(resizedKey), isNull);
        expect(await cache.getFileFromCache(otherSizeKey), isNotNull);
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => cache!.dispose().timeout(const Duration(seconds: 10)),
      );
    });
  }
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  final timer = Stopwatch()..start();
  while (!ready() && timer.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}
