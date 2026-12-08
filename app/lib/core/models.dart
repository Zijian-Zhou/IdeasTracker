import 'local_store.dart';

const collItem = 'item';
const collProject = 'project';

enum ItemStatus {
  idea('idea', '想法'),
  active('active', '进行中'),
  done('done', '已完成'),
  shelved('shelved', '搁置');

  const ItemStatus(this.key, this.label);
  final String key;
  final String label;

  static ItemStatus of(Object? v) => ItemStatus.values.firstWhere((s) => s.key == v, orElse: () => ItemStatus.idea);
}

enum Priority {
  none(0, '无'),
  low(1, '低'),
  medium(2, '中'),
  high(3, '高');

  const Priority(this.value, this.label);
  final int value;
  final String label;

  static Priority of(Object? v) => Priority.values.firstWhere((p) => p.value == v, orElse: () => Priority.none);
}

class Subtask {
  Subtask(this.id, this.text, this.done);
  final String id;
  final String text;
  final bool done;

  factory Subtask.fromJson(Map m) => Subtask('${m['id']}', '${m['text'] ?? ''}', m['done'] == true);
  Map<String, Object?> toJson() => {'id': id, 'text': text, 'done': done};
  Subtask copyWith({String? text, bool? done}) => Subtask(id, text ?? this.text, done ?? this.done);
}

class LinkRef {
  LinkRef(this.title, this.url);
  final String title;
  final String url;

  factory LinkRef.fromJson(Map m) => LinkRef('${m['title'] ?? ''}', '${m['url'] ?? ''}');
  Map<String, Object?> toJson() => {'title': title, 'url': url};
}

class AttachmentRef {
  AttachmentRef(this.blobId, this.name, this.mime, this.size);
  final String blobId;
  final String name;
  final String mime;
  final int size;

  factory AttachmentRef.fromJson(Map m) =>
      AttachmentRef('${m['blob_id']}', '${m['name'] ?? ''}', '${m['mime'] ?? ''}', (m['size'] as num?)?.toInt() ?? 0);
  Map<String, Object?> toJson() => {'blob_id': blobId, 'name': name, 'mime': mime, 'size': size};
}

List<T> _list<T>(Object? v, T Function(Map) f) => v is List
    ? [
        for (final e in v)
          if (e is Map) f(e),
      ]
    : <T>[];

DateTime? _date(Object? v) => v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;

/// Read-only view over a record's fields.
class Item {
  Item(this.rec);
  final RecordData rec;

  String get id => rec.id;
  String get title => (rec['title'] as String?) ?? '';
  String get body => (rec['body'] as String?) ?? '';
  ItemStatus get status => ItemStatus.of(rec['status']);
  Priority get priority => Priority.of(rec['priority']);
  List<String> get tags => (rec['tags'] is List) ? [for (final t in rec['tags'] as List) '$t'] : [];
  String? get projectId => rec['project_id'] as String?;
  DateTime? get dueAt => _date(rec['due_at']);
  DateTime? get remindAt => _date(rec['remind_at']);
  List<Subtask> get subtasks => _list(rec['subtasks'], Subtask.fromJson);
  List<LinkRef> get links => _list(rec['links'], LinkRef.fromJson);
  List<AttachmentRef> get attachments => _list(rec['attachments'], AttachmentRef.fromJson);
  DateTime get createdAt => _date(rec['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(rec.updatedAt);
  DateTime get updatedAt => DateTime.fromMillisecondsSinceEpoch(rec.updatedAt);
  DateTime? get deletedAt => _date(rec['deleted_at']);
  bool get inTrash => rec['deleted_at'] != null;
  bool get purged => rec['purged'] == true;

  Map<String, Object?> toJson() => {'id': id, for (final e in rec.fields.entries) e.key: e.value.value};
}

class Project {
  Project(this.rec);
  final RecordData rec;

  String get id => rec.id;
  String get name => (rec['name'] as String?) ?? '未命名项目';
  int get color => (rec['color'] as num?)?.toInt() ?? 0xFF5C6BC0;
  bool get deleted => rec['deleted_at'] != null || rec['purged'] == true;
}

/// Field names a user may edit on an item (used by import and history restore).
const itemFields = {
  'title',
  'body',
  'status',
  'priority',
  'tags',
  'project_id',
  'due_at',
  'remind_at',
  'subtasks',
  'links',
  'attachments',
  'created_at',
  'deleted_at',
  'purged',
};

const fieldLabels = {
  'title': '标题',
  'body': '正文',
  'status': '状态',
  'priority': '优先级',
  'tags': '标签',
  'project_id': '项目',
  'due_at': '截止日期',
  'remind_at': '提醒时间',
  'subtasks': '子任务',
  'links': '参考链接',
  'attachments': '附件',
  'created_at': '创建时间',
  'deleted_at': '删除时间',
  'purged': '永久删除',
  'name': '名称',
  'color': '颜色',
};
