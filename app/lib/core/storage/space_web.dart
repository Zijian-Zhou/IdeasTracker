import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import '../crypto.dart';
import '../local_store.dart';
import 'space.dart';

WasmSqlite3? _sqlite;
IndexedDbFileSystem? _fs;

/// Loads SQLite (web/sqlite3.wasm) once, with an IndexedDB-backed file system.
Future<(WasmSqlite3, IndexedDbFileSystem)> _load() async {
  if (_sqlite == null) {
    final sqlite = await WasmSqlite3.loadFromUrl(
      Uri.base.resolve('sqlite3.wasm'),
    );
    final fs = await IndexedDbFileSystem.open(dbName: 'ideastracker');
    sqlite.registerVirtualFileSystem(fs, makeDefault: true);
    _sqlite = sqlite;
    _fs = fs;
  }
  return (_sqlite!, _fs!);
}

String _dbPath(String name) => '/$name.db';

Future<bool> spaceExists(String name, {String? baseDir}) async {
  final (_, fs) = await _load();
  return fs.xAccess(_dbPath(name), 0) != 0;
}

Future<Space> openSpace(
  String name, {
  required List<int> key,
  String? baseDir,
}) async {
  final (sqlite, _) = await _load();
  final db = sqlite.open(_dbPath(name));
  db.execute(
    'CREATE TABLE IF NOT EXISTS local_files (path TEXT PRIMARY KEY, data BLOB NOT NULL)',
  );
  return WebSpace(name, db, await LocalStore.open(db, key), key);
}

Future<Space> openLegacySpace(String name, {String? baseDir}) async {
  final (sqlite, _) = await _load();
  final db = sqlite.open(_dbPath(name));
  db.execute(
    'CREATE TABLE IF NOT EXISTS local_files (path TEXT PRIMARY KEY, data BLOB NOT NULL)',
  );
  return WebSpace(
    name,
    db,
    LocalStore.openLegacy(db),
    const [],
    legacyPlaintext: true,
  );
}

class WebSpace implements Space {
  WebSpace(
    this.name,
    this._db,
    this.store,
    this._key, {
    this._legacyPlaintext = false,
  });

  @override
  final String name;
  final CommonDatabase _db;
  final List<int> _key;
  final bool _legacyPlaintext;
  @override
  final LocalStore store;
  bool _closed = false;

  static const _filePrefix = 'ITF1:';

  @override
  Future<void> writeFile(String path, List<int> data) async {
    final stored = _legacyPlaintext
        ? Uint8List.fromList(data)
        : Uint8List.fromList(
            utf8.encode(
              '$_filePrefix${await seal(_key, data, utf8.encode('ideas-tracker:file:$path'))}',
            ),
          );
    _db.execute(
      'INSERT OR REPLACE INTO local_files (path, data) VALUES (?, ?)',
      [path, stored],
    );
  }

  @override
  Future<Uint8List?> readFile(String path) async {
    final rows = _db.select('SELECT data FROM local_files WHERE path = ?', [
      path,
    ]);
    if (rows.isEmpty) return null;
    final stored = Uint8List.fromList(rows.first['data'] as List<int>);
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
  Future<bool> fileExists(String path) async =>
      _db.select('SELECT 1 FROM local_files WHERE path = ?', [path]).isNotEmpty;

  @override
  Future<void> deleteFile(String path) async {
    _db.execute('DELETE FROM local_files WHERE path = ?', [path]);
  }

  @override
  Future<List<String>> listFiles() async => [
    for (final r in _db.select('SELECT path FROM local_files'))
      r['path'] as String,
  ];

  @override
  Future<String?> openFile(String path, String name, String mime) async {
    final data = await readFile(path);
    if (data == null) return '文件不存在';
    final blob = web.Blob([data.toJS].toJS, web.BlobPropertyBag(type: mime));
    final url = web.URL.createObjectURL(blob);
    if (mime.startsWith('image/') ||
        mime == 'application/pdf' ||
        mime.startsWith('text/')) {
      web.window.open(url, '_blank'); // the browser's own viewer
    } else {
      final a = web.HTMLAnchorElement()
        ..href = url
        ..download = name;
      web.document.body?.append(a);
      a.click();
      a.remove();
    }
    // Give the new tab / download time to read the object URL.
    Future<void>.delayed(
      const Duration(minutes: 1),
      () => web.URL.revokeObjectURL(url),
    );
    return null;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    store.close();
  }

  @override
  Future<void> destroy() async {
    close();
    final fs = _fs!;
    for (final p in [_dbPath(name), '${_dbPath(name)}-journal']) {
      if (fs.xAccess(p, 0) != 0) fs.xDelete(p, 0);
    }
    await fs.flush();
  }
}
