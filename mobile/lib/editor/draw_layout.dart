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
  const DrawLayoutPage({super.key, required this.c, required this.scene, this.initialCell = 0, this.fullFrame = false});
  final bool fullFrame;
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
  bool curved = true;
  bool photoMode = false;
  Json? photoStart, photoPending;
  Offset photoOrigin = Offset.zero;
  Future<void>? photoSave, photoCheckpoint;
  bool photoChanged = false;
  bool busy = false;
  bool rendering = false;
  bool again = false;
  int undos = 0, redos = 0;
  String? error;
  Size frameSize = Size.zero;
  Offset frameOrigin = Offset.zero;
  ui.Image? frame;
  final stroke = <Offset>[];
  bool strokeExited = false;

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
  Offset _pointer(Offset p) => _norm(p - frameOrigin);

  // Measure attraction in screen pixels so it feels the same on any aspect ratio.
  Offset _snap(Offset p) {
    final polygon = sceneRegions(scene)[active];
    final q = Offset(p.dx * frameSize.width, p.dy * frameSize.height);
    var nearest = q;
    var distance = double.infinity;
    for (var i = 0; i < polygon.length; i++) {
      final a = Offset(polygon[i][0] * frameSize.width, polygon[i][1] * frameSize.height);
      final b = Offset(polygon[(i + 1) % polygon.length][0] * frameSize.width, polygon[(i + 1) % polygon.length][1] * frameSize.height);
      final edge = b - a;
      final t = edge.distanceSquared == 0 ? 0.0 : (((q - a).dx * edge.dx + (q - a).dy * edge.dy) / edge.distanceSquared).clamp(0.0, 1.0);
      final candidate = a + edge * t;
      final d = (q - candidate).distance;
      if (d < distance) {
        nearest = candidate;
        distance = d;
      }
    }
    return distance <= 28 || !regionPath(polygon, frameSize).contains(q) ? _norm(nearest) : p;
  }

  List<Offset> get _guidedStroke {
    final points = List<Offset>.of(stroke);
    if (points.isNotEmpty) points[points.length - 1] = _snap(points.last);
    return points;
  }

  void _photoStart(ScaleStartDetails d) {
    if (busy) return;
    final n = _pointer(d.localFocalPoint);
    final k = sceneCellAt(scene, n.dx, n.dy);
    if (k == null) return;
    setState(() {
      active = k;
      busy = true;
      error = null;
    });
    photoStart = copyJson(scene);
    photoOrigin = d.localFocalPoint;
    photoChanged = false;
    photoCheckpoint = null;
  }

  void _photoMove(ScaleUpdateDetails d) {
    final start = photoStart;
    if (start == null) return;
    final next = copyJson(start);
    final source = (start['cells'] as List)[active] as Json;
    final cell = (next['cells'] as List)[active] as Json;
    final r = source['full_frame'] == true ? <double>[0, 0, 1, 1] : sceneRects(start)[active];
    final delta = _norm(d.localFocalPoint - photoOrigin);
    final zoom = (((source['zoom'] as num?)?.toDouble() ?? 1) * d.scale).clamp(1.0, 5.0);
    if (source['full_frame'] != true) cell['fit'] = 'Cover';
    cell['zoom'] = zoom;
    cell['pan_x'] = (((source['pan_x'] as num?)?.toDouble() ?? 0) - delta.dx / r[2] * 2 / zoom).clamp(-1.0, 1.0);
    cell['pan_y'] = (((source['pan_y'] as num?)?.toDouble() ?? 0) - delta.dy / r[3] * 2 / zoom).clamp(-1.0, 1.0);
    syncFraming(next, cell);
    if (!photoChanged) photoCheckpoint = c.checkpoint();
    photoChanged = true;
    photoPending = next;
    photoSave ??= _savePhoto();
  }

  Future<void> _savePhoto() async {
    try {
      await photoCheckpoint;
      while (photoPending != null) {
        final next = photoPending!;
        photoPending = null;
        await c.run('set_scene', {'index': widget.scene, 'scene': next, 'history': false});
      }
    } on EngineError catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      photoSave = null;
    }
  }

  Future<void> _photoEnd(ScaleEndDetails d) async {
    if (photoStart == null) return;
    await photoCheckpoint;
    await photoSave;
    photoStart = null;
    if (!mounted) return;
    setState(() {
      busy = false;
      if (photoChanged) {
        undos++;
        redos = 0;
      }
    });
  }

  void _start(DragStartDetails d) {
    if (busy) return;
    setState(() {
      error = null;
      strokeExited = false;
      stroke
        ..clear()
        ..add(_snap(_pointer(d.localPosition)));
    });
  }

  void _move(DragUpdateDetails d) {
    if (busy || stroke.isEmpty || strokeExited) return;
    final raw = _pointer(d.localPosition);
    final inside = regionPath(sceneRegions(scene)[active], frameSize).contains(Offset(raw.dx * frameSize.width, raw.dy * frameSize.height));
    if (!inside && stroke.length == 1) return;
    final p = inside ? raw : _snap(raw);
    strokeExited = !inside;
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
    final points = _guidedStroke;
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
        'full_frame': widget.fullFrame,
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
            IconButton(tooltip: '실행 취소', onPressed: !busy && undos > 0 ? () => _history(false) : null, icon: const Icon(Icons.undo)),
            IconButton(tooltip: '다시 실행', onPressed: !busy && redos > 0 ? () => _history(true) : null, icon: const Icon(Icons.redo)),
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
                    ChoiceChip(label: const Text('그리기'), selected: !photoMode, onSelected: busy ? null : (_) => setState(() => photoMode = false)),
                    const SizedBox(width: 8),
                    ChoiceChip(label: const Text('사진 조정'), selected: photoMode, onSelected: busy ? null : (_) => setState(() => photoMode = true)),
                    if (!photoMode) ...[
                      const SizedBox(width: 8),
                      FilterChip(label: const Text('직선 보정'), selected: !curved, onSelected: busy ? null : (v) => setState(() => curved = !v)),
                    ],
                    const Spacer(),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  photoMode ? '${active + 1}번 영역 · 사진을 끌어 이동 · 두 손가락으로 확대' : '${active + 1}번 영역 · ${curved ? '그린 곡선대로 분할' : '직선·대각선으로 보정'} · 가장자리·분할선에 자석 맞춤',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final ratio = c.project.width / c.project.height;
                    final w = math.min(box.maxWidth - 32, (box.maxHeight - 32) * ratio);
                    final size = Size(w, w / ratio);
                    frameOrigin = Offset((box.maxWidth - size.width) / 2, (box.maxHeight - size.height) / 2);
                    if (frameSize != size) {
                      frameSize = size;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _render();
                      });
                    }
                    return GestureDetector(
                      key: const ValueKey('draw-layout-surface'),
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onTapUp: busy
                          ? null
                          : (d) {
                              final n = _pointer(d.localPosition);
                              final k = sceneCellAt(scene, n.dx, n.dy);
                              if (k != null) {
                                setState(() {
                                  active = k;
                                  error = null;
                                });
                                c.select(Sel.scene, scene: widget.scene, cell: k);
                              }
                            },
                      onPanStart: photoMode ? null : _start,
                      onPanUpdate: photoMode ? null : _move,
                      onPanEnd: photoMode ? null : _end,
                      onPanCancel: photoMode ? null : () => setState(stroke.clear),
                      onScaleStart: photoMode ? _photoStart : null,
                      onScaleUpdate: photoMode ? _photoMove : null,
                      onScaleEnd: photoMode ? _photoEnd : null,
                      child: Center(
                        child: SizedBox(
                          key: const ValueKey('draw-layout-canvas'),
                          width: size.width,
                          height: size.height,
                          child: ClipRect(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                const ColoredBox(color: Colors.black),
                                if (frame != null) RawImage(image: frame, fit: BoxFit.fill),
                                CustomPaint(painter: RegionOutline(scene, active: active, showAll: true)),
                                CustomPaint(painter: _StrokePainter(_guidedStroke)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              SizedBox(
                height: 60,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    error ??
                        (widget.fullFrame
                            ? '완료를 누르면 각 조각의 등장 시간을 음악에 맞춰 찍을 수 있어요.'
                            : '사진 바깥에서 시작해도 가장자리에 붙어요. 각 도형은 사진으로 꽉 채워져요. 사진 조정에서 위치·확대를 바꾸세요. 완료 후 영역을 눌러 사진을 바꿀 수 있어요.'),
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
    if (points.isEmpty) return;
    final marker = Paint()..color = Colors.cyanAccent;
    for (final p in [points.first, if (points.length > 1) points.last]) {
      canvas.drawCircle(Offset(p.dx * size.width, p.dy * size.height), 5, marker);
    }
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
