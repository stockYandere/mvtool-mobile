import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvtool/editor/controller.dart';
import 'package:mvtool/editor/tools.dart';
import 'package:mvtool/engine.dart';

class _RecordingEngine extends Fake implements Engine {
  String? operation;
  Map<String, Object?>? parameters;

  @override
  Future<Map<String, dynamic>> call(String op, [Map<String, Object?> args = const {}]) async {
    operation = op;
    parameters = args;
    return {'result': 4700};
  }
}

void main() {
  testWidgets('one empty scene selected as a range can close the gap before an SRT cue', (tester) async {
    final engine = _RecordingEngine();
    final controller = EditorController(engine, Directory.systemTemp, {
      'scenes': [
        {'duration_ms': 4700, 'cells': []},
        {
          'duration_ms': 1500,
          'cells': [
            {'media': 1},
          ],
        },
      ],
      'lyrics': [
        {'start_ms': 4700, 'end_ms': 6200, 'text': 'test'},
      ],
    });
    addTearDown(controller.dispose);
    await tester.pumpWidget(const SizedBox());
    final tools = Tools(controller, () => tester.element(find.byType(SizedBox)));
    controller.selectRange(0, 0);
    controller.seek(4900);
    expect(tools.items().singleWhere((item) => item.label == '빈 곳 없애기').enabled, isTrue);
    await tools.rangeDelete();
    expect(engine.operation, 'close_gap');
    expect(engine.parameters, {'first': 0, 'last': 0});
    expect(controller.playhead.value, 200);
    expect(controller.sel, Sel.none);
    controller.select(Sel.scene, scene: 0);
    expect(tools.items().singleWhere((item) => item.label == '빈 곳 없애기').enabled, isTrue);
    controller.selectRange(0, 1);
    await tools.rangeDelete();
    expect(engine.operation, 'clear_scenes');
  });
}
