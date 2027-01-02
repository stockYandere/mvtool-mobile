import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/timeline.dart';
import 'package:mvtool/editor/timeline_sync.dart';
import 'package:mvtool/engine.dart';

class _Engine extends Fake implements Engine {}

void main() {
  test('guide lines follow source offset, splice boundaries and timeline moves', () {
    for (final scale in [0.05, 0.18, 0.6]) {
      final ticks = visibleBeats(
        beat: (120.0, 125),
        parts: [(125, 1125), (2050, 3125)],
        audioStart: 600,
        visibleStart: 601,
        visibleEnd: 3000,
        pxPerMs: scale,
      );
      expect(ticks, [1100, 1675, 2175]);
    }
  });

  test('fractional BPM stays aligned at the end of a long song', () {
    const bpm = 128.7;
    final expected = 28 + (1599 * 60000 / bpm).round();
    final ticks = visibleBeats(
      beat: (bpm, 28),
      parts: [(0, 900000)],
      audioStart: 0,
      visibleStart: expected,
      visibleEnd: expected + 1,
      pxPerMs: 0.2,
    );
    expect(ticks, [expected]);
  });

  test('beats keep source time through zoom, scrolling and cuts', () {
    final peaks = List.filled(4000, 0);
    peaks[3000] = 220;
    peaks[2998] = 255; // Removed by the cut below.
    for (final scale in [0.0005, 0.004, 0.01, 0.05, 0.21, 0.6]) {
      for (final left in [0, 15000, 15005]) {
        final bars = <(int, int)>[];
        forEachPeak(
          peaks: peaks,
          bucketMs: 10,
          parts: [(1000, 11000), (29995, 40000)],
          audioStart: 5000,
          visibleStart: left,
          visibleEnd: 15550,
          pxPerMs: scale,
          draw: (time, peak) {
            if (peak > 0) bars.add((time, peak));
          },
        );
        expect(bars, [(15005, 220)]);
      }
    }
  });

  test('preview follows music with a source offset without going backwards', () async {
    var source = 30000;
    final clock = PreviewClock(() async => source)..reset(5000);
    expect(clock.tick(80), 5080);
    await clock.follow(-25000);
    expect(clock.tick(96), 5080);
    expect(clock.tick(160), 5080);
    source = 30120;
    await clock.follow(-25000);
    expect(clock.tick(176), 5136);
    source = -1;
    clock.tick(240);
    await clock.follow(-25000);
    expect(clock.tick(260), 5220);
  });

  test('old replies cannot shift another seek or splice', () async {
    final reply = Completer<int>();
    final clock = PreviewClock(() => reply.future)..reset(30000);
    final pending = clock.follow(0);
    clock.reset(1000, 80);
    reply.complete(30100);
    await pending;
    expect(clock.tick(96), 1016);
  });

  testWidgets('pinch, trailing finger and fit preserve playback on selected music', (tester) async {
    final c = EditorController(_Engine(), Directory.systemTemp, {
      'scenes': [],
      'lyrics': [],
      'overlays': [],
      'media': [
        {'id': 1, 'name': 'track', 'duration_ms': 60000},
      ],
      'audio': {'media': 1, 'source_start_ms': 0, 'timeline_start_ms': 0, 'volume': 1.0},
    });
    addTearDown(c.dispose);
    c.select(Sel.audio);
    c.seek(30000);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Timeline(c: c, onAddPhotos: () {}, onFillGap: (_) {}))));
    c.play(tester);
    await tester.pump();
    final a = await tester.startGesture(const Offset(300, 100), pointer: 1);
    await a.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 30));
    final b = await tester.startGesture(const Offset(500, 100), pointer: 2);
    await b.moveBy(const Offset(140, 0));
    await tester.pump(const Duration(milliseconds: 80));
    await b.up();
    await a.moveBy(const Offset(100, 0));
    await a.moveBy(const Offset(60, 0));
    await a.up();
    expect(c.playing, isTrue);
    expect(c.playhead.value, 30110);
    c.fitTimeline!();
    await tester.pump();
    expect(c.playhead.value, 30110);
    expect(c.project['audio']['timeline_start_ms'], 0);
    c.pause();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
