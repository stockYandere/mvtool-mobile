import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/draw_layout.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/model.dart';

class DrawingEngine implements Engine {
  DrawingEngine(this.project);
  Json project;
  final requests = <Json>[];
  final undo = <Json>[], redo = <Json>[];
  @override
  Future<ui.Image?> frame(int t, int w, int h) async => null;
  @override
  Future<Json> call(String op, [Map<String, Object?> args = const {}]) async {
    if (op == 'draw_split') {
      requests.add(Map<String, dynamic>.from(args));
      undo.add(copyJson(project));
      redo.clear();
      project = copyJson(project);
      final s = project.scenes[0];
      final regions = sceneRegions(s);
      final k = args['cell'] as int;
      final r = sceneRects(s)[k];
      final x = r[0], y = r[1], w = r[2], h = r[3];
      final pieces = [
        [
          [x, y],
          [x + w / 2, y],
          [x + w / 2, y + h],
          [x, y + h],
        ],
        [
          [x + w / 2, y],
          [x + w, y],
          [x + w, y + h],
          [x + w / 2, y + h],
        ],
      ];
      regions.replaceRange(k, k + 1, pieces);
      s['regions'] = [
        for (final region in regions)
          [
            for (final p in region) {'x': p[0], 'y': p[1]},
          ],
      ];
      final cells = s['cells'] as List;
      cells.insert(k + 1, copyJson(cells[k] as Json));
    } else if (op == 'checkpoint') {
      undo.add(copyJson(project));
      redo.clear();
    } else if (op == 'set_scene') {
      project = copyJson(project);
      project.scenes[args['index'] as int] = copyJson(args['scene'] as Json);
    } else if (op == 'undo') {
      redo.add(copyJson(project));
      project = undo.removeLast();
    } else if (op == 'redo') {
      undo.add(copyJson(project));
      project = redo.removeLast();
    }
    return {'project': project, 'result': 0, 'can_undo': undo.isNotEmpty, 'can_redo': redo.isNotEmpty};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Json project() => {
  'settings': {'width': 160, 'height': 90},
  'media': <Json>[],
  'lyrics': <Json>[],
  'overlays': <Json>[],
  'scenes': [
    {
      'id': 1,
      'duration_ms': 3000,
      'template': 'Single',
      'ratio': 0.5,
      'cells': [
        {'media': 7},
      ],
      'transition': {'kind': 'None'},
    },
  ],
};

void main() {
  test('polygon hit testing distinguishes diagonal regions sharing a bounding box', () {
    final scene = {
      'template': 'Single',
      'regions': [
        [
          {'x': 0, 'y': 0},
          {'x': 1, 'y': 0},
          {'x': 1, 'y': 1},
        ],
        [
          {'x': 0, 'y': 0},
          {'x': 1, 'y': 1},
          {'x': 0, 'y': 1},
        ],
      ],
    };
    expect(sceneCellAt(scene, 0.8, 0.2), 0);
    expect(sceneCellAt(scene, 0.2, 0.8), 1);
    expect(sceneCellAt(scene, -0.1, 0.5), isNull);
  });

  testWidgets('outside drags attach to frame and existing divider without losing the curve', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('mvtool-snap-test');
    final engine = DrawingEngine(project());
    final c = EditorController(engine, dir, engine.project);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: DrawLayoutPage(c: c, scene: 0),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('draw-layout-canvas')));
    final gesture = await tester.startGesture(Offset(rect.left - 12, rect.center.dy));
    for (final point in [
      Offset(rect.left + rect.width * .2, rect.top + rect.height * .4),
      Offset(rect.center.dx, rect.top + rect.height * .7),
      Offset(rect.right - 10, rect.center.dy),
      Offset(rect.right + 12, rect.center.dy),
    ]) {
      await gesture.moveTo(point);
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
    final stroke = engine.requests.single['stroke'] as List;
    expect(stroke.first['x'], 0);
    expect(stroke.last['x'], 1);
    expect(stroke.length, greaterThan(2));
    expect(stroke.any((p) => (p['y'] as num) > .6), isTrue);
    // The fake engine split vertically: the active left cell now ends at x=.5.
    final next = await tester.startGesture(Offset(rect.center.dx + 10, rect.top + rect.height * .3));
    await next.moveTo(Offset(rect.left + rect.width * .3, rect.top + rect.height * .4));
    await tester.pump();
    await next.moveTo(Offset(rect.left + 8, rect.top + rect.height * .7));
    await tester.pump();
    await next.up();
    await tester.pump();
    final snapped = engine.requests.last['stroke'] as List;
    expect(snapped.first['x'], .5);
    expect(snapped.last['x'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await c.save();
    dir.deleteSync(recursive: true);
  });

  testWidgets('draw straight, reselect and split again, undo/redo, then send a curve', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('mvtool-drawing-test');
    final engine = DrawingEngine(project());
    final c = EditorController(engine, dir, engine.project);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: DrawLayoutPage(c: c, scene: 0),
      ),
    );
    await tester.pump();
    final canvas = find.byKey(const ValueKey('draw-layout-canvas'));
    var rect = tester.getRect(canvas);
    Future<void> draw(List<Offset> local) async {
      final g = await tester.startGesture(rect.topLeft + local.first);
      for (final p in local.skip(1)) {
        await g.moveTo(rect.topLeft + p);
        await tester.pump();
      }
      await g.up();
      await tester.pump();
    }

    expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, '직선 보정')).selected, isFalse);
    await tester.tap(find.text('직선 보정'));
    await tester.pump();
    await draw([Offset(rect.width * .2, rect.height * .5), Offset(rect.width * .8, rect.height * .5)]);
    expect(find.text('배치 그리기 · 2칸'), findsOneWidget);
    expect((engine.requests.first['stroke'] as List).length, 2);
    await tester.tapAt(rect.topLeft + Offset(rect.width * .75, rect.height * .5));
    await tester.pump();
    expect(find.textContaining('2번 영역 ·'), findsOneWidget);
    await draw([Offset(rect.width * .65, rect.height * .2), Offset(rect.width * .85, rect.height * .8)]);
    expect(engine.requests.last['cell'], 1);
    expect(find.text('배치 그리기 · 3칸'), findsOneWidget);
    expect(c.project.scenes[0]['cells'], everyElement(containsPair('media', 7)));
    await tester.tap(find.byTooltip('실행 취소'));
    await tester.pump();
    expect(find.text('배치 그리기 · 2칸'), findsOneWidget);
    await tester.tap(find.byTooltip('다시 실행'));
    await tester.pump();
    expect(find.text('배치 그리기 · 3칸'), findsOneWidget);
    await tester.tap(find.text('직선 보정'));
    await tester.pump();
    rect = tester.getRect(canvas);
    await draw([
      Offset(rect.width * .55, 0),
      Offset(rect.width * .6, rect.height * .3),
      Offset(rect.width * .7, rect.height * .6),
      Offset(rect.width * .6, rect.height),
    ]);
    expect((engine.requests.last['stroke'] as List).length, greaterThan(2));
    expect(find.text('배치 그리기 · 4칸'), findsOneWidget);
    final before = copyJson(c.project.scenes[0]);
    await tester.tap(find.text('사진 조정'));
    await tester.pump();
    rect = tester.getRect(canvas);
    await draw([
      Offset(rect.width * .8, rect.height * .5),
      Offset(rect.width * .85, rect.height * .5),
      Offset(rect.width * .9, rect.height * .5),
      Offset(rect.width * .95, rect.height * .5),
    ]);
    final cells = c.project.scenes[0]['cells'] as List;
    expect(cells.length, 4);
    expect(engine.requests.length, 3);
    expect(cells[3]['fit'], 'Cover');
    expect(cells[3]['pan_x'], lessThan(0));
    expect(cells.sublist(0, 3), (before['cells'] as List).sublist(0, 3));
    final left = await tester.startGesture(rect.topLeft + Offset(rect.width * .8, rect.height * .4), pointer: 1);
    final right = await tester.startGesture(rect.topLeft + Offset(rect.width * .9, rect.height * .6), pointer: 2);
    await tester.pump();
    await left.moveBy(Offset(-rect.width * .04, -rect.height * .08));
    await right.moveBy(Offset(rect.width * .04, rect.height * .08));
    await tester.pump();
    await left.moveBy(Offset(-rect.width * .02, -rect.height * .04));
    await right.moveBy(Offset(rect.width * .02, rect.height * .04));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pump();
    expect((c.project.scenes[0]['cells'] as List)[3]['zoom'], greaterThan(1));
    expect((c.project.scenes[0]['cells'] as List).sublist(0, 3), (before['cells'] as List).sublist(0, 3));
    await tester.tap(find.byTooltip('실행 취소'));
    await tester.pump();
    await tester.tap(find.byTooltip('실행 취소'));
    await tester.pump();
    expect(c.project.scenes[0], before);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await c.save(); // Cancel the autosave timer before tearing down the fixture.
    dir.deleteSync(recursive: true);
  });
}
