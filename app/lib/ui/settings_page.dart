import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/repository.dart';
import '../core/session.dart';
import 'common.dart';
import 'data_transfer.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.onLogout});
  final Future<void> Function() onLogout;

  Future<void> _changePassword(BuildContext context, Repository repo) async {
    final old = TextEditingController(), p1 = TextEditingController(), p2 = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('修改密码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: old,
              obscureText: true,
              decoration: const InputDecoration(labelText: '当前密码'),
            ),
            TextField(
              controller: p1,
              obscureText: true,
              decoration: const InputDecoration(labelText: '新密码（至少 8 位）'),
            ),
            TextField(
              controller: p2,
              obscureText: true,
              decoration: const InputDecoration(labelText: '确认新密码'),
            ),
          ],
        ),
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

  Future<void> _regenerateRecoveryKey(BuildContext context, Repository repo) async {
    final pw = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('重新生成恢复密钥'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('会生成一个新的恢复密钥，旧的恢复密钥立即失效。请输入当前密码确认。'),
            TextField(
              controller: pw,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: '当前密码'),
              onSubmitted: (_) => Navigator.pop(c, true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('生成')),
        ],
      ),
    );
    if (ok != true || pw.text.isEmpty || !context.mounted) return;
    toast(context, '正在生成…');
    try {
      final key = await AuthService.regenerateRecoveryKey(repo.api, repo.session!, pw.text);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      await showRecoveryKeyDialog(context, key, intro: '新的恢复密钥已生效，旧的恢复密钥不能再使用。忘记密码时，只能用它重置密码。它只显示这一次。');
    } catch (e) {
      if (context.mounted) toast(context, '生成失败：$e');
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
          ] else ...[
            ListTile(leading: const Icon(Icons.person_outline), title: Text(s.username), subtitle: Text(s.serverUrl)),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('立即同步'),
              subtitle: Text(
                [
                  switch (repo.syncState) {
                    SyncState.idle => '已同步',
                    SyncState.syncing => '同步中',
                    SyncState.offline => '离线',
                    SyncState.error => '出错：${repo.syncMessage}',
                    SyncState.authLost => '需要重新登录',
                  },
                  if (repo.lastSyncAt != null) '上次 ${fmtDateTime(repo.lastSyncAt!)}',
                  '待上传 ${repo.pendingCount} 项',
                ].join(' · '),
              ),
              onTap: repo.syncNow,
            ),
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('同步策略'),
              subtitle: Text(
                '打开 / 回到前台时同步；修改后 2 秒内只上传变化的字段；'
                '前台每 45 秒用版本号 + 哈希检查是否最新。所有内容在本机加密后才上传。',
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.password),
              title: const Text('修改密码'),
              subtitle: const Text('仅重新包装数据密钥，数据无需重新加密'),
              onTap: () => _changePassword(context, repo),
            ),
            ListTile(
              leading: const Icon(Icons.key_outlined),
              title: const Text('重新生成恢复密钥'),
              subtitle: const Text('忘了或弄丢了恢复密钥时使用；旧的恢复密钥会失效'),
              onTap: () => _regenerateRecoveryKey(context, repo),
            ),
          ],
          const Divider(),
          ListTile(
            leading: const Icon(Icons.import_export),
            title: const Text('导入 / 导出数据'),
            subtitle: const Text('完整备份（含附件）、Markdown 导出、从备份恢复'),
            onTap: () => showDataTransfer(context, repo),
          ),
          if (s != null) const Divider(),
          if (s != null)
            ListTile(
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
