import 'dart:convert';
import 'dart:io';

/// Keep project directories in place: media references and linked edits
/// must survive a trip to the archive. Publish each batch in one rename.
class ProjectShelf {
  ProjectShelf(this.root);
  final Directory root;

  File get _index => File('${root.path}/archive.json');

  Set<String> read() {
    if (!_index.existsSync()) return {};
    final names = (jsonDecode(_index.readAsStringSync()) as List).cast<String>();
    return {for (final name in names) '${root.path}/$name'};
  }

  void move(Iterable<String> paths, {required bool archive}) {
    final entries = read();
    if (archive) {
      entries.addAll(paths);
    } else {
      entries.removeAll(paths);
    }
    final names = [for (final path in entries) path.split('/').last];
    final temp = File('${_index.path}.tmp');
    temp.writeAsStringSync(jsonEncode(names), flush: true);
    temp.renameSync(_index.path);
  }

  File get _order => File('${root.path}/order.json');

  void saveOrder(Iterable<String> paths) {
    final temp = File('${_order.path}.tmp');
    temp.writeAsStringSync(jsonEncode([for (final path in paths) path.split('/').last]), flush: true);
    temp.renameSync(_order.path);
  }

  // New projects stay on top. Editing an existing project keeps its place.
  Map<String, int> ranks() {
    if (!_order.existsSync()) return {};
    final names = (jsonDecode(_order.readAsStringSync()) as List).cast<String>();
    return {for (var i = 0; i < names.length; i++) '${root.path}/${names[i]}': i};
  }

  /// Copy editable files before publishing the project. Imported media in
  /// the shared media folder is immutable and stays shared.
  Future<Directory> duplicate(Directory source, Map<String, dynamic> meta) async {
    final staging = await root.createTemp('.copy-');
    try {
      final work = await Directory('${staging.path}/project').create();
      await _copyTree(source, work);
      final now = DateTime.now().millisecondsSinceEpoch;
      var id = now;
      while (await Directory('${root.path}/$id').exists()) {
        id++;
      }
      final next = {...meta, 'name': '${meta['name'] ?? '새 프로젝트'} 복사본', 'updated': now};
      final thumb = next['thumb'];
      if (thumb is String && thumb.startsWith('${source.path}/')) {
        next['thumb'] = thumb.replaceFirst(source.path, '${root.path}/$id');
      }
      await File('${work.path}/meta.json').writeAsString(jsonEncode(next), flush: true);
      return await work.rename('${root.path}/$id');
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<void> _copyTree(Directory source, Directory target) async {
    await for (final entry in source.list(followLinks: false)) {
      final name = entry.path.split('/').last;
      final path = '${target.path}/$name';
      if (entry is Directory) {
        await _copyTree(entry, await Directory(path).create());
      } else if (entry is File && !name.endsWith('.tmp')) {
        await entry.copy(path);
      }
    }
  }
}
