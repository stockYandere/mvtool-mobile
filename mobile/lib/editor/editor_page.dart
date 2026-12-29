// The editor: preview on top, play bar, timeline, and a tool bar that changes
// with the selection (like CapCut).

import 'dart:async';

import 'package:flutter/material.dart';

import '../model.dart';
import '../platform.dart';
import '../theme.dart';
import '../update_button.dart';
import 'controller.dart';
import 'export_sheet.dart';
import 'entrance_panel.dart';
import 'photo_tray.dart';
import 'preview.dart';
import 'timeline.dart';
import 'tools.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.controller});
  final EditorController controller;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> with TickerProviderStateMixin {
  EditorController get c => widget.controller;
  bool _full = false;
  bool _controls = true;
  Timer? _hide;

  void _showControls(bool show) {
    _hide?.cancel();
    setState(() => _controls = show);
    if (show) {
      _hide = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _controls = false);
      });
    }
  }

  void _toggleFull() {
    _full = !_full;
    _showControls(_full);
  }

  Widget _viewer() => ColoredBox(
    color: Colors.black,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showControls(!_controls),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Preview(clean: true, c: c, onFillCell: tools.fillCells, onAddPhotos: tools.addPhotos, onAddMusic: tools.addMusic),
          if (_controls)
            SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ColoredBox(
                  color: Colors.black54,
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: c.playing ? '일시정지' : '재생',
                        onPressed: () {
                          c.togglePlay(this);
                          _showControls(true);
                        },
                        icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
                      ),
                      Expanded(
                        child: ValueListenableBuilder<int>(
                          valueListenable: c.playhead,
                          builder: (_, t, _) => Slider(
                            max: c.total > 0 ? c.total.toDouble() : 1.0,
                            value: t.clamp(0, c.total).toDouble(),
                            onChangeStart: (_) => _hide?.cancel(),
                            onChanged: (v) => c.seek(v.round()),
                            onChangeEnd: (_) => _showControls(true),
                          ),
                        ),
                      ),
                      ValueListenableBuilder<int>(valueListenable: c.playhead, builder: (_, t, _) => Text(formatTime(t))),
                      IconButton(tooltip: '편집기로 돌아가기', onPressed: _toggleFull, icon: const Icon(Icons.fullscreen_exit)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  late final Tools tools = Tools(c, () => context);

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
  }

  @override
  void dispose() {
    _hide?.cancel();
    c.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _leave() async {
    c.pause();
    await c.save();
  }

  Future<void> _rename() async {
    final name = await askText(context, '프로젝트 이름', c.name);
    if (name != null && name.trim().isNotEmpty) c.rename(name.trim());
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_full && c.entranceScene == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _full) return _toggleFull();
        if (!didPop && c.entranceScene != null) c.closeEntrances();
        if (didPop) _leave();
      },
      child: Scaffold(
        appBar: _full
            ? null
            : AppBar(
                titleSpacing: 0,
                title: GestureDetector(
                  onTap: _rename,
                  child: Text(c.name, style: const TextStyle(fontSize: 16)),
                ),
                actions: [
                  UpdateButton(beforeInstall: _leave, enabled: c.busy == null && c.entranceScene == null),
                  IconButton(tooltip: '실행 취소', onPressed: c.canUndo ? c.undo : null, icon: const Icon(Icons.undo)),
                  IconButton(tooltip: '다시 실행', onPressed: c.canRedo ? c.redo : null, icon: const Icon(Icons.redo)),
                  Padding(
                    padding: const EdgeInsets.only(right: 10, left: 4),
                    child: FilledButton(
                      onPressed: c.project.scenes.isEmpty
                          ? null
                          : () {
                              c.pause();
                              showExportSheet(context, c);
                            },
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16), visualDensity: VisualDensity.compact),
                      child: const Text('내보내기'),
                    ),
                  ),
                ],
              ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: _full,
              child: Column(
                children: [
                  Expanded(
                    flex: 11,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: _full
                          ? const SizedBox.shrink()
                          : Preview(c: c, onFillCell: tools.fillCells, onAddPhotos: tools.addPhotos, onAddMusic: tools.addMusic),
                    ),
                  ),
                  if (c.trayVisible && c.entranceScene == null) PhotoTray(c: c, onAdd: tools.addToTray),
                  _PlayBar(c: c, vsync: this, onFull: _toggleFull),
                  Expanded(
                    flex: 8,
                    child: Timeline(c: c, onAddPhotos: tools.addPhotos, onFillGap: tools.fillGap),
                  ),
                  if (c.entranceScene != null)
                    EntrancePanel(c: c, vsync: this)
                  else ...[
                    // What can be done right now, in one line (like MV Pocket).
                    Container(
                      width: double.infinity,
                      color: panel,
                      padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                      child: Text(
                        c.hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Colors.white60),
                      ),
                    ),
                    ToolBar(tools: tools),
                  ],
                ],
              ),
            ),
            if (_full) _viewer(),
            if (c.busy != null)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black54,
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 16),
                            StreamBuilder<(int, int)>(
                              stream: Native.importProgress,
                              builder: (context, snap) => Text(snap.hasData ? '${c.busy} ${snap.data!.$1}/${snap.data!.$2}' : c.busy!),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PlayBar extends StatelessWidget {
  const _PlayBar({required this.c, required this.vsync, required this.onFull});
  final VoidCallback onFull;
  final EditorController c;
  final TickerProvider vsync;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: IconButtonTheme(
        data: const IconButtonThemeData(
          style: ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size(40, 42)),
            padding: WidgetStatePropertyAll(EdgeInsets.zero),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: 8),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: c.playhead,
                builder: (context, t, _) => FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: formatTime(t, tenths: true),
                          style: const TextStyle(color: Colors.white),
                        ),
                        TextSpan(
                          text: ' / ${formatTime(c.total)}',
                          style: const TextStyle(color: Colors.white54),
                        ),
                      ],
                    ),
                    style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ),
              ),
            ),
            IconButton(iconSize: 34, onPressed: () => c.togglePlay(vsync), icon: Icon(c.playing ? Icons.pause_circle_filled : Icons.play_circle_fill)),
            if (c.entranceScene == null)
              IconButton(
                tooltip: c.trayVisible ? '사진 줄 숨기기' : '사진 줄 보이기',
                onPressed: c.toggleTray,
                isSelected: c.trayVisible,
                icon: Badge(
                  isLabelVisible: !c.trayVisible && c.tray.isNotEmpty,
                  label: Text('${c.tray.length}'),
                  child: const Icon(Icons.photo_library_outlined),
                ),
                selectedIcon: const Icon(Icons.photo_library),
              ),
            if (c.entranceScene == null && c.project.scenes.isNotEmpty) IconButton(tooltip: '영상 크게 보기', onPressed: onFull, icon: const Icon(Icons.fullscreen)),
            if (c.entranceScene == null) IconButton(tooltip: '타임라인 전체 보기', onPressed: () => c.fitTimeline?.call(), icon: const Icon(Icons.fit_screen_outlined)),
            IconButton(
              tooltip: '처음으로',
              onPressed: () => c.seek(c.entranceScene == null ? 0 : c.project.sceneStart(c.entranceScene!)),
              icon: const Icon(Icons.skip_previous),
            ),
            IconButton(
              tooltip: '끝으로',
              onPressed: () =>
                  c.seek(c.entranceTarget == null ? c.total : c.project.sceneStart(c.entranceScene!) + (c.entranceTarget!['duration_ms'] as int) - 1),
              icon: const Icon(Icons.skip_next),
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}
