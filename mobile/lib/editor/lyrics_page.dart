// Lyrics: import an SRT file, or paste the words and tap along with the music.

import 'package:flutter/material.dart';

import '../drag_select.dart';
import '../engine.dart';
import '../model.dart';
import '../pickers/subtitle_page.dart';
import '../platform.dart';
import '../theme.dart';
import 'controller.dart';
import 'timing.dart';
import 'srt_maker.dart';
import 'tools.dart' show SubtitleSheet;

class LyricsPage extends StatefulWidget {
  const LyricsPage({super.key, required this.c});
  final EditorController c;

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  EditorController get c => widget.c;

  // Lines chosen by long-press and drag (indices), to delete several at once.
  List<int> _chosen = [];
  List<int> _dragBase = [];
  bool _dragRemoving = false;
  final _list = ScrollController();
  static const _row = 56.0;

  int? _lineAt(Offset local) {
    final n = c.project.lyrics.length;
    if (n == 0) return null;
    return ((local.dy + _list.offset) / _row).floor().clamp(0, n - 1);
  }

  void _dragStart(int i) {
    _dragBase = List.of(_chosen);
    _dragRemoving = _chosen.contains(i);
    _dragTo(i, i);
  }

  void _dragTo(int anchor, int i) {
    final all = List.generate(c.project.lyrics.length, (k) => k);
    setState(() => _chosen = dragSelection(_dragBase, all, anchor, i, _dragRemoving));
  }

  Future<void> _deleteChosen() async {
    final drop = _chosen.toSet();
    final lyrics = [
      for (final (i, x) in c.project.lyrics.indexed)
        if (!drop.contains(i)) copyJson(x),
    ];
    setState(() => _chosen = []);
    await c.tryRun('set_lyrics', {'lyrics': lyrics});
  }

  @override
  void initState() {
    super.initState();
    _wasEditingCaption = c.captionEdit;
    c.addListener(_changed);
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    _list.dispose();
    super.dispose();
  }

  bool _wasEditingCaption = false;

  void _changed() {
    // [위치 옮기기] chosen here: moving the subtitles happens on the editor's preview.
    if (c.captionEdit && !_wasEditingCaption && mounted) {
      _wasEditingCaption = true;
      Navigator.pop(context);
      return;
    }
    _wasEditingCaption = c.captionEdit;
    setState(() {});
  }

  Future<void> _importSrt() async {
    final f = await pickSubtitle(context);
    if (f == null) return;
    try {
      final result = await c.run('import_srt', {'path': f.path}) as Json;
      if (!mounted) return;
      setState(() => _chosen = []);
      c.deselect();
      final n = result['lines'] as int;
      final joined = result['joined'] as int;
      final summary = '가사 $n줄${joined > 0 ? ' · 공백 $joined곳 연결' : ''}';
      final warning = result['warning'];
      if (warning != null) {
        toast(context, '$summary · $warning');
        return;
      }
      final placed = result['placed'] as int;
      final extra = result['extra'] as int;
      if (placed > 0) c.seek(c.project.lyrics.first['start_ms'] as int);
      final detail = extra > 0
          ? ' · 남은 $extra개 장면의 사진은 사진 줄로'
          : placed < n
          ? ' · 남은 ${n - placed}줄은 빈칸'
          : '';
      toast(context, placed == 0 ? '$summary · [사진 → SRT 번호 지정]으로 넣으세요' : '$summary · 장면 $placed개 배치$detail');
    } on EngineError catch (e) {
      if (mounted) toast(context, 'SRT를 읽지 못했습니다: ${e.message}');
    }
  }

  Future<void> _joinShortGaps() async {
    final result = await c.tryRun('join_short_gaps', {}, (e) {
      if (mounted) toast(context, e);
    }) as Json?;
    if (!mounted || result == null) return;
    final joined = result['joined'] as int;
    final filled = result['filled'] as int;
    if (joined > 0) c.deselect();
    toast(context, joined == 0 ? '1초 이하의 자막 공백이 없어요' : '자막 $joined곳 연결 · 사진 빈칸 $filled개 정리');
  }

  Future<void> _makeSrt() async {
    if (c.project.audio == null) {
      toast(context, '먼저 음악을 넣어 주세요');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SrtMakerPage(c: c)));
  }

  /// Writes the lyrics as an .srt into Download/srt, named after the song.
  Future<void> _saveSrt() async {
    final song = (c.project.audioMedia()?['name'] as String?)?.replaceFirst(RegExp(r'\.[^.]*$'), '');
    final name = await askText(context, 'SRT 파일 이름', song ?? c.name);
    if (name == null || name.trim().isEmpty) return;
    try {
      final text = (await c.engine.call('srt_text'))['result'] as String;
      final file = name.trim().toLowerCase().endsWith('.srt') ? name.trim() : '${name.trim()}.srt';
      final where = await Native.saveSubtitle(file, text);
      if (mounted) toast(context, '저장했습니다: $where');
    } catch (e) {
      if (mounted) toast(context, 'SRT를 저장하지 못했습니다: $e');
    }
  }

  Future<void> _sync() async {
    final count = c.project.scenes.where((s) => !isEmptyScene(s)).length;
    final placed = await c.tryRun('align_lyric_scenes', {}, (e) => toast(context, e)) as int?;
    if (placed == null || !mounted) return;
    c.deselect();
    toast(context, '가사에 $placed개 장면을 맞췄어요${count > placed ? ' · 남은 사진은 사진 줄로' : ''}');
  }

  Future<void> _edit(int i) async {
    final l = c.project.lyrics[i];
    final t = await askText(context, '가사 수정', l['text'] as String, true);
    if (t == null) return;
    final lyrics = [for (final x in c.project.lyrics) copyJson(x)];
    lyrics[i]['text'] = t;
    await c.tryRun('set_lyrics', {'lyrics': lyrics});
  }

  void _toggle(int i) => setState(() => _chosen = _chosen.contains(i) ? (_chosen.toList()..remove(i)) : [..._chosen, i]);

  Future<void> _delete(int i) async {
    final lyrics = [for (final x in c.project.lyrics) copyJson(x)]..removeAt(i);
    await c.tryRun('set_lyrics', {'lyrics': lyrics});
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = c.project.lyrics;
    return Scaffold(
      appBar: _chosen.isNotEmpty
          ? AppBar(
              leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _chosen = [])),
              title: Text('${_chosen.length}줄 선택'),
              actions: [
                TextButton(onPressed: () => setState(() => _chosen = List.generate(c.project.lyrics.length, (k) => k)), child: const Text('전체')),
                IconButton(tooltip: '삭제', icon: const Icon(Icons.delete_outline), onPressed: _deleteChosen),
              ],
            )
          : AppBar(
              title: const Text('가사'),
              actions: [
                if (lyrics.isNotEmpty) IconButton(tooltip: '전체 싱크', icon: const Icon(Icons.av_timer), onPressed: () => adjustSync(context, c)),
                if (lyrics.isNotEmpty) TextButton.icon(onPressed: _saveSrt, icon: const Icon(Icons.save_alt, size: 18), label: const Text('SRT로 저장')),
                IconButton(
                  tooltip: '자막 모양',
                  icon: const Icon(Icons.text_fields),
                  onPressed: () async {
                    await c.checkpoint();
                    if (!context.mounted) return;
                    showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => SubtitleSheet(c: c),
                    );
                  },
                ),
              ],
            ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(onPressed: _importSrt, icon: const Icon(Icons.file_open_outlined), label: const Text('SRT 불러오기')),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(onPressed: _makeSrt, icon: const Icon(Icons.content_cut), label: const Text('SRT 만들기')),
                ),
              ],
            ),
          ),
          if (lyrics.length > 1 && _chosen.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('1초 이하 · 앞 자막과 사진 연장', style: TextStyle(fontSize: 12, color: Colors.white70)),
                  ),
                  TextButton(onPressed: _joinShortGaps, child: const Text('짧은 공백 잇기')),
                ],
              ),
            ),
          Expanded(
            child: lyrics.isEmpty
                ? const Center(
                    child: Text(
                      'SRT 파일을 불러오거나\n[SRT 만들기]로 노래를 들으며 가사 시간을 맞추세요',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, height: 1.6),
                    ),
                  )
                : DragSelect(
                    scroll: _list,
                    indexAt: _lineAt,
                    onStart: _dragStart,
                    onRange: _dragTo,
                    child: ListView.builder(
                      controller: _list,
                      itemExtent: _row,
                      itemCount: lyrics.length,
                      itemBuilder: (context, i) {
                        final l = lyrics[i];
                        if (_chosen.isNotEmpty) {
                          final on = _chosen.contains(i);
                          return ListTile(
                            dense: true,
                            selected: on,
                            leading: Checkbox(value: on, onChanged: (_) => _toggle(i)),
                            title: Text(l['text'] as String, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(formatTime(l['start_ms'] as int, tenths: true)),
                            onTap: () => _toggle(i),
                          );
                        }
                        return Dismissible(
                          key: ValueKey('${l['start_ms']}-$i-${l['text']}'),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: Colors.red.shade900,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 20),
                            child: const Icon(Icons.delete),
                          ),
                          onDismissed: (_) => _delete(i),
                          child: ListTile(
                            dense: true,
                            leading: TextButton(
                              onPressed: () {
                                c.seek(l['start_ms'] as int);
                                c.select(Sel.lyric, lyric: i);
                                Navigator.pop(context);
                              },
                              child: Text(formatTime(l['start_ms'] as int, tenths: true)),
                            ),
                            title: Text(l['text'] as String, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () => _edit(i),
                          ),
                        );
                      },
                    ),
                  ),
          ),
          if (lyrics.isNotEmpty && c.project.scenes.any((s) => !isEmptyScene(s)))
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton.icon(onPressed: _sync, icon: const Icon(Icons.auto_fix_high), label: const Text('첫 사진부터 SRT에 다시 맞추기')),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
