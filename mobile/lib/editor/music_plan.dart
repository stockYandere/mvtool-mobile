import '../model.dart';

/// Marks stay at absolute song times even when SRT is loaded afterwards.
/// The start of a lyric or an instrumental gap already supplies its first image.
class MusicSpan {
  MusicSpan(this.start, this.end, this.label, this.lyric);
  final int start, end;
  final String label, lyric;
}

List<MusicSpan> musicSpans(List<Json> lyrics, int end) {
  final spans = <MusicSpan>[];
  var at = 0;
  for (var i = 0; i < lyrics.length && at < end; i++) {
    final row = lyrics[i];
    final start = (row['start_ms'] as int).clamp(at, end);
    final stop = (row['end_ms'] as int).clamp(start, end);
    if (start > at) spans.add(MusicSpan(at, start, at == 0 ? '전주' : '간주', ''));
    if (stop > start) spans.add(MusicSpan(start, stop, '${i + 1}', row['text'] as String));
    at = stop;
  }
  if (at < end) spans.add(MusicSpan(at, end, lyrics.isEmpty ? '음악' : '후주', ''));
  return spans;
}

const musicLayouts = {'cut': '순차 교체', 'columns': '좌우 분할', 'rows': '상하 분할', 'diagonal': '대각선', 'grid': '격자'};

typedef CharacterPoint = ({double x, double y});
typedef CharacterPositions = Map<int, CharacterPoint>;

CharacterPoint characterPoint(double x, double y) {
  double axis(double v) => (v.clamp(.035, .965) * 1000).round() / 1000;
  return (x: axis(x), y: axis(y));
}

class MusicPlan {
  MusicPlan([Json? saved]) {
    if (saved == null) return;
    marks.addAll((saved['marks_ms'] as List).cast<int>());
    layouts.addAll((saved['layouts'] as Json).cast<String, String>());
    final stored = saved['character_positions'];
    if (stored is! Json) return;
    for (final frame in stored.entries) {
      final time = int.tryParse(frame.key);
      final slots = frame.value;
      if (time == null || time < 0 || slots is! Json) continue;
      for (final entry in slots.entries) {
        final slot = int.tryParse(entry.key);
        if (slot == null || slot < 1 || slot > 32) continue;
        if (entry.value case {'x': num x, 'y': num y} when x.isFinite && y.isFinite) {
          place(time, slot, characterPoint(x.toDouble(), y.toDouble()));
        }
      }
    }
  }

  // Insertion order matters for undo after seeking backwards.
  final marks = <int>[];
  final layouts = <String, String>{};

  // Use absolute song time so inserting a beat never shifts other frames.
  final _positions = <int, CharacterPositions>{};
  CharacterPositions positionsAt(int time) => _positions[time] ?? const {};

  void place(int time, int slot, CharacterPoint? point) {
    final next = {...positionsAt(time)};
    if (point == null) {
      next.remove(slot);
    } else {
      next[slot] = point;
    }
    if (next.isEmpty) {
      _positions.remove(time);
    } else {
      _positions[time] = Map.unmodifiable(next);
    }
  }

  void copyPositions(int from, int to) {
    final source = _positions[from];
    if (source != null) _positions[to] = source;
  }

  void resetPositions(int time) => _positions.remove(time);

  void removeMark(int time) {
    marks.remove(time);
    resetPositions(time);
  }

  Json pointsJson(int time) => {
    for (final e in positionsAt(time).entries) '${e.key}': {'x': e.value.x, 'y': e.value.y},
  };

  Json encode() => {
    'marks_ms': [...marks],
    'layouts': {...layouts},
    if (_positions.isNotEmpty) 'character_positions': {for (final t in _positions.keys) '$t': pointsJson(t)},
  };

  List<int> times(MusicSpan span) => [span.start, ...marks.where((t) => t > span.start && t < span.end)]..sort();

  bool mark(MusicSpan span, int t) {
    if (t <= span.start || t >= span.end || marks.contains(t)) return false;
    marks.add(t);
    return true;
  }

  String layout(MusicSpan span, int count) {
    final key = layouts['${span.start}'];
    if (count < 2 || count > 6 || (key == 'grid' && count != 4 && count != 6)) return 'cut';
    return musicLayouts.containsKey(key) ? key! : 'cut';
  }
}
