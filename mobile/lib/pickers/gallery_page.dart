import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../drag_select.dart';
import '../platform.dart';
import '../theme.dart';

Future<List<Picked>> pickPhotos(BuildContext context, {bool multiple = true, String title = '사진 선택', int? requiredCount}) async {
  final photos = await Navigator.of(context).push<List<Picked>>(
    PageRouteBuilder(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => PhotoPicker(title: title, requiredCount: multiple ? requiredCount : 1),
    ),
  );
  return photos ?? const [];
}

/// A page is always 80 items. Selection order is independent of album,
/// sort direction and page, so it also determines SRT numbering.
class PhotoPicker extends StatefulWidget {
  const PhotoPicker({super.key, required this.title, this.requiredCount});
  final String title;
  final int? requiredCount;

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
  bool removing = false, loading = true, importing = false, partial = false, oldest = false;
  String? error;
  int get pages => math.max(1, (items.length + size - 1) ~/ size);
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

  void _range(List<String> shown, int start, int end) {
    final next = dragSelection(base, shown, start, end, removing);
    setState(() => selected = widget.requiredCount == null ? next : next.take(widget.requiredCount!).toList());
  }

  void _tap(String uri) {
    if (single) {
      selected = [uri];
      _finish();
      return;
    }
    if (!selected.contains(uri) && selected.length == widget.requiredCount) {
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
    final count = widget.requiredCount == null ? '${selected.length}장' : '${selected.length}/${widget.requiredCount}장';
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
                      if (!single) const Text('길게 눌러 끝까지 끌면 순서대로 선택 · 반대로 끌면 역순', style: TextStyle(fontSize: 12, color: Colors.white70)),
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
                              TextButton(
                                onPressed: () {
                                  base = List.of(selected);
                                  removing = shown.every(selected.contains);
                                  _range(shown, 0, shown.length - 1);
                                },
                                child: Text(shown.every(selected.contains) ? '이 페이지 해제' : '이 페이지 선택'),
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

class PhotoGrid extends StatelessWidget {
  const PhotoGrid({
    super.key,
    required this.photos,
    required this.selected,
    required this.single,
    required this.onTap,
    required this.onStart,
    required this.onRange,
    this.thumbnail,
  });
  final Widget Function(String)? thumbnail;
  final List<String> photos, selected;
  final bool single;
  final ValueChanged<String> onTap;
  final ValueChanged<int> onStart;
  final void Function(int, int) onRange;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final columns = box.maxWidth > box.maxHeight * 1.5 ? 16 : 8;
      final rows = 80 ~/ columns;
      final width = box.maxWidth / columns;
      final height = box.maxHeight / rows;
      final grid = GridView.builder(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns, mainAxisExtent: height),
        itemCount: photos.length,
        itemBuilder: (_, i) {
          final uri = photos[i];
          final rank = selected.indexOf(uri) + 1;
          return GestureDetector(
            onTap: () => onTap(uri),
            child: Container(
              margin: const EdgeInsets.all(0.5),
              foregroundDecoration: rank == 0 ? null : BoxDecoration(border: Border.all(color: accent, width: 2)),
              color: panel,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  thumbnail?.call(uri) ?? _Thumbnail(key: ValueKey(uri), uri: uri),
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
      if (single) return grid;
      return DragSelect(
        indexAt: (p) {
          if (photos.isEmpty) return null;
          final x = (p.dx / width).floor().clamp(0, columns - 1);
          final y = (p.dy / height).floor().clamp(0, rows - 1);
          return math.min(photos.length - 1, y * columns + x);
        },
        onStart: onStart,
        onRange: onRange,
        child: grid,
      );
    },
  );
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({super.key, required this.uri});
  final String uri;
  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final Future<Uint8List?> thumb = Native.thumbnail(widget.uri, 160);
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: thumb,
    builder: (_, s) => s.data == null
        ? (s.connectionState == ConnectionState.done ? const Icon(Icons.broken_image_outlined, size: 16) : const SizedBox())
        : Image.memory(s.data!, fit: BoxFit.contain, cacheWidth: 160),
  );
}
