// Read helpers over the project JSON the engine returns, and Korean labels
// for its enums (the same names as the desktop editor).

import 'dart:math' as math;

typedef Json = Map<String, dynamic>;

const templates = <String, String>{
  'Single': '1칸',
  'Columns2': '2칸 좌우',
  'Rows2': '2칸 위아래',
  'DiagonalLeft': '좌대각',
  'DiagonalRight': '우대각',
  'SlantLeft': '좌기울기',
  'SlantRight': '우기울기',
  'Columns3': '3칸 좌우',
  'Rows3': '3칸 위아래',
  'BigLeft3': '큰 왼쪽 + 2',
  'BigTop3': '큰 위 + 2',
  'Grid4': '4칸',
  'Grid6': '6칸',
};

const templateCells = <String, int>{
  'Single': 1,
  'Columns2': 2,
  'Rows2': 2,
  'DiagonalLeft': 2,
  'DiagonalRight': 2,
  'SlantLeft': 2,
  'SlantRight': 2,
  'Columns3': 3,
  'Rows3': 3,
  'BigLeft3': 3,
  'BigTop3': 3,
  'Grid4': 4,
  'Grid6': 6,
};

// Cell zero is always on the left. Use the same points for the picker,
// saved masks, preview hit testing and export.
const splitEdges = <String, (double, double)>{'DiagonalLeft': (0, 1), 'DiagonalRight': (1, 0), 'SlantLeft': (.35, .65), 'SlantRight': (.65, .35)};

List<List<List<double>>> splitPolygons(String key) {
  final (top, bottom) = splitEdges[key]!;
  return [
    [
      if (top > 0) [0, 0],
      [top, 0],
      [bottom, 1],
      if (bottom > 0) [0, 1],
    ],
    [
      [top, 0],
      if (top < 1) [1, 0],
      if (bottom < 1) [1, 1],
      [bottom, 1],
    ],
  ];
}

Json layoutArgs(String key) {
  if (!splitEdges.containsKey(key)) return {'template': key};
  return {
    'template': 'Columns2',
    'regions': [
      for (final poly in splitPolygons(key))
        [
          for (final p in poly) {'x': p[0], 'y': p[1]},
        ],
    ],
  };
}

/// Normalized cell rectangles `[x, y, w, h]` of a template (divider at [ratio]).
List<List<double>> templateRects(String t, [double ratio = 0.5]) {
  if (splitEdges.containsKey(t)) {
    final (a, b) = splitEdges[t]!;
    return [
      [0, 0, math.max(a, b), 1],
      [math.min(a, b), 0, 1 - math.min(a, b), 1],
    ];
  }
  final r = ratio.clamp(0.1, 0.9);
  const third = 1 / 3;
  switch (t) {
    case 'Columns2':
      return [
        [0, 0, r, 1],
        [r, 0, 1 - r, 1],
      ];
    case 'Rows2':
      return [
        [0, 0, 1, r],
        [0, r, 1, 1 - r],
      ];
    case 'Columns3':
      return [
        for (var i = 0; i < 3; i++) [i * third, 0, third, 1],
      ];
    case 'Rows3':
      return [
        for (var i = 0; i < 3; i++) [0, i * third, 1, third],
      ];
    case 'BigLeft3':
      return [
        [0, 0, 0.6, 1],
        [0.6, 0, 0.4, 0.5],
        [0.6, 0.5, 0.4, 0.5],
      ];
    case 'BigTop3':
      return [
        [0, 0, 1, 0.6],
        [0, 0.6, 0.5, 0.4],
        [0.5, 0.6, 0.5, 0.4],
      ];
    case 'Grid4':
      return [
        [0, 0, r, 0.5],
        [r, 0, 1 - r, 0.5],
        [0, 0.5, r, 0.5],
        [r, 0.5, 1 - r, 0.5],
      ];
    case 'Grid6':
      return [
        for (var i = 0; i < 6; i++) [(i % 3) * third, (i ~/ 3) * 0.5, third, 0.5],
      ];
    default:
      return [
        [0, 0, 1, 1],
      ];
  }
}

const motions = <String, String>{
  'None': '없음',
  'Auto': '자동',
  'ZoomIn': '확대',
  'ZoomOut': '축소',
  'PanLeft': '왼쪽으로',
  'PanRight': '오른쪽으로',
  'PanUp': '위로',
  'PanDown': '아래로',
};

const transitions = <String, String>{'None': '없음', 'Crossfade': '디졸브', 'FadeBlack': '검은 화면', 'SlideLeft': '왼쪽 밀기', 'SlideUp': '위로 밀기'};

const filters = <String, String>{'None': '원본', 'Mono': '흑백', 'Vintage': '빈티지', 'Warm': '따뜻하게', 'Cool': '차갑게', 'Vivid': '선명하게', 'Faded': '바랜', 'Film': '필름'};

const textAnims = <String, String>{'None': '없음', 'Fade': '서서히', 'Pop': '톡', 'Rise': '떠오르기', 'Typewriter': '타자기'};

const aspects = <(String, int, int)>[('9:16', 1080, 1920), ('16:9', 1920, 1080), ('1:1', 1080, 1080), ('4:5', 1080, 1350), ('3:4', 1080, 1440)];

String formatTime(int ms, {bool tenths = false}) {
  final s = ms ~/ 1000;
  final base = '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  return tenths ? '$base.${(ms % 1000) ~/ 100}' : base;
}

String formatSeconds(int ms) => '${(ms / 1000).toStringAsFixed(1)}초';

/// Display the exact automatic fade policy used by the native renderer.
int entranceFadeMs(Json scene, int cell, int fps) {
  final cells = scene['cells'] as List;
  final e = cells[cell]['entrance'] as Json?;
  if (e == null) return 0;
  if (e['fade_ms'] != null) return e['fade_ms'] as int;
  final start = e['start_ms'] as int?;
  if (start == null) return 0;
  final remaining = math.max(0, (scene['duration_ms'] as int) - start);
  final frame = math.max(1, 1000 ~/ math.max(1, fps));
  var fade = math.min(remaining, (remaining * .15).round().clamp(frame, 1000));
  final next = [
    for (final c in cells)
      if (c['media'] != null && c['entrance']?['start_ms'] != null && (c['entrance']['start_ms'] as int) > start) c['entrance']['start_ms'] as int,
  ]..sort();
  if (next.isNotEmpty) fade = math.min(fade, math.max(1, (next.first - start) ~/ 2));
  return fade;
}

/// Keep the opposite edge and all other cues fixed. Already overlapping
/// imports can be shortened without forcing a neighbour to move.
({int minMs, int? maxMs}) lyricEdgeLimits(List<Json> lines, int index, {required bool start}) {
  final s = lines[index]['start_ms'] as int;
  final e = lines[index]['end_ms'] as int;
  final minimum = (e - s).clamp(1, 100);
  if (start) {
    var previous = 0;
    for (var i = 0; i < index; i++) {
      previous = math.max(previous, lines[i]['end_ms'] as int);
    }
    final last = math.max(0, e - minimum);
    return (minMs: math.min(previous, last), maxMs: last);
  }
  final next = index + 1 < lines.length ? lines[index + 1]['start_ms'] as int : null;
  final first = s + minimum;
  return (minMs: first, maxMs: next == null ? null : math.max(first, next));
}

/// A slot with no photo (left by a removed photo or a lyric line not filled yet).
bool isEmptyScene(Json scene) => ((scene['cells'] as List?) ?? const []).every((c) => (c as Json)['media'] == null);

/// Typed views over the engine's project JSON.
extension ProjectJson on Json {
  Json get settings => this['settings'] as Json;
  int get width => settings['width'] as int;
  int get height => settings['height'] as int;
  List<Json> get scenes => (this['scenes'] as List).cast<Json>();
  List<Json> get media => (this['media'] as List).cast<Json>();
  List<Json> get lyrics => (this['lyrics'] as List).cast<Json>();
  List<Json> get overlays => (this['overlays'] as List).cast<Json>();
  Json? get audio => this['audio'] as Json?;
  Json? get beat => this['beat'] as Json?;
  Json get subtitle => this['subtitle'] as Json;

  int get totalMs => scenes.fold(0, (a, s) => a + (s['duration_ms'] as int));

  // Older saves have no cue ID. A cue is fixed when both cuts still exist,
  // including a line split into multiple photos.
  ({Set<int> starts, Set<int> ends}) get cueEdges {
    final starts = <int>{};
    final ends = <int>{};
    if (lyrics.isNotEmpty) {
      var t = 0;
      final cuts = {0};
      for (final s in scenes) {
        final duration = s['duration_ms'] as int;
        final cells = (s['cells'] as List?) ?? const [];
        if (cells.length > 1) {
          for (final cell in cells) {
            final offset = cell['entrance']?['start_ms'] as int?;
            if (offset != null && offset > 0 && offset < duration) cuts.add(t + offset);
          }
        }
        t += duration;
        cuts.add(t);
      }
      for (final l in lyrics) {
        final a = l['start_ms'] as int;
        final b = l['end_ms'] as int;
        if (cuts.contains(a) && cuts.contains(b)) {
          starts.add(a);
          ends.add(b);
        }
      }
    }
    return (starts: starts, ends: ends);
  }

  int sceneStart(int index) {
    var t = 0;
    for (var i = 0; i < index && i < scenes.length; i++) {
      t += scenes[i]['duration_ms'] as int;
    }
    return t;
  }

  /// Index of the scene playing at [t] (the last one past the end).
  int? sceneAt(int t) {
    var start = 0;
    for (var i = 0; i < scenes.length; i++) {
      final d = scenes[i]['duration_ms'] as int;
      if (t < start + d) return i;
      start += d;
    }
    return scenes.isEmpty ? null : scenes.length - 1;
  }

  Json? mediaById(int? id) {
    if (id == null) return null;
    for (final m in media) {
      if (m['id'] == id) return m;
    }
    return null;
  }

  /// Picture of the first filled cell of a scene, for thumbnails.
  String? scenePicture(Json scene) {
    for (final c in (scene['cells'] as List).cast<Json>()) {
      final m = mediaById(c['media'] as int?);
      if (m != null) return m['path'] as String;
    }
    return null;
  }

  Json? audioMedia() => mediaById(audio?['media'] as int?);

  /// `(start, end)` of the music on the timeline.
  /// The kept stretches of the music file `(start, end)`, in play order (same rule as the engine).
  List<(int, int)> audioParts() {
    final a = audio;
    final m = audioMedia();
    if (a == null || m == null) return const [];
    final duration = (m['duration_ms'] as int?) ?? 0;
    final parts = ((a['parts'] as List?) ?? const []).cast<Json>();
    if (parts.isEmpty) {
      final from = a['source_start_ms'] as int;
      final available = math.max(0, duration - from);
      final length = math.min((a['length_ms'] as int?) ?? available, available);
      return [(from, from + length)];
    }
    return [
      for (final p in parts)
        if (math.min(p['end_ms'] as int, duration) > math.min(p['start_ms'] as int, duration))
          (math.min(p['start_ms'] as int, duration), math.min(p['end_ms'] as int, duration)),
    ];
  }

  /// `(start, end)` of the music on the timeline.
  (int, int)? audioRange() {
    final a = audio;
    if (a == null || audioMedia() == null) return null;
    final start = a['timeline_start_ms'] as int;
    return (start, start + audioParts().fold<int>(0, (n, p) => n + p.$2 - p.$1));
  }

  /// Which music part plays at timeline time [t], and where in the file: `(part, source ms)`.
  (int, int)? audioSourceAt(int t) {
    final r = audioRange();
    if (r == null || t < r.$1 || t >= r.$2) return null;
    var at = r.$1;
    final parts = audioParts();
    for (var i = 0; i < parts.length; i++) {
      final len = parts[i].$2 - parts[i].$1;
      if (t < at + len) return (i, parts[i].$1 + t - at);
      at += len;
    }
    return null;
  }

  /// Timeline time where music part [i] starts.
  int audioPartStart(int i) {
    final r = audioRange();
    if (r == null) return 0;
    final parts = audioParts();
    var at = r.$1;
    for (var k = 0; k < i && k < parts.length; k++) {
      at += parts[k].$2 - parts[k].$1;
    }
    return at;
  }

  Json? overlayById(int? id) {
    for (final o in overlays) {
      if (o['id'] == id) return o;
    }
    return null;
  }
}

/// A deep copy, for editing a piece of the project before sending it back.
Json copyJson(Json j) => _copy(j) as Json;

Object? _copy(Object? v) => switch (v) {
  Map m => {for (final e in m.entries) e.key as String: _copy(e.value)},
  List l => [for (final x in l) _copy(x)],
  _ => v,
};

/// Scene polygons in normalized coordinates. Fixed layouts remain compatible.
List<List<List<double>>> sceneRegions(Json scene) {
  final custom = scene['regions'] as List?;
  if ((custom == null || custom.isEmpty) && splitEdges.containsKey(scene['template'])) return splitPolygons(scene['template'] as String);
  if (custom != null && custom.isNotEmpty) {
    return [
      for (final polygon in custom)
        [
          for (final p in polygon as List) [(p['x'] as num).toDouble(), (p['y'] as num).toDouble()],
        ],
    ];
  }
  return [
    for (final r in templateRects(scene['template'] as String, (scene['ratio'] as num?)?.toDouble() ?? 0.5))
      [
        [r[0], r[1]],
        [r[0] + r[2], r[1]],
        [r[0] + r[2], r[1] + r[3]],
        [r[0], r[1] + r[3]],
      ],
  ];
}

List<List<double>> sceneRects(Json scene) => [
  for (final polygon in sceneRegions(scene))
    (() {
      final x = polygon.map((p) => p[0]);
      final y = polygon.map((p) => p[1]);
      final x0 = x.reduce(math.min), y0 = y.reduce(math.min);
      return [x0, y0, x.reduce(math.max) - x0, y.reduce(math.max) - y0];
    })(),
];

int? sceneCellAt(Json scene, double x, double y) {
  final polygons = sceneRegions(scene);
  for (var k = 0; k < polygons.length; k++) {
    final p = polygons[k];
    var inside = false;
    for (var i = 0, j = p.length - 1; i < p.length; j = i++) {
      final a = p[i], b = p[j];
      final cross = (x - a[0]) * (b[1] - a[1]) - (y - a[1]) * (b[0] - a[0]);
      if (cross.abs() < 0.000001 && x >= math.min(a[0], b[0]) && x <= math.max(a[0], b[0]) && y >= math.min(a[1], b[1]) && y <= math.max(a[1], b[1])) return k;
      if ((a[1] > y) != (b[1] > y) && x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0]) inside = !inside;
    }
    if (inside) return k;
  }
  return null;
}

/// Full-frame pieces share placement, but keep their own entrance and order.
void syncFraming(Json scene, Json source) {
  if (source['full_frame'] != true) return;
  for (final cell in (scene['cells'] as List).cast<Json>()) {
    if (cell['full_frame'] != true || cell['media'] != source['media']) continue;
    for (final key in ['fit', 'pan_x', 'pan_y', 'zoom', 'rotate', 'motion', 'motion_amount', 'start_view', 'end_view']) {
      if (source.containsKey(key)) cell[key] = source[key];
    }
  }
}
