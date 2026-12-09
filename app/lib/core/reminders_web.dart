// Reminders in the browser: no system notifications; while the page is open a
// timer checks every 20 s and shows an in-app banner via [onFire].

import 'dart:async';

import 'models.dart' show Item, ItemStatus;
import 'repository.dart';

class Reminders {
  Repository? _repo;
  Timer? _timer;
  DateTime _lastCheck = DateTime.now();

  void Function(Item item)? onFire;

  Future<void> init() async {}

  void attach(Repository repo) {
    detach();
    _repo = repo;
    _lastCheck = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => _tick());
  }

  void detach() {
    _repo = null;
    _timer?.cancel();
  }

  void _tick() {
    final repo = _repo;
    if (repo == null) return;
    final now = DateTime.now();
    for (final i in repo.activeItems) {
      final r = i.remindAt;
      if (r == null || i.status == ItemStatus.done) continue;
      if (r.isAfter(_lastCheck) && !r.isAfter(now)) onFire?.call(i);
    }
    _lastCheck = now;
  }
}
