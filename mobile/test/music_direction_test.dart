import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/music_direction.dart';
import 'package:mvtool/editor/music_plan.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/model.dart';
import 'package:mvtool/theme.dart';

class _Engine implements Engine {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final lyrics = <Json>[
  {'start_ms': 1000, 'end_ms': 6000, 'text': 'first line'},
  {'start_ms': 7500, 'end_ms': 9000, 'text': 'second line'},
];

void main() {
  test('marks stay on song time across SRT import, boundaries and undo', () {
    final song = musicSpans([], 11000).single;
    final p = MusicPlan();
    for (final t in [800, 5000, 2000, 6400, 8600, 9900, 3400]) {
      expect(p.mark(song, t), isTrue);
    }
    p.marks.removeLast();
    final rows = musicSpans(lyrics, 11000);
    expect(rows.map((s) => s.label), ['전주', '1', '간주', '2', '후주']);
    expect(p.times(rows[1]), [1000, 2000, 5000]);
    expect(p.times(rows[2]), [6000, 6400]);
    expect(p.mark(rows[1], 1000), isFalse);
    expect(p.mark(rows[1], 6000), isFalse);
    expect(p.mark(rows[1], 2000), isFalse);
    p.layouts['1000'] = 'columns';
    final again = MusicPlan(jsonDecode(jsonEncode(p.encode())) as Json);
    expect(again.layout(rows[1], 3), 'columns');
    expect(again.times(rows.last), [9000, 9900]);
    expect(again.layout(rows.first, 2), 'cut');
    expect(again.layout(rows[1], 7), 'cut');
  });

  testWidgets('compact dedicated page checks, chooses a layout, previews and leaves no draft on disk', (tester) async {
    tester.view.physicalSize = const Size(340, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('mv-direction');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = EditorController(_Engine(), dir, {
      'settings': {'width': 1080, 'height': 1920},
      'media': <Json>[],
      'scenes': <Json>[
        {'duration_ms': 11000},
      ],
      'lyrics': lyrics,
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: MusicDirectionPage(c: c),
      ),
    );
    expect(find.text('사진'), findsNothing);
    expect(find.text('음악 연출'), findsOneWidget);
    expect(find.text('SRT 2'), findsOneWidget);
    final firstRow = find.descendant(of: find.byType(ListView), matching: find.text('first line'));
    await tester.tap(firstRow);
    await tester.pumpAndSettle();
    expect(c.playhead.value, 1000);
    expect(c.playing, isFalse);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('전주'));
    await tester.pumpAndSettle();
    expect(c.playhead.value, 0);
    expect(find.byType(BottomSheet), findsNothing);

    for (final t in [1700, 3200, 4000]) {
      c.seek(t);
      await tester.pump();
      final press = await tester.startGesture(tester.getCenter(find.text('체크')));
      c.seek(t + 80);
      await tester.pump(const Duration(milliseconds: 80));
      await press.up();
      await tester.pump();
    }
    expect(find.text('체크 3'), findsOneWidget);
    await tester.tap(find.byTooltip('마지막 체크 취소'));
    await tester.pump();
    expect(find.text('3장 순차 교체'), findsOneWidget);
    await tester.tap(find.byTooltip('재생'));
    await tester.pump();
    await tester.tap(firstRow);
    expect(c.playhead.value, 1000);
    expect(c.playing, isTrue);
    await tester.pump();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('3장 순차 교체'));
    await tester.pumpAndSettle();
    final previews = tester.widgetList<AspectRatio>(find.byType(AspectRatio));
    expect(previews.length, greaterThan(1));
    expect(previews.every((preview) => preview.aspectRatio == 9 / 16), isTrue);
    await tester.tap(find.text('좌우 분할'));
    await tester.pump();
    expect(c.playing, isTrue);
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.tap(find.byTooltip('일시정지'));
    await tester.pumpAndSettle();
    expect(find.text('3장 좌우 분할'), findsOneWidget);
    expect(dir.listSync(), isEmpty);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
