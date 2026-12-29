import 'package:flutter/material.dart';

import '../model.dart';
import '../theme.dart';
import 'tool_layout.dart';

/// Standalone button editor. It never creates a project or runs a tool.
class ToolLayoutPage extends StatefulWidget {
  const ToolLayoutPage({super.key, required this.initial, required this.save});
  final Json initial;
  final Future<void> Function(Json) save;

  @override
  State<ToolLayoutPage> createState() => _ToolLayoutPageState();
}

class _ToolLayoutPageState extends State<ToolLayoutPage> {
  ToolGroup group = ToolGroup.photo;
  late final layouts = {for (final g in ToolGroup.values) g: ToolLayout.read(g, widget.initial)};
  ToolLayout get layout => layouts[group]!;
  int revision = 0;
  String status = '';

  Future<void> _save() async {
    final current = ++revision;
    setState(() => status = '저장 중');
    try {
      await widget.save({for (final entry in layouts.entries) entry.key.name: entry.value.toJson()});
      if (mounted && current == revision) setState(() => status = '저장됨');
    } catch (_) {
      if (mounted && current == revision) setState(() => status = '저장 실패 · 재시도');
    }
  }

  void _move(ToolCode code, List<ToolCode> target, [int? index]) {
    if (!layout.visible.remove(code) && !layout.stored.remove(code)) return;
    target.insert(index ?? target.length, code);
    _save();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('도구 편집', style: TextStyle(fontSize: 18)),
        actions: [
          if (status.startsWith('저장 실패'))
            TextButton(onPressed: _save, child: Text(status))
          else
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(status, style: const TextStyle(fontSize: 12, color: Colors.white60)),
            ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              for (var row = 0; row < 2; row++)
                Row(
                  children: [
                    for (final g in ToolGroup.values.skip(row * 4).take(4))
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Semantics(
                            selected: group == g,
                            child: Material(
                              color: group == g ? accent : panel,
                              borderRadius: BorderRadius.circular(8),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setState(() => group = g),
                                child: SizedBox(
                                  height: 40,
                                  child: Center(child: FittedBox(child: Text(g.title, style: const TextStyle(fontSize: 13)))),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              const Padding(
                padding: EdgeInsets.only(top: 12, bottom: 4),
                child: Text('길게 끌어 순서 변경 · 탭해서 수납하거나 꺼내기', style: TextStyle(fontSize: 12, color: Colors.white70)),
              ),
              Expanded(
                child: ListView(
                  key: ValueKey(group),
                  children: [
                    Row(
                      children: [
                        Text('하단 도구  ${layout.visible.length}', style: const TextStyle(fontWeight: FontWeight.bold)),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            layouts[group] = ToolLayout.read(group, {});
                            _save();
                          },
                          child: const Text('이 탭 초기화'),
                        ),
                      ],
                    ),
                    _buttons(layout.visible, false),
                    const SizedBox(height: 16),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('수납함  ${layout.stored.length}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    _buttons(layout.stored, true),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buttons(List<ToolCode> codes, bool stored) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 65).floor().clamp(3, 6);
        final width = (constraints.maxWidth - 6 * (columns - 1)) / columns;
        return DragTarget<ToolCode>(
          onAcceptWithDetails: (d) => _move(d.data, codes),
          builder: (_, candidates, _) => Container(
            constraints: const BoxConstraints(minHeight: 60),
            color: candidates.isEmpty ? Colors.transparent : accent.withValues(alpha: .15),
            child: codes.isEmpty
                ? Center(
                    child: Text(
                      stored ? '수납한 도구는 편집기에 표시되지 않아요' : '아래 도구를 눌러 다시 꺼내세요',
                      style: const TextStyle(color: Colors.white60, fontSize: 12),
                    ),
                  )
                : Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < codes.length; i++) _button(codes, i, stored, width),
                    ],
                  ),
          ),
        );
      },
    );
  }

  Widget _button(List<ToolCode> codes, int index, bool stored, double width) {
    final code = codes[index];
    Widget tile(Color color, {VoidCallback? onTap}) => Material(
      color: color,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: SizedBox(
          width: width,
          height: 60,
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(code.icon, size: 22),
                        const SizedBox(height: 4),
                        Text(code.label, style: const TextStyle(fontSize: 11)),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 3,
                right: 3,
                child: Icon(stored ? Icons.add_circle_outline : Icons.remove_circle_outline, size: 13, color: Colors.white60),
              ),
            ],
          ),
        ),
      ),
    );

    return DragTarget<ToolCode>(
      key: ValueKey(code),
      onAcceptWithDetails: (d) => _move(d.data, codes, index),
      builder: (_, candidates, _) => LongPressDraggable<ToolCode>(
        data: code,
        maxSimultaneousDrags: 1,
        feedback: tile(accent),
        childWhenDragging: Opacity(opacity: .25, child: tile(panel)),
        child: tile(
          candidates.isEmpty ? (stored ? sceneColor : panel) : accent,
          onTap: () => _move(code, stored ? layout.visible : layout.stored),
        ),
      ),
    );
  }
}
