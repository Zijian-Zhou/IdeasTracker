import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../core/repository.dart';
import 'common.dart';
import 'data_transfer.dart';
import 'item_editor.dart';
import 'settings_page.dart';

enum FilterKind { all, upcoming, status, project, tag, trash }

class Filter {
  const Filter(this.kind, [this.arg]);
  final FilterKind kind;
  final String? arg;

  @override
  bool operator ==(Object other) =>
      other is Filter && other.kind == kind && other.arg == arg;
  @override
  int get hashCode => Object.hash(kind, arg);
}

enum SortKind {
  updated('最近修改'),
  created('创建时间'),
  due('截止日期'),
  priority('优先级');

  const SortKind(this.label);
  final String label;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.onLogout});
  final Future<void> Function() onLogout;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Filter _filter = const Filter(FilterKind.all);
  SortKind _sort = SortKind.updated;
  bool _hideDone = false;
  String _query = '';
  String? _selected;
  bool _selectedIsNew = false; // open the just-created item in edit mode
  final _scaffold = GlobalKey<ScaffoldState>();

  String _title(Repository repo) => switch (_filter.kind) {
    FilterKind.all => '全部',
    FilterKind.upcoming => '近期截止',
    FilterKind.status => ItemStatus.of(_filter.arg).label,
    FilterKind.project => repo.project(_filter.arg)?.name ?? '项目',
    FilterKind.tag => '#${_filter.arg}',
    FilterKind.trash => '回收站',
  };

  List<Item> _items(Repository repo) {
    var list = _filter.kind == FilterKind.trash
        ? repo.trashedItems
        : repo.activeItems;
    final now = DateTime.now();
    list = list.where((i) {
      switch (_filter.kind) {
        case FilterKind.status:
          if (i.status.key != _filter.arg) return false;
        case FilterKind.project:
          if (i.projectId != _filter.arg) return false;
        case FilterKind.tag:
          if (!i.tags.contains(_filter.arg)) return false;
        case FilterKind.upcoming:
          if (i.dueAt == null || i.status == ItemStatus.done) return false;
          if (i.dueAt!.isAfter(now.add(const Duration(days: 14)))) return false;
        default:
          break;
      }
      if (_hideDone &&
          _filter.kind != FilterKind.status &&
          i.status == ItemStatus.done) {
        return false;
      }
      if (_query.isNotEmpty) {
        final q = _query.toLowerCase();
        return i.title.toLowerCase().contains(q) ||
            i.body.toLowerCase().contains(q) ||
            i.tags.any((t) => t.toLowerCase().contains(q));
      }
      return true;
    }).toList();
    if (_filter.kind == FilterKind.trash) return list;
    final sort = _filter.kind == FilterKind.upcoming ? SortKind.due : _sort;
    int cmp(Item a, Item b) => switch (sort) {
      SortKind.updated => b.updatedAt.compareTo(a.updatedAt),
      SortKind.created => b.createdAt.compareTo(a.createdAt),
      SortKind.due => (a.dueAt ?? DateTime(9999)).compareTo(
        b.dueAt ?? DateTime(9999),
      ),
      SortKind.priority =>
        b.priority.value.compareTo(a.priority.value) != 0
            ? b.priority.value.compareTo(a.priority.value)
            : b.updatedAt.compareTo(a.updatedAt),
    };
    return list..sort(cmp);
  }

  Future<void> _newItem(Repository repo, bool wide) async {
    final id = await repo.createItem(
      projectId: _filter.kind == FilterKind.project ? _filter.arg : null,
      status: _filter.kind == FilterKind.status
          ? ItemStatus.of(_filter.arg)
          : null,
    );
    if (_filter.kind == FilterKind.tag)
      await repo.updateItem(id, {
        'tags': [_filter.arg],
      });
    if (_filter.kind == FilterKind.trash)
      setState(() => _filter = const Filter(FilterKind.all));
    _open(id, wide, isNew: true);
  }

  void _open(String id, bool wide, {bool isNew = false}) {
    if (wide) {
      setState(() {
        _selected = id;
        _selectedIsNew = isNew;
      });
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(isNew ? '新建' : '详情')),
            body: ItemEditor(
              itemId: id,
              startEditing: isNew,
              floatingBottom: 16,
              onClosed: () => Navigator.of(context).maybePop(),
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1100;
    final medium = width >= 760;
    final items = _items(repo);
    if (_selected != null && repo.item(_selected!) == null) _selected = null;

    final sidebar = _Sidebar(
      filter: _filter,
      onSelect: (f) {
        setState(() => _filter = f);
        if (!medium) Navigator.of(context).maybePop();
      },
    );

    final list = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            decoration: const InputDecoration(
              hintText: '搜索标题、正文、标签',
              prefixIcon: Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => setState(() => _query = v.trim()),
          ),
        ),
        if (_filter.kind == FilterKind.trash && items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(
                  '${items.length} 项',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const Spacer(),
                TextButton.icon(
                  icon: const Icon(Icons.delete_forever),
                  label: const Text('清空回收站'),
                  onPressed: () async {
                    if (await confirm(
                      context,
                      '清空回收站',
                      '将永久删除 ${items.length} 项（包括附件），不可恢复。',
                      ok: '永久删除',
                    )) {
                      await repo.emptyTrash();
                    }
                  },
                ),
              ],
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    _filter.kind == FilterKind.trash
                        ? '回收站是空的'
                        : '还没有条目，点击右下角新建',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) => _ItemTile(
                    item: items[i],
                    selected: wide && items[i].id == _selected,
                    onTap: () => _open(items[i].id, wide),
                  ),
                ),
        ),
      ],
    );

    return Scaffold(
      key: _scaffold,
      drawer: medium ? null : Drawer(child: SafeArea(child: sidebar)),
      appBar: AppBar(
        title: Row(
          children: [
            Image.asset('assets/logo.png', width: 28, height: 28),
            const SizedBox(width: 12),
            Flexible(
              child: Text(_title(repo), overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '导入 / 导出数据',
            icon: const Icon(Icons.import_export),
            onPressed: () => showDataTransfer(context, repo),
          ),
          PopupMenuButton<String>(
            tooltip: '排序与筛选',
            icon: const Icon(Icons.sort),
            onSelected: (v) => setState(() {
              if (v == 'hide_done') {
                _hideDone = !_hideDone;
              } else {
                _sort = SortKind.values.byName(v);
              }
            }),
            itemBuilder: (_) => [
              for (final s in SortKind.values)
                CheckedPopupMenuItem(
                  value: s.name,
                  checked: _sort == s,
                  child: Text(s.label),
                ),
              const PopupMenuDivider(),
              CheckedPopupMenuItem(
                value: 'hide_done',
                checked: _hideDone,
                child: const Text('隐藏已完成'),
              ),
            ],
          ),
          const SyncIndicator(),
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ChangeNotifierProvider.value(
                  value: repo,
                  child: SettingsPage(onLogout: widget.onLogout),
                ),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async => _newItem(repo, wide),
        icon: const Icon(Icons.add),
        label: const Text('新建'),
      ),
      body: Row(
        children: [
          if (medium) SizedBox(width: 240, child: sidebar),
          if (medium) const VerticalDivider(width: 1),
          if (wide)
            SizedBox(width: 400, child: list)
          else
            Expanded(child: list),
          if (wide) const VerticalDivider(width: 1),
          if (wide)
            Expanded(
              child: _selected == null
                  ? const Center(child: Text('选择一个条目查看或编辑'))
                  : ItemEditor(
                      key: ValueKey(_selected),
                      itemId: _selected!,
                      startEditing: _selectedIsNew,
                      onClosed: () => setState(() => _selected = null),
                    ),
            ),
        ],
      ),
    );
  }
}

class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    if (repo.isOffline) {
      return TextButton.icon(
        onPressed: repo.onRequestLogin,
        icon: const Icon(Icons.phonelink_off, size: 18),
        label: const Text('离线模式 · 登录同步'),
      );
    }
    final pending = repo.pendingCount;
    final (IconData icon, String tip, Color? color) = switch (repo.syncState) {
      SyncState.syncing => (Icons.sync, '同步中…', null),
      SyncState.offline => (
        Icons.cloud_off,
        repo.syncMessage ?? '离线',
        Colors.orange,
      ),
      SyncState.error => (
        Icons.sync_problem,
        '同步失败：${repo.syncMessage}',
        Colors.red,
      ),
      SyncState.authLost => (
        Icons.lock_clock,
        repo.syncMessage ?? '需要重新登录',
        Colors.red,
      ),
      SyncState.idle =>
        pending > 0
            ? (Icons.cloud_upload_outlined, '$pending 项修改待上传', null)
            : (
                Icons.cloud_done_outlined,
                repo.lastSyncAt == null
                    ? '已同步'
                    : '已同步 · ${fmtRelative(repo.lastSyncAt!)}',
                Colors.green,
              ),
    };
    return IconButton(
      tooltip: '$tip（点击立即同步）',
      icon: repo.syncState == SyncState.syncing
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon, color: color),
      onPressed: repo.syncNow,
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.filter, required this.onSelect});
  final Filter filter;
  final ValueChanged<Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    final active = repo.activeItems;
    Widget tile(
      Filter f,
      IconData icon,
      String label, {
      int? count,
      Color? color,
      Widget? trailing,
    }) => ListTile(
      dense: true,
      selected: filter == f,
      leading: Icon(icon, color: color, size: 20),
      title: Text(label, overflow: TextOverflow.ellipsis),
      trailing: trailing ?? (count == null ? null : Text('$count')),
      onTap: () => onSelect(f),
    );
    Widget header(String t, {Widget? action}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          Text(t, style: Theme.of(context).textTheme.labelLarge),
          const Spacer(),
          if (action != null) action,
        ],
      ),
    );

    final cs = Theme.of(context).colorScheme;
    return ListView(
      children: [
        tile(
          const Filter(FilterKind.all),
          Icons.inbox_outlined,
          '全部',
          count: active.length,
        ),
        tile(
          const Filter(FilterKind.upcoming),
          Icons.event_outlined,
          '近期截止（14 天）',
          count: active
              .where(
                (i) =>
                    i.dueAt != null &&
                    i.status != ItemStatus.done &&
                    i.dueAt!.isBefore(
                      DateTime.now().add(const Duration(days: 14)),
                    ),
              )
              .length,
        ),
        header('状态'),
        for (final s in ItemStatus.values)
          tile(
            Filter(FilterKind.status, s.key),
            statusIcon(s),
            s.label,
            color: statusColor(s, cs),
            count: active.where((i) => i.status == s).length,
          ),
        header(
          '项目',
          action: IconButton(
            tooltip: '新建项目',
            icon: const Icon(Icons.add, size: 20),
            onPressed: () async {
              final name = await promptText(context, '新建项目', hint: '项目 / 课题名称');
              if (name != null && name.trim().isNotEmpty) {
                await repo.createProject(
                  name.trim(),
                  projectColors[repo.projects.length % projectColors.length],
                );
              }
            },
          ),
        ),
        for (final p in repo.projects)
          tile(
            Filter(FilterKind.project, p.id),
            Icons.folder,
            p.name,
            color: Color(p.color),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${active.where((i) => i.projectId == p.id).length}'),
                PopupMenuButton<String>(
                  iconSize: 18,
                  onSelected: (v) async {
                    if (v == 'rename') {
                      final n = await promptText(
                        context,
                        '重命名项目',
                        initial: p.name,
                      );
                      if (n != null && n.trim().isNotEmpty)
                        await repo.updateProject(p.id, {'name': n.trim()});
                    } else if (v == 'color') {
                      final c = await showDialog<int>(
                        context: context,
                        builder: (c) => SimpleDialog(
                          title: const Text('选择颜色'),
                          children: [
                            Wrap(
                              alignment: WrapAlignment.center,
                              children: [
                                for (final col in projectColors)
                                  IconButton(
                                    icon: Icon(
                                      Icons.circle,
                                      color: Color(col),
                                      size: 32,
                                    ),
                                    onPressed: () => Navigator.pop(c, col),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      );
                      if (c != null)
                        await repo.updateProject(p.id, {'color': c});
                    } else if (v == 'delete' &&
                        context.mounted &&
                        await confirm(context, '删除项目', '条目不会被删除，只是移出该项目。')) {
                      await repo.deleteProject(p.id);
                      if (filter.arg == p.id)
                        onSelect(const Filter(FilterKind.all));
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('重命名')),
                    PopupMenuItem(value: 'color', child: Text('颜色')),
                    PopupMenuItem(value: 'delete', child: Text('删除项目')),
                  ],
                ),
              ],
            ),
          ),
        if (repo.allTags.isNotEmpty) header('标签'),
        for (final t in repo.allTags)
          tile(
            Filter(FilterKind.tag, t),
            Icons.tag,
            t,
            count: active.where((i) => i.tags.contains(t)).length,
          ),
        const Divider(),
        tile(
          const Filter(FilterKind.trash),
          Icons.delete_outline,
          '回收站',
          count: repo.trashedItems.length,
        ),
      ],
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    required this.item,
    required this.selected,
    required this.onTap,
  });
  final Item item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final repo = context.read<Repository>();
    final cs = Theme.of(context).colorScheme;
    final p = repo.project(item.projectId);
    final subs = item.subtasks;
    final due = item.dueAt;
    final overdue =
        due != null &&
        due.isBefore(DateTime.now()) &&
        item.status != ItemStatus.done;
    final small = Theme.of(context).textTheme.bodySmall;

    return ListTile(
      selected: selected,
      onTap: onTap,
      leading: IconButton(
        tooltip: item.status == ItemStatus.done ? '标记为进行中' : '标记为完成',
        icon: Icon(
          statusIcon(item.status),
          color: statusColor(item.status, cs),
        ),
        onPressed: item.inTrash
            ? null
            : () => repo.updateItem(item.id, {
                'status': item.status == ItemStatus.done
                    ? ItemStatus.active.key
                    : ItemStatus.done.key,
              }),
      ),
      title: Row(
        children: [
          if (item.priority != Priority.none)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(
                Icons.flag,
                size: 16,
                color: priorityColor(item.priority),
              ),
            ),
          Expanded(
            child: Text(
              item.title.isEmpty ? '(无标题)' : item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: item.status == ItemStatus.done
                  ? const TextStyle(
                      decoration: TextDecoration.lineThrough,
                      color: Colors.grey,
                    )
                  : null,
            ),
          ),
        ],
      ),
      subtitle: Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (p != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.folder, size: 13, color: Color(p.color)),
                const SizedBox(width: 2),
                Text(p.name, style: small),
              ],
            ),
          if (due != null)
            Text(
              '截止 ${fmtDate(due)}',
              style: small?.copyWith(color: overdue ? Colors.red : null),
            ),
          if (subs.isNotEmpty)
            Text(
              '☑ ${subs.where((s) => s.done).length}/${subs.length}',
              style: small,
            ),
          if (item.attachments.isNotEmpty)
            Text('📎 ${item.attachments.length}', style: small),
          for (final t in item.tags.take(4))
            Text('#$t', style: small?.copyWith(color: cs.primary)),
          Text(
            item.inTrash
                ? '删除于 ${fmtRelative(item.deletedAt!)}'
                : fmtRelative(item.updatedAt),
            style: small,
          ),
        ],
      ),
    );
  }
}
