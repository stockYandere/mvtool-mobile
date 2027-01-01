import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/tools.dart';
import 'package:mvtool/model.dart';

void main() {
  testWidgets('matching templates appear first and the ordinary layout remains available', (tester) async {
    String? choice;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              choice = await pickTemplate(context, '배치', timedCount: 3);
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
