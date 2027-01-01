// The bottom tool bar and the sheets behind its buttons.

import 'package:flutter/material.dart';

import '../engine.dart';
import '../model.dart';
import '../platform.dart';
import '../theme.dart';
import 'controller.dart';
import 'timing.dart';
import 'draw_layout.dart';
import 'font_sheet.dart';
import 'photo_order.dart';
import 'region_paths.dart';
import '../pickers/gallery_page.dart';
import '../pickers/music_page.dart';
import 'lyrics_page.dart';
import 'tool_layout.dart';
import 'transition_sheet.dart';

class ToolItem {
  const ToolItem(this.code, this.onTap, {this.enabled = true, this.customLabel});
  final ToolCode code;
  final String? customLabel;
  final VoidCallback onTap;
  final bool enabled;

  IconData get icon => code.icon;
  String get label => customLabel ?? code.label;
}

/// Every editing action, shared by the tool bar and other widgets.
class Tools {
  Tools(this.c, this._context);
  final EditorController c;
  final BuildContext Function() _context;

  BuildContext get context => _context();

  void _error(String text) => toast(context, text);

  Future<Object?> _run(String op, [Map<String, Object?> args = const {}]) => c.tryRun(op, args, _error);

  // ---- adding things ----

  /// Where new photos go: the cut nearest the playhead.
  int _insertIndex() {
    final p = c.project;
    final i = p.sceneAt(c.playhead.value);
    if (i == null) return 0;
    final mid = p.sceneStart(i) + (p.scenes[i]['duration_ms'] as int) / 2;
    return c.playhead.value >= mid ? i + 1 : i;
  }

  Future<void> addPhotos() async {
    c.pause();
    if (c.project.lyrics.isNotEmpty) {
      final empty = c.project.scenes.where(isEmptyScene).length;
      final numbered = await showDialog<bool>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('사진 넣기'),
          children: [
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, true), child: const Text('SRT 번호 지정 · 가사 사진')),
            SimpleDialogOption(
              onPressed: empty == 0 ? null : () => Navigator.pop(ctx, false),
              child: Text(empty == 0 ? '일반 추가 · 빈칸 없음' : '일반 추가 · 빈칸 $empty개에 한 장씩'),
            ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('일반 추가는 가사와 전주·간주·후주를 포함해 첫 빈칸부터 선택 순서대로 채워요. 기존 사진과 구간 길이는 유지해요.'),
            ),
          ],
        ),
      );
      if (numbered == null) return;
      if (numbered) return addLyricPhotos();
      if (!context.mounted || empty == 0) return;
      final picked = await pickPhotos(context, title: '빈칸에 한 장씩', maxCount: empty);
      if (picked.isEmpty || !context.mounted) return;
      final first = c.project.scenes.indexWhere(isEmptyScene);
      final filled = await _run('fill_empty', {
        'paths': [for (final p in picked) p.path],
      });
      if (filled is int && filled > 0 && first >= 0) {
        c.deselect();
        c.seek(c.project.sceneStart(first));
      }
      return;
    }
    if (!context.mounted) return;
    final picked = await pickPhotos(context);
    if (picked.isEmpty) return;
    final paths = [for (final p in picked) p.path];
    final r = await _run('add_images', {'paths': paths, 'at': _insertIndex()});
    if (r is List) {
      c.select(Sel.none);
      c.seek(c.project.sceneStart(r[0] as int));
    }
  }

  Future<void> addLyricPhotos() async {
    final n = c.project.lyrics.length;
    if (n == 0) return;
    c.pause();
    final first = TextEditingController(text: '1');
    final last = TextEditingController(text: '$n');
    final form = GlobalKey<FormState>();
    final route = DialogRoute<(int, int)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('SRT 번호로 사진 넣기'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('SRT 1~$n번 · 번호마다 사진 한 장\n가사 없는 시간은 별도 빈 곳으로 남깁니다.'),
              TextFormField(
                controller: first,
                decoration: const InputDecoration(labelText: '시작 번호'),
                keyboardType: TextInputType.number,
                validator: (v) {
                  final x = int.tryParse(v ?? '');
                  return x == null || x < 1 || x > n ? '1~$n 사이 번호' : null;
                },
              ),
              TextFormField(
                controller: last,
                decoration: const InputDecoration(labelText: '끝 번호'),
                keyboardType: TextInputType.number,
                validator: (v) {
                  final x = int.tryParse(v ?? '');
                  return x == null || x < (int.tryParse(first.text) ?? 1) || x > n ? '시작 번호 이상, $n 이하' : null;
                },
              ),
              const SizedBox(height: 12),
              const Text('선택한 사진 순서대로 넣습니다. 해당 가사의 기존 사진은 교체하고, 그 밖의 시간은 유지합니다.'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, (int.parse(first.text) - 1, int.parse(last.text) - 1));
            },
            child: const Text('사진 선택'),
          ),
        ],
      ),
    );
    final range = await Navigator.of(context).push(route);
    await route.completed;
    first.dispose();
    last.dispose();
    if (range == null || !context.mounted) return;
    final count = range.$2 - range.$1 + 1;
    final picked = await pickPhotos(context, requiredCount: count, title: 'SRT ${range.$1 + 1}~${range.$2 + 1}번 · $count장');
    if (picked.isEmpty) return;
    if (picked.length != count) {
      if (context.mounted) toast(context, '$count장이 필요합니다. ${picked.length}장을 선택해 배치하지 않았습니다');
      return;
    }
    final r = await _run('place_lyric_photos', {
      'first': range.$1,
      'last': range.$2,
      'paths': [for (final p in picked) p.path],
    });
    if (r is int) {
      c.deselect();
      c.seek(c.project.lyrics[range.$1]['start_ms'] as int);
    }
  }

  /// Photos for one empty slot: they share its time, nothing else moves.
  Future<void> fillGap(int scene, [int cell = 0]) async {
    c.pause();
    c.select(Sel.scene, scene: scene);
    // A prepared grid or drawing is a spatial layout, not consecutive scenes.
    final count = sceneRegions(c.project.scenes[scene]).length;
    if (count > 1) return _pickCells(scene, cell.clamp(0, count - 1), maxCount: count);
    final picked = await pickPhotos(context, title: '빈 곳에 넣을 사진');
    if (picked.isEmpty) return;
    final r = await _run('fill_gap', {
      'scene': scene,
      'paths': [for (final p in picked) p.path],
    });
    if (r is List) {
      c.select(Sel.scene, scene: r[0] as int);
      c.seek(c.project.sceneStart(r[0] as int));
    }
  }

  /// Photos for the tray under the preview only; no scenes are made.
  Future<void> addToTray() async {
    c.pause();
    final picked = await pickPhotos(context, title: '사진 줄에 추가');
    if (picked.isEmpty) return;
    await _run('tray_add', {
      'paths': [for (final p in picked) p.path],
    });
  }

  /// Photos into a scene's cells: the tapped [cell] first, then the empty ones;
  /// extra photos become new scenes of the same layout right after it.
  Future<void> fillCells(int scene, int cell) async {
    if (isEmptyScene(c.project.scenes[scene])) return fillGap(scene, cell);
    c.pause();
    await _pickCells(scene, cell);
  }

  Future<void> _pickCells(int scene, int cell, {int? maxCount}) async {
    final target = c.project.scenes[scene];
    final cells = target['cells'] as List;
    final split = sceneRegions(target).length > 1;
    int? slots;
    if (split && (cell >= cells.length || cells[cell]['media'] == null)) {
      final n = await _run('column_slots', {'scene': scene, 'cell': cell});
      if (n is! int || !context.mounted) return;
      slots = n;
    }
    var column = slots != null;
    final picked = await pickPhotos(
      context,
      title: column ? '${cell + 1}번 칸' : '칸에 넣을 사진',
      maxCount: maxCount,
      columnSlots: slots,
      onColumnMode: (value) => column = value,
    );
    if (picked.isEmpty || !context.mounted) return;
    final changed = await _run(column ? 'fill_column' : 'fill_cells', {
      'scene': scene,
      'cell': cell,
      'paths': [for (final p in picked) p.path],
    });
    if (changed is! int || !context.mounted) return;
    c.select(Sel.scene, scene: scene, cell: cell);
    if (column && changed > 1) toast(context, '${cell + 1}번 칸에 $changed장 넣었어요');
  }

  Future<void> addMusic() async {
    c.pause();
    final f = await pickMusic(context);
    if (f == null) return;
    c.setBusy('음악 분석 중');
    try {
      await c.run('set_audio', {'path': f.path, 'name': f.name});
      c.select(Sel.audio);
    } on EngineError catch (e) {
      _error(e.message);
    } finally {
      c.setBusy(null);
    }
  }

  Future<void> addText() async {
    final text = await askText(context, '글자 넣기', '', true);
    if (text == null || text.trim().isEmpty) return;
    final id = await _run('add_text', {'text': text.trim(), 'start': c.playhead.value});
    if (id is int) {
      c.select(Sel.overlay, overlay: id);
      c.seek(c.playhead.value + 400);
    }
  }

  Future<void> addSticker() async {
    c.pause();
    final picked = await pickPhotos(context, multiple: false, title: '스티커 선택');
    if (picked.isEmpty) return;
    final id = await _run('add_sticker', {'path': picked.first.path, 'start': c.playhead.value});
    if (id is int) {
      c.select(Sel.overlay, overlay: id);
      c.seek(c.playhead.value + 300);
    }
  }

  Future<void> openLyrics() async {
    c.pause();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LyricsPage(c: c)));
  }

  // ---- whole project ----

  Future<void> autoSync() async {
    final p = c.project;
    final hasMusic = p.audio != null;
    final bpm = (p.beat?['bpm'] as num?)?.round();
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _SheetTitle('자동으로 맞추기'),
            ListTile(
              leading: const Icon(Icons.music_note),
              title: const Text('음악 길이에 맞추기'),
              subtitle: const Text('모든 사진을 같은 길이로 나눠 음악이 끝날 때 영상도 끝납니다'),
              enabled: hasMusic,
              onTap: () {
                Navigator.pop(context);
                _run('fit_audio');
              },
            ),
            ListTile(
              leading: const Icon(Icons.lyrics_outlined),
              title: const Text('SRT 번호로 사진 넣기'),
              subtitle: Text(p.lyrics.isEmpty ? '먼저 [가사]에서 가사를 넣어 주세요' : '시작·끝 번호를 정해 한 장씩 넣습니다 (${p.lyrics.length}줄)'),
              enabled: p.lyrics.isNotEmpty,
              onTap: () async {
                Navigator.pop(context);
                await addLyricPhotos();
              },
            ),
            ListTile(
              leading: const Icon(Icons.graphic_eq),
              title: Text(bpm == null ? '박자에 맞추기' : '박자에 맞추기 · $bpm BPM'),
              subtitle: const Text('정해진 박자 수마다 사진이 바뀝니다'),
              enabled: hasMusic && bpm != null,
            ),
            if (hasMusic && bpm != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(72, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final n in [1, 2, 4, 8])
                      ActionChip(
                        label: Text('$n박자'),
                        onPressed: () {
                          Navigator.pop(context);
                          _run('sync_beats', {'per': n});
                        },
                      ),
                  ],
                ),
              ),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('모든 사진 같은 길이로'),
              onTap: () async {
                Navigator.pop(context);
                final s = await askText(this.context, '사진 한 장 길이 (초)', '2.5');
                final v = double.tryParse(s ?? '');
                if (v != null && v > 0) _run('spread', {'total_ms': (v * 1000 * c.project.scenes.length).round()});
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> regroupAll() async {
    await _batchLayout();
  }

  Future<void> transitionsAll() async {
    if (c.project.scenes.length < 2) return;
    if (c.playing) c.pause();
    final first = c.project.scenes[1]['transition'] as Json;
    final t = await pickTransition(context, first, '모든 장면과 새 사진의 전환', applyLabel: '전체 적용');
    if (t != null) await _run('set_all_transitions', {'transition': t});
  }

  Future<void> currentPhotoLook() => editLook(context, c, null);

  Future<void> frameSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => _FrameSheet(c: c),
    );
  }

  // ---- selected scene ----

  int? get _scene => c.sel == Sel.scene ? c.scene : null;

  Future<void> split() async {
    final r = await _run('split', {'t': c.playhead.value});
    if (r is! int) {
      if (context.mounted) toast(context, '장면 시작이나 끝에서는 나눌 수 없습니다');
      return;
    }
    c.select(Sel.scene, scene: r, cell: 0);
  }

  bool get _emptyRange {
    final range = c.range;
    return range != null && c.project.scenes.getRange(range.$1, range.$2 + 1).every(isEmptyScene);
  }

  Future<void> _closeGap(int first, int last) async {
    c.pause();
    final at = c.project.sceneStart(first);
    final pos = c.playhead.value;
    final removed = await _run('close_gap', {'first': first, 'last': last});
    if (removed is! int || !context.mounted) return;
    c.deselect();
    c.seek(pos <= at ? pos : (pos - removed).clamp(at, pos));
  }

  /// Filled scenes keep their time. Only an already empty selection closes the gap.
  Future<void> deleteScene() async {
    final i = _scene;
    if (i == null) return;
    if (isEmptyScene(c.project.scenes[i])) return _closeGap(i, i);
    await _run('clear_scenes', {
      'indices': [i],
    });
  }

  /// Removes the scene and moves everything after it up.
  Future<void> pullOut() async {
    final i = _scene;
    if (i == null) return;
    await _run('remove_scenes', {
      'indices': [i],
    });
  }

  Future<void> duplicate() async {
    final i = _scene;
    if (i == null) return;
    final r = await _run('duplicate', {'index': i});
    if (r is int) c.select(Sel.scene, scene: r);
  }

  Future<void> move(int by) async {
    final i = _scene;
    if (i == null) return;
    final to = (i + by).clamp(0, c.project.scenes.length - 1);
    if (to == i) return;
    final id = c.project.scenes[i]['id'];
    await _run('move_scene', {'from': i, 'to': to});
    if (c.project.scenes[to]['id'] != id) return;
    c.select(Sel.scene, scene: to);
    c.seek(c.project.sceneStart(to));
  }

  Future<void> repairCue() async {
    final i = _scene;
    final lines = c.project.lyrics;
    if (i == null || lines.isEmpty) return;
    c.pause();
    final id = c.project.scenes[i]['id'];
    final time = c.project.sceneStart(i);
    final nearest = lines.indexWhere((line) => (line['end_ms'] as int) > time);
    final scroll = ScrollController(initialScrollOffset: ((nearest < 0 ? lines.length - 1 : nearest) - 2).clamp(0, lines.length) * 56.0);
    final route = DialogRoute<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('이 사진의 원래 SRT 번호'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('선택한 가사 시간에 맞춰요. 바로 앞 빈칸이나 사진 끝을 조절하고, 다음 고정 가사 전까지 뒤 장면을 함께 옮겨요. 실행 취소할 수 있어요.',
              style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            Flexible(child: ListView.builder(
              controller: scroll,
              shrinkWrap: true,
              itemCount: lines.length,
              itemExtent: 56,
              itemBuilder: (_, k) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${k + 1}  ${lines[k]['text']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${formatTime(lines[k]['start_ms'] as int, tenths: true)} – ${formatTime(lines[k]['end_ms'] as int, tenths: true)}'),
                onTap: () => Navigator.pop(ctx, k),
              ),
            )),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소'))],
      ),
    );
    final line = await Navigator.of(context).push(route);
    await route.completed;
    scroll.dispose();
    if (line == null || !context.mounted) return;
    final result = await _run('repair_cue', {'photo_id': id, 'line': line});
    if (result is int) {
      c.select(Sel.scene, scene: result);
      c.seek(c.project.sceneStart(result));
    }
  }

  /// Length taken from (or given to) the next scene, so later scenes keep their time.
  Future<void> duration() async {
    final i = _scene;
    if (i == null) return;
    final p = c.project;
    final ms = p.scenes[i]['duration_ms'] as int;
    final start = p.sceneStart(i);
    final edges = p.cueEdges;
    if (edges.ends.contains(start + ms)) return;
    final beside = edges.starts.contains(start + ms);
    final room = beside ? ms : i + 1 < p.scenes.length ? ms + (p.scenes[i + 1]['duration_ms'] as int) - 100 : 30000;
    if (room < 100) {
      _error('두 장면의 합이 0.2초보다 짧아 길이를 나눌 수 없어요');
      return;
    }
    await c.checkpoint();
    if (!context.mounted) return;
    await showSliderSheet(context, beside ? '길이 (남는 시간은 빈칸)' : i + 1 < p.scenes.length ? '길이 (다음 장면과 나눔)' : '길이', ms / 1000, 0.1, room / 1000, (v) => '${v.toStringAsFixed(1)}초', (
      v,
    ) async {
      final t = start + (v * 1000).round();
      if (beside) {
        await _run('trim_against_cue', {'photo_id': p.scenes[i]['id'], 'left': false, 'edge': start + ms, 't': t, 'history': false});
      } else {
        await _run('move_cut', {'cut': i + 1, 't': t, 'history': false});
      }
    }, chips: <double>[1, 1.5, 2, 3, 4, 5].where((x) => x * 1000 <= room).toList());
  }

  bool _onePicture(Json scene) => (scene['cells'] as List).where((cell) => cell['media'] != null).length == 1;

  Future<void> _timedLayout(int first, {int? end, String? template, bool reversed = false}) async {
    c.pause();
    final count = await _run('timed_layout', {
      'start': first,
      if (template == null) 'from_next': true else ...layoutArgs(template),
      'reverse_positions': reversed,
      'end': ?end,
    });
    if (count is! int || !context.mounted) return;
    c.select(Sel.scene, scene: first);
    c.seek(c.project.sceneStart(first));
  }

  Future<void> sceneTemplate() async {
    final i = _scene;
    if (i == null) return;
    final source = (c.project.scenes[i]['cells'] as List).cast<Json>().where((x) => x['media'] != null).toList();
    final shared = source.isNotEmpty && source.every((cell) => cell['full_frame'] == true && cell['media'] == source.first['media']);
    final onePhoto = ValueNotifier<bool>(shared);
    final t = await pickTemplate(
      context,
      '이 장면 배치',
      allowDrawing: true,
      onePhoto: source.length == 1 || shared ? onePhoto : null,
      canReverse: !shared && source.isNotEmpty && sceneRegions(c.project.scenes[i]).length > 1,
      allScenes: c.project.scenes.length > 1,
    );
    final full = onePhoto.value;
    onePhoto.dispose();
    if (t == null) return;
    if (t == '__reverse') {
      c.pause();
      final cell = c.cell;
      final changed = await _run('reverse_positions', {'index': i});
      if (changed == true && context.mounted) {
        final last = sceneRegions(c.project.scenes[i]).length - 1;
        c.select(Sel.scene, scene: i, cell: cell == null ? null : last - cell);
      }
      return;
    }
    if (t == '__all') {
      if (context.mounted) await _batchLayout(source: i);
      return;
    }
    if (t == '__draw') {
      if (!context.mounted) return;
      c.pause();
      if (c.project.sceneAt(c.playhead.value) != i) c.seek(c.project.sceneStart(i));
      await Navigator.push<void>(
        context,
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => DrawLayoutPage(c: c, scene: i, initialCell: c.cell ?? 0, fullFrame: full),
        ),
      );
      if (full && context.mounted && sceneRegions(c.project.scenes[i]).length > 1) c.openEntrances();
      return;
    }
    if (full) {
      await _run('set_template', {'index': i, ...layoutArgs(t), 'full_frame': true});
      if (context.mounted && t != 'Single') c.openEntrances();
      return;
    }
    final ok = await _run('set_template', {'index': i, ...layoutArgs(t)});
    if (ok != true || !context.mounted) return;
    final cells = (c.project.scenes[i]['cells'] as List).cast<Json>();
    final firstEmpty = List.generate(templateCells[t]!, (k) => k).where((k) => k >= cells.length || cells[k]['media'] == null).firstOrNull;
    if (firstEmpty == null || !context.mounted) return;
    final hasNext = i + 1 < c.project.scenes.length;
    final timed = _onePicture(c.project.scenes[i]) && hasNext && _onePicture(c.project.scenes[i + 1]);
    final following = timed ? c.project.scenes.skip(i + 1).take(templateCells[t]! - 1).takeWhile(_onePicture).length : 0;
    final how = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _SheetTitle('빈 칸 채우기'),
            ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('다른 사진 고르기'), onTap: () => Navigator.pop(context, 'gallery')),
            if (hasNext)
              ListTile(
                leading: const Icon(Icons.low_priority),
                title: Text(timed ? '뒤 사진 $following장 합치기' : '다음 장면의 사진으로 채우기'),
                subtitle: Text(timed ? '원래 시작 시간에 한 장씩 등장 · 자막 시간 유지' : '다음 장면에서 빈칸으로 사진을 옮겨요'),
                onTap: () => Navigator.pop(context, 'next'),
              ),
            if (timed)
              ListTile(
                leading: const Icon(Icons.swap_horiz),
                title: Text('뒤 사진 $following장 합치기 · 위치 역순'),
                subtitle: const Text('마지막 칸부터 원래 시간에 한 장씩 등장'),
                onTap: () => Navigator.pop(context, 'reverseNext'),
              ),
            ListTile(leading: const Icon(Icons.crop_free), title: const Text('나중에 (미리보기의 + 를 눌러 넣기)'), onTap: () => Navigator.pop(context)),
          ],
        ),
      ),
    );
    if (how == 'gallery') await fillCells(i, firstEmpty);
    if (how == 'reverseNext') return _timedLayout(i, reversed: true);
    if (how == 'next') {
      if (timed) return _timedLayout(i);
      await _run('fill_from_next', {'index': i});
    }
  }

  Future<void> replacePhoto() async {
    final i = _scene;
    if (i == null) return;
    final picked = await pickPhotos(context, multiple: false, title: '바꿀 사진');
    if (picked.isEmpty) return;
    await _run('set_cell_image', {'scene': i, 'cell': c.cell ?? 0, 'path': picked.first.path});
  }

  Future<void> _editScene(void Function(Json scene) change, {bool history = true}) async {
    final i = _scene;
    if (i == null) return;
    final s = copyJson(c.project.scenes[i]);
    change(s);
    final cells = (s['cells'] as List).cast<Json>();
    if (c.cell != null && c.cell! < cells.length) syncFraming(s, cells[c.cell!]);
    await _run('set_scene', {'index': i, 'scene': s, 'history': history});
  }

  /// The cells a cell-level edit applies to: the tapped one, or all.
  Iterable<Json> _cells(Json scene) {
    final cells = (scene['cells'] as List).cast<Json>();
    final k = c.cell;
    return k != null && k < cells.length ? [cells[k]] : cells;
  }

  Future<void> motion() async {
    final s = c.selectedScene;
    if (s == null) return;
    final cells = _cells(s);
    if (cells.isEmpty) return;
    if (c.playing) c.pause();
    final target = c.scene!;
    final single = sceneRegions(s).length == 1;
    final cell = c.cell;
    final label = single
        ? '이 사진'
        : cell == null
        ? '이 장면의 모든 칸'
        : '선택한 ${cell + 1}번 칸';
    var kind = (cells.first['motion'] as String?) ?? 'None';
    final projectAmount = (c.project.settings['motion_amount'] as num?)?.toDouble() ?? .08;
    var amount = (cells.first['motion_amount'] as num?)?.toDouble();
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (_, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _SheetTitle('움직임 · $label'),
                if (!single && cell == null) const Text('한 칸만 바꾸려면 미리보기에서 사진을 먼저 눌러 주세요.', style: TextStyle(fontSize: 12)),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final m in motions.entries)
                      ChoiceChip(label: Text(m.value), showCheckmark: false, selected: kind == m.key, onSelected: (_) => set(() => kind = m.key)),
                  ],
                ),
                if (kind != 'None' && kind != 'Custom')
                  Row(
                    children: [
                      Text('세기 ${((amount ?? projectAmount) * 100).round()}%'),
                      Expanded(
                        child: Slider(value: (amount ?? projectAmount).clamp(0.0, .5), max: .5, divisions: 50, onChanged: (v) => set(() => amount = v)),
                      ),
                      TextButton(onPressed: amount == null ? null : () => set(() => amount = null), child: const Text('기본값')),
                    ],
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: FilledButton(onPressed: () => Navigator.pop(sheet, true), child: Text('$label에 적용')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (result != true || c.scene != target || c.cell != cell || c.selectedScene?['id'] != s['id']) return;
    await _editScene((scene) {
      for (final item in _cells(scene)) {
        item['motion'] = kind;
        item['motion_amount'] = amount;
      }
    });
  }

  Future<void> fitToggle() => _editScene((s) {
    for (final cell in _cells(s)) {
      cell['fit'] = cell['fit'] == 'Cover' ? 'Contain' : 'Cover';
    }
  });

  Future<void> rotate() => _editScene((s) {
    for (final cell in _cells(s)) {
      cell['rotate'] = ((cell['rotate'] as int) + 1) % 4;
    }
  });

  Future<void> resetFraming() => _editScene((s) {
    for (final cell in _cells(s)) {
      cell['zoom'] = 1.0;
      cell['pan_x'] = 0.0;
      cell['pan_y'] = 0.0;
    }
  });

  Future<void> sceneTransition() async {
    final i = _scene;
    final target = c.selectedScene;
    if (i == null || target == null) return;
    c.pause();
    final result = await editTransitions(context, target, i);
    if (result == null || !context.mounted || c.selectedScene?['id'] != target['id'] || _scene != i) return;
    if (result.changes.isNotEmpty) {
      final scene = copyJson(c.selectedScene!)..addAll(result.changes);
      try {
        await c.run('set_scene', {'index': i, 'scene': scene});
      } on EngineError catch (e) {
        if (context.mounted) _error(e.message);
        return;
      }
    }
    if (result.entrances && context.mounted && c.selectedScene?['id'] == target['id']) c.openEntrances();
  }

  Future<void> sceneLook() async {
    if (_scene == null) return;
    await editLook(context, c, _scene);
  }

  // ---- several scenes (long-press and drag on the timeline) ----

  int get _rangeCount => c.range == null ? 0 : c.range!.$2 - c.range!.$1 + 1;

  Future<void> _editRange(void Function(Json scene) change, {bool history = true}) async {
    final r = c.range;
    if (r == null) return;
    final scenes = [for (var i = r.$1; i <= r.$2; i++) copyJson(c.project.scenes[i])];
    scenes.forEach(change);
    await _run('set_scenes', {'from': r.$1, 'scenes': scenes, 'history': history});
  }

  Future<void> rangeTemplate() async {
    final r = c.range;
    if (r != null) await _batchLayout(range: r);
  }

  Future<void> _batchLayout({(int, int)? range, int? source}) async {
    c.pause();
    final project = c.project;
    final first = range?.$1 ?? 0;
    final reference = source ?? range?.$1 ?? project.sceneAt(c.playhead.value);
    final copy = reference != null && sceneRegions(project.scenes[reference]).length > 1;
    final regroup = ValueNotifier(false);
    final timed = range != null && _rangeCount > 1 && project.scenes.getRange(first, range.$2 + 1).every(_onePicture);
    final t = await pickTemplate(
      context,
      range == null ? '전체 장면 배치' : '선택한 $_rangeCount개 장면 배치',
      regroup: project.scenes.any((s) => !isEmptyScene(s)) ? regroup : null,
      timedCount: timed ? _rangeCount : null,
      copyLayout: copy,
      blank: project.scenes.isEmpty,
    );
    final pack = regroup.value;
    regroup.dispose();
    if (t == null || !context.mounted) return;
    if (range != null && t.startsWith('timed:')) {
      return _timedLayout(first, end: range.$2, template: t.split(':').last, reversed: t.startsWith('timed:reverse:'));
    }
    final args = <String, Object?>{
      if (range != null) ...{'start': first, 'end': range.$2},
      if (t == '__copy') 'source': reference else ...layoutArgs(t),
    };
    if (pack && t != '__copy') {
      final res = await _run(range == null ? 'regroup' : 'regroup_range', args);
      if (res is List && (res[1] as int) > (res[0] as int)) c.selectRange(res[0] as int, (res[1] as int) - 1);
      return;
    }
    final changed = await _run('repeat_layout', args);
    if (changed is! int || !context.mounted) return;
    c.select(Sel.scene, scene: first);
    c.seek(c.project.sceneStart(first));
    if (t != 'Single') toast(context, '미리보기에서 채울 칸의 ＋를 누르세요');
  }

  Future<void> rangeDuration() async {
    final r = c.range;
    if (r == null) return;
    final ms = c.project.scenes[r.$1]['duration_ms'] as int;
    await c.checkpoint();
    if (!context.mounted) return;
    await showSliderSheet(context, '장면마다 길이', ms / 1000, 0.3, 15, (v) => '${v.toStringAsFixed(1)}초', (v) async {
      await _editRange((s) => s['duration_ms'] = (v * 1000).round(), history: false);
    }, chips: [1, 1.5, 2, 3, 4, 5]);
  }

  Future<void> rangeMotion() async {
    final r = c.range;
    if (r == null) return;
    final current = ((c.project.scenes[r.$1]['cells'] as List).firstOrNull as Json?)?['motion'] as String?;
    final m = await pickChoice(context, '움직임 (선택한 $_rangeCount개 장면)', motions, current);
    if (m == null) return;
    await _editRange((s) {
      for (final cell in (s['cells'] as List).cast<Json>()) {
        cell['motion'] = m;
      }
    });
  }

  Future<void> rangeTransition() async {
    final r = c.range;
    if (r == null || r.$2 == 0) return;
    final from = r.$1 == 0 ? 1 : r.$1;
    if (c.playing) c.pause();
    final count = r.$2 - from + 1;
    final t = await pickTransition(context, c.project.scenes[from]['transition'] as Json, '선택한 장면으로 들어오는 전환', applyLabel: '$count곳에 적용');
    if (t == null || c.range != r) return;
    final scenes = [for (var i = from; i <= r.$2; i++) copyJson(c.project.scenes[i])..['transition'] = t];
    await _run('set_scenes', {'from': from, 'scenes': scenes});
  }

  Future<void> rangeLook() async {
    final r = c.range;
    if (r != null) await editLook(context, c, r.$1, r.$2);
  }

  /// Still pictures and hard cuts for the selected scenes.
  Future<void> rangeClean() => _editRange((s) {
    s['fade_in_ms'] = 0;
    s['fade_out_ms'] = 0;
    s['fade_out_photo_only'] = true;
    s['transition'] = {'kind': 'None', 'duration_ms': 400};
    for (final cell in (s['cells'] as List).cast<Json>()) {
      cell['motion'] = 'None';
      cell['motion_amount'] = null;
    }
  });

  Future<void> rangeDelete() async {
    final r = c.range;
    if (r == null) return;
    if (_emptyRange) return _closeGap(r.$1, r.$2);
    await _run('clear_scenes', {
      'indices': [for (var i = r.$1; i <= r.$2; i++) i],
    });
    c.deselect();
  }

  Future<void> rangePullOut() async {
    final r = c.range;
    if (r == null) return;
    await _run('remove_scenes', {
      'indices': [for (var i = r.$1; i <= r.$2; i++) i],
    });
    c.deselect();
  }

  // ---- music ----

  Future<void> musicVolume() async {
    final a = c.project.audio;
    if (a == null) return;
    await c.checkpoint();
    if (!context.mounted) return;
    await showSliderSheet(context, '볼륨', (a['volume'] as num).toDouble() * 100, 0, 100, (v) => '${v.round()}%', (v) async {
      final t = copyJson(c.project.audio!)..['volume'] = v / 100;
      await _run('set_audio_track', {'track': t, 'history': false});
      Native.playerVolume(v / 100);
    });
  }

  Future<void> musicFades() async {
    if (c.project.audio == null) return;
    await c.checkpoint();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => _FadeSheet(c: c),
    );
  }

  Future<void> musicStart() async {
    final a = c.project.audio;
    final m = c.project.audioMedia();
    if (a == null || m == null) return;
    final dur = ((m['duration_ms'] as int?) ?? 0) / 1000;
    await c.checkpoint();
    if (!context.mounted) return;
    final first = c.project.audioParts().firstOrNull;
    if (first == null) return;
    // After cuts, this moves the start of the first kept part.
    final cut = ((a['parts'] as List?) ?? const []).isNotEmpty;
    final max = cut ? (first.$2 - 100) / 1000 : (dur > 1 ? dur - 1 : 1.0);
    await showSliderSheet(context, '노래의 어디부터 쓸까요?', first.$1 / 1000, 0, max, (v) => formatTime((v * 1000).round()), (v) async {
      final t = copyJson(c.project.audio!);
      if (cut) {
        ((t['parts'] as List).first as Json)['start_ms'] = (v * 1000).round();
      } else {
        t['source_start_ms'] = (v * 1000).round();
      }
      await _run('set_audio_track', {'track': t, 'history': false});
    });
  }

  /// Splits the music at the playhead; the part after the cut gets selected.
  Future<void> musicSplit() async {
    final r = await _run('audio_split', {'t': c.playhead.value});
    if (r != true) {
      if (context.mounted) toast(context, '재생선을 음악 안쪽(자른 곳에서 조금 떨어진 곳)으로 옮긴 뒤 나누세요');
      return;
    }
    c.audioPart = c.project.audioSourceAt(c.playhead.value)?.$1 ?? 0;
    c.select(Sel.audio);
  }

  /// Removes the selected music part; the rest closes up, photos and lyrics stay put.
  Future<void> musicRemovePart() async {
    final r = await _run('audio_remove_part', {'index': c.audioPart});
    if (r == true) {
      c.audioPart = 0;
    }
  }

  Future<void> detectBeat() async {
    c.setBusy('박자 찾는 중');
    final r = await _run('detect_beat');
    c.setBusy(null);
    if (context.mounted) toast(context, r == null ? '박자를 찾지 못했습니다' : '박자 ${(r as num).round()} BPM');
  }

  Future<void> removeMusic() => _run('remove_audio');

  // ---- texts and stickers ----

  Future<void> _editOverlay(void Function(Json o) change, {bool history = true}) async {
    final o = c.selectedOverlay;
    if (o == null) return;
    final e = copyJson(o);
    change(e);
    await _run('set_overlay', {'overlay': e, 'history': history});
  }

  Future<void> editOverlayText() async {
    final o = c.selectedOverlay;
    if (o == null || o['text'] == null) return;
    final t = await askText(context, '글자 수정', o['text'] as String, true);
    if (t != null && t.trim().isNotEmpty) await _editOverlay((o) => o['text'] = t.trim());
  }

  Future<void> overlayColor() async {
    final color = await pickColor(context);
    if (color != null) await _editOverlay((o) => o['color'] = color);
  }

  Future<void> overlayAnim() async {
    final o = c.selectedOverlay;
    if (o == null) return;
    final a = await pickChoice(context, '등장 효과', textAnims, o['anim'] as String);
    if (a != null) await _editOverlay((o) => o['anim'] = a);
  }

  Future<void> overlayBounce() => _editOverlay((o) => o['bounce'] = !(o['bounce'] as bool));

  Future<void> overlayFlip() => _editOverlay((o) => o['flip'] = !(o['flip'] as bool));

  Future<void> overlayFromHere() => _editOverlay((o) {
    final len = (o['end_ms'] as int) - (o['start_ms'] as int);
    o['start_ms'] = c.playhead.value;
    o['end_ms'] = c.playhead.value + len;
  });

  Future<void> overlayToEnd() => _editOverlay((o) => o['end_ms'] = c.project.totalMs);

  Future<void> overlayToFront() async {
    final o = c.selectedOverlay;
    if (o != null) await _run('overlay_to_front', {'id': o['id']});
  }

  Future<void> deleteOverlay() async {
    final o = c.selectedOverlay;
    if (o != null) await _run('remove_overlay', {'id': o['id']});
  }

  // ---- lyrics ----

  Future<void> _editLyrics(void Function(List<Json> lyrics) change) async {
    final lyrics = [for (final l in c.project.lyrics) copyJson(l)];
    change(lyrics);
    await _run('set_lyrics', {'lyrics': lyrics});
  }

  Future<void> editLyric() async {
    final i = c.lyric;
    if (i == null) return;
    final t = await askText(context, '가사 수정', c.project.lyrics[i]['text'] as String, true);
    if (t != null) await _editLyrics((l) => l[i]['text'] = t);
  }

  Future<void> lyricStartHere() => _setLyricEdge(start: true);
  Future<void> lyricEndHere() => _setLyricEdge(start: false);

  Future<void> _setLyricEdge({required bool start}) async {
    final i = c.lyric;
    if (i == null) return;
    final lines = c.project.lyrics;
    final limits = lyricEdgeLimits(lines, i, start: start);
    final at = c.playhead.value;
    final time = at < limits.minMs ? limits.minMs : at.clamp(limits.minMs, limits.maxMs ?? at);
    final key = start ? 'start_ms' : 'end_ms';
    if (time != lines[i][key]) await _editLyrics((l) => l[i][key] = time);
  }

  Future<void> deleteLyric() async {
    final i = c.lyric;
    if (i == null) return;
    await _editLyrics((l) => l.removeAt(i));
  }

  Future<void> subtitleStyle() async {
    await c.checkpoint();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SubtitleSheet(c: c),
    );
  }

  ToolGroup get group => switch (c.sel) {
    Sel.none => ToolGroup.main,
    Sel.scene => c.selectedScene != null && isEmptyScene(c.selectedScene!) ? ToolGroup.gap : ToolGroup.photo,
    Sel.range => ToolGroup.range,
    Sel.audio => ToolGroup.music,
    Sel.lyric => ToolGroup.lyrics,
    Sel.overlay => c.selectedOverlay?['text'] != null ? ToolGroup.text : ToolGroup.sticker,
  };

  List<ToolItem> items() {
    final edges = c.project.cueEdges;
    final index = c.range?.$1 ?? c.scene ?? 0;
    final start = c.project.sceneStart(index);
    final end = c.project.sceneStart(index + 1);
    final beforeCue = edges.ends.any((t) => t > start);
    switch (c.sel) {
      case Sel.scene:
        final scene = c.selectedScene;
        if (scene == null) return [];
        if (isEmptyScene(scene)) {
          return [
            ToolItem(ToolCode.fill, () => fillGap(c.scene!, c.cell ?? 0)),
            ToolItem(ToolCode.split, split),
            ToolItem(ToolCode.layout, sceneTemplate),
            ToolItem(ToolCode.gapDelete, deleteScene),
          ];
        }
        return [
          ToolItem(ToolCode.replace, replacePhoto),
          ToolItem(ToolCode.delete, deleteScene),
          ToolItem(ToolCode.split, split),
          ToolItem(ToolCode.duration, duration, enabled: !edges.ends.contains(end)),
          ToolItem(ToolCode.layout, sceneTemplate),
          ToolItem(ToolCode.transition, sceneTransition),
          ToolItem(ToolCode.motion, motion),
          ToolItem(ToolCode.fit, fitToggle),
          ToolItem(ToolCode.rotate, rotate),
          ToolItem(ToolCode.reset, resetFraming),
          ToolItem(ToolCode.look, sceneLook),
          ToolItem(ToolCode.duplicate, duplicate, enabled: !edges.ends.any((t) => t > end)),
          ToolItem(ToolCode.earlier, () => move(-1), enabled: (c.scene ?? 0) > 0),
          ToolItem(ToolCode.later, () => move(1), enabled: (c.scene ?? 0) < c.project.scenes.length - 1),
          ToolItem(ToolCode.pullOut, pullOut, enabled: !beforeCue),
          ToolItem(ToolCode.repairCue, repairCue, enabled: c.project.lyrics.isNotEmpty),
        ];
      case Sel.range:
        return [
          ToolItem(ToolCode.all, () => c.selectRange(0, c.project.scenes.length - 1)),
          ToolItem(ToolCode.delete, rangeDelete, customLabel: _emptyRange ? '빈 곳 없애기' : '삭제 ($_rangeCount)'),
          ToolItem(ToolCode.cancel, c.deselect),
          ToolItem(ToolCode.layout, rangeTemplate),
          ToolItem(ToolCode.order, () => openPhotoOrder(context, c, from: c.range?.$1, to: c.range?.$2)),
          ToolItem(ToolCode.duration, rangeDuration, enabled: !beforeCue),
          ToolItem(ToolCode.motion, rangeMotion),
          ToolItem(ToolCode.rangeTransition, rangeTransition, enabled: (c.range?.$2 ?? 0) > 0),
          ToolItem(ToolCode.look, rangeLook),
          ToolItem(ToolCode.clearEffects, rangeClean),
          if (!_emptyRange) ToolItem(ToolCode.pullOut, rangePullOut, enabled: !beforeCue),
        ];
      case Sel.audio:
        return [
          ToolItem(ToolCode.split, musicSplit),
          ToolItem(ToolCode.removePart, musicRemovePart, enabled: c.project.audioParts().length > 1),
          ToolItem(ToolCode.volume, musicVolume),
          ToolItem(ToolCode.fades, musicFades),
          ToolItem(ToolCode.start, musicStart),
          ToolItem(ToolCode.beat, detectBeat),
          ToolItem(ToolCode.musicReplace, addMusic),
          ToolItem(ToolCode.remove, removeMusic),
        ];
      case Sel.overlay:
        final isText = c.selectedOverlay?['text'] != null;
        return [
          if (isText) ToolItem(ToolCode.edit, editOverlayText),
          if (isText) ToolItem(ToolCode.color, overlayColor),
          if (isText) ToolItem(ToolCode.font, () => showFontSheet(context, c)),
          ToolItem(ToolCode.animation, overlayAnim),
          ToolItem(ToolCode.bounce, overlayBounce),
          if (!isText) ToolItem(ToolCode.flip, overlayFlip),
          ToolItem(ToolCode.textStart, overlayFromHere),
          ToolItem(ToolCode.end, overlayToEnd),
          ToolItem(ToolCode.front, overlayToFront),
          ToolItem(ToolCode.delete, deleteOverlay),
        ];
      case Sel.lyric:
        return [
          ToolItem(ToolCode.edit, editLyric),
          ToolItem(ToolCode.sync, () => adjustSync(context, c), enabled: c.project.lyrics.isNotEmpty || c.project.scenes.isNotEmpty),
          ToolItem(ToolCode.lyricsStart, lyricStartHere),
          ToolItem(ToolCode.lyricsEnd, lyricEndHere),
          ToolItem(ToolCode.style, subtitleStyle),
          ToolItem(ToolCode.lyrics, openLyrics),
          ToolItem(ToolCode.delete, deleteLyric),
        ];
      case Sel.none:
        return [
          ToolItem(ToolCode.photos, addPhotos),
          ToolItem(ToolCode.music, addMusic),
          ToolItem(ToolCode.mainLyrics, () => importSubtitle(context, c)),
          ToolItem(ToolCode.sync, () => adjustSync(context, c), enabled: c.project.lyrics.isNotEmpty || c.project.scenes.isNotEmpty),
          ToolItem(ToolCode.autoSync, autoSync, enabled: c.project.scenes.isNotEmpty),
          ToolItem(ToolCode.layout, regroupAll),
          ToolItem(ToolCode.order, () => openPhotoOrder(context, c), enabled: c.project.scenes.isNotEmpty),
          ToolItem(ToolCode.text, addText),
          ToolItem(ToolCode.sticker, addSticker),
          ToolItem(ToolCode.look, currentPhotoLook, enabled: c.project.scenes.any((s) => !isEmptyScene(s))),
          ToolItem(ToolCode.transitions, transitionsAll, enabled: c.project.scenes.length > 1),
          ToolItem(ToolCode.frame, frameSettings),
          ToolItem(ToolCode.mainStyle, subtitleStyle),
          ToolItem(ToolCode.font, () => showFontSheet(context, c)),
        ];
    }
  }
}

class ToolBar extends StatelessWidget {
  const ToolBar({super.key, required this.tools});
  final Tools tools;

  Widget _button(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18),
                const SizedBox(width: 4),
                Text(label, style: const TextStyle(fontSize: 12), maxLines: 1, softWrap: false),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _more(BuildContext context, List<ToolItem> rest) async {
    final chosen = await showModalBottomSheet<ToolItem>(
      context: context,
      builder: (sheet) => SafeArea(
        child: GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          childAspectRatio: 2,
          padding: const EdgeInsets.all(12),
          children: [
            for (final item in rest) _button(item.icon, item.label, () => Navigator.pop(sheet, item)),
          ],
        ),
      ),
    );
    if (context.mounted && chosen != null) chosen.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final c = tools.c;
    final actions = {for (final item in tools.items()) if (item.enabled) item.code: item};
    final layout = ToolLayout.read(tools.group, c.toolLayouts);
    final items = layout.visible.map((code) => actions[code]).whereType<ToolItem>().toList();
    if (items.isEmpty && c.sel == Sel.none) return const SizedBox.shrink();
    final buttons = [
      for (final item in items.take(8)) _button(item.icon, item.label, item.onTap),
    ];
    final rows = buttons.length > 4 ? 2 : 1;
    final columns = (buttons.length / rows).ceil();
    return Material(
      color: panel,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: rows * 44.0,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.sel != Sel.none || items.length > 8)
                SizedBox(
                  width: 44,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (c.sel != Sel.none)
                        Expanded(
                          child: InkWell(onTap: c.deselect, child: const Icon(Icons.keyboard_arrow_down, size: 26)),
                        ),
                      if (items.length > 8)
                        Expanded(
                          child: InkWell(
                            onTap: () => _more(context, items.sublist(8)),
                            child: const FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.more_horiz, size: 20),
                                  Text('더보기', style: TextStyle(fontSize: 11)),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (buttons.isNotEmpty)
                Expanded(
                  child: Column(
                    children: [
                      for (var row = 0; row < rows; row++)
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final button in buttons.skip(row * columns).take(columns)) Expanded(child: button),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- shared sheets ----

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
    ),
  );
}

Future<String?> pickChoice(BuildContext context, String title, Map<String, String> options, String? current) {
  return showModalBottomSheet<String>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SheetTitle(title),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in options.entries) ChoiceChip(label: Text(e.value), selected: e.key == current, onSelected: (_) => Navigator.pop(context, e.key)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

Future<String?> pickTemplate(
  BuildContext context,
  String title, {
  bool allowDrawing = false,
  ValueNotifier<bool>? onePhoto,
  bool allScenes = false,
  ValueNotifier<bool>? regroup,
  int? timedCount,
  bool canReverse = false,
  bool copyLayout = false,
  bool blank = false,
}) {
  var reversed = false;
  final preferred = timedCount == null ? null : timedCount > 4 ? 6 : timedCount;
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SheetTitle(title),
            if (canReverse)
              ListTile(
                dense: true,
                leading: const Icon(Icons.swap_horiz),
                title: const Text('사진 위치 뒤집기'),
                subtitle: const Text('빈칸 포함 · 등장 시간과 순서 유지'),
                onTap: () => Navigator.pop(context, '__reverse'),
              ),
            if (allScenes)
              ListTile(
                dense: true,
                leading: const Icon(Icons.view_carousel_outlined),
                title: const Text('전체 장면 배치'),
                onTap: () => Navigator.pop(context, '__all'),
              ),
            if (timedCount != null) ...[
              StatefulBuilder(
                builder: (context, update) => Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      title: const Text('사진 위치 역순', style: TextStyle(color: Colors.tealAccent)),
                      subtitle: Text(reversed ? '한 장면에 합치기 · 마지막 칸부터 원래 시간에 등장' : '한 장면에 합치기 · 첫 칸부터 원래 시간에 등장'),
                      value: reversed,
                      onChanged: (v) => update(() => reversed = v),
                    ),
                    const Text('남는 칸은 비우고, 넘치는 사진은 뒤에 그대로 둬요.', style: TextStyle(fontSize: 12, color: Colors.white70)),
                    const SizedBox(height: 10),
                    _TemplateChoices([
                      for (final t in templates.keys)
                        if (templateCells[t] == preferred) t,
                      for (final t in templates.keys)
                        if (t != 'Single' && templateCells[t] != preferred) t,
                    ], photos: timedCount, reversed: reversed),
                  ],
                ),
              ),
              const Divider(height: 1),
              const _SheetTitle('각 장면에 따로 적용'),
            ],
            if (regroup != null)
              ValueListenableBuilder<bool>(
                valueListenable: regroup,
                builder: (_, value, _) => SwitchListTile(
                  dense: true,
                  title: const Text('사진 다시 묶기'),
                  subtitle: Text(value ? '사진 순서대로 묶고 장면 시간을 다시 나눠요' : '장면 수와 시간을 유지하고 배치만 바꿔요'),
                  value: value,
                  onChanged: (v) => regroup.value = v,
                ),
              ),
            if (copyLayout)
              ListTile(
                dense: true,
                leading: const Icon(Icons.copy_outlined),
                title: const Text('기준 장면의 분할 모양 복사'),
                subtitle: const Text('사진과 시간 유지'),
                onTap: () => Navigator.pop(context, '__copy'),
              ),
            if (blank) const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 12), child: Text('나눈 뒤 빈칸을 누르면 첫 사진 묶음만큼 장면이 생겨요.')),
            if (onePhoto != null)
              ValueListenableBuilder<bool>(
                valueListenable: onePhoto,
                builder: (_, value, _) => SwitchListTile(
                  title: const Text('현재 사진 한 장으로 나누기'),
                  subtitle: const Text('원본 구도 그대로 조각별로 등장'),
                  value: value,
                  onChanged: (v) => onePhoto.value = v,
                ),
              ),
            if (allowDrawing)
              ListTile(
                leading: const Icon(Icons.draw_outlined),
                title: const Text('그리기'),
                subtitle: const Text('직선·대각선·곡선으로 계속 나누기'),
                onTap: () => Navigator.pop(context, '__draw'),
              ),
            _TemplateChoices(templates.keys.where((t) => !blank || t != 'Single')),
          ],
        ),
      ),
    ),
  );
}

class _TemplateChoices extends StatelessWidget {
  const _TemplateChoices(this.options, {this.photos, this.reversed = false});
  final Iterable<String> options;
  final int? photos;
  final bool reversed;

  Widget _choice(BuildContext context, String t) {
    final count = photos;
    final slots = templateCells[t]!;
    final numbers = count == null ? null : List.generate(slots, (i) {
      final index = reversed ? slots - 1 - i : i;
      return index < count ? '${index + 1}' : '+';
    });
    final prefix = reversed ? 'timed:reverse:' : 'timed:';
    return InkWell(
      onTap: () => Navigator.pop(context, count == null ? t : '$prefix$t'),
      child: Column(
        children: [
          Semantics(
            label: numbers?.join(' '),
            child: SizedBox(width: 54, height: 54, child: CustomPaint(painter: _TemplateIcon(t, numbers))),
          ),
          const SizedBox(height: 4),
          Text(templates[t]!, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    child: Wrap(spacing: 14, runSpacing: 14, children: [for (final t in options) _choice(context, t)]),
  );
}

class _TemplateIcon extends CustomPainter {
  _TemplateIcon(this.t, this.numbers);
  final String t;
  final List<String>? numbers;

  void _number(Canvas canvas, Offset center, int index) {
    final number = numbers?[index];
    if (number == null) return;
    final label = TextPainter(
      text: TextSpan(
        text: number,
        style: TextStyle(fontSize: 11, color: number == '+' ? Colors.white60 : Colors.tealAccent, fontWeight: FontWeight.bold),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, center - Offset(label.width / 2, label.height / 2));
    label.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = Colors.white24;
    final line = Paint()
      ..color = Colors.white70
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    if (splitEdges.containsKey(t)) {
      line.strokeJoin = StrokeJoin.round;
      for (final (index, poly) in splitPolygons(t).indexed) {
        final path = regionPath(poly, Size(size.width - 3, size.height - 3)).shift(const Offset(1.5, 1.5));
        canvas.drawPath(path, fill);
        canvas.drawPath(path, line);
        final center = poly.fold(Offset.zero, (sum, p) => sum + Offset(p[0] * (size.width - 3), p[1] * (size.height - 3))) / poly.length.toDouble();
        _number(canvas, center + const Offset(1.5, 1.5), index);
      }
      return;
    }
    for (final (index, r) in templateRects(t, t.startsWith('Big') ? 0.6 : 0.5).indexed) {
      final rect = Rect.fromLTWH(r[0] * size.width + 1.5, r[1] * size.height + 1.5, r[2] * size.width - 3, r[3] * size.height - 3);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), fill);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), line);
      _number(canvas, rect.center, index);
    }
  }

  @override
  bool shouldRepaint(_TemplateIcon old) => old.t != t || old.numbers != numbers;
}

const _palette = <List<int>>[
  [255, 255, 255, 255],
  [0, 0, 0, 255],
  [255, 214, 79, 255],
  [255, 107, 107, 255],
  [255, 145, 200, 255],
  [124, 92, 255, 255],
  [77, 171, 247, 255],
  [81, 207, 102, 255],
];

Future<List<int>?> pickColor(BuildContext context) {
  return showModalBottomSheet<List<int>>(
    context: context,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            for (final c in _palette)
              GestureDetector(
                onTap: () => Navigator.pop(context, c),
                child: CircleAvatar(
                  radius: 20,
                  backgroundColor: Colors.white24,
                  child: CircleAvatar(radius: 17, backgroundColor: Color.fromARGB(c[3], c[0], c[1], c[2])),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// A slider that applies while dragging. [apply] runs with history off; the
/// caller sets a checkpoint first so the whole drag is one undo step.
Future<void> showSliderSheet(
  BuildContext context,
  String title,
  double value,
  double min,
  double max,
  String Function(double) format,
  Future<void> Function(double) apply, {
  List<double> chips = const [],
}) {
  var v = value.clamp(min, max);
  var sending = false;
  double? pending;
  Future<void> send(double x) async {
    pending = x;
    if (sending) return;
    sending = true;
    while (pending != null) {
      final next = pending!;
      pending = null;
      await apply(next);
    }
    sending = false;
  }

  return showModalBottomSheet<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, set) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SheetTitle('$title · ${format(v)}'),
            Slider(
              value: v,
              min: min,
              max: max,
              onChanged: (x) {
                set(() => v = x);
                send(x);
              },
            ),
            if (chips.isNotEmpty)
              Wrap(
                spacing: 8,
                children: [
                  for (final x in chips)
                    ActionChip(
                      label: Text(format(x)),
                      onPressed: () {
                        set(() => v = x.clamp(min, max));
                        send(v);
                      },
                    ),
                ],
              ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    ),
  );
}

/// Each position is a separate edit target, including repeated uses of one file.
typedef _PhotoPosition = ({int scene, int cell});

Future<void> editLook(BuildContext context, EditorController c, int? scene, [int? last]) async {
  final project = c.project;
  final current = scene ?? project.sceneAt(c.playhead.value);
  final photos = <_PhotoPosition>[];
  for (var i = last == null ? 0 : scene!; i < project.scenes.length && (last == null || i <= last); i++) {
    final cells = project.scenes[i]['cells'] as List;
    for (var k = 0; k < cells.length; k++) {
      if (cells[k]['media'] != null) photos.add((scene: i, cell: k));
    }
  }
  if (photos.isEmpty || current == null) {
    toast(context, '먼저 사진을 넣어 주세요');
    return;
  }
  if (c.playing) c.pause();
  final selected = c.sel == Sel.scene ? c.cell : null;
  var initial = photos.indexWhere((p) => p.scene == current && p.cell == selected);
  if (initial < 0) initial = photos.indexWhere((p) => p.scene >= current);
  if (initial < 0) initial = photos.length - 1;
  _showPhoto(c, photos[initial]);
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _LookSheet(c: c, photos: photos, initial: initial, range: last == null ? null : (scene!, last)),
  );
}

void _showPhoto(EditorController c, _PhotoPosition p) {
  final s = c.project.scenes[p.scene];
  final cell = s['cells'][p.cell] as Json;
  final start = c.project.sceneStart(p.scene);
  final duration = s['duration_ms'] as int;
  final entry = (cell['entrance']?['start_ms'] as int? ?? 0).clamp(0, duration - 1);
  final local = c.playhead.value - start;
  if (local < entry || local >= duration || (local == entry && (entry > 0 || (s['fade_in_ms'] ?? 0) != 0))) {
    c.seek(start + entry + (duration - entry) ~/ 2);
  }
  if (c.sel == Sel.scene) c.select(Sel.scene, scene: p.scene, cell: p.cell);
}

class _LookSheet extends StatefulWidget {
  const _LookSheet({required this.c, required this.photos, required this.initial, required this.range});
  final EditorController c;
  final List<_PhotoPosition> photos;
  final int initial;
  final (int, int)? range;

  @override
  State<_LookSheet> createState() => _LookSheetState();
}

class _LookSheetState extends State<_LookSheet> {
  late int index;
  late Json look;
  final _drafts = <int, Json>{};
  final _pending = <int, Json>{};
  Future<void>? _sending;
  int? _lastSent;
  late final EditorController c = widget.c;
  late final List<_PhotoPosition> photos = widget.photos;

  @override
  void initState() {
    super.initState();
    index = widget.initial;
    look = _read(index);
  }

  Json _read(int i) {
    final p = photos[i];
    final s = c.project.scenes[p.scene];
    return copyJson(_drafts[i] ?? (s['cells'][p.cell]['look'] ?? s['look'] ?? c.project.settings['look']) as Json);
  }

  void _move(int to) {
    _showPhoto(c, photos[to]);
    setState(() {
      index = to;
      look = _read(to);
    });
  }

  // Coalesce sliders per photo. A late reply must never write to a new target.
  void _send() {
    _drafts[index] = copyJson(look);
    _pending[index] = _drafts[index]!;
    _sending ??= _flush();
  }

  Future<void> _flush() async {
    while (_pending.isNotEmpty) {
      final i = _pending.keys.first;
      final p = photos[i];
      final value = _pending.remove(i)!;
      await c.tryRun('set_photo_look', {'scene': p.scene, 'cell': p.cell, 'look': value, 'history': _lastSent != i}, (message) {
        if (mounted) toast(context, message);
      });
      _lastSent = i;
    }
    _sending = null;
  }

  Future<void> _applyGroup() async {
    final range = widget.range;
    final value = copyJson(look);
    await _sending;
    if (!mounted) return;
    if (range == null) {
      await c.tryRun('set_all_looks', {'look': value});
    } else {
      final scenes = <Json>[];
      for (var i = range.$1; i <= range.$2; i++) {
        final s = copyJson(c.project.scenes[i]);
        s['look'] = value;
        for (final cell in (s['cells'] as List).cast<Json>()) {
          cell.remove('look');
        }
        scenes.add(s);
      }
      await c.tryRun('set_scenes', {'from': range.$1, 'scenes': scenes});
    }
    if (mounted) Navigator.pop(context);
  }

  void _set(String key, Object value) {
    setState(() => look[key] = value);
    _send();
  }

  Widget _slider(String label, String key, double min, double max) => Row(
    children: [
      SizedBox(width: 64, child: Text(label, style: const TextStyle(fontSize: 13))),
      Expanded(
        child: Slider(value: (look[key] as num).toDouble().clamp(min, max), min: min, max: max, onChanged: (v) => _set(key, v)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '이전 사진',
                  onPressed: index > 0 ? () => _move(index - 1) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text('사진 ${index + 1} / ${photos.length} · 개별 필터', textAlign: TextAlign.center, style: const TextStyle(fontSize: 15)),
                ),
                IconButton(
                  tooltip: '다음 사진',
                  onPressed: index + 1 < photos.length ? () => _move(index + 1) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final e in filters.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(label: Text(e.value), selected: look['filter'] == e.key, onSelected: (_) => _set('filter', e.key)),
                    ),
                ],
              ),
            ),
            if (look['filter'] != 'None') _slider('강도', 'strength', 0, 1),
            _slider('밝기', 'brightness', -1, 1),
            _slider('대비', 'contrast', -1, 1),
            _slider('채도', 'saturation', -1, 1),
            _slider('색온도', 'warmth', -1, 1),
            Row(
              children: [
                TextButton(
                  onPressed: () {
                    setState(() => look = {...look, 'filter': 'None', 'strength': 1.0, 'brightness': 0.0, 'contrast': 0.0, 'saturation': 0.0, 'warmth': 0.0});
                    _send();
                  },
                  child: const Text('초기화'),
                ),
                const Spacer(),
                if (photos.length > 1)
                  TextButton(
                    onPressed: _applyGroup,
                    child: Text(widget.range == null ? '모든 장면에 적용' : '선택한 사진에 적용'),
                  ),
                FilledButton(
                  onPressed: () async {
                    await _sending;
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('완료'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FadeSheet extends StatefulWidget {
  const _FadeSheet({required this.c});
  final EditorController c;

  @override
  State<_FadeSheet> createState() => _FadeSheetState();
}

class _FadeSheetState extends State<_FadeSheet> {
  late Json track = copyJson(widget.c.project.audio!);

  void _set(String key, double secs) {
    setState(() => track[key] = (secs * 1000).round());
    widget.c.tryRun('set_audio_track', {'track': track, 'history': false});
  }

  @override
  Widget build(BuildContext context) {
    Widget row(String label, String key) {
      final v = (track[key] as int) / 1000;
      return Row(
        children: [
          const SizedBox(width: 20),
          SizedBox(width: 90, child: Text(label)),
          Expanded(
            child: Slider(value: v.clamp(0, 10), min: 0, max: 10, divisions: 20, onChanged: (x) => _set(key, x)),
          ),
          SizedBox(width: 48, child: Text('${v.toStringAsFixed(1)}초')),
        ],
      );
    }

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [const _SheetTitle('페이드'), row('점점 크게', 'fade_in_ms'), row('점점 작게', 'fade_out_ms'), const SizedBox(height: 12)],
      ),
    );
  }
}

class _FrameSheet extends StatefulWidget {
  const _FrameSheet({required this.c});
  final EditorController c;

  @override
  State<_FrameSheet> createState() => _FrameSheetState();
}

class _FrameSheetState extends State<_FrameSheet> {
  EditorController get c => widget.c;
  late Json s = copyJson(c.project.settings);
  bool _checkpointed = false;

  Future<void> _apply({bool history = true}) async {
    if (!history && !_checkpointed) {
      _checkpointed = true;
      await c.checkpoint();
    }
    await c.tryRun('set_settings', {'settings': s, 'history': history});
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SheetTitle('화면'),
            const Text('일반 사진: 전체 맞춤 · 분할 영역: 꽉 채우기', style: TextStyle(fontSize: 12, color: Colors.white70)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('자동 효과 (움직임·전환)'),
              subtitle: const Text('끄면 사진이 움직이지 않고 장면이 바로 바뀝니다. 모든 장면과 새로 넣는 사진에 적용', style: TextStyle(fontSize: 12)),
              value: (s['default_motion'] ?? 'Auto') != 'None',
              onChanged: (on) async {
                await c.tryRun('set_auto_effects', {'on': on});
                if (mounted) setState(() => s = copyJson(c.project.settings));
              },
            ),
            const Text('비율', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                for (final a in aspects)
                  ChoiceChip(
                    label: Text(a.$1),
                    selected: s['width'] == a.$2 && s['height'] == a.$3,
                    onSelected: (_) {
                      setState(
                        () => s
                          ..['width'] = a.$2
                          ..['height'] = a.$3,
                      );
                      _apply();
                    },
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const Text('칸 사이 간격', style: TextStyle(color: Colors.white70)),
            Slider(
              value: (s['cell_gap'] as num).toDouble().clamp(0, 0.05),
              max: 0.05,
              onChanged: (v) {
                setState(() => s['cell_gap'] = v);
                _apply(history: false);
              },
            ),
            const Text('모서리 둥글게', style: TextStyle(color: Colors.white70)),
            Slider(
              value: (s['cell_radius'] as num).toDouble().clamp(0, 0.3),
              max: 0.3,
              onChanged: (v) {
                setState(() => s['cell_radius'] = v);
                _apply(history: false);
              },
            ),
            const Text('기본 움직임 세기 · 개별 설정 우선', style: TextStyle(color: Colors.white70)),
            Slider(
              value: (s['motion_amount'] as num).toDouble().clamp(0, 0.3),
              max: 0.3,
              onChanged: (v) {
                setState(() => s['motion_amount'] = v);
                _apply(history: false);
              },
            ),
            const Text('배경색', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              children: [
                for (final col in _palette)
                  GestureDetector(
                    onTap: () {
                      setState(() => s['background'] = col);
                      _apply();
                    },
                    child: CircleAvatar(
                      radius: 16,
                      backgroundColor: Colors.white24,
                      child: CircleAvatar(radius: 13, backgroundColor: Color.fromARGB(255, col[0], col[1], col[2])),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class SubtitleSheet extends StatefulWidget {
  const SubtitleSheet({super.key, required this.c});
  final EditorController c;

  @override
  State<SubtitleSheet> createState() => _SubtitleSheetState();
}

class _SubtitleSheetState extends State<SubtitleSheet> {
  late Json st = copyJson(widget.c.project.subtitle);

  void _set(String key, Object? v) {
    setState(() => st[key] = v);
    widget.c.tryRun('set_subtitle', {'style': st, 'history': false});
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SheetTitle('자막 모양'),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.open_with),
              title: const Text('미리보기에서 끌어 위치 옮기기'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.pop(context);
                widget.c.editCaption(true);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.font_download_outlined),
              title: const Text('글씨체'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await showFontSheet(context, widget.c);
                if (mounted) setState(() => st['font'] = widget.c.project.subtitle['font']);
              },
            ),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('가사 자막 보이기'), value: st['enabled'] as bool, onChanged: (v) => _set('enabled', v)),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('굵게'), value: st['bold'] as bool, onChanged: (v) => _set('bold', v)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('글자 뒤 상자'),
              value: st['box_color'] != null,
              onChanged: (v) => _set('box_color', v ? [0, 0, 0, 150] : null),
            ),
            const Text('크기', style: TextStyle(color: Colors.white70)),
            Slider(value: (st['size'] as num).toDouble().clamp(0.02, 0.12), min: 0.02, max: 0.12, onChanged: (v) => _set('size', v)),
            const Text('아래에서 높이', style: TextStyle(color: Colors.white70)),
            Slider(value: (st['bottom'] as num).toDouble().clamp(0.0, 0.8), max: 0.8, onChanged: (v) => _set('bottom', v)),
            const Text('글자색', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              children: [
                for (final col in _palette)
                  GestureDetector(
                    onTap: () => _set('color', col),
                    child: CircleAvatar(
                      radius: 16,
                      backgroundColor: Colors.white24,
                      child: CircleAvatar(radius: 13, backgroundColor: Color.fromARGB(255, col[0], col[1], col[2])),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text('나타나는 방식', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                for (final e in textAnims.entries) ChoiceChip(label: Text(e.value), selected: st['anim'] == e.key, onSelected: (_) => _set('anim', e.key)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
