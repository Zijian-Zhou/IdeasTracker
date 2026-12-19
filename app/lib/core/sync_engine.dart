// Incremental sync. See docs/PROTOCOL.md.
//
// 1. upload queued encrypted blobs, push queued field changes (only what changed)
// 2. GET /sync/state: if (version, hash) == local -> already up to date, stop
// 3. pull fields with version > cursor, apply with per-field LWW
// 4. verify hash; on mismatch (and nothing pending) do a full re-pull

import 'api.dart';
import 'crypto.dart';
import 'hlc.dart';
import 'local_store.dart';
import 'storage/space.dart';

enum SyncOutcome { upToDate, updated, offline, authLost, error }

class SyncResult {
  SyncResult(this.outcome, {this.pushed = 0, this.pulled = 0, this.message});
  final SyncOutcome outcome;
  final int pushed;
  final int pulled;
  final String? message;
}

class SyncEngine {
  SyncEngine({
    required this.store,
    required this.api,
    required this.dek,
    required this.clock,
    required this.files,
  });

  final LocalStore store;
  final Api api;
  final List<int> dek;
  final Hlc clock;
  final Space
  files; // attachments waiting for upload: outbox/<id>.bin (plaintext)

  static const _pushBatch = 200;
  static const _pullPage = 500;

  Future<SyncResult> run() async {
    var pushed = 0, pulled = 0;
    try {
      await _flushBlobs();
      pushed = await _push();

      final st = await api.getJson('/sync/state');
      final serverVersion = st['version'] as int;
      final serverHash = hexToBigInt(st['state_hash'] as String);
      if (serverVersion == store.cursor &&
          serverHash == store.stateHash &&
          store.pendingCount == 0) {
        return SyncResult(
          pushed > 0 ? SyncOutcome.updated : SyncOutcome.upToDate,
          pushed: pushed,
        );
      }

      final r = await _pull(store.cursor);
      pulled = r.applied;
      if (store.pendingCount == 0 && r.lastHash != store.stateHash) {
        // Local replica diverged (corruption / restored backup): rebuild.
        final full = await _pull(0, collectKeys: true);
        store.reconcileAfterFullPull(full.keys!);
        pulled += full.applied;
      }
      return SyncResult(
        pushed + pulled > 0 ? SyncOutcome.updated : SyncOutcome.upToDate,
        pushed: pushed,
        pulled: pulled,
      );
    } on OfflineException {
      return SyncResult(SyncOutcome.offline, pushed: pushed, pulled: pulled);
    } on ApiException catch (e) {
      if (e.isAuth) return SyncResult(SyncOutcome.authLost, message: e.message);
      return SyncResult(SyncOutcome.error, message: e.message);
    } catch (e) {
      return SyncResult(SyncOutcome.error, message: '$e');
    }
  }

  Future<int> _push() async {
    var total = 0;
    while (true) {
      final batch = await store.pendingChanges(_pushBatch);
      if (batch.isEmpty) return total;
      final changes = <Map<String, Object?>>[];
      for (final c in batch) {
        changes.add({
          'record_id': c.recordId,
          'collection': c.collection,
          'field': c.field,
          'value': c.value == null
              ? null
              : await encryptValue(dek, c.recordId, c.field, c.value),
          'hlc': c.hlc,
        });
      }
      final res = await api.postJson('/sync/push', {'changes': changes});
      // Stale rejections are resolved by the following pull (server value wins);
      // clock-skew rejections are dropped. Either way they leave the queue.
      store.clearPending(batch);
      total += (res['accepted'] as int);
      if (batch.length < _pushBatch) return total;
    }
  }

  Future<_PullResult> _pull(int since, {bool collectKeys = false}) async {
    var applied = 0;
    var cursor = since;
    BigInt lastHash = BigInt.zero;
    final keys = collectKeys ? <String>{} : null;
    while (true) {
      final r = await api.getJson('/sync/changes', {
        'since': '$cursor',
        'limit': '$_pullPage',
      });
      final changes = (r['changes'] as List).cast<Map<String, dynamic>>();
      final decoded = <(Map<String, dynamic>, Object?)>[];
      for (final c in changes) {
        final v = c['value'] as String?;
        decoded.add((
          c,
          v == null
              ? null
              : await decryptValue(dek, c['record_id'], c['field'], v),
        ));
      }
      for (final (c, value) in decoded) {
        clock.observe(c['hlc'] as String);
        keys?.add('${c['record_id']}\x1f${c['field']}');
        if (await store.applyRemote(
          c['record_id'],
          c['collection'],
          c['field'],
          value,
          c['hlc'],
          force: collectKeys,
        )) {
          applied++;
        }
      }
      store.transaction(() {
        cursor = r['cursor'] as int;
        store.cursor = cursor;
        store.setMeta('hlc', clock.state);
      });
      lastHash = hexToBigInt(r['state_hash'] as String);
      if (r['has_more'] != true) {
        return _PullResult(applied, lastHash, keys);
      }
    }
  }

  Future<void> _flushBlobs() async {
    for (final id in store.blobUploads()) {
      final plain = await files.readFile('outbox/$id.bin');
      final legacyEnc = plain == null
          ? await files.readFile('outbox/$id.enc')
          : null; // pre-offline-mode format
      if (plain != null) {
        await api.putBlob(id, await encryptBlob(dek, id, plain));
        await files.deleteFile('outbox/$id.bin');
      } else if (legacyEnc != null) {
        await api.putBlob(id, legacyEnc);
        await files.deleteFile('outbox/$id.enc');
      }
      store.blobUploaded(id);
    }
    for (final id in store.blobDeletes()) {
      try {
        await api.deleteBlob(id);
      } on ApiException catch (e) {
        if (e.status != 404) rethrow;
      }
      store.blobDeleted(id);
    }
  }
}

class _PullResult {
  _PullResult(this.applied, this.lastHash, this.keys);
  final int applied;
  final BigInt lastHash;
  final Set<String>? keys;
}
