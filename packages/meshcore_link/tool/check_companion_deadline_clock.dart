import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:meshcore_link/src/transport/companion_deadline.dart';

const _clock = ProcessCompanionDeadlineClock();
typedef _Request = ({
  SendPort replies,
  int earliest,
  int cutoff,
  int laterCutoff,
});
typedef _Sample = ({int received, int observedExpiry});

Future<void> main() async {
  final replies = ReceivePort();
  final exits = ReceivePort();
  final earliest = _clock.now().inMicroseconds;
  final cutoff = earliest + const Duration(seconds: 1).inMicroseconds;
  final laterCutoff = earliest + const Duration(minutes: 2).inMicroseconds;
  Isolate? worker;
  var naturalExit = false;
  try {
    worker = await Isolate.spawn(_sample, (
      replies: replies.sendPort,
      earliest: earliest,
      cutoff: cutoff,
      laterCutoff: laterCutoff,
    ), onExit: exits.sendPort);
    final [response, _] = await Future.wait([replies.first, exits.first])
        .timeout(const Duration(seconds: 5));
    naturalExit = true;
    final sample = response as _Sample;
    final received = _clock.now().inMicroseconds;
    if (earliest <= 0 ||
        sample.received < earliest ||
        sample.received >= cutoff ||
        sample.observedExpiry < sample.received ||
        sample.observedExpiry < cutoff ||
        received < sample.observedExpiry ||
        received >= laterCutoff) {
      throw StateError(
        'Isolate clock readings do not share a monotonic domain.',
      );
    }
    print(
      jsonEncode({
        'productSnapshot': const bool.fromEnvironment('dart.vm.product'),
        'rootBeforeSpawnMicros': earliest,
        'workerReceivedMicros': sample.received,
        'transferredCutoffMicros': cutoff,
        'workerObservedExpiryMicros': sample.observedExpiry,
        'rootReceivedMicros': received,
        'workerExited': true,
      }),
    );
  } finally {
    if (!naturalExit) worker?.kill(priority: Isolate.immediate);
    replies.close();
    exits.close();
  }
}

void _sample(_Request request) {
  final received = _clock.now().inMicroseconds;
  if (received < request.earliest || received >= request.laterCutoff) {
    throw StateError('Worker could not compare the root clock readings.');
  }
  void observe() {
    final now = _clock.now().inMicroseconds;
    final remaining = request.cutoff - now;
    if (remaining > 0) {
      _clock.schedule(Duration(microseconds: remaining), observe);
      return;
    }
    request.replies.send((received: received, observedExpiry: now));
  }

  observe();
}
