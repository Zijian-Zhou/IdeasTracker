import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';

final _dateFmt = DateFormat('yyyy-MM-dd');
final _dateTimeFmt = DateFormat('yyyy-MM-dd HH:mm');

String fmtDate(DateTime d) => _dateFmt.format(d);
String fmtDateTime(DateTime d) => _dateTimeFmt.format(d);

String fmtRelative(DateTime d) {
  final diff = DateTime.now().difference(d);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  return fmtDate(d);
}

String fmtSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

Color statusColor(ItemStatus s, ColorScheme cs) => switch (s) {
      ItemStatus.idea => Colors.amber.shade700,
      ItemStatus.active => cs.primary,
      ItemStatus.done => Colors.green.shade600,
      ItemStatus.shelved => Colors.grey,
    };

IconData statusIcon(ItemStatus s) => switch (s) {
      ItemStatus.idea => Icons.lightbulb_outline,
      ItemStatus.active => Icons.play_circle_outline,
      ItemStatus.done => Icons.check_circle,
      ItemStatus.shelved => Icons.pause_circle_outline,
    };

Color priorityColor(Priority p) => switch (p) {
      Priority.high => Colors.red.shade600,
      Priority.medium => Colors.orange.shade700,
      Priority.low => Colors.blue.shade400,
      Priority.none => Colors.grey,
    };

const projectColors = [
  0xFF5C6BC0, 0xFF26A69A, 0xFFEF5350, 0xFFFFA726, 0xFF8D6E63,
  0xFFAB47BC, 0xFF42A5F5, 0xFF66BB6A, 0xFF78909C, 0xFFEC407A,
];

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
}

Future<bool> confirm(BuildContext context, String title, String body, {String ok = '确定'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}

Future<String?> promptText(BuildContext context, String title,
    {String initial = '', String hint = ''}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(c, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('确定')),
      ],
    ),
  );
}

/// A text field bound to a model value: shows remote updates when not being
/// edited, and commits local edits after a short pause or on focus loss.
class BoundTextField extends StatefulWidget {
  const BoundTextField({
    super.key,
    required this.value,
    required this.onCommit,
    this.decoration,
    this.style,
    this.maxLines = 1,
    this.minLines,
    this.autofocus = false,
  });

  final String value;
  final ValueChanged<String> onCommit;
  final InputDecoration? decoration;
  final TextStyle? style;
  final int? maxLines;
  final int? minLines;
  final bool autofocus;

  @override
  State<BoundTextField> createState() => _BoundTextFieldState();
}

class _BoundTextFieldState extends State<BoundTextField> {
  late final TextEditingController _ctl = TextEditingController(text: widget.value);
  final _focus = FocusNode();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(BoundTextField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _ctl.text != widget.value) _ctl.text = widget.value;
  }

  void _commit() {
    _timer?.cancel();
    if (_ctl.text != widget.value) widget.onCommit(_ctl.text);
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_ctl.text != widget.value) {
      // Commit after the frame: the tree is locked during dispose.
      final text = _ctl.text, cb = widget.onCommit;
      Future.microtask(() => cb(text));
    }
    _focus.dispose();
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _ctl,
        focusNode: _focus,
        autofocus: widget.autofocus,
        decoration: widget.decoration,
        style: widget.style,
        maxLines: widget.maxLines,
        minLines: widget.minLines,
        onChanged: (_) {
          _timer?.cancel();
          _timer = Timer(const Duration(milliseconds: 600), _commit);
        },
      );
}
