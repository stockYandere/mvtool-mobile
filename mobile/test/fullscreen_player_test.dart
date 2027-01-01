import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/fullscreen_player.dart';

void main() {
  testWidgets('fullscreen starts clean, taps show only a bottom bar and it hides again', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final time = ValueNotifier(34000);
    addTearDown(time.dispose);
    var toggled = false;
    var exited = false;
    const picture = Key('picture');
    final screen = MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.only(bottom: 30)),
          child: FullscreenPlayer(
            playing: true,
            durationMs: 120000,
            playhead: time,
            onToggle: () => toggled = true,
            onExit: () => exited = true,
            onSeek: (ms) => time.value = ms,
            child: const ColoredBox(key: picture, color: Colors.white),
          ),
        ),
      ),
    );
    await tester.pumpWidget(screen);
    final image = find.byKey(picture);
    final bounds = tester.getRect(image);
    expect(find.byType(Slider), findsNothing);
    await tester.tap(image);
    await tester.pump();
    expect(toggled, isFalse);
    expect(tester.getRect(image), bounds);
    final bar = find.byWidgetPredicate((w) => w is ColoredBox && w.color == Colors.black54);
    expect(tester.getRect(bar), const Rect.fromLTWH(0, 702, 360, 48));
    await tester.tap(find.byIcon(Icons.pause));
    await tester.pump();
    expect(toggled, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(Slider), findsNothing);
    await tester.tap(image);
    await tester.pump();
    await tester.tap(image);
    await tester.pump();
    expect(find.byType(Slider), findsNothing);
    await tester.tap(image);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.fullscreen_exit));
    expect(exited, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(screen);
    expect(find.byType(Slider), findsNothing);
  });
}
