import 'dart:io';
import 'dart:typed_data';

import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../local_store.dart';
import 'space.dart';

/// Opens (creating if needed) a SQLite file as a [LocalStore].
LocalStore openLocalStoreFile(String path) {
  final db = sqlite3.open(path);
  db.execute('PRAGMA journal_mode=WAL');
  return LocalStore(db);
}

Future<Directory> _dirFor(String name, String? baseDir) async {
  final base = baseDir ?? (await getApplicationSupportDirectory()).path;
  return Directory('$base${Platform.pathSeparator}$name');
}

Future<bool> spaceExists(String name, {String? baseDir}) async {
  final dir = await _dirFor(name, baseDir);
  return File('${dir.path}${Platform.pathSeparator}data.db').exists();
}

Future<Space> openSpace(String name, {String? baseDir}) async {
  final dir = await _dirFor(name, baseDir);
  await dir.create(recursive: true);
  return IoSpace(name, dir, openLocalStoreFile('${dir.path}${Platform.pathSeparator}data.db'));
}

class IoSpace implements Space {
  IoSpace(this.name, this.dir, this.store);

  @override
  final String name;
  final Directory dir;
  @override
  final LocalStore store;

  File _file(String path) => File([dir.path, ...path.split('/')].join(Platform.pathSeparator));

  @override
  Future<void> writeFile(String path, List<int> data) async {
    final f = _file(path);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(data, flush: true);
  }

  @override
  Future<Uint8List?> readFile(String path) async {
    final f = _file(path);
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<bool> fileExists(String path) => _file(path).exists();

  @override
  Future<void> deleteFile(String path) async {
    final f = _file(path);
    if (await f.exists()) await f.delete();
  }

  @override
  Future<List<String>> listFiles() async {
    final out = <String>[];
    for (final sub in ['outbox', 'files']) {
      final d = Directory('${dir.path}${Platform.pathSeparator}$sub');
      if (!await d.exists()) continue;
      await for (final e in d.list(recursive: true)) {
        if (e is File) {
          out.add(e.path.substring(dir.path.length + 1).replaceAll(Platform.pathSeparator, '/'));
        }
      }
    }
    return out;
  }

  @override
  Future<String?> openFile(String path, String name, String mime) async {
    final r = await OpenFilex.open(_file(path).path);
    return r.type == ResultType.done ? null : r.message;
  }

  @override
  void close() => store.close();

  @override
  Future<void> destroy() async {
    close();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
