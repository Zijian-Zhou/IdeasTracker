// Reminders. Android: OS-scheduled notifications (fire even when the app is
// closed). Desktop: an in-process timer shows a toast while the app runs.

import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'models.dart' show Item, ItemStatus;
import 'repository.dart';

class Reminders {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  Repository? _repo;
  Timer? _timer;
  DateTime _lastCheck = DateTime.now();
  String _lastSignature = '';

  /// Called for reminders that fire while the app is open (in-app banner).
  void Function(Item item)? onFire;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'reminders',
      '提醒',
      channelDescription: 'IdeasTracker 截止与提醒',
      importance: Importance.high,
      priority: Priority.high,
    ),
    linux: LinuxNotificationDetails(),
    windows: WindowsNotificationDetails(),
  );

  Future<void> init() async {
    tzdata.initializeTimeZones();
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          linux: LinuxInitializationSettings(defaultActionName: '打开'),
          windows: WindowsInitializationSettings(
            appName: 'Ideas Tracker',
            appUserModelId: 'IdeasTracker.Desktop',
            guid: '6b0f8a3e-3d5c-4c3b-9a2f-1f6f3c6b9d21',
          ),
        ),
      );
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      }
      _ready = true;
    } catch (_) {
      _ready = false; // notifications unavailable; in-app banner still works
    }
  }

  void attach(Repository repo) {
    detach();
    _repo = repo;
    repo.addListener(_onChange);
    _lastCheck = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => _tick());
    _onChange();
  }

  void detach() {
    _repo?.removeListener(_onChange);
    _repo = null;
    _timer?.cancel();
    _lastSignature = '';
  }

  List<Item> _upcoming() {
    final now = DateTime.now();
    return (_repo?.activeItems ?? [])
        .where((i) => i.remindAt != null && i.remindAt!.isAfter(now) && i.status != ItemStatus.done)
        .toList()
      ..sort((a, b) => a.remindAt!.compareTo(b.remindAt!));
  }

  void _onChange() {
    if (!Platform.isAndroid || !_ready) return;
    final list = _upcoming().take(60).toList();
    final sig = list.map((i) => '${i.id}${i.remindAt}${i.title}').join('|');
    if (sig == _lastSignature) return;
    _lastSignature = sig;
    () async {
      await _plugin.cancelAll();
      for (final i in list) {
        await _plugin.zonedSchedule(
          id: i.id.hashCode & 0x7fffffff,
          title: '提醒：${i.title.isEmpty ? '(无标题)' : i.title}',
          body: i.dueAt == null ? null : '截止 ${_fmt(i.dueAt!)}',
          scheduledDate: tz.TZDateTime.from(i.remindAt!, tz.UTC),
          notificationDetails: _details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
    }();
  }

  void _tick() {
    final repo = _repo;
    if (repo == null) return;
    final now = DateTime.now();
    for (final i in repo.activeItems) {
      final r = i.remindAt;
      if (r == null || i.status == ItemStatus.done) continue;
      if (r.isAfter(_lastCheck) && !r.isAfter(now)) {
        onFire?.call(i);
        if (!Platform.isAndroid && _ready) {
          _plugin
              .show(
                id: i.id.hashCode & 0x7fffffff,
                title: '提醒：${i.title.isEmpty ? '(无标题)' : i.title}',
                body: i.dueAt == null ? null : '截止 ${_fmt(i.dueAt!)}',
                notificationDetails: _details,
              )
              .catchError((_) {});
        }
      }
    }
    _lastCheck = now;
  }

  static String _fmt(DateTime d) =>
      '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}
