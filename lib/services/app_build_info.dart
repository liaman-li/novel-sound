abstract final class AppBuildInfo {
  // Kept in sync with pubspec.yaml by test/about_version_test.dart.
  static const version = '1.0.207 (212)';
  static const _channel = String.fromEnvironment(
    'FQAPP_BUILD_CHANNEL',
    defaultValue: 'local',
  );
  static const _revision = String.fromEnvironment('FQAPP_BUILD_SHA');

  static final channelLabel = switch (_channel) {
    'release' => '正式版',
    'preview' => '预览版',
    'ci' => 'CI 构建',
    'experimental' => '实验版',
    'local' => '本地构建',
    _ => '渠道未知',
  };

  static final shortRevision =
      RegExp(r'^[a-fA-F0-9]{7,40}$').hasMatch(_revision)
      ? _revision.substring(0, 7).toLowerCase()
      : null;

  static final label = [
    version,
    channelLabel,
    if (shortRevision != null) shortRevision!,
  ].join(' · ');
}
