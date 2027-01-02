// CapCut-style timeline: the playhead stays in the middle and the tracks slide
// under it. Drag to scrub, pinch to zoom, tap to select, drag handles to trim.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../model.dart';
import '../theme.dart';
import 'controller.dart';
import 'preview.dart' show Throttle;
import 'timeline_snap.dart';
import 'timeline_sync.dart';

/// Small decoded thumbnails of picture files, shared by every painter.
class Thumbs extends ChangeNotifier {
  Thumbs._();
  static final instance = Thumbs._();
  final _images = <String, ui.Image?>{};

  ui.Image? get(String path) {
    if (_images.containsKey(path)) return _images[path];
    _images[path] = null;
    _load(path);
    return null;
  }

  Future<void> _load(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetHeight: 120);
      _images[path] = (await codec.getNextFrame()).image;
      notifyListeners();
    } catch (_) {}
  }
}

const _ruler = 22.0;
const _sceneH = 58.0;
const _audioH = 40.0;
const _laneH = 26.0;
const _gap = 6.0;
const _handle = 16.0;

enum _Mode { none, scrub, sceneEnd, sceneStart, overlayStart, overlayEnd, overlayMove, lyricStart, lyricEnd, audioMove, audioTrimStart, audioTrimEnd }

class Timeline extends StatefulWidget {
  const Timeline({super.key, required this.c, required this.onAddPhotos, required this.onFillGap});
  final EditorController c;
  final VoidCallback onAddPhotos;

  /// Tapped an empty slot: fill it with photos.
  final void Function(int scene) onFillGap;

  @override
  State<Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<Timeline> {
  double _pxPerMs = 0.05;
  double _zoomStart = 0.05;
  final _contacts = <int, Offset>{};
  bool _pinching = false;
  double _initialSpan = 0;
  Timer? _grace;
  ScaleStartDetails? _pendingStart;
  final _pendingMoves = <ScaleUpdateDetails>[];
  _Mode _mode = _Mode.none;
  Offset? _down;
  late TimelineSnap _targets;
  late Json _dragProject;
  int _grabMs = 0;
  int _minMs = 0;
  int? _maxMs;
  int _length = 0;
  int? _guide;

  // Original IDs stay stable across the live move_cut replies.
  ({int photo, int gap, int edge, int direction})? _gapTarget;
  double? _heldAt;
  static const _pushPastStop = 16.0; // logical pixels, independent of zoom
  Json? _editing;
  int _editIndex = 0;
  ({int photo, bool left, int edge})? _fixedTrim;
  late final Throttle _throttle = Throttle(widget.c);
  double _width = 0;

  // Long-press-and-drag range selection of scenes.
  int? _rangeAnchor;
  double _rangeX = 0;
  Timer? _edgeScroll;

  int? _sceneUnder(double x) {
    final t = _ms(x).clamp(0, math.max(0, c.project.totalMs - 1)).toInt();
    return c.project.sceneAt(t);
  }

  // Resolve once, by the first deliberate motion after the long press.
  // Sideways extends the selection. Lifting first carries only the source.
  bool _moving = false;
  bool _selecting = false;
  int? _sourceId;
  ({int index, int side})? _landing;
  OverlayEntry? _ghost;
  Offset _finger = Offset.zero;

  void _rangeStart(LongPressStartDetails d) {
    if (_pinching) return;
    final y = d.localPosition.dy;
    if (y < _scenesTop || y >= _scenesTop + _sceneH || c.entranceScene != null) return;
    final t = _ms(d.localPosition.dx);
    if (t < 0 || t > c.project.totalMs) return;
    final i = _sceneUnder(d.localPosition.dx);
    if (i == null) return;
    if (c.playing) c.pause();
    HapticFeedback.selectionClick();
    _rangeAnchor = i;
    _rangeX = d.localPosition.dx;
    _sourceId = c.project.scenes[i]['id'] as int;
    _edgeScroll = Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (!_moving && !_selecting) return;
      const edge = 42.0;
      final dx = _rangeX < edge ? _rangeX - edge : (_rangeX > _width - edge ? _rangeX - (_width - edge) : 0.0);
      if (dx == 0 || _rangeX < -12 || _rangeX > _width + 12) return;
      c.seek(c.playhead.value + (dx * .32 / _pxPerMs).round());
      _rangeExtend();
    });
  }

  void _lift(int index) {
    _moving = true;
    c.select(Sel.scene, scene: index);
    HapticFeedback.mediumImpact();
    final cells = (c.project.scenes[index]['cells'] as List).cast<Json>();
    final path = c.project.mediaById(cells.map((x) => x['media']).whereType<int>().firstOrNull)?['path'] as String?;
    _ghost = OverlayEntry(
      builder: (_) {
        final label = switch (_landing?.side) {
          -1 => '왼쪽 삽입',
          1 => '오른쪽 삽입',
          0 => isEmptyScene(c.project.scenes[_landing!.index]) ? '빈칸으로' : '서로 교환',
          _ => '이동 취소',
        };
        return Positioned(
          left: (_finger.dx - 39).clamp(0.0, math.max(0.0, _width - 78)),
          top: math.max(0, _finger.dy - 98),
          child: IgnorePointer(
            child: Material(
              color: panel,
              elevation: 5,
              borderRadius: BorderRadius.circular(6),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: 78,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 55,
                      width: 78,
                      child: path == null
                          ? const Icon(Icons.image)
                          : Image.file(File(path), fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, _, _) => const Icon(Icons.image)),
                    ),
                    Text(label, style: const TextStyle(fontSize: 11, color: Colors.white, height: 1.7)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_ghost!);
  }

  void _rangeMove(LongPressMoveUpdateDetails d) {
    final anchor = _rangeAnchor;
    if (anchor == null) return;
    _finger = d.globalPosition;
    _rangeX = d.localPosition.dx;
    if (!_moving && !_selecting) {
      final delta = d.offsetFromOrigin;
      if (delta.dy <= -14 && delta.dy.abs() >= delta.dx.abs() && !isEmptyScene(c.project.scenes[anchor])) {
        _lift(anchor);
      } else if (delta.dx.abs() >= 12) {
        _selecting = true;
      } else {
        return;
      }
    }
    _rangeExtend();
  }

  void _rangeExtend() {
    final anchor = _rangeAnchor;
    final i = _sceneUnder(_rangeX);
    if (anchor == null || i == null) return;
    if (_moving) {
      final start = _x(c.project.sceneStart(i));
      final end = _x(c.project.sceneStart(i + 1));
      final edge = math.min(24.0, (end - start) * .26);
      final side = isEmptyScene(c.project.scenes[i])
          ? 0
          : _rangeX < start + edge
          ? -1
          : _rangeX > end - edge
          ? 1
          : 0;
      final localY = (context.findRenderObject() as RenderBox).globalToLocal(_finger).dy;
      final cancel = _rangeX < -12 || _rangeX > _width + 12 || localY > _scenesTop + _sceneH + 32 || localY < -160 || i == anchor;
      final next = cancel ? null : (index: i, side: side);
      if (_landing != next) {
        HapticFeedback.selectionClick();
        setState(() => _landing = next);
      }
      _ghost?.markNeedsBuild();
    } else if (c.range != (math.min(anchor, i), math.max(anchor, i))) {
      c.selectRange(anchor, i);
    }
  }

  Future<void> _dropShot() async {
    final anchor = _rangeAnchor;
    final to = _landing;
    final id = _sourceId;
    if (anchor != null && !_moving && !_selecting) c.selectRange(anchor, anchor);
    _rangeDone();
    if (anchor == null || id == null || to == null) return;
    final index = await c.tryRun('drop_shot', {'from_id': id, 'onto_id': c.project.scenes[to.index]['id'], 'side': to.side}, (message) {
      if (mounted) toast(context, message);
    });
    if (mounted && index is int) {
      c.select(Sel.scene, scene: index);
      c.seek(c.project.sceneStart(index));
    }
  }

  void _rangeDone() {
    _edgeScroll?.cancel();
    _edgeScroll = null;
    _ghost?.remove();
    _ghost = null;
    _rangeAnchor = null;
    _sourceId = null;
    _moving = _selecting = false;
    if (_landing != null) setState(() => _landing = null);
  }

  @override
  void initState() {
    super.initState();
    c.timelineCutAt = _cutAt;
    c.fitTimeline = _fit;
  }

  @override
  void dispose() {
    _grace?.cancel();
    _edgeScroll?.cancel();
    _ghost?.remove();
    if (c.timelineCutAt == _cutAt) c.timelineCutAt = null;
    if (c.fitTimeline == _fit) c.fitTimeline = null;
    super.dispose();
  }

  double _fitScale(int distance) => (math.max(1.0, _width / 2 - 24) / math.max(1, distance)).clamp(0.0001, 0.6);

  /// Keep the same time under the centre line, even during playback.
  void _fit() {
    final total = c.total;
    if (total <= 0 || _width <= 0) return;
    final head = c.playhead.value;
    setState(() => _pxPerMs = _fitScale(math.max(head, total - head)));
  }

  /// The cut nearest a screen position over the timeline (where a dropped photo goes).
  TrayLanding? _cutAt(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(global);
    if (!(Offset.zero & box.size).contains(local)) return null;
    final p = c.project;
    if (p.scenes.isEmpty) return (scene: 0, after: false);
    final t = _ms(local.dx);
    final i = p.sceneAt(t.clamp(0, p.totalMs))!;
    final mid = p.sceneStart(i) + (p.scenes[i]['duration_ms'] as int) / 2;
    return (scene: i, after: t >= mid);
  }

  EditorController get c => widget.c;

  /// Rows: (top, height) of each track.
  double get _scenesTop => _ruler;
  double get _audioTop => _scenesTop + _sceneH + _gap;
  double get _lyricsTop => _audioTop + _audioH + _gap;
  double get _overlaysTop => _lyricsTop + _laneH + _gap;

  double _x(int ms) => _width / 2 + (ms - c.playhead.value) * _pxPerMs;
  int _ms(double x) => (c.playhead.value + (x - _width / 2) / _pxPerMs).round();

  List<int> _overlayLanes() {
    final ends = <int>[];
    final lanes = <int>[];
    for (final o in c.project.overlays) {
      final s = o['start_ms'] as int;
      var lane = ends.indexWhere((e) => e <= s);
      if (lane < 0) {
        lane = ends.length;
        ends.add(0);
      }
      ends[lane] = o['end_ms'] as int;
      lanes.add(lane);
    }
    return lanes;
  }

  void _tap(Offset p) {
    if (_pinching) return;
    final t = _ms(p.dx);
    final y = p.dy;
    final project = c.project;
    if (y >= _scenesTop && y < _scenesTop + _sceneH) {
      final i = project.sceneAt(t);
      if (i != null && t >= 0 && t <= project.totalMs) {
        if (isEmptyScene(project.scenes[i])) {
          widget.onFillGap(i);
        } else {
          c.sel == Sel.scene && c.scene == i ? c.deselect() : c.select(Sel.scene, scene: i);
        }
        return;
      }
    } else if (y >= _audioTop && y < _audioTop + _audioH) {
      final r = project.audioRange();
      if (r != null && t >= r.$1 && t <= r.$2) {
        // A tap picks the music part under the finger (for cutting).
        final part = project.audioSourceAt(math.min(t, r.$2 - 1))?.$1 ?? 0;
        if (c.sel == Sel.audio && c.audioPart == part) {
          c.deselect();
        } else {
          c.audioPart = part;
          c.select(Sel.audio);
        }
        return;
      }
    } else if (y >= _lyricsTop && y < _lyricsTop + _laneH) {
      final i = project.lyrics.indexWhere((l) => t >= (l['start_ms'] as int) && t < (l['end_ms'] as int));
      if (i >= 0) {
        c.select(Sel.lyric, lyric: i);
        return;
      }
    } else if (y >= _overlaysTop) {
      final lane = ((y - _overlaysTop) / _laneH).floor();
      final lanes = _overlayLanes();
      for (var i = project.overlays.length - 1; i >= 0; i--) {
        final o = project.overlays[i];
        if (lanes[i] == lane && t >= (o['start_ms'] as int) && t < (o['end_ms'] as int)) {
          c.select(Sel.overlay, overlay: o['id'] as int);
          return;
        }
      }
    }
    c.deselect();
  }

  // Test the original touch (before Flutter's drag threshold). On a short
  // clip both hit boxes can overlap, so choose the nearer edge.
  _Mode _handleAt(double x, int start, int end, _Mode left, _Mode right) {
    final dl = left == _Mode.none ? double.infinity : (x - _x(start)).abs();
    final dr = (x - _x(end)).abs();
    if (math.min(dl, dr) > _handle * 1.4) return _Mode.scrub;
    return dl < dr ? left : right;
  }

  // ScaleGestureRecognizer can end and restart as fingers are added or
  // lifted. Treat the whole contact sequence as a pinch until the last up.
  void _pointerDown(PointerDownEvent e) {
    if (_contacts.isEmpty) {
      _pinching = false;
      _down = e.localPosition;
      // Give a second finger time to land before a first move can pause,
      // seek or change a selected track. Short single drags flush on up.
      _grace?.cancel();
      _grace = Timer(const Duration(milliseconds: 75), _flushDrag);
    }
    _contacts[e.pointer] = e.localPosition;
    if (_contacts.length == 2) {
      _pinching = true;
      _finishDrag();
      _rangeDone();
      _beginZoom();
    }
  }

  double get _span => (_contacts.values.first - _contacts.values.last).distance;

  void _beginZoom() {
    _zoomStart = _pxPerMs;
    _initialSpan = math.max(1.0, _span);
  }

  void _pointerMove(PointerMoveEvent e) {
    if (!_contacts.containsKey(e.pointer)) return;
    _contacts[e.pointer] = e.localPosition;
    if (!_pinching || _contacts.length != 2) return;
    final minimum = math.min(0.004, _fitScale(c.total));
    final scale = (_zoomStart * _span / _initialSpan).clamp(minimum, 0.6);
    if (scale != _pxPerMs) setState(() => _pxPerMs = scale);
  }

  void _pointerEnd(PointerEvent e) {
    _contacts.remove(e.pointer);
    if (_contacts.length == 2) _beginZoom();
    if (e is PointerCancelEvent) _finishDrag();
  }

  void _flushDrag() {
    _grace?.cancel();
    _grace = null;
    final start = _pendingStart;
    _pendingStart = null;
    if (_pinching || start == null) return;
    // Preserve contact, push and pull-back events even for a very short
    // trim. A push can end the drag, so drain from a separate snapshot.
    final moves = _pendingMoves.toList();
    _pendingMoves.clear();
    _start(start);
    for (final move in moves) {
      _update(move);
    }
  }

  void _start(ScaleStartDetails d) {
    if (_pinching || d.pointerCount > 1) return;
    if (_grace != null) {
      _pendingStart = d;
      return;
    }
    final p = _down ?? d.localFocalPoint;
    final y = p.dy;
    _fixedTrim = null;
    _gapTarget = null;
    _heldAt = null;
    _mode = _Mode.scrub;
    if (c.playing) c.pause();
    final project = c.project;
    _minMs = 0;
    _maxMs = null;
    _length = 0;
    int? cut, lyric, overlayId;
    var audio = false;
    final touch = _ms(p.dx);
    var anchor = touch;
    if (c.sel == Sel.scene && c.scene != null && y >= _scenesTop && y < _scenesTop + _sceneH) {
      final i = c.scene!;
      final start = project.sceneStart(i);
      final end = project.sceneStart(i + 1);
      _mode = _handleAt(p.dx, start, end, i == 0 ? _Mode.none : _Mode.sceneStart, _Mode.sceneEnd);
      if (_mode == _Mode.scrub) return;
      final edges = project.cueEdges;
      final left = _mode == _Mode.sceneStart;
      final locked = left ? edges.starts.contains(start) : edges.ends.contains(end);
      final beside = left ? edges.ends.contains(start) : edges.starts.contains(end);
      if (locked || (beside && isEmptyScene(project.scenes[i]))) {
        _mode = _Mode.none;
        return;
      }
      _editIndex = _mode == _Mode.sceneEnd ? i + 1 : i;
      cut = _editIndex;
      anchor = _mode == _Mode.sceneEnd ? end : start;
      final scenes = project.scenes;
      int minimum(int index) => math.min(100, scenes[index]['duration_ms'] as int);
      _minMs = project.sceneStart(cut - 1) + minimum(cut - 1);
      if (cut < scenes.length) _maxMs = project.sceneStart(cut + 1) - minimum(cut);
      final direction = _mode == _Mode.sceneEnd ? 1 : -1;
      final other = i + direction;
      if (beside) {
        _fixedTrim = (photo: scenes[i]['id'] as int, left: left, edge: anchor);
        if (left) {
          _minMs = start;
        } else {
          _maxMs = end;
        }
      } else if (other >= 0 && other < scenes.length && !isEmptyScene(scenes[i]) && isEmptyScene(scenes[other])) {
        _gapTarget = (
          photo: scenes[i]['id'] as int,
          gap: scenes[other]['id'] as int,
          edge: project.sceneStart(direction > 0 ? other + 1 : other),
          direction: direction,
        );
      }
    } else if (c.sel == Sel.overlay && y >= _overlaysTop) {
      final o = c.selectedOverlay;
      if (o == null) return;
      final lane = _overlayLanes()[project.overlays.indexOf(o)];
      final top = _overlaysTop + lane * _laneH;
      if (y < top || y >= top + _laneH) return;
      overlayId = o['id'] as int;
      _editing = copyJson(o);
      final (s, e) = (o['start_ms'] as int, o['end_ms'] as int);
      _mode = _handleAt(p.dx, s, e, _Mode.overlayStart, _Mode.overlayEnd);
      if (_mode == _Mode.scrub && touch > s && touch < e) {
        _mode = _Mode.overlayMove;
        _length = e - s;
      }
      anchor = _mode == _Mode.overlayEnd ? e : s;
      if (_mode == _Mode.overlayEnd) _minMs = s + 100;
      if (_mode == _Mode.overlayStart) _maxMs = e - 100;
    } else if (c.sel == Sel.lyric && c.lyric != null && y >= _lyricsTop && y < _lyricsTop + _laneH) {
      _editIndex = c.lyric!;
      lyric = _editIndex;
      final line = project.lyrics[_editIndex];
      final (s, e) = (line['start_ms'] as int, line['end_ms'] as int);
      _mode = _handleAt(p.dx, s, e, _Mode.lyricStart, _Mode.lyricEnd);
      anchor = _mode == _Mode.lyricEnd ? e : s;
      final limits = lyricEdgeLimits(project.lyrics, _editIndex, start: _mode == _Mode.lyricStart);
      _minMs = limits.minMs;
      _maxMs = limits.maxMs;
    } else if (c.sel == Sel.audio && y >= _audioTop && y < _audioTop + _audioH) {
      final r = project.audioRange();
      final parts = project.audioParts();
      if (r == null || parts.isEmpty) return;
      audio = true;
      _mode = _handleAt(p.dx, r.$1, r.$2, _Mode.audioTrimStart, _Mode.audioTrimEnd);
      anchor = _mode == _Mode.audioTrimEnd ? r.$2 : r.$1;
      if (_mode == _Mode.audioTrimStart) {
        _minMs = math.max(0, r.$1 - parts.first.$1);
        _maxMs = r.$1 + math.max(0, parts.first.$2 - parts.first.$1 - 100);
      } else if (_mode == _Mode.audioTrimEnd) {
        final duration = project.audioMedia()!['duration_ms'] as int? ?? 0;
        _minMs = r.$2 - (parts.last.$2 - parts.last.$1) + 100;
        _maxMs = r.$2 + duration - parts.last.$2;
        if (_maxMs! < _minMs) {
          _mode = _Mode.scrub;
          return;
        }
      } else if (touch >= r.$1 && touch <= r.$2) {
        _mode = _Mode.audioMove;
        _editing = copyJson(project.audio!);
        _length = r.$2 - r.$1;
      }
    }
    if (_mode == _Mode.scrub) return;
    _dragProject = project;
    _grabMs = touch - anchor;
    _targets = TimelineSnap(project, cut: cut, lyric: lyric, overlayId: overlayId, audio: audio);
    c.checkpoint();
  }

  void _finishDrag() {
    _grace?.cancel();
    _grace = null;
    _pendingStart = null;
    _pendingMoves.clear();
    _mode = _Mode.none;
    _fixedTrim = null;
    _gapTarget = null;
    _heldAt = null;
    _editing = null;
    _down = null;
    if (_guide != null) setState(() => _guide = null);
  }

  /// Catch on the ordinary trim limit first. Even a fast initial swipe
  /// has to continue past that contact point in a later pointer update.
  bool _pushGap(int raw) {
    final target = _gapTarget;
    if (target == null) return false;
    final stop = target.direction > 0 ? _maxMs! : _minMs;
    final over = (raw - stop) * target.direction * _pxPerMs;
    if (over < 0) {
      if (_heldAt != null) setState(() => _heldAt = null);
      return false;
    }
    if (_heldAt == null) {
      HapticFeedback.selectionClick();
      setState(() {
        _heldAt = over;
        _guide = target.edge;
      });
      _throttle.send('move_cut', {'cut': _editIndex, 't': stop});
    } else if (over - _heldAt! >= _pushPastStop && (raw - target.edge) * target.direction >= 0) {
      // The original drag checkpoint covers both trimming and removing.
      // Ignore all further moves until lift, including over another gap.
      _finishDrag();
      HapticFeedback.mediumImpact();
      _throttle.send('absorb_gap', {'photo_id': target.photo, 'gap_id': target.gap});
    }
    return true;
  }

  void _update(ScaleUpdateDetails d) {
    if (_pinching || d.pointerCount > 1) return;
    if (_pendingStart != null) {
      _pendingMoves.add(d);
      return;
    }
    if (_mode == _Mode.none) return;
    if (_mode == _Mode.scrub) {
      c.seek((c.playhead.value - d.focalPointDelta.dx / _pxPerMs).round());
      return;
    }
    final raw = _ms(d.localFocalPoint.dx) - _grabMs;
    if (_pushGap(raw)) return;
    final result = _targets.resolve(raw, _pxPerMs, minMs: _minMs, maxMs: _maxMs, length: _length);
    if (result.guide != _guide) {
      if (result.guide != null) HapticFeedback.selectionClick();
      setState(() => _guide = result.guide);
    }
    final t = result.time;
    switch (_mode) {
      case _Mode.sceneEnd || _Mode.sceneStart:
        final trim = _fixedTrim;
        if (trim != null) {
          _throttle.send('trim_against_cue', {'photo_id': trim.photo, 'left': trim.left, 'edge': trim.edge, 't': t});
        } else {
          _throttle.send('move_cut', {'cut': _editIndex, 't': t});
        }
      case _Mode.overlayStart || _Mode.overlayEnd || _Mode.overlayMove:
        final o = copyJson(_editing!);
        o[_mode == _Mode.overlayEnd ? 'end_ms' : 'start_ms'] = t;
        if (_mode == _Mode.overlayMove) o['end_ms'] = t + _length;
        _throttle.send('set_overlay', {'overlay': o});
      case _Mode.lyricStart || _Mode.lyricEnd:
        // Apply every drag update against the same immutable cue snapshot.
        final lyrics = [for (final l in _dragProject.lyrics) copyJson(l)];
        lyrics[_editIndex][_mode == _Mode.lyricEnd ? 'end_ms' : 'start_ms'] = t;
        _throttle.send('set_lyrics', {'lyrics': lyrics});
      case _Mode.audioMove:
        final track = copyJson(_editing!)..['timeline_start_ms'] = t;
        _throttle.send('set_audio_track', {'track': track});
      case _Mode.audioTrimStart || _Mode.audioTrimEnd:
        _throttle.send('audio_trim', {'start': _mode == _Mode.audioTrimStart, 't': t});
      case _Mode.none || _Mode.scrub:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _width = box.maxWidth;
        final lanes = _overlayLanes();
        final laneCount = lanes.isEmpty ? 1 : lanes.reduce(math.max) + 1;
        final height = _overlaysTop + laneCount * _laneH + 8;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _tap(d.localPosition),
          onLongPressStart: _rangeStart,
          onLongPressMoveUpdate: _rangeMove,
          onLongPressEnd: (_) => _dropShot(),
          onLongPressCancel: _rangeDone,
          onScaleStart: _start,
          onScaleUpdate: _update,
          onScaleEnd: (_) {
            _flushDrag();
            _finishDrag();
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _pointerDown,
            onPointerMove: _pointerMove,
            onPointerUp: _pointerEnd,
            onPointerCancel: _pointerEnd,
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                height: math.max(height, box.maxHeight.isFinite ? box.maxHeight : height),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(painter: _TimelinePainter(this, lanes, Listenable.merge([c, c.playhead, c.timelineDrop, Thumbs.instance]))),
                    ),
                    // Add photos at the end of the track, like CapCut's "+".
                    ValueListenableBuilder<int>(
                      valueListenable: c.playhead,
                      builder: (context, t, _) {
                        final x = _x(c.project.totalMs) + 8;
                        return Positioned(
                          left: x.clamp(_width / 2 + 8, _width - 52),
                          top: _scenesTop + (_sceneH - 44) / 2,
                          child: Material(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            child: InkWell(
                              onTap: widget.onAddPhotos,
                              borderRadius: BorderRadius.circular(8),
                              child: const SizedBox(width: 44, height: 44, child: Icon(Icons.add, color: Colors.black)),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter(this.s, this.lanes, Listenable repaint) : super(repaint: repaint);
  final _TimelineState s;
  final List<int> lanes;

  EditorController get c => s.c;

  void _label(Canvas canvas, String text, Offset at, {double size = 11, Color color = Colors.white, double? maxWidth, bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: size, color: color, fontWeight: bold ? FontWeight.w600 : null),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth ?? 400);
    tp.paint(canvas, at);
  }

  void _handles(Canvas canvas, Rect r, {bool left = true, bool right = true}) {
    final paint = Paint()..color = Colors.white;
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
    canvas.drawRRect(
      rr,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
    for (final x in [if (left) r.left, if (right) r.right - _handle]) {
      final h = RRect.fromRectAndRadius(Rect.fromLTWH(x, r.top, _handle, r.height), const Radius.circular(5));
      canvas.drawRRect(h, paint);
      final mid = x + _handle / 2;
      canvas.drawLine(
        Offset(mid, r.center.dy - 7),
        Offset(mid, r.center.dy + 7),
        Paint()
          ..color = Colors.black54
          ..strokeWidth = 2,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final p = c.project;
    final w = size.width;
    final pxPerMs = s._pxPerMs;
    final visible = Rect.fromLTWH(0, 0, w, size.height);
    canvas.clipRect(visible);

    // Ruler: a label every 1/2/5/10… seconds depending on zoom.
    final steps = [500, 1000, 2000, 5000, 10000, 30000, 60000];
    final step = steps.firstWhere((st) => st * pxPerMs >= 70, orElse: () => 60000);
    final first = (s._ms(0) ~/ step) * step;
    for (var t = math.max(0, first); s._x(t) < w; t += step) {
      final x = s._x(t);
      canvas.drawLine(Offset(x, 14), Offset(x, 20), Paint()..color = Colors.white38);
      _label(canvas, formatTime(t, tenths: step < 1000), Offset(x + 3, 2), size: 10, color: Colors.white54);
    }

    // Scenes.
    var start = 0;
    final sceneTop = s._scenesTop;
    for (var i = 0; i < p.scenes.length; i++) {
      final scene = p.scenes[i];
      final d = scene['duration_ms'] as int;
      final lyricNumber = p.lyrics.indexWhere((l) => l['start_ms'] == start && l['end_ms'] == start + d) + 1;
      final gap = math.min(1.0, d * pxPerMs * 0.1);
      final r = Rect.fromLTWH(s._x(start) + gap, sceneTop, d * pxPerMs - 2 * gap, _sceneH);
      start += d;
      if (r.right < 0 || r.left > w) continue;
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
      canvas.save();
      canvas.clipRRect(rr);
      final empty = isEmptyScene(scene);
      canvas.drawRect(r, Paint()..color = empty ? bg : sceneColor);
      if (empty) {
        // An empty slot: outlined, with a "+" to fill it.
        canvas.drawRRect(
          rr.deflate(1),
          Paint()
            ..color = Colors.white24
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
        if (r.width > 24) _label(canvas, '+', Offset(r.center.dx - 6, r.top + 8), size: 20, color: Colors.white54);
      }
      final cells = (scene['cells'] as List).cast<Json>();
      final pics = [for (final cell in cells) p.mediaById(cell['media'] as int?)?['path'] as String?].whereType<String>().toList();
      if (pics.isNotEmpty) {
        // Repeat thumbnails along the clip, cycling through its pictures.
        var x = r.left;
        var k = 0;
        while (x < r.right && x < w) {
          final img = Thumbs.instance.get(pics[k % pics.length]);
          const tw = _sceneH * 0.8;
          if (x + tw > 0 && img != null) {
            final src = _cover(img.width.toDouble(), img.height.toDouble(), tw / _sceneH);
            canvas.drawImageRect(img, src, Rect.fromLTWH(x, r.top, tw, _sceneH), Paint()..filterQuality = FilterQuality.low);
          }
          x += tw;
          k++;
        }
      }
      final fadeIn = (scene['fade_in_ms'] as int? ?? 0).clamp(0, d);
      if (fadeIn > 0 && r.width > 4) {
        final area = Rect.fromLTRB(r.left, r.top, r.left + fadeIn * pxPerMs, r.bottom);
        canvas.drawRect(area, Paint()..shader = const LinearGradient(colors: [Colors.black87, Colors.transparent]).createShader(area));
      }
      final fade = (scene['fade_out_ms'] as int? ?? 0).clamp(0, d);
      if (fade > 0 && r.width > 4) {
        final area = Rect.fromLTRB(r.right - fade * pxPerMs, r.top, r.right, r.bottom);
        canvas.drawRect(area, Paint()..shader = const LinearGradient(colors: [Colors.transparent, Colors.black87]).createShader(area));
      }
      if (r.width > 46) {
        canvas.drawRect(Rect.fromLTWH(r.left, r.bottom - 16, r.width, 16), Paint()..color = Colors.black54);
        final tmpl = scene['template'] as String;
        final layoutLabel = (scene['regions'] as List?)?.isNotEmpty == true ? '그리기 ${sceneRegions(scene).length}칸' : templates[tmpl];
        final inset = c.sel == Sel.scene && c.scene == i ? _handle + 4 : 4.0;
        _label(
          canvas,
          empty
              ? '${lyricNumber > 0 ? 'SRT $lyricNumber · 빈 곳' : '가사 없음 · 빈 곳'} · ${formatSeconds(d)}'
              : '${lyricNumber > 0 ? 'SRT $lyricNumber · ' : ''}${formatSeconds(d)}${tmpl == 'Single' && (scene['regions'] as List?)?.isNotEmpty != true ? '' : ' · $layoutLabel'}',
          Offset(r.left + inset, r.bottom - 15),
          size: 10,
          maxWidth: math.max(4, r.width - inset * 2),
        );
      }
      canvas.restore();
      final tr = (scene['transition'] as Json?)?['kind'];
      if (i > 0 && tr != null && tr != 'None') {
        final cx = r.left - 1;
        canvas.drawCircle(Offset(cx, r.center.dy), 7, Paint()..color = Colors.white);
        canvas.drawLine(
          Offset(cx - 3, r.center.dy),
          Offset(cx + 3, r.center.dy),
          Paint()
            ..color = Colors.black
            ..strokeWidth = 1.5,
        );
      }
      if (c.sel == Sel.scene && c.scene == i) {
        final edges = p.cueEdges;
        _handles(
          canvas,
          r,
          left: i > 0 && !edges.starts.contains(start - d) && !(empty && edges.ends.contains(start - d)),
          right: !edges.ends.contains(start) && !(empty && edges.starts.contains(start)),
        );
      }
    }

    // Where a dragged tray photo would be inserted.
    final tray = c.timelineDrop.value;
    final landing = s._landing;
    final cut = tray != null
        ? tray.scene + (tray.after ? 1 : 0)
        : landing == null || landing.side == 0
        ? null
        : landing.index + (landing.side > 0 ? 1 : 0);
    if (landing != null && landing.side == 0) {
      final rect = Rect.fromLTRB(s._x(p.sceneStart(landing.index)), sceneTop, s._x(p.sceneStart(landing.index + 1)), sceneTop + _sceneH);
      canvas.drawRect(rect, Paint()..color = const Color(0x667C5CFF));
      canvas.drawRect(
        rect,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
    }
    if (cut != null) {
      final x = s._x(p.sceneStart(cut));
      final mark = Paint()..color = accent;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x - 2.5, sceneTop - 4, 5, _sceneH + 8), const Radius.circular(3)), mark);
      canvas.drawCircle(Offset(x, sceneTop + _sceneH / 2), 13, mark);
      _label(canvas, '+', Offset(x - 5, sceneTop + _sceneH / 2 - 11), size: 18, bold: true);
    }

    // A range of scenes chosen by long-press and drag: one frame around all of them.
    final chosen = c.range;
    if (chosen != null) {
      final left = s._x(p.sceneStart(chosen.$1));
      final right = s._x(p.sceneStart(chosen.$2 + 1));
      final r = Rect.fromLTRB(left, sceneTop, right, sceneTop + _sceneH);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)), Paint()..color = const Color(0x557C5CFF));
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(6)),
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      final n = chosen.$2 - chosen.$1 + 1;
      _label(canvas, '$n개 선택', Offset(math.max(left, 0) + 6, sceneTop + 4), size: 12, bold: true);
    }

    // Music with its waveform.
    final range = p.audioRange();
    final a = p.audio;
    final audioTop = s._audioTop;
    if (range != null && a != null) {
      final r = Rect.fromLTRB(s._x(range.$1), audioTop, s._x(range.$2), audioTop + _audioH);
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
      canvas.save();
      canvas.clipRRect(rr);
      canvas.drawRect(r, Paint()..color = const Color(0xFF124B43));
      final parts = p.audioParts();
      if (c.peaks.isNotEmpty) {
        final wave = Paint()..color = const Color(0xFFA2F3DD);
        final width = math.max(1.1, c.peakMs * pxPerMs);
        final center = r.center.dy + 5;
        canvas.drawLine(Offset(r.left, center), Offset(r.right, center), Paint()..color = Colors.white24);
        forEachPeak(
          peaks: c.peaks,
          bucketMs: c.peakMs,
          parts: parts,
          audioStart: range.$1,
          visibleStart: s._ms(-width),
          visibleEnd: s._ms(w + width),
          pxPerMs: pxPerMs,
          draw: (time, peak) {
            if (peak == 0) return;
            final h = math.max(1.0, peak / 255 * (_audioH - 16));
            canvas.drawRect(Rect.fromCenter(center: Offset(s._x(time), center), width: width, height: h), wave);
          },
        );
      }
      final beat = c.sourceBeat;
      if (beat != null) {
        final guide = Paint()
          ..strokeWidth = 1.2
          ..color = const Color(0xFFFFD363);
        final shadow = Paint()
          ..strokeWidth = 2.6
          ..color = Colors.black45;
        for (final time in visibleBeats(
          beat: beat,
          parts: parts,
          audioStart: range.$1,
          visibleStart: s._ms(-2),
          visibleEnd: s._ms(w + 2),
          pxPerMs: pxPerMs,
        )) {
          final x = s._x(time);
          final top = Offset(x, r.top + 14);
          final bottom = Offset(x, r.bottom - 2);
          canvas.drawLine(top, bottom, shadow);
          canvas.drawLine(top, bottom, guide);
          canvas.drawCircle(top, 1.6, guide);
        }
      }
      // Cuts between kept parts.
      for (var i = 1; i < parts.length; i++) {
        final x = s._x(p.audioPartStart(i));
        canvas.drawRect(Rect.fromLTWH(x - 1.5, r.top, 3, r.height), Paint()..color = bg);
      }
      final labelX = math.max(r.left + (c.sel == Sel.audio ? _handle : 0), 0.0) + 5;
      final available = math.min(w, r.right - (c.sel == Sel.audio ? _handle : 0)) - labelX - 5;
      if (available > 16) {
        final prefix = beat == null ? '♪' : '${beat.$1.round()} BPM ·';
        _label(canvas, '$prefix ${p.audioMedia()?['name'] ?? ''}', Offset(labelX, r.top), size: 9, maxWidth: available);
      }
      canvas.restore();
      if (c.sel == Sel.audio) {
        // The whole music with trim handles; the chosen part outlined inside it.
        _handles(canvas, r);
        if (parts.length > 1 && c.audioPart < parts.length) {
          final from = p.audioPartStart(c.audioPart);
          final part = Rect.fromLTRB(s._x(from), audioTop + 3, s._x(from + parts[c.audioPart].$2 - parts[c.audioPart].$1), audioTop + _audioH - 3);
          canvas.drawRect(
            part,
            Paint()
              ..color = const Color(0xFFFFD54F)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2,
          );
        }
      }
    } else {
      _label(canvas, '♪ 음악 없음', Offset(w / 2 + 8, audioTop + 12), size: 11, color: Colors.white30);
    }

    // Lyrics.
    final lyricTop = s._lyricsTop;
    for (var i = 0; i < p.lyrics.length; i++) {
      final l = p.lyrics[i];
      final r = Rect.fromLTRB(s._x(l['start_ms'] as int) + 0.5, lyricTop, s._x(l['end_ms'] as int) - 0.5, lyricTop + _laneH);
      if (r.right < 0 || r.left > w) continue;
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = lyricColor);
      _label(canvas, l['text'] as String, Offset(r.left + 4, r.top + 6), size: 11, maxWidth: math.max(4, r.width - 8));
      if (c.sel == Sel.lyric && c.lyric == i) _handles(canvas, r);
    }
    if (p.lyrics.isEmpty) _label(canvas, '가사 없음', Offset(w / 2 + 8, lyricTop + 6), size: 11, color: Colors.white30);

    // Texts and stickers.
    final overlayTop = s._overlaysTop;
    for (var i = 0; i < p.overlays.length; i++) {
      final o = p.overlays[i];
      final top = overlayTop + lanes[i] * _laneH;
      final r = Rect.fromLTRB(s._x(o['start_ms'] as int) + 0.5, top + 1, s._x(o['end_ms'] as int) - 0.5, top + _laneH - 1);
      if (r.right < 0 || r.left > w) continue;
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)), Paint()..color = overlayColor);
      final text = o['text'] as String?;
      final name = text ?? (p.mediaById(o['media'] as int?)?['name'] as String? ?? '스티커');
      _label(canvas, '${text != null ? 'T' : '★'} $name', Offset(r.left + 4, r.top + 5), size: 11, maxWidth: math.max(4, r.width - 8));
      if (c.sel == Sel.overlay && c.overlay == o['id']) _handles(canvas, r);
    }

    // Playhead.
    final mid = w / 2;
    canvas.drawLine(
      Offset(mid, 0),
      Offset(mid, size.height),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2,
    );
    canvas.drawCircle(Offset(mid, 3), 4, Paint()..color = Colors.white);
    final guide = s._guide;
    if (guide != null) {
      final x = s._x(guide);
      final paint = Paint()
        ..color = const Color(0xFF59FFE2)
        ..strokeWidth = 2;
      canvas.drawLine(Offset(x, _ruler), Offset(x, size.height), paint);
      canvas.drawCircle(Offset(x, _ruler), 4, paint);
      if (s._heldAt != null) {
        final left = (x - 60).clamp(0.0, math.max(0.0, w - 120)).toDouble();
        final box = Rect.fromLTWH(left, 0, 120, _ruler);
        canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(5)), paint);
        _label(canvas, '더 밀면 빈칸 제거', Offset(left + 14, 3), size: 12, color: Colors.black, bold: true);
      }
    }
  }

  /// Source rect of an image cropped to [aspect] (w / h), centred.
  Rect _cover(double iw, double ih, double aspect) {
    if (iw / ih > aspect) {
      final cw = ih * aspect;
      return Rect.fromLTWH((iw - cw) / 2, 0, cw, ih);
    }
    final ch = iw / aspect;
    return Rect.fromLTWH(0, (ih - ch) / 2, iw, ch);
  }

  @override
  bool shouldRepaint(_TimelinePainter old) => true;
}
