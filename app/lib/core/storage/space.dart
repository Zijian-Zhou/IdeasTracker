// A "space" is one local data store: the SQLite database of an account (or of
// offline-only use) plus its files (attachments waiting for upload in
// `outbox/`, decrypted attachment copies in `files/`).
//
// Native (Windows / Linux / Android): an app-support folder with encrypted
// SQLite values and encrypted attachment files.
// Web: encrypted SQLite/WASM data and attachment files persisted in IndexedDB.

import 'dart:typed_data';

import '../local_store.dart';

export 'space_io.dart' if (dart.library.js_interop) 'space_web.dart';

abstract class Space {
  String get name;
  LocalStore get store;

  /// [path] is relative and uses '/' (e.g. `outbox/<id>.bin`).
  Future<void> writeFile(String path, List<int> data);
  Future<Uint8List?> readFile(String path);
  Future<bool> fileExists(String path);
  Future<void> deleteFile(String path);

  /// All file paths in this space.
  Future<List<String>> listFiles();

  /// Shows a (decrypted) attachment: the system viewer on native platforms,
  /// a new tab or a download in the browser. Returns an error message or null.
  Future<String?> openFile(String path, String name, String mime);

  void close();

  /// Closes the space and deletes everything in it.
  Future<void> destroy();
}
