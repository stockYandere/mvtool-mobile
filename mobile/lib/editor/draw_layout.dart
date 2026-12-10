import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';

import '../engine.dart';
import '../model.dart';
import 'controller.dart';
import 'region_paths.dart';

/// Live layout editor. Each successful stroke is one normal undoable edit.
/// Tapping changes the active region; drawing splits only that region again.
class DrawLayoutPage extends StatefulWidget {
  const DrawLayoutPage({super.key, required this.c, required this.scene, this.initialCell = 0});
  final EditorController c;
  final int scene;
  final int initialCell;
  @override
  State<DrawLayoutPage> createState() => _DrawLayoutPageState();
}

class _DrawLayoutPageState extends State<DrawLayoutPage> {
  EditorController get c => widget.c;
  Json get scene => c.project.scenes[widget.scene];
  late int active = widget.initialCell;
  bool curved = false;
  bool busy = false;
  bool rendering = false;
  bool again = false;
  int undos = 0, redos = 0;
  String? error;
  Size frameSize = Size.zero;
  ui.Image? frame;
  final stroke = <Offset>[];

  @override
  void initState() {
    super.initState();
    c.pause();
    c.addListener(_changed);
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    frame?.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() => active = active.clamp(0, sceneRegions(scene).length - 1));
    _render();
  }

  Future<void> _render() async {
    if (frameSize.isEmpty) return;
    again = true;
    if (rendering) return;
    rendering = true;
    try {
      while (again && mounted) {
        again = false;
        final scale = math.min(2.0, 1080 / math.max(frameSize.width, frameSize.height));
        final img = await c.engine.frame(c.playhead.value, math.max(2, (frameSize.width * scale).round()), math.max(2, (frameSize.height * scale).round()));
        if (!mounted) {
          img?.dispose();
          break;
        }
        if (img != null) {
          setState(() {
            frame?.dispose();
            frame = img;
          });
        }
      }
    } finally {
      rendering = false;
    }
  }

  Offset _norm(Offset p) => Offset(p.dx / frameSize.width, p.dy / frameSize.height);

  void _start(DragStartDetails d) {
    if (busy) return;
    setState(() {
      error = null;
      stroke
        ..clear()
        ..add(_norm(d.localPosition));
    });
  }

  void _move(DragUpdateDetails d) {
    if (busy || stroke.isEmpty) return;
    final p = _norm(d.localPosition);
    if (((p - stroke.last).dx * frameSize.width).abs() + ((p - stroke.last).dy * frameSize.height).abs() < 3) return;
    setState(() {
      if (!curved && stroke.length > 1) stroke.removeLast();
      stroke.add(p);
      // Bound data size while retaining the drawn curve, rather than stopping it.
      if (stroke.length > 512) {
        final sampled = [for (var i = 0; i < stroke.length; i += 2) stroke[i]];
        stroke
          ..clear()
          ..addAll(sampled)
          ..add(p);
      }
    });
  }

  Future<void> _end(DragEndDetails d) async {
    if (busy || stroke.length < 2) {
      setState(stroke.clear);
      return;
    }
    final points = List<Offset>.of(stroke);
    if ((points.last - points.first).distance < 0.015) {
      setState(() {
        stroke.clear();
        error = '조금 더 길게 선을 그려 주세요';
      });
      return;
    }
    if (!curved) {
      final direction = (points.last - points.first) / (points.last - points.first).distance;
      // Extend a straight/diagonal stroke through the selected region's edges.
      final a = points.first - direction * 4;
      final b = points.last + direction * 4;
      points
        ..clear()
        ..addAll([a, b]);
    }
    setState(() => busy = true);
    try {
      await c.run('draw_split', {
        'scene': widget.scene,
        'cell': active,
        'stroke': [
          for (final p in points) {'x': p.dx, 'y': p.dy},
        ],
      });
      if (!mounted) return;
      c.select(Sel.scene, scene: widget.scene, cell: active);
      undos++;
      redos = 0;
    } on EngineError catch (e) {
      if (mounted) error = e.message;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          stroke.clear();
        });
      }
    }
  }

  Future<void> _history(bool redo) async {
    setState(() => busy = true);
    try {
      if (redo) {
        await c.redo();
        redos--;
        undos++;
      } else {
        await c.undo();
        undos--;
        redos++;
      }
      c.select(Sel.scene, scene: widget.scene, cell: active);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = sceneRegions(scene).length;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text('배치 그리기 · $count칸', style: const TextStyle(fontSize: 16)),
          actions: [
            IconButton(tooltip: '선 실행 취소', onPressed: !busy && undos > 0 ? () => _history(false) : null, icon: const Icon(Icons.undo)),
            IconButton(tooltip: '선 다시 실행', onPressed: !busy && redos > 0 ? () => _history(true) : null, icon: const Icon(Icons.redo)),
            TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('완료')),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    ChoiceChip(label: const Text('직선·대각선'), selected: !curved, onSelected: busy ? null : (_) => setState(() => curved = false)),
                    const SizedBox(width: 8),
                    ChoiceChip(label: const Text('곡선'), selected: curved, onSelected: busy ? null : (_) => setState(() => curved = true)),
                    const Spacer(),
                    Text('${active + 1}번 영역', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(curved ? '나눌 영역을 탭한 뒤, 가장자리에서 다른 가장자리까지 그리세요' : '나눌 영역을 탭한 뒤 선을 그리세요 · 가장자리까지 자동 연장', style: const TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: AspectRatio(
                      aspectRatio: c.project.width / c.project.height,
                      child: LayoutBuilder(
                        builder: (context, box) {
                          if (frameSize != box.biggest) {
                            frameSize = box.biggest;
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (mounted) _render();
                            });
                          }
                          return GestureDetector(
                            key: const ValueKey('draw-layout-canvas'),
                            behavior: HitTestBehavior.opaque,
                            dragStartBehavior: DragStartBehavior.down,
                            onTapUp: busy
                                ? null
                                : (d) {
                                    final n = _norm(d.localPosition);
                                    final k = sceneCellAt(scene, n.dx, n.dy);
                                    if (k != null) {
                                      setState(() {
                                        active = k;
                                        error = null;
                                      });
                                      c.select(Sel.scene, scene: widget.scene, cell: k);
                                    }
                                  },
                            onPanStart: _start,
                            onPanUpdate: _move,
                            onPanEnd: _end,
                            onPanCancel: () => setState(stroke.clear),
                            child: ClipRect(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  const ColoredBox(color: Colors.black),
                                  if (frame != null) RawImage(image: frame, fit: BoxFit.fill),
                                  CustomPaint(painter: RegionOutline(scene, active: active, showAll: true)),
                                  CustomPaint(painter: _StrokePainter(List.of(stroke))),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 60,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    error ?? '나눈 영역도 계속 나눌 수 있어요. 완료 후 영역을 눌러 사진을 바꾸세요.',
                    style: TextStyle(fontSize: 12, color: error == null ? Colors.white70 : Colors.orange),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StrokePainter extends CustomPainter {
  _StrokePainter(this.points);
  final List<Offset> points;
  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final path = Path()..moveTo(points.first.dx * size.width, points.first.dy * size.height);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx * size.width, p.dy * size.height);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.cyanAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_StrokePainter old) => true;
}
