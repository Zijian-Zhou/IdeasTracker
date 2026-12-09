// A "space" is one local data store: the SQLite database of an account (or of
// offline-only use) plus its files (attachments waiting for upload in
// `outbox/`, decrypted attachment copies in `files/`).
//
// Native (Windows / Linux / Android): a folder in the app-support directory
// with data.db and real files — unchanged from earlier versions.
// Web: SQLite compiled to WebAssembly, persisted in IndexedDB; files are
// stored in a table of the same database.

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
