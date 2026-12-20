import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/device_check.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../tool/device_fixture.dart';

void main() {
  test(
    'USB Checks preserve recent handshake identities and bound older history',
    () async {
      final attempts = DeviceAttempts(7);
      final target = UsbSerialTarget(portPath: 'owned-fixture');
      const options = DeviceCheckOptions();
      Future<DeviceAttempt> run(int id) async {
        final attempt = attempts.admit(
          StartDeviceCheck(id, target, options),
          envelope: 10 + id,
          lease: 20 + id,
        );
        final raw = _Device();
        final check = FiniteDeviceCheck(
          id,
          target,
          options,
          evidence: attempt.link,
          createTransport: (_) => UsbInitializationTransport(raw),
          publish: (_) {},
        );
        await check.run();
        expect(check.snapshot.released, isTrue);
        expect(check.snapshot.info, isNotNull);
        expect(raw.opcodes, [0x16, 0x16, 1, 0x16]);
        attempt.link.resources[LinkResource.lease] = ReleaseState.released;
        return attempt;
      }

      final first = await run(1);
      final original = first.link.commands
          .map(
            (c) => (
              c.ordinal,
              c.opcode,
              c.parent,
              c.commandId,
              c.writeCalls,
              c.bytes,
              c.writeOrder,
              c.responseOrder,
              c.settlementOrder,
            ),
          )
          .toList();
      expect(first.link.commands.map((c) => (c.ordinal, c.opcode, c.parent)), [
        (1, 0x16, null),
        (2, 0x16, 1),
        (3, 1, null),
        (4, 0x16, 3),
      ]);
      final second = await run(2);
      expect(attempts.retained, [first, second]);
      expect(first.link.commands, isEmpty);
      expect(
        first.link.compactedMatches.map(
          (c) => (
            c.ordinal,
            c.opcode,
            c.parent,
            c.commandId,
            c.writeCalls,
            c.bytes,
            c.writeOrder,
            c.responseOrder,
            c.settlementOrder,
          ),
        ),
        original,
      );
      expect(first.link.unverifiedMatches, {0x16: 3, 1: 1});
      expect(first.link.unresolvedCount, 4);
      expect(first.link.submissions, 4);
      expect(second.link.compactedMatches, isEmpty);
      expect(second.link.commands.map((c) => c.ordinal), [1, 2, 3, 4]);
      // Keep admitting successful Checks without polling the history.
      const total = DeviceAttempts.historyAttemptLimit + 6;
      for (var id = 3; id <= total; id++) {
        await run(id);
      }
      expect(attempts.retained.length, DeviceAttempts.historyAttemptLimit + 1);
      expect(attempts.latest!.key.id, total);
      expect(attempts.retained.first.key.id, 6);
      expect(attempts.historyIncomplete, isTrue);
      final old = attempts.summarizedHolds[target]!;
      expect(old.attempts, 5);
      expect(old.unresolvedCount, 20);
      expect(old.submissions, 20);
      expect(old.otherHolds, 0);
      expect(
        attempts.retained.fold<int>(
          old.unresolvedCount,
          (sum, a) => sum + a.link.unresolvedCount,
        ),
        total * 4,
      );
    },
  );

  test(
    'production factory constructs an unopened compatible USB transport',
    () {
      expect(
        createUsbCompanionTransport('/dev/never-open-in-unit-test'),
        isA<CompanionTransport>(),
      );
    },
  );

  test(
    'held replies complete with four frames and one receive subscription',
    () async {
      final raw = _Device();
      final transport = UsbInitializationTransport(raw);
      final evidence = LinkEvidence();
      final session = _session(transport, evidence);
      final info = await session.connect();
      expect(info.deviceInfo.protocolVersion, 14);
      expect(raw.opcodes, [22, 22, 1, 22]);
      expect(evidence.submissions, 4);
      expect(evidence.commands.map((command) => command.opcode), raw.opcodes);
      expect(evidence.commands.map((command) => command.parent), [
        null,
        1,
        null,
        3,
      ]);
      for (final command in evidence.commands) {
        expect(command.localWriteCompleted, isTrue);
        expect(command.responseObserved, isTrue);
        expect(command.attributable, isFalse);
      }
      expect(raw.sent[0], raw.sent[1]);
      expect(raw.sent[2], encodeAppStart(appName: 'Meshchan'));
      expect(raw.sent[3], raw.sent[0]);
      expect(raw.sent.fold<int>(0, (n, frame) => n + frame.length + 3), 34);
      expect(raw.listeners, 1);
      await session.close();
      expect(raw.closes, 1);
    },
  );

  test(
    'finite Device Check uses the complete compatible handshake and closes',
    () async {
      final raw = _Device();
      final evidence = LinkEvidence();
      final check = FiniteDeviceCheck(
        1,
        UsbSerialTarget(portPath: 'explicit-owned-test-port'),
        const DeviceCheckOptions(requestSeconds: 15, initializationSeconds: 30),
        evidence: evidence,
        createTransport: (_) => UsbInitializationTransport(raw),
        publish: (_) {},
      );
      await check.run();
      expect(check.snapshot.info, isNotNull);
      expect(check.snapshot.released, isTrue);
      expect(check.snapshot.failure, isNull);
      expect(evidence.submissions, 4);
      expect(evidence.resources[LinkResource.usbReader], ReleaseState.released);
      expect(raw.opcodes, [22, 22, 1, 22]);
      expect(raw.closes, 1);
    },
  );

  test(
    'after initialization normal commands pass through once without probes',
    () async {
      final raw = _Device();
      final transport = UsbInitializationTransport(raw);
      final evidence = LinkEvidence();
      final session = _session(transport, evidence);
      await session.connect();
      final command = encodeSyncNextMessage();
      expect(await session.readNextMessage(), isA<NoMoreMessagesResponse>());
      expect(evidence.submissions, 5);
      expect(evidence.commands.last.parent, isNull);
      expect(raw.opcodes, [22, 22, 1, 22, 10]);
      expect(raw.sent.last, command);
      expect(raw.listeners, 1);
      await session.close();
      await expectLater(transport.sendFrame(command), throwsStateError);
      expect(raw.sent.length, 5);
    },
  );

  for (final mode in ['no release', 'no self', 'incomplete extra reply']) {
    testWidgets(
      '$mode retains the original request deadline and cannot reach ready',
      (tester) async {
        final raw = _Device()
          ..releaseHeld = mode != 'no release'
          ..selfReply = mode != 'no self'
          ..lastQueryReply = mode != 'incomplete extra reply';
        final session = _session(UsbInitializationTransport(raw));
        MeshCoreSessionFailure? failure;
        var ready = false;
        session.connect().then<void>(
          (_) => ready = true,
          onError: (Object error) => failure = error as MeshCoreSessionFailure,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 14));
        expect(failure, isNull);
        // An unrelated/duplicate DEVICE_INFO cannot extend the original deadline.
        if (mode == 'no self') raw.received.add(fixtureDeviceInfo());
        await tester.pump(const Duration(seconds: 1));
        expect(ready, isFalse);
        expect(session.info, isNull);
        expect(failure!.kind, MeshCoreSessionFailureKind.requestTimeout);
        expect(failure!.commandOpcode, mode == 'no release' ? 22 : 1);
        expect(raw.opcodes, mode == 'no release' ? [22, 22] : [22, 22, 1, 22]);
        expect(raw.closes, 1);
      },
    );
  }

  test(
    'close during a pending native write prevents the extra query',
    () async {
      final raw = _Device()..writeBarrier = Completer<void>();
      final transport = UsbInitializationTransport(raw);
      final evidence = LinkEvidence();
      final session = _session(transport, evidence);
      final failed = expectLater(
        session.connect(),
        throwsA(isA<MeshCoreSessionFailure>()),
      );
      await raw.firstWrite.future;
      expect(evidence.submissions, 1);
      expect(evidence.commands.single.localWriteCompleted, isFalse);
      await session.close();
      await failed;
      final command = evidence.commands.single;
      final settlement = command.settlementOrder;
      expect(settlement, isNotNull);
      expect(command.succeeded, isFalse);
      raw.writeBarrier!.complete();
      // Drain the pending inner write continuation after Session shutdown.
      await Future<void>.delayed(Duration.zero);
      expect(command.localWriteCompleted, isTrue);
      expect(command.settlementOrder, settlement);
      expect(command.succeeded, isFalse);
      expect(evidence.submissions, 1);
      expect(
        evidence.commands.single.disposition,
        CommandDisposition.unresolved,
      );
      expect(raw.opcodes, [22]);
      expect(raw.closes, 1);
    },
  );

  test(
    'cancel during held replies closes the same session without later writes',
    () async {
      final raw = _Device()..releaseHeld = false;
      final evidence = LinkEvidence();
      final session = _session(UsbInitializationTransport(raw), evidence);
      final result = expectLater(
        session.connect(),
        throwsA(
          isA<MeshCoreSessionFailure>().having(
            (f) => f.kind,
            'kind',
            MeshCoreSessionFailureKind.canceled,
          ),
        ),
      );
      await raw.secondQuery.future;
      await session.close();
      await result;
      expect(raw.opcodes, [22, 22]);
      expect(evidence.submissions, 2);
      expect(evidence.unresolved, hasLength(2));
      expect(raw.closes, 1);
    },
  );

  test('out of order command is refused before native writes', () async {
    final raw = _Device();
    final transport = UsbInitializationTransport(raw);
    await expectLater(transport.sendFrame(encodeAppStart()), throwsStateError);
    expect(raw.sent, isEmpty);
    await transport.close();
  });
}

MeshCoreSession _session(
  CompanionTransport transport, [
  LinkEvidence? evidence,
]) => MeshCoreSession(
  evidence: evidence,
  transport: transport,
  appName: 'Meshchan',
  requestTimeout: const Duration(seconds: 15),
  initializationTimeout: const Duration(seconds: 30),
  startupDelay: Duration.zero,
);

/// Mechanism model: the first device reply is held until a later query.
/// This is hardware-free regression evidence, never a real USB acceptance.
final class _Device implements CompanionTransport {
  _Device() {
    received = StreamController<Uint8List>(onListen: () => listeners++);
  }
  late final StreamController<Uint8List> received;
  final sent = <Uint8List>[];
  final firstWrite = Completer<void>();
  final secondQuery = Completer<void>();
  Completer<void>? writeBarrier;
  var releaseHeld = true, selfReply = true, lastQueryReply = true;
  var listeners = 0, closes = 0;
  List<int> get opcodes => sent.map((f) => f.first).toList();
  @override
  Stream<Uint8List> get frames => received.stream;
  @override
  Future<void> open() async {}
  @override
  Future<void> sendFrame(Uint8List frame) async {
    sent.add(Uint8List.fromList(frame));
    if (sent.length == 1) firstWrite.complete();
    if (writeBarrier != null) {
      await writeBarrier!.future;
      return;
    }
    if (frame.first == 10) {
      received.add(Uint8List.fromList([10]));
    } else if (sent.length == 2) {
      secondQuery.complete();
      if (releaseHeld) {
        received.add(fixtureDeviceInfo());
        received.add(fixtureDeviceInfo());
      }
    } else if (sent.length == 3 && selfReply) {
      received.add(fixtureSelfInfo());
    } else if (sent.length == 4 && lastQueryReply) {
      received.add(fixtureDeviceInfo());
    }
  }

  @override
  Future<void> close() async {
    closes++;
    unawaited(received.close());
  }
}
