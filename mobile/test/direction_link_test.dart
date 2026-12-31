import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/direction_link.dart';
import 'package:mvtool/editor/music_plan.dart';
import 'package:mvtool/model.dart';

void main() {
  final p = <String, dynamic>{
    'settings': {'width': 1080, 'height': 1920},
    'next_id': 4,
    'media': <Json>[],
    'scenes': [
      {'duration_ms': 13000},
    ],
    'lyrics': [
      {'start_ms': 1300, 'end_ms': 5000, 'text': 'one'},
      {'start_ms': 5400, 'end_ms': 12000, 'text': 'two'},
    ],
  };
  final plan = MusicPlan()
    ..marks.addAll([2900, 4100, 7000])
    ..layouts['1300'] = 'diagonal';
  test('out-of-order partial images preserve music, lyrics, timing and original project', () {
    final groups = directionSpans(p, plan);
    final output = assembleDirection(p, groups, {'002-B': 'last.png', '001-C': 'right.png', '001-A': 'left.png'});
    expect(output.lyrics, p.lyrics);
    expect(output.totalMs, 13000);
    expect(output.scenes[1]['regions'], hasLength(3));
    final frames = output.scenes[1]['cells'] as List;
    expect(frames[1]['media'], isNull);
    expect(frames[2]['entrance']['start_ms'], 2800);
    expect(output.mediaById(frames[2]['media'])!['path'], 'right.png');
    expect(output.sceneStart(3), 7000);
    expect(p.media, isEmpty);
    expect(() => assembleDirection(p, groups, {'404-A': 'x'}), throwsFormatException);
  });
  test('same project reuses ID and refuses stale plans', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final dir = await Directory('${root.path}/1740000000000').create();
    await File('${dir.path}/project.mvproj').writeAsString(jsonEncode(p));
    final meta = File('${dir.path}/meta.json');
    await meta.writeAsString(jsonEncode({'music_plan': plan.encode(), 'name': 'song'}));
    final data = await exportDirection(dir, p, plan, 'song');
    expect(data.containsKey('width') || data.containsKey('height'), isFalse);
    expect((await exportDirection(dir, p, plan, 'song'))['plan_id'], data['plan_id']);
    final transfer = {
      'plan_id': data['plan_id'],
      'pictures': {'001-A': 'a.png'},
    };
    final (made, missing) = await importDirection(root, transfer);
    expect(made.path, isNot(dir.path));
    final edit = jsonDecode(await File('${made.path}/project.mvproj').readAsString()) as Json;
    expect((edit.width, edit.height), (1080, 1920));
    expect(missing, greaterThan(0));
    await meta.writeAsString(jsonEncode({'music_plan': MusicPlan().encode()}));
    await expectLater(importDirection(root, transfer), throwsFormatException);
  });

  test('manual handoff keeps both revisions and reuses an unchanged plan', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final origin = await Directory('${root.path}/1740000000000').create();
    final session = DirectionSession(origin);
    final marks = MusicPlan();
    final one = await session.publish(p, marks, 'song');
    final same = await session.publish(p, marks, 'song');
    expect(same, one);
    marks.marks.add(2000);
    final next = await session.publish(p, marks, 'song');
    expect(next['plan_id'], isNot(one['plan_id']));
    expect(next['previous_plan'], one['plan_id']);
    expect(next['family_id'], one['family_id']);
    expect(origin.listSync(), isEmpty);
    for (final rev in [one, next]) {
      await importDirection(root, {
        'plan_id': rev['plan_id'],
        'pictures': {'001-A': 'a.png'},
      });
    }
    expect(directionName('음악 연출 · 봄/비.mp3', 47), '봄_비_연출_47장.json');
  });
}
