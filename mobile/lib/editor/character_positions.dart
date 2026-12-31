import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../model.dart';
import '../theme.dart';
import 'direction_link.dart';
import 'music_plan.dart';

typedef PositionFrame = ({int time, String id, String lyric});

List<PositionFrame> positionFrames(Json project, MusicPlan plan) => [
  for (final group in directionSpans(project, plan))
    for (final frame in (group['frames'] as List).cast<Json>())
      (time: frame['at_ms'] as int, id: frame['id'] as String, lyric: (group['lyric'] == '' ? group['label'] : group['lyric']) as String),
];

class CharacterPositionEditor extends StatefulWidget {
  const CharacterPositionEditor({super.key, required this.frames, required this.initialTime, required this.plan, required this.onSeek, required this.onSave});

  final List<PositionFrame> frames;
  final int initialTime;
  final MusicPlan plan;
  final ValueChanged<int> onSeek;
  final bool Function() onSave;

  @override
  State<CharacterPositionEditor> createState() => _CharacterPositionEditorState();
}

class _CharacterPositionEditorState extends State<CharacterPositionEditor> {
  late int index = math.max(0, widget.frames.lastIndexWhere((f) => f.time <= widget.initialTime));
  PositionFrame get frame => widget.frames[index];
  CharacterPositions get points => widget.plan.positionsAt(frame.time);
  final strip = ScrollController();
  int slot = 1;
  int count = 1;
  bool failed = false;

  @override
  void dispose() {
    strip.dispose();
    super.dispose();
  }

  void save() => setState(() => failed = !widget.onSave());

  void move(int delta) {
    setState(() {
      index += delta;
      slot = count = 1;
    });
    if (strip.hasClients) strip.jumpTo(0);
    widget.onSeek(frame.time);
  }

  void place(Offset offset, double side, {bool commit = true}) {
    setState(() => widget.plan.place(frame.time, slot, characterPoint(offset.dx / side, offset.dy / side)));
    if (commit) save();
  }

  void addSlot() {
    setState(() => slot = ++count);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (strip.hasClients) strip.jumpTo(strip.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final active = points[slot];
    final previous = index > 0 ? widget.frames[index - 1].time : null;
    final canCopy = previous != null && widget.plan.positionsAt(previous).isNotEmpty;
    count = points.keys.fold(count, math.max);
    return Dialog.fullscreen(
      backgroundColor: bg,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              Row(
                children: [
                  const Text('캐릭터 위치', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  Text(points.isEmpty ? '자동' : '직접 지정', style: const TextStyle(color: Colors.tealAccent)),
                  TextButton(onPressed: failed ? save : () => Navigator.pop(context), child: Text(failed ? '저장 재시도' : '완료')),
                ],
              ),
              Row(
                children: [
                  IconButton(tooltip: '이전 컷', onPressed: index == 0 ? null : () => move(-1), icon: const Icon(Icons.chevron_left)),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '${frame.id}   ·   ${index + 1}/${widget.frames.length}   ·   ${formatTime(frame.time)}.${(frame.time % 1000).toString().padLeft(3, '0')}',
                          style: const TextStyle(fontSize: 12, color: Colors.white70),
                        ),
                        Text(frame.lyric, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                  IconButton(tooltip: '다음 컷', onPressed: index + 1 == widget.frames.length ? null : () => move(1), icon: const Icon(Icons.chevron_right)),
                ],
              ),
              SizedBox(
                height: 48,
                child: Row(
                  children: [
                    Expanded(
                      child: ListView(
                        controller: strip,
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (int i = 1; i <= count; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text('C$i'),
                                selected: slot == i,
                                showCheckmark: false,
                                avatar: points.containsKey(i) ? Icon(Icons.circle, size: 12, color: markerColor(i)) : null,
                                onSelected: (_) => setState(() => slot = i),
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(tooltip: '캐릭터 추가', onPressed: count < 32 ? addSlot : null, icon: const Icon(Icons.person_add_alt_1)),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, constraints) {
                    final side = math.min(constraints.maxWidth, constraints.maxHeight);
                    return Center(
                      child: SizedBox.square(
                        dimension: side,
                        child: GestureDetector(
                          key: const ValueKey('position-grid'),
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (e) => place(e.localPosition, side),
                          onPanUpdate: (e) => place(e.localPosition, side, commit: false),
                          onPanEnd: (_) => save(),
                          onPanCancel: save,
                          child: CustomPaint(painter: _Grid(points, slot)),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              Text(
                active == null
                    ? 'C$slot · 사각형을 누르거나 드래그하세요'
                    : 'C$slot   가로 ${(active.x * 100).toStringAsFixed(1)}%    세로 ${(active.y * 100).toStringAsFixed(1)}%',
                style: const TextStyle(fontSize: 13, color: Colors.white70),
              ),
              Row(
                children: [
                  for (final entry in const {'왼쪽': 0.1, '중앙': 0.5, '오른쪽': 0.9}.entries)
                    Expanded(
                      child: TextButton(
                        onPressed: () {
                          widget.plan.place(frame.time, slot, characterPoint(entry.value, active?.y ?? .5));
                          save();
                        },
                        child: Text(entry.key, style: const TextStyle(color: Colors.tealAccent)),
                      ),
                    ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: TextButton(
                      onPressed: !canCopy
                          ? null
                          : () {
                              widget.plan.copyPositions(previous, frame.time);
                              slot = 1;
                              count = 1;
                              if (strip.hasClients) strip.jumpTo(0);
                              save();
                            },
                      child: const FittedBox(child: Text('이전 컷 복사')),
                    ),
                  ),
                  Expanded(
                    flex: 4,
                    child: TextButton(
                      onPressed: active == null
                          ? null
                          : () {
                              widget.plan.place(frame.time, slot, null);
                              save();
                            },
                      child: FittedBox(child: Text('C$slot 해제')),
                    ),
                  ),
                  Expanded(
                    flex: 4,
                    child: TextButton(
                      onPressed: points.isEmpty
                          ? null
                          : () {
                              widget.plan.resetPositions(frame.time);
                              slot = count = 1;
                              save();
                            },
                      child: const FittedBox(child: Text('자동 위치')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Color markerColor(int slot) => const [Color(0xff62efd0), Color(0xffffb965), Color(0xffccabff), Color(0xff8bd5ff), Color(0xffff8aad)][(slot - 1) % 5];

void paintCharacter(Canvas canvas, Offset at, int slot, double radius, {bool selected = false}) {
  final paint = Paint()..color = selected ? Colors.white : Colors.black87;
  canvas.drawCircle(at, radius + (selected ? 2 : 1), paint);
  canvas.drawCircle(at, radius, paint..color = markerColor(slot));
  final label = TextPainter(
    text: TextSpan(
      text: '$slot',
      style: TextStyle(fontSize: radius, fontWeight: FontWeight.bold, color: Colors.black),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  label.paint(canvas, at - Offset(label.width / 2, label.height / 2));
}

class _Grid extends CustomPainter {
  _Grid(this.points, this.slot);
  final CharacterPositions points;
  final int slot;
  @override
  void paint(Canvas canvas, Size size) {
    final side = size.width;
    final box = Offset.zero & size;
    final pen = Paint()..color = panel;
    canvas.drawRect(box, pen);
    pen
      ..style = PaintingStyle.stroke
      ..color = Colors.white24;
    canvas.drawRect(box, pen);
    for (var i = 1; i < 5; i++) {
      final t = side * i / 5;
      canvas.drawLine(Offset(t, 0), Offset(t, side), pen);
      canvas.drawLine(Offset(0, t), Offset(side, t), pen);
    }
    for (var i = 0; i < 5; i++) {
      for (var j = 0; j < 5; j++) {
        canvas.drawCircle(Offset(side * (i + .5) / 5, side * (j + .5) / 5), 1.6, pen);
      }
    }
    for (final i in [...points.keys.where((i) => i != slot), if (points.containsKey(slot)) slot]) {
      final p = points[i]!;
      paintCharacter(canvas, Offset(side * p.x, side * p.y), i, math.min(13, side * .04), selected: i == slot);
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.points != points || old.slot != slot;
}
