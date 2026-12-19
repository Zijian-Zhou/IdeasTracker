// End-to-end: two Dart "devices" sync through a real server.
// Run with a server up and three unused invite codes (python manage.py make_invites 3):
//   IT_TEST_SERVER=http://127.0.0.1:8765 IT_TEST_INVITES="AAAA-BBBB-CCCC ..." flutter test test/sync_integration_test.dart

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ideas_tracker/core/api.dart';
import 'package:ideas_tracker/core/crypto.dart';
import 'package:ideas_tracker/core/hlc.dart';
import 'package:ideas_tracker/core/local_store.dart';
import 'package:ideas_tracker/core/session.dart';
import 'package:ideas_tracker/core/storage/space_io.dart';
import 'package:ideas_tracker/core/sync_engine.dart';

class Device {
  Device._(this.session, Directory root, String name, LocalStore localStore) {
    final dir = Directory('${root.path}/$name')..createSync(recursive: true);
    space = IoSpace(name, dir, localStore, session.dek);
    store = space.store;
    clock = Hlc(
      List.generate(16, (_) => Random().nextInt(16).toRadixString(16)).join(),
    );
    api = Api(session.serverUrl, tokens: session.tokens);
    engine = SyncEngine(
      store: store,
      api: api,
      dek: session.dek,
      clock: clock,
      files: space,
    );
  }

  static Future<Device> open(
    Session session,
    Directory root,
    String name,
  ) async {
    final dir = Directory('${root.path}/$name')..createSync(recursive: true);
    final store = await openLocalStoreFile('${dir.path}/data.db', session.dek);
    return Device._(session, root, name, store);
  }

  final Session session;
  late final IoSpace space;
  late final LocalStore store;
  late final Hlc clock;
  late final Api api;
  late final SyncEngine engine;

  Future<void> set(String id, Map<String, Object?> v) =>
      store.setLocal(id, 'item', v, clock);
  Future<Object?> get(String id, String f) async =>
      (await store.getField(id, f))?.value;
  Future<SyncResult> sync() => engine.run();
}

void main() {
  final server = Platform.environment['IT_TEST_SERVER'];
  final invites = (Platform.environment['IT_TEST_INVITES'] ?? '').split(
    RegExp(r'[\s,]+'),
  )..removeWhere((c) => c.isEmpty);
  final skip = server == null || invites.length < 3
      ? 'set IT_TEST_SERVER and IT_TEST_INVITES (3 codes) to run'
      : null;

  test(
    'two devices: incremental push/pull, field merge, LWW, hash check',
    () async {
      final root = await Directory.systemTemp.createTemp('it_sync');
      final user = 'dart${DateTime.now().millisecondsSinceEpoch}';
      final reg = await AuthService.register(
        server!,
        user,
        'password-123',
        invites.removeAt(0),
      );
      final a = await Device.open(reg.session, root, 'a');
      final b = await Device.open(
        await AuthService.login(server, user, 'password-123'),
        root,
        'b',
      );

      await a.set('rec-00000001', {
        'title': 'Idea 1',
        'status': 'idea',
        'tags': ['ml'],
      });
      await a.set('rec-00000002', {'title': 'Idea 2'});
      var r = await a.sync();
      expect(r.outcome, SyncOutcome.updated);
      expect(r.pushed, 4);

      r = await b.sync();
      expect(r.pulled, 4);
      expect(await b.get('rec-00000001', 'tags'), ['ml']);
      expect(b.store.stateHash, a.store.stateHash);

      // Nothing changed -> one tiny state request, no pull.
      r = await b.sync();
      expect(r.outcome, SyncOutcome.upToDate);

      // Concurrent edits to different fields merge.
      await a.set('rec-00000001', {'title': 'Idea 1 (A)'});
      await b.set('rec-00000001', {'status': 'active'});
      await a.sync();
      r = await b.sync();
      expect(r.pushed, 1);
      expect(r.pulled, 1); // only A's title
      await a.sync();
      expect(await a.get('rec-00000001', 'status'), 'active');
      expect(await b.get('rec-00000001', 'title'), 'Idea 1 (A)');

      // Same field: last writer wins.
      await a.set('rec-00000002', {'title': 'older'});
      await Future.delayed(const Duration(milliseconds: 5));
      await b.set('rec-00000002', {'title': 'newer'});
      await b.sync();
      await a.sync();
      expect(await a.get('rec-00000002', 'title'), 'newer');
      await b.sync();
      expect(a.store.stateHash, b.store.stateHash);
      expect(a.store.pendingCount, 0);

      // Corrupt B locally -> hash mismatch triggers full resync.
      b.store.stateHash = BigInt.one;
      await a.set('rec-00000003', {'title': 'new'});
      await a.sync();
      await b.sync();
      expect(b.store.stateHash, a.store.stateHash);
      expect(await b.get('rec-00000003', 'title'), 'new');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'offline-only data (fields + attachment) merges into account on login',
    () async {
      final root = await Directory.systemTemp.createTemp('it_offline');
      // 1. Use the app without an account: locally encrypted store, no server.
      final offDir = Directory('${root.path}/offline')..createSync();
      final offlineKey = randomBytes(32);
      final offline = await openLocalStoreFile(
        '${offDir.path}/data.db',
        offlineKey,
      );
      final offClock = Hlc('aaaaaaaaaaaaaaaa');
      await offline.setLocal('rec-offline1', 'item', {
        'title': '离线写的想法',
        'status': 'idea',
      }, offClock);
      await offline.setLocal('rec-offline1', 'item', {
        'title': '离线写的想法（改）',
      }, offClock);
      final payload = Uint8List.fromList(List.generate(4096, (i) => i % 251));
      const blobId = '0123456789abcdef0123456789abcdef';
      offline.queueBlobUpload(blobId);
      expect(
        offline.pendingCount,
        2,
      ); // title coalesced: only latest value queued

      // 2. Register, then merge the offline space into the account space.
      final user = 'off${DateTime.now().millisecondsSinceEpoch}';
      final reg = await AuthService.register(
        server!,
        user,
        'password-123',
        invites.removeAt(0),
      );
      final a = await Device.open(reg.session, root, 'a');
      File('${root.path}/a/outbox/$blobId.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(payload); // outbox carried over
      expect(await a.store.mergeFrom(offline, a.clock), 2);
      offline.close();

      final r = await a.sync();
      expect(r.outcome, SyncOutcome.updated);
      expect(a.store.pendingCount, 0);
      expect(File('${root.path}/a/outbox/$blobId.bin').existsSync(), false);

      // 3. Another device sees the data and can decrypt the attachment.
      final b = await Device.open(
        await AuthService.login(server, user, 'password-123'),
        root,
        'b',
      );
      await b.sync();
      expect(await b.get('rec-offline1', 'title'), '离线写的想法（改）');
      expect(b.store.stateHash, a.store.stateHash);
      final enc = await b.api.getBlob(blobId);
      expect(enc, isNot(payload)); // server holds ciphertext
      expect(await decryptBlob(b.session.dek, blobId, enc), payload);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'regenerated recovery key resets the password; the old one no longer works',
    () async {
      final user = 'rk${DateTime.now().millisecondsSinceEpoch}';
      final reg = await AuthService.register(
        server!,
        user,
        'password-123',
        invites.removeAt(0),
      );
      final api = Api(server, tokens: reg.session.tokens);
      final newKey = await AuthService.regenerateRecoveryKey(
        api,
        reg.session,
        'password-123',
      );
      expect(newKey, isNot(reg.recoveryKey));
      await expectLater(
        AuthService.regenerateRecoveryKey(api, reg.session, 'wrong-password'),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        AuthService.recover(server, user, reg.recoveryKey, 'new-password-1'),
        throwsA(isA<ApiException>()),
      );
      final s = await AuthService.recover(
        server,
        user,
        newKey,
        'new-password-1',
      );
      expect(s.dek, reg.session.dek); // same data key, new password
      final again = await AuthService.login(server, user, 'new-password-1');
      expect(again.dek, reg.session.dek);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
