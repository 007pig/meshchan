import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../tool/device_fixture.dart';
import '../tool/diagnostic_fixture.dart' show diagnosticRequest;

void main() {
  test('one oversized run cannot displace unrelated history', () {
    final ledger = DeviceAttempts(7);
    final target = TcpTarget(host: 'owned.invalid', port: 4321);
    DeviceAttempt admit(int id) => ledger.admit(
      StartRecordedDiagnostic(id, target, diagnosticRequest(respond: true)),
      envelope: id,
      lease: id,
    );
    final first = admit(1);
    final large = admit(2);
    const count = DeviceAttempts.historyCommandLimit + 1;
    for (var n = 0; n < count; n++) {
      large.link.reserve(0x0a)
        ..dispatch()
        ..written()
        ..reply(rejected: false, attributable: false)
        ..finish(success: true);
    }
    large.link.resources[LinkResource.lease] = ReleaseState.released;
    expect(ledger.latest, same(large));
    expect(ledger.historyIncomplete, isFalse);
    final current = admit(3);
    expect(ledger.retained, [first, current]);
    expect(ledger.summarizedHolds[target]!.unresolvedCount, count);
    expect(ledger.summarizedHolds[target]!.attempts, 1);
  });

  test(
    'history bounds detailed commands while keeping a late receipt scoped',
    () {
      final ledger = DeviceAttempts(7);
      final target = TcpTarget(host: 'owned.invalid', port: 4321);
      DeviceAttempt admit(int id) => ledger.admit(
        StartDeviceCheck(id, target, const DeviceCheckOptions()),
        envelope: id,
        lease: id,
      );
      final old = admit(1);
      final pending = old.link.reserve(0x16)..dispatch();
      old.link.resources[LinkResource.lease] = ReleaseState.released;
      const count = DeviceAttempts.historyCommandLimit ~/ 2;
      for (final id in [2, 3]) {
        final link = admit(id).link;
        for (var n = 0; n < count; n++) {
          link.reserve(n.isEven ? 0x0a : 0x3e)
            ..dispatch()
            ..written()
            ..reply(rejected: false, attributable: false)
            ..finish(success: true);
        }
        link.resources[LinkResource.lease] = ReleaseState.released;
      }
      expect(ledger.historyIncomplete, isFalse);
      final current = admit(4);
      expect(ledger.retained.map((a) => a.key.id), [1, 3, 4]);
      final summary = ledger.summarizedHolds[target]!;
      expect(summary.unresolvedCount, count);
      expect(summary.datagrams, count ~/ 2);
      pending.proveUnsubmitted();
      expect(ledger.retained.map((a) => a.key.id), [3, 4]);
      expect(ledger.summarizedHolds[target], summary);
      expect(current.link.submissions, 0);
    },
  );

  test(
    'distinct targets overflow into a shared hold without losing failures',
    () {
      final ledger = DeviceAttempts(7);
      const total =
          DeviceAttempts.historyAttemptLimit +
          DeviceAttempts.historyTargetLimit +
          4;
      for (var id = 1; id <= total; id++) {
        final target = TcpTarget(host: 'owned.invalid', port: id);
        final link = ledger
            .admit(
              StartDeviceCheck(id, target, const DeviceCheckOptions()),
              envelope: id,
              lease: id,
            )
            .link;
        link.resources[LinkResource.lease] = ReleaseState.released;
        link.resources[LinkResource.socket] = ReleaseState.failed;
      }
      expect(ledger.retained.length, DeviceAttempts.historyAttemptLimit + 1);
      expect(
        ledger.summarizedHolds,
        hasLength(DeviceAttempts.historyTargetLimit + 1),
      );
      final shared = ledger.summarizedHolds[null]!;
      expect(shared.attempts, 3);
      expect(shared.otherHolds, 3);
      expect(shared.unresolvedCount, 0);
      expect(ledger.historyIncomplete, isTrue);
    },
  );

  test('late receipts retain the original child across reused numbers', () {
    final a = DeviceAttempts(7), b = DeviceAttempts(8);
    final target = TcpTarget(host: 'fixture.invalid', port: 4321);
    final check = StartDeviceCheck(4, target, const DeviceCheckOptions());
    final first = a.admit(check, envelope: 12, lease: 9);
    final delayed = first.link.reserve(0x16)..dispatch();
    final second = b.admit(check, envelope: 12, lease: 9);
    expect(first.key, isNot(second.key));
    expect(
      () => b.admit(check, envelope: 13, lease: 10),
      throwsA(isA<RuntimeFault>()),
    );
    final sibling = b.admit(check, envelope: 14, lease: 10, child: 2);
    final diagnostic = b.admit(
      StartRecordedDiagnostic(4, target, diagnosticRequest()),
      envelope: 15,
      lease: 11,
    );
    expect({first.key, second.key, sibling.key, diagnostic.key}, hasLength(4));
    delayed.written();
    delayed.finish(success: false);
    delayed.finish(success: true);
    expect(delayed.succeeded, isFalse);
    expect(first.link.unresolved.single, same(delayed));
    expect(b.children, 3);
    for (final current in b.retained) {
      expect(current.link.commands, isEmpty);
      expect(current.link.resources[LinkResource.lease], ReleaseState.acquired);
    }
    expect(diagnostic.recording!.runId, isNull);
  });

  test('a late non-submission proof retires only its settled owner', () {
    final ledger = DeviceAttempts(7);
    final target = TcpTarget(host: 'owned.invalid', port: 4321);
    DeviceAttempt admit(int id) => ledger.admit(
      StartDeviceCheck(id, target, const DeviceCheckOptions()),
      envelope: id,
      lease: id,
    );
    final old = admit(1);
    final write = old.link.reserve(0x16)
      ..dispatch()
      ..finish(success: false);
    old.link.resources[LinkResource.lease] = ReleaseState.released;
    final next = admit(2);
    expect(ledger.retained, [old, next]);
    write.proveUnsubmitted();
    expect(ledger.retained, [next]);
    expect(next.link.resources[LinkResource.lease], ReleaseState.acquired);
  });

  test('retiring a wired attempt keeps unanswered commands individually', () {
    final ledger = DeviceAttempts(7);
    final target = TcpTarget(host: 'owned.invalid', port: 4321);
    final request = StartRecordedDiagnostic(
      1,
      target,
      diagnosticRequest(respond: true),
    );
    final prior = ledger.admit(request, envelope: 4, lease: 9);
    final link = prior.link;
    for (var i = 0; i < 2048; i++) {
      link.reserve(i.isEven ? 0x0a : 0x3e)
        ..dispatch()
        ..writeCall()
        ..progress(0)
        ..writeCall()
        ..progress(i + 1)
        ..written()
        ..reply(rejected: false, attributable: false)
        ..finish(success: true);
    }
    final held = link.reserve(0x0a)
      ..dispatch()
      ..finish(success: false);
    link.resources[LinkResource.lease] = ReleaseState.released;
    ledger.admit(
      StartDeviceCheck(1, target, const DeviceCheckOptions()),
      envelope: 5,
      lease: 10,
    );
    expect(link.commands, [held]);
    expect(link.compactedMatches, hasLength(2048));
    for (final (i, match) in link.compactedMatches.indexed) {
      expect(
        (match.ordinal, match.opcode, match.writeCalls, match.bytes),
        (i + 1, i.isEven ? 0x0a : 0x3e, 2, i + 1),
      );
    }
    link.compactMatchedCommands();
    expect(link.compactedMatches, hasLength(2048));
    expect(link.unverifiedMatches, {0x0a: 1024, 0x3e: 1024});
    expect(link.unresolvedCount, 2049);
    expect(link.unresolved.single.ordinal, 2049);
    expect((link.submissions, link.datagrams), (2049, 1024));
    held.written();
    expect(held.succeeded, isFalse);
    expect(ledger.latest!.link.commands, isEmpty);
  });

  for (final (stopBeforeCreate, holdReader) in [
    (true, false),
    (false, false),
    (false, true),
  ]) {
    test(
      'authoritative raw gate and stop checkpoint: early=$stopBeforeCreate, held reader=$holdReader',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'meshchan-device-dispatch-',
        );
        final port = ReceivePort();
        final events = <WorkerEvent>[];
        final factoryTargets = <ConnectionTarget>[];
        var enumerations = 0, enumerationFails = true;
        final dispatcher = WorkerDispatcher(
          WorkerBootstrap(1, directory.path, port.sendPort),
          send: events.add,
          finish: () {},
          enumeratePorts: () {
            enumerations++;
            if (enumerationFails) {
              throw const SerialPortFailure('private cause');
            }
            return const [];
          },
          createCheckTransport: (target) {
            factoryTargets.add(target);
            return DeviceFixtureTransport();
          },
        );
        dispatcher.start();
        Future<void> until(bool Function() predicate) async {
          while (!predicate()) {
            await Future<void>.delayed(Duration.zero);
          }
        }

        await until(() => dispatcher.snapshot.phase == RuntimePhase.ready);
        expect(enumerations, 0);
        expect(factoryTargets, isEmpty);
        var id = 0;
        void send(RuntimeRequest request) =>
            dispatcher.receive(RequestEnvelope(1, ++id, request));
        send(const RefreshDevicePorts(1));
        expect(
          (events.whereType<RequestReply>().last.value as DevicePortsValue)
              .failure!
              .kind,
          'enumerationFailed',
        );
        expect(dispatcher.gate.state, DeviceGateState.free);
        expect(dispatcher.snapshot.phase, RuntimePhase.ready);
        enumerationFails = false;
        send(const RefreshDevicePorts(2));
        expect(
          (events.whereType<RequestReply>().last.value as DevicePortsValue)
              .ports,
          isEmpty,
        );
        expect(enumerations, 2);
        expect(factoryTargets, isEmpty);
        final target = UsbSerialTarget(portPath: ' A\tB ');
        final gateGeneration = dispatcher.gate.generation;
        send(
          StartDeviceCheck(
            1,
            target,
            const DeviceCheckOptions(requestSeconds: 0),
          ),
        );
        expect(
          events.whereType<RequestReply>().last.error!.host,
          CoordinationFault.invalidState,
        );
        expect(dispatcher.gate.generation, gateGeneration);
        expect(factoryTargets, isEmpty);
        send(StartDeviceCheck(1, target, const DeviceCheckOptions()));
        send(const CancelDeviceCheck(7, 1));
        expect(
          events.whereType<RequestReply>().last.error!.host,
          CoordinationFault.staleRequest,
        );
        expect(dispatcher.snapshot.deviceCheck!.cancelApplied, isFalse);
        send(StartDeviceCheck(2, target, const DeviceCheckOptions()));
        expect(
          events.whereType<RequestReply>().last.error!.host,
          CoordinationFault.deviceBusy,
        );
        expect(dispatcher.gate.state, DeviceGateState.occupied);
        send(const RefreshDevicePorts(3));
        expect(
          events.whereType<RequestReply>().last.error!.host,
          CoordinationFault.deviceBusy,
        );
        if (stopBeforeCreate) send(const StopRuntime());
        await until(
          () =>
              dispatcher.snapshot.deviceCheck?.settled == true &&
              dispatcher.gate.state == DeviceGateState.free,
        );
        final attempts = dispatcher.attempts;
        expect((attempts.requests, attempts.children), (3, 1));
        final child = attempts.retained.single;
        expect(child.key.id, 1);
        expect(child.key.child, 1);
        expect(child.lease, gateGeneration + 1);
        expect(child.request.target, target);
        expect(child.link.resources[LinkResource.lease], ReleaseState.released);
        expect(child.link.submissions, stopBeforeCreate ? 0 : 2);
        expect(child.observedAt, isNotNull);
        expect(child.observedAt, child.check!.resultObservedAt);
        expect(factoryTargets, stopBeforeCreate ? [] : [target]);
        expect(enumerations, 2);
        if (stopBeforeCreate) {
          send(const ResumeAdmission());
          expect(events.whereType<RequestReply>().last.error, isNotNull);
        }
        if (holdReader) {
          // Model an independent resource still held after the gate settled.
          child.link.resources[LinkResource.socketReader] =
              ReleaseState.acquired;
          expect(dispatcher.snapshot.checkCleanup, DeviceRestriction.busy);
        }
        send(const ShutdownRuntime());
        await until(() => events.whereType<ReleaseReport>().isNotEmpty);
        expect(
          events.whereType<ReleaseReport>().single.resourcesReleased,
          !holdReader,
        );
        port.close();
        directory.deleteSync(recursive: true);
      },
    );
  }
  test('old lease cannot free or quarantine a newer lease', () {
    final gate = DeviceGate();
    final old = gate.acquire();
    gate.settle(old, released: true);
    final next = gate.acquire();
    gate.settle(old, released: true);
    gate.settle(old, released: false);
    expect(gate.state, DeviceGateState.occupied);
    gate.settle(next, released: false);
    expect(gate.state, DeviceGateState.quarantined);
    expect(gate.acquire, throwsA(isA<RuntimeFault>()));
    gate.settle(old, released: true, lateEvidence: true);
    gate.settle(next, released: true);
    expect(gate.state, DeviceGateState.quarantined);
    gate.settle(next, released: true, lateEvidence: true);
    expect(gate.state, DeviceGateState.free);
    final replacement = gate.acquire();
    gate.settle(next, released: true, lateEvidence: true);
    gate.settle(next, released: false);
    expect(gate.generation, replacement);
    expect(gate.state, DeviceGateState.occupied);
  });
}
