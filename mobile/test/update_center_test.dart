import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/update_button.dart';
import 'package:mvtool/update_center.dart';
import 'package:mvtool/update_release.dart';

const board = LinkedApp.storyboard, pocket = LinkedApp.pocket, tool = LinkedApp.tool;

Map<String, dynamic> feed(LinkedApp target) => {
  'app': target.id,
  'packageName': target.package,
  'versionCode': target == board ? 16 : 133,
  'versionName': target == board ? '1.5.7' : '0.11.80(R)',
  'apkUrl': target == board
      ? 'https://raw.githubusercontent.com/stockYandere/myapps/main/apps/mv-storyboard/MV-Storyboard-1.5.7.apk'
      : 'https://github.com/stockYandere/myapps/releases/download/nai-pocket-v0.11.80R/NAI-Pocket-0.11.80R.apk',
  'size': 15308,
  'sha256': 'b' * 64,
};

class FakeService extends UpdateService {
  final calls = <LinkedApp>[];
  final lookups = <LinkedApp>[];
  final installed = LinkedApp.values.toSet();
  final upToDate = <LinkedApp>{};
  LinkedApp? offline, broken, declined;
  bool permitted = true;
  int permissions = 0;
  Completer<void>? wait;
  @override
  Future<Map> versions() async => {
    for (final app in installed) app.package: {'name': '0.1.0', 'code': 1},
  };
  @override
  Future<UpdateRelease?> check(LinkedApp app, String name, int code) async {
    lookups.add(app);
    if (offline == app) throw Exception();
    if (app == pocket) await Future<void>.value();
    if (upToDate.contains(app)) return null;
    return app == tool ? const UpdateRelease('0.1.35', 4096, 'digest') : UpdateRelease.companion(app, feed(app), code);
  }

  @override
  Future<bool> allow() async {
    permissions++;
    return permitted;
  }

  @override
  Future<void> install(UpdateRelease release, void Function(int?) progress) async {
    calls.add(release.app);
    progress(35);
    await wait?.future;
    if (broken == release.app) throw const FormatException('truncated');
    progress(null);
    if (declined == release.app) throw PlatformException(code: 'cancelled');
  }

  @override
  void cancel() => wait?.complete();
}

void main() {
  test('both companion feeds have independent namespaces, byte limits, checksums and code comparison', () {
    for (final app in [board, pocket]) {
      final input = feed(app);
      final code = input['versionCode'] as int;
      expect(UpdateRelease.companion(app, input, code - 1)!.url.toString(), input['apkUrl']);
      expect(UpdateRelease.companion(app, input, code), isNull);
      expect(UpdateRelease.companion(app, input, code + 1), isNull);
      for (final e in <String, Object>{
        'app': 'other',
        'packageName': tool.package,
        'versionName': '../1.0.0',
        'sha256': 'a' * 63,
        'size': 0,
        'apkUrl': '${input['apkUrl']}?redirect=1',
        'versionCode': -1,
      }.entries) {
        expect(() => UpdateRelease.companion(app, {...input, e.key: e.value}, 1), throwsFormatException);
      }
    }
  });

  late FakeService service;
  late UpdateCenter c;
  setUp(() {
    service = FakeService();
    c = UpdateCenter(service);
  });
  tearDown(() => c.dispose());
  test('missing, up-to-date and offline apps never enter the queue', () async {
    service.installed.remove(board);
    service.upToDate.add(tool);
    service.offline = pocket;
    await c.refresh();
    await c.run();
    expect(service.lookups, isNot(contains(board)));
    expect(c.errors.keys, [pocket]);
    expect(c.available, isEmpty);
    expect(service.permissions, 0);
    expect(service.calls, isEmpty);
  });
  test('partial failure continues and retries only what is left', () async {
    service.broken = pocket;
    await c.refresh();
    await c.run();
    expect(service.calls, [board, pocket, tool]);
    expect(c.errors.keys, [pocket]);
    expect(c.available.keys, [pocket]);
    service.broken = null;
    await c.run();
    expect(service.calls, [board, pocket, tool, pocket]);
    expect(c.errors, isEmpty);
    expect(c.completed.length, 3);
  });
  test('permission denied and installer cancellation stop the queue', () async {
    service.permitted = false;
    await c.refresh();
    await c.run();
    expect(service.calls, isEmpty);
    expect(c.message, contains('허용'));
    service.permitted = true;
    service.declined = pocket;
    await c.run();
    expect(service.calls, [board, pocket]);
    expect(c.completed, {board});
    expect(c.available.keys, unorderedEquals([tool, pocket]));
  });
  test('download cancellation and re-entry do not cause a second install', () async {
    service.wait = Completer();
    await c.refresh();
    final running = c.run();
    await Future<void>.delayed(Duration.zero);
    await c.run();
    await c.refresh();
    expect(c.canCancel, isTrue);
    c.cancel();
    await running;
    expect(service.calls, [board]);
    expect(c.available.length, 3);
    expect(c.completed, isEmpty);
    expect(c.busy, isFalse);
  });
  test('editor saves first and only ever updates the host', () async {
    await c.refresh();
    await c.run(saveEditor: () async => throw Exception());
    expect(service.permissions, 0);
    await c.run(
      saveEditor: () async {
        expect(service.calls, isEmpty);
      },
    );
    expect(service.calls, [tool]);
    expect(c.available.keys, unorderedEquals([pocket, board]));
  });
  Future<void> launch(WidgetTester tester, {bool Function()? canPrompt}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: LinkedUpdates(center: c))));
    final home = tester.element(find.byType(LinkedUpdates));
    unawaited(checkAtLaunch(home, center: c, canPrompt: canPrompt ?? () => true));
    await tester.pumpAndSettle();
  }

  for (final target in LinkedApp.values) {
    testWidgets('launch starts a single ${target.label} update without tapping', (tester) async {
      service.upToDate.addAll(LinkedApp.values.where((app) => app != target));
      service.wait = Completer();
      await launch(tester);
      expect(find.text('연계 앱 업데이트'), findsOneWidget);
      expect(find.textContaining('35%'), findsOneWidget);
      expect(service.lookups, unorderedEquals(LinkedApp.values));
      expect(service.calls, [target]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      service.wait!.complete();
      await tester.pumpAndSettle();
      expect(service.calls, [target]);
      expect(service.permissions, 1);
      await tester.tap(find.text('닫기'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('no launch dialog for current, missing or unreachable apps', (tester) async {
    service.upToDate.add(tool);
    service.installed.remove(board);
    service.offline = pocket;
    await launch(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.permissions, 0);
    expect(service.calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('starting a project during the launch check leaves updates available for later', (tester) async {
    await launch(tester, canPrompt: () => false);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('3개'), findsOneWidget);
    expect(service.permissions, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('one home tap waits for each result and updates the host last', (tester) async {
    await tester.binding.setSurfaceSize(const Size(340, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    service.wait = Completer();
    await c.refresh();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(body: LinkedUpdates(center: c)),
      ),
    );
    expect(find.text('3개'), findsOneWidget);
    await tester.tap(find.text('연계 앱 전체 업데이트'));
    await tester.pumpAndSettle();
    expect(service.calls, [board]);
    expect(find.textContaining('35%'), findsOneWidget);
    for (final app in LinkedApp.values) {
      expect(find.text(app.label), findsOneWidget);
    }
    service.wait!.complete();
    await tester.pumpAndSettle();
    expect(service.calls, [board, pocket, tool]);
    expect(service.permissions, 1);
    expect(find.text('완료'), findsNWidgets(3));
    await tester.tap(find.text('닫기'));
    await tester.pumpAndSettle();
    expect(find.text('최신'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
