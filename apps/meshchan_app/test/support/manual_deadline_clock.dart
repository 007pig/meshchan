import 'dart:async';

import 'package:meshcore_link/meshcore_link.dart';

class ManualDeadlineClock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 1);
  final _timers = <_ManualTimer>[];

  @override
  Duration now() => current;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    final timer = _ManualTimer(current + delay, callback);
    _timers.add(timer);
    return timer;
  }

  bool get hasActiveTimers => _timers.any((timer) => timer.isActive);

  void fireDue() {
    for (final timer in _timers.toList()) {
      if (timer.isActive && current >= timer.cutoff) timer.fire();
    }
  }

  void fireFirst() => _timers.firstWhere((timer) => timer.isActive).fire();
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.cutoff, this.callback);
  final Duration cutoff;
  final void Function() callback;

  @override
  bool isActive = true;
  @override
  int tick = 0;

  void fire() {
    cancel();
    tick++;
    callback();
  }

  @override
  void cancel() => isActive = false;
}
