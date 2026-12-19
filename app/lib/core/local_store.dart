// Local-first SQLite store. Field values are encrypted on disk; every local
// edit writes the field AND queues it in `pending` for incremental sync.

import 'dart:convert';

import 'package:sqlite3/common.dart';

import 'crypto.dart';
import 'hlc.dart';

class FieldEntry {
  FieldEntry(this.value, this.hlc);
  final Object? value;
  final String hlc;
}

class RecordData {
  RecordData(this.id, this.collection);
  final String id;
  String collection;
  final Map<String, FieldEntry> fields = {};

  Object? operator [](String f) => fields[f]?.value;

  /// Last modification time of any field.
  int get updatedAt => fields.values.fold(
    0,
    (m, e) => Hlc.millis(e.hlc) > m ? Hlc.millis(e.hlc) : m,
  );
}

class PendingChange {
  PendingChange(
    this.recordId,
    this.collection,
    this.field,
    this.value,
    this.hlc,
  );
  final String recordId;
  final String collection;
  final String field;
  final Object? value;
  final String hlc;
}

class LocalStore {
  /// Wraps an open SQLite database (native file or WebAssembly/IndexedDB) and
  /// creates the tables. Values are encrypted at rest with the space key.
  LocalStore._(this._db, this._key) : _legacyPlaintext = false {
    _createTables();
  }

  LocalStore._legacy(this._db) : _key = const [], _legacyPlaintext = true {
    _createTables();
  }

  void _createTables() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS fields (
        record_id TEXT NOT NULL, field TEXT NOT NULL, collection TEXT NOT NULL,
        value TEXT, hlc TEXT NOT NULL, PRIMARY KEY (record_id, field));
      CREATE TABLE IF NOT EXISTS pending (
        record_id TEXT NOT NULL, field TEXT NOT NULL, hlc TEXT NOT NULL,
        PRIMARY KEY (record_id, field));
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
      CREATE TABLE IF NOT EXISTS blob_outbox (blob_id TEXT PRIMARY KEY);
      CREATE TABLE IF NOT EXISTS blob_deletes (blob_id TEXT PRIMARY KEY);
    ''');
  }

  static Future<LocalStore> open(CommonDatabase db, List<int> key) async {
    if (key.length != 32) {
      throw ArgumentError.value(key.length, 'key.length', 'must be 32 bytes');
    }
    final store = LocalStore._(db, List<int>.unmodifiable(key));
    await store._migratePlaintext();
    return store;
  }

  /// Opens a pre-encryption web space only for one-time migration into an
  /// authenticated account space. Never use this for normal app operation.
  static LocalStore openLegacy(CommonDatabase db) => LocalStore._legacy(db);

  final CommonDatabase _db;
  final List<int> _key;
  final bool _legacyPlaintext;

  Future<void> _migratePlaintext() async {
    if (meta('at_rest_version') == '1') return;
    final rows = _db.select(
      'SELECT record_id, field, value FROM fields WHERE value IS NOT NULL',
    );
    final converted = <(String, String, String)>[];
    for (final row in rows) {
      final id = row['record_id'] as String;
      final field = row['field'] as String;
      final value = jsonDecode(row['value'] as String);
      converted.add((id, field, await encryptValue(_key, id, field, value)));
    }
    transaction(() {
      for (final (id, field, value) in converted) {
        _db.execute(
          'UPDATE fields SET value = ? WHERE record_id = ? AND field = ?',
          [value, id, field],
        );
      }
      setMeta('at_rest_version', '1');
    });
  }

  Future<Object?> _decodeValue(String recordId, String field, String value) =>
      _legacyPlaintext
      ? Future.value(jsonDecode(value))
      : decryptValue(_key, recordId, field, value);

  void close() => _db.close();

  // ------------------------------------------------------------- meta

  String? meta(String key) {
    final r = _db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  void setMeta(String key, String value) => _db.execute(
    'INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)',
    [key, value],
  );

  int get cursor => int.tryParse(meta('cursor') ?? '') ?? 0;
  set cursor(int v) => setMeta('cursor', '$v');

  BigInt get stateHash => hexToBigInt(meta('state_hash') ?? '0');
  set stateHash(BigInt v) => setMeta('state_hash', bigIntToHex(v));

  // ------------------------------------------------------------- reads

  Future<Map<String, RecordData>> loadAll() async {
    final out = <String, RecordData>{};
    for (final row in _db.select(
      'SELECT record_id, field, collection, value, hlc FROM fields',
    )) {
      final id = row['record_id'] as String;
      final rec = out.putIfAbsent(
        id,
        () => RecordData(id, row['collection'] as String),
      );
      final raw = row['value'] as String?;
      final field = row['field'] as String;
      final value = raw == null ? null : await _decodeValue(id, field, raw);
      rec.fields[field] = FieldEntry(value, row['hlc'] as String);
    }
    return out;
  }

  Future<FieldEntry?> getField(String recordId, String field) async {
    final r = _db.select(
      'SELECT value, hlc FROM fields WHERE record_id = ? AND field = ?',
      [recordId, field],
    );
    if (r.isEmpty) return null;
    final raw = r.first['value'] as String?;
    final value = raw == null ? null : await _decodeValue(recordId, field, raw);
    return FieldEntry(value, r.first['hlc'] as String);
  }

  int get pendingCount =>
      _db.select('SELECT COUNT(*) AS n FROM pending').first['n'] as int;

  Future<List<PendingChange>> pendingChanges(int limit) async {
    final rows = _db.select(
      '''
      SELECT p.record_id, p.field, p.hlc, f.collection, f.value
      FROM pending p JOIN fields f ON f.record_id = p.record_id AND f.field = p.field
      ORDER BY p.hlc LIMIT ?''',
      [limit],
    );
    final out = <PendingChange>[];
    for (final r in rows) {
      final id = r['record_id'] as String;
      final field = r['field'] as String;
      final raw = r['value'] as String?;
      out.add(
        PendingChange(
          id,
          r['collection'] as String,
          field,
          raw == null ? null : await _decodeValue(id, field, raw),
          r['hlc'] as String,
        ),
      );
    }
    return out;
  }

  // ------------------------------------------------------------- writes

  void _upsert(
    String recordId,
    String collection,
    String field,
    String? encrypted,
    String hlc,
  ) {
    final old = _db.select(
      'SELECT hlc FROM fields WHERE record_id = ? AND field = ?',
      [recordId, field],
    );
    var h = stateHash;
    if (old.isNotEmpty) {
      h ^= hashElement(recordId, field, old.first['hlc'] as String);
    }
    h ^= hashElement(recordId, field, hlc);
    stateHash = h;
    _db.execute(
      'INSERT OR REPLACE INTO fields(record_id, field, collection, value, hlc) VALUES (?,?,?,?,?)',
      [recordId, field, collection, encrypted, hlc],
    );
  }

  /// A local edit: store it and queue it for push.
  Future<void> setLocal(
    String recordId,
    String collection,
    Map<String, Object?> values,
    Hlc clock,
  ) async {
    final changes = <(String, String?, String)>[];
    for (final e in values.entries) {
      final hlc = clock.now();
      final encrypted = e.value == null
          ? null
          : await encryptValue(_key, recordId, e.key, e.value);
      changes.add((e.key, encrypted, hlc));
    }
    transaction(() {
      for (final (field, encrypted, hlc) in changes) {
        final current = _db.select(
          'SELECT hlc FROM fields WHERE record_id = ? AND field = ?',
          [recordId, field],
        );
        if (current.isNotEmpty &&
            (current.first['hlc'] as String).compareTo(hlc) >= 0) {
          continue;
        }
        _upsert(recordId, collection, field, encrypted, hlc);
        _db.execute(
          'INSERT OR REPLACE INTO pending(record_id, field, hlc) VALUES (?,?,?)',
          [recordId, field, hlc],
        );
      }
      setMeta('hlc', clock.state);
    });
  }

  /// A change from the server. Applies it only if it is newer (LWW per field).
  /// With [force] (full resync) a non-pending local field is replaced by the
  /// server's value even if its HLC is higher (e.g. written with a broken clock).
  Future<bool> applyRemote(
    String recordId,
    String collection,
    String field,
    Object? value,
    String hlc, {
    bool force = false,
  }) async {
    final encrypted = value == null
        ? null
        : await encryptValue(_key, recordId, field, value);
    var changed = false;
    transaction(() {
      final cur = _db.select(
        'SELECT hlc FROM fields WHERE record_id = ? AND field = ?',
        [recordId, field],
      );
      if (cur.isNotEmpty) {
        final local = cur.first['hlc'] as String;
        if (local == hlc) {
          return;
        }
        final isPending = _db.select(
          'SELECT 1 FROM pending WHERE record_id = ? AND field = ?',
          [recordId, field],
        ).isNotEmpty;
        if (local.compareTo(hlc) > 0 && !(force && !isPending)) {
          return;
        }
      }
      _upsert(recordId, collection, field, encrypted, hlc);
      _db.execute(
        'DELETE FROM pending WHERE record_id = ? AND field = ? AND hlc <= ?',
        [recordId, field, hlc],
      );
      changed = true;
    });
    return changed;
  }

  /// Remove pushed entries — but only if they were not edited again meanwhile.
  void clearPending(Iterable<PendingChange> pushed) {
    transaction(() {
      for (final p in pushed) {
        _db.execute(
          'DELETE FROM pending WHERE record_id = ? AND field = ? AND hlc = ?',
          [p.recordId, p.field, p.hlc],
        );
      }
    });
  }

  /// After a full resync: drop local non-pending fields the server doesn't have
  /// and recompute the hash from scratch.
  void reconcileAfterFullPull(Set<String> serverKeys) {
    transaction(() {
      final rows = _db.select('''
        SELECT f.record_id, f.field FROM fields f
        LEFT JOIN pending p ON p.record_id = f.record_id AND p.field = f.field
        WHERE p.record_id IS NULL''');
      for (final r in rows) {
        final key = '${r['record_id']}\x1f${r['field']}';
        if (!serverKeys.contains(key)) {
          _db.execute('DELETE FROM fields WHERE record_id = ? AND field = ?', [
            r['record_id'],
            r['field'],
          ]);
        }
      }
      recomputeHash();
    });
  }

  void recomputeHash() {
    var h = BigInt.zero;
    for (final r in _db.select('SELECT record_id, field, hlc FROM fields')) {
      h ^= hashElement(
        r['record_id'] as String,
        r['field'] as String,
        r['hlc'] as String,
      );
    }
    stateHash = h;
  }

  /// Merges another local space (e.g. offline-only data) into this one with
  /// field-level LWW. Every field that wins is queued for upload. Returns the
  /// number of fields taken over.
  Future<int> mergeFrom(LocalStore other, Hlc clock) async {
    final records = await other.loadAll();
    final rows = <(String, String, String, Object?, String)>[];
    for (final record in records.values) {
      for (final entry in record.fields.entries) {
        rows.add((
          record.id,
          entry.key,
          record.collection,
          entry.value.value,
          entry.value.hlc,
        ));
      }
    }
    final encrypted = <(String, String, String, String?, String)>[];
    for (final (id, field, collection, entryValue, hlc) in rows) {
      final value = entryValue == null
          ? null
          : await encryptValue(_key, id, field, entryValue);
      encrypted.add((id, field, collection, value, hlc));
    }
    var n = 0;
    transaction(() {
      for (final (id, field, collection, value, hlc) in encrypted) {
        clock.observe(hlc);
        final cur = _db.select(
          'SELECT hlc FROM fields WHERE record_id = ? AND field = ?',
          [id, field],
        );
        if (cur.isNotEmpty &&
            (cur.first['hlc'] as String).compareTo(hlc) >= 0) {
          continue;
        }
        _upsert(id, collection, field, value, hlc);
        _db.execute(
          'INSERT OR REPLACE INTO pending(record_id, field, hlc) VALUES (?,?,?)',
          [id, field, hlc],
        );
        n++;
      }
      for (final b in other.blobUploads()) {
        queueBlobUpload(b);
      }
      for (final b in other.blobDeletes()) {
        queueBlobDelete(b);
      }
      setMeta('hlc', clock.state);
    });
    return n;
  }

  void unqueueBlobUpload(String id) => blobUploaded(id);

  // ------------------------------------------------------------- blobs queue

  void queueBlobUpload(String blobId) => _db.execute(
    'INSERT OR IGNORE INTO blob_outbox(blob_id) VALUES (?)',
    [blobId],
  );
  List<String> blobUploads() => [
    for (final r in _db.select('SELECT blob_id FROM blob_outbox'))
      r['blob_id'] as String,
  ];
  void blobUploaded(String id) =>
      _db.execute('DELETE FROM blob_outbox WHERE blob_id = ?', [id]);

  void queueBlobDelete(String blobId) => _db.execute(
    'INSERT OR IGNORE INTO blob_deletes(blob_id) VALUES (?)',
    [blobId],
  );
  List<String> blobDeletes() => [
    for (final r in _db.select('SELECT blob_id FROM blob_deletes'))
      r['blob_id'] as String,
  ];
  void blobDeleted(String id) =>
      _db.execute('DELETE FROM blob_deletes WHERE blob_id = ?', [id]);

  // ------------------------------------------------------------- tx

  T transaction<T>(T Function() body) {
    if (_db.autocommit) {
      _db.execute('BEGIN');
      try {
        final r = body();
        _db.execute('COMMIT');
        return r;
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }
    }
    return body();
  }
}
