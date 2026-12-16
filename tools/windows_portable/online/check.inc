  // Only used in the lab overlay on pinned source checkouts. The native
  // helper independently fetches the signed envelope and binds both builds.
  static Future<List<int>> _manifest(int next, String archive) async {
    const tag = String.fromEnvironment('FQ_LAB_TAG');
    if (!RegExp(r'^win-online-lab-[0-9]+$').hasMatch(tag)) {
      throw const FormatException();
    }
    var uri = Uri.https('github.com',
      '/liaman-li/novel-sound/releases/download/$tag/$next-$archive.signed');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      for (var i = 0; i < 3; i++) {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        final response = await request.close().timeout(const Duration(seconds: 20));
        if (response.isRedirect) {
          final destination = uri.resolve(response.headers.value('location')!);
          if (destination.scheme != 'https' || destination.port != 443 ||
              destination.userInfo.isNotEmpty ||
              destination.host != 'release-assets.githubusercontent.com') {
            throw const FormatException();
          }
          await response.drain<void>().timeout(const Duration(seconds: 10));
          uri = destination;
          continue;
        }
        if (response.statusCode != 200 || response.contentLength > 65536) {
          throw const FormatException();
        }
        final bytes = <int>[];
        await for (final chunk in response.timeout(const Duration(seconds: 15))) {
          if (bytes.length + chunk.length > 65536) throw const FormatException();
          bytes.addAll(chunk);
        }
        return bytes;
      }
      throw const FormatException();
    } finally {
      client.close(force: true);
    }
  }
