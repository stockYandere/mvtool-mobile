import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/pickers/subtitle_page.dart';

void main() {
  test('Download shows only direct SRT files, ordered by modification time', () async {
    final dir = await Directory.systemTemp.createTemp('mvtool-download-');
    addTearDown(() => dir.delete(recursive: true));
    final newest = await File('${dir.path}/한글 #2.SRT').writeAsString('test');
    final oldest = await File('${dir.path}/aaa.srt').writeAsString('test');
    await oldest.setLastModified(DateTime(2020));
    await File('${dir.path}/other.srt.txt').create();
    final other = await Directory('${dir.path}/srtReal').create();
    await File('${other.path}/nested.srt').create();
    await Directory('${dir.path}/folder.srt').create();
    await Link('${dir.path}/linked.srt').create(oldest.path);

    final files = await downloadedSubtitles(dir);
    expect(files.map((file) => file.name), ['한글 #2.SRT', 'aaa.srt']);
    expect(File.fromUri(Uri.parse(files.first.uri)).path, newest.path);
    await newest.delete();
    expect((await downloadedSubtitles(dir)).single.name, 'aaa.srt');
  });
}
