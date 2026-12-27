import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/update_release.dart';

Map<String, dynamic> release(String version) => {
  'tag_name': 'v$version',
  'draft': false,
  'prerelease': false,
  'assets': [
    {'name': 'SHA256SUMS.txt'},
    {
      'name': 'MVTool-$version.apk',
      'size': 123456,
      'digest': 'sha256:${'a' * 64}',
      'browser_download_url': 'https://github.com/stockYandere/mvtool-mobile/releases/download/v$version/MVTool-$version.apk',
    },
  ],
};

void main() {
  test('orders stable versions numerically and ignores current, older or preview builds', () {
    expect(UpdateRelease.parse(release('0.1.20'), '0.1.19')!.name, 'MVTool-0.1.20.apk');
    expect(UpdateRelease.parse(release('0.1.20'), '0.1.9')!.size, 123456);
    expect(UpdateRelease.parse(release('0.2.0'), '0.1.99')!.version, '0.2.0');
    expect(UpdateRelease.parse(release('0.1.20'), '0.1.20'), isNull);
    expect(UpdateRelease.parse(release('0.1.19'), '0.1.20'), isNull);
    expect(UpdateRelease.parse(release('0.1.99'), '1.0.0'), isNull);
    for (final key in ['draft', 'prerelease']) {
      expect(UpdateRelease.parse(release('0.1.21')..[key] = true, '0.1.20'), isNull);
    }
  });
  test('fails closed on unexpected download URL, size, or digest', () {
    for (final invalid in <String, Object>{'size': 0, 'browser_download_url': 'https://example.org/file.apk', 'digest': 'sha256:bad'}.entries) {
      final data = release('0.2.0');
      (data['assets'] as List).last[invalid.key] = invalid.value;
      expect(() => UpdateRelease.parse(data, '0.1.20'), throwsFormatException);
    }
  });
  test('downloads only through allowed HTTPS redirects and rejects truncated bytes', () async {
    final dir = await Directory.systemTemp.createTemp('mvtool-test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/test.apk');
    const update = UpdateRelease('0.1.21', 4, 'unused');
    final progress = <int>[];
    await update.download(_Client('https://release-assets.githubusercontent.com/assets/file.apk'), file, progress.add);
    expect(await file.readAsBytes(), [1, 2, 3, 4]);
    expect(progress.last, 100);
    for (final url in ['http://github.com/file.apk', 'https://fake.example/file.apk']) {
      await expectLater(update.download(_Client(url), file, progress.add), throwsA(isA<HttpException>()));
    }
    await expectLater(const UpdateRelease('0.1.21', 5, 'unused').download(_Client(null), file, progress.add), throwsFormatException);
  });
}

class _Client implements HttpClient {
  _Client(this.location);
  String? location;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final next = _Request(location);
    location = null;
    return next;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.location);
  final String? location;
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => _Response(location);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.location);
  final String? location;
  @override
  bool get isRedirect => location != null;
  @override
  int get statusCode => isRedirect ? 302 : 200;
  @override
  HttpHeaders get headers => _Headers(location);
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.fromIterable([
        [1, 2],
        [3, 4],
      ]).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  _Headers(this.location);
  final String? location;
  @override
  String? value(String name) => location;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
