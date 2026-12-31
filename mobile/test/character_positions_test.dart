import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/character_positions.dart';
import 'package:mvtool/editor/direction_link.dart';
import 'package:mvtool/editor/music_plan.dart';
import 'package:mvtool/model.dart';
import 'package:mvtool/theme.dart';

void main() {
  final project = <String, dynamic>{
    'media': <Json>[],
    'scenes': [
      {'duration_ms': 9000},
    ],
    'lyrics': [
      {'start_ms': 0, 'end_ms': 4000, 'text': 'first'},
      {'start_ms': 4400, 'end_ms': 9000, 'text': 'second'},
    ],
  };

  test('preserve sparse slots by time, copy independently and clear on mark deletion', () {
    final plan = MusicPlan({
      'marks_ms': [2000],
      'layouts': <String, dynamic>{},
    });
    expect(plan.encode().containsKey('character_positions'), isFalse);
    plan.place(0, 1, characterPoint(-1, 2));
    plan.place(0, 3, characterPoint(.3333, .5));
    plan.copyPositions(0, 2000);
    plan.place(2000, 1, null);
    final restored = MusicPlan(jsonDecode(jsonEncode(plan.encode())) as Json);
    expect(restored.positionsAt(0)[1], (x: .035, y: .965));
    expect(restored.positionsAt(2000)[3], (x: .333, y: .5));
    expect(restored.positionsAt(2000).containsKey(1), isFalse);
    restored.removeMark(2000);
    expect(restored.positionsAt(2000), isEmpty);
  });

  test('position changes preserve board ID and export only marked frame positions', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final plan = MusicPlan()..marks.add(2000);
    final before = await exportDirection(dir, project, plan, 'song');
    plan.place(2000, 2, characterPoint(.9, .5));
    final after = await exportDirection(dir, project, plan, 'song');
    expect(after['plan_id'], before['plan_id']);
    expect(after['groups'][0]['frames'][0].containsKey('character_positions'), isFalse);
    expect(after['groups'][0]['frames'][1]['character_positions'], {
      '2': {'x': .9, 'y': .5},
    });
    expect(positionFrames(project, plan).map((f) => f.time), [0, 2000, 4400]);
  });

  testWidgets('phone editor starts automatic, places individuals and copies the previous exported frame', (tester) async {
    tester.view.physicalSize = const Size(340, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final plan = MusicPlan()..marks.add(2000);
    int at = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: CharacterPositionEditor(frames: positionFrames(project, plan), initialTime: 0, plan: plan, onSeek: (t) => at = t, onSave: () => true),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('캐릭터 추가'));
    expect(find.text('자동'), findsOneWidget);
    expect(plan.positionsAt(0), isEmpty);
    await tap(find.text('오른쪽'));
    await tap(find.text('C1'));
    final grid = find.byKey(const ValueKey('position-grid'));
    expect(tester.getSize(grid).aspectRatio, 1);
    await tap(grid);
    expect(plan.positionsAt(0), {1: (x: .5, y: .5), 2: (x: .9, y: .5)});
    await tap(find.byTooltip('다음 컷'));
    expect(at, 2000);
    expect(find.text('자동'), findsOneWidget);
    await tap(find.text('이전 컷 복사'));
    await tap(find.text('왼쪽'));
    expect(plan.positionsAt(2000)[1]?.x, .1);
    expect(plan.positionsAt(0)[1]?.x, .5);
    expect(plan.positionsAt(2000)[2]?.x, .9);
    await tap(find.text('C1 해제'));
    expect(plan.positionsAt(2000).keys, [2]);
    await tap(find.text('자동 위치'));
    expect(plan.positionsAt(2000), isEmpty);
    expect(find.text('자동'), findsOneWidget);
    await tap(find.byTooltip('다음 컷'));
    expect(at, 4400);
  });
}
