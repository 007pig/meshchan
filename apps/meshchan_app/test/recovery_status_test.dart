import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshcore_link/meshcore_link.dart';

import 'support/manual_deadline_clock.dart';

// Delay the first positive observation until the third choice, then deliver
// a duplicate after its replacement. An unbounded clearance is invalid.
void _entry(WorkerBootstrap boot) {
  final port = ReceivePort();
  final generation = boot.generation;
  final send = boot.events.send;
  send(WorkerHello(generation, port.sendPort));
  final state = RuntimeSnapshot(
    generation: generation,
    phase: RuntimePhase.ready,
    sequence: 17,
    restrictions: const {DeviceRestriction.ownership},
    reviewAvailable: true,
  );
  send(SnapshotEvent(generation, state));
  RecoveryObservation? first;
  port.listen((message) {
    switch (message) {
      case ObserveRecovery():
        final observation = RecoveryObservation(
          generation,
          message.sequence,
          message.id,
          const {},
          const Duration(seconds: 2),
        );
        first ??= observation;
        if (message.id == 3) {
          send(first);
          send(
            RecoveryObservation(
              generation,
              16,
              message.id,
              const {},
              const Duration(seconds: 1),
            ),
          );
          send(RecoveryObservation(generation, 17, message.id, const {}, null));
          send(
            RecoveryObservation(generation, 17, message.id, const {
              DeviceRestriction.expired,
            }, null),
          );
        }
        if (message.id == 4) {
          send(observation);
          send(first);
        }
      case RequestEnvelope(request: ShutdownRuntime()):
        send(
          ReleaseReport(
            generation,
            message.id,
            RuntimeSnapshot(generation: generation, phase: RuntimePhase.closed),
            true,
          ),
        );
      case ReleaseAcknowledged():
        port.close();
    }
  });
}

void main() {
  test('A-B-A discards old observations and expires at equality without a timer callback', () async {
    final clock = ManualDeadlineClock();
    final runtime = RuntimeController(
      entry: _entry,
      bleClock: clock,
      resolveDirectory: () async => 'unused',
    );
    await runtime.start();
    addTearDown(() async {
      expect((await runtime.shutdown()).canExit, isTrue);
    });
    final a = TcpTarget(host: 'owned.invalid', port: 1);
    final b = UsbSerialTarget(portPath: 'owned');
    void choose(ConnectionTarget target, int choice) =>
        runtime.observeRecovery(target, source: null, selection: choice);
    Set<DeviceRestriction> holds(int choice) =>
        runtime.recoveryFor(a, source: null, selection: choice);
    choose(a, 1);
    choose(a, 1);
    choose(b, 2);
    choose(a, 3);
    await runtime.changes.first;
    expect(holds(3), contains(DeviceRestriction.expired));
    choose(a, 4);
    await runtime.changes.first;
    expect(holds(4), isEmpty);
    expect(holds(3), contains(DeviceRestriction.ownership));
    clock.current += const Duration(seconds: 2);
    expect(holds(4), contains(DeviceRestriction.expired));
    final changed = runtime.changes.first;
    clock.fireDue();
    await changed;
    expect(clock.hasActiveTimers, isFalse);
    expect(runtime.deviceIntentCount, 0);
    expect(runtime.pendingCount, 0);
  });
}
