import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/engine.dart';
import 'package:mvtool/home_page.dart';
import 'package:mvtool/project_shelf.dart';

class _Engine extends Fake implements Engine {}

Directory _project(Directory root, String name, int updated) {
  final dir = Directory('${root.path}/$name')..createSync();
  File('${dir.path}/project.mvproj').writeAsStringSync('original');
  File('${dir.path}/meta.json').writeAsStringSync(jsonEncode({'name': name, 'updated': updated}));
  return dir;
}

void main() {
  test('archiving, copying and restoring keep source edits and relative media intact', () async {
    final root = Directory.systemTemp.createTempSync('shelf-');
    addTearDown(() => root.deleteSync(recursive: true));
    final a = _project(root, 'A', 3);
    final b = _project(root, 'B', 2);
    final media = Directory('${a.path}/pics')..createSync();
    File('${media.path}/사진.jpg').writeAsStringSync('photo');
    final shelf = ProjectShelf(root);
    shelf.move([a.path, b.path], archive: true);
    final copy = await shelf.duplicate(a, {'name': 'A', 'thumb': '${media.path}/사진.jpg'});
    expect(ProjectShelf(root).read(), {a.path, b.path});
    expect(File('${copy.path}/pics/사진.jpg').readAsStringSync(), 'photo');
    final meta = jsonDecode(File('${copy.path}/meta.json').readAsStringSync());
    expect(meta['name'], 'A 복사본');
    expect(meta['thumb'], '${copy.path}/pics/사진.jpg');
    File('${copy.path}/project.mvproj').writeAsStringSync('changed');
    expect(File('${a.path}/project.mvproj').readAsStringSync(), 'original');
    shelf.move([a.path], archive: false);
    expect(ProjectShelf(root).read(), {b.path});
    expect(root.listSync().whereType<Directory>(), hasLength(3));
  });

  testWidgets('sweep selects immediately in recent order, archive and restore still work', (tester) async {
    final root = Directory.systemTemp.createTempSync('home-');
    addTearDown(() => root.deleteSync(recursive: true));
    final a = _project(root, 'A', 3);
    final b = _project(root, 'B', 2);
    final c = _project(root, 'C', 1);
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Future<void> showHome() async {
      await tester.pumpWidget(MaterialApp(home: HomePage(engine: _Engine(), projectsRoot: root)));
      await tester.pumpAndSettle();
    }

    Future<void> drag(String start, String end) async {
      final gesture = await tester.startGesture(tester.getCenter(find.text(start)));
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(tester.getCenter(find.text(end)));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    final oldOrder = File('${root.path}/order.json')..writeAsStringSync(jsonEncode(['C', 'B', 'A']));
    await showHome();
    final firstY = tester.getTopLeft(find.text('A')).dy;
    expect(firstY, lessThan(tester.getTopLeft(find.text('B')).dy));
    await drag('A', 'C');
    expect(find.text('3개 선택'), findsOneWidget);
    expect(tester.getTopLeft(find.text('A')).dy, firstY);
    expect(jsonDecode(oldOrder.readAsStringSync()), ['C', 'B', 'A']);
    await drag('C', 'B');
    expect(find.text('1개 선택'), findsOneWidget);
    await drag('B', 'C');
    expect(find.text('3개 선택'), findsOneWidget);
    await tester.tap(find.text('보관'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(ProjectShelf(root).read(), {a.path, b.path, c.path});
    await tester.tap(find.text('보관함 3'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('복원'));
    await tester.pumpAndSettle();
    expect(ProjectShelf(root).read(), {b.path, c.path});
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
    expect(find.text('보관함 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
