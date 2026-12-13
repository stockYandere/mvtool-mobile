import 'package:flutter/material.dart';

import '../model.dart';
import '../theme.dart';
import 'controller.dart';

/// Touch-sized controls; the existing preview and timeline stay on screen.
class EntrancePanel extends StatelessWidget {
  const EntrancePanel({super.key, required this.c, required this.vsync});
  final EditorController c;
  final TickerProvider vsync;

  @override
  Widget build(BuildContext context) {
    final scene = c.entranceTarget;
    if (scene == null) return const SizedBox.shrink();
    final cells = scene['cells'] as List;
    final order = c.entranceOrder;
    final selected = c.cell;
    final effect = selected == null ? null : cells[selected]['entrance'] as Json?;
    final fade = c.entranceFadeAll ? c.entranceFadeMs : (effect?['fade_ms'] as int?) ?? -1;
    final fades = {-1, 0, 200, 400, 800, fade}.toList()..sort();
    final automaticLabel = effect?['start_ms'] == null
        ? '자동·길이 비례'
        : '자동·${formatSeconds(entranceFadeMs(scene, selected!, (c.project.settings['fps'] as int?) ?? 30))}';
    final enabled = !c.entranceBusy && !c.entrancePickingOrder;
    return Material(
      color: panel,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    const Text('사진 등장', style: TextStyle(fontWeight: FontWeight.bold)),
                    const Spacer(),
                    TextButton(
                      onPressed: c.entranceBusy || c.entranceRecording ? null : c.pickEntranceOrder,
                      child: Text(c.entrancePickingOrder ? '순서 취소' : '순서 정하기'),
                    ),
                    IconButton(tooltip: '등장 효과 초기화', onPressed: c.entranceBusy ? null : c.clearEntrances, icon: const Icon(Icons.restart_alt)),
                    TextButton(onPressed: c.entranceBusy ? null : c.closeEntrances, child: const Text('완료')),
                  ],
                ),
              ),
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final k in order)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          selected: selected == k,
                          onSelected: c.entranceBusy ? null : (_) => c.selectEntranceCell(k),
                          label: Text(
                            c.entrancePickingOrder
                                ? '${k + 1}번 · ${c.entrancePicked.contains(k) ? '${c.entrancePicked.indexOf(k) + 1}순서' : '선택'}'
                                : '${k + 1}번 · ${cells[k]['entrance'] == null ? '항상' : (cells[k]['entrance']['start_ms'] == null ? '미지정' : formatSeconds(cells[k]['entrance']['start_ms'] as int))}',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (c.entrancePickingOrder)
                const SizedBox(
                  height: 44,
                  child: Center(child: Text('미리보기나 번호를 등장 순서대로 눌러 주세요', style: TextStyle(fontSize: 12))),
                )
              else
                ValueListenableBuilder<int>(
                  valueListenable: c.playhead,
                  builder: (context, _, _) => SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const ValueKey('entrance-record'),
                      onPressed: !enabled
                          ? null
                          : c.entranceRecording
                          ? (c.entranceLocal == null ? null : c.markNextEntrance)
                          : () async {
                              await c.startEntranceRecording();
                              if (context.mounted && c.entranceRecording && c.entranceError == null) c.play(vsync);
                            },
                      icon: Icon(c.entranceRecording ? Icons.touch_app : Icons.play_arrow),
                      label: Text(c.entranceRecording ? '다음 사진 등장 · ${(c.entranceNext ?? 0) + 1}번' : '음악 들으며 시간 찍기'),
                    ),
                  ),
                ),
              SizedBox(
                height: 44,
                child: ValueListenableBuilder<int>(
                  valueListenable: c.playhead,
                  builder: (context, _, _) => Row(
                    children: [
                      Expanded(
                        child: TextButton(onPressed: enabled && effect?['start_ms'] != null ? () => c.nudgeEntrance(-100) : null, child: const Text('−0.1초')),
                      ),
                      Expanded(
                        flex: 2,
                        child: OutlinedButton(
                          key: const ValueKey('entrance-here'),
                          onPressed: enabled && selected != null && c.entranceLocal != null ? c.entranceHere : null,
                          child: Text('${selected == null ? '' : '${selected + 1}번 '}여기서 등장'),
                        ),
                      ),
                      Expanded(
                        child: TextButton(onPressed: enabled && effect?['start_ms'] != null ? () => c.nudgeEntrance(100) : null, child: const Text('+0.1초')),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    const Text('페이드 ', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: DropdownButton<int>(
                        isExpanded: true,
                        value: fade,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final f in fades)
                            DropdownMenuItem(
                              value: f,
                              child: Text(
                                f < 0
                                    ? automaticLabel
                                    : f == 0
                                    ? '즉시'
                                    : formatSeconds(f),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: enabled
                            ? (v) {
                                if (v != null) c.changeEntranceFade(v);
                              }
                            : null,
                      ),
                    ),
                    TextButton(
                      onPressed: enabled
                          ? () {
                              c.entranceFadeAll = !c.entranceFadeAll;
                              c.selectEntranceCell(selected ?? order.first);
                            }
                          : null,
                      child: Text(c.entranceFadeAll ? '전체 적용' : '선택만 적용'),
                    ),
                  ],
                ),
              ),
              if (c.entranceError != null) Text(c.entranceError!, maxLines: 2, style: const TextStyle(fontSize: 12, color: Colors.orange)),
            ],
          ),
        ),
      ),
    );
  }
}
