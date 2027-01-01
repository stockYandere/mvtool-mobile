import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/tools.dart';
import 'package:mvtool/model.dart';

void main() {
  testWidgets('matching templates appear first and the ordinary layout remains available', (tester) async {
    String? choice;
    var count = 3;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              choice = await pickTemplate(context, '배치', timedCount: count);
            },
            child: const Text('선택'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('선택'));
    await tester.pumpAndSettle();
    expect(find.text('3칸 좌우'), findsNWidgets(2));
    expect(find.text('2칸 좌우'), findsNWidgets(2));
    expect(find.text('4칸'), findsNWidgets(2));
    expect(tester.getTopLeft(find.text('3칸 좌우').first).dx, lessThan(tester.getTopLeft(find.text('2칸 좌우').first).dx));
    await tester.tap(find.text('3칸 좌우').first);
    await tester.pumpAndSettle();
    expect(choice, 'timed:Columns3');
    for (final (n, key) in [(2, 'Columns2'), (4, 'Grid4'), (5, 'Grid6'), (6, 'Grid6'), (7, 'Grid6')]) {
      count = n;
      await tester.tap(find.text('선택'));
      await tester.pumpAndSettle();
      final preferred = find.text(templates[key]!).first;
      final first = find.byWidgetPredicate((w) => w is Text && templates.containsValue(w.data)).first;
      expect(tester.widget<Text>(first).data, templates[key]);
      await tester.tap(preferred);
      await tester.pumpAndSettle();
      expect(choice, 'timed:$key');
    }
  });

  testWidgets('position switch mirrors all slots and resets on the next selection', (tester) async {
    String? result;
    var count = 2;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await pickTemplate(context, '배치', timedCount: count);
            },
            child: const Text('열기'),
          ),
        ),
      ),
    ));
    Finder numbers(String s) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == s);
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('열기'));
    expect(numbers('1 2 + +'), findsOneWidget);
    await tap(find.text('사진 위치 역순'));
    expect(numbers('+ + 2 1'), findsOneWidget);
    expect(numbers('+ + + + 2 1'), findsOneWidget);
    await tap(find.text('4칸').first);
    expect(result, 'timed:reverse:Grid4');
    count = 4;
    await tap(find.text('열기'));
    expect(numbers('1 2 3 4'), findsOneWidget);
    await tap(find.text('사진 위치 역순'));
    expect(numbers('4 3 2 1'), findsOneWidget);
    expect(numbers('2 1'), findsNWidgets(6));
    await tap(find.text('사진 위치 역순'));
    await tap(find.text('4칸').first);
    expect(result, 'timed:Grid4');
  });

  test('split entrances keep original subtitle anchors in the timeline', () {
    final project = <String, dynamic>{
      'lyrics': [
        {'start_ms': 0, 'end_ms': 500},
        {'start_ms': 500, 'end_ms': 1200},
        {'start_ms': 1200, 'end_ms': 2000},
      ],
      'scenes': [
        {
          'duration_ms': 2000,
          'cells': [
            for (final t in [0, 500, 1200])
              {
                'entrance': {'start_ms': t, 'fade_ms': 0},
              },
          ],
        },
      ],
    };
    expect(project.cueEdges.starts, {0, 500, 1200});
    expect(project.cueEdges.ends, {500, 1200, 2000});
  });
}
