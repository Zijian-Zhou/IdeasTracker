import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/repository.dart';
import 'common.dart';

/// Export / import entry points, shown from the home toolbar and from settings.
Future<void> showDataTransfer(BuildContext context, Repository repo) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  builder: (c) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ListTile(title: Text('导入 / 导出数据'), dense: true),
        ListTile(
          leading: const Icon(Icons.archive_outlined),
          title: const Text('导出完整备份（.zip）'),
          subtitle: const Text('全部条目、项目和附件，可在任意设备或账号导入'),
          onTap: () {
            Navigator.pop(c);
            exportBackup(context, repo);
          },
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('导出 Markdown'),
          subtitle: const Text('便于阅读和打印，不能导入'),
          onTap: () {
            Navigator.pop(c);
            _saveBytes(
              context,
              'ideas-${fmtDate(DateTime.now())}.md',
              Uint8List.fromList(utf8.encode(repo.exportMarkdown())),
              'text/markdown',
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.unarchive_outlined),
          title: const Text('导入备份'),
          subtitle: const Text('支持 .zip 备份和旧版 .json 导出，与现有数据合并'),
          onTap: () {
            Navigator.pop(c);
            importBackup(context, repo);
          },
        ),
        const SizedBox(height: 8),
      ],
    ),
  ),
);

Future<bool> _saveBytes(BuildContext context, String name, Uint8List bytes, String mime) async {
  try {
    final uri = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime, dialogTitle: '导出');
    if (uri == null) return false;
    if (context.mounted) toast(context, '已导出：$name');
    return true;
  } catch (e) {
    if (context.mounted) toast(context, '导出失败：$e');
    return false;
  }
}

Future<void> exportBackup(BuildContext context, Repository repo) async {
  toast(context, '正在打包备份…');
  final ({Uint8List bytes, int items, int attachments, List<String> missing}) r;
  try {
    r = await repo.exportBackup();
  } catch (e) {
    if (context.mounted) toast(context, '打包失败：$e');
    return;
  }
  if (!context.mounted) return;
  final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(RegExp('[-:T]'), '');
  final ok = await _saveBytes(context, 'ideas-backup-$stamp.zip', r.bytes, 'application/zip');
  if (!ok || !context.mounted || r.missing.isEmpty) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('部分附件未包含'),
      content: Text(
        '已导出 ${r.items} 个条目、${r.attachments} 个附件。\n\n'
        '以下附件不在本机且当前无法下载，未包含在备份中：\n${r.missing.join('\n')}',
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('知道了'))],
    ),
  );
}

Future<void> importBackup(BuildContext context, Repository repo) async {
  final f = await FilePicker.pickFile(dialogTitle: '选择备份文件', type: FileType.custom, allowedExtensions: ['zip', 'json']);
  if (f == null || !context.mounted) return;
  final go = await confirm(
    context,
    '导入「${f.name}」',
    '备份会与现有数据合并：\n'
        '· 备份里有、本机没有的条目会被添加；\n'
        '· 同一条目两边都有时，以备份中的内容为准（只改动不同的字段；已同步到云端的旧值可在历史版本中找回）；\n'
        '· 本机独有的条目和附件保持不变。',
    ok: '导入',
  );
  if (!go || !context.mounted) return;
  try {
    final r = await repo.importBackup(await f.readAsBytes());
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('导入完成'),
        content: Text(
          '新增 ${r.added} 个条目，更新 ${r.updated} 个，${r.unchanged} 个无变化；'
          '恢复附件 ${r.attachments} 个。',
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('好'))],
      ),
    );
  } catch (e) {
    if (context.mounted) toast(context, '导入失败：$e');
  }
}
