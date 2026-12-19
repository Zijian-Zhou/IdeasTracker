import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/reminders.dart';
import 'core/repository.dart';
import 'core/session.dart';
import 'ui/home_page.dart';
import 'ui/login_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final reminders = Reminders();
  await reminders.init();
  final session = await SessionStore.load();
  final offline =
      !kIsWeb && session == null && await SessionStore.offlineMode();
  runApp(
    IdeasApp(
      reminders: reminders,
      initialSession: session,
      startOffline: offline,
    ),
  );
}

class IdeasApp extends StatefulWidget {
  const IdeasApp({
    super.key,
    required this.reminders,
    this.initialSession,
    this.startOffline = false,
  });
  final Reminders reminders;
  final Session? initialSession;
  final bool startOffline;

  @override
  State<IdeasApp> createState() => _IdeasAppState();
}

class _IdeasAppState extends State<IdeasApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  // A fresh navigator per screen: a reused navigator would keep showing the old `home`.
  var _nav = GlobalKey<NavigatorState>();
  String _screen = '';
  Repository? _repo;
  bool _loading = true;
  bool _loginRequested = false; // offline user opened the login screen
  Session? _expired; // set when re-login is required
  String? _fatal; // error while opening local data

  @override
  void initState() {
    super.initState();
    widget.reminders.onFire = (item) => _messenger.currentState?.showSnackBar(
      SnackBar(
        content: Text('⏰ 提醒：${item.title.isEmpty ? '(无标题)' : item.title}'),
        duration: const Duration(seconds: 10),
      ),
    );
    if (widget.initialSession != null) {
      _open(widget.initialSession);
    } else if (widget.startOffline) {
      _open(null);
    } else {
      _loading = false;
    }
  }

  /// Opens an account space ([s] != null) or the offline-only space.
  Future<void> _open(Session? s) async {
    try {
      await _openInner(s);
    } catch (e, st) {
      debugPrint('open failed: $e $st');
      if (mounted) {
        setState(() {
          _loading = false;
          _fatal = '$e';
        });
      }
    }
  }

  Future<void> _openInner(Session? s) async {
    final old = _repo;
    final wasOffline = old?.isOffline ?? false;
    widget.reminders.detach();
    setState(() {
      _loading = true;
      _repo = null; // take it out of the widget tree before disposing
    });
    if (old != null) {
      await WidgetsBinding.instance.endOfFrame;
      old.dispose(); // must close the offline DB before it can be merged
    }

    await SessionStore.setOfflineMode(s == null);
    final repo = await Repository.open(s);
    repo.onAuthLost = () {
      if (mounted) setState(() => _expired = repo.session);
    };
    repo.onRequestLogin = () => setState(() => _loginRequested = true);

    var merged = 0;
    if (s != null) {
      final count = await Repository.offlineItemCount();
      if (count > 0 && await _askMerge(count, wasOffline)) {
        merged = await repo.absorbOfflineSpace();
      }
    }

    widget.reminders.attach(repo);
    repo.start();
    setState(() {
      _repo = repo;
      _expired = null;
      _loginRequested = false;
      _loading = false;
    });
    if (merged > 0) {
      _messenger.currentState?.showSnackBar(
        const SnackBar(content: Text('离线数据已合并，正在上传到云端…')),
      );
    }
  }

  Future<bool> _askMerge(int count, bool wasOffline) async {
    var ctx = _nav.currentContext;
    if (ctx == null) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return false;
      ctx = _nav.currentContext;
    }
    if (ctx == null) {
      if (kIsWeb) throw StateError('无法安全迁移旧版网页离线数据');
      return wasOffline;
    }
    if (!ctx.mounted) return false;
    final dialogContext = ctx;
    final r = await showDialog<bool>(
      context: dialogContext,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('合并离线数据？'),
        content: Text(
          kIsWeb
              ? '检测到旧版网页离线数据（$count 条记录或附件）。网页端现在必须登录使用；请将旧数据合并到当前账号。合并后数据会加密存储并进入同步队列，旧离线副本会清除。'
              : '本机离线模式下有 $count 个条目。\n\n'
                    '合并后它们会加密并同步到当前账号，离线空间随之清空。'
                    '同一字段两边都改过时，保留较新的修改。',
        ),
        actions: [
          if (!kIsWeb)
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('暂不合并（保留在本机）'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(kIsWeb ? '合并并清除旧副本' : '合并并同步'),
          ),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _logout() async {
    final repo = _repo;
    final s = repo?.session;
    if (repo == null || s == null) return;
    if (repo.pendingCount > 0) await repo.syncNow();
    await AuthService.logout(s);
    await SessionStore.clear();
    await SessionStore.setOfflineMode(false);
    widget.reminders.detach();
    setState(() => _repo = null);
    await WidgetsBinding.instance.endOfFrame;
    repo.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget home;
    if (_fatal != null) {
      home = Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48, color: Colors.red),
                const SizedBox(height: 12),
                const Text('打开本地数据失败'),
                const SizedBox(height: 8),
                SelectableText(_fatal!, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => setState(() => _fatal = null),
                  child: const Text('返回'),
                ),
              ],
            ),
          ),
        ),
      );
    } else if (_loading) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (_repo == null) {
      home = LoginPage(
        onLoggedIn: _open,
        onOffline: kIsWeb ? null : () => _open(null),
      );
    } else if (_loginRequested) {
      home = LoginPage(
        onLoggedIn: _open,
        onCancel: kIsWeb ? null : () => setState(() => _loginRequested = false),
      );
    } else if (_expired != null) {
      home = LoginPage(
        initialServer: _expired!.serverUrl,
        initialUser: _expired!.username,
        onLoggedIn: _open,
      );
    } else {
      home = HomePage(onLogout: _logout);
    }

    final screen = _fatal != null
        ? 'fatal'
        : _loading
        ? 'loading'
        : _repo == null
        ? 'login'
        : _loginRequested
        ? 'login-from-offline'
        : _expired != null
        ? 'expired'
        : 'home-${_repo!.isOffline}';
    if (screen != _screen) {
      _screen = screen;
      _nav = GlobalKey<NavigatorState>();
    }

    final app = MaterialApp(
      key: ValueKey(screen),
      title: 'IdeasTracker',
      debugShowCheckedModeBanner: false,
      navigatorKey: _nav,
      scaffoldMessengerKey: _messenger,
      theme: ThemeData(
        colorSchemeSeed: const Color(projectColorsSeed),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(projectColorsSeed),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );
    return _repo == null
        ? app
        : ChangeNotifierProvider.value(value: _repo!, child: app);
  }
}

const projectColorsSeed = 0xFF3F51B5;
