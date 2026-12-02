import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/about_page.dart';
import 'package:fqapp/services/app_build_info.dart';

void main() {
  test('about page version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml must declare a version');
    final expected =
        '${match!.group(1)}.${match.group(2)}.${match.group(3)} '
        '(${match.group(4)})';
    expect(AboutPage.versionText, expected);
  });

  test('build identity includes the channel and a valid short source SHA', () {
    final expectedChannel = switch (const String.fromEnvironment(
      'FQAPP_BUILD_CHANNEL',
      defaultValue: 'local',
    )) {
      'release' => '正式版',
      'preview' => '预览版',
      'ci' => 'CI 构建',
      'experimental' => '实验版',
      'local' => '本地构建',
      _ => '渠道未知',
    };
    expect(
      AppBuildInfo.label,
      startsWith('${AppBuildInfo.version} · $expectedChannel'),
    );
    const revision = String.fromEnvironment('FQAPP_BUILD_SHA');
    final validRevision = RegExp(r'^[a-fA-F0-9]{7,40}$').hasMatch(revision);
    expect(
      AppBuildInfo.shortRevision,
      validRevision ? revision.substring(0, 7).toLowerCase() : null,
    );
  });
}
