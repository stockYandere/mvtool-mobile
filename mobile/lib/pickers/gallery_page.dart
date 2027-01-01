import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../drag_select.dart';
import '../platform.dart';
import '../theme.dart';

Future<List<Picked>> pickPhotos(
  BuildContext context, {
  bool multiple = true,
  String title = '사진 선택',
  int? requiredCount,
  int? maxCount,
  int? columnSlots,
  ValueChanged<bool>? onColumnMode,
}) async {
  final photos = await Navigator.of(context).push<List<Picked>>(
    PageRouteBuilder(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) =>
          PhotoPicker(title: title, requiredCount: multiple ? requiredCount : 1, maxCount: maxCount, columnSlots: columnSlots, onColumnMode: onColumnMode),
    ),
  );
  return photos ?? const [];
}

/// A page is always 80 items. Selection order is independent of album,
/// sort direction and page, so it also determines SRT numbering.
class PhotoPicker extends StatefulWidget {
  const PhotoPicker({super.key, required this.title, this.requiredCount, this.maxCount, this.columnSlots, this.onColumnMode});
  final int? columnSlots;
  final ValueChanged<bool>? onColumnMode;
  final String title;
  final int? requiredCount;
  final int? maxCount;

  @override
  State<PhotoPicker> createState() => _PhotoPickerState();
}

class _PhotoPickerState extends State<PhotoPicker> {
  static const size = 80;
  List<Album> albums = [];
  String album = '';
  List<String> items = [];
  List<String> selected = [], base = [];
  int page = 0;
  int zoom = 0;
  bool removing = false, loading = true, importing = false, partial = false, oldest = false;
  String? error;
  int get pages => math.max(1, (items.length + size - 1) ~/ size);
  bool columnMode = true;
  int? get limit {
    final slots = widget.columnSlots;
    if (columnMode && slots != null) return slots < 0 ? null : slots;
    return widget.requiredCount ?? widget.maxCount;
  }

  void _selectAlbum() {
    final all = {...selected, ...items};
    final max = limit;
    setState(() => selected = max == null ? all.toList() : all.take(max).toList());
    if (max != null && all.length > max) toast(context, '빈칸 수에 맞춰 선택 순서대로 $max장까지 골랐어요.');
  }

  bool get single => widget.requiredCount == 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([String? id]) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (id == null) {
        final access = await Native.mediaAccess('images');
        if (!mounted) return;
        partial = access == 'partial';
        if (access == 'denied') {
          error = '사진 접근 권한을 허용해 주세요.';
          return;
        }
        final settings = await Native.settings();
        albums = await Native.albums();
        final savedZoom = settings['photo_grid_zoom'];
        zoom = savedZoom is int ? savedZoom.clamp(0, 2) : 0;
        oldest = settings['oldest_first'] == true;
        id =
            albums.where((a) => a.id == settings['photo_album']).firstOrNull?.id ??
            albums.where((a) => a.name.toLowerCase() == 'nai pocket').firstOrNull?.id ??
            '';
      }
      if (!mounted) return;
      final photos = await Native.photos(id);
      if (!mounted) return;
      album = id;
      items = oldest ? photos.reversed.toList() : photos;
      page = 0;
      if (items.isEmpty) error = '볼 수 있는 사진이 없어요.';
      _remember('photo_album', album);
    } catch (_) {
      error = '사진 목록을 읽을 수 없어요.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _remember(String key, Object value) {
    unawaited(Native.saveSetting(key, value).catchError((Object _) {}));
  }

  Future<void> _finish() async {
    if (importing || selected.isEmpty) return;
    setState(() => importing = true);
    try {
      final result = await Native.importImages(selected);
      if (!mounted) return;
      if (result.length != selected.length) {
        toast(context, '읽지 못한 사진이 ${selected.length - result.length}장 있어 배치를 중단했어요. 선택을 확인해 주세요.');
        return;
      }
      Navigator.pop(context, result);
    } catch (_) {
      if (mounted) toast(context, '사진을 가져오지 못했어요. 접근 권한과 저장 공간을 확인해 주세요.');
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  void _mode(bool column) {
    if (column == columnMode) return;
    setState(() {
      columnMode = column;
      if (limit != null && selected.length > limit!) {
        selected = selected.take(limit!).toList();
        toast(context, '넣을 수 있는 ${limit!}장까지만 선택했어요.');
      }
    });
    widget.onColumnMode?.call(column);
  }

  void _range(List<String> shown, int start, int end) {
    final next = dragSelection(base, shown, start, end, removing);
    setState(() => selected = limit == null ? next : next.take(limit!).toList());
  }

  void _tap(String uri) {
    if (single) {
      selected = [uri];
      _finish();
      return;
    }
    if (!selected.contains(uri) && selected.length == limit) {
      toast(context, '필요한 장수를 모두 골랐어요. 번호를 누르면 선택이 해제됩니다.');
      return;
    }
    setState(() {
      if (!selected.remove(uri)) selected.add(uri);
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown = items.skip(page * size).take(size).toList();
    final ready = selected.isNotEmpty && (widget.requiredCount == null || selected.length == widget.requiredCount);
    final count = limit == null ? '${selected.length}장' : '${selected.length}/$limit장';
    return PopScope(
      canPop: !importing,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 46,
          titleSpacing: 0,
          title: Text(widget.title, style: const TextStyle(fontSize: 16)),
          actions: [
            if (!single && !importing) TextButton(onPressed: selected.isEmpty ? null : () => setState(() => selected.clear()), child: const Text('해제')),
            if (!single) FilledButton(onPressed: ready && !loading && !importing ? _finish : null, child: Text('$count 넣기')),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          child: importing
              ? Center(
                  child: StreamBuilder<(int, int)>(stream: Native.importProgress, builder: (_, s) => Text('사진 가져오는 중 · ${s.data?.$1 ?? 0}/${selected.length}')),
                )
              : loading
              ? const Center(child: Text('사진 불러오는 중…'))
              : Column(
                  children: [
                    Row(
                      children: [
                        const SizedBox(width: 12),
                        Expanded(
                          child: DropdownButton<String>(
                            value: albums.any((a) => a.id == album) ? album : null,
                            isExpanded: true,
                            isDense: true,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final a in albums)
                                DropdownMenuItem(
                                  value: a.id,
                                  child: Text('${a.name} · ${a.count}', overflow: TextOverflow.ellipsis),
                                ),
                            ],
                            onChanged: (id) {
                              if (id != null) _load(id);
                            },
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setState(() {
                              oldest = !oldest;
                              items = items.reversed.toList();
                              page = 0;
                            });
                            _remember('oldest_first', oldest);
                          },
                          child: Text(oldest ? '오래된순' : '최신순'),
                        ),
                        if (partial) IconButton(tooltip: '허용한 사진만 표시 · 권한 설정', onPressed: Native.openSettings, icon: const Icon(Icons.lock_outline)),
                      ],
                    ),
                    if (widget.columnSlots != null)
                      Row(
                        children: [
                          Expanded(
                            child: ChoiceChip(
                              label: Text(
                                widget.columnSlots == -1 ? '같은 칸 · 장면 생성' : '같은 칸 · 빈 곳 ${widget.columnSlots}개',
                                style: const TextStyle(fontSize: 12),
                              ),
                              showCheckmark: false,
                              selected: columnMode,
                              onSelected: (_) => _mode(true),
                            ),
                          ),
                          Expanded(
                            child: ChoiceChip(
                              label: const Text('이 장면부터 채우기', style: TextStyle(fontSize: 12)),
                              showCheckmark: false,
                              selected: !columnMode,
                              onSelected: (_) => _mode(false),
                            ),
                          ),
                        ],
                      ),
                    if (error != null)
                      Expanded(
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(error!),
                              TextButton(onPressed: Native.openSettings, child: const Text('권한 설정')),
                              TextButton(onPressed: () => _load(), child: const Text('다시 읽기')),
                            ],
                          ),
                        ),
                      )
                    else ...[
                      Expanded(
                        child: PhotoGrid(
                          photos: shown,
                          initialZoom: zoom,
                          onZoom: (level) {
                            zoom = level;
                            _remember('photo_grid_zoom', level);
                          },
                          selected: selected,
                          single: single,
                          onTap: _tap,
                          onStart: (i) {
                            base = List.of(selected);
                            removing = base.contains(shown[i]);
                            _range(shown, i, i);
                          },
                          onRange: (a, b) => _range(shown, a, b),
                        ),
                      ),
                      Text(
                        single ? '두 손가락으로 확대·축소' : '두 손가락으로 확대·축소 · 길게 눌러 범위 선택',
                        style: const TextStyle(fontSize: 12, color: Colors.white70),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      SizedBox(
                        height: 48,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButton(tooltip: '이전 80장', onPressed: page > 0 ? () => setState(() => page--) : null, icon: const Icon(Icons.chevron_left)),
                            Text('${page + 1}/$pages'),
                            IconButton(
                              tooltip: '다음 80장',
                              onPressed: page + 1 < pages ? () => setState(() => page++) : null,
                              icon: const Icon(Icons.chevron_right),
                            ),
                            if (!single)
                              Flexible(
                                child: TextButton(
                                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                                  onPressed: _selectAlbum,
                                  child: const FittedBox(child: Text('전체 선택')),
                                ),
                              ),
                            if (!single)
                              Flexible(
                                child: TextButton(
                                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                                  onPressed: () {
                                    base = List.of(selected);
                                    removing = shown.every(selected.contains);
                                    _range(shown, 0, shown.length - 1);
                                  },
                                  child: FittedBox(child: Text(shown.every(selected.contains) ? '이 페이지 해제' : '이 페이지 선택')),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

class PhotoGrid extends StatefulWidget {
  const PhotoGrid({
    super.key,
    required this.photos,
    required this.selected,
    required this.single,
    required this.onTap,
    required this.onStart,
    required this.onRange,
    this.thumbnail,
    this.initialZoom = 0,
    this.onZoom,
  });
  final Widget Function(String)? thumbnail;
  final int initialZoom;
  final ValueChanged<int>? onZoom;
  final List<String> photos, selected;
  final bool single;
  final ValueChanged<String> onTap;
  final ValueChanged<int> onStart;
  final void Function(int, int) onRange;

  @override
  State<PhotoGrid> createState() => _PhotoGridState();
}

class _PhotoGridState extends State<PhotoGrid> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _touches = <int, Offset>{};
  // Only compressed previews for the current page. Returning to 80 photos
  // reuses the small thumbnails without queuing 80 more Android reads.
  final _thumbs = <(String, int), Future<Uint8List?>>{};
  late int _level = widget.initialZoom.clamp(0, 2);
  int _anchor = 0;
  double _span = 0;
  double _anchorY = 0;
  bool _ignoreSelection = false;

  @override
  void didUpdateWidget(PhotoGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photos.firstOrNull != widget.photos.firstOrNull) _thumbs.clear();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  double get _distance => (_touches.values.first - _touches.values.last).distance;

  void _down(PointerDownEvent e, int? Function(Offset) indexAt) {
    if (_touches.isEmpty) _ignoreSelection = false;
    _touches[e.pointer] = e.localPosition;
    if (_touches.length != 2) return;
    _ignoreSelection = true;
    final center = (_touches.values.first + _touches.values.last) / 2;
    _anchor = indexAt(center) ?? 0;
    _anchorY = center.dy;
    _span = math.max(24.0, _distance);
    setState(() {});
  }

  void _up(PointerEvent e) {
    _touches.remove(e.pointer);
    // A tap recognizer can fire after the last pointer-up. Suppress that
    // tap until the next gesture, especially in single-photo mode.
    if (_touches.isEmpty && _ignoreSelection) setState(() {});
  }

  void _move(PointerMoveEvent e, int baseColumns, double baseHeight) {
    if (!_touches.containsKey(e.pointer)) return;
    _touches[e.pointer] = e.localPosition;
    if (_touches.length != 2 || widget.photos.isEmpty) return;
    final distance = math.max(24.0, _distance);
    final ratio = distance / _span;
    final step = switch (ratio) {
      >= 2 => 2,
      >= 1.35 => 1,
      <= 0.5 => -2,
      <= 0.74 => -1,
      _ => 0,
    };
    final level = (_level + step).clamp(0, 2);
    if (level == _level) return;
    _span = distance;
    setState(() => _level = level);
    widget.onZoom?.call(level);
    // Reflow around the original photo, not the item at the top of the page.
    final row = _anchor ~/ (baseColumns >> level);
    final offset = (row + 0.5) * baseHeight * (1 << level) - _anchorY;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _level != level) return;
      _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble());
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final baseColumns = box.maxWidth > box.maxHeight * 1.5 ? 16 : 8;
      final baseHeight = box.maxHeight / (80 ~/ baseColumns);
      final columns = baseColumns >> _level;
      final width = box.maxWidth / columns;
      final height = baseHeight * (1 << _level);
      final pinching = _ignoreSelection && _touches.isNotEmpty;
      int? indexAt(Offset p) {
        if (widget.photos.isEmpty || width <= 0 || height <= 0) return null;
        final x = (p.dx / width).floor().clamp(0, columns - 1);
        final y = math.max(0, ((p.dy + _scroll.offset) / height).floor());
        return math.min(widget.photos.length - 1, y * columns + x);
      }

      final grid = GridView.builder(
        key: ValueKey(widget.photos.firstOrNull),
        controller: _scroll,
        physics: _level == 0 || pinching ? const NeverScrollableScrollPhysics() : const ClampingScrollPhysics(),
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns, mainAxisExtent: height),
        itemCount: widget.photos.length,
        itemBuilder: (_, i) {
          final uri = widget.photos[i];
          final rank = widget.selected.indexOf(uri) + 1;
          final size = 160 << _level;
          return GestureDetector(
            onTap: () {
              if (!_ignoreSelection) widget.onTap(uri);
            },
            child: Container(
              margin: const EdgeInsets.all(0.5),
              foregroundDecoration: rank == 0 ? null : BoxDecoration(border: Border.all(color: accent, width: 2)),
              color: panel,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.thumbnail?.call(uri) ??
                      FutureBuilder<Uint8List?>(
                        key: ValueKey(uri),
                        future: _thumbs.putIfAbsent((uri, size), () => Native.thumbnail(uri, size)),
                        builder: (_, snap) {
                          if (snap.hasData) return Image.memory(snap.data!, fit: BoxFit.contain, cacheWidth: size, gaplessPlayback: true);
                          return snap.connectionState == ConnectionState.done ? const Icon(Icons.broken_image_outlined, size: 16) : const SizedBox();
                        },
                      ),
                  if (rank > 0)
                    Align(
                      alignment: Alignment.topRight,
                      child: ColoredBox(
                        color: accent,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Text(
                            '$rank',
                            style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 12),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      );
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _down(e, indexAt),
        onPointerMove: (e) => _move(e, baseColumns, baseHeight),
        onPointerUp: _up,
        onPointerCancel: _up,
        child: widget.single
            ? grid
            : DragSelect(
                scroll: pinching ? null : _scroll,
                indexAt: (p) => _ignoreSelection ? null : indexAt(p),
                onStart: widget.onStart,
                onRange: widget.onRange,
                child: grid,
              ),
      );
    },
  );
}
