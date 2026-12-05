import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart'
    show
        CoreErrorCode,
        CoreException,
        CoreStorage,
        DiagnosticHistory,
        StorageState;
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/diagnostic_fixture.dart' show diagnosticRequest;
import '../../tool/device_fixture.dart' show DeviceFixtureTransport;
import 'support/fake_ble_backend.dart';

void main() {
  for (final expired in [false, true]) {
    test(
      'wired Check rechecks evidence after connecting, expired=$expired',
      () async {
        final openBarrier = Completer<void>();
        final transport = DeviceFixtureTransport(openBarrier: openBarrier);
        final fixture = await _WorkerFixture.start(
          createCheckTransport: (_) => transport,
        );
        try {
          await fixture.leaveUnresolvedBleWrite();
          final cutoff = fixture.clock.now() + const Duration(seconds: 30);
          final settled = fixture.events.stream
              .where(
                (event) =>
                    event is SnapshotEvent &&
                    event.snapshot.deviceCheck?.id == 2 &&
                    event.snapshot.deviceCheck!.settled,
              )
              .cast<SnapshotEvent>()
              .first;
          final check = fixture.send(
            StartDeviceCheck(
              2,
              TcpTarget(host: 'mesh.local', port: 5000),
              const DeviceCheckOptions(),
            ),
          );
          expect((await fixture.reply(check)).value, isA<Accepted>());
          await transport.opened.future;
          fixture.clock.current =
              cutoff -
              (expired ? Duration.zero : const Duration(microseconds: 1));
          openBarrier.complete();
          final outcome = (await settled).snapshot.deviceCheck!;
          expect(
            transport.sent.map((frame) => frame.first),
            expired ? isEmpty : [0x16, 0x01],
          );
          expect(outcome.failure?.kind, expired ? 'transport' : isNull);
          expect(outcome.sessionCleanup, DeviceCleanup.succeeded);
          expect(transport.closes, 1);
        } finally {
          if (!openBarrier.isCompleted) openBarrier.complete();
          await fixture.close();
        }
      },
    );
  }

  test('wired startup delay cannot outlive required evidence', () async {
    late final _DeadlineCheckTransport transport;
    final fixture = await _WorkerFixture.start(
      createCheckTransport: (_) => transport,
    );
    transport = _DeadlineCheckTransport(fixture.clock);
    try {
      await fixture.leaveUnresolvedBleWrite();
      final cutoff = fixture.clock.now() + const Duration(seconds: 30);
      final snapshots = fixture.events.stream
          .where(
            (event) =>
                event is SnapshotEvent && event.snapshot.deviceCheck?.id == 2,
          )
          .cast<SnapshotEvent>()
          .map((event) => event.snapshot.deviceCheck!);
      final initializing = snapshots.firstWhere(
        (check) => check.state == MeshCoreSessionState.initializing,
      );
      final settled = snapshots.firstWhere((check) => check.settled);
      final id = fixture.send(
        StartDeviceCheck(
          2,
          TcpTarget(host: 'mesh.local', port: 5000),
          const DeviceCheckOptions(
            initializationSeconds: 60,
            startupMilliseconds: 30000,
          ),
        ),
      );
      expect((await fixture.reply(id)).value, isA<Accepted>());
      await initializing;
      expect(
        transport.openDeadline?.cutoff,
        cutoff + const Duration(seconds: 30),
      );
      fixture.clock.current = cutoff;
      fixture.clock.fireDue();
      final outcome = await settled;
      expect(transport.sent, isEmpty);
      expect(transport.dispositions, isEmpty);
      expect(outcome.failure?.kind, 'transport');
      expect(outcome.sessionCleanup, DeviceCleanup.succeeded);
    } finally {
      await fixture.close();
    }
  });

  test(
    'worker invalidates BLE evidence observed before its wired Check settled',
    () async {
      final openBarrier = Completer<void>();
      final transport = DeviceFixtureTransport(openBarrier: openBarrier);
      Duration? observedAt;
      final fixture = await _WorkerFixture.start(
        createCheckTransport: (_) => transport,
        evidenceObservedAt: () => observedAt,
      );
      final check = fixture.send(
        StartDeviceCheck(
          1,
          TcpTarget(host: 'mesh.local', port: 5000),
          const DeviceCheckOptions(),
        ),
      );
      expect((await fixture.reply(check)).value, isA<Accepted>());
      await transport.opened.future;
      fixture.clock.current += const Duration(seconds: 1);
      observedAt = fixture.clock.now();
      fixture.clock.current += const Duration(seconds: 1);
      final settled = fixture.events.stream.firstWhere(
        (event) =>
            event is SnapshotEvent &&
            event.snapshot.gate == DeviceGateState.free,
      );
      openBarrier.complete();
      await settled;
      expect(transport.sent, hasLength(2));

      final cutoff = fixture.clock.now() + const Duration(seconds: 2);
      final next = fixture.send(PrepareBleStart(fixture.check(2), cutoff));
      fixture.approve(await fixture.next<BleBridgePreflight>());
      expect(
        (await fixture.reply(next)).error?.host,
        CoordinationFault.commandPathUnverified,
      );
      await fixture.next<BleBridgeRetirePreflight>();
      await fixture.close();
    },
  );

  test(
    'BLE retirement preserves SQLite ownership during failed wired cleanup',
    () async {
      final closeBarrier = Completer<void>();
      final transport = DeviceFixtureTransport(
        closeBarrier: closeBarrier,
        failClose: true,
      );
      late final CoreStorage storage;
      final fixture = await _WorkerFixture.start(
        createCheckTransport: (_) => transport,
        openStorage: (directory) async {
          storage = await CoreStorage.open(dataDirectory: directory);
          return storage;
        },
      );
      try {
        final check = fixture.send(
          StartDeviceCheck(
            1,
            UsbSerialTarget(portPath: '/private/wired-fixture'),
            const DeviceCheckOptions(),
          ),
        );
        expect((await fixture.reply(check)).value, isA<Accepted>());
        await transport.closing.future;
        final stopping = fixture.events.stream.firstWhere(
          (event) => event is SnapshotEvent && event.snapshot.stopReceived,
        );
        fixture.attachment.controlReplies.send(
          const BleBridgePeerRetired(runtime: 7),
        );
        await stopping;
        closeBarrier.complete();
        await fixture.close(expectReleased: false);
        expect(fixture.worker.gate.state, DeviceGateState.quarantined);
        expect(fixture.worker.snapshot.owner, OwnerFact.held);
        try {
          final contender = await CoreStorage.open(
            dataDirectory: fixture.directory,
          );
          await contender.close();
          fail(
            'A quarantined wired attempt must retain the data-directory lock',
          );
        } on CoreException catch (error) {
          expect(error.code, CoreErrorCode.dataDirectoryBusy);
        }
      } finally {
        await storage.close();
      }
    },
  );

  test('worker Open carries the evidence cutoff separately from Prepare and Session', () async {
    final fixture = await _WorkerFixture.start();
    final now = fixture.clock.now();
    final cutoff = now + const Duration(seconds: 2);
    final id = fixture.send(PrepareBleStart(fixture.check(1), cutoff));
    fixture.approve(await fixture.next<BleBridgePreflight>());
    final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
    final commit = fixture.send(CommitBleStart(prepared));
    expect((await fixture.reply(commit)).value, isA<Accepted>());
    await fixture.next<BleBridgeCommit>();
    final open = await fixture.next<BleBridgeOpen>();
    expect(open.evidenceCutoff, now + const Duration(seconds: 30));
    expect(open.cutoff, now + const Duration(seconds: 15));
    expect(open.grant.cutoff, cutoff);
    open.replies.send(
      BleBridgeOpenFailed(
        runtime: open.runtime,
        attempt: open.attempt,
        sequence: 1,
        nativeGeneration: null,
        request: open.request,
        failure: BleBridgeFailure.evidenceExpired,
      ),
    );
    await fixture.close();
  });

  test(
    'BLE Check timeout remains stable across unknown and late release',
    () async {
      final fixture = await _WorkerFixture.start();
      final closeHeld = Completer<BleBridgeClose>();
      fixture.onClose = closeHeld.complete;
      const nativeGeneration = 1;
      fixture.releaseGeneration = nativeGeneration;
      try {
        final prepare = fixture.send(
          PrepareBleStart(
            fixture.check(1),
            fixture.clock.now() + const Duration(seconds: 2),
          ),
        );
        fixture.approve(await fixture.next<BleBridgePreflight>());
        final prepared =
            (await fixture.reply(prepare)).value! as BleStartPrepared;
        final commit = fixture.send(CommitBleStart(prepared));
        expect((await fixture.reply(commit)).value, isA<Accepted>());
        await fixture.next<BleBridgeCommit>();
        final open = await fixture.next<BleBridgeOpen>();

        final checks = fixture.events.stream
            .where((event) => event is SnapshotEvent)
            .cast<SnapshotEvent>()
            .map((event) => event.snapshot)
            .where((snapshot) => snapshot.deviceCheck?.id == 1);
        final logical = checks.firstWhere(
          (snapshot) => snapshot.deviceCheck!.failure != null,
        );
        final unknown = checks.firstWhere(
          (snapshot) =>
              snapshot.deviceCheck!.bleRelease == BleBridgeReleaseFact.unknown,
        );
        final released = checks.firstWhere(
          (snapshot) => snapshot.deviceCheck!.gateReleased,
        );
        fixture.clock.current = open.cutoff;
        fixture.clock.fireDue();

        final outcome = (await logical).deviceCheck!;
        expect(outcome.failure?.kind, 'initializationTimeout');
        expect(outcome.failure?.stage, 'opening');
        expect(outcome.failure?.bleFailure, isNull);
        expect(outcome.failure?.bleStage, isNull);
        expect(outcome.resultObservedAt?.isUtc, isTrue);
        expect(outcome.gateReleased, isFalse);

        final close = await closeHeld.future;
        fixture.clock.current += const Duration(seconds: 10);
        fixture.clock.fireDue();
        final uncertain = await unknown;
        expect(uncertain.gate, DeviceGateState.quarantined);
        expect(uncertain.deviceCheck!.settled, isFalse);
        expect(uncertain.deviceCheck!.gateReleased, isFalse);
        expect(
          uncertain.deviceCheck!.resultObservedAt,
          outcome.resultObservedAt,
        );

        fixture.replyToClose(close);
        final finalSnapshot = await released;
        final settled = finalSnapshot.deviceCheck!;
        expect(finalSnapshot.gate, DeviceGateState.free);
        expect(settled.bleRelease, BleBridgeReleaseFact.released);
        expect(settled.released, isTrue);
        expect(settled.failure?.kind, outcome.failure?.kind);
        expect(settled.resultObservedAt, outcome.resultObservedAt);
      } finally {
        fixture.onClose = null;
        if (closeHeld.isCompleted) {
          fixture.replyToClose(await closeHeld.future);
        }
        await fixture.close();
      }
    },
  );

  test('an early Prepare wake rearms while the root is silent', () async {
    final fixture = await _WorkerFixture.start();
    final cutoff = fixture.clock.now() + const Duration(seconds: 2);
    final id = fixture.send(PrepareBleStart(fixture.check(1), cutoff));
    await fixture.next<BleBridgePreflight>();
    fixture.clock.current += const Duration(seconds: 1);
    fixture.clock.fireFirst();
    expect(fixture.worker.gate.state, DeviceGateState.occupied);
    fixture.clock.current = cutoff;
    fixture.clock.fireDue();
    expect(
      (await fixture.reply(id)).error?.host,
      CoordinationFault.bleAdmissionTimeout,
    );
    expect(fixture.worker.gate.state, DeviceGateState.free);
    await fixture.next<BleBridgeRetirePreflight>();
    await fixture.close();
  });

  for (final duringCommit in [false, true]) {
    test(
      'evidence crossing the cutoff during ${duringCommit ? 'Commit' : 'Prepare'} reports timeout',
      () async {
        final fixture = await _WorkerFixture.start();
        final cutoff = fixture.clock.now() + const Duration(seconds: 1);
        void expireDuringEvidence() => fixture.onEvidence = () {
          fixture.clock.current = cutoff;
        };

        final id = fixture.send(PrepareBleStart(fixture.check(1), cutoff));
        final preflight = await fixture.next<BleBridgePreflight>();
        if (!duringCommit) expireDuringEvidence();
        fixture.approve(preflight);
        final preparation = await fixture.reply(id);
        if (duringCommit) {
          final prepared = preparation.value! as BleStartPrepared;
          expireDuringEvidence();
          final commit = fixture.send(CommitBleStart(prepared));
          expect(
            (await fixture.reply(commit)).error?.host,
            CoordinationFault.bleAdmissionTimeout,
          );
        } else {
          expect(
            preparation.error?.host,
            CoordinationFault.bleAdmissionTimeout,
          );
        }
        expect(fixture.worker.gate.state, DeviceGateState.free);
        expect(fixture.worker.snapshot.deviceCheck, isNull);
        await fixture.next<BleBridgeRetirePreflight>();
        await fixture.close();
      },
    );
  }

  test(
    'formal shutdown receives an already-settled root-retirement failure',
    () async {
      final fixture = await _WorkerFixture.start(
        openStorage: (directory) async => _CloseFailingStorage(
          await CoreStorage.open(dataDirectory: directory),
        ),
      );
      final fault = fixture.events.stream.firstWhere(
        (event) =>
            event is SnapshotEvent &&
            event.snapshot.phase == RuntimePhase.fault,
      );
      fixture.attachment.controlReplies.send(
        const BleBridgePeerRetired(runtime: 7),
      );
      await fault;
      await fixture.close(expectReleased: false);
    },
  );

  test('host Prepare timeout keeps the runtime available', () async {
    final fixture = await _HostFixture.start();
    final start = fixture.startCheck();
    final sent = await fixture.next<PrepareBleStart>();
    fixture.clock.current = sent.originCutoff;
    fixture.clock.fireDue();
    await expectLater(
      start.accepted,
      throwsA(_hostFault(CoordinationFault.bleAdmissionTimeout)),
    );
    await fixture.lateApproval();
    expect(await fixture.status(), 0);
    expect(fixture.runtime.snapshot.phase, RuntimePhase.ready);
    await fixture.close();
  });

  test(
    'host draft freeze ignores a late Prepared, then admits a new Start',
    () async {
      final fixture = await _HostFixture.start();
      final start = fixture.startCheck();
      await fixture.next<PrepareBleStart>();
      final decision = await fixture.runtime.beginDraftDecision(1);
      await expectLater(
        start.accepted,
        throwsA(_hostFault(CoordinationFault.stopped)),
      );
      await fixture.lateApproval();
      expect(await fixture.status(), 0);
      await fixture.runtime.endDraftDecision(decision);
      final next = fixture.startCheck();
      await fixture.next<PrepareBleStart>();
      await fixture.lateApproval();
      await next.accepted;
      expect(await fixture.status(), 1);
      await fixture.close();
    },
  );

  test(
    'the originating deadline wins and a silent root cannot hold the gate',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 2);
      final id = fixture.send(PrepareBleStart(fixture.diagnostic(1), origin));
      final prepare = await fixture.next<BleBridgePreflight>();
      expect(prepare.cutoff, origin);
      expect(fixture.worker.gate.state, DeviceGateState.occupied);
      expect(fixture.worker.snapshot.operation, isNull);
      expect(
        (await fixture.reply(fixture.send(const ListDrafts()))).value,
        isA<DraftPage>(),
      );
      fixture.clock.current = origin;
      fixture.clock.fireDue();
      expect(
        (await fixture.reply(id)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      await fixture.next<BleBridgeRetirePreflight>();

      // The old correlated approval crosses a real mailbox after retirement.
      fixture.approve(prepare);
      final next = fixture.send(
        PrepareBleStart(
          fixture.diagnostic(2),
          fixture.clock.now() + const Duration(seconds: 20),
        ),
      );
      final newer = await fixture.next<BleBridgePreflight>();
      expect(newer.cutoff, fixture.clock.now() + const Duration(seconds: 5));
      fixture.approve(newer);
      final reply = await fixture.reply(next);
      expect((reply.value as BleStartPrepared).scope, newer.scope);
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'an approval delivered at the cutoff expires before its Timer',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 1);
      final id = fixture.send(PrepareBleStart(fixture.check(1), origin));
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.clock.current = origin;
      fixture.approve(prepare);
      expect(
        (await fixture.reply(id)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);
      await fixture.close();
    },
  );

  test(
    'Commit at the cutoff retires the original lease before any work',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 1);
      final id = fixture.send(PrepareBleStart(fixture.check(1), origin));
      final request = await fixture.next<BleBridgePreflight>();
      fixture.approve(request);
      final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
      fixture.clock.current = origin;
      final commit = fixture.send(CommitBleStart(prepared));
      expect(
        (await fixture.reply(commit)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);
      await fixture.next<BleBridgeRetirePreflight>();
      await fixture.close();
    },
  );

  test(
    'freeze wins against prepared Commit and Resume requires a new Start',
    () async {
      final fixture = await _WorkerFixture.start();
      final id = fixture.send(
        PrepareBleStart(
          fixture.diagnostic(1),
          fixture.clock.now() + const Duration(seconds: 8),
        ),
      );
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.approve(prepare);
      final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
      const decision = DraftDecision(1, 1);
      expect(
        (await fixture.reply(fixture.send(BeginDraftDecision(decision)))).error,
        isNull,
      );
      final refused = await fixture.reply(
        fixture.send(CommitBleStart(prepared)),
      );
      expect(refused.error?.host, CoordinationFault.stopped);
      expect(fixture.worker.snapshot.operation, isNull);
      expect(fixture.worker.gate.state, DeviceGateState.free);
      final save = fixture.send(
        WriteDraft(
          title: 'Prepared work did not block Save',
          body: 'Owned test fixture',
          session: 1,
          decision: decision,
        ),
      );
      expect((await fixture.reply(save)).value, isA<DraftValue>());
      expect(
        (await fixture.reply(fixture.send(EndDraftDecision(decision)))).error,
        isNull,
      );
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared)))).error,
        isNotNull,
      );
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'Cancel a pending Check and Stop a pending diagnostic without root',
    () async {
      final fixture = await _WorkerFixture.start();
      final cutoff = fixture.clock.now() + const Duration(seconds: 10);
      final check = fixture.send(PrepareBleStart(fixture.check(1), cutoff));
      await fixture.next<BleBridgePreflight>();
      expect(
        (await fixture.reply(fixture.send(const CancelDeviceCheck(1)))).error,
        isNull,
      );
      expect(
        (await fixture.reply(check)).error?.host,
        CoordinationFault.startCanceled,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);

      await fixture.next<BleBridgeRetirePreflight>();
      final diagnostic = fixture.send(
        PrepareBleStart(fixture.diagnostic(1), cutoff),
      );
      await fixture.next<BleBridgePreflight>();
      expect(
        (await fixture.reply(fixture.send(const StopRuntime()))).error,
        isNull,
      );
      expect(
        (await fixture.reply(diagnostic)).error?.host,
        CoordinationFault.stopped,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'Commit transfers one lease and its old Timer cannot revoke it',
    () async {
      final fixture = await _WorkerFixture.start();
      final cutoff = fixture.clock.now() + const Duration(seconds: 2);
      final start = fixture.send(
        PrepareBleStart(fixture.diagnostic(1), cutoff),
      );
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.approve(prepare);
      final prepared = (await fixture.reply(start)).value! as BleStartPrepared;
      final lease = fixture.worker.gate.generation;
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared)))).value,
        isA<Accepted>(),
      );
      final committed = await fixture.next<BleBridgeCommit>();
      expect(committed.scope.lease, lease);
      fixture.clock.current = cutoff;
      fixture.clock.fireDue();
      expect(fixture.worker.gate.generation, lease);
      expect(fixture.worker.snapshot.operation?.attemptId, 1);
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared))))
            .error
            ?.host,
        CoordinationFault.staleRequest,
      );
      // Apply Cancel before start can reach Open, or return an affirmative
      // no-submission Release if Open has already reached the fake endpoint.
      await fixture.reply(fixture.send(const CancelRecordedDiagnostic(7, 1)));
      await fixture.close();
    },
  );
}

final class _WorkerFixture {
  static Future<_WorkerFixture> start({
    Future<CoreStorage> Function(Directory)? openStorage,
    CompanionTransportFactory? createCheckTransport,
    Duration? Function()? evidenceObservedAt,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'ble-start-admission-',
    );
    final fixture = _WorkerFixture(
      directory,
      openStorage,
      createCheckTransport,
      evidenceObservedAt,
    );
    fixture.worker.start();
    await fixture.events.stream.firstWhere(
      (event) =>
          event is SnapshotEvent && event.snapshot.phase == RuntimePhase.ready,
    );
    fixture.attachment = await fixture.next<BleBridgeAttach>();
    addTearDown(() => directory.delete(recursive: true));
    return fixture;
  }

  _WorkerFixture(
    this.directory,
    Future<CoreStorage> Function(Directory)? openStorage,
    CompanionTransportFactory? createCheckTransport,
    Duration? Function()? evidenceObservedAt,
  ) {
    messages = StreamIterator(ordered);
    control.listen((message) {
      if (message is BleBridgeClose) {
        (onClose ?? replyToClose)(message);
      }
    });
    worker = WorkerDispatcher(
      WorkerBootstrap(
        7,
        directory.path,
        controller.sendPort,
        bleBridge: BleBridgeEndpoint(
          runtime: 7,
          ordered: ordered.sendPort,
          control: control.sendPort,
        ),
      ),
      bleClock: clock,
      bleEvidence: _Evidence(() => onEvidence?.call(), evidenceObservedAt),
      openStorage: openStorage,
      createCheckTransport: createCheckTransport,
      send: (event) {
        if (event is RequestReply) {
          replies
              .putIfAbsent(event.id, Completer<RequestReply>.new)
              .complete(event);
        }
        events.add(event);
      },
      finish: () {},
    );
  }

  final Directory directory;
  final controller = ReceivePort(),
      ordered = ReceivePort(),
      control = ReceivePort();
  final events = StreamController<WorkerEvent>.broadcast();
  final replies = <int, Completer<RequestReply>>{};
  final clock = _ManualClock();
  final target = BleTarget(selectionId: 'transient-selection');
  late final StreamIterator<Object?> messages;
  late final WorkerDispatcher worker;
  late final BleBridgeAttach attachment;
  int? releaseGeneration;
  void Function(BleBridgeClose)? onClose;
  void Function()? onEvidence;
  int _id = 0;

  DeviceStartRequest check(int id) =>
      StartDeviceCheck(id, target, const DeviceCheckOptions());
  DeviceStartRequest diagnostic(int id) =>
      StartRecordedDiagnostic(id, target, diagnosticRequest());

  int send(RuntimeRequest request) {
    worker.receive(RequestEnvelope(7, ++_id, request));
    return _id;
  }

  Future<RequestReply> reply(int id) =>
      replies.putIfAbsent(id, Completer<RequestReply>.new).future;

  Future<void> leaveUnresolvedBleWrite() async {
    final prepare = send(
      PrepareBleStart(check(1), clock.now() + const Duration(seconds: 2)),
    );
    approve(await next<BleBridgePreflight>());
    final prepared = (await reply(prepare)).value! as BleStartPrepared;
    final commit = send(CommitBleStart(prepared));
    expect((await reply(commit)).value, isA<Accepted>());
    await next<BleBridgeCommit>();
    final open = await next<BleBridgeOpen>();
    const native = 1;
    releaseGeneration = native;
    open.replies.send(
      BleBridgeReady(
        runtime: open.runtime,
        attempt: open.attempt,
        sequence: 1,
        nativeGeneration: native,
        request: open.request,
        sendLimit: 176,
      ),
    );
    final write = await next<BleBridgeWrite>();
    expect(write.bytes.first, 0x16);
    final settled = events.stream.firstWhere(
      (event) =>
          event is SnapshotEvent && event.snapshot.gate == DeviceGateState.free,
    );
    open.replies.send(
      BleBridgeTerminal(
        runtime: open.runtime,
        attempt: open.attempt,
        sequence: 2,
        nativeGeneration: native,
        failure: BleBridgeFailure.disconnected,
      ),
    );
    await settled;
    releaseGeneration = null;
    clock.current += const Duration(microseconds: 1);
  }

  Future<T> next<T>() async {
    expect(await messages.moveNext(), isTrue);
    expect(messages.current, isA<T>());
    return messages.current as T;
  }

  void approve(BleBridgePreflight request) => request.reply.send(
    BleBridgePreflightResult(
      scope: request.scope,
      grant: BleBridgeGrant(
        scope: request.scope,
        target: request.target,
        path: 1,
        cutoff: request.cutoff,
      ),
    ),
  );

  void replyToClose(BleBridgeClose close) => close.reply.send(
    BleBridgeRelease(
      runtime: close.runtime,
      attempt: close.attempt,
      request: close.request,
      nativeGeneration: releaseGeneration,
      write: close.write,
      release: BleBridgeReleaseFact.released,
      submission: releaseGeneration == null
          ? BleWriteSubmission.notSubmitted
          : BleWriteSubmission.unknown,
    ),
  );

  Future<void> close({bool expectReleased = true}) async {
    final report = events.stream
        .where((event) => event is ReleaseReport)
        .cast<ReleaseReport>()
        .first;
    final id = send(const ShutdownRuntime());
    try {
      final result = await report.timeout(const Duration(seconds: 2));
      expect(result.requestId, id);
      expect(result.resourcesReleased, expectReleased);
      if (expectReleased) worker.receive(const ReleaseAcknowledged(7));
    } finally {
      await messages.cancel();
      ordered.close();
      control.close();
      controller.close();
      await events.close();
    }
  }
}

final class _DeadlineCheckTransport extends DeviceFixtureTransport
    implements DeadlineCompanionTransport {
  _DeadlineCheckTransport(this.deadlineClock);

  @override
  final CompanionDeadlineClock deadlineClock;
  CompanionDeadline? openDeadline;
  final dispositions = <int>[];

  @override
  Future<void> openBefore(CompanionDeadline deadline) {
    openDeadline = deadline;
    return open();
  }

  @override
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  }) => sendFrame(content);

  @override
  void commandSettled(int commandId, CompanionCommandDisposition disposition) {
    dispositions.add(commandId);
  }
}

final class _CloseFailingStorage implements CoreStorage {
  _CloseFailingStorage(this.inner);
  final CoreStorage inner;

  @override
  DiagnosticHistory get history => inner.history;

  @override
  StorageState get state => inner.state;

  @override
  Future<void> close() async {
    await inner.close(); // Reclaim the fixture even when the outcome is lost.
    throw const RuntimeFault(
      host: CoordinationFault.releaseUnconfirmed,
      cleanupUnconfirmed: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Evidence implements BlePathEvidenceProvider {
  const _Evidence(this.onRead, this.observedAt);
  final void Function() onRead;
  final Duration? Function()? observedAt;

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    onRead();
    return BlePathQuiescence(
      runtime: request.runtime,
      target: request.target,
      path: request.path,
      observedAt: observedAt?.call() ?? request.now,
      validUntil: request.now + const Duration(seconds: 30),
    );
  }
}

final class _ManualClock implements CompanionDeadlineClock {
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

Matcher _hostFault(CoordinationFault fault) =>
    isA<RuntimeFault>().having((error) => error.host, 'host fault', fault);

enum _HostCommand { sendPrepared, commitCount }

final class _HostFixture {
  static Future<_HostFixture> start() async {
    final fixture = _HostFixture();
    await fixture.runtime.start();
    fixture.worker = await fixture.next<SendPort>();
    return fixture;
  }

  _HostFixture() {
    messages = StreamIterator(events);
    runtime = RuntimeController(
      resolveDirectory: () async => '/unused',
      bleDiscovery: BleDiscoveryOwner(backend),
      bleClock: clock,
      entry: _hostFixtureEntry(events.sendPort),
    );
  }

  final backend = FakeBleBackend();
  final clock = _ManualClock();
  final events = ReceivePort();
  late final StreamIterator<Object?> messages;
  late final RuntimeController runtime;
  late final SendPort worker;

  DeviceCheckHandle startCheck() => runtime.startDeviceCheck(
    BleTarget(selectionId: 'host-prepare-selection'),
    const DeviceCheckOptions(),
  );

  Future<T> next<T>() async {
    expect(await messages.moveNext(), isTrue);
    expect(messages.current, isA<T>());
    return messages.current as T;
  }

  Future<void> lateApproval() async {
    worker.send(_HostCommand.sendPrepared);
    // The following response is on the same worker→controller port and
    // establishes that the controller had a chance to process Prepared.
    await runtime.request(const GetStatus());
  }

  Future<int> status() {
    worker.send(_HostCommand.commitCount);
    return next<int>();
  }

  Future<void> close() async {
    expect((await runtime.shutdown()).canExit, isTrue);
    await messages.cancel();
    events.close();
    await backend.detach();
  }
}

void Function(WorkerBootstrap) _hostFixtureEntry(SendPort observer) => (b) {
  final port = ReceivePort();
  final snapshot = RuntimeSnapshot(
    generation: b.generation,
    phase: RuntimePhase.ready,
    owner: OwnerFact.held,
  );
  int? preparingId;
  PrepareBleStart? preparing;
  var commits = 0;
  port.listen((message) {
    switch (message) {
      case _HostCommand.sendPrepared:
        final start = preparing!;
        b.events.send(
          RequestReply(
            b.generation,
            preparingId!,
            value: BleStartPrepared(
              BleBridgeScope(
                runtime: b.generation,
                lease: 1,
                start: start.start.id,
                kind: start.start.kind,
                preflight: preparingId!,
              ),
              start.originCutoff,
            ),
          ),
        );
      case _HostCommand.commitCount:
        observer.send(commits);
      case RequestEnvelope(:final id, :final request):
        switch (request) {
          case PrepareBleStart():
            preparingId = id;
            preparing = request;
            observer.send(request);
          case BeginDraftDecision():
            b.events.send(
              RequestReply(b.generation, id, value: request.decision),
            );
          case ShutdownRuntime():
            b.events.send(
              ReleaseReport(
                b.generation,
                id,
                RuntimeSnapshot(
                  generation: b.generation,
                  phase: RuntimePhase.closed,
                  owner: OwnerFact.released,
                  stopReceived: true,
                  stopApplied: true,
                  admissionPaused: true,
                ),
                true,
              ),
            );
          default:
            if (request is CommitBleStart) commits++;
            b.events.send(
              RequestReply(b.generation, id, value: const Accepted()),
            );
        }
      case ReleaseAcknowledged():
        port.close();
      default:
        break;
    }
  });
  b.events.send(WorkerHello(b.generation, port.sendPort));
  b.events.send(SnapshotEvent(b.generation, snapshot));
  observer.send(port.sendPort);
};
