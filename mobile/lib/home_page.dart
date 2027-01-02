// Start screen: new project (pick a frame shape) and the saved projects.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'drag_select.dart';
import 'editor/controller.dart';
import 'editor/direction_link.dart';
import 'editor/editor_page.dart';
import 'editor/music_direction.dart';
import 'editor/tool_layout_page.dart';
import 'engine.dart';
import 'model.dart';
import 'pickers/subtitle_page.dart';
import 'platform.dart';
import 'project_shelf.dart';
import 'theme.dart';
import 'update_button.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.engine, this.projectsRoot});
  final Directory? projectsRoot;
  final Engine engine;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _Saved {
  _Saved(this.dir, this.meta);
  final Directory dir;
  final Json meta;
  String get name => (meta['name'] as String?) ?? '새 프로젝트';
  bool get music => meta['music_plan'] is Json;
  int get updated => (meta['updated'] as int?) ?? 0;
}

class _HomePageState extends State<HomePage> {
  List<_Saved> _active = [];
  List<_Saved> _archive = [];
  bool _archived = false;
  bool _opening = false;
  List<_Saved> get _projects => _archived ? _archive : _active;
  List<_Saved> _directions = [];
  final Stopwatch _exitWindow = Stopwatch();
  static const _exitDelay = Duration(seconds: 2);

  void _handleBack(bool didPop, Object? result) {
    if (didPop || !mounted) return;
    if (_chosen.isNotEmpty) {
      setState(() => _chosen = {});
      _exitWindow.stop();
      _exitWindow.reset();
      return;
    }
    if (_archived) {
      _showArchive(false);
      return;
    }
    if (_exitWindow.isRunning && _exitWindow.elapsed < _exitDelay) {
      _exitWindow.stop();
      _exitWindow.reset();
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      SystemNavigator.pop();
      return;
    }
    _exitWindow.reset();
    _exitWindow.start();
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('뒤로가기를 한 번 더 누르면 종료됩니다.'), duration: _exitDelay));
  }

  void _showArchive(bool value) {
    _exitWindow
      ..stop()
      ..reset();
    setState(() {
      _archived = value;
      _chosen = {};
    });
  }

  void _move(Iterable<String> paths) {
    final batch = paths.toSet();
    try {
      ProjectShelf(_root!).move(batch, archive: !_archived);
      setState(() {
        _chosen = {};
        _readProjects(_root!);
      });
      toast(context, _archived ? '${batch.length}개를 내 프로젝트로 복원했어요.' : '${batch.length}개를 보관했어요.');
    } on FileSystemException {
      toast(context, '목록을 저장하지 못했어요. 저장 공간을 확인해 주세요.');
    } catch (_) {
      toast(context, '보관함 목록을 확인하지 못했어요.');
    }
  }

  Future<void> _copy(_Saved p, {required bool edit}) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final copy = await ProjectShelf(_root!).duplicate(p.dir, p.meta);
      if (!mounted) return;
      if (edit) _showArchive(false);
      await _load();
      if (edit && mounted) await _open(copy);
    } catch (_) {
      if (mounted) toast(context, '복사본을 준비하지 못했어요. 원본은 그대로 있어요.');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  final _scroll = ScrollController();
  final _viewport = GlobalKey();
  final _rows = <String, GlobalKey>{};
  List<_Saved> _before = [];
  List<String> _base = [];
  bool _sorting = false;
  String? _held;

  int? _indexAt(Offset point) {
    final box = _viewport.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || _projects.isEmpty) return null;
    final y = box.localToGlobal(point).dy;
    for (var i = 0; i < _projects.length; i++) {
      final row = _rows[_projects[i].dir.path]?.currentContext?.findRenderObject() as RenderBox?;
      if (row == null || !row.attached || !row.hasSize) continue;
      final top = row.localToGlobal(Offset.zero).dy;
      if (y >= top && y < top + row.size.height) return i;
    }
    return null;
  }

  void _beginDrag(int index) {
    _before = [..._projects];
    _base = _chosen.toList();
    _sorting = !_archived && _chosen.isEmpty;
    _held = _before[index].dir.path;
    _drag(index, index);
  }

  void _drag(int anchor, int current) {
    if (_held == null || _before.length != _projects.length) return;
    setState(() {
      if (_sorting) {
        final next = [..._before];
        final item = next.removeAt(anchor);
        next.insert(current, item);
        _active = next;
      } else {
        final paths = [for (final p in _before) p.dir.path];
        _chosen = dragSelection(_base, paths, anchor, current, _base.contains(_held)).toSet();
      }
    });
  }

  void _finishDrag(bool cancelled) {
    if (_held == null) return;
    setState(() {
      if (cancelled) {
        _chosen = _base.toSet();
        if (_sorting) _active = _before;
      } else if (_sorting) {
        final oldIndex = _before.indexWhere((p) => p.dir.path == _held);
        if (_active[oldIndex].dir.path == _held) {
          _chosen = {_held!};
        } else {
          try {
            ProjectShelf(_root!).saveOrder(_active.map((p) => p.dir.path));
          } on FileSystemException {
            _active = _before;
            toast(context, '순서를 저장하지 못했어요.');
          }
        }
      }
      _held = null;
      _before = [];
      _sorting = false;
    });
  }

  /// Multi-selection is always scoped to the current list.
  Set<String> _chosen = {};

  void _toggle(_Saved p) => setState(() => _chosen = _chosen.contains(p.dir.path) ? (_chosen.toSet()..remove(p.dir.path)) : {..._chosen, p.dir.path});

  Future<void> _deleteChosen() async {
    final ok = await confirm(context, '프로젝트 ${_chosen.length}개를 삭제할까요?', '삭제');
    if (!ok || !mounted) return;
    _removeSelected();
  }

  void _removeSelected() {
    try {
      for (final p in _projects.where((p) => _chosen.contains(p.dir.path))) {
        p.dir.deleteSync(recursive: true);
      }
      if (_archived) ProjectShelf(_root!).move(_chosen, archive: false);
    } on FileSystemException {
      toast(context, '일부 프로젝트를 삭제하지 못했어요.');
    }
    setState(() => _chosen = {});
    _load();
  }

  Directory? _root;

  @override
  void initState() {
    super.initState();
    _arrivals = Native.framesReady.listen((_) => _receive());
    unawaited(_start());
  }

  bool _startedProject = false;

  Future<void> _start() async {
    await _load();
    if (!mounted) return;
    await _receive();
    if (!mounted || !Native.android) return;
    await checkAtLaunch(
      context,
      canPrompt: () => !_startedProject && !_importing && _chosen.isEmpty && !_exitWindow.isRunning,
    );
  }

  late final StreamSubscription<void> _arrivals;
  MaterialPageRoute<void>? _musicRoute;
  bool _importing = false;
  bool _again = false;
  @override
  void dispose() {
    _scroll.dispose();
    _arrivals.cancel();
    super.dispose();
  }

  Future<List<Json>?> _pickBoardSrt(int slots) async {
    while (true) {
      if (!mounted) return null;
      final file = await pickSubtitle(context);
      if (file == null || !mounted) return null;
      try {
        final data = await widget.engine.call('read_srt', {'path': file.path});
        return storyboardCues(data['lyrics'] as List, slots);
      } on Object catch (error) {
        if (!mounted) return null;
        final retry = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('SRT 확인'),
            content: Text(error is FormatException ? error.message : error.toString()),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('취소')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('다시 선택')),
            ],
          ),
        );
        if (retry != true) return null;
      }
    }
  }

  Future<void> _receive() async {
    if (_root == null || !mounted) return;
    if (_importing) {
      _again = true;
      return;
    }
    _importing = true;
    var showing = false;
    final progress = Native.importProgress.listen((pair) {
      if (!mounted || showing) return;
      showing = true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(minutes: 5),
          content: StreamBuilder<(int, int)>(
            stream: Native.importProgress,
            initialData: pair,
            builder: (_, s) => Text('Pocket 그림 가져오는 중 · ${s.data!.$1}/${s.data!.$2}'),
          ),
        ),
      );
    });
    try {
      final pending = await Native.pendingFrames();
      if (pending == null || !mounted) return;
      _startedProject = true;
      final id = pending['id'] as String? ?? '';
      List<Json>? cues;
      (String, int, int)? aspect;
      if (id.startsWith('board-')) {
        final bytes = pending['timeline'];
        if (bytes is! Uint8List || bytes.length > 320 * 1024) throw const FormatException('스토리보드 자막을 확인하세요.');
        final raw = jsonDecode(utf8.decode(bytes));
        if (raw is! List || raw.isEmpty || raw.length > 200) throw const FormatException('스토리보드 컷 수를 확인하세요.');
        if (raw.contains(null)) {
          cues = await _pickBoardSrt(raw.length);
          if (cues == null || !mounted) {
            await Native.cancelFrames(id);
            return;
          }
        } else {
          cues = storyboardCues(raw, raw.length);
        }
        // Linked returns use the existing music project's canvas. For an
        // independent board, ask before copying any images into app storage.
        aspect = await _pickAspect();
        if (aspect == null || !mounted) {
          await Native.cancelFrames(id);
          return;
        }
      }
      final data = await Native.takeFrames(id);
      if (data == null || !mounted) return;
      final transfer = data.cast<String, dynamic>();
      final (dir, _) = cues == null
          ? await importDirection(_root!, transfer)
          : await importStoryboard(_root!, transfer, cues, aspect: aspect!, subtitle: await EditorController.lastSubtitle());
      if (!mounted) return;
      final route = _musicRoute;
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
        await route.completed;
      }
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      if (showing) ScaffoldMessenger.of(context).removeCurrentSnackBar();
      final ready = ModalRoute.of(context)?.isCurrent == true;
      if (ready) unawaited(_open(dir));
    } catch (e) {
      if (mounted) {
        if (showing) ScaffoldMessenger.of(context).removeCurrentSnackBar();
        toast(
          context,
          e is PlatformException
              ? (e.message ?? '그림 가져오기 실패')
              : e is FormatException
              ? e.message
              : '원본 연출 프로젝트와 저장 공간을 확인해 주세요.',
        );
      }
    } finally {
      await progress.cancel();
      _importing = false;
      if (_again && mounted) {
        _again = false;
        _receive();
      }
    }
  }

  Future<void> _load() async {
    final root = widget.projectsRoot ?? Directory('${await Native.filesDir()}/projects');
    root.createSync(recursive: true);
    if (mounted) setState(() => _readProjects(root));
  }

  void _readProjects(Directory root) {
    _held = null;
    _sorting = false;
    final list = <_Saved>[];
    for (final d in root.listSync().whereType<Directory>()) {
      final meta = File('${d.path}/meta.json');
      if (!File('${d.path}/project.mvproj').existsSync()) continue;
      try {
        list.add(_Saved(d, meta.existsSync() ? jsonDecode(meta.readAsStringSync()) as Json : {}));
      } catch (_) {
        list.add(_Saved(d, {}));
      }
    }
    list.sort((a, b) => b.updated.compareTo(a.updated));
    final paths = list.map((p) => p.dir.path).toSet();
    _rows.removeWhere((path, _) => !paths.contains(path));
    _root = root;
    Set<String> archived;
    try {
      archived = ProjectShelf(root).read();
    } catch (_) {
      // Keep projects accessible even if the archive index is damaged.
      archived = {};
    }
    _active = list.where((p) => !p.music && !archived.contains(p.dir.path)).toList();
    _archive = list.where((p) => !p.music && archived.contains(p.dir.path)).toList();
    _directions = list.where((p) => p.music).toList();
    try {
      final rank = ProjectShelf(root).ranks();
      if (rank.isNotEmpty) {
        _active.sort((a, b) {
          final order = (rank[a.dir.path] ?? -1).compareTo(rank[b.dir.path] ?? -1);
          return order == 0 ? b.updated.compareTo(a.updated) : order;
        });
      }
    } catch (_) {
      // A damaged order file must not prevent opening projects.
    }
    _chosen = _chosen.intersection(_projects.map((p) => p.dir.path).toSet());
  }

  Future<void> _editTools() async {
    _exitWindow.stop();
    _exitWindow.reset();
    final saved = (await Native.settings())['tool_layouts'];
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ToolLayoutPage(initial: saved is Json ? saved : {}, save: (layouts) => Native.saveSetting('tool_layouts', layouts)),
      ),
    );
  }

  Future<void> _history() async {
    final entry = await showModalBottomSheet<_Saved>(
      context: context,
      useSafeArea: true,
      builder: (context) => Column(
        children: [
          const ListTile(title: Text('음악 연출 기록'), subtitle: Text('전송하거나 직접 저장한 연출과 이전 버전의 작업입니다.')),
          Expanded(
            child: ListView.builder(
              itemCount: _directions.length,
              itemBuilder: (context, i) {
                final p = _directions[i];
                final date = DateTime.fromMillisecondsSinceEpoch(p.updated).toString().split('.').first;
                final count = p.meta['frames'];
                return ListTile(
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(count == null ? date : '$date · $count장'),
                  onTap: () => Navigator.pop(context, p),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '연출 기록 삭제',
                    onPressed: () async {
                      if (!await confirm(context, '이 연출을 삭제하면 연결된 Pocket 그림을 원래 시간에 불러올 수 없어요. 삭제할까요?', '삭제') || !context.mounted) return;
                      try {
                        await p.dir.delete(recursive: true);
                        if (context.mounted) Navigator.pop(context);
                        await _load();
                      } on FileSystemException {
                        if (context.mounted) toast(context, '삭제하지 못했어요.');
                      }
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
    if (mounted && entry != null) await _music(entry.dir);
  }

  bool _openingMusic = false;

  Future<void> _music([Directory? existing]) async {
    if (_root == null || _openingMusic) return;
    _startedProject = true;
    _openingMusic = true;
    _exitWindow.stop();
    _exitWindow.reset();
    final dir = existing ?? Directory('${_root!.path}/${DateTime.now().millisecondsSinceEpoch}');
    try {
      if (existing == null) {
        final aspect = await _pickAspect();
        if (aspect == null || !mounted) return;
        dir.createSync();
        await widget.engine.call('new', {'width': aspect.$2, 'height': aspect.$3});
      }
      final c = await EditorController.open(widget.engine, dir, musicSession: true);
      try {
        if (!mounted) return;
        final route = MaterialPageRoute<void>(builder: (_) => MusicDirectionPage(c: c));
        _musicRoute = route;
        await Navigator.of(context).push(route);
        await route.completed;
      } finally {
        _musicRoute = null;
        c.dispose();
      }
      await _load();
    } catch (e) {
      if (mounted) toast(context, '음악 연출을 열지 못했어요 · $e');
    } finally {
      if (existing == null && dir.existsSync() && dir.listSync().isEmpty) dir.deleteSync();
      _openingMusic = false;
    }
  }

  Future<void> _open(Directory dir) async {
    _startedProject = true;
    await Native.saveSetting('last_project', dir.path);
    final c = await EditorController.open(widget.engine, dir);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditorPage(controller: c)));
    c.dispose();
    _load();
  }

  Future<(String, int, int)?> _pickAspect() {
    return showModalBottomSheet<(String, int, int)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('화면 비율', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              ),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final a in aspects)
                    InkWell(
                      onTap: () => Navigator.pop(context, a),
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 76,
                        child: Column(
                          children: [
                            SizedBox(
                              height: 64,
                              child: Center(
                                child: AspectRatio(
                                  aspectRatio: a.$2 / a.$3,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      border: Border.all(color: Colors.white70, width: 2),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(a.$1),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text('${a.$2}×${a.$3}', style: const TextStyle(fontSize: 11)),
                            ),
                            Text(
                              a.$2 > a.$3
                                  ? '유튜브'
                                  : a.$2 == a.$3
                                  ? '인스타 피드'
                                  : a.$2 * 16 == a.$3 * 9
                                  ? '쇼츠·릴스'
                                  : '세로',
                              style: const TextStyle(fontSize: 11, color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _create() async {
    _startedProject = true;
    final aspect = await _pickAspect();
    if (aspect == null || !mounted || _root == null) return;
    final dir = Directory('${_root!.path}/${DateTime.now().millisecondsSinceEpoch}')..createSync(recursive: true);
    await widget.engine.call('new', {'width': aspect.$2, 'height': aspect.$3});
    final c = await EditorController.open(widget.engine, dir);
    await c.save();
    await Native.saveSetting('last_project', dir.path);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditorPage(controller: c)));
    c.dispose();
    _load();
  }

  Future<void> _menu(_Saved p) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (p.music)
              ListTile(leading: const Icon(Icons.movie_outlined), title: const Text('일반 편집기에서 열기'), onTap: () => Navigator.pop(context, 'edit')),
            ListTile(leading: const Icon(Icons.edit), title: const Text('이름 바꾸기'), onTap: () => Navigator.pop(context, 'rename')),
            ListTile(
              leading: Icon(_archived ? Icons.unarchive_outlined : Icons.archive_outlined),
              title: Text(_archived ? '내 프로젝트로 복원' : '보관함에 넣기'),
              onTap: () => Navigator.pop(context, 'move'),
            ),
            if (!_archived) ListTile(leading: const Icon(Icons.copy), title: const Text('복제'), onTap: () => Navigator.pop(context, 'copy')),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
              title: const Text('삭제'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'edit':
        return _open(p.dir);
      case 'rename':
        final name = await askText(context, '프로젝트 이름', p.name);
        if (name != null && name.trim().isNotEmpty) {
          p.meta['name'] = name.trim();
          File('${p.dir.path}/meta.json').writeAsStringSync(jsonEncode(p.meta));
        }
      case 'move':
        _move([p.dir.path]);
        return;
      case 'copy':
        return _copy(p, edit: false);
      case 'delete':
        final ok = await confirm(context, '"${p.name}"을(를) 삭제할까요?', '삭제');
        if (!ok || !mounted) return;
        _chosen = {p.dir.path};
        _removeSelected();
        return;
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: _handleBack,
      child: Scaffold(
        appBar: _chosen.isEmpty
            ? _archived
                ? AppBar(
                    leading: BackButton(onPressed: () => _showArchive(false)),
                    title: const Text('보관함'),
                  )
                : AppBar(
                    actions: [
                      if (_directions.isNotEmpty) IconButton(tooltip: '음악 연출 기록', icon: const Icon(Icons.history), onPressed: _history),
                      TextButton.icon(onPressed: _editTools, icon: const Icon(Icons.tune, size: 19), label: const Text('도구 편집')),
                    ],
                    title: const Text('MV Tool', style: TextStyle(fontWeight: FontWeight.w700)),
                  )
            : AppBar(
                leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _chosen = {})),
                titleSpacing: 0,
                title: FittedBox(fit: BoxFit.scaleDown, child: Text('${_chosen.length}개 선택')),
                actions: [
                  TextButton(onPressed: () => setState(() => _chosen = {for (final p in _projects) p.dir.path}), child: const Text('전체')),
                  TextButton.icon(
                    icon: Icon(_archived ? Icons.unarchive_outlined : Icons.archive_outlined, size: 19),
                    label: Text(_archived ? '복원' : '보관'),
                    onPressed: () => _move(_chosen),
                  ),
                  IconButton(tooltip: '삭제', icon: const Icon(Icons.delete_outline), onPressed: _deleteChosen),
                ],
              ),
        body: AbsorbPointer(
          absorbing: _opening,
          child: DragSelect(
            key: _viewport,
            indexAt: _indexAt,
            onStart: _beginDrag,
            onRange: _drag,
            onFinish: _finishDrag,
            scroll: _scroll,
            child: CustomScrollView(
              key: ValueKey(_archived),
              controller: _scroll,
              slivers: [
                if (!_archived) SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, 8, 16, Native.android ? 8 : 20),
                    child: Row(
                      children: [
                        for (final music in [false, true]) ...[
                          if (music) const SizedBox(width: 10),
                          Expanded(
                            child: Material(
                              color: music ? audioColor : accent,
                              borderRadius: BorderRadius.circular(14),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: _root == null || _chosen.isNotEmpty
                                    ? null
                                    : music
                                    ? () => _music()
                                    : _create,
                                child: SizedBox(
                                  height: 96,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(music ? Icons.graphic_eq : Icons.add_circle_outline, size: 28, color: Colors.white),
                                      const SizedBox(height: 6),
                                      Text(
                                        music ? '음악 연출' : '새 프로젝트',
                                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Colors.white),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (!_archived && Native.android) const SliverToBoxAdapter(child: LinkedUpdates()),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SizedBox(
                      height: 44,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _archived ? '누르면 원본을 남기고 복사본을 열어요.' : '내 프로젝트',
                              style: const TextStyle(fontSize: 14, color: Colors.white70),
                            ),
                          ),
                          if (!_archived)
                            TextButton.icon(
                              onPressed: _chosen.isEmpty ? () => _showArchive(true) : null,
                              icon: const Icon(Icons.inventory_2_outlined, size: 18),
                              label: Text('보관함 ${_archive.length}'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_projects.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        _archived ? '보관한 프로젝트가 없어요.' : '사진을 고르고 음악을 넣으면\n자동으로 뮤직비디오가 됩니다',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white54, height: 1.6),
                      ),
                    ),
                  ),
                SliverList.builder(
                  findChildIndexCallback: (key) {
                    final index = _projects.indexWhere((p) => _rows[p.dir.path] == key);
                    return index < 0 ? null : index;
                  },
                  itemCount: _projects.length,
                  itemBuilder: (context, i) {
                    final p = _projects[i];
                    final thumb = p.meta['thumb'] as String?;
                    final ms = (p.meta['duration_ms'] as int?) ?? 0;
                    final when = DateTime.fromMillisecondsSinceEpoch(p.updated);
                    return ListTile(
                      key: _rows.putIfAbsent(p.dir.path, () => GlobalKey()),
                      selectedTileColor: const Color(0x287C5CFF),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 56,
                          height: 56,
                          child: thumb != null && File(thumb).existsSync()
                              ? Image.file(File(thumb), fit: BoxFit.cover, cacheWidth: 168)
                              : Container(
                                  color: panel,
                                  child: Icon(p.music ? Icons.graphic_eq : Icons.movie_outlined, color: p.music ? Colors.tealAccent : Colors.white38),
                                ),
                        ),
                      ),
                      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${p.music ? '음악 연출 · ' : ''}${formatTime(ms)} · ${when.month}월 ${when.day}일 ${when.hour}:${when.minute.toString().padLeft(2, '0')}',
                        style: const TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                      selected: _chosen.contains(p.dir.path) || (_sorting && p.dir.path == _held),
                      trailing: _chosen.isEmpty
                          ? IconButton(icon: const Icon(Icons.more_vert), onPressed: () => _menu(p))
                          : Checkbox(value: _chosen.contains(p.dir.path), onChanged: (_) => _toggle(p)),
                      onTap: () {
                        if (_chosen.isNotEmpty) {
                          _toggle(p);
                        } else if (_archived) {
                          _copy(p, edit: true);
                        } else {
                          _open(p.dir);
                        }
                      },
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
