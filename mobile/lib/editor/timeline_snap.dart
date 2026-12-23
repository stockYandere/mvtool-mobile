import 'dart:math' as math;

import '../model.dart';

/// Snapshot once per drag. Exclude the moving object by identity so a matching
/// edge on another track still counts, even when both started at the same time.
class TimelineSnap {
  TimelineSnap(Json project, {int? cut, int? lyric, int? overlayId, bool audio = false}) {
    var at = 0;
    final scenes = project.scenes;
    if (scenes.isNotEmpty) _edges.add(0);
    for (var i = 0; i < scenes.length; i++) {
      at += scenes[i]['duration_ms'] as int;
      if (i + 1 != cut) _edges.add(at);
    }
    final lines = project.lyrics;
    for (var i = 0; i < lines.length; i++) {
      if (i != lyric) _addSpan(lines[i]);
    }
    for (final o in project.overlays) {
      if (overlayId == null || o['id'] != overlayId) _addSpan(o);
    }
    if (!audio && project.audio != null) {
      at = project.audio!['timeline_start_ms'] as int;
      for (final (from, to) in project.audioParts()) {
        _edges.add(at);
        at += to - from;
        _edges.add(at);
      }
    }
  }

  final _edges = <int>{};

  void _addSpan(Json item) {
    _edges.add(item['start_ms'] as int);
    _edges.add(item['end_ms'] as int);
  }

  /// [length] is nonzero when moving a whole clip. Check both edges, keeping
  /// the clip length fixed. Never show a guide at an unreachable position.
  ({int time, int? guide}) resolve(int raw, double pxPerMs, {int minMs = 0, int? maxMs, int length = 0}) {
    final upper = maxMs == null ? null : math.max(minMs, maxMs);
    final free = math.max(minMs, upper == null ? raw : math.min(raw, upper));
    var time = free;
    int? guide;
    var distance = double.infinity;

    void consider(int position, int edge) {
      if (position < minMs || (upper != null && position > upper)) return;
      final d = (position - raw).abs() * pxPerMs;
      if (d <= 12 && d < distance) {
        distance = d;
        time = position;
        guide = edge;
      }
    }

    for (final edge in _edges) {
      consider(edge, edge);
      if (length > 0) consider(edge - length, edge);
    }
    return (time: time, guide: guide);
  }
}
