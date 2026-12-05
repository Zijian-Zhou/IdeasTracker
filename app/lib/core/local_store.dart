// Local-first SQLite store. Plaintext lives only on this device; the server
// receives ciphertext. Every local edit writes the field AND queues it in
// `pending`, so only changed fields are ever pushed.

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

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
  int get updatedAt =>
      fields.values.fold(0, (m, e) => Hlc.millis(e.hlc) > m ? Hlc.millis(e.hlc) : m);
}

class PendingChange {
  PendingChange(this.recordId, this.collection, this.field, this.value, this.hlc);
  final String recordId;
  final String collection;
  final String field;
  final Object? value;
  final String hlc;
}

class LocalStore {
  LocalStore._(this._db);

  final Database _db;

  static LocalStore open(String path) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA journal_mode=WAL');
    db.execute('''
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
    return LocalStore._(db);
  }

  void close() => _db.close();

  // ------------------------------------------------------------- meta

  String? meta(String key) {
    final r = _db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  void setMeta(String key, String value) =>
      _db.execute('INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)', [key, value]);

  int get cursor => int.tryParse(meta('cursor') ?? '') ?? 0;
  set cursor(int v) => setMeta('cursor', '$v');

  BigInt get stateHash => hexToBigInt(meta('state_hash') ?? '0');
  set stateHash(BigInt v) => setMeta('state_hash', bigIntToHex(v));

  // ------------------------------------------------------------- reads

  Map<String, RecordData> loadAll() {
    final out = <String, RecordData>{};
    for (final row in _db.select('SELECT record_id, field, collection, value, hlc FROM fields')) {
      final id = row['record_id'] as String;
      final rec = out.putIfAbsent(id, () => RecordData(id, row['collection'] as String));
      final raw = row['value'] as String?;
      rec.fields[row['field'] as String] =
          FieldEntry(raw == null ? null : jsonDecode(raw), row['hlc'] as String);
    }
    return out;
  }

  FieldEntry? getField(String recordId, String field) {
    final r = _db.select(
        'SELECT value, hlc FROM fields WHERE record_id = ? AND field = ?', [recordId, field]);
    if (r.isEmpty) return null;
    final raw = r.first['value'] as String?;
    return FieldEntry(raw == null ? null : jsonDecode(raw), r.first['hlc'] as String);
  }

  int get pendingCount =>
      _db.select('SELECT COUNT(*) AS n FROM pending').first['n'] as int;

  List<PendingChange> pendingChanges(int limit) {
    final rows = _db.select('''
      SELECT p.record_id, p.field, p.hlc, f.collection, f.value
      FROM pending p JOIN fields f ON f.record_id = p.record_id AND f.field = p.field
      ORDER BY p.hlc LIMIT ?''', [limit]);
    return [
      for (final r in rows)
        PendingChange(
          r['record_id'] as String,
          r['collection'] as String,
          r['field'] as String,
          r['value'] == null ? null : jsonDecode(r['value'] as String),
          r['hlc'] as String,
        )
    ];
  }

  // ------------------------------------------------------------- writes

  void _upsert(String recordId, String collection, String field, Object? value, String hlc) {
    final old = _db.select(
        'SELECT hlc FROM fields WHERE record_id = ? AND field = ?', [recordId, field]);
    var h = stateHash;
    if (old.isNotEmpty) h ^= hashElement(recordId, field, old.first['hlc'] as String);
    h ^= hashElement(recordId, field, hlc);
    stateHash = h;
    _db.execute(
      'INSERT OR REPLACE INTO fields(record_id, field, collection, value, hlc) VALUES (?,?,?,?,?)',
      [recordId, field, collection, value == null ? null : jsonEncode(value), hlc],
    );
  }

  /// A local edit: store it and queue it for push.
  void setLocal(String recordId, String collection, Map<String, Object?> values, Hlc clock) {
    transaction(() {
      for (final e in values.entries) {
        final hlc = clock.now();
        _upsert(recordId, collection, e.key, e.value, hlc);
        _db.execute('INSERT OR REPLACE INTO pending(record_id, field, hlc) VALUES (?,?,?)',
            [recordId, e.key, hlc]);
      }
      setMeta('hlc', clock.state);
    });
  }

  /// A change from the server. Applies it only if it is newer (LWW per field).
  /// With [force] (full resync) a non-pending local field is replaced by the
  /// server's value even if its HLC is higher (e.g. written with a broken clock).
  bool applyRemote(String recordId, String collection, String field, Object? value, String hlc,
      {bool force = false}) {
    final cur = _db.select(
        'SELECT hlc FROM fields WHERE record_id = ? AND field = ?', [recordId, field]);
    if (cur.isNotEmpty) {
      final local = cur.first['hlc'] as String;
      if (local == hlc) return false;
      final isPending = _db
          .select('SELECT 1 FROM pending WHERE record_id = ? AND field = ?', [recordId, field])
          .isNotEmpty;
      if (local.compareTo(hlc) > 0 && !(force && !isPending)) return false;
    }
    _upsert(recordId, collection, field, value, hlc);
    // Any queued local write to this field is older than the server's winner.
    _db.execute('DELETE FROM pending WHERE record_id = ? AND field = ? AND hlc <= ?',
        [recordId, field, hlc]);
    return true;
  }

  /// Remove pushed entries — but only if they were not edited again meanwhile.
  void clearPending(Iterable<PendingChange> pushed) {
    transaction(() {
      for (final p in pushed) {
        _db.execute('DELETE FROM pending WHERE record_id = ? AND field = ? AND hlc = ?',
            [p.recordId, p.field, p.hlc]);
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
          _db.execute('DELETE FROM fields WHERE record_id = ? AND field = ?',
              [r['record_id'], r['field']]);
        }
      }
      recomputeHash();
    });
  }

  void recomputeHash() {
    var h = BigInt.zero;
    for (final r in _db.select('SELECT record_id, field, hlc FROM fields')) {
      h ^= hashElement(r['record_id'] as String, r['field'] as String, r['hlc'] as String);
    }
    stateHash = h;
  }

  /// Merges another local space (e.g. offline-only data) into this one with
  /// field-level LWW. Every field that wins is queued for upload. Returns the
  /// number of fields taken over.
  int mergeFrom(LocalStore other, Hlc clock) {
    final rows = other._db.select('SELECT record_id, field, collection, value, hlc FROM fields');
    var n = 0;
    transaction(() {
      for (final r in rows) {
        final id = r['record_id'] as String, f = r['field'] as String, hlc = r['hlc'] as String;
        clock.observe(hlc);
        final cur = _db.select('SELECT hlc FROM fields WHERE record_id = ? AND field = ?', [id, f]);
        if (cur.isNotEmpty && (cur.first['hlc'] as String).compareTo(hlc) >= 0) continue;
        final raw = r['value'] as String?;
        _upsert(id, r['collection'] as String, f, raw == null ? null : jsonDecode(raw), hlc);
        _db.execute('INSERT OR REPLACE INTO pending(record_id, field, hlc) VALUES (?,?,?)', [id, f, hlc]);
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

  void queueBlobUpload(String blobId) =>
      _db.execute('INSERT OR IGNORE INTO blob_outbox(blob_id) VALUES (?)', [blobId]);
  List<String> blobUploads() =>
      [for (final r in _db.select('SELECT blob_id FROM blob_outbox')) r['blob_id'] as String];
  void blobUploaded(String id) => _db.execute('DELETE FROM blob_outbox WHERE blob_id = ?', [id]);

  void queueBlobDelete(String blobId) =>
      _db.execute('INSERT OR IGNORE INTO blob_deletes(blob_id) VALUES (?)', [blobId]);
  List<String> blobDeletes() =>
      [for (final r in _db.select('SELECT blob_id FROM blob_deletes')) r['blob_id'] as String];
  void blobDeleted(String id) => _db.execute('DELETE FROM blob_deletes WHERE blob_id = ?', [id]);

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
