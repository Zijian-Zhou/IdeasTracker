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
  runApp(IdeasApp(reminders: reminders, initialSession: session));
}

class IdeasApp extends StatefulWidget {
  const IdeasApp({super.key, required this.reminders, this.initialSession});
  final Reminders reminders;
  final Session? initialSession;

  @override
  State<IdeasApp> createState() => _IdeasAppState();
}

class _IdeasAppState extends State<IdeasApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  Repository? _repo;
  bool _loading = true;
  Session? _expired; // set when re-login is required

  @override
  void initState() {
    super.initState();
    widget.reminders.onFire = (item) => _messenger.currentState?.showSnackBar(SnackBar(
          content: Text('⏰ 提醒：${item.title.isEmpty ? '(无标题)' : item.title}'),
          duration: const Duration(seconds: 10),
        ));
    if (widget.initialSession != null) {
      _open(widget.initialSession!);
    } else {
      _loading = false;
    }
  }

  Future<void> _open(Session s) async {
    setState(() => _loading = true);
    final old = _repo;
    final repo = await Repository.open(s);
    repo.onAuthLost = () {
      if (mounted) setState(() => _expired = repo.session);
    };
    old?.dispose();
    widget.reminders.attach(repo);
    repo.start();
    setState(() {
      _repo = repo;
      _expired = null;
      _loading = false;
    });
  }

  Future<void> _logout() async {
    final repo = _repo;
    if (repo == null) return;
    if (repo.pendingCount > 0) await repo.syncNow();
    await AuthService.logout(repo.session);
    await SessionStore.clear();
    widget.reminders.detach();
    setState(() => _repo = null);
    repo.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget home;
    if (_loading) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (_repo == null) {
      home = LoginPage(onLoggedIn: _open);
    } else if (_expired != null) {
      home = LoginPage(
        initialServer: _expired!.serverUrl,
        initialUser: _expired!.username,
        onLoggedIn: _open,
      );
    } else {
      home = HomePage(onLogout: _logout);
    }

    final app = MaterialApp(
      title: '科研 Ideas',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messenger,
      theme: ThemeData(colorSchemeSeed: const Color(projectColorsSeed), useMaterial3: true),
      darkTheme: ThemeData(
          colorSchemeSeed: const Color(projectColorsSeed), brightness: Brightness.dark, useMaterial3: true),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );
    return _repo == null ? app : ChangeNotifierProvider.value(value: _repo!, child: app);
  }
}

const projectColorsSeed = 0xFF3F51B5;
