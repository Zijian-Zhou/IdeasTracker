import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ideas_tracker/core/crypto.dart';
import 'package:ideas_tracker/core/repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('backup zip round-trips items, projects and attachments; re-import is a no-op', () async {
    final root = await Directory.systemTemp.createTemp('it_backup');
    final src = await Repository.open(
      null,
      baseDir: '${root.path}/src',
      offlineKey: randomBytes(32),
    );
    final pid = await src.createProject('扩散模型', 0xFF5C6BC0);
    final id = await src.createItem(title: '想法 A', projectId: pid);
    await src.updateItem(id, {
      'body': r'公式 $E=mc^2$',
      'tags': ['生成模型'],
    });
    final payload = Uint8List.fromList(List.generate(3000, (i) => i % 256));
    await src.addAttachment(id, '图.png', 'image/png', payload);
    await src.createItem(title: '想法 B');

    final backup = await src.exportBackup();
    expect(backup.items, 2);
    expect(backup.attachments, 1);
    expect(backup.missing, isEmpty);

    // Importing a backup into the device it came from changes nothing, even
    // for items that never had attachments (missing field vs. empty list).
    final srcPending = src.pendingCount;
    final self = await src.importBackup(backup.bytes);
    expect((self.added, self.updated, self.unchanged), (0, 0, 2));
    expect(src.pendingCount, srcPending);

    // Import into an empty space (another device / account).
    final dst = await Repository.open(
      null,
      baseDir: '${root.path}/dst',
      offlineKey: randomBytes(32),
    );
    final r = await dst.importBackup(backup.bytes);
    expect((r.added, r.updated, r.unchanged, r.attachments), (2, 0, 0, 1));
    final a = dst.item(id)!;
    expect(a.title, '想法 A');
    expect(a.body, r'公式 $E=mc^2$');
    expect(a.tags, ['生成模型']);
    expect(dst.project(a.projectId)?.name, '扩散模型');
    expect(await dst.attachmentBytes(a.attachments.single), payload);

    // Importing the same backup again changes nothing.
    final pending = dst.pendingCount;
    final again = await dst.importBackup(backup.bytes);
    expect(
      (again.added, again.updated, again.unchanged, again.attachments),
      (0, 0, 2, 0),
    );
    expect(dst.pendingCount, pending);

    // A local edit made after the backup is overwritten field-by-field, while a
    // locally added attachment survives.
    await dst.updateItem(id, {'title': '本机改过'});
    await dst.addAttachment(
      id,
      'new.pdf',
      'application/pdf',
      Uint8List.fromList([1, 2, 3]),
    );
    final third = await dst.importBackup(backup.bytes);
    expect(third.updated, 1);
    expect(dst.item(id)!.title, '想法 A');
    expect(
      dst.item(id)!.attachments.map((x) => x.name),
      containsAll(['图.png', 'new.pdf']),
    );

    src.dispose();
    dst.dispose();
  });
}
