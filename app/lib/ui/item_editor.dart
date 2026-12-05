import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../core/models.dart';
import '../core/repository.dart';
import 'common.dart';
import 'history_page.dart';

class ItemEditor extends StatefulWidget {
  const ItemEditor({super.key, required this.itemId, this.onClosed});
  final String itemId;
  final VoidCallback? onClosed;

  @override
  State<ItemEditor> createState() => _ItemEditorState();
}

class _ItemEditorState extends State<ItemEditor> {
  bool _preview = false;
  final _tagCtl = TextEditingController();
  final _subCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final it = context.read<Repository>().item(widget.itemId);
    _preview = it != null && it.body.isNotEmpty;
  }

  @override
  void dispose() {
    _tagCtl.dispose();
    _subCtl.dispose();
    super.dispose();
  }

  Repository get _repo => context.read<Repository>();
  void _set(Map<String, Object?> v) => _repo.updateItem(widget.itemId, v);

  Future<DateTime?> _pickDateTime(DateTime? initial, {bool withTime = true}) async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: initial ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 10),
    );
    if (d == null || !mounted) return null;
    if (!withTime) return DateTime(d.year, d.month, d.day, 23, 59);
    final t = await showTimePicker(
      context: context,
      initialTime: initial != null ? TimeOfDay.fromDateTime(initial) : const TimeOfDay(hour: 9, minute: 0),
    );
    if (t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<void> _addAttachment(Item it) async {
    final f = await FilePicker.pickFile(dialogTitle: '选择附件');
    if (f == null) return;
    final size = await f.length() ?? 0;
    if (size > 50 * 1024 * 1024) {
      if (mounted) toast(context, '附件不能超过 50 MB');
      return;
    }
    final bytes = await f.readAsBytes();
    final ext = (f.extension ?? '').toLowerCase();
    final mime = switch (ext) {
      'pdf' => 'application/pdf',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => 'application/octet-stream',
    };
    await _repo.addAttachment(it.id, f.name, mime, bytes);
    if (mounted) toast(context, '已加密添加：${f.name}');
  }

  Future<void> _openAttachment(AttachmentRef a) async {
    try {
      toast(context, '正在打开 ${a.name}…');
      final file = await _repo.attachmentFile(a);
      final r = await OpenFilex.open(file.path);
      if (r.type != ResultType.done && mounted) toast(context, '无法打开：${r.message}');
    } catch (e) {
      if (mounted) toast(context, '打开失败：$e');
    }
  }

  Future<void> _addLink(Item it) async {
    final title = TextEditingController();
    final url = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('添加参考链接'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: url,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'URL / DOI', hintText: 'https://arxiv.org/abs/...')),
          TextField(controller: title, decoration: const InputDecoration(labelText: '标题（可选）')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('添加')),
        ],
      ),
    );
    if (ok != true || url.text.trim().isEmpty) return;
    var u = url.text.trim();
    if (RegExp(r'^10\.\d{4,}/').hasMatch(u)) u = 'https://doi.org/$u';
    if (!u.contains('://')) u = 'https://$u';
    _set({
      'links': [...it.links.map((l) => l.toJson()), LinkRef(title.text.trim(), u).toJson()]
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<Repository>();
    final it = repo.item(widget.itemId);
    if (it == null) return const Center(child: Text('条目不存在或已被删除'));
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final readOnly = it.inTrash;

    Widget section(String title, IconData icon, {Widget? action}) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 6),
          child: Row(children: [
            Icon(icon, size: 18, color: cs.primary),
            const SizedBox(width: 6),
            Text(title, style: theme.textTheme.titleSmall),
            const Spacer(),
            if (action != null && !readOnly) action,
          ]),
        );

    return AbsorbPointer(
      absorbing: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 110), // room for the FAB,
        children: [
          if (readOnly)
            MaterialBanner(
              content: Text('此条目在回收站中（${fmtDateTime(it.deletedAt!)} 删除）'),
              actions: [
                TextButton(onPressed: () => repo.restoreFromTrash(it.id), child: const Text('恢复')),
                TextButton(
                  onPressed: () async {
                    if (await confirm(context, '永久删除', '永久删除后无法恢复，附件也会被删除。', ok: '永久删除')) {
                      repo.purge(it.id);
                      widget.onClosed?.call();
                    }
                  },
                  child: const Text('永久删除'),
                ),
              ],
            ),
          IgnorePointer(
            ignoring: readOnly,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BoundTextField(
                  value: it.title,
                  onCommit: (v) => _set({'title': v}),
                  style: theme.textTheme.headlineSmall,
                  decoration: const InputDecoration(hintText: '标题', border: InputBorder.none),
                  maxLines: null,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SegmentedButton<ItemStatus>(
                      showSelectedIcon: false,
                      segments: [
                        for (final s in ItemStatus.values)
                          ButtonSegment(
                              value: s,
                              label: Text(s.label),
                              icon: Icon(statusIcon(s), size: 16, color: statusColor(s, cs))),
                      ],
                      selected: {it.status},
                      onSelectionChanged: (s) => _set({'status': s.first.key}),
                    ),
                    DropdownButton<Priority>(
                      value: it.priority,
                      underline: const SizedBox(),
                      items: [
                        for (final p in Priority.values)
                          DropdownMenuItem(
                            value: p,
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.flag, size: 16, color: priorityColor(p)),
                              const SizedBox(width: 4),
                              Text('优先级：${p.label}'),
                            ]),
                          ),
                      ],
                      onChanged: (p) => _set({'priority': p!.value}),
                    ),
                    DropdownButton<String?>(
                      value: repo.project(it.projectId)?.id,
                      underline: const SizedBox(),
                      hint: const Text('无项目'),
                      items: [
                        const DropdownMenuItem(value: null, child: Text('无项目')),
                        for (final p in repo.projects)
                          DropdownMenuItem(
                            value: p.id,
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.folder, size: 16, color: Color(p.color)),
                              const SizedBox(width: 4),
                              Text(p.name),
                            ]),
                          ),
                      ],
                      onChanged: (v) => _set({'project_id': v}),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  _DateChip(
                    icon: Icons.event,
                    label: it.dueAt == null ? '截止日期' : '截止 ${fmtDate(it.dueAt!)}',
                    color: it.dueAt != null && it.dueAt!.isBefore(DateTime.now()) && it.status != ItemStatus.done
                        ? Colors.red
                        : null,
                    onTap: () async {
                      final d = await _pickDateTime(it.dueAt, withTime: false);
                      if (d != null) _set({'due_at': d.millisecondsSinceEpoch});
                    },
                    onClear: it.dueAt == null ? null : () => _set({'due_at': null}),
                  ),
                  _DateChip(
                    icon: Icons.alarm,
                    label: it.remindAt == null ? '提醒' : '提醒 ${fmtDateTime(it.remindAt!)}',
                    onTap: () async {
                      final d = await _pickDateTime(it.remindAt);
                      if (d != null) _set({'remind_at': d.millisecondsSinceEpoch});
                    },
                    onClear: it.remindAt == null ? null : () => _set({'remind_at': null}),
                  ),
                ]),
                section('标签', Icons.sell_outlined),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final t in it.tags)
                      InputChip(
                        label: Text(t),
                        onDeleted: () => _set({'tags': [for (final x in it.tags) if (x != t) x]}),
                      ),
                    SizedBox(
                      width: 180,
                      child: Autocomplete<String>(
                        optionsBuilder: (v) => repo.allTags
                            .where((t) => !it.tags.contains(t) && t.contains(v.text.trim()) && v.text.isNotEmpty),
                        onSelected: (t) {
                          _set({'tags': [...it.tags, t]});
                        },
                        fieldViewBuilder: (c, ctl, focus, submit) => TextField(
                          controller: ctl,
                          focusNode: focus,
                          decoration: const InputDecoration(hintText: '+ 添加标签', isDense: true),
                          onSubmitted: (v) {
                            final t = v.trim().replaceAll('#', '');
                            if (t.isNotEmpty && !it.tags.contains(t)) _set({'tags': [...it.tags, t]});
                            ctl.clear();
                            focus.requestFocus();
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                section('正文', Icons.notes,
                    action: SegmentedButton<bool>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(visualDensity: VisualDensity.compact),
                      segments: const [
                        ButtonSegment(value: false, label: Text('编辑'), icon: Icon(Icons.edit, size: 16)),
                        ButtonSegment(value: true, label: Text('预览'), icon: Icon(Icons.visibility, size: 16)),
                      ],
                      selected: {_preview},
                      onSelectionChanged: (s) => setState(() => _preview = s.first),
                    )),
                if (_preview || readOnly)
                  GestureDetector(
                    onDoubleTap: readOnly ? null : () => setState(() => _preview = false),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 80),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        border: Border.all(color: cs.outlineVariant),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: it.body.isEmpty
                          ? Text('（空）双击开始编辑', style: theme.textTheme.bodySmall)
                          : SelectionArea(
                              child: GptMarkdown(
                                it.body,
                                useDollarSignsForLatex: true,
                                onLinkTap: (url, _) => launchUrl(Uri.parse(url)),
                              ),
                            ),
                    ),
                  )
                else
                  BoundTextField(
                    value: it.body,
                    onCommit: (v) => _set({'body': v}),
                    maxLines: null,
                    minLines: 8,
                    style: const TextStyle(fontFamily: 'monospace', height: 1.4),
                    decoration: const InputDecoration(
                      hintText: '支持 Markdown 和 LaTeX：行内 \$E=mc^2\$，独立公式 \$\$\\int_0^1 f(x)dx\$\$',
                      border: OutlineInputBorder(),
                    ),
                  ),
                section('子任务', Icons.checklist,
                    action: it.subtasks.isEmpty
                        ? null
                        : Text('${it.subtasks.where((s) => s.done).length}/${it.subtasks.length}')),
                for (final s in it.subtasks)
                  Row(children: [
                    Checkbox(
                      value: s.done,
                      onChanged: (v) => _set({
                        'subtasks': [for (final x in it.subtasks) (x.id == s.id ? x.copyWith(done: v) : x).toJson()]
                      }),
                    ),
                    Expanded(
                      child: BoundTextField(
                        value: s.text,
                        decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                        style: s.done ? const TextStyle(decoration: TextDecoration.lineThrough) : null,
                        onCommit: (v) {
                          final cur = _repo.item(it.id)?.subtasks ?? [];
                          _set({'subtasks': [for (final x in cur) (x.id == s.id ? x.copyWith(text: v) : x).toJson()]});
                        },
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => _set({'subtasks': [for (final x in it.subtasks) if (x.id != s.id) x.toJson()]}),
                    ),
                  ]),
                TextField(
                  controller: _subCtl,
                  decoration: const InputDecoration(
                      hintText: '+ 添加子任务（回车）', isDense: true, prefixIcon: Icon(Icons.add, size: 18)),
                  onSubmitted: (v) {
                    if (v.trim().isEmpty) return;
                    _set({
                      'subtasks': [
                        ...it.subtasks.map((x) => x.toJson()),
                        Subtask(const Uuid().v4(), v.trim(), false).toJson(),
                      ]
                    });
                    _subCtl.clear();
                  },
                ),
                section('参考链接', Icons.link,
                    action: TextButton.icon(
                        onPressed: () => _addLink(it), icon: const Icon(Icons.add), label: const Text('添加'))),
                for (final l in it.links)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.public, size: 20),
                    title: Text(l.title.isEmpty ? l.url : l.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: l.title.isEmpty ? null : Text(l.url, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => launchUrl(Uri.parse(l.url), mode: LaunchMode.externalApplication),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => _set({'links': [for (final x in it.links) if (x != l) x.toJson()]}),
                    ),
                  ),
                section('附件（端到端加密）', Icons.attach_file,
                    action: TextButton.icon(
                        onPressed: () => _addAttachment(it), icon: const Icon(Icons.add), label: const Text('添加'))),
                for (final a in it.attachments)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                        a.mime.startsWith('image/')
                            ? Icons.image_outlined
                            : a.mime == 'application/pdf'
                                ? Icons.picture_as_pdf_outlined
                                : Icons.insert_drive_file_outlined,
                        size: 20),
                    title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(fmtSize(a.size)),
                    onTap: () => _openAttachment(a),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () async {
                        if (await confirm(context, '删除附件', '删除「${a.name}」？')) {
                          repo.removeAttachment(it.id, a.blobId);
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const Divider(),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('创建 ${fmtDateTime(it.createdAt)} · 修改 ${fmtDateTime(it.updatedAt)}',
                  style: theme.textTheme.bodySmall),
              TextButton.icon(
                icon: const Icon(Icons.history),
                label: const Text('历史版本'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ChangeNotifierProvider.value(
                      value: repo, child: HistoryPage(itemId: it.id)),
                )),
              ),
              if (!readOnly)
                TextButton.icon(
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('移到回收站'),
                  style: TextButton.styleFrom(foregroundColor: cs.error),
                  onPressed: () {
                    repo.moveToTrash(it.id);
                    toast(context, '已移到回收站');
                    widget.onClosed?.call();
                  },
                ),
            ],
          ),
          if (Platform.isAndroid) const SizedBox(height: 60),
        ],
      ),
    );
  }
}

class _DateChip extends StatelessWidget {
  const _DateChip({required this.icon, required this.label, required this.onTap, this.onClear, this.color});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  final Color? color;

  @override
  Widget build(BuildContext context) => InputChip(
        avatar: Icon(icon, size: 18, color: color),
        label: Text(label, style: color == null ? null : TextStyle(color: color)),
        onPressed: onTap,
        onDeleted: onClear,
      );
}
