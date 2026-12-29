import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/direction_link.dart';
import 'package:mvtool/editor/export_sheet.dart';
import 'package:mvtool/model.dart';

void main() {
  final rows = [
    {'start_ms': 900, 'end_ms': 1500, 'text': '처음'},
    {'start_ms': 2100, 'end_ms': 3000, 'text': '두 줄\n가사'},
    {'start_ms': 4900, 'end_ms': 6500, 'text': ''},
    {'start_ms': 6500, 'end_ms': 8000, 'text': '끝'},
  ];
  test('chosen video size overrides image dimensions and preserves original framing', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final transfer = <String, dynamic>{
      'pictures': {'4-A': 'last.jpg', '2-A': 'first.png'},
      'sizes': {
        '4-A': [1536, 1024],
        '2-A': [832, 1216],
      },
    };
    final (dir, missing) = await importStoryboard(root, transfer, storyboardCues(rows, 4), aspect: aspects.first);
    final p = jsonDecode(await File('${dir.path}/project.mvproj').readAsString()) as Json;
    final meta = jsonDecode(await File('${dir.path}/meta.json').readAsString()) as Json;
    expect(meta['original_size'], isNot(true));
    expect(meta['aspect'], [1080, 1920]);
    expect(meta['thumb'], 'first.png');
    expect((p.width, p.height), (1080, 1920));
    expect(outputSize(p, 1080), (1080, 1920));
    expect(missing, 2);
    expect(p.totalMs, 8000);
    expect(p.lyrics, [rows[0], rows[1], rows[3]]);
    expect(p.scenes.map((s) => s['duration_ms']), [900, 1200, 900, 1900, 1600, 1500]);
    expect(p.scenes[1]['cells'][0]['media'], isNull);
    expect(p.scenes[4]['cells'][0]['media'], isNull);
    expect(p.scenes.last['cells'][0]['fit'], 'Contain');
    expect(p.mediaById(p.scenes.last['cells'][0]['media'])!['path'], 'last.jpg');
    expect(p.audio, isNull);
  });
  test('standalone import uses each preset without needing original dimensions', () async {
    for (final aspect in aspects) {
      final root = await Directory.systemTemp.createTemp();
      addTearDown(() => root.delete(recursive: true));
      final (dir, _) = await importStoryboard(root, {'pictures': {'1-A': 'original.png'}}, storyboardCues(rows, 4), aspect: aspect);
      final p = jsonDecode(await File('${dir.path}/project.mvproj').readAsString()) as Json;
      expect(outputSize(p, 1080), (aspect.$2, aspect.$3));
      expect(p.media.single['path'], 'original.png');
    }
  });
  test('legacy set SRT cannot silently shift cut numbers', () {
    expect(() => storyboardCues(rows, 3), throwsFormatException);
    expect(() => storyboardCues([rows[1], rows[0]], 2), throwsFormatException);
    expect(() => storyboardCues([null], 1), throwsFormatException);
    expect(storyboardCues(rows, 4), rows);
  });
}
