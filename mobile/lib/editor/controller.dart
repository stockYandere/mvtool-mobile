// Editor state: the project from the engine, selection, playhead and playback,
// autosave. Widgets listen to it and send edits through [run].

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../engine.dart';
import '../model.dart';
import '../platform.dart';
import 'timeline_sync.dart';

typedef TrayLanding = ({int scene, bool after});

enum Sel { none, scene, range, audio, overlay, lyric }

class EditorController extends ChangeNotifier {
  EditorController(this.engine, this.dir, this.project);

  final Engine engine;

  /// Folder of this project (project.mvproj + meta.json).
  final Directory dir;
  Json project;
  // Shared by all projects, outside project history.
  Json toolLayouts = {};

  bool canUndo = false;
  bool canRedo = false;

  /// Playhead in ms. Changes many times a second, so it has its own notifier.
  final playhead = ValueNotifier<int>(0);
  bool playing = false;
  Ticker? _ticker;
  final _clock = PreviewClock(Native.playerPosition);
  bool _musicOn = false;
  int _musicPart = -1;

  Sel sel = Sel.none;
  int? scene;
  int? cell;
  int? overlay;
  int? lyric;

  /// Long-press-and-drag selection of consecutive scenes: where it started and
  /// where the finger is now (either order).
  int _rangeAnchor = 0;
  int _rangeEnd = 0;

  /// Waveform: loudness 0 – 255 per [peakMs].
  List<int> peaks = const [];
  int peakMs = 50;
  (double, int)? sourceBeat;
  String? _loadedMusic;
  int _audioGeneration = 0;

  String? _savedStyle;
  static Json? _recentStyle;
  Timer? _saveTimer;
  String? busy;

  String get name => (_meta['name'] as String?) ?? '새 프로젝트';
  Json _meta = {};

  /// How far playback goes: the photos, or the music when it is longer (so a
  /// project with only music still plays, e.g. to time lyrics).
  int get total => math.max(project.totalMs, project.audioRange()?.$2 ?? 0);

  // Only new projects inherit the last style. Loading a saved project always
  // restores its own subtitle, including a custom font and preview position.
  static Future<Json?> lastSubtitle() async {
    if (_recentStyle != null) return copyJson(_recentStyle!);
    final prefs = await Native.settings();
    final remembered = prefs['last_subtitle'];
    if (remembered is Json) return remembered;
    final last = prefs['last_project'];
    if (last is! String) return null;
    try {
      final old = jsonDecode(await File('$last/project.mvproj').readAsString());
      if (old is Json && old['subtitle'] is Json) return old.subtitle;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  static Future<EditorController> open(Engine engine, Directory dir, {bool musicSession = false}) async {
    final file = File('${dir.path}/project.mvproj');
    final existing = file.existsSync();
    if (!existing) {
      final style = await lastSubtitle();
      if (style != null) {
        final font = style['font'];
        if (font is String && !File(font).existsSync()) style['font'] = null;
        try {
          await engine.call('set_subtitle', {'style': style, 'history': false});
        } on EngineError {
          // An incompatible preference must never block project creation.
        }
      }
    }
    final reply = existing ? await engine.call('open', {'path': file.path}) : await engine.call('get');
    final c = EditorController(engine, dir, reply['project'] as Json).._musicSession = musicSession;
    final layouts = (await Native.settings())['tool_layouts'];
    if (layouts is Json) c.toolLayouts = layouts;
    final meta = File('${dir.path}/meta.json');
    if (meta.existsSync()) c._meta = jsonDecode(meta.readAsStringSync()) as Json;
    await c._afterAudioChange();
    return c;
  }

  /// Sends an edit to the engine. Returns its `result`, or throws [EngineError].
  Future<Object?> run(String op, [Map<String, Object?> args = const {}]) async {
    final reply = await engine.call(op, args);
    final p = reply['project'];
    if (p is Json) {
      final hadAudio = project.audioMedia()?['path'];
      // Removing the left-hand gap shifts the selected photo one slot.
      if ((op == 'absorb_gap' || op == 'trim_against_cue') && selectedScene?['id'] == args['photo_id'] && reply['result'] is int) {
        scene = reply['result'] as int;
      }
      project = p;
      if (reply.containsKey('can_undo')) {
        canUndo = reply['can_undo'] as bool;
        canRedo = reply['can_redo'] as bool;
      } else if (args['history'] != false) {
        canUndo = true;
        canRedo = false;
      }
      _fixSelection();
      traySelection = traySelection.where(tray.contains).toList();
      if (playhead.value > total) playhead.value = total;
      _scheduleSave();
      notifyListeners();
      if (project.audioMedia()?['path'] != hadAudio) await _afterAudioChange();
    }
    return reply['result'];
  }

  /// Runs [op] and shows its error instead of throwing.
  Future<Object?> tryRun(String op, [Map<String, Object?> args = const {}, void Function(String)? onError]) async {
    try {
      return await run(op, args);
    } on EngineError catch (e) {
      onError?.call(e.message);
      return null;
    }
  }

  /// Marks the start of a continuous edit (slider, drag): one undo step for all of it.
  Future<void> checkpoint() async {
    await engine.call('checkpoint');
    canUndo = true;
    canRedo = false;
  }

  Future<void> undo() => run('undo');
  Future<void> redo() => run('redo');

  void setBusy(String? text) {
    busy = text;
    notifyListeners();
  }

  void _fixSelection() {
    final n = project.scenes.length;
    if (entranceScene != null && entranceScene! >= n) entranceScene = null;
    if (entranceTarget != null) {
      entranceRecording = (entranceTarget!['cells'] as List).any((c) => c['entrance'] != null && c['entrance']['start_ms'] == null);
    }
    if (scene != null && scene! >= n) scene = n == 0 ? null : n - 1;
    if (sel == Sel.scene && scene == null) sel = Sel.none;
    if (scene != null && cell != null) cell = cell!.clamp(0, sceneRegions(project.scenes[scene!]).length - 1);
    if (sel == Sel.range) {
      if (n == 0) {
        sel = Sel.none;
      } else {
        _rangeAnchor = _rangeAnchor.clamp(0, n - 1);
        _rangeEnd = _rangeEnd.clamp(0, n - 1);
      }
    }
    if (sel == Sel.audio && project.audio == null) sel = Sel.none;
    if (sel == Sel.overlay && project.overlayById(overlay) == null) sel = Sel.none;
    if (sel == Sel.lyric && (lyric == null || lyric! >= project.lyrics.length)) sel = Sel.none;
  }

  void select(Sel what, {int? scene, int? cell, int? overlay, int? lyric}) {
    if (entranceBusy && entranceScene != null) return;
    if (entranceScene != null && (what != Sel.scene || (scene != null && scene != entranceScene))) {
      pause();
      entranceScene = null;
      entranceRecording = false;
      entrancePickingOrder = false;
    }
    sel = what;
    if (scene != null) this.scene = scene;
    this.cell = cell;
    if (overlay != null) this.overlay = overlay;
    if (lyric != null) this.lyric = lyric;
    notifyListeners();
  }

  void deselect() => select(Sel.none);

  /// Selects scenes [anchor] through [end] (inclusive, either order).
  void selectRange(int anchor, int end) {
    if (entranceBusy) return;
    if (entranceScene != null) closeEntrances();
    sel = Sel.range;
    _rangeAnchor = anchor;
    _rangeEnd = end;
    cell = null;
    notifyListeners();
  }

  /// The selected scenes as (first, last), inclusive.
  (int, int)? get range {
    if (sel != Sel.range) return null;
    final (a, b) = (_rangeAnchor, _rangeEnd);
    return a <= b ? (a, b) : (b, a);
  }

  Json? get selectedScene => sel == Sel.scene && scene != null && scene! < project.scenes.length ? project.scenes[scene!] : null;
  Json? get selectedOverlay => sel == Sel.overlay ? project.overlayById(overlay) : null;

  // ---- region entrances ----

  int? entranceScene;
  bool entranceRecording = false;
  bool entranceBusy = false;
  bool entrancePickingOrder = false;
  final entrancePicked = <int>[];
  int entranceFadeMs = -1; // -1 = automatic duration-proportional fade.
  bool entranceFadeAll = true;
  String? entranceError;

  Json? get entranceTarget => entranceScene != null && entranceScene! < project.scenes.length ? project.scenes[entranceScene!] : null;

  List<int> get entranceOrder {
    final cells = (entranceTarget?['cells'] as List?) ?? const [];
    final order = [
      for (var k = 0; k < cells.length; k++)
        if (cells[k]['media'] != null) k,
    ];
    order.sort((a, b) {
      final d = ((cells[a]['entrance_order'] as int?) ?? a).compareTo((cells[b]['entrance_order'] as int?) ?? b);
      return d == 0 ? a.compareTo(b) : d;
    });
    return order;
  }

  int? get entranceNext => entranceOrder.where((k) {
    final e = (entranceTarget!['cells'] as List)[k]['entrance'] as Json?;
    return e != null && e['start_ms'] == null;
  }).firstOrNull;

  int? get entranceLocal {
    final s = entranceTarget;
    if (s == null) return null;
    final local = playhead.value - project.sceneStart(entranceScene!);
    return local >= 0 && local < (s['duration_ms'] as int) ? local : null;
  }

  void openEntrances() {
    if (selectedScene == null || isEmptyScene(selectedScene!)) return;
    pause();
    entranceScene = scene;
    entranceRecording = false;
    entrancePickingOrder = false;
    entrancePicked.clear();
    entranceError = null;
    cell = entranceOrder.firstOrNull;
    seek(project.sceneStart(scene!));
    notifyListeners();
  }

  void closeEntrances() {
    if (entranceBusy) return;
    pause();
    entranceScene = null;
    entranceRecording = false;
    entrancePickingOrder = false;
    entrancePicked.clear();
    notifyListeners();
  }

  Future<void> _entranceEdit(Future<void> Function() edit) async {
    if (entranceBusy || entranceTarget == null) return;
    entranceBusy = true;
    entranceError = null;
    notifyListeners();
    try {
      await edit();
    } on EngineError catch (e) {
      entranceError = e.message;
    } finally {
      entranceBusy = false;
      notifyListeners();
    }
  }

  Object? _entranceFade(Json? previous) => previous != null ? previous['fade_ms'] : (entranceFadeMs < 0 ? null : entranceFadeMs);

  Future<void> startEntranceRecording() async {
    pause();
    await _entranceEdit(() async {
      final s = copyJson(entranceTarget!);
      for (final k in entranceOrder) {
        final cells = s['cells'] as List;
        final previous = cells[k]['entrance'] as Json?;
        cells[k]['entrance'] = {'start_ms': null, 'fade_ms': _entranceFade(previous)};
      }
      await run('set_scene', {'index': entranceScene, 'scene': s});
      entranceRecording = true;
      entrancePickingOrder = false;
      seek(project.sceneStart(entranceScene!));
    });
  }

  Future<void> markNextEntrance() async {
    final k = entranceNext;
    final local = entranceLocal; // Capture the tap before awaiting the engine.
    if (!entranceRecording || k == null || local == null) return;
    await _entranceEdit(() async {
      final previous = (entranceTarget!['cells'] as List)[k]['entrance'] as Json?;
      await run('set_cell_entrance', {
        'scene': entranceScene,
        'cell': k,
        'entrance': {'start_ms': local, 'fade_ms': _entranceFade(previous)},
      });
      cell = k;
      if (entranceNext == null) entranceRecording = false;
    });
  }

  Future<void> entranceHere() async {
    final local = entranceLocal;
    final k = cell;
    if (local == null || k == null) return;
    await _setEntranceTime(k, local);
  }

  Future<void> nudgeEntrance(int delta) async {
    final k = cell;
    if (k == null || entranceTarget == null) return;
    final e = (entranceTarget!['cells'] as List)[k]['entrance'] as Json?;
    final start = e?['start_ms'] as int?;
    if (start == null) return;
    final local = (start + delta).clamp(0, (entranceTarget!['duration_ms'] as int) - 1);
    await _setEntranceTime(k, local);
  }

  Future<void> _setEntranceTime(int k, int local) => _entranceEdit(() async {
    final previous = (entranceTarget!['cells'] as List)[k]['entrance'] as Json?;
    await run('set_cell_entrance', {
      'scene': entranceScene,
      'cell': k,
      'entrance': {'start_ms': local, 'fade_ms': _entranceFade(previous)},
    });
  });

  Future<void> changeEntranceFade(int ms) => _entranceEdit(() async {
    entranceFadeMs = ms;
    final s = copyJson(entranceTarget!);
    for (final k in entranceOrder) {
      if (!entranceFadeAll && k != cell) continue;
      final cells = s['cells'] as List;
      final previous = cells[k]['entrance'] as Json?;
      if (previous != null || !entranceFadeAll) cells[k]['entrance'] = {...?previous, if (previous == null) 'start_ms': 0, 'fade_ms': ms < 0 ? null : ms};
    }
    await run('set_scene', {'index': entranceScene, 'scene': s});
  });

  Future<void> clearEntrances() async {
    pause();
    await _entranceEdit(() async {
      final s = copyJson(entranceTarget!);
      for (final c in s['cells'] as List) {
        c['entrance'] = null;
      }
      await run('set_scene', {'index': entranceScene, 'scene': s});
      entranceRecording = false;
      entrancePickingOrder = false;
      entrancePicked.clear();
    });
  }

  void pickEntranceOrder() {
    pause();
    entrancePickingOrder = !entrancePickingOrder;
    entrancePicked.clear();
    notifyListeners();
  }

  Future<void> selectEntranceCell(int k) async {
    if (entranceTarget == null || !entranceOrder.contains(k) || entranceBusy) return;
    cell = k;
    if (entrancePickingOrder) {
      if (!entrancePicked.contains(k)) entrancePicked.add(k);
      if (entrancePicked.length == entranceOrder.length) {
        await _entranceEdit(() async {
          final s = copyJson(entranceTarget!);
          for (var rank = 0; rank < entrancePicked.length; rank++) {
            (s['cells'] as List)[entrancePicked[rank]]['entrance_order'] = rank;
          }
          await run('set_scene', {'index': entranceScene, 'scene': s});
          entrancePickingOrder = false;
          entrancePicked.clear();
        });
      }
    }
    notifyListeners();
  }

  // ---- playback ----

  void seek(int ms) {
    playhead.value = ms.clamp(0, total);
    if (playing) _restartMusic();
  }

  void togglePlay(TickerProvider vsync) => playing ? pause() : play(vsync);

  void play(TickerProvider vsync) {
    if (total == 0) return;
    if (entranceScene != null) {
      final start = project.sceneStart(entranceScene!);
      final end = start + (entranceTarget!['duration_ms'] as int);
      if (playhead.value < start || playhead.value >= end - 1) playhead.value = start;
    }
    if (playhead.value >= total - 50) playhead.value = 0;
    playing = true;
    _ticker?.dispose();
    _ticker = vsync.createTicker((elapsed) {
      final t = _clock.tick(elapsed.inMilliseconds);
      if (entranceTarget != null) {
        final end = project.sceneStart(entranceScene!) + (entranceTarget!['duration_ms'] as int);
        if (t >= end) {
          playhead.value = end - 1;
          pause();
          return;
        }
      }
      if (t >= total) {
        playhead.value = total;
        pause();
        return;
      }
      playhead.value = t;
      _syncMusic(t, elapsed.inMilliseconds);
    })..start();
    _restartMusic();
    notifyListeners();
  }

  void pause() {
    playing = false;
    _ticker?.dispose();
    _ticker = null;
    _clock.reset(playhead.value);
    _musicOn = false;
    Native.playerPause();
    notifyListeners();
  }

  void _restartMusic() {
    _musicOn = false;
    Native.playerPause();
    if (playing) {
      _clock.reset(playhead.value);
      _ticker?.stop();
      _ticker?.start();
      _syncMusic(playhead.value, 0);
    }
  }

  /// Starts or stops the music as the playhead enters or leaves it, and jumps
  /// over parts that were cut out.
  void _syncMusic(int t, int elapsedMs) {
    final a = project.audio;
    final at = project.audioSourceAt(t);
    if (a == null || at == null) {
      if (_musicOn) {
        _clock.reset(t, elapsedMs);
        _musicOn = false;
        Native.playerPause();
      }
      return;
    }
    if (!_musicOn || at.$1 != _musicPart) {
      _clock.reset(t, elapsedMs);
      _musicOn = true;
      _musicPart = at.$1;
      Native.playerPlay(at.$2, (a['volume'] as num).toDouble());
    }
    unawaited(_clock.follow(t - at.$2));
  }

  /// Selected music part (tap on the music track), for cutting.
  int audioPart = 0;

  Future<void> _afterAudioChange() async {
    final m = project.audioMedia();
    final path = m?['path'] as String?;
    if (path == _loadedMusic) return;
    _loadedMusic = path;
    peaks = const [];
    sourceBeat = null;
    final generation = ++_audioGeneration;
    await Native.playerRelease();
    if (generation != _audioGeneration) return;
    if (path == null) {
      notifyListeners();
      return;
    }
    // Share the decoded source with export, including VBR seeks and padding.
    // MediaPlayer keeps an open descriptor after prepare(), so the temporary
    // name can be unlinked immediately. Fall back when cache space is low.
    Directory? scratch;
    try {
      if (Native.android) {
        try {
          scratch = await Directory.systemTemp.createTemp('mvtool-pcm-');
        } on FileSystemException {
          // The original music can still be played.
        }
      }
      if (generation != _audioGeneration) return;
      final wav = scratch == null ? null : '${scratch.path}/source.wav';
      var loaded = false;
      try {
        final info = await engine.call('audio_info', {'preview_wav': ?wav});
        if (generation != _audioGeneration) return;
        peaks = ((info['peaks'] as List?) ?? const []).cast<int>();
        peakMs = (info['bucket_ms'] as int?) ?? 50;
        if (info['source_beat'] case [num bpm, int offset]) {
          sourceBeat = (bpm.toDouble(), offset);
        }
        if (info['preview'] == true && wav != null) {
          try {
            await Native.playerLoad(wav);
            loaded = true;
          } catch (_) {
            // This device could not open the PCM cache.
          }
        }
      } on EngineError {
        // Android may still be able to open the original file.
      }
      if (!loaded && generation == _audioGeneration) {
        try {
          await Native.playerLoad(path);
        } catch (_) {
          // Preview without sound.
        }
      }
    } finally {
      try {
        await scratch?.delete(recursive: true);
      } on FileSystemException {
        // Android may have reclaimed the cache already.
      }
    }
    if (generation != _audioGeneration) return;
    if (playing) _restartMusic();
    notifyListeners();
  }

  /// Lyrics just arrived: a project without photos gets one empty slot per line,
  /// which photos then drop into. Returns the number of slots.
  Future<int> lyricSlots() async {
    if (project.lyrics.isEmpty || project.scenes.any((s) => !isEmptyScene(s))) return 0;
    final n = await tryRun('lyric_slots');
    return n is int ? n : 0;
  }

  /// One line telling what can be done right now.
  String get hint {
    final empty = project.scenes.where(isEmptyScene).length;
    switch (sel) {
      case Sel.scene:
        if (scene != null && selectedScene != null && project.lyrics.isNotEmpty) {
          final edges = project.cueEdges;
          if (edges.starts.contains(project.sceneStart(scene!)) && edges.ends.contains(project.sceneStart(scene! + 1))) {
            return isEmptyScene(selectedScene!) ? 'SRT 시간 고정 · 사진 넣기로 채우세요' : 'SRT 시간 고정 · 구간 안에서 분할·교체 가능';
          }
          if (edges.starts.isNotEmpty) return isEmptyScene(selectedScene!) ? '빈칸을 눌러 사진 넣기 · 가사 시간 고정' : '흰 손잡이로 길이 조절 · 가사 시간 고정';
        }
        return selectedScene != null && isEmptyScene(selectedScene!) ? '빈 곳 · [사진 넣기]로 채우거나 [빈 곳 없애기]' : '흰 손잡이로 길이 조절 · 빈칸 끝에서 더 밀면 제거';
      case Sel.range:
        return '옆으로 끌면 여러 장 선택 · 위로 들면 한 장 이동';
      case Sel.audio:
        return '양 끝을 끌어 자르기 · 재생선에서 [분할] 후 [구간 삭제]';
      case Sel.lyric:
        return '양 끝을 끌어 가사 시간 조정 · 가운데를 눌러 수정';
      case Sel.overlay:
        return '미리보기에서 끌어 옮기고 두 손가락으로 크기·회전';
      case Sel.none:
        if (project.scenes.isEmpty && project.audio == null) return '사진이나 음악부터 넣으세요 · 가사(SRT)를 먼저 넣어도 돼요';
        if (empty > 0 && project.lyrics.isNotEmpty) return '빈칸 $empty개 · [사진] → [일반 추가]로 한 장씩 채우기';
        if (empty > 0) return '빈 곳 $empty개 · 빈 곳을 눌러 사진 넣기';
        return '꾹 눌러 위로 들면 이동 · 옆으로 끌면 여러 장 선택';
    }
  }

  // ---- photo tray ----

  /// Photos in no cell, in arrival order (kept by the engine, saved in the project).
  List<int> get tray => ((project['photo_tray'] as List?) ?? const []).cast<int>();

  /// Tray photos chosen together (long-press and drag in the tray), in order.
  List<int> traySelection = const [];

  void selectTray(List<int> ids) {
    traySelection = ids;
    notifyListeners();
  }

  /// The tray under the preview is shown; remembered per project.
  bool get trayVisible => (_meta['tray'] as bool?) ?? true;

  void toggleTray() {
    _meta['tray'] = !trayVisible;
    _writeMeta();
    notifyListeners();
  }

  /// The preview's frame, so a dragged tray photo can find the cell under the finger.
  final previewKey = GlobalKey();

  /// (scene, cell) under a tray photo being dragged.
  final dropTarget = ValueNotifier<(int, int)?>(null);

  /// The cut (insert position) on the timeline under a dragged tray photo.
  final timelineDrop = ValueNotifier<TrayLanding?>(null);

  /// Moving the subtitles by dragging them in the preview.
  bool captionEdit = false;

  void editCaption(bool on) {
    captionEdit = on;
    if (on) pause();
    notifyListeners();
  }

  /// Set by the timeline: zoom so the whole video fits.
  VoidCallback? fitTimeline;

  /// Set by the timeline: the cut under a screen position, or null when outside it.
  TrayLanding? Function(Offset global)? timelineCutAt;

  /// Where a tray photo dropped at [global] would go as a new scene: a cut on the
  /// timeline, or the first scene when dropped on the preview of an empty project.
  TrayLanding? dropCutAt(Offset global) {
    final cut = timelineCutAt?.call(global);
    if (cut != null) return cut;
    final box = previewKey.currentContext?.findRenderObject() as RenderBox?;
    if (project.scenes.isEmpty && box != null && box.hasSize && (Offset.zero & box.size).contains(box.globalToLocal(global))) return (scene: 0, after: false);
    return null;
  }

  /// The cell of the scene shown at the playhead under a screen position.
  (int, int)? cellAt(Offset global) {
    final box = previewKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(global);
    if (!(Offset.zero & box.size).contains(local)) return null;
    final i = project.sceneAt(playhead.value);
    if (i == null) return null;
    final scene = project.scenes[i];
    final k = sceneCellAt(scene, local.dx / box.size.width, local.dy / box.size.height);
    return k == null ? null : (i, k);
  }

  // ---- saving ----

  bool _musicSession = false;

  void _scheduleSave() {
    if (_musicSession) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), save);
  }

  Future<void> save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (project['subtitle'] is Json) _recentStyle = copyJson(project.subtitle);
    await engine.call('save', {'path': '${dir.path}/project.mvproj'});
    if (project['subtitle'] is Json && _savedStyle != jsonEncode(project.subtitle)) {
      final style = project.subtitle;
      try {
        await Native.saveSetting('last_subtitle', style);
        _savedStyle = jsonEncode(style);
      } on FileSystemException {
        // Project saving is independent from the optional preference.
      }
    }
    _meta['updated'] = DateTime.now().millisecondsSinceEpoch;
    _meta['scenes'] = project.scenes.length;
    _meta['duration_ms'] = total;
    _meta['thumb'] = project.scenes.isEmpty ? null : project.scenePicture(project.scenes.first);
    _meta['aspect'] = [project.width, project.height];
    _writeMeta();
  }

  bool get originalSize => _meta['original_size'] == true;

  Json? get musicPlan => _meta['music_plan'] as Json?;

  void nameMusicSession(String title) {
    if (_musicSession) _meta['name'] = title;
  }

  void _writeMeta() {
    final tmp = File('${dir.path}/meta.json.tmp');
    tmp.writeAsStringSync(jsonEncode(_meta));
    tmp.renameSync('${dir.path}/meta.json');
  }

  Future<void> rename(String name) async {
    _meta['name'] = name;
    await save();
    notifyListeners();
  }

  @override
  void dispose() {
    _audioGeneration++;
    _clock.reset(playhead.value);
    _ticker?.dispose();
    _saveTimer?.cancel();
    Native.playerRelease();
    playhead.dispose();
    dropTarget.dispose();
    timelineDrop.dispose();
    super.dispose();
  }
}
