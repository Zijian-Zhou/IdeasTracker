import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import 'common.dart';

enum _Mode { login, register, recover }

class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.onLoggedIn,
    this.onOffline,
    this.onCancel,
    this.initialServer,
    this.initialUser,
  });

  final void Function(Session) onLoggedIn;

  /// Shown as "use without an account" when provided.
  final VoidCallback? onOffline;

  /// Shown as "back" when the login screen was opened from offline mode.
  final VoidCallback? onCancel;
  final String? initialServer;
  final String? initialUser;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  _Mode _mode = _Mode.login;
  late final _server = TextEditingController(text: widget.initialServer ?? 'http://localhost:8000');
  late final _user = TextEditingController(text: widget.initialUser ?? '');
  final _pw = TextEditingController();
  final _pw2 = TextEditingController();
  final _recovery = TextEditingController();
  bool _busy = false;
  bool _showPw = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialServer == null) {
      SessionStore.lastServer().then((v) {
        if (v != null && mounted) _server.text = v;
      });
    }
  }

  String? _validate() {
    final u = _user.text.trim();
    if (!RegExp(r'^[A-Za-z0-9_.\-]{3,64}$').hasMatch(u)) {
      return '用户名需为 3-64 位字母、数字或 _ . -';
    }
    if (!_server.text.trim().startsWith(RegExp(r'https?://'))) return '服务器地址需以 http:// 或 https:// 开头';
    if (_mode != _Mode.login) {
      if (_pw.text.length < 8) return '密码至少 8 位';
      if (_pw.text != _pw2.text) return '两次输入的密码不一致';
    }
    if (_mode == _Mode.recover && _recovery.text.trim().isEmpty) return '请输入恢复密钥';
    return null;
  }

  Future<void> _submit() async {
    final err = _validate();
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final server = _server.text.trim().replaceAll(RegExp(r'/+$'), '');
    final user = _user.text.trim();
    try {
      Session s;
      switch (_mode) {
        case _Mode.login:
          s = await AuthService.login(server, user, _pw.text);
        case _Mode.register:
          final r = await AuthService.register(server, user, _pw.text);
          if (!mounted) return;
          await _showRecoveryKey(r.recoveryKey);
          s = r.session;
        case _Mode.recover:
          s = await AuthService.recover(server, user, _recovery.text, _pw.text);
          if (mounted) toast(context, '密码已重置');
      }
      await SessionStore.setLastServer(server);
      await SessionStore.save(s);
      widget.onLoggedIn(s);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showRecoveryKey(String key) async {
    var saved = false;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('请保存恢复密钥'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('数据是端到端加密的，服务器无法帮你找回密码。\n'
                  '忘记密码时，只能用下面的恢复密钥重置。它只显示这一次。'),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(c).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(key,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 15, height: 1.5)),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                icon: const Icon(Icons.copy),
                label: const Text('复制'),
                onPressed: () => Clipboard.setData(ClipboardData(text: key)),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: saved,
                onChanged: (v) => set(() => saved = v == true),
                title: const Text('我已妥善保存恢复密钥'),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: saved ? () => Navigator.pop(c) : null,
              child: const Text('继续'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.science_outlined, size: 56, color: theme.colorScheme.primary),
                  const SizedBox(height: 8),
                  Text('科研 Ideas', textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
                  Text('端到端加密 · 多端同步',
                      textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 24),
                  SegmentedButton<_Mode>(
                    segments: const [
                      ButtonSegment(value: _Mode.login, label: Text('登录')),
                      ButtonSegment(value: _Mode.register, label: Text('注册')),
                      ButtonSegment(value: _Mode.recover, label: Text('找回')),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (s) => setState(() {
                      _mode = s.first;
                      _error = null;
                    }),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _server,
                    decoration: const InputDecoration(
                        labelText: '服务器地址', prefixIcon: Icon(Icons.dns_outlined)),
                    keyboardType: TextInputType.url,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _user,
                    decoration:
                        const InputDecoration(labelText: '用户名', prefixIcon: Icon(Icons.person_outline)),
                    autofillHints: const [AutofillHints.username],
                  ),
                  if (_mode == _Mode.recover) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _recovery,
                      decoration: const InputDecoration(
                          labelText: '恢复密钥', prefixIcon: Icon(Icons.key_outlined)),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _pw,
                    obscureText: !_showPw,
                    decoration: InputDecoration(
                      labelText: _mode == _Mode.recover ? '新密码' : '密码',
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: IconButton(
                        icon: Icon(_showPw ? Icons.visibility_off : Icons.visibility),
                        onPressed: () => setState(() => _showPw = !_showPw),
                      ),
                    ),
                    autofillHints: [
                      _mode == _Mode.login ? AutofillHints.password : AutofillHints.newPassword
                    ],
                    onSubmitted: (_) => _mode == _Mode.login ? _submit() : null,
                  ),
                  if (_mode != _Mode.login) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _pw2,
                      obscureText: !_showPw,
                      decoration: const InputDecoration(
                          labelText: '确认密码', prefixIcon: Icon(Icons.lock_outline)),
                      onSubmitted: (_) => _submit(),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _busy
                          ? const SizedBox(
                              height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text(switch (_mode) {
                              _Mode.login => '登录',
                              _Mode.register => '注册并创建加密密钥',
                              _Mode.recover => '用恢复密钥重置密码',
                            }),
                    ),
                  ),
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('正在派生加密密钥（Argon2id），需要几秒…', textAlign: TextAlign.center),
                    ),
                  if (widget.onCancel != null) ...[
                    const SizedBox(height: 8),
                    Text('登录后会询问是否把本机离线数据合并到账号并同步。',
                        textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                    TextButton.icon(
                      onPressed: _busy ? null : widget.onCancel,
                      icon: const Icon(Icons.arrow_back),
                      label: const Text('返回离线使用'),
                    ),
                  ],
                  if (widget.onOffline != null) ...[
                    const SizedBox(height: 16),
                    const Row(children: [
                      Expanded(child: Divider()),
                      Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('或')),
                      Expanded(child: Divider()),
                    ]),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : widget.onOffline,
                      icon: const Icon(Icons.phonelink_off),
                      label: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 10),
                        child: Text('不登录，仅在本机离线使用'),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('数据只保存在这台设备上；以后随时可以登录，把数据同步到云端。',
                        textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
