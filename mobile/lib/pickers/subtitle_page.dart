import 'dart:io';

import 'package:flutter/material.dart';

import '../platform.dart';
import '../theme.dart';

/// Scan only direct children. Never follow links or descend into downloads.
Future<List<SubtitleFile>> downloadedSubtitles(Directory dir) async {
  final files = <SubtitleFile>[];
  await for (final file in dir.list(followLinks: false)) {
    if (file is! File || !file.path.toLowerCase().endsWith('.srt')) continue;
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) continue;
    files.add(SubtitleFile({'name': file.uri.pathSegments.last, 'uri': file.uri.toString(), 'modified': stat.modified.millisecondsSinceEpoch}));
  }
  files.sort((a, b) {
    final byDate = b.modified.compareTo(a.modified);
    return byDate != 0 ? byDate : a.name.compareTo(b.name);
  });
  return files;
}

Future<Picked?> pickSubtitle(BuildContext context) async {
  if (!Native.android) return Native.pickFile('download');
  return Navigator.of(context).push<Picked>(MaterialPageRoute(builder: (_) => const SubtitlePage()));
}

class SubtitlePage extends StatefulWidget {
  const SubtitlePage({super.key});

  @override
  State<SubtitlePage> createState() => _SubtitlePageState();
}

class _SubtitlePageState extends State<SubtitlePage> {
  String? _tree;
  String _folderName = 'Download';
  List<SubtitleFile>? _files;
  String _query = '';
  bool _loading = true;
  bool _importing = false;
  bool _needsAccess = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool request = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _needsAccess = false;
    });
    try {
      final tree = _tree;
      if (tree != null) {
        final (name, files) = await Native.subtitles(tree);
        _folderName = name;
        _files = files;
      } else {
        _folderName = 'Download';
        if (request) await Native.requestSubtitleAccess();
        final path = await Native.subtitleDownloads();
        if (!mounted) return;
        if (path == null) {
          final f = await Native.pickFile('download');
          if (mounted) Navigator.pop(context, f);
          return;
        }
        _needsAccess = path.isEmpty;
        _files = _needsAccess ? null : await downloadedSubtitles(Directory(path));
      }
    } catch (_) {
      _files = null;
      _error = '폴더를 읽지 못했어요. 다시 시도하거나 기본 파일창을 이용하세요.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _chooseFolder() async {
    try {
      final tree = _tree == null ? await Native.pickFolder() : null;
      if (!mounted || (_tree == null && tree == null)) return;
      _tree = tree;
      _query = '';
      await _load();
    } catch (_) {
      if (mounted) toast(context, '폴더를 열지 못했어요.');
    }
  }

  Future<void> _use(SubtitleFile f) async {
    setState(() => _importing = true);
    try {
      final picked = await Native.importFile(f.uri);
      if (mounted) Navigator.pop(context, picked);
    } catch (e) {
      if (mounted) {
        setState(() => _importing = false);
        toast(context, '파일을 읽지 못했습니다: $e');
      }
    }
  }

  Future<void> _anyFile() async {
    try {
      final f = await Native.pickFile('download');
      if (f != null && mounted) Navigator.pop(context, f);
    } catch (_) {
      if (mounted) toast(context, '파일을 열지 못했어요.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('자막(SRT) 선택'),
            Text(
              '$_folderName · 수정일 최신순',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ],
        ),
        actions: [
          IconButton(tooltip: '새로고침', onPressed: _loading || _importing ? null : _load, icon: const Icon(Icons.refresh)),
          TextButton(onPressed: _loading || _importing ? null : _chooseFolder, child: Text(_tree == null ? '다른 폴더' : 'Download')),
        ],
      ),
      body: Stack(
        children: [
          _body(),
          if (_importing)
            const Positioned.fill(
              child: ColoredBox(
                color: Colors.black54,
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: TextButton(
          onPressed: _loading || _importing ? null : _anyFile,
          child: const Text('기본 파일창으로 열기', style: TextStyle(fontSize: 12)),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_needsAccess || _error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.subtitles_outlined, size: 44, color: Colors.white54),
              const SizedBox(height: 14),
              Text(
                _error ??
                    '다운로드 폴더의 SRT를 최신순으로 보려면\n‘모든 파일 접근’을 한 번 허용해 주세요.\n\n이 권한은 다른 폴더에도 적용되지만 이 목록은 Download 바로 아래의 SRT만 확인해요. 허용하지 않아도 아래 기본 파일창을 쓸 수 있어요.',
                textAlign: TextAlign.center,
                style: const TextStyle(height: 1.6),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () => _load(request: _needsAccess),
                child: Text(_needsAccess ? '접근 설정 열기' : '다시 시도'),
              ),
            ],
          ),
        ),
      );
    }
    final q = _query.trim().toLowerCase();
    final all = _files ?? const <SubtitleFile>[];
    final files = q.isEmpty ? all : all.where((f) => f.name.toLowerCase().contains(q)).toList();
    return Column(
      children: [
        if (all.length > 8 || _query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: '파일 이름 검색',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: panel,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
              ),
            ),
          ),
        Expanded(
          child: files.isEmpty
              ? Center(
                  child: Text(
                    all.isEmpty ? '이 폴더에 SRT 파일이 없습니다.' : '찾는 파일이 없습니다',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white54, height: 1.6),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    itemCount: files.length,
                    itemBuilder: (context, i) {
                      final f = files[i];
                      final when = DateTime.fromMillisecondsSinceEpoch(f.modified);
                      return ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: Color(0xFF8A5A14),
                          child: Icon(Icons.subtitles, color: Colors.white),
                        ),
                        title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [
                            if (f.folder.isNotEmpty) f.folder,
                            if (f.modified > 0) '${when.month}월 ${when.day}일 ${when.hour.toString().padLeft(2, '0')}:${when.minute.toString().padLeft(2, '0')}',
                          ].join(' · '),
                          style: const TextStyle(color: Colors.white54, fontSize: 12),
                        ),
                        onTap: () => _use(f),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
