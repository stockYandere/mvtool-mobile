import 'dart:convert';

import 'direction_link.dart';
import 'character_positions.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../model.dart';
import '../pickers/music_page.dart';
import '../pickers/subtitle_page.dart';
import '../platform.dart';
import '../theme.dart';
import 'controller.dart';
import 'music_plan.dart';

String _clock(int ms) => '${formatTime(ms)}.${(ms % 1000).toString().padLeft(3, "0")}';

class MusicDirectionPage extends StatefulWidget {
  const MusicDirectionPage({super.key, required this.c});
  final EditorController c;
  @override
  State<MusicDirectionPage> createState() => _MusicDirectionPageState();
}

class _MusicDirectionPageState extends State<MusicDirectionPage> with TickerProviderStateMixin, WidgetsBindingObserver {
  EditorController get c => widget.c;
  late final plan = MusicPlan(c.musicPlan);
  final scroll = ScrollController();
  late List<MusicSpan> spans;
  int current = 0;
  int step = 0;
  bool busy = false;
  bool marking = false;
  bool resume = false;
  late final _session = DirectionSession(c.dir);
  String? _result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    c.playhead.addListener(_tick);
    c.addListener(_changed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && c.playing) c.pause();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_changed);
    c.playhead.removeListener(_tick);
    if (c.playing) c.pause();
    scroll.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  void _refresh() {
    spans = musicSpans(c.project.lyrics, c.total);
    current = 0;
    step = 0;
  }

  int _index(int t) {
    if (spans.isEmpty) return 0;
    if (current < spans.length && t >= spans[current].start && t < spans[current].end) return current;
    return spans.lastIndexWhere((s) => t >= s.start).clamp(0, spans.length - 1);
  }

  void _tick({bool force = false}) {
    if (spans.isEmpty) return;
    final t = c.playhead.value;
    final i = _index(t);
    final s = spans[i];
    final k = plan.marks.where((m) => m > s.start && m <= t && m < s.end).length;
    if (current != i || force) {
      if (scroll.hasClients) {
        final pos = scroll.position;
        scroll.jumpTo((i * 56.0 - (pos.viewportDimension - 56) / 2).clamp(0.0, pos.maxScrollExtent));
      }
    }
    if (force || current != i || step != k) {
      setState(() {
        current = i;
        step = k;
      });
    }
  }

  void _edited() {
    _result = null;
    _tick(force: true);
    if (spans.isEmpty) setState(() {});
  }

  Future<void> _positions(int time) async {
    c.pause();
    final frames = positionFrames(c.project, plan);
    if (frames.isEmpty) return;
    await showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (_) => CharacterPositionEditor(
        frames: frames,
        initialTime: time,
        plan: plan,
        onSeek: c.seek,
        onSave: () {
          _edited();
          return true;
        },
      ),
    );
  }

  Future<void> _send(bool save) async {
    c.pause();
    setState(() => busy = true);
    try {
      final data = await _session.publish(c.project, plan, c.name);
      final count = (data['groups'] as List).fold<int>(0, (n, g) => n + (g['frames'] as List).length);
      final path = await Native.direction(jsonEncode(data), save: save, name: directionName(c.name, count));
      if (!mounted) return;
      _result = save ? '저장 완료 · $path' : '스토리보드로 전송 · $count장';
    } catch (e) {
      final message = e is PlatformException ? e.message ?? e.code : e.toString();
      _result = '${save ? "저장" : "전송"} 실패 · $message';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _import(bool music) async {
    c.pause();
    if (c.project.scenes.any((s) => !isEmptyScene(s))) {
      toast(context, '사진이 있는 프로젝트는 일반 편집기에서 음악과 자막을 변경해 주세요.');
      return;
    }
    try {
      final picked = await (music ? pickMusic(context) : pickSubtitle(context));
      if (!mounted || picked == null) return;
      if (plan.marks.isNotEmpty && (music ? c.project.audio != null : c.project.lyrics.isNotEmpty)) {
        if (!await confirm(context, '기존 체크 시각은 유지됩니다. ${music ? "음악" : "자막"}을 교체할까요?', '교체') || !mounted) return;
      }
      setState(() => busy = true);
      await c.run(music ? 'set_audio' : 'import_srt', {'path': picked.path, if (music) 'name': picked.name});
      if (!mounted) return;
      _refresh();
      c.seek(0);
      _edited();
      if (c.name == '새 프로젝트' || (music && c.name.startsWith('음악 연출 · '))) {
        c.nameMusicSession('음악 연출 · ${picked.name}');
      }
      if (mounted) _tick(force: true);
    } catch (e) {
      if (mounted) toast(context, '불러오기 실패 · $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // Read the music clock on contact. Only commit if Flutter recognizes a tap.
  Future<int>? contact;
  Future<int> _captureTime() async {
    final t = c.playhead.value;
    final source = c.project.audioSourceAt(t);
    if (c.playing && source != null) {
      try {
        final actual = await Native.playerPosition();
        if (actual >= 0 && (actual - source.$2).abs() < 500) return t + actual - source.$2;
      } on PlatformException {
        // Use the captured playhead instead.
      }
    }
    return t;
  }

  Future<void> _mark() async {
    if (marking || spans.isEmpty) return;
    marking = true;
    try {
      final captured = contact ?? _captureTime();
      contact = null;
      final t = await captured;
      if (!mounted || busy) return;
      if (!plan.mark(spans[_index(t)], t)) {
        toast(context, '구간 시작은 첫 그림으로 자동 지정돼요. 구간 안에서 체크해 주세요.');
        return;
      }
      HapticFeedback.selectionClick();
      _edited();
    } finally {
      marking = false;
    }
  }

  Future<void> _edit(MusicSpan span) async {
    c.pause();
    c.seek(span.start);
    final times = plan.times(span);
    final count = times.length;
    final layout = plan.layout(span, count);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${span.label}   ${span.lyric}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              const SizedBox(height: 10),
              Text(
                count > 6
                    ? '$count장 순차 교체 · 분할은 6장까지 가능해요.'
                    : '$count장 · 분할은 체크한 순서대로 등장해요.',
              ),
              if (count >= 2 && count <= 6)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final entry in musicLayouts.entries)
                        if (entry.key != 'grid' || count == 4 || count == 6)
                          InkWell(
                            onTap: () {
                              plan.layouts['${span.start}'] = entry.key;
                              _edited();
                              Navigator.pop(sheet);
                              c.play(this);
                            },
                            child: Container(
                              width: 94,
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                border: Border.all(color: layout == entry.key ? Colors.tealAccent : Colors.white24),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                children: [
                                  SizedBox(
                                    height: 60,
                                    child: Center(
                                      child: AspectRatio(
                                        aspectRatio: c.project.width / c.project.height,
                                        child: CustomPaint(painter: _Panels(entry.key, count, count - 1, true)),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(entry.value, style: const TextStyle(fontSize: 12)),
                                ],
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              const Text('시간을 누르면 이동 · ×로 체크 삭제', style: TextStyle(color: Colors.white60, fontSize: 12)),
              Wrap(
                spacing: 6,
                children: [
                  for (final t in times)
                    InputChip(
                      label: Text(_clock(t)),
                      onPressed: () {
                        Navigator.pop(sheet);
                        c.seek(t);
                      },
                      onDeleted: t == span.start
                          ? null
                          : () {
                              plan.removeMark(t);
                              _edited();
                              Navigator.pop(sheet);
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final span = spans.isEmpty ? null : spans[current];
    final times = span == null ? [0] : plan.times(span);
    final count = times.length;
    final active = step.clamp(0, count - 1);
    final locations = [for (final time in times) plan.positionsAt(time)];
    final layout = span == null ? 'cut' : plan.layout(span, count);
    final total = c.total;
    final audio = c.project.audioMedia();
    return PopScope(
      canPop: !busy,
      onPopInvokedWithResult: (popped, _) {
        if (popped) c.pause();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: const FittedBox(
            child: Text('음악 연출', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          actions: [
            if (span != null)
              PopupMenuButton<bool>(
                tooltip: '스토리보드로 보내기',
                icon: const Icon(Icons.ios_share),
                enabled: !busy,
                onSelected: _send,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: false, child: Text('MV Storyboard로 보내기')),
                  PopupMenuItem(value: true, child: Text('연출 JSON 저장')),
                ],
              ),
            TextButton.icon(
              onPressed: busy ? null : () => _import(true),
              icon: const Icon(Icons.music_note, size: 18),
              label: Text(audio == null ? '음악' : '음악 변경'),
            ),
            TextButton.icon(
              onPressed: busy ? null : () => _import(false),
              icon: const Icon(Icons.lyrics_outlined, size: 18),
              label: Text(c.project.lyrics.isEmpty ? 'SRT' : 'SRT ${c.project.lyrics.length}'),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: busy
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    if (_result != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                        child: Text(
                          _result!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: _result!.contains('실패') ? Colors.orangeAccent : Colors.tealAccent),
                        ),
                      ),
                    if (span == null)
                      const Expanded(
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.graphic_eq, size: 56, color: Colors.tealAccent),
                              SizedBox(height: 16),
                              Text('음악과 SRT를 불러오세요', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
                              SizedBox(height: 10),
                              Text(
                                '가사를 누르면 해당 시간으로 이동해요.\n체크 후 오른쪽 장수를 눌러 구도를 정하세요.',
                                textAlign: TextAlign.center,
                                style: TextStyle(height: 1.6, color: Colors.white60),
                              ),
                            ],
                          ),
                        ),
                      )
                    else ...[
                      Expanded(
                        flex: 5,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: c.project.width / c.project.height,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: CustomPaint(
                                  painter: _Panels(layout, count, active, false, locations),
                                  child: Align(
                                    alignment: const Alignment(0, 0.82),
                                    child: FractionallySizedBox(
                                      widthFactor: .94,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          span.lyric,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 19,
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                            shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                audio?['name'] as String? ?? '음악 미선택',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: Colors.white60),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () => _positions(c.playhead.value),
                              style: TextButton.styleFrom(foregroundColor: Colors.tealAccent, minimumSize: const Size(0, 36)),
                              icon: const Icon(Icons.person_pin_circle_outlined, size: 18),
                              label: Text(locations[active].isEmpty ? '캐릭터 위치' : '위치 ${locations[active].length}명'),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '체크 ${plan.marks.length}',
                              style: const TextStyle(color: Colors.tealAccent, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: c.playhead,
                        builder: (_, t, _) => Row(
                          children: [
                            const SizedBox(width: 14),
                            Text(_clock(t), style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),
                            Expanded(
                              child: Slider(
                                value: t.toDouble().clamp(0, total.toDouble()),
                                max: total.toDouble(),
                                onChangeStart: (_) {
                                  resume = c.playing;
                                  c.pause();
                                },
                                onChanged: (v) => c.seek(v.round()),
                                onChangeEnd: (_) {
                                  if (resume) c.play(this);
                                },
                              ),
                            ),
                            Text(formatTime(total), style: const TextStyle(fontSize: 12, color: Colors.white60)),
                            const SizedBox(width: 14),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 6,
                        child: ListView.builder(
                          controller: scroll,
                          itemExtent: 56,
                          itemCount: spans.length,
                          itemBuilder: (_, i) {
                            final s = spans[i];
                            final n = plan.times(s).length;
                            return Material(
                              color: i == current ? audioColor : Colors.transparent,
                              child: InkWell(
                                onTap: () => c.seek(s.start),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 52,
                                      child: Text(
                                        s.label,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(color: Colors.white70),
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(s.lyric.isEmpty ? '무가사' : s.lyric, maxLines: 1, overflow: TextOverflow.ellipsis),
                                          Text('${_clock(s.start)}   ·   체크 ${n - 1}', style: const TextStyle(fontSize: 11, color: Colors.white60)),
                                        ],
                                      ),
                                    ),
                                    if (n == 1)
                                      const Text('1장', style: TextStyle(color: Colors.white54, fontSize: 12))
                                    else
                                      TextButton(
                                        onPressed: () => _edit(s),
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.tealAccent,
                                          padding: const EdgeInsets.symmetric(horizontal: 6),
                                        ),
                                        child: Text('$n장 ${musicLayouts[plan.layout(s, n)]}', style: const TextStyle(fontSize: 12)),
                                      ),
                                    IconButton(
                                      tooltip: '${s.label} 캐릭터 위치',
                                      onPressed: () {
                                        final time = i == current ? c.playhead.value : s.start;
                                        c.pause();
                                        c.seek(time);
                                        _positions(time);
                                      },
                                      icon: Icon(
                                        Icons.person_pin_circle_outlined,
                                        size: 21,
                                        color: plan.times(s).any((t) => plan.positionsAt(t).isNotEmpty) ? Colors.tealAccent : Colors.white54,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 68,
                            child: IconButton(
                              tooltip: '마지막 체크 취소',
                              onPressed: plan.marks.isEmpty
                                  ? null
                                  : () {
                                      plan.removeMark(plan.marks.last);
                                      _edited();
                                    },
                              icon: const Icon(Icons.undo),
                            ),
                          ),
                          Expanded(
                            child: Listener(
                              onPointerDown: span == null ? null : (_) => contact = _captureTime(),
                              onPointerCancel: (_) => contact = null,
                              onPointerUp: (_) {
                                final captured = contact;
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  if (identical(contact, captured)) contact = null;
                                });
                              },
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF42E1BA),
                                  foregroundColor: Colors.black,
                                  minimumSize: const Size(0, 64),
                                ),
                                onPressed: span == null ? null : _mark,
                                icon: const Icon(Icons.add_task),
                                label: const Text('체크', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 68,
                            child: IconButton(
                              tooltip: c.playing ? '일시정지' : '재생',
                              onPressed: span == null ? null : () => c.togglePlay(this),
                              icon: Icon(c.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 34),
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

class _Panels extends CustomPainter {
  _Panels(this.layout, this.count, this.active, this.small, [this.locations = const []]);
  final List<CharacterPositions> locations;
  final String layout;
  final int count, active;
  final bool small;
  static const colors = [Color(0xff305996), Color(0xff774aa8), Color(0xff157365), Color(0xffa65437), Color(0xffa13c67), Color(0xff426473)];

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xff101114));
    final cut = layout == 'cut';
    final grid = layout == 'grid';
    final rows = grid
        ? 2
        : layout == 'rows'
        ? count
        : 1;
    final cols = cut ? 1 : count ~/ rows;
    final skew = layout == 'diagonal' ? w / cols * 0.24 : 0.0;
    for (var i = cut ? active : 0; i <= active; i++) {
      final x = i % cols, y = cut ? 0 : i ~/ cols;
      final l = w * x / cols, r = w * (x + 1) / cols, t = h * y / rows, b = h * (y + 1) / rows;
      final dl = x == 0 ? 0.0 : skew, dr = x == cols - 1 ? 0.0 : skew;
      final path = Path()
        ..moveTo(l + dl, t)
        ..lineTo(r + dr, t)
        ..lineTo(r - dr, b)
        ..lineTo(l - dl, b)
        ..close();
      canvas.drawPath(path, Paint()..color = colors[i % colors.length]);
      canvas.drawPath(
        path,
        Paint()
          ..color = bg
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      if (i < locations.length && locations[i].isNotEmpty) {
        for (final e in locations[i].entries) {
          final p = e.value;
          final shift = (dr - dl) * p.x + dl;
          final at = Offset(l + (r - l) * p.x + shift * (1 - 2 * p.y), t + (b - t) * p.y);
          paintCharacter(canvas, at, e.key, math.min(10, math.min(r - l, b - t) * .12));
        }
        continue;
      }
      final text = TextPainter(
        text: TextSpan(
          text: small && cut ? '1 → $count' : '${i + 1}',
          style: TextStyle(fontSize: math.min(small ? 12.0 : 28.0, (b - t) * .55), fontWeight: FontWeight.bold, color: Colors.white),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, Offset((l + r - text.width) / 2, (t + b - text.height) / 2));
    }
  }

  @override
  bool shouldRepaint(_Panels old) =>
      layout != old.layout || count != old.count || active != old.active || small != old.small || !listEquals(locations, old.locations);
}
