import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/drag_select.dart';
import 'package:mvtool/model.dart';
import 'package:mvtool/pickers/gallery_page.dart';

void main() {
  testWidgets('all 80 fit on a phone and a backwards drag preserves the chosen order', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final photos = List.generate(80, (i) => 'photo$i');
    List<String> chosen = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhotoGrid(
            photos: photos,
            selected: const [],
            single: false,
            onTap: (_) {},
            onStart: (i) => chosen = [photos[i]],
            onRange: (a, b) => chosen = dragSelection([], photos, a, b, false),
            thumbnail: (uri) => ColoredBox(key: ValueKey(uri), color: Colors.white),
          ),
        ),
      ),
    );
    final first = find.byKey(const ValueKey('photo0'));
    final last = find.byKey(const ValueKey('photo79'));
    expect(tester.getBottomRight(last).dy, lessThanOrEqualTo(800));
    final gesture = await tester.startGesture(tester.getCenter(last));
    await tester.pump(const Duration(milliseconds: 650));
    expect(chosen, ['photo79']);
    await gesture.moveTo(tester.getCenter(first));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(chosen, photos.reversed.toList());
    expect(tester.takeException(), isNull);
  });

  for (final single in [false, true]) {
    testWidgets('pinch 8/4/2 columns, scroll and return to 80 in ${single ? 'single' : 'multi'} mode', (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final photos = List.generate(80, (i) => 'photo$i');
      final taps = <String>[];
      final zoomChanges = <int>[];
      final selected = ['photo42', 'photo3'];
      List<String> dragged = [];
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoGrid(
            photos: photos,
            selected: selected,
            single: single,
            onTap: taps.add,
            onZoom: zoomChanges.add,
            onStart: (i) => dragged = [photos[i]],
            onRange: (a, b) => dragged = dragSelection([], photos, a, b, false),
            thumbnail: (uri) => ColoredBox(key: ValueKey(uri), color: Colors.white),
          ),
        ),
      );
      Finder tile(int n) => find.byKey(ValueKey('photo$n'));
      Future<void> pinch(double start, double end) async {
        final middle = end > start ? tester.getCenter(tile(42)) : const Offset(180, 385);
        final a = await tester.startGesture(middle - Offset(start, 0), pointer: 20);
        final b = await tester.startGesture(middle + Offset(start, 0), pointer: 21);
        await tester.pump();
        await a.moveTo(middle - Offset(end, 0));
        await b.moveTo(middle + Offset(end, 0));
        await tester.pump();
        await a.up();
        await b.up();
        await tester.pumpAndSettle();
      }

      expect(tester.getSize(tile(42)).width, 44);
      await pinch(45, 72);
      expect(tester.getSize(tile(42)).width, 89);
      expect(tester.getCenter(tile(42)).dy, closeTo(385, 1));
      await pinch(45, 72);
      expect(tester.getSize(tile(42)).width, 179);
      expect(tester.getCenter(tile(42)).dy, closeTo(385, 1));
      expect(zoomChanges.last, 2);
      expect(taps, isEmpty);
      expect(dragged, isEmpty);
      await tester.tap(tile(42));
      expect(taps, ['photo42']);
      await tester.drag(find.byType(GridView), const Offset(0, -230));
      await tester.pumpAndSettle();
      expect(tester.getCenter(tile(44)).dy, lessThan(600));
      if (!single) {
        final g = await tester.startGesture(tester.getCenter(tile(45)));
        await tester.pump(const Duration(milliseconds: 600));
        await g.moveTo(tester.getCenter(tile(44)));
        await tester.pump();
        await g.up();
        await tester.pump();
        expect(dragged, ['photo45', 'photo44']);
      }
      await pinch(90, 36);
      expect(tester.getSize(tile(0)).width, 44);
      expect(tester.getTopLeft(tile(0)).dy, closeTo(0, 1));
      expect(tester.getBottomRight(tile(79)).dy, lessThanOrEqualTo(700));
      expect(taps, ['photo42']);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reopening replacement grid at the saved zoom uses two columns', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoGrid(
          photos: const ['a', 'b'],
          selected: const [],
          single: true,
          initialZoom: 2,
          onTap: (_) {},
          onStart: (_) {},
          onRange: (_, _) {},
          thumbnail: (uri) => ColoredBox(key: ValueKey(uri), color: Colors.white),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(const ValueKey('a'))).width, 179);
  });

  test('moving the shared image preserves each piece entrance', () {
    final scene = <String, dynamic>{
      'cells': <Json>[
        {'media': 1, 'full_frame': true, 'zoom': 1.7, 'entrance_order': 1},
        {'media': 1, 'full_frame': true, 'zoom': 1.0, 'entrance_order': 0},
        {'media': 2, 'zoom': 1.0},
      ],
    };
    final cells = scene['cells'] as List<Json>;
    syncFraming(scene, cells.first);
    expect(cells[1]['zoom'], 1.7);
    expect(cells[1]['entrance_order'], 0);
    expect(cells[2]['zoom'], 1.0);
  });
}
