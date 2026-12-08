// App-wide state: local records, edits, sync scheduling, attachments, history,
// export/import. UI listens to this ChangeNotifier.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'crypto.dart';
import 'hlc.dart';
import 'local_store.dart';
import 'models.dart';
import 'session.dart';
import 'sync_engine.dart';

enum SyncState { idle, syncing, offline, error, authLost }

class HistoryEntry {
  HistoryEntry(this.field, this.value, this.hlc, this.version);
  final String field;
  final Object? value;
  final String hlc;
  final int version;
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(Hlc.millis(hlc));
}

class Repository extends ChangeNotifier with WidgetsBindingObserver {
  Repository._(this.session, this._store, this._clock, this._api, this._dir);

  /// null = offline-only mode (never logged in on this local space).
  Session? session;
  final LocalStore _store;
  final Hlc _clock;
  final Api? _api;
  final Directory _dir;
  SyncEngine? _engine;
  final _uuid = const Uuid();

  Map<String, RecordData> _records = {};
  SyncState syncState = SyncState.idle;
  String? syncMessage;
  DateTime? lastSyncAt;
  void Function()? onAuthLost;

  /// Set by the app: opens the login screen (used from offline mode).
  void Function()? onRequestLogin;

  Timer? _debounce;
  Timer? _poll;
  bool _syncing = false;
  bool _again = false;
  bool _disposed = false;

  static const pollInterval = Duration(seconds: 45);
  static const pushDelay = Duration(seconds: 2);
  static const offlineDirName = 'offline';

  bool get isOffline => session == null;

  static Future<Directory> _dirFor(Session? s, [Directory? baseDir]) async {
    final base = baseDir ?? await getApplicationSupportDirectory();
    final name = s == null ? offlineDirName : 'user_${s.userId}_${_host(s.serverUrl)}';
    return Directory('${base.path}${Platform.pathSeparator}$name');
  }

  /// Opens the local space of [s], or the offline-only space when [s] is null.
  /// [baseDir] overrides the app support directory (tests).
  static Future<Repository> open(Session? s, {Directory? baseDir}) async {
    final dir = await _dirFor(s, baseDir);
    await dir.create(recursive: true);
    await Directory('${dir.path}${Platform.pathSeparator}outbox').create(recursive: true);
    await Directory('${dir.path}${Platform.pathSeparator}files').create(recursive: true);

    final store = LocalStore.open('${dir.path}${Platform.pathSeparator}data.db');
    var node = store.meta('node');
    if (node == null) {
      node = randomBytes(8).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      store.setMeta('node', node);
    }
    final clock = Hlc(node)..restore(store.meta('hlc') ?? '');

    late Repository repo;
    Api? api;
    if (s != null) {
      api = Api(
        s.serverUrl,
        tokens: s.tokens,
        onTokens: (t) {
          repo.session!.tokens = t;
          SessionStore.save(repo.session!);
        },
        onAuthLost: () => repo._authLost(),
      );
    }
    repo = Repository._(s, store, clock, api, dir);
    if (s != null) {
      repo._engine = SyncEngine(
        store: store,
        api: api!,
        dek: s.dek,
        clock: clock,
        blobDir: Directory('${dir.path}${Platform.pathSeparator}outbox'),
      );
    }
    repo._reload();
    return repo;
  }

  static String _host(String url) => (Uri.tryParse(url)?.host ?? 'server').replaceAll(RegExp(r'[^A-Za-z0-9.\-]'), '_');

  /// Only valid when logged in.
  Api get api => _api!;

  // ------------------------------------------------------------- offline data migration

  /// Number of live items in the offline-only space (0 if none).
  static Future<int> offlineItemCount() async {
    final dir = await _dirFor(null);
    final db = File('${dir.path}${Platform.pathSeparator}data.db');
    if (!await db.exists()) return 0;
    final store = LocalStore.open(db.path);
    try {
      return store
          .loadAll()
          .values
          .where((r) => r.collection == collItem && r['purged'] != true && r['deleted_at'] == null)
          .length;
    } finally {
      store.close();
    }
  }

  /// Moves everything from the offline-only space into this account's space
  /// (field-level LWW), queues it for upload and deletes the offline space.
  /// The offline repository must be disposed before calling this.
  Future<int> absorbOfflineSpace() async {
    final src = await _dirFor(null);
    final dbFile = File('${src.path}${Platform.pathSeparator}data.db');
    if (!await dbFile.exists()) return 0;
    final other = LocalStore.open(dbFile.path);
    int n;
    try {
      n = _store.mergeFrom(other, _clock);
    } finally {
      other.close();
    }
    // Carry over attachment payloads (outbox) and decrypted caches.
    for (final sub in ['outbox', 'files']) {
      final from = Directory('${src.path}${Platform.pathSeparator}$sub');
      if (!await from.exists()) continue;
      await for (final e in from.list(recursive: true)) {
        if (e is! File) continue;
        final rel = e.path.substring(from.path.length + 1);
        final to = File('${_dir.path}${Platform.pathSeparator}$sub${Platform.pathSeparator}$rel');
        await to.parent.create(recursive: true);
        if (!await to.exists()) await e.copy(to.path);
      }
    }
    await src.delete(recursive: true);
    _reload();
    _scheduleSync();
    return n;
  }

  // ------------------------------------------------------------- lifecycle

  void start() {
    WidgetsBinding.instance.addObserver(this);
    if (isOffline) return;
    syncNow();
    _startPolling();
  }

  void _startPolling() {
    _poll?.cancel();
    if (isOffline) return;
    _poll = Timer.periodic(pollInterval, (_) => syncNow());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (isOffline) return;
    switch (state) {
      case AppLifecycleState.resumed:
        syncNow();
        _startPolling();
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _poll?.cancel();
        if (_store.pendingCount > 0) syncNow(); // flush before going away
      default:
        break;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _poll?.cancel();
    _api?.close();
    _store.close();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------- sync

  int get pendingCount => _store.pendingCount;

  void _scheduleSync() {
    if (isOffline) return;
    _debounce?.cancel();
    _debounce = Timer(pushDelay, syncNow);
  }

  Future<void> syncNow() async {
    final engine = _engine;
    if (_disposed || engine == null || syncState == SyncState.authLost) return;
    if (_syncing) {
      _again = true;
      return;
    }
    _syncing = true;
    syncState = SyncState.syncing;
    _notify();
    try {
      do {
        _again = false;
        final r = await engine.run();
        if (_disposed) return;
        switch (r.outcome) {
          case SyncOutcome.upToDate:
          case SyncOutcome.updated:
            syncState = SyncState.idle;
            syncMessage = null;
            lastSyncAt = DateTime.now();
            if (r.pulled > 0) _reload();
          case SyncOutcome.offline:
            syncState = SyncState.offline;
            syncMessage = '离线：修改已保存在本地，联网后自动同步';
          case SyncOutcome.authLost:
            _authLost();
          case SyncOutcome.error:
            syncState = SyncState.error;
            syncMessage = r.message;
        }
      } while (_again && syncState == SyncState.idle);
    } finally {
      _syncing = false;
      _notify();
    }
  }

  void _authLost() {
    syncState = SyncState.authLost;
    syncMessage = '登录已过期，请重新登录（本地数据仍保留）';
    _notify();
    onAuthLost?.call();
  }

  // ------------------------------------------------------------- reads

  void _reload() {
    _records = _store.loadAll();
    _notify();
  }

  List<Item> get allItems => [
    for (final r in _records.values)
      if (r.collection == collItem) Item(r),
  ].where((i) => !i.purged).toList();

  List<Item> get activeItems => allItems.where((i) => !i.inTrash).toList();
  List<Item> get trashedItems =>
      allItems.where((i) => i.inTrash).toList()..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));

  List<Project> get projects => [
    for (final r in _records.values)
      if (r.collection == collProject) Project(r),
  ].where((p) => !p.deleted).toList()..sort((a, b) => a.name.compareTo(b.name));

  Project? project(String? id) {
    final r = id == null ? null : _records[id];
    return r == null || r.collection != collProject ? null : Project(r);
  }

  Item? item(String id) {
    final r = _records[id];
    return r == null || r.collection != collItem ? null : Item(r);
  }

  List<String> get allTags {
    final s = <String>{};
    for (final i in activeItems) {
      s.addAll(i.tags);
    }
    return s.toList()..sort();
  }

  // ------------------------------------------------------------- writes

  /// The one write path: store locally + queue the changed fields, then debounce a push.
  void _set(String id, String collection, Map<String, Object?> values) {
    _store.setLocal(id, collection, values, _clock);
    final rec = _records.putIfAbsent(id, () => RecordData(id, collection));
    for (final e in values.entries) {
      rec.fields[e.key] = FieldEntry(e.value, _store.getField(id, e.key)!.hlc);
    }
    _notify();
    _scheduleSync();
  }

  String createItem({String title = '', String? projectId, ItemStatus? status}) {
    final id = _uuid.v4();
    _set(id, collItem, {
      'title': title,
      'status': (status ?? ItemStatus.idea).key,
      'priority': Priority.none.value,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      if (projectId != null) 'project_id': projectId,
    });
    return id;
  }

  /// Only fields whose value actually changed are written (and later pushed).
  void updateItem(String id, Map<String, Object?> values) {
    final rec = _records[id];
    final changed = <String, Object?>{};
    for (final e in values.entries) {
      final cur = rec?.fields[e.key]?.value;
      if (jsonEncode(cur) != jsonEncode(e.value)) changed[e.key] = e.value;
    }
    if (changed.isNotEmpty) _set(id, collItem, changed);
  }

  void moveToTrash(String id) => updateItem(id, {'deleted_at': DateTime.now().millisecondsSinceEpoch});

  void restoreFromTrash(String id) => updateItem(id, {'deleted_at': null});

  /// Permanent delete: blank out contents (so ciphertext is gone from the
  /// server's current state) and mark purged; attachments are deleted.
  void purge(String id) {
    final it = item(id);
    if (it == null) return;
    for (final a in it.attachments) {
      _dropBlob(a.blobId);
    }
    final blank = <String, Object?>{for (final f in it.rec.fields.keys) f: null, 'purged': true};
    _set(id, collItem, blank);
  }

  void emptyTrash() {
    for (final i in trashedItems) {
      purge(i.id);
    }
  }

  String createProject(String name, int color) {
    final id = _uuid.v4();
    _set(id, collProject, {'name': name, 'color': color});
    return id;
  }

  void updateProject(String id, Map<String, Object?> values) => _set(id, collProject, values);

  void deleteProject(String id) {
    for (final i in allItems.where((i) => i.projectId == id)) {
      updateItem(i.id, {'project_id': null});
    }
    _set(id, collProject, {'deleted_at': DateTime.now().millisecondsSinceEpoch});
  }

  // ------------------------------------------------------------- attachments

  String _p(String a, String b) => '$a${Platform.pathSeparator}$b';

  File _cacheFile(String blobId, String name) =>
      File(_p(_p(_p(_dir.path, 'files'), blobId), name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')));

  Future<void> addAttachment(String itemId, String name, String mime, Uint8List data) async {
    final blobId = _uuid.v4().replaceAll('-', '');
    // Plaintext waits in the outbox; it is encrypted at upload time, so this
    // also works in offline-only mode (no key yet) and after a later login.
    await File(_p(_p(_dir.path, 'outbox'), '$blobId.bin')).writeAsBytes(data, flush: true);
    final cache = _cacheFile(blobId, name);
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes(data, flush: true);
    _store.queueBlobUpload(blobId);
    final cur = item(itemId)?.attachments ?? [];
    updateItem(itemId, {
      'attachments': [...cur.map((a) => a.toJson()), AttachmentRef(blobId, name, mime, data.length).toJson()],
    });
    _scheduleSync();
  }

  /// Forget a blob: if it never left this device just drop it, else delete remotely.
  void _dropBlob(String blobId) {
    final local = File(_p(_p(_dir.path, 'outbox'), '$blobId.bin'));
    if (local.existsSync()) {
      local.deleteSync();
      _store.unqueueBlobUpload(blobId);
    } else {
      _store.queueBlobDelete(blobId);
    }
  }

  void removeAttachment(String itemId, String blobId) {
    final cur = item(itemId)?.attachments ?? [];
    _dropBlob(blobId);
    updateItem(itemId, {
      'attachments': [
        for (final a in cur)
          if (a.blobId != blobId) a.toJson(),
      ],
    });
  }

  /// Returns a local plaintext file for the attachment, downloading + decrypting if needed.
  Future<File> attachmentFile(AttachmentRef a) async {
    final f = _cacheFile(a.blobId, a.name);
    if (await f.exists()) return f;
    final pendingUpload = File(_p(_p(_dir.path, 'outbox'), '${a.blobId}.bin'));
    final Uint8List data;
    if (await pendingUpload.exists()) {
      data = await pendingUpload.readAsBytes();
    } else {
      final s = session;
      if (s == null) throw StateError('附件不在本机，离线模式下无法下载');
      data = await decryptBlob(s.dek, a.blobId, await api.getBlob(a.blobId));
    }
    await f.parent.create(recursive: true);
    await f.writeAsBytes(data, flush: true);
    return f;
  }

  // ------------------------------------------------------------- history

  Future<List<HistoryEntry>> history(String id) async {
    final s = session;
    if (s == null) throw StateError('离线模式没有云端历史版本，登录后可用');
    final j = await api.getJson('/sync/records/$id/history', {'limit': '500'});
    final out = <HistoryEntry>[];
    for (final e in (j['entries'] as List).cast<Map<String, dynamic>>()) {
      Object? v;
      if (e['value'] != null) {
        try {
          v = await decryptValue(s.dek, id, e['field'], e['value']);
        } catch (_) {
          v = '<无法解密>';
        }
      }
      out.add(HistoryEntry(e['field'], v, e['hlc'], e['version']));
    }
    return out;
  }

  void restoreField(String id, String field, Object? value) => updateItem(id, {field: value});

  // ------------------------------------------------------------- export / import

  String exportJson() => const JsonEncoder.withIndent('  ').convert({
    'format': 'ideas-tracker-export',
    'version': 1,
    'exported_at': DateTime.now().toIso8601String(),
    'projects': [
      for (final p in projects) {'id': p.id, 'name': p.name, 'color': p.color},
    ],
    'items': [for (final i in allItems) i.toJson()],
  });

  String exportMarkdown() {
    final sb = StringBuffer('# 科研 Ideas 导出\n\n导出时间：${DateTime.now()}\n\n');
    final items = activeItems..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    for (final i in items) {
      sb.writeln('## ${i.title.isEmpty ? '(无标题)' : i.title}\n');
      sb.writeln('- 状态：${i.status.label}　优先级：${i.priority.label}');
      final p = project(i.projectId);
      if (p != null) sb.writeln('- 项目：${p.name}');
      if (i.tags.isNotEmpty) sb.writeln('- 标签：${i.tags.map((t) => '#$t').join(' ')}');
      if (i.dueAt != null) sb.writeln('- 截止：${i.dueAt}');
      sb.writeln();
      if (i.body.isNotEmpty) sb.writeln('${i.body}\n');
      for (final s in i.subtasks) {
        sb.writeln('- [${s.done ? 'x' : ' '}] ${s.text}');
      }
      for (final l in i.links) {
        sb.writeln('- [${l.title.isEmpty ? l.url : l.title}](${l.url})');
      }
      sb.writeln('\n---\n');
    }
    return sb.toString();
  }

  /// Full backup: a zip with `data.json` (same as [exportJson]) and every
  /// attachment as plaintext under `attachments/<blob id>`. Attachments that
  /// are not on this device and cannot be downloaded are listed in `missing`.
  Future<({Uint8List bytes, int items, int attachments, List<String> missing})> exportBackup() async {
    final archive = Archive();
    final data = utf8.encode(exportJson());
    archive.add(ArchiveFile('data.json', data.length, data));
    var count = 0;
    final missing = <String>[];
    for (final it in allItems) {
      for (final a in it.attachments) {
        try {
          final bytes = await (await attachmentFile(a)).readAsBytes();
          archive.add(ArchiveFile('attachments/${a.blobId}', bytes.length, bytes));
          count++;
        } catch (_) {
          missing.add(a.name);
        }
      }
    }
    return (
      bytes: Uint8List.fromList(ZipEncoder().encode(archive)),
      items: allItems.length,
      attachments: count,
      missing: missing,
    );
  }

  /// Imports a backup zip ([exportBackup]) or a plain JSON export ([exportJson]).
  ///
  /// Merges into the current data: items/projects with the same id get the
  /// file's values, but only fields that actually differ are written (so an
  /// unchanged re-import creates no edits). Attachments in a zip are restored
  /// and uploaded like newly added ones.
  Future<({int added, int updated, int unchanged, int attachments})> importBackup(Uint8List bytes) async {
    Map<String, dynamic> j;
    Archive? zip;
    if (bytes.length > 2 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
      zip = ZipDecoder().decodeBytes(bytes);
      final data = zip.findFile('data.json');
      if (data == null) throw const FormatException('备份文件中没有 data.json');
      j = jsonDecode(utf8.decode(data.content)) as Map<String, dynamic>;
    } else {
      j = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    }
    if (j['format'] != 'ideas-tracker-export') throw const FormatException('不是有效的导出文件');

    // Missing, null, '' and [] all mean "no value" (e.g. an item that never had attachments).
    String enc(Object? v) => jsonEncode((v == null || v == '' || (v is List && v.isEmpty)) ? null : v);
    for (final p in (j['projects'] as List? ?? []).cast<Map<String, dynamic>>()) {
      final cur = project('${p['id']}');
      if (cur == null || cur.name != p['name'] || cur.color != p['color']) {
        _set('${p['id']}', collProject, {'name': p['name'], 'color': p['color']});
      }
    }

    var added = 0, updated = 0, unchanged = 0, restored = 0;
    for (final it in (j['items'] as List? ?? []).cast<Map<String, dynamic>>()) {
      final id = '${it['id'] ?? _uuid.v4()}';
      final cur = item(id)?.toJson() ?? const <String, Object?>{};
      final known = {for (final a in item(id)?.attachments ?? const <AttachmentRef>[]) a.blobId};

      // Attachments: only from a zip, and only those whose payload we have.
      // A plain JSON export carries no files, so attachments are left alone.
      final incoming = Map<String, Object?>.of(it)..remove('attachments');
      if (zip != null) {
        final kept = <Object?>[];
        for (final a in (it['attachments'] as List? ?? []).cast<Map<String, dynamic>>()) {
          final blobId = '${a['blob_id']}';
          if (!known.contains(blobId)) {
            final f = zip.findFile('attachments/$blobId');
            if (f == null) continue; // payload missing from the backup
            await File(_p(_p(_dir.path, 'outbox'), '$blobId.bin')).writeAsBytes(f.content, flush: true);
            _store.queueBlobUpload(blobId);
            restored++;
          }
          kept.add(a);
        }
        // Keep attachments added locally after the backup was made.
        final keptIds = {for (final a in kept) (a as Map)['blob_id']};
        for (final a in item(id)?.attachments ?? const <AttachmentRef>[]) {
          if (!keptIds.contains(a.blobId)) kept.add(a.toJson());
        }
        incoming['attachments'] = kept;
      }

      final values = <String, Object?>{
        for (final e in incoming.entries)
          if (itemFields.contains(e.key) && enc(cur[e.key]) != enc(e.value)) e.key: e.value,
      };
      if (values.isEmpty) {
        unchanged++;
        continue;
      }
      cur.isEmpty ? added++ : updated++;
      _set(id, collItem, values);
    }
    _scheduleSync();
    return (added: added, updated: updated, unchanged: unchanged, attachments: restored);
  }
}
