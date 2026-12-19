import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ideas_tracker/core/crypto.dart';
import 'package:ideas_tracker/core/hlc.dart';
import 'package:ideas_tracker/core/local_store.dart';
import 'package:ideas_tracker/core/storage/space_io.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'local field values are encrypted at rest and decrypt with the space key',
    () async {
      final db = sqlite3.openInMemory();
      final key = randomBytes(32);
      final store = await LocalStore.open(db, key);
      await store.setLocal('rec-00000001', 'item', {
        'title': 'private idea',
      }, Hlc('0123456789abcdef'));

      final raw =
          db.select('SELECT value FROM fields').single['value'] as String;
      expect(raw, startsWith('v1.'));
      expect(raw, isNot(contains('private idea')));
      expect(
        (await store.getField('rec-00000001', 'title'))?.value,
        'private idea',
      );
      store.close();
    },
  );

  test(
    'legacy plaintext fields migrate atomically to encrypted values',
    () async {
      final db = sqlite3.openInMemory();
      db.execute('''
      CREATE TABLE fields (
        record_id TEXT NOT NULL, field TEXT NOT NULL, collection TEXT NOT NULL,
        value TEXT, hlc TEXT NOT NULL, PRIMARY KEY (record_id, field));
    ''');
      db.execute('INSERT INTO fields VALUES (?, ?, ?, ?, ?)', [
        'rec-00000001',
        'title',
        'item',
        '"legacy idea"',
        '1700000000000:00001:0123456789abcdef',
      ]);
      final store = await LocalStore.open(db, randomBytes(32));

      expect((await store.loadAll())['rec-00000001']?['title'], 'legacy idea');
      expect(
        db.select('SELECT value FROM fields').single['value'],
        isNot(contains('legacy idea')),
      );
      expect(store.meta('at_rest_version'), '1');
      store.close();
    },
  );

  test(
    'merging a legacy space encrypts its values with the account key',
    () async {
      final sourceDb = sqlite3.openInMemory();
      final source = LocalStore.openLegacy(sourceDb);
      sourceDb.execute('INSERT INTO fields VALUES (?, ?, ?, ?, ?)', [
        'rec-00000002',
        'title',
        'item',
        '"old offline idea"',
        '1700000000000:00001:0123456789abcdef',
      ]);
      final targetDb = sqlite3.openInMemory();
      final target = await LocalStore.open(targetDb, randomBytes(32));

      expect(await target.mergeFrom(source, Hlc('fedcba9876543210')), 1);
      expect(
        (await target.getField('rec-00000002', 'title'))?.value,
        'old offline idea',
      );
      expect(
        targetDb.select('SELECT value FROM fields').single['value'],
        isNot(contains('old offline idea')),
      );
      source.close();
      target.close();
    },
  );

  test(
    'attachment files are encrypted at rest and legacy files migrate on read',
    () async {
      final root = await Directory.systemTemp.createTemp('it_encrypted_files');
      final key = randomBytes(32);
      final space = await openSpace('account', key: key, baseDir: root.path);
      const data = [1, 2, 3, 4];
      await space.writeFile('outbox/new.bin', data);
      final storedFile = File('${root.path}/account/outbox/new.bin');
      final encrypted = await storedFile.readAsBytes();
      expect(String.fromCharCodes(encrypted.take(5)), 'ITF1:');
      expect(await space.readFile('outbox/new.bin'), data);

      final legacyFile = File('${root.path}/account/outbox/legacy.bin');
      await legacyFile.writeAsBytes(data);
      expect(await space.readFile('outbox/legacy.bin'), data);
      final migrated = await legacyFile.readAsBytes();
      expect(String.fromCharCodes(migrated.take(5)), 'ITF1:');

      await space.destroy();
      await root.delete(recursive: true);
    },
  );
}
