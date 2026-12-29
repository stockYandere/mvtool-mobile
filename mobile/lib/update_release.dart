import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _repo = 'stockYandere/mvtool-mobile';
final _version = RegExp(r'^\d+\.\d+\.\d+$');
const _timeout = Duration(seconds: 18);

// The host must update last: Android can terminate it during replacement.
enum LinkedApp {
  storyboard('MV Storyboard', 'com.stockyandere.mvstoryboard', 'mv-storyboard'),
  pocket('NAI Pocket', 'com.example.novelaiaccount.r', 'nai-pocket'),
  tool('MVTool', 'io.github.stockyandere.mvtool', 'mvtool-mobile');

  const LinkedApp(this.label, this.package, this.id);
  final String label, package, id;

  Uri get feed => this == LinkedApp.tool
      ? Uri.https('api.github.com', '/repos/$_repo/releases/latest')
      : Uri.https('raw.githubusercontent.com', '/stockYandere/myapps/main/apps/$id/latest.json');
}

class UpdateRelease {
  const UpdateRelease(this.version, this.size, this.digest, {this.app = LinkedApp.tool, this.code});
  final LinkedApp app;
  final String version;
  final int size;
  final String digest;
  final int? code;
  String get _slug => version.replaceAll('(R)', 'R');
  String get name => switch (app) {
    LinkedApp.tool => 'MVTool-$version.apk',
    LinkedApp.storyboard => 'MV-Storyboard-$version.apk',
    LinkedApp.pocket => 'NAI-Pocket-$_slug.apk',
  };
  Uri get url => switch (app) {
    LinkedApp.tool => Uri.https('github.com', '/$_repo/releases/download/v$version/$name'),
    LinkedApp.storyboard => Uri.https('raw.githubusercontent.com', '/stockYandere/myapps/main/apps/mv-storyboard/$name'),
    LinkedApp.pocket => Uri.https('github.com', '/stockYandere/myapps/releases/download/nai-pocket-v$_slug/$name'),
  };

  static UpdateRelease? companion(LinkedApp app, Map<String, dynamic> data, int installedCode) {
    if (app == LinkedApp.tool || data['app'] != app.id || data['packageName'] != app.package) {
      throw const FormatException('Wrong companion');
    }
    final code = data['versionCode'] as int;
    final version = data['versionName'] as String;
    final size = data['size'] as int;
    final digest = data['sha256'] as String;
    final validVersion = app == LinkedApp.pocket ? RegExp(r'^\d+\.\d+\.\d+\(R\)$') : _version;
    if (code <= 0 || !validVersion.hasMatch(version) || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) || size <= 0 || size > 256 * 1024 * 1024) {
      throw const FormatException('Invalid companion metadata');
    }
    final release = UpdateRelease(version, size, digest, app: app, code: code);
    if (data['apkUrl'] != release.url.toString()) throw const FormatException('Unexpected release source');
    return code > installedCode ? release : null;
  }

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

  static Future<UpdateRelease?> latest(String installed, {LinkedApp app = LinkedApp.tool, int installedCode = 0}) async {
    final http = client();
    try {
      final request = await http.getUrl(app.feed).timeout(_timeout);
      request.followRedirects = false;
      if (app == LinkedApp.tool) request.headers.set('Accept', 'application/vnd.github+json');
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) throw HttpException('GitHub ${response.statusCode}');
      final body = await response.transform(utf8.decoder).join().timeout(_timeout);
      final data = jsonDecode(body) as Map<String, dynamic>;
      return app == LinkedApp.tool ? parse(data, installed) : companion(app, data, installedCode);
    } finally {
      http.close(force: true);
    }
  }

  Future<void> download(HttpClient http, File file, void Function(int) progress) async {
    var uri = url;
    for (var i = 0; i < 5; i++) {
      final request = await http.getUrl(uri).timeout(_timeout);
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
