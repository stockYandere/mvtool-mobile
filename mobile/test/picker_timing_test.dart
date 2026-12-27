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
