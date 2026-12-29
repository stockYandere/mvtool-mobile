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

class MusicPlan {
  MusicPlan([Json? saved]) {
    if (saved == null) return;
    marks.addAll((saved['marks_ms'] as List).cast<int>());
    layouts.addAll((saved['layouts'] as Json).cast<String, String>());
  }

  // Insertion order matters for undo after seeking backwards.
  final marks = <int>[];
  final layouts = <String, String>{};

  Json encode() => {
    'marks_ms': [...marks],
    'layouts': {...layouts},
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
