import 'dart:math' as math;

/// Group source buckets independently of scrolling. Zoom can hide quieter
/// neighbours, but the winning peak always keeps its own timestamp.
void forEachPeak({
  required List<int> peaks,
  required int bucketMs,
  required List<(int, int)> parts,
  required int audioStart,
  required int visibleStart,
  required int visibleEnd,
  required double pxPerMs,
  required void Function(int timeMs, int level) draw,
}) {
  if (peaks.isEmpty || bucketMs <= 0 || pxPerMs <= 0) return;
  var stride = 1;
  while (stride * bucketMs * pxPerMs < 1.0) {
    stride *= 2;
  }
  var cursor = audioStart;
  for (final (from, to) in parts) {
    final offset = cursor - from;
    cursor = offset + to;
    if (cursor <= visibleStart || offset + from >= visibleEnd) continue;
    // Half-open source ranges keep removed audio out of the next part.
    final first = (from + bucketMs - 1) ~/ bucketMs;
    final limit = math.min(peaks.length, (to + bucketMs - 1) ~/ bucketMs);
    final left = math.max(from, visibleStart - offset);
    final right = math.min(to, visibleEnd - offset);
    final group = left ~/ bucketMs ~/ stride * stride;
    for (var i = group; i < limit && i * bucketMs < right; i += stride) {
      final end = math.min(limit, i + stride);
      var best = math.max(first, i);
      if (best >= end) continue;
      for (var k = best + 1; k < end; k++) {
        if (peaks[k] > peaks[best]) best = k;
      }
      final time = offset + best * bucketMs;
      if (time >= visibleStart && time < visibleEnd) draw(time, peaks[best]);
    }
  }
}

/// Project the original beat grid onto each retained interval. Round each
/// timestamp independently, so fractional tempos never accumulate error.
Iterable<int> visibleBeats({
  required (double, int) beat,
  required List<(int, int)> parts,
  required int audioStart,
  required int visibleStart,
  required int visibleEnd,
  required double pxPerMs,
}) sync* {
  final (bpm, origin) = beat;
  if (!bpm.isFinite || bpm < 1 || bpm > 1000 || pxPerMs <= 0) return;
  final period = 60000 / bpm;
  var stride = 1;
  while (period * stride * pxPerMs < 10) {
    stride *= 2;
  }
  var cursor = audioStart;
  int? previous;
  for (final (from, to) in parts) {
    final shift = cursor - from;
    cursor = shift + to;
    final left = math.max(from, visibleStart - shift);
    final right = math.min(to, visibleEnd - shift);
    if (left >= right) continue;
    final first = math.max(0, ((left - origin) / (period * stride)).floor()) * stride;
    for (var index = first; ; index += stride) {
      final source = (origin + index * period).round();
      if (source >= right) break;
      if (source < left) continue;
      final time = source + shift;
      if (previous != null && (time - previous) * pxPerMs < 5) continue;
      yield time;
      previous = time;
    }
  }
}

/// The ticker interpolates between Android position samples. Each seek or
/// splice starts a new generation so late replies cannot move the new clip.
class PreviewClock {
  PreviewClock(this.readPosition);

  final Future<int> Function() readPosition;
  int _generation = 0;
  int _base = 0;
  int _last = 0;
  int _elapsed = 0;
  int _nextRead = 0;
  bool _pending = false;

  void reset(int timeMs, [int elapsedMs = 0]) {
    _generation++;
    _base = timeMs - elapsedMs;
    _last = timeMs;
    _elapsed = elapsedMs;
    _nextRead = elapsedMs;
    _pending = false;
  }

  int tick(int elapsedMs) {
    _elapsed = elapsedMs;
    // Let the audio catch up without replaying a frame or a cut backwards.
    return _last = math.max(_last, _base + elapsedMs);
  }

  Future<void> follow(int timelineMinusSource) async {
    if (_pending || _elapsed < _nextRead) return;
    final generation = _generation;
    final sent = _elapsed;
    _nextRead = sent + 64;
    _pending = true;
    try {
      final source = await readPosition();
      if (generation != _generation || source < 0 || _elapsed - sent > 100) return;
      final sampleTime = (sent + _elapsed) ~/ 2;
      final delta = source + timelineMinusSource - (_base + sampleTime);
      if (delta.abs() > 6) _base += delta.clamp(-120, 120);
    } catch (_) {
      // The ticker remains usable when the platform player is unavailable.
    } finally {
      if (generation == _generation) _pending = false;
    }
  }
}
