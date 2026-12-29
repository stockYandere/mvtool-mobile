import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/home_page.dart';
import 'package:mvtool/model.dart';

class _UnusedEngine implements Engine {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('new project and music direction offer identical video sizes before starting', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: HomePage(engine: _UnusedEngine())));
    await tester.pumpAndSettle();
    for (final name in ['새 프로젝트', '음악 연출', '음악 연출']) {
      await tester.tap(find.text(name).first);
      await tester.pumpAndSettle();
      expect(find.text('화면 비율'), findsOneWidget);
      for (final a in aspects) {
        expect(find.text(a.$1).hitTestable(), findsOneWidget);
        expect(find.text('${a.$2}×${a.$3}').hitTestable(), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('화면 비율'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('project list warns on first back and exits on second back', (tester) async {
    var exits = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: HomePage(engine: _UnusedEngine()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(exits, 0);
    expect(find.text('뒤로가기를 한 번 더 누르면 종료됩니다.'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(exits, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
