import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../model.dart';
import 'music_plan.dart';

// Only this description leaves MVTool. File paths and the source project stay private.
List<Json> directionSpans(Json project, MusicPlan plan) {
  final total = max(project.totalMs, project.audioRange()?.$2 ?? 0);
  final groups = <Json>[];
  int sequence = 0;
  for (final span in musicSpans(project.lyrics, total)) {
    final times = plan.times(span);
    if (span.lyric.isEmpty && times.length == 1 && span.end - span.start <= 1000 && groups.isNotEmpty) {
      groups.last['end_ms'] = span.end;
      continue;
    }
    final layout = plan.layout(span, times.length);
    final label = span.lyric.isEmpty ? 'I${++sequence}' : span.label.padLeft(3, '0');
    groups.add({
      'label': span.label,
      'lyric': span.lyric,
      'start_ms': span.start,
      'end_ms': span.end,
      'layout': layout,
      'frames': [
        for (int i = 0; i < times.length; i++) {'id': '$label-${i < 26 ? String.fromCharCode(65 + i) : i + 1}', 'at_ms': times[i]},
      ],
    });
  }
  return groups;
}

Json _source(Json project, List<Json> groups) => {
  'groups': groups,
  'audio': project.audioMedia()?['path'],
  'offset': project.audioRange()?.$1,
  'parts': [
    for (final part in project.audioParts()) [part.$1, part.$2],
  ],
  'lyrics': [
    for (final row in project.lyrics) [row['start_ms'], row['end_ms'], row['text']],
  ],
};

Future<Json> exportDirection(Directory dir, Json project, MusicPlan plan, String title) async {
  final groups = directionSpans(project, plan);
  final count = groups.fold<int>(0, (n, g) => n + (g['frames'] as List).length);
  if (count == 0 || count > 1000) throw const FormatException('그림 1~1,000장까지 연동할 수 있어요.');
  final key = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
  final source = _source(project, groups);
  final file = File('${dir.path}/direction.json');
  final old = file.existsSync() ? jsonDecode(await file.readAsString()) as Json : null;
  final random = Random.secure();
  final id = old != null && old['project'] == key && jsonEncode(old['source']) == jsonEncode(source)
      ? old['id'] as String
      : '$key-${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  final output = {'format': 'mvtool.direction.v1', 'plan_id': id, 'title': title, 'groups': groups};
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(jsonEncode({'project': key, 'id': id, 'source': source}), flush: true);
  await tmp.rename(file.path);
  // Keep the link tied to timing and layout only. Position edits are read
  // from meta.json by Pocket, even for an already linked board.
  for (final group in groups) {
    for (final frame in (group['frames'] as List).cast<Json>()) {
      final time = frame['at_ms'] as int;
      if (plan.positionsAt(time).isNotEmpty) frame['character_positions'] = plan.pointsJson(time);
    }
  }
  return output;
}

List<Json> _polygon(String layout, int n, int i) {
  final rows = layout == 'grid'
      ? 2
      : layout == 'rows'
      ? n
      : 1;
  final cols = n ~/ rows;
  final x = i % cols, y = i ~/ cols;
  final d = layout == 'diagonal' ? 0.24 / cols : 0.0;
  final a = x == 0 ? 0.0 : d, b = x == cols - 1 ? 0.0 : d;
  final l = x / cols, r = (x + 1) / cols, t = y / rows, h = (y + 1) / rows;
  return [
    {'x': l + a, 'y': t},
    {'x': r + b, 'y': t},
    {'x': r - b, 'y': h},
    {'x': l - a, 'y': h},
  ];
}

// Build a fresh ordinary project, never replace the music draft or a hand-edited cut.
Json assembleDirection(Json original, List<Json> groups, Map<String, String> pictures) {
  final p = copyJson(original);
  final scenes = <Json>[];
  var next = p['next_id'] as int;
  final used = <String>{};
  for (final group in groups) {
    final frames = (group['frames'] as List).cast<Json>();
    final layout = group['layout'] as String;
    final split = layout != 'cut' && frames.length > 1;
    for (int i = 0; i < (split ? 1 : frames.length); i++) {
      final first = frames[i]['at_ms'] as int;
      final end = (!split && i + 1 < frames.length ? frames[i + 1]['at_ms'] : group['end_ms']) as int;
      final cells = <Json>[];
      for (final f in split ? frames : [frames[i]]) {
        final key = f['id'] as String;
        final path = pictures[key];
        int? media;
        if (path != null) {
          if (!used.add(key)) throw const FormatException('중복 그림 번호');
          media = next++;
          p.media.add({'id': media, 'name': key, 'path': path, 'kind': 'Image'});
        }
        final offset = (f['at_ms'] as int) - first;
        cells.add({
          'media': media,
          'motion': 'None',
          'fit': split ? 'Cover' : 'Contain',
          'entrance_order': cells.length,
          if (offset > 0) 'entrance': {'start_ms': offset, 'fade_ms': 0},
        });
      }
      scenes.add({
        'id': next++,
        'duration_ms': end - first,
        'template': 'Single',
        'cells': cells,
        'region_fill_initialized': true,
        if (split) 'regions': [for (int k = 0; k < frames.length; k++) _polygon(layout, frames.length, k)],
      });
    }
  }
  if (used.length != pictures.length || used.isEmpty) throw const FormatException('그림 번호가 이 연출과 맞지 않아요.');
  p['next_id'] = next;
  p['scenes'] = scenes;
  return p;
}

Future<(Directory, int)> importDirection(Directory root, Json transfer) async {
  final id = transfer['plan_id'] as String;
  if (!RegExp(r'^\d{10,18}-[a-f0-9]{24}$').hasMatch(id)) throw const FormatException('연출 번호가 올바르지 않아요.');
  final path = '${root.path}/${id.split("-").first}';
  Future<Json> read(String name) async => jsonDecode(await File('$path/$name').readAsString()) as Json;
  final link = await read('direction.json');
  final meta = await read('meta.json');
  final source = await read('project.mvproj');
  final groups = directionSpans(source, MusicPlan(meta['music_plan'] as Json));
  if (link['id'] != id || jsonEncode(link['source']) != jsonEncode(_source(source, groups))) {
    throw const FormatException('연출이 바뀌었어요. 현재 연출을 스토리보드에 다시 보내 주세요.');
  }
  final images = (transfer['pictures'] as Map).cast<String, String>();
  final project = assembleDirection(source, groups, images);
  final count = groups.fold<int>(0, (n, g) => n + (g['frames'] as List).length);
  return _saveEdit(root, project, count - images.length, '편집 · ${meta["name"]}');
}

// A standalone board never loads or mutates an MVTool music project.
List<Json> storyboardCues(List raw, int slots) {
  if (slots < 1 || slots > 200 || raw.length != slots) throw FormatException('스토리보드 $slots컷과 자막 ${raw.length}줄이 달라요. 같은 개수의 SRT를 선택하세요.');
  final cues = <Json>[];
  var end = 0;
  for (final row in raw) {
    if (row is! Json ||
        row['text'] is! String ||
        row['start_ms'] is! int ||
        row['end_ms'] is! int ||
        row['start_ms'] < end ||
        row['end_ms'] <= row['start_ms']) {
      throw FormatException('${cues.length + 1}번 컷의 시간 또는 자막 겹침을 확인하세요.');
    }
    end = row['end_ms'];
    cues.add({'start_ms': row['start_ms'], 'end_ms': end, 'text': row['text']});
  }
  return cues;
}

Future<(Directory, int)> importStoryboard(
  Directory root,
  Json transfer,
  List<Json> cues, {
  required (String, int, int) aspect,
  Json? subtitle,
}) async {
  final images = (transfer['pictures'] as Map).cast<String, String>();
  if (images.isEmpty) throw const FormatException('가져올 그림이 없어요.');
  final groups = <Json>[], lyrics = <Json>[];
  int at = 0;
  void add(String id, int start, int end) {
    groups.add({
      'layout': 'cut',
      'end_ms': end,
      'frames': [
        {'id': id, 'at_ms': start},
      ],
    });
  }

  for (var i = 0; i < cues.length; i++) {
    final cue = cues[i];
    final start = cue['start_ms'] as int;
    if (start > at) {
      if (groups.isNotEmpty && start - at <= 1000) {
        groups.last['end_ms'] = start;
      } else {
        add('gap-$i', at, start);
      }
    }
    final id = '${i + 1}-A';
    at = cue['end_ms'] as int;
    add(id, start, at);
    if ((cue['text'] as String).trim().isNotEmpty) lyrics.add(cue);
  }
  final project = assembleDirection(
    {
      'settings': {
        'width': aspect.$2,
        'height': aspect.$3,
        'default_scene_ms': 2500,
        'default_motion': 'None',
        'default_transition': {'kind': 'None', 'duration_ms': 400},
      },
      'next_id': 1,
      'media': <Json>[],
      'lyrics': lyrics,
      'subtitle': ?subtitle,
    },
    groups,
    images,
  );
  return _saveEdit(root, project, cues.length - images.length, '스토리보드 · ${aspect.$2}×${aspect.$3}');
}

Future<(Directory, int)> _saveEdit(Directory root, Json project, int missing, String name) async {
  final target = Directory('${root.path}/${DateTime.now().millisecondsSinceEpoch}');
  final temp = await root.createTemp('assembling-');
  try {
    await File('${temp.path}/project.mvproj').writeAsString(jsonEncode(project), flush: true);
    await File('${temp.path}/meta.json').writeAsString(
      jsonEncode({
        'name': name,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'thumb': project.media.firstWhere((m) => m['kind'] == 'Image')['path'],
        'duration_ms': project.totalMs,
        'scenes': project.scenes.length,
        'aspect': [project.width, project.height],
      }),
      flush: true,
    );
    await temp.rename(target.path);
  } catch (_) {
    if (await temp.exists()) await temp.delete(recursive: true);
    rethrow;
  }
  return (target, missing);
}

// Only an explicit handoff creates a project on disk. Each revision has its
// own numeric folder so old Pocket jobs can still resolve their original IDs.
class DirectionSession {
  DirectionSession(this.origin);
  final Directory origin;
  Directory? _latest;

  Future<Json> publish(Json project, MusicPlan plan, String title) async {
    final groups = directionSpans(project, plan);
    final count = groups.fold<int>(0, (n, g) => n + (g['frames'] as List).length);
    if (count == 0 || count > 1000) throw const FormatException('그림 1~1,000장까지 연동할 수 있어요.');
    final root = origin.parent;
    final last = _latest ?? origin;
    final metaFile = File('${last.path}/meta.json');
    final previous = await metaFile.exists() ? jsonDecode(await metaFile.readAsString()) as Json : <String, dynamic>{};
    final linkFile = File('${last.path}/direction.json');
    final link = await linkFile.exists() ? jsonDecode(await linkFile.readAsString()) as Json : null;
    final family = previous['direction_family'] ?? origin.uri.pathSegments.where((s) => s.isNotEmpty).last;
    final source = _source(project, groups);
    final same =
        link != null && link['project'] == last.uri.pathSegments.where((s) => s.isNotEmpty).last && jsonEncode(link['source']) == jsonEncode(source);
    final meta = {
      'name': title,
      'music_plan': plan.encode(),
      'updated': DateTime.now().millisecondsSinceEpoch,
      'duration_ms': max(project.totalMs, project.audioRange()?.$2 ?? 0),
      'direction_family': family,
      'frames': count,
      if (same ? previous['previous_plan'] != null : link != null) 'previous_plan': same ? previous['previous_plan'] : link['id'],
    };
    if (same) {
      // A position-only edit must remain visible to an already linked set.
      final tmp = File('${metaFile.path}.tmp');
      await tmp.writeAsString(jsonEncode({...previous, ...meta}), flush: true);
      await tmp.rename(metaFile.path);
      final data = await exportDirection(last, project, plan, title);
      return {...data, 'family_id': family, 'previous_plan': meta['previous_plan']};
    }
    var key = DateTime.now().millisecondsSinceEpoch;
    while (await Directory('${root.path}/$key').exists()) {
      key++;
    }
    final staging = await root.createTemp('.sending-');
    try {
      final dir = await Directory('${staging.path}/$key').create();
      await File('${dir.path}/project.mvproj').writeAsString(jsonEncode(project), flush: true);
      await File('${dir.path}/meta.json').writeAsString(jsonEncode(meta), flush: true);
      final data = await exportDirection(dir, project, plan, title);
      _latest = await dir.rename('${root.path}/$key');
      return {...data, 'family_id': family, 'previous_plan': meta['previous_plan']};
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }
}

String directionName(String title, int count) {
  final clean = title
      .replaceFirst(RegExp(r'^음악 연출 · '), '')
      .replaceFirst(RegExp(r'\.[a-z0-9A-Z]{1,5}$'), '')
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .trim();
  final stem = clean.isEmpty ? 'MV' : String.fromCharCodes(clean.runes.take(48));
  return '${stem}_연출_$count장.json';
}
