import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/editor_page.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/model.dart';

class EntranceEngine implements Engine {
  EntranceEngine(this.project);
  Json project;
  final undo = <Json>[], redo = <Json>[];
  @override
  Future<ui.Image?> frame(int t, int w, int h) async => null;
  @override
  Future<Json> call(String op, [Map<String, Object?> args = const {}]) async {
    if (op == 'set_scene' || op == 'set_cell_entrance') {
      undo.add(copyJson(project));
      redo.clear();
      project = copyJson(project);
      if (op == 'set_scene') {
        project.scenes[args['index'] as int] = copyJson(args['scene'] as Json);
      } else {
        (project.scenes[args['scene'] as int]['cells'] as List)[args['cell'] as int]['entrance'] = args['entrance'];
      }
    } else if (op == 'undo') {
      redo.add(copyJson(project));
      project = undo.removeLast();
    } else if (op == 'redo') {
      undo.add(copyJson(project));
      project = redo.removeLast();
    } else {
      return {'result': null};
    }
    return {'project': project, 'result': null, 'can_undo': undo.isNotEmpty, 'can_redo': redo.isNotEmpty};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Json fixture() => {
  'settings': {'width': 90, 'height': 160, 'fps': 30},
  'media': <Json>[],
  'lyrics': <Json>[],
  'overlays': <Json>[],
  'photo_tray': <int>[],
  'scenes': [
    {
      'id': 1,
      'duration_ms': 2000,
      'template': 'Single',
      'cells': [
        {'media': 1},
      ],
      'transition': {'kind': 'None'},
    },
    {
      'id': 2,
      'duration_ms': 6000,
      'template': 'Columns3',
      'cells': [
        {'media': 2},
        {'media': 3},
        {'media': 4},
      ],
      'transition': {'kind': 'None'},
    },
  ],
};

void main() {
  test('automatic fade follows actual duration, later entrances and manual override', () {
    final s = copyJson(fixture().scenes[1]);
    for (var k = 0; k < 3; k++) {
      (s['cells'] as List)[k]['entrance'] = {
        'start_ms': [0, 1000, 3000][k],
        'fade_ms': null,
      };
    }
    expect([for (var k = 0; k < 3; k++) entranceFadeMs(s, k, 30)], [500, 750, 450]);
    s['duration_ms'] = 10000;
    expect(entranceFadeMs(s, 2, 30), 1000);
    (s['cells'] as List)[2]['entrance']['fade_ms'] = 200;
    expect(entranceFadeMs(s, 2, 30), 200);
  });

  testWidgets('large viewer hides editing chrome and returns without losing time or selection', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final engine = EntranceEngine(fixture());
    final c = EditorController(engine, Directory.systemTemp, engine.project);
    c.select(Sel.scene, scene: 1, cell: 0);
    c.seek(3100);
    await tester.pumpWidget(MaterialApp(home: EditorPage(controller: c)));
    await tester.tap(find.byTooltip('영상 크게 보기'));
    await tester.pumpAndSettle();
    expect(find.text('내보내기'), findsNothing);
    expect(find.text('사진 교체'), findsNothing);
    expect(tester.getSize(find.byType(RawImage).last).height, greaterThan(600));
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(Slider), findsNothing);
    await tester.tapAt(const Offset(180, 320));
    await tester.pump();
    expect(find.byType(Slider), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('내보내기'), findsOneWidget);
    expect(c.scene, 1);
    expect(c.playhead.value, 3100);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('phone editor records custom order, selects hidden cells, corrects and undoes times', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('mvtool-entrance');
    final engine = EntranceEngine(fixture());
    final c = EditorController(engine, dir, engine.project);
    c.select(Sel.scene, scene: 1);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: EditorPage(controller: c),
      ),
    );
    expect(find.text('등장'), findsNothing);
    await tester.tap(find.text('전환'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('페이드인'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('적용 후 등장 순서·시간 설정'));
    await tester.pumpAndSettle();
    expect(c.selectedScene!['fade_in_ms'], 500);
    expect(c.entranceScene, 1);
    expect(c.playhead.value, 2000);
    final preview = tester.getRect(find.byKey(c.previewKey));
    Future<void> choose(int k) async {
      await tester.tapAt(Offset(preview.left + preview.width * (k + .5) / 3, preview.center.dy));
      await tester.pump();
    }

    await tester.tap(find.text('순서 정하기'));
    await tester.pump();
    await choose(2);
    await choose(0);
    await choose(1);
    expect(c.entranceOrder, [2, 0, 1]);
    await tester.tap(find.byKey(const ValueKey('entrance-record')));
    await tester.pump();
    expect(c.playing, isTrue);
    expect((c.entranceTarget!['cells'] as List).every((c) => c['entrance']['start_ms'] == null), isTrue);
    await choose(0); // Hidden photos remain selectable through their polygons.
    expect(c.cell, 0);
    for (var k = 0; k < 3; k++) {
      await tester.pump(const Duration(milliseconds: 400));
      final atTap = c.playhead.value - 2000;
      final cell = c.entranceNext!;
      await tester.tap(find.byKey(const ValueKey('entrance-record')));
      await tester.pump();
      expect((c.entranceTarget!['cells'] as List)[cell]['entrance']['start_ms'], atTap);
    }
    expect(c.entranceRecording, isFalse);
    await c.undo();
    expect(c.entranceRecording, isTrue);
    expect(c.entranceNext, 1);
    await c.redo();
    expect(c.entranceRecording, isFalse);
    c.pause();
    c.seek(4200);
    await tester.pump();
    await choose(2);
    await tester.tap(find.byKey(const ValueKey('entrance-here')));
    await tester.pump();
    expect((c.entranceTarget!['cells'] as List)[2]['entrance']['start_ms'], 2200);
    await tester.tap(find.text('+0.1초'));
    await tester.pump();
    expect((c.entranceTarget!['cells'] as List)[2]['entrance']['start_ms'], 2300);
    await tester.tap(find.byTooltip('실행 취소'));
    await tester.pump();
    expect((c.entranceTarget!['cells'] as List)[2]['entrance']['start_ms'], 2200);
    await tester.tap(find.byTooltip('다시 실행'));
    await tester.pump();
    expect((c.entranceTarget!['cells'] as List)[2]['entrance']['start_ms'], 2300);
    c.seek(0);
    await tester.pump();
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('entrance-here'))).onPressed, isNull);
    c.seek(7990);
    await tester.pump();
    await tester.tap(find.text('+0.1초'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('완료'));
    await tester.pump();
    expect(c.entranceScene, isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    dir.deleteSync(recursive: true);
  });

  testWidgets('controls fit a narrow phone and stop playback at the scene end', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('mvtool-entrance-small');
    final engine = EntranceEngine(fixture());
    final c = EditorController(engine, dir, engine.project);
    c.select(Sel.scene, scene: 1);
    c.openEntrances();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: EditorPage(controller: c),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('entrance-record')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 7));
    expect(c.playing, isFalse);
    expect(c.playhead.value, 7999);
    await tester.tap(find.byTooltip('등장 효과 초기화'));
    await tester.pump();
    expect((c.entranceTarget!['cells'] as List).every((c) => c['entrance'] == null), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    dir.deleteSync(recursive: true);
  });
}
