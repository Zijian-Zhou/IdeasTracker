import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../core/repository.dart';
import 'common.dart';

/// Per-record change history from the server changelog, decrypted locally.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.itemId});
  final String itemId;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late Future<List<HistoryEntry>> _future = _load();

  Future<List<HistoryEntry>> _load() {
    final repo = context.read<Repository>();
    return repo.isOffline ? Future.value(const []) : repo.history(widget.itemId);
  }

  String? _field;

  String _describe(String field, Object? v) {
    if (v == null) return '（空）';
    if ((field.endsWith('_at')) && v is num) {
      return fmtDateTime(DateTime.fromMillisecondsSinceEpoch(v.toInt()));
    }
    if (field == 'status') return ItemStatus.of(v).label;
    if (field == 'priority') return Priority.of(v).label;
    if (field == 'project_id') return context.read<Repository>().project('$v')?.name ?? '$v';
    if (field == 'tags' && v is List) return v.map((t) => '#$t').join(' ');
    if (field == 'subtasks' && v is List) {
      return v.map((s) => '${s['done'] == true ? '☑' : '☐'} ${s['text']}').join('\n');
    }
    if (field == 'links' && v is List) return v.map((l) => l['url']).join('\n');
    if (field == 'attachments' && v is List) return v.map((a) => a['name']).join('\n');
    if (v is String) return v;
    return jsonEncode(v);
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    final current = repo.item(widget.itemId);
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史版本'),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: () => setState(() => _future = _load()))],
      ),
      body: FutureBuilder<List<HistoryEntry>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('无法获取历史（需要联网）：${snap.error}'));
          }
          if (repo.isOffline) {
            return const Center(child: Text('历史版本保存在云端，登录并同步后可查看和恢复。'));
          }
          final all = snap.data!;
          if (all.isEmpty) return const Center(child: Text('暂无已同步的历史记录'));
          final fields = all.map((e) => e.field).toSet().toList()..sort();
          final list = _field == null ? all : all.where((e) => e.field == _field).toList();
          return Column(
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('全部字段'),
                      selected: _field == null,
                      onSelected: (_) => setState(() => _field = null),
                    ),
                    for (final f in fields)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: ChoiceChip(
                          label: Text(fieldLabels[f] ?? f),
                          selected: _field == f,
                          onSelected: (_) => setState(() => _field = f),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.separated(
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final e = list[i];
                    final isCurrent = current?.rec.fields[e.field]?.hlc == e.hlc;
                    return ListTile(
                      title: Row(
                        children: [
                          Text(fieldLabels[e.field] ?? e.field, style: const TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(width: 8),
                          Text(fmtDateTime(e.time), style: Theme.of(context).textTheme.bodySmall),
                          if (isCurrent) ...[
                            const SizedBox(width: 8),
                            const Chip(label: Text('当前'), visualDensity: VisualDensity.compact),
                          ],
                        ],
                      ),
                      subtitle: Text(_describe(e.field, e.value), maxLines: 6, overflow: TextOverflow.ellipsis),
                      trailing: isCurrent || e.field == 'purged'
                          ? null
                          : TextButton(
                              child: const Text('恢复'),
                              onPressed: () async {
                                if (await confirm(
                                  context,
                                  '恢复历史值',
                                  '把「${fieldLabels[e.field] ?? e.field}」恢复为 ${fmtDateTime(e.time)} 的版本？',
                                )) {
                                  repo.restoreField(widget.itemId, e.field, e.value);
                                  if (context.mounted) toast(context, '已恢复');
                                }
                              },
                            ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
