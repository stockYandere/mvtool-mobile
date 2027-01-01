import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/timeline.dart';
import 'package:mvtool/editor/photo_tray.dart';
import 'package:mvtool/editor/timeline_snap.dart';
import 'package:mvtool/editor/tool_layout.dart';
import 'package:mvtool/editor/tool_layout_page.dart';
import 'package:mvtool/editor/tools.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/model.dart';

Json _fixture() => {
  'settings': {
    'default_transition': {'kind': 'None', 'duration_ms': 400},
  },
  'media': <Json>[],
  'overlays': <Json>[],
  'lyrics': <Json>[],
  'scenes': [
    for (var i = 1; i <= 4; i++)
      {
        'id': i,
        'duration_ms': 2000,
        'cells': [{'media': i}],
        'template': 'Single',
        'transition': {'kind': 'None', 'duration_ms': 0},
      },
  ],
};

class _Recorder implements Engine {
  final calls = <(String, Json)>[];

  @override
  Future<Json> call(String op, [Map<String, Object?> args = const {}]) async {
    calls.add((op, copyJson(args)));
    return {'result': op == 'split' ? 1 : null};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('main filter follows individual timeline photos and keeps separate adjustments', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    p.settings['look'] = {'filter': 'None', 'strength': 1.0, 'brightness': 0.0, 'contrast': 0.0, 'saturation': 0.0, 'warmth': 0.0};
    p.scenes[0]['cells'] = <Json>[];
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.seek(2500);
    late Tools tools;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      tools = Tools(c, () => context);
      return const Scaffold();
    })));
    tools.items().singleWhere((item) => item.code == ToolCode.look).onTap();
    await tester.pumpAndSettle();
    expect(find.text('사진 1 / 3 · 개별 필터'), findsOneWidget);
    expect(c.playhead.value, 2500);
    await tester.tap(find.text('흑백'));
    await tester.pumpAndSettle();
    expect(engine.calls.single.$1, 'set_photo_look');
    expect(engine.calls.single.$2['scene'], 1);
    expect(engine.calls.single.$2['look']['filter'], 'Mono');
    await tester.tap(find.byTooltip('다음 사진'));
    await tester.pumpAndSettle();
    expect(c.project.sceneAt(c.playhead.value), 2);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '원본')).selected, isTrue);
    await tester.tap(find.text('빈티지'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$2['scene'], 2);
    expect(engine.calls.last.$2['look']['filter'], 'Vintage');
    await tester.tap(find.byTooltip('이전 사진'));
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '흑백')).selected, isTrue);
    await tester.tap(find.text('초기화'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$2['scene'], 1);
    expect(engine.calls.last.$2['look']['filter'], 'None');
    expect(engine.calls.every((call) => call.$1 == 'set_photo_look'), isTrue);
    await tester.tap(find.text('완료'));
    await tester.pumpAndSettle();
  });

  for (final left in [true, false]) {
    testWidgets('SRT edge stops exactly at the adjacent cue through gaps (left=$left)', (tester) async {
      final engine = _Recorder();
      final p = _fixture();
      p.lyrics.addAll([
        {'start_ms': 0, 'end_ms': 1223, 'text': 'A'},
        {'start_ms': 2250, 'end_ms': 3750, 'text': 'B'},
        {'start_ms': 4641, 'end_ms': 7000, 'text': 'C'},
      ]);
      final c = EditorController(engine, Directory.systemTemp, p);
      addTearDown(c.dispose);
      c.select(Sel.lyric, lyric: 1);
      c.seek(3000);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
      final finger = await tester.startGesture(Offset(400 + (left ? -37.5 : 37.5), 145));
      await finger.moveBy(Offset(left ? -35 : 35, 0));
      await tester.pump(const Duration(milliseconds: 90));
      await finger.moveBy(Offset(left ? -150 : 150, 0));
      await finger.up();
      await tester.pump();
      final expected = [for (final line in p.lyrics) copyJson(line)];
      expected[1][left ? 'start_ms' : 'end_ms'] = left ? 1223 : 4641;
      expect(engine.calls.last.$1, 'set_lyrics');
      expect(engine.calls.last.$2['lyrics'], expected);
      c.seek(left ? 0 : 8000);
      final tools = Tools(c, () => tester.element(find.byType(Timeline)));
      if (left) {
        await tools.lyricStartHere();
      } else {
        await tools.lyricEndHere();
      }
      expect(engine.calls.last.$2['lyrics'], expected);
    });
  }

  test('custom layouts ignore stale IDs and include newly available tools once', () {
    final layout = ToolLayout.read(ToolGroup.photo, {
      'photo': {
        'visible': ['split', 'split', 'obsolete'],
        'stored': ['delete', 'split'],
      },
    });
    expect(layout.visible.first, ToolCode.split);
    expect(layout.stored, [ToolCode.delete]);
    expect([...layout.visible, ...layout.stored], unorderedEquals(ToolGroup.photo.defaults));
  });

  testWidgets('tool editor reorders, stores, restores and resets just the current group', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Json saved = {};
    await tester.pumpWidget(
      MaterialApp(
        home: ToolLayoutPage(initial: {}, save: (value) async {
          saved = copyJson(value);
        }),
      ),
    );
    final start = tester.getCenter(find.text('삭제'));
    final end = tester.getCenter(find.text('사진 교체'));
    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 650));
    await drag.moveTo(end);
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    ToolLayout read(ToolGroup g) => ToolLayout.read(g, saved);
    expect(read(ToolGroup.photo).visible.first, ToolCode.delete);
    await tester.tap(find.text('사진 교체'));
    await tester.pumpAndSettle();
    expect(read(ToolGroup.photo).stored, [ToolCode.replace]);
    await tester.tap(find.text('음악'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('분할'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('사진'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('사진 교체'));
    await tester.pumpAndSettle();
    expect(read(ToolGroup.photo).visible.last, ToolCode.replace);
    await tester.tap(find.text('이 탭 초기화'));
    await tester.pumpAndSettle();
    expect(read(ToolGroup.photo).visible, ToolGroup.photo.defaults);
    expect(read(ToolGroup.music).stored, [ToolCode.split]);
  });

  testWidgets('photo toolbar starts with replace and delete and omits stored actions', (tester) async {
    final c = EditorController(_Recorder(), Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 360,
      child: ListenableBuilder(listenable: c, builder: (context, _) => ToolBar(tools: Tools(c, () => context))),
    ))));
    expect(find.text('사진 교체').hitTestable(), findsOneWidget);
    expect(find.text('삭제').hitTestable(), findsOneWidget);
    c.toolLayouts = {
      'photo': {
        'visible': ['look'],
        'stored': ['replace', 'delete'],
      },
    };
    c.select(Sel.scene, scene: 1);
    await tester.pump();
    expect(find.text('사진 교체'), findsNothing);
    expect(find.text('삭제'), findsNothing);
    expect(find.text('수납함'), findsNothing);
    expect(tester.getCenter(find.text('필터')).dx, lessThan(tester.getCenter(find.text('분할')).dx));
  });

  testWidgets('hidden and unavailable tools leave no slots when a project changes', (tester) async {
    final project = _fixture();
    project['scenes'] = <Json>[];
    final c = EditorController(_Recorder(), Directory.systemTemp, project);
    addTearDown(c.dispose);
    c.toolLayouts = {
      'main': {
        'visible': ['photos', 'sync', 'mainStyle', 'autoSync', 'order', 'sticker'],
        'stored': ['layout', 'music', 'mainLyrics', 'text', 'look', 'transitions', 'frame', 'font'],
      },
    };
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 360,
      child: ListenableBuilder(listenable: c, builder: (context, _) => ToolBar(tools: Tools(c, () => context))),
    ))));
    for (final label in ['전체 싱크', '자동 맞춤', '배치', '순서', '전체 전환', '음악']) {
      expect(find.text(label), findsNothing);
    }
    for (final label in ['사진', '자막 모양', '스티커']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(find.descendant(of: find.byType(ToolBar), matching: find.byType(InkWell)), findsNWidgets(3));
    c.project = _fixture();
    c.deselect();
    await tester.pump();
    expect(find.text('전체 싱크'), findsOneWidget);
    expect(find.text('자동 맞춤'), findsOneWidget);
    expect(find.text('배치'), findsNothing);
    expect(find.text('전체 전환'), findsNothing);
    c.project = project;
    c.deselect();
    await tester.pump();
    expect(find.text('전체 싱크'), findsNothing);
    expect(find.text('스티커').hitTestable(), findsOneWidget);
  });

  testWidgets('a legacy gap layout keeps just the four actions with one fill button', (tester) async {
    final project = _fixture();
    project.scenes[1]['cells'] = <Json>[];
    final c = EditorController(_Recorder(), Directory.systemTemp, project);
    addTearDown(c.dispose);
    const kept = [ToolCode.fill, ToolCode.split, ToolCode.layout, ToolCode.transition, ToolCode.replace, ToolCode.gapDelete];
    c.toolLayouts = {
      'gap': ToolLayout(kept, ToolGroup.gap.defaults.where((code) => !kept.contains(code)).toList()).toJson(),
    };
    c.select(Sel.scene, scene: 1);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 360,
      child: Builder(builder: (context) => ToolBar(tools: Tools(c, () => context))),
    ))));
    expect(find.text('등장'), findsNothing);
    expect(find.text('사진 교체'), findsNothing);
    for (final label in ['사진 넣기', '분할', '배치', '빈 곳 없애기']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(find.byType(Scrollable), findsNothing);
    expect(tester.getSize(find.byType(ToolBar)).height, 44);
    expect(ToolGroup.gap.defaults, [ToolCode.fill, ToolCode.split, ToolCode.layout, ToolCode.gapDelete]);
  });

  test('single-photo gap replacement migrates without restoring hidden actions', () {
    final layout = ToolLayout.read(ToolGroup.gap, {
      'gap': {
        'visible': ['layout', 'replace', 'gapDelete', 'motion'],
        'stored': ['fill', 'split', 'entrance'],
      },
    });
    expect(layout.visible, [ToolCode.layout, ToolCode.fill, ToolCode.gapDelete]);
    expect(layout.stored, [ToolCode.split]);
  });

  testWidgets('eight photo tools fit in two rows at 360dp in the configured order', (tester) async {
    final c = EditorController(_Recorder(), Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    const kept = [
      ToolCode.replace, ToolCode.delete, ToolCode.split, ToolCode.layout,
      ToolCode.fit, ToolCode.motion, ToolCode.rotate, ToolCode.transition,
    ];
    c.toolLayouts = {
      'photo': ToolLayout(kept, ToolGroup.photo.defaults.where((code) => !kept.contains(code)).toList()).toJson(),
    };
    c.select(Sel.scene, scene: 1);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 360,
      child: ListenableBuilder(listenable: c, builder: (context, _) => ToolBar(tools: Tools(c, () => context))),
    ))));
    expect(find.byType(Scrollable), findsNothing);
    expect(find.text('더보기'), findsNothing);
    for (final code in kept) {
      expect(find.text(code.label).hitTestable(), findsOneWidget);
    }
    final first = tester.getCenter(find.text('사진 교체'));
    final second = tester.getCenter(find.text('채우기/맞춤'));
    expect(second.dy, greaterThan(first.dy));
    expect(tester.getCenter(find.text('배치')).dy, closeTo(first.dy, 1));
    expect(tester.getCenter(find.text('전환')).dy, closeTo(second.dy, 1));
    c.select(Sel.scene, scene: 0);
    await tester.pump();
    expect(find.text('전환').hitTestable(), findsOneWidget);
    expect(find.text('회전').hitTestable(), findsOneWidget);
  });

  testWidgets('More starts at nine and only offers executable, unstored actions', (tester) async {
    final engine = _Recorder();
    final c = EditorController(engine, Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    c.toolLayouts = {
      'photo': {
        'stored': ['look'],
      },
    };
    c.select(Sel.scene, scene: 0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 360,
      child: Builder(builder: (context) => ToolBar(tools: Tools(c, () => context))),
    ))));
    expect(find.text('채우기/맞춤').hitTestable(), findsOneWidget);
    expect(find.text('회전'), findsNothing);
    await tester.tap(find.text('더보기'));
    await tester.pumpAndSettle();
    expect(find.text('회전').hitTestable(), findsOneWidget);
    expect(find.descendant(of: find.byType(GridView), matching: find.text('전환')), findsNothing);
    expect(find.text('필터'), findsNothing);
    expect(find.text('앞으로'), findsNothing);
    await tester.tap(find.text('복제'));
    await tester.pumpAndSettle();
    expect(engine.calls.single.$1, 'duplicate');
    expect(find.text('복제'), findsNothing);
  });

  test('nearest exact SRT boundary wins, even when a cut was visited first', () {
    final p = _fixture();
    p.lyrics.add({'start_ms': 2117, 'end_ms': 3419});
    final snap = TimelineSnap(p, cut: 2);
    expect(snap.resolve(2101, .05).time, 2117);
    expect(snap.resolve(3399, .05).time, 3419);
    expect(snap.resolve(4003, .05), (time: 4003, guide: null));
    expect(snap.resolve(3000, .05).guide, isNull);
    expect(snap.resolve(3399, .6).time, 3419);
    expect(snap.resolve(3398, .6).guide, isNull);
    expect(snap.resolve(3399, .05, maxMs: 3380), (time: 3380, guide: null));
  });

  test('a lyric does not catch itself, but can align with a photo or another line', () {
    final p = _fixture();
    p.lyrics.addAll([{'start_ms': 1123, 'end_ms': 1998}, {'start_ms': 2555, 'end_ms': 4000}]);
    final snap = TimelineSnap(p, lyric: 0);
    expect(snap.resolve(1128, .05).guide, isNull);
    expect(snap.resolve(1998, .05).time, 2000);
    expect(snap.resolve(2549, .05).time, 2555);
    expect(TimelineSnap(p, cut: 2).resolve(3998, .05).guide, 4000);
  });

  test('overlays and audio parts contribute real boundaries and either end can align', () {
    final p = _fixture();
    p.overlays.add({'id': 8, 'start_ms': 712, 'end_ms': 1213});
    p.media.add({'id': 1, 'duration_ms': 9000});
    p['audio'] = {
      'media': 1,
      'timeline_start_ms': 4500,
      'parts': [{'start_ms': 10, 'end_ms': 843}, {'start_ms': 2000, 'end_ms': 3600}],
    };
    final snap = TimelineSnap(p);
    expect(snap.resolve(1200, .05).time, 1213);
    expect(snap.resolve(5319, .05).time, 5333);
    expect(snap.resolve(6932, .05).time, 6933);
    expect(TimelineSnap(p, audio: true).resolve(5320, .05).guide, isNull);
    final move = TimelineSnap(p, overlayId: 8);
    expect(move.resolve(723, .05).guide, isNull);
    expect(move.resolve(1504, .05, length: 501), (time: 1499, guide: 2000));
  });

  testWidgets('selection gates transitions and the single action writes only the incoming scene', (tester) async {
    final engine = _Recorder();
    final c = EditorController(engine, Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    late Tools tools;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      tools = Tools(c, () => context);
      return const Scaffold();
    })));
    ToolItem tool(String label) => tools.items().singleWhere((item) => item.label == label);
    expect(tools.items().any((it) => it.label == '전환'), isFalse);
    expect(tool('전체 전환').enabled, isTrue);
    c.select(Sel.scene, scene: 0);
    expect(tool('전환').enabled, isTrue);
    c.select(Sel.scene, scene: 2);
    tool('전환').onTap();
    await tester.pumpAndSettle();
    expect(find.text('2번 → 3번 장면 전환'), findsOneWidget);
    await tester.tap(find.text('디졸브'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('이곳만 적용'));
    await tester.pumpAndSettle();
    final (op, args) = engine.calls.single;
    expect(op, 'set_scene');
    expect(args['index'], 2);
    expect(args['scene']['transition'], {'kind': 'Crossfade', 'duration_ms': 400});
    expect(c.project.settings['default_transition']['kind'], 'None');
    c.selectRange(1, 2);
    tool('선택 전환').onTap();
    await tester.pumpAndSettle();
    await tester.tap(find.text('2곳에 적용'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$1, 'set_scenes');
    expect(engine.calls.last.$2['from'], 1);
    expect(engine.calls.last.$2['scenes'], hasLength(2));
    c.deselect();
    tool('전체 전환').onTap();
    await tester.pumpAndSettle();
    await tester.tap(find.text('전체 적용'));
    await tester.pumpAndSettle();
    expect(engine.calls.map((e) => e.$1), ['set_scene', 'set_scenes', 'set_all_transitions']);
  });

  test('saved layouts merge visible entrance and fade actions without duplicates', () {
    final layout = ToolLayout.read(ToolGroup.photo, {
      'photo': {
        'visible': ['delete', 'entrance', 'motion', 'fadeOut'],
        'stored': ['transition', 'look'],
      },
    });
    expect(layout.visible.take(3), [ToolCode.delete, ToolCode.transition, ToolCode.motion]);
    expect(layout.visible.where((code) => code == ToolCode.transition), hasLength(1));
    expect(layout.stored, [ToolCode.look]);
    final hidden = ToolLayout.read(ToolGroup.photo, {
      'photo': {
        'stored': ['entrance', 'transition', 'fadeOut'],
      },
    });
    expect(hidden.stored, [ToolCode.transition]);
    expect(hidden.visible, isNot(contains(ToolCode.transition)));
  });

  testWidgets('first photo exposes both fades, supports cancellation and saves one edit', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final engine = _Recorder();
    final c = EditorController(engine, Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => ToolBar(tools: Tools(c, () => context))))));
    Future<void> tap(String name) async {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await tap('전환');
    expect(find.text('디졸브'), findsNothing);
    expect(find.text('사진 내부 전환'), findsOneWidget);
    await tap('페이드인');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty);
    await tap('전환');
    await tap('페이드인');
    await tester.tap(find.byTooltip('페이드아웃 길이'));
    await tester.pumpAndSettle();
    await tap('1.0초');
    await tap('이곳만 적용');
    final args = engine.calls.single.$2;
    expect(args['index'], 0);
    final shot = args['scene'];
    expect(shot['fade_in_ms'], 500);
    expect(shot['fade_out_ms'], 1000);
    expect(shot['fade_out_photo_only'], isTrue);
    expect(shot['transition'], c.project.scenes[0]['transition']);
  });

  testWidgets('editing only the connection preserves a saved full-screen fade', (tester) async {
    final engine = _Recorder();
    final c = EditorController(engine, Directory.systemTemp, _fixture());
    addTearDown(c.dispose);
    c.project.scenes[1]['fade_out_ms'] = 400;
    c.select(Sel.scene, scene: 1);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => ToolBar(tools: Tools(c, () => context))))));
    for (final label in ['전환', '디졸브', '이곳만 적용']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final shot = engine.calls.single.$2['scene'];
    expect(shot['fade_out_ms'], 400);
    expect(shot['fade_out_photo_only'], isNot(true));
    expect(shot['transition']['kind'], 'Crossfade');
  });

  testWidgets('tray tap uses selected photo even away from playhead', (tester) async {
    final engine = _Recorder();
    final p = _fixture()..['photo_tray'] = [8];
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 2);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await placeTrayPhotos(tester.element(find.byType(Scaffold)), c, [8]);
    expect(engine.calls.single.$1, 'tray_replace');
    expect(engine.calls.single.$2['target_id'], 3);
    expect(engine.calls.single.$2['media'], 8);
  });

  testWidgets('lift first swaps or inserts just one shot, sideways still selects', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}),
        ),
      ),
    );
    final mid = tester.getSize(find.byType(Timeline)).width / 2;
    c.seek(4000);
    for (final side in [0, -1, 1]) {
      final g = await tester.startGesture(Offset(mid + 150, 55));
      await tester.pump(const Duration(milliseconds: 610));
      await g.moveBy(const Offset(0, -24));
      await tester.pump();
      await g.moveTo(Offset(mid - 150 + side * 42, 45));
      await tester.pump();
      expect(c.sel, Sel.scene);
      expect(c.range, isNull);
      expect(
        find.text(
          side == 0
              ? '서로 교환'
              : side < 0
              ? '왼쪽 삽입'
              : '오른쪽 삽입',
        ),
        findsOneWidget,
      );
      await g.up();
      await tester.pump();
      expect(engine.calls.last.$1, 'drop_shot');
      expect(engine.calls.last.$2, {'from_id': 4, 'onto_id': 1, 'side': side});
    }
    final g = await tester.startGesture(Offset(mid + 150, 55));
    await tester.pump(const Duration(milliseconds: 610));
    await g.moveBy(const Offset(-300, 0));
    await g.up();
    await tester.pump();
    expect(c.range, (0, 3));
    expect(engine.calls, hasLength(3));
  });

  testWidgets('motion strength is local and fade-out also works on the last shot', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 3);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final tools = Tools(c, () => context);
              return ToolBar(tools: tools);
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('움직임'));
    await tester.pumpAndSettle();
    expect(find.text('움직임 · 이 사진'), findsOneWidget);
    await tester.tap(find.text('확대'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Slider));
    await tester.pumpAndSettle();
    await tester.tap(find.text('이 사진에 적용'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$2['index'], 3);
    final cell = engine.calls.last.$2['scene']['cells'][0];
    expect(cell['motion'], 'ZoomIn');
    expect(cell['motion_amount'], closeTo(.25, .02));
    expect(find.text('페이드아웃'), findsNothing);
    await tester.tap(find.text('전환'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('페이드아웃'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('이곳만 적용'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$2['scene']['fade_out_photo_only'], isTrue);
    expect(engine.calls.last.$2['scene']['fade_out_ms'], 500);
    expect(engine.calls.last.$2['index'], 3);
  });

  testWidgets('split selects the second half with no completion bar and restoration targets an explicit line', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    p.lyrics.addAll([
      {'start_ms': 0, 'end_ms': 2000, 'text': 'first'},
      {'start_ms': 2300, 'end_ms': 4000, 'text': 'second'},
    ]);
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 0);
    late Tools tools;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      tools = Tools(c, () => context);
      return ToolBar(tools: tools);
    }))));
    expect(tools.items().singleWhere((t) => t.code == ToolCode.duration).enabled, isFalse);
    await tester.tap(find.text('분할'));
    await tester.pumpAndSettle();
    expect(c.scene, 1);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('사진 교체').hitTestable(), findsOneWidget);
    tools.repairCue();
    await tester.pumpAndSettle();
    await tester.tap(find.text('2  second'));
    await tester.pumpAndSettle();
    expect(engine.calls.last.$1, 'repair_cue');
    expect(engine.calls.last.$2, {'photo_id': 2, 'line': 1});
  });

  for (final left in [false, true]) {
    testWidgets('a cue edge stays fixed and the adjacent instrumental can retract (left=$left)', (tester) async {
      final engine = _Recorder();
      final p = _fixture();
      p.lyrics.addAll([
        {'start_ms': 0, 'end_ms': 2000, 'text': 'a'},
        {'start_ms': 4000, 'end_ms': 6000, 'text': 'b'},
      ]);
      final c = EditorController(engine, Directory.systemTemp, p);
      addTearDown(c.dispose);
      c.select(Sel.scene, scene: left ? 0 : 2);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
      final mid = tester.getSize(find.byType(Timeline)).width / 2;
      Future<void> drag(double x) async {
        final finger = await tester.startGesture(Offset(mid + x, 50));
        for (var k = 0; k < 2; k++) {
          await finger.moveBy(Offset(left ? 28 : -28, 0));
          await tester.pump();
        }
        await finger.up();
        await tester.pump();
      }
      await drag(left ? 92 : 208);
      expect(engine.calls, isEmpty);
      c.select(Sel.scene, scene: 1);
      await tester.pump();
      await drag(left ? 108 : 192);
      expect(engine.calls.last.$1, 'trim_against_cue');
      expect(engine.calls.last.$2['edge'], left ? 2000 : 4000);
      expect(engine.calls.last.$2['photo_id'], 2);
      expect(engine.calls.last.$2['left'], left);
    });
  }

  for (final left in [false, true]) {
    testWidgets('hold then push across an empty slot on the ${left ? 'left' : 'right'} without lifting', (tester) async {
      final engine = _Recorder();
      final p = _fixture();
      p.scenes[1]['cells'] = <Json>[];
      p.scenes[1]['duration_ms'] = 200;
      final c = EditorController(engine, Directory.systemTemp, p);
      addTearDown(c.dispose);
      c.select(Sel.scene, scene: left ? 2 : 0);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
      final origin = tester.getTopLeft(find.byType(Timeline));
      final mid = tester.getSize(find.byType(Timeline)).width / 2;
      final finger = await tester.startGesture(origin + Offset(mid + (left ? 118 : 92), 50));
      Future<void> push(double dx) async {
        await finger.moveBy(Offset(left ? -dx : dx, 0));
        await tester.pump();
      }
      await push(28);
      await push(3);
      // No destructive edit before the pinch grace period ends.
      expect(engine.calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 80));
      expect(engine.calls.last.$1, 'move_cut');
      expect(engine.calls.last.$2['t'], 2100);
      expect(engine.calls.where((op) => op.$1 == 'absorb_gap'), isEmpty);
      await push(24);
      await push(48);
      await finger.up();
      await tester.pump();
      expect(engine.calls.where((op) => op.$1 == 'checkpoint'), hasLength(1));
      expect(engine.calls.last.$1, 'absorb_gap');
      expect(engine.calls.last.$2, {'photo_id': left ? 3 : 1, 'gap_id': 2, 'history': false});
      expect(engine.calls.where((op) => op.$1 == 'absorb_gap'), hasLength(1));
    });
  }

  testWidgets('pulling back after contact cancels the gap removal', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    p.scenes[1]['cells'] = <Json>[];
    p.scenes[1]['duration_ms'] = 50;
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
    final origin = tester.getTopLeft(find.byType(Timeline));
    final mid = tester.getSize(find.byType(Timeline)).width / 2;
    final finger = await tester.startGesture(origin + Offset(mid + 92, 50));
    for (final dx in [30.0, 4.0, -60.0, 32.0]) {
      await finger.moveBy(Offset(dx, 0));
      await tester.pump();
    }
    await finger.up();
    await tester.pump();
    expect(engine.calls.last.$2['t'], 2000);
    expect(engine.calls.where((op) => op.$1 == 'absorb_gap'), isEmpty);
  });

  testWidgets('dragging a photo handle aligns it to a non-round caption end', (tester) async {
    final engine = _Recorder();
    final p = _fixture();
    p.lyrics.add({'start_ms': 470, 'end_ms': 2817, 'text': '가사'});
    final c = EditorController(engine, Directory.systemTemp, p);
    addTearDown(c.dispose);
    c.select(Sel.scene, scene: 0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
    final origin = tester.getTopLeft(find.byType(Timeline));
    final mid = tester.getSize(find.byType(Timeline)).width / 2;
    final finger = await tester.startGesture(origin + Offset(mid + 92, 50));
    await finger.moveBy(const Offset(30, 0));
    await tester.pump();
    await finger.moveBy(const Offset(10, 0));
    await tester.pump();
    await finger.up();
    await tester.pump();
    expect(engine.calls.first.$1, 'checkpoint');
    expect(engine.calls.last.$1, 'move_cut');
    expect(engine.calls.last.$2['cut'], 1);
    expect(engine.calls.last.$2['t'], 2817);
  });
}
