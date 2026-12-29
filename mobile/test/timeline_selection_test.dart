import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/model.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/photo_tray.dart';
import 'package:mvtool/editor/timeline.dart';
import 'package:mvtool/editor/tools.dart';

class FakeEngine implements Engine {
  FakeEngine(this.project);
  Json project;
  List<int>? cleared;
  @override
  Future<Json> call(String op, [Map<String, Object?> args = const {}]) async {
    if (op == 'tray_clear') {
      project = {...project, 'photo_tray': <int>[]};
      return {'project': project};
    }
    if (op == 'clear_scenes') {
      cleared = (args['indices'] as List).cast<int>();
      project = copyJson(project);
      for (final i in cleared!) {
        project.scenes[i]['cells'] = <Json>[];
      }
      return {'project': project, 'result': null};
    }
    return {'result': null};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('one tap clears the whole tray and its partial selection', (tester) async {
    final project = <String, dynamic>{
      'scenes': <Json>[],
      'media': <Json>[],
      'photo_tray': List.generate(80, (i) => i),
    };
    final c = EditorController(FakeEngine(project), Directory.systemTemp, project);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => SizedBox(width: 360, child: PhotoTray(c: c, onAdd: () {})),
          ),
        ),
      ),
    );
    expect(find.text('전체 삭제').hitTestable(), findsOneWidget);
    c.selectTray([3, 1]);
    await tester.pump();
    expect(find.text('넣기 2'), findsOneWidget);
    await tester.tap(find.text('전체 삭제'));
    await tester.pump();
    expect(c.tray, isEmpty);
    expect(c.traySelection, isEmpty);
    expect(c.canUndo, isTrue);
    expect(find.text('전체 삭제'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('long press exposes select all and deletes without shifting time', (tester) async {
    final project = <String, dynamic>{
      'settings': {'width': 100, 'height': 100},
      'scenes': [
        for (var i = 0; i < 3; i++)
          {
            'id': i,
            'template': 'Single',
            'duration_ms': 1000,
            'cells': [
              {'media': i},
            ],
            'transition': {'kind': 'None'},
          },
      ],
      'lyrics': <Json>[],
      'overlays': <Json>[],
      'media': <Json>[],
    };
    final engine = FakeEngine(project);
    final c = EditorController(engine, Directory.systemTemp, project);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return AnimatedBuilder(
                animation: c,
                builder: (_, _) => Column(
                  children: [
                    SizedBox(
                      height: 240,
                      child: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}),
                    ),
                    ToolBar(tools: Tools(c, () => context)),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    final origin = tester.getTopLeft(find.byType(Timeline));
    await tester.longPressAt(origin + const Offset(425, 45));
    await tester.pump();
    expect(c.sel, Sel.range);
    expect(find.text('전체 선택'), findsOneWidget);
    await tester.tap(find.text('전체 선택'));
    await tester.pump();
    expect(c.range, (0, 2));
    await tester.tap(find.text('삭제 (3)'));
    await tester.pump();
    expect(engine.cleared, [0, 1, 2]);
    expect(c.project.totalMs, 3000);
    expect(c.project.scenes.every(isEmptyScene), isTrue);
    expect(c.sel, Sel.none);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
