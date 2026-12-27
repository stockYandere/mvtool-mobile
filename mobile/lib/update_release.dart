import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _repo = 'stockYandere/mvtool-mobile';
final _version = RegExp(r'^\d+\.\d+\.\d+$');
const _timeout = Duration(seconds: 18);

class UpdateRelease {
  const UpdateRelease(this.version, this.size, this.digest);
  final String version;
  final int size;
  final String digest;
  String get name => 'MVTool-$version.apk';
  Uri get url => Uri.https('github.com', '/$_repo/releases/download/v$version/$name');

  static UpdateRelease? parse(Map<String, dynamic> data, String installed) {
    if (data['draft'] == true || data['prerelease'] == true) return null;
    final tag = data['tag_name'] as String;
    if (!tag.startsWith('v') || !_version.hasMatch(tag.substring(1)) || !_version.hasMatch(installed)) {
      throw const FormatException('Unexpected version');
    }
    final version = tag.substring(1);
    final current = installed.split('.').map(int.parse).toList();
    final next = version.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (next[i] < current[i]) return null;
      if (next[i] > current[i]) break;
      if (i == 2) return null;
    }
    final asset = (data['assets'] as List).cast<Map>().singleWhere((item) => item['name'] == 'MVTool-$version.apk');
    final sha = RegExp(r'^sha256:([a-f0-9]{64})$').firstMatch(asset['digest'] as String? ?? '');
    final size = asset['size'] as int;
    if (sha == null || size <= 0 || size > 256 * 1024 * 1024) throw const FormatException('Invalid APK metadata');
    final release = UpdateRelease(version, size, sha.group(1)!);
    if (asset['browser_download_url'] != release.url.toString()) throw const FormatException('Unexpected release source');
    return release;
  }

  static HttpClient client() => HttpClient()
    ..userAgent = 'MVTool-Android'
    ..connectionTimeout = const Duration(seconds: 8);

  static Future<UpdateRelease?> latest(String installed) async {
    final http = client();
    try {
      final request = await http.getUrl(Uri.https('api.github.com', '/repos/$_repo/releases/latest'));
      request.followRedirects = false;
      request.headers.set('Accept', 'application/vnd.github+json');
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) throw HttpException('GitHub ${response.statusCode}');
      final body = await response.transform(utf8.decoder).join().timeout(_timeout);
      return parse(jsonDecode(body) as Map<String, dynamic>, installed);
    } finally {
      http.close(force: true);
    }
  }

  Future<void> download(HttpClient http, File file, void Function(int) progress) async {
    var uri = url;
    for (var i = 0; i < 5; i++) {
      final request = await http.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close().timeout(_timeout);
      if (response.isRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null) throw const HttpException('Missing asset location');
        uri = uri.resolve(location);
        if (uri.scheme != 'https' ||
            uri.userInfo.isNotEmpty ||
            uri.port != 443 ||
            !const {'github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com'}.contains(uri.host)) {
          throw const HttpException('Unexpected asset location');
        }
        await response.drain<void>().timeout(_timeout);
        continue;
      }
      if (response.statusCode != 200) throw HttpException('GitHub ${response.statusCode}');
      var bytes = 0;
      var last = -1;
      final sink = file.openWrite();
      try {
        await sink.addStream(
          response.timeout(_timeout).map((chunk) {
            bytes += chunk.length;
            if (bytes > size) throw const FormatException('Oversized APK');
            final percent = bytes * 100 ~/ size;
            if (percent != last) progress(last = percent);
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      if (bytes != size) throw const FormatException('Incomplete APK');
      return;
    }
    throw const HttpException('Too many redirects');
  }
}
