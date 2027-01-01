import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/region_paths.dart';
import 'package:mvtool/editor/tools.dart';
import 'package:mvtool/model.dart';
import 'package:mvtool/theme.dart';

void main() {
  test('diagonal masks share an edge and both photo buttons sit inside their own cells', () {
    for (final key in splitEdges.keys) {
      final saved = layoutArgs(key);
      expect(saved['template'], 'Columns2');
      expect(sceneRegions(saved), splitPolygons(key));
      final (top, bottom) = splitEdges[key]!;
      for (final y in [.11, .49, .89]) {
        final edge = top * (1 - y) + bottom * y;
        expect(sceneCellAt(saved, edge - .02, y), 0);
        expect(sceneCellAt(saved, edge + .02, y), 1);
      }
      for (final size in [const Size(150, 270), const Size(320, 180)]) {
        for (var k = 0; k < 2; k++) {
          final point = regionMarker(sceneRegions(saved)[k], size, sceneRects(saved)[k]);
          for (final dx in [-12, 12]) {
            for (final dy in [-12, 12]) {
              expect(sceneCellAt(saved, (point.dx + dx) / size.width, (point.dy + dy) / size.height), k);
            }
          }
        }
      }
    }
  });

  testWidgets('all four diagonal shortcuts fit the scene layout sheet', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? picked;
    final shared = ValueNotifier(false);
    addTearDown(shared.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await pickTemplate(context, '이 장면 배치', allowDrawing: true, allScenes: true, onePhoto: shared);
              },
              child: const Text('배치'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('배치'));
    await tester.pumpAndSettle();
    for (final key in splitEdges.keys) {
      expect(find.text(templates[key]!), findsOneWidget);
    }
    await tester.tap(find.text('좌기울기'));
    await tester.pumpAndSettle();
    expect(picked, 'SlantLeft');
  });
}
