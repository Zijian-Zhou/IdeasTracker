import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/repository.dart';
import '../core/session.dart';
import 'common.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.onLogout});
  final Future<void> Function() onLogout;

  Future<void> _save(BuildContext context, String name, String content, String mime) async {
    try {
      final uri = await FilePicker.saveFile(
        fileName: name,
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: mime,
        dialogTitle: '导出',
      );
      if (uri != null && context.mounted) toast(context, '已导出');
    } catch (e) {
      if (context.mounted) toast(context, '导出失败：$e');
    }
  }

  Future<void> _changePassword(BuildContext context, Repository repo) async {
    final old = TextEditingController(), p1 = TextEditingController(), p2 = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('修改密码'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: old, obscureText: true, decoration: const InputDecoration(labelText: '当前密码')),
          TextField(controller: p1, obscureText: true, decoration: const InputDecoration(labelText: '新密码（至少 8 位）')),
          TextField(controller: p2, obscureText: true, decoration: const InputDecoration(labelText: '确认新密码')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('修改')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    if (p1.text.length < 8 || p1.text != p2.text) {
      toast(context, '新密码至少 8 位且两次一致');
      return;
    }
    toast(context, '正在重新加密数据密钥…');
    try {
      final s = await AuthService.changePassword(repo.api, repo.session!, old.text, p1.text);
      repo.session = s;
      repo.api.tokens = s.tokens;
      await SessionStore.save(s);
      if (context.mounted) toast(context, '密码已修改，其他设备需要重新登录');
    } catch (e) {
      if (context.mounted) toast(context, '修改失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    final s = repo.session;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          if (s == null) ...[
            const ListTile(
              leading: Icon(Icons.phonelink_off),
              title: Text('离线模式'),
              subtitle: Text('数据只保存在本机，没有备份到云端。'),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: const Text('登录 / 注册以开启同步'),
              subtitle: Text('登录后可把本机的 ${repo.activeItems.length} 个条目加密合并到账号'),
              onTap: () {
                Navigator.of(context).popUntil((r) => r.isFirst);
                repo.onRequestLogin?.call();
              },
            ),
          ] else ...[          ListTile(
            leading: const Icon(Icons.person_outline),
            title: Text(s.username),
            subtitle: Text(s.serverUrl),
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('立即同步'),
            subtitle: Text([
              switch (repo.syncState) {
                SyncState.idle => '已同步',
                SyncState.syncing => '同步中',
                SyncState.offline => '离线',
                SyncState.error => '出错：${repo.syncMessage}',
                SyncState.authLost => '需要重新登录',
              },
              if (repo.lastSyncAt != null) '上次 ${fmtDateTime(repo.lastSyncAt!)}',
              '待上传 ${repo.pendingCount} 项',
            ].join(' · ')),
            onTap: repo.syncNow,
          ),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('同步策略'),
            subtitle: Text('打开 / 回到前台时同步；修改后 2 秒内只上传变化的字段；'
                '前台每 45 秒用版本号 + 哈希检查是否最新。所有内容在本机加密后才上传。'),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.password),
            title: const Text('修改密码'),
            subtitle: const Text('仅重新包装数据密钥，数据无需重新加密'),
            onTap: () => _changePassword(context, repo),
          ),
          ],
          const Divider(),
          ListTile(
            leading: const Icon(Icons.data_object),
            title: const Text('导出 JSON（完整备份，可导入）'),
            onTap: () => _save(context, 'ideas-export-${DateTime.now().millisecondsSinceEpoch}.json',
                repo.exportJson(), 'application/json'),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('导出 Markdown（便于阅读）'),
            onTap: () => _save(context, 'ideas-${fmtDate(DateTime.now())}.md', repo.exportMarkdown(), 'text/markdown'),
          ),
          ListTile(
            leading: const Icon(Icons.upload_file),
            title: const Text('导入 JSON'),
            subtitle: const Text('同 ID 的条目会被覆盖为文件中的内容'),
            onTap: () async {
              final f = await FilePicker.pickFile(
                  dialogTitle: '选择导出的 JSON', type: FileType.custom, allowedExtensions: ['json']);
              if (f == null) return;
              try {
                final n = repo.importJson(utf8.decode(await f.readAsBytes()));
                if (context.mounted) toast(context, '已导入 $n 个条目');
              } catch (e) {
                if (context.mounted) toast(context, '导入失败：$e');
              }
            },
          ),
          if (s != null) const Divider(),
          if (s != null) ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('退出登录', style: TextStyle(color: Colors.red)),
            subtitle: repo.pendingCount > 0 ? Text('还有 ${repo.pendingCount} 项修改未上传！') : null,
            onTap: () async {
              final msg = repo.pendingCount > 0
                  ? '还有 ${repo.pendingCount} 项修改未上传，退出后本机数据仍保留，重新登录后会继续同步。'
                  : '退出后需要重新输入密码。本机数据会保留。';
              if (await confirm(context, '退出登录', msg, ok: '退出')) {
                if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                await onLogout();
              }
            },
          ),
        ],
      ),
    );
  }
}
