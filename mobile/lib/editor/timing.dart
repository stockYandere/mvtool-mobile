import 'package:flutter/material.dart';

import '../theme.dart';
import 'controller.dart';

/// Accumulate taps locally so cancel is free and apply is one undo step.
Future<void> adjustSync(BuildContext context, EditorController c) async {
  c.pause();
  var ms = 0;
  final delta = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(
      builder: (context, update) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('전체 싱크', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
              const Text('음악은 고정하고 사진·자막·레이어를 함께 옮겨요.\n0초보다 앞선 부분은 잘립니다.', textAlign: TextAlign.center),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  ms == 0 ? '0.00초' : '${(ms.abs() / 1000).toStringAsFixed(2)}초 ${ms < 0 ? '당기기' : '늦추기'}',
                  style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                ),
              ),
              Row(
                children: [
                  for (final step in [-500, -100, -10, 10, 100, 500])
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 44)),
                        onPressed: () => update(() => ms += step),
                        child: FittedBox(child: Text('${step > 0 ? '+' : '−'}${step.abs() / 1000}')),
                      ),
                    ),
                ],
              ),
              Row(
                children: [
                  TextButton(onPressed: () => Navigator.pop(sheet), child: const Text('취소')),
                  TextButton(onPressed: () => update(() => ms = 0), child: const Text('초기화')),
                  const Spacer(),
                  FilledButton(onPressed: ms == 0 ? null : () => Navigator.pop(sheet, ms), child: const Text('적용')),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (delta == null || !context.mounted) return;
  final applied = await c.tryRun('shift_visuals', {'delta_ms': delta}, (error) {
    if (context.mounted) toast(context, error);
  });
  if (applied == null || !context.mounted) return;
  c.deselect();
  toast(context, '사진과 자막을 ${delta.abs() / 1000}초 ${delta < 0 ? '당겼어요' : '늦췄어요'}');
}
