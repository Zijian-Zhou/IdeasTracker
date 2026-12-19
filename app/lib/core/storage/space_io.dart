import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../crypto.dart';
import '../local_store.dart';
import 'space.dart';

/// Opens (creating if needed) a SQLite file as a [LocalStore].
Future<LocalStore> openLocalStoreFile(String path, List<int> key) async {
  final db = sqlite3.open(path);
  db.execute('PRAGMA journal_mode=WAL');
  return LocalStore.open(db, key);
}

Future<Directory> _dirFor(String name, String? baseDir) async {
  final base = baseDir ?? (await getApplicationSupportDirectory()).path;
  return Directory('$base${Platform.pathSeparator}$name');
}

Future<bool> spaceExists(String name, {String? baseDir}) async {
  final dir = await _dirFor(name, baseDir);
  return File('${dir.path}${Platform.pathSeparator}data.db').exists();
}

Future<Space> openSpace(
  String name, {
  required List<int> key,
  String? baseDir,
}) async {
  final dir = await _dirFor(name, baseDir);
  await dir.create(recursive: true);
  return IoSpace(
    name,
    dir,
    await openLocalStoreFile(
      '${dir.path}${Platform.pathSeparator}data.db',
      key,
    ),
    key,
  );
}

Future<Space> openLegacySpace(String name, {String? baseDir}) async {
  final dir = await _dirFor(name, baseDir);
  await dir.create(recursive: true);
  final db = sqlite3.open('${dir.path}${Platform.pathSeparator}data.db');
  db.execute('PRAGMA journal_mode=WAL');
  return IoSpace(
    name,
    dir,
    LocalStore.openLegacy(db),
    const [],
    legacyPlaintext: true,
  );
}

class IoSpace implements Space {
  IoSpace(
    this.name,
    this.dir,
    this.store,
    this._key, {
    this._legacyPlaintext = false,
  });

  @override
  final String name;
  final Directory dir;
  @override
  final LocalStore store;
  final List<int> _key;
  final bool _legacyPlaintext;

  static const _filePrefix = 'ITF1:';

  File _file(String path) =>
      File([dir.path, ...path.split('/')].join(Platform.pathSeparator));

  @override
  Future<void> writeFile(String path, List<int> data) async {
    final f = _file(path);
    await f.parent.create(recursive: true);
    if (_legacyPlaintext) {
      await f.writeAsBytes(data, flush: true);
      return;
    }
    final token = await seal(
      _key,
      data,
      utf8.encode('ideas-tracker:file:$path'),
    );
    await f.writeAsBytes(utf8.encode('$_filePrefix$token'), flush: true);
  }

  @override
  Future<Uint8List?> readFile(String path) async {
    final f = _file(path);
    if (!await f.exists()) return null;
    final stored = await f.readAsBytes();
    if (_legacyPlaintext) return stored;
    if (stored.length >= _filePrefix.length &&
        utf8.decode(
              stored.sublist(0, _filePrefix.length),
              allowMalformed: true,
            ) ==
            _filePrefix) {
      final token = utf8.decode(stored.sublist(_filePrefix.length));
      return open(_key, token, utf8.encode('ideas-tracker:file:$path'));
    }
    // Older versions kept attachment files in plaintext; encrypt on first use.
    await writeFile(path, stored);
    return stored;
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
          out.add(
            e.path
                .substring(dir.path.length + 1)
                .replaceAll(Platform.pathSeparator, '/'),
          );
        }
      }
    }
    return out;
  }

  @override
  Future<String?> openFile(String path, String name, String mime) async {
    final data = await readFile(path);
    if (data == null) return '文件不存在';
    final dir = await Directory.systemTemp.createTemp('ideas-tracker-');
    final safeName = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}${Platform.pathSeparator}$safeName');
    await file.writeAsBytes(data, flush: true);
    final r = await OpenFilex.open(file.path);
    Future<void>.delayed(const Duration(minutes: 1), () async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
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
