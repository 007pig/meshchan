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
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../../packages/meshchan_core/test/history/support.dart'
    show Fixture, HistoryControl, sample;
import '../../tool/diagnostic_fixture.dart'
    show diagnosticRequest, DiagnosticFixtureTransport;
import '../../tool/device_fixture.dart' show DeviceFixtureTransport;
import '../diagnostic_admission_test.dart' show ControlledStorage;
import '../support/manual_deadline_clock.dart';
import 'support/fake_ble_backend.dart';

void main() {
  _recordedBleAdmissionTests();

  test(
    'ordinary BLE Check and Start cannot turn a selection into evidence',
    () async {
      final fixture = await _WorkerFixture.start(provideEvidence: false);
      try {
        final cutoff = fixture.clock.now() + const Duration(seconds: 2);
        for (final request in [fixture.check(1), fixture.diagnostic(1)]) {
          final envelope = fixture.send(PrepareBleStart(request, cutoff));
          fixture.approve(await fixture.next<BleBridgePreflight>());
          expect(
            (await fixture.reply(envelope)).error?.host,
            CoordinationFault.commandPathUnverified,
          );
          await fixture.next<BleBridgeRetirePreflight>();
          expect(fixture.worker.gate.state, DeviceGateState.free);
        }
        final attempts = fixture.worker.attempts;
        expect((attempts.requests, attempts.children), (2, 0));
        expect(await fixture.history(), isEmpty);
      } finally {
        await fixture.close();
      }
    },
  );

  for (final (expired, failed) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'wired Check separates open failure=$failed from expired=$expired',
      () async {
        final openBarrier = Completer<void>();
        final transport = failed
            ? _FailedOpenTransport(openBarrier)
            : DeviceFixtureTransport(openBarrier: openBarrier);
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
            expired || failed ? isEmpty : [0x16, 0x01],
          );
          expect(
            outcome.failure?.kind,
            expired || failed ? 'transport' : isNull,
          );
          final link = fixture.worker.attempts.latest!.link;
          expect(link.opens, transport.opens);
          expect(link.openSucceeded, !failed);
          expect(link.wiredEvidenceValidAfterOpen, failed ? isNull : !expired);
          expect(link.submissions, transport.sent.length);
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
      final link = fixture.worker.attempts.latest!.link;
      expect(link.openSucceeded, isTrue);
      expect(link.wiredEvidenceValidAfterOpen, isTrue);
      expect(outcome.failure?.kind, 'transport');
      expect(outcome.sessionCleanup, DeviceCleanup.succeeded);
    } finally {
      await fixture.close();
    }
  });

  test('denied wired factory preserves earlier BLE quiescence', () async {
    final first = UsbSerialTarget(portPath: 'owned');
    final denied = TcpTarget(host: 'owned.invalid', port: 5000);
    var checks = 0;
    Duration? observedAt;
    final fixture = await _WorkerFixture.start(
      createCheckTransport: (_) => DeviceFixtureTransport(),
      evidenceObservedAt: () => observedAt,
      wiredEvidence: (r) {
        if (r.target == denied && ++checks > 1) return null;
        return WiredProof(
          runtime: r.runtime,
          source: r.source,
          target: r.target,
          revision: r.revision,
          observedAt: r.now,
          validUntil: r.now + const Duration(minutes: 1),
          isolated: true,
        );
      },
    );
    try {
      Future<void> check(int id, ConnectionTarget target) async {
        final request = fixture.send(
          StartDeviceCheck(id, target, const DeviceCheckOptions()),
        );
        expect((await fixture.reply(request)).value, isA<Accepted>());
        await fixture.when(
          (s) => s.deviceCheck?.id == id && s.gate == DeviceGateState.free,
        );
      }

      await check(1, first);
      expect(fixture.worker.attempts.latest!.checkSucceeded, isTrue);
      fixture.clock.current += const Duration(seconds: 1);
      observedAt = fixture.clock.now();
      fixture.clock.current += const Duration(seconds: 1);
      await check(2, denied);
      expect(checks, 2);
      expect(fixture.worker.attempts.latest!.factoryCalls, 0);
      expect(
        fixture.worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.ownership),
      );
      final next = fixture.send(
        PrepareBleStart(
          fixture.check(3),
          fixture.clock.now() + const Duration(seconds: 2),
        ),
      );
      fixture.approve(await fixture.next<BleBridgePreflight>());
      expect((await fixture.reply(next)).value, isA<BleStartPrepared>());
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
        // The private scripted stream cannot route to the BLE broker.
        wiredEvidence: (r) => transport.received.isClosed
            ? WiredProof(
                runtime: r.runtime,
                source: r.source,
                target: r.target,
                revision: r.revision,
                observedAt: observedAt!,
                validUntil: observedAt + const Duration(minutes: 1),
                isolated: true,
              )
            : null,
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

  void lateReleaseTest(String control) => test(
    'BLE Check timeout remains stable across unknown and late release ($control)',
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

        if (control != 'none') {
          final command = control == 'stop'
              ? const StopRuntime()
              : CancelOperation(fixture.worker.gate.generation);
          expect(
            (await fixture.reply(fixture.send(command))).value,
            isA<Accepted>(),
          );
          expect(fixture.worker.snapshot.stopReceived, isTrue);
          expect(fixture.worker.snapshot.stopApplied, isFalse);
        }
        fixture.replyToClose(close);
        final finalSnapshot = await released;
        final settled = finalSnapshot.deviceCheck!;
        expect(finalSnapshot.stopApplied, control != 'none');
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

  lateReleaseTest('none');
  lateReleaseTest('stop');
  lateReleaseTest('cancel');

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
    'host rejects Prepared at its cutoff before the timer callback',
    () async {
      final fixture = await _HostFixture.start();
      try {
        final start = fixture.startCheck();
        final sent = await fixture.next<PrepareBleStart>();
        fixture.clock.current = sent.originCutoff;
        await fixture.lateApproval();
        await expectLater(
          start.accepted,
          throwsA(_hostFault(CoordinationFault.bleAdmissionTimeout)),
        );
        expect(await fixture.status(), 0);
        expect(fixture.runtime.snapshot.phase, RuntimePhase.ready);
      } finally {
        await fixture.close();
      }
    },
  );

  test('host fault after BLE Diagnostic Commit preserves uncertainty and matching late facts', () async {
    final fixture = await _HostFixture.start(holdDiagnosticCommit: true);
    try {
      final start = fixture.runtime.startRecordedDiagnostic(
        BleTarget(selectionId: 'host-prepare-selection'),
        diagnosticRequest(),
      );
      await fixture.next<PrepareBleStart>();
      await fixture.lateApproval();
      final commit = await fixture.next<CommitBleStart>();
      expect(commit.prepared.scope.start, start.id);
      fixture.runtime.reportHostFailure();
      await expectLater(
        start.accepted,
        throwsA(_hostFault(CoordinationFault.requestUnknown)),
      );
      expect(
        fixture.runtime.snapshot.error?.host,
        CoordinationFault.observationFailed,
      );
      final observed = fixture.runtime.changes.firstWhere(
        (snapshot) => snapshot.operation?.attemptId == start.id,
      );
      fixture.worker.send(_HostCommand.sendLateDiagnosticCommitFacts);
      final snapshot = await observed;
      expect(snapshot.phase, RuntimePhase.fault);
      expect(snapshot.operation?.runId, 'late-durable-run');
      expect(snapshot.operation?.resourcesReleased, isTrue);
      expect(fixture.runtime.retirement.canReplace, isFalse);
      expect(await fixture.status(), 1);
    } finally {
      await fixture.close();
    }
    expect(fixture.runtime.retirement.canReplace, isTrue);
    expect(fixture.runtime.snapshot.operation?.runId, 'late-durable-run');
  });

  for (final kind in BleBridgeStartKind.values) {
    test(
      'host draft freeze ignores late ${kind.name} Prepared until explicit Start',
      () async {
        final fixture = await _HostFixture.start();
        Future<void> start() => switch (kind) {
          BleBridgeStartKind.check => fixture.startCheck().accepted,
          BleBridgeStartKind.diagnostic =>
            fixture.runtime
                .startRecordedDiagnostic(
                  BleTarget(selectionId: 'host-prepare-selection'),
                  diagnosticRequest(),
                )
                .accepted,
        };
        try {
          final accepted = start();
          final first = await fixture.next<PrepareBleStart>();
          expect(first.start.kind, kind);
          final decision = await fixture.runtime.beginDraftDecision(1);
          await expectLater(
            accepted,
            throwsA(_hostFault(CoordinationFault.stopped)),
          );
          await fixture.lateApproval();
          expect(await fixture.status(), 0);
          await fixture.runtime.endDraftDecision(decision);
          // Resuming host admission alone still cannot send the retired Commit.
          await fixture.lateApproval();
          expect(await fixture.status(), 0);
          final acceptedNext = start();
          final second = await fixture.next<PrepareBleStart>();
          expect(second.start.kind, kind);
          expect(second.start.id, greaterThan(first.start.id));
          await fixture.lateApproval();
          await acceptedNext;
          expect(await fixture.status(), 1);
        } finally {
          await fixture.close();
        }
      },
    );
  }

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

  for (final overrun in [Duration.zero, const Duration(microseconds: 1)]) {
    test(
      'Commit ${overrun == Duration.zero ? 'at' : 'after'} the cutoff retires its lease',
      () async {
        final fixture = await _WorkerFixture.start();
        try {
          final origin = fixture.clock.now() + const Duration(seconds: 1);
          final id = fixture.send(PrepareBleStart(fixture.check(1), origin));
          final request = await fixture.next<BleBridgePreflight>();
          fixture.approve(request);
          final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
          fixture.clock.current = origin + overrun;
          final commit = fixture.send(CommitBleStart(prepared));
          expect(
            (await fixture.reply(commit)).error?.host,
            CoordinationFault.bleAdmissionTimeout,
          );
          expect(fixture.worker.gate.state, DeviceGateState.free);
          expect(fixture.worker.snapshot.deviceCheck, isNull);
          expect(
            (await fixture.next<BleBridgeRetirePreflight>()).scope,
            request.scope,
          );
        } finally {
          await fixture.close();
        }
      },
    );
  }

  for (final kind in BleBridgeStartKind.values) {
    test(
      'worker freeze refuses in-flight ${kind.name} Commit and preserves admitted work',
      () async {
        final fixture = await _WorkerFixture.start();
        final start = switch (kind) {
          BleBridgeStartKind.check => fixture.check,
          BleBridgeStartKind.diagnostic => fixture.diagnostic,
        };
        try {
          final id = fixture.send(
            PrepareBleStart(
              start(1),
              fixture.clock.now() + const Duration(seconds: 8),
            ),
          );
          final prepare = await fixture.next<BleBridgePreflight>();
          fixture.approve(prepare);
          final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
          const decision = DraftDecision(1, 1);
          expect(
            (await fixture.reply(fixture.send(BeginDraftDecision(decision))))
                .error,
            isNull,
          );
          expect(
            (await fixture.next<BleBridgeRetirePreflight>()).scope,
            prepare.scope,
          );
          final refused = await fixture.reply(
            fixture.send(CommitBleStart(prepared)),
          );
          expect(refused.error?.host, CoordinationFault.stopped);
          expect(fixture.worker.snapshot.operation, isNull);
          expect(fixture.worker.snapshot.deviceCheck, isNull);
          expect(_readStoredStates(fixture.directory), isEmpty);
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
            (await fixture.reply(fixture.send(EndDraftDecision(decision))))
                .error,
            isNull,
          );
          expect(
            (await fixture.reply(fixture.send(CommitBleStart(prepared))))
                .error
                ?.host,
            CoordinationFault.stopped,
          );
          expect(fixture.worker.snapshot.operation, isNull);
          expect(fixture.worker.snapshot.deviceCheck, isNull);

          // The successor Commit crosses the worker before the second freeze.
          // Its held Open and its original lease must survive that decision.
          await fixture.commit(start(2));
          final open = await fixture.next<BleBridgeOpen>();
          final lease = open.grant.scope.lease;
          expect(lease, greaterThan(prepare.scope.lease));
          var closeCount = 0;
          fixture.onClose = (message) {
            closeCount++;
            fixture.replyToClose(message);
          };
          const nextDecision = DraftDecision(2, 1);
          expect(
            (await fixture.reply(
              fixture.send(BeginDraftDecision(nextDecision)),
            )).error,
            isNull,
          );
          expect(fixture.worker.gate.state, DeviceGateState.occupied);
          expect(fixture.worker.gate.generation, lease);
          expect(
            fixture.worker.snapshot.operation?.cancelRequested,
            isNot(true),
          );
          expect(
            fixture.worker.snapshot.deviceCheck?.cancelApplied,
            isNot(true),
          );
          expect(closeCount, 0);
          expect(
            (await fixture.reply(fixture.send(EndDraftDecision(nextDecision))))
                .error,
            isNull,
          );
          open.replies.send(
            BleBridgeOpenFailed(
              runtime: open.runtime,
              attempt: open.attempt,
              sequence: 1,
              nativeGeneration: null,
              request: open.request,
              failure: BleBridgeFailure.unavailable,
            ),
          );
          final settled = await fixture.when(
            (s) => s.gate == DeviceGateState.free,
          );
          if (kind == BleBridgeStartKind.diagnostic) {
            expect(settled.operation?.attemptId, 2);
            expect(
              settled.operation?.logical,
              LogicalReason.initializationFailed,
            );
            expect(await fixture.history(), [settled.operation?.runId]);
          } else {
            expect(settled.deviceCheck?.id, 2);
            expect(settled.deviceCheck?.cancelApplied, isFalse);
            expect(await fixture.history(), isEmpty);
          }
          expect(closeCount, 1);
        } finally {
          await fixture.close();
        }
      },
    );
  }

  for (final kind in BleBridgeStartKind.values) {
    for (final stop in [false, true]) {
      test(
        '${stop ? 'Stop retires' : 'Cancel retires'} ${kind.name} Prepare with root silent',
        () async {
          final fixture = await _WorkerFixture.start();
          try {
            final cutoff = fixture.clock.now() + const Duration(seconds: 10);
            final start = kind == BleBridgeStartKind.check
                ? fixture.check(1)
                : fixture.diagnostic(1);
            final id = fixture.send(PrepareBleStart(start, cutoff));
            final pending = await fixture.next<BleBridgePreflight>();
            final command = stop
                ? const StopRuntime()
                : switch (kind) {
                    BleBridgeStartKind.check => const CancelDeviceCheck(7, 1),
                    BleBridgeStartKind.diagnostic =>
                      const CancelRecordedDiagnostic(7, 1),
                  };
            expect((await fixture.reply(fixture.send(command))).error, isNull);
            expect(
              (await fixture.reply(id)).error?.host,
              stop
                  ? CoordinationFault.stopped
                  : CoordinationFault.startCanceled,
            );
            expect(
              (await fixture.next<BleBridgeRetirePreflight>()).scope,
              pending.scope,
            );
            var evidenceReads = 0;
            fixture.onEvidence = () => evidenceReads++;
            await fixture.replayApproval(pending);
            expect(evidenceReads, 0);
            expect(fixture.worker.gate.state, DeviceGateState.free);
            expect(fixture.worker.snapshot.deviceCheck, isNull);
            expect(fixture.worker.snapshot.operation, isNull);
            expect(_readStoredStates(fixture.directory), isEmpty);

            if (!stop) {
              final successor = kind == BleBridgeStartKind.check
                  ? fixture.check(2)
                  : fixture.diagnostic(2);
              final nextId = fixture.send(PrepareBleStart(successor, cutoff));
              final next = await fixture.next<BleBridgePreflight>();
              expect(next.scope.lease, greaterThan(pending.scope.lease));
              await fixture.replayApproval(pending);
              expect(evidenceReads, 0);
              expect(fixture.replies[nextId]?.isCompleted ?? false, isFalse);
              expect(fixture.worker.gate.state, DeviceGateState.occupied);
              expect(fixture.worker.gate.generation, next.scope.lease);
              expect(fixture.worker.snapshot.deviceCheck, isNull);
              expect(fixture.worker.snapshot.operation, isNull);
              expect(_readStoredStates(fixture.directory), isEmpty);

              fixture.approve(next);
              final prepared =
                  (await fixture.reply(nextId)).value! as BleStartPrepared;
              expect(prepared.scope, next.scope);
              expect(evidenceReads, greaterThan(0));
            }
          } finally {
            await fixture.close();
          }
        },
      );
    }
  }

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
      final attempts = fixture.worker.attempts;
      expect((attempts.requests, attempts.children), (1, 1));
      expect(attempts.retained.single.grant?.scope, committed.scope);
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
      expect(attempts.children, 1);
      // Apply Cancel before start can reach Open, or return an affirmative
      // no-submission Release if Open has already reached the fake endpoint.
      await fixture.reply(fixture.send(const CancelRecordedDiagnostic(7, 1)));
      await fixture.close();
    },
  );
}

enum _RecordingCase {
  invalidParameters,
  registrationRollback,
  cancelAfterCommit,
  expiredFactoryEvidence,
  openFailure,
}

void _recordedBleAdmissionTests() {
  test(
    'a released BLE Check with an unresolved reply still blocks recorded Start',
    () async {
      final probe = await _RecordingProbe.start(clearCommandHold: false);
      final fixture = probe.worker;
      try {
        await fixture.leaveUnresolvedBleWrite();
        await fixture.next<BleBridgeRetirePreflight>();
        final child = fixture.worker.attempts.retained.single;
        expect(child.nativeAttempt, isNotNull);
        expect(child.nativeGeneration, isNotNull);
        expect(
          child.nativeWrites.values.last.disposition,
          CommandDisposition.unresolved,
        );
        expect(fixture.worker.snapshot.deviceCheck!.gateReleased, isTrue);
        expect(fixture.worker.snapshot.deviceCheck!.released, isTrue);
        final prepare = fixture.send(
          PrepareBleStart(
            fixture.diagnostic(1),
            fixture.clock.now() + const Duration(seconds: 2),
          ),
        );
        fixture.approve(await fixture.next<BleBridgePreflight>());
        expect(
          (await fixture.reply(prepare)).error?.host,
          CoordinationFault.commandPathUnverified,
        );
        await fixture.next<BleBridgeRetirePreflight>();
        expect(fixture.worker.gate.state, DeviceGateState.free);
        expect(fixture.worker.snapshot.operation, isNull);
        expect(probe.storage.records, 0);
        expect(probe.factoryRows, isEmpty);
        expect(await fixture.history(), [probe.oldRun.runId.value]);
      } finally {
        await fixture.close();
      }
    },
  );

  for (final reason in [
    CoordinationFault.commandPathUnverified,
    CoordinationFault.bleAdmissionTimeout,
    CoordinationFault.startCanceled,
    CoordinationFault.stopped,
  ]) {
    test(
      'recorded BLE ${reason.name} preserves history and skips I/O',
      () async {
        final probe = await _RecordingProbe.start(
          provideEvidence: reason != CoordinationFault.commandPathUnverified,
        );
        final fixture = probe.worker;
        try {
          final cutoff = fixture.clock.now() + const Duration(seconds: 1);
          final prepare = fixture.send(
            PrepareBleStart(fixture.diagnostic(1), cutoff),
          );
          final pending = await fixture.next<BleBridgePreflight>();
          if (reason == CoordinationFault.bleAdmissionTimeout) {
            fixture.clock.current = cutoff;
            fixture.clock.fireDue();
          } else if (reason == CoordinationFault.startCanceled) {
            final canceled = await fixture.reply(
              fixture.send(const CancelRecordedDiagnostic(7, 1)),
            );
            expect(canceled.value, isA<Accepted>());
          }
          fixture.approve(pending);
          if (reason == CoordinationFault.stopped) {
            final prepared =
                (await fixture.reply(prepare)).value! as BleStartPrepared;
            const decision = DraftDecision(1, 1);
            await fixture.reply(fixture.send(BeginDraftDecision(decision)));
            final refused = await fixture.reply(
              fixture.send(CommitBleStart(prepared)),
            );
            expect(refused.error?.host, reason);
            await fixture.reply(fixture.send(EndDraftDecision(decision)));
            final replay = await fixture.reply(
              fixture.send(CommitBleStart(prepared)),
            );
            expect(replay.error?.host, reason);
          } else {
            expect((await fixture.reply(prepare)).error?.host, reason);
          }
          expect(fixture.worker.attempts.requests, 1);
          expect(fixture.worker.attempts.children, 0);
          // A spurious Commit or Open ahead of retirement fails this read.
          await fixture.next<BleBridgeRetirePreflight>();
          expect(fixture.worker.snapshot.operation, isNull);
          expect(fixture.worker.gate.state, DeviceGateState.free);
          expect(probe.storage.resolves, 0);
          expect(probe.storage.records, 0);
          expect(probe.factoryRows, isEmpty);
          expect(await fixture.history(), [probe.oldRun.runId.value]);
        } finally {
          await fixture.close();
        }
      },
    );
  }

  test(
    'expired BLE evidence before registration records ownership denial',
    () async {
      final probe = await _RecordingProbe.start();
      final fixture = probe.worker;
      try {
        probe.storage.beforeRecord = probe.expireEvidence;
        await fixture.commit(
          StartRecordedDiagnostic(1, fixture.target, diagnosticRequest()),
        );
        final settled = await fixture.when(
          (s) =>
              s.operation?.attemptId == 1 &&
              s.operation!.done &&
              s.gate == DeviceGateState.free,
        );
        await fixture.next<BleBridgeRetirePreflight>();
        expect(
          settled.operation!.error?.host,
          CoordinationFault.commandPathUnverified,
        );
        expect(settled.operation!.runId, isNull);
        expect(probe.factoryRows, isEmpty);
        expect(await fixture.history(), [probe.oldRun.runId.value]);
        expect(
          fixture.worker.lastAdmission!.restrictions,
          contains(DeviceRestriction.ownership),
        );
      } finally {
        await fixture.close();
      }
    },
  );

  for (final mode in _RecordingCase.values) {
    test(
      'recorded BLE ${mode.name} keeps record and transport facts separate',
      () async {
        final probe = await _RecordingProbe.start();
        final fixture = probe.worker;
        final registrationEntered = Completer<void>();
        final allowRegistration = Completer<void>();
        Map<String, String>? committedRows;
        int? cancellation;
        try {
          probe.storage.beforeRecord = () {
            probe.control.beforeCommit = () async {
              registrationEntered.complete();
              await allowRegistration.future;
              if (mode == _RecordingCase.registrationRollback) {
                probe.control.afterCommit = null;
                throw StateError('PRIVATE REGISTRATION ERROR');
              }
            };
            probe.control.afterCommit = () {
              probe.events.add('registration commit');
              committedRows = probe.readRows();
              if (mode == _RecordingCase.cancelAfterCommit) {
                cancellation = fixture.send(
                  const CancelRecordedDiagnostic(7, 1),
                );
              } else if (mode == _RecordingCase.expiredFactoryEvidence) {
                probe.expireEvidence();
              }
            };
          };
          final start = StartRecordedDiagnostic(
            1,
            fixture.target,
            mode == _RecordingCase.invalidParameters
                ? PingParameterRequest(content: const [0, 255])
                : diagnosticRequest(),
          );
          await fixture.commit(start);
          if (mode != _RecordingCase.invalidParameters) {
            await registrationEntered.future;
            expect(probe.readRows().keys, [probe.oldRun.runId.value]);
            expect(probe.factoryRows, isEmpty);
            expect(fixture.worker.snapshot.operation?.runId, isNull);
          }
          allowRegistration.complete();
          if (mode == _RecordingCase.openFailure) {
            final open = await fixture.next<BleBridgeOpen>();
            probe.events.add('Open');
            expect(probe.events, ['registration commit', 'factory', 'Open']);
            open.replies.send(
              BleBridgeOpenFailed(
                runtime: open.runtime,
                attempt: open.attempt,
                sequence: 1,
                nativeGeneration: null,
                request: open.request,
                failure: BleBridgeFailure.unavailable,
              ),
            );
          }
          final settled = await fixture.when(
            (s) =>
                s.operation?.attemptId == 1 &&
                s.operation!.done &&
                s.gate == DeviceGateState.free,
          );
          await fixture.next<BleBridgeRetirePreflight>();
          final status = settled.operation!;
          expect(status.resourcesReleased, isTrue);
          if (mode == _RecordingCase.expiredFactoryEvidence) {
            expect(
              fixture.worker.lastAdmission!.restrictions,
              contains(DeviceRestriction.ownership),
            );
          }
          switch (mode) {
            case _RecordingCase.invalidParameters:
              expect(status.error?.core, CoreErrorCode.invalidInput);
              expect(status.registration, isNull);
              expect(status.summary, isNull);
              expect(probe.storage.records, 0);
            case _RecordingCase.registrationRollback:
              expect(status.registration!.state, RecordingSaveState.failed);
              expect(status.runId, isNull);
              expect(status.summary, isNull);
              expect(
                status.logicalSave!.state,
                RecordingSaveState.notAttempted,
              );
              expect(
                status.cleanupSave!.state,
                RecordingSaveState.notAttempted,
              );
              expect(status.coreCleanup, CleanupState.notRequired);
              expect(status.hostCleanup, CleanupState.notRequired);
            case _RecordingCase.cancelAfterCommit:
            case _RecordingCase.expiredFactoryEvidence:
            case _RecordingCase.openFailure:
              final runId = status.runId!;
              expect(committedRows, {
                probe.oldRun.runId.value: 'settled',
                runId: 'prepared',
              });
              expect(status.registration!.state, RecordingSaveState.committed);
              expect(status.logicalSave!.state, RecordingSaveState.committed);
              expect(status.cleanupSave!.finalCleanup, isTrue);
              final row = await fixture.read(runId);
              expect(row.result!.reason, status.logical);
              expect(row.cleanup.aggregate, status.aggregate);
              if (mode == _RecordingCase.cancelAfterCommit) {
                expect(
                  (await fixture.reply(cancellation!)).value,
                  isA<Accepted>(),
                );
                expect(status.logical, LogicalReason.canceled);
                expect(status.coreCleanup, CleanupState.notRequired);
              } else {
                expect(
                  status.logical,
                  mode == _RecordingCase.expiredFactoryEvidence
                      ? LogicalReason.unexpectedFailure
                      : LogicalReason.initializationFailed,
                );
                expect(probe.factoryRows.single, committedRows);
              }
          }
          if (mode == _RecordingCase.openFailure ||
              mode == _RecordingCase.expiredFactoryEvidence) {
            expect(probe.factoryRows, hasLength(1));
          } else {
            expect(probe.factoryRows, isEmpty);
          }
          expect(await fixture.history(), [
            ?status.runId,
            probe.oldRun.runId.value,
          ]);
        } finally {
          if (!allowRegistration.isCompleted) allowRegistration.complete();
          await fixture.close();
        }
      },
    );
  }
  for (final timerFirst in [true, false]) {
    test('silent BLE Responder at expiry timerFirst=$timerFirst', () async {
      final fixture = await _WorkerFixture.start(
        evidenceValidUntil: () => const Duration(seconds: 2),
      );
      fixture.releaseGeneration = 1;
      try {
        await fixture.commit(
          StartRecordedDiagnostic(
            1,
            fixture.target,
            diagnosticRequest(respond: true),
          ),
        );
        final open = await fixture.next<BleBridgeOpen>();
        await fixture.serveCommands(open, 1, [0x16, 0x01, 0x0a]);
        while (true) {
          final event = await fixture.next<Object>();
          if (event is BleBridgeWriteSettled) break;
          expect(event, isA<BleBridgeFrameConsumed>());
        }
        final link = fixture.worker.attempts.latest!.link;
        expect(link.resources[LinkResource.inbox], ReleaseState.acquired);
        fixture.clock.current = open.evidenceCutoff;
        if (timerFirst) fixture.clock.fireDue();
        final settled = await fixture.when(
          (s) => s.operation?.done == true && s.gate == DeviceGateState.free,
        );
        expect(
          settled.operation!.logical,
          timerFirst
              ? LogicalReason.receptionFailed
              : LogicalReason.sessionFailed,
        );
        expect(link.resources[LinkResource.inbox], ReleaseState.released);
        expect(link.submissions, 3);
        expect(fixture.clock.hasActiveTimers, isFalse);
      } finally {
        await fixture.close();
      }
    });
  }
  for (final failLogicalSave in [false, true]) {
    test(
      'BLE Ping keeps protocol and release evidence when logical save fails=$failLogicalSave',
      () async {
        final probe = await _RecordingProbe.start();
        final fixture = probe.worker;
        final closeHeld = Completer<BleBridgeClose>();
        fixture.onClose = closeHeld.complete;
        const nativeGeneration = 1;
        fixture.releaseGeneration = nativeGeneration;
        try {
          probe.storage.beforeRecord = () => probe.control.afterCommit = () {
            probe.events.add('registration commit');
          };
          await fixture.commit(fixture.diagnostic(1));
          final open = await fixture.next<BleBridgeOpen>();
          probe.events.add('Open');
          expect(probe.events, ['registration commit', 'factory', 'Open']);
          expect(probe.factoryRows.single.values, contains('prepared'));
          if (failLogicalSave) {
            probe.control.beforeCommit = () async {
              throw StateError('PRIVATE LOGICAL SAVE');
            };
          }
          await fixture.serveCommands(open, nativeGeneration, [
            0x16,
            0x01,
            0x0a,
            0x3e,
            0x0a,
          ]);
          final close = await closeHeld.future;
          final pending = await fixture.when(
            (s) =>
                s.operation?.logicalSave != null &&
                s.operation?.cleanupSave?.state == RecordingSaveState.committed,
          );
          final status = pending.operation!;
          final runId = status.runId!;
          final summary = status.summary! as PingSummary;
          expect(summary.reason, LogicalReason.completed);
          expect(summary.roundTripSucceeded, isTrue);
          expect(summary.applicationRttUs, isNotNull);
          expect(status.done, isFalse);
          expect(status.resourcesReleased, isFalse);
          expect(status.coreCleanup, CleanupState.pending);
          expect(status.hostCleanup, CleanupState.notRequired);
          expect(status.observerCleanup, CleanupState.pending);
          expect(status.cleanupSave!.finalCleanup, isFalse);
          expect(
            status.logicalSave!.state,
            failLogicalSave
                ? RecordingSaveState.failed
                : RecordingSaveState.committed,
          );
          expect(pending.gate, DeviceGateState.occupied);
          final pendingRow = await fixture.read(runId);
          expect(pendingRow.cleanup.core.state, CleanupState.pending);
          if (failLogicalSave) {
            expect(status.logicalSave!.error, CoreErrorCode.storageWriteFailed);
            expect(pendingRow.recordState, DiagnosticRecordState.prepared);
            expect(pendingRow.result, isNull);
          } else {
            expect(pendingRow.recordState, DiagnosticRecordState.settled);
            expect(
              (pendingRow.result! as PingSummary).roundTripSucceeded,
              isTrue,
            );
          }
          Future<CoordinationFault?> tryNextCheck() async {
            final next = fixture.send(
              PrepareBleStart(
                fixture.check(1),
                fixture.clock.now() + const Duration(seconds: 2),
              ),
            );
            return (await fixture.reply(next)).error?.host;
          }

          expect(await tryNextCheck(), CoordinationFault.deviceBusy);
          fixture.clock.current += const Duration(seconds: 10);
          fixture.clock.fireDue();
          final uncertain = await fixture.when(
            (s) => s.gate == DeviceGateState.quarantined,
          );
          expect(uncertain.operation!.resourcesReleased, isFalse);
          expect(await tryNextCheck(), CoordinationFault.stopped);
          fixture.replyToClose(close);
          final settled = await fixture.when(
            (s) => s.operation?.done == true && s.gate == DeviceGateState.free,
          );
          final done = settled.operation!;
          expect(done.resourcesReleased, isTrue);
          expect(done.observerCleanup, CleanupState.succeeded);
          expect(done.summary, same(summary));
          expect(done.cleanupSave!.state, RecordingSaveState.committed);
          expect(done.cleanupSave!.finalCleanup, isTrue);
          expect(done.fullySuccessful, !failLogicalSave);
          final finalRow = await fixture.read(runId);
          expect(finalRow.cleanup.core.state, CleanupState.succeeded);
          expect(
            finalRow.result?.reason,
            failLogicalSave ? null : LogicalReason.completed,
          );
          expect(await fixture.history(), [runId, probe.oldRun.runId.value]);
          expect(probe.factoryRows, hasLength(1));
        } finally {
          fixture.onClose = null;
          if (closeHeld.isCompleted) {
            fixture.replyToClose(await closeHeld.future);
          }
          await fixture.close();
        }
      },
    );
  }
}

final class _RecordingProbe {
  static Future<_RecordingProbe> start({
    bool provideEvidence = true,
    bool clearCommandHold = true,
  }) async {
    final control = HistoryControl();
    final oldRun = sample(47);
    late final ControlledStorage storage;
    Duration? evidenceCutoff;
    final worker = await _WorkerFixture.start(
      provideEvidence: provideEvidence,
      clearCommandHold: clearCommandHold,
      evidenceValidUntil: () => evidenceCutoff,
      openStorage: (directory) async {
        final fixture = Fixture(dataDirectory: directory);
        final inner = await fixture.open(control: control);
        await fixture.seed(inner, [oldRun]);
        await inner.history.waitForMaintenance();
        return storage = ControlledStorage(inner);
      },
    );
    final probe = _RecordingProbe(worker, storage, control, oldRun, () {
      evidenceCutoff = worker.clock.now();
    });
    storage.beforeFactory = () {
      probe.events.add('factory');
      probe.factoryRows.add(probe.readRows());
    };
    return probe;
  }

  _RecordingProbe(
    this.worker,
    this.storage,
    this.control,
    this.oldRun,
    this.expireEvidence,
  );
  final _WorkerFixture worker;
  final ControlledStorage storage;
  final HistoryControl control;
  final DiagnosticRun oldRun;
  final void Function() expireEvidence;
  final events = <String>[];
  final factoryRows = <Map<String, String>>[];

  Map<String, String> readRows() => _readStoredStates(worker.directory);
}

// The writer's uncommitted transaction is invisible to this connection.
Map<String, String> _readStoredStates(Directory directory) {
  final reader = sqlite3.open(
    '${directory.path}/meshchan.sqlite',
    mode: OpenMode.readOnly,
  );
  try {
    return {
      for (final row in reader.select(
        'SELECT run_id, record_state FROM stored_runs',
      ))
        row['run_id'] as String: row['record_state'] as String,
    };
  } finally {
    reader.close();
  }
}

final class _WorkerFixture {
  static Future<_WorkerFixture> start({
    Future<CoreStorage> Function(Directory)? openStorage,
    CompanionTransportFactory? createCheckTransport,
    WiredProof? Function(WiredRiskRequest)? wiredEvidence,
    Duration? Function()? evidenceObservedAt,
    Duration? Function()? evidenceValidUntil,
    bool provideEvidence = true,
    bool clearCommandHold = true,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'ble-start-admission-',
    );
    final fixture = _WorkerFixture(
      directory,
      openStorage,
      createCheckTransport,
      wiredEvidence,
      evidenceObservedAt,
      evidenceValidUntil,
      provideEvidence,
      clearCommandHold,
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
    WiredProof? Function(WiredRiskRequest)? wiredEvidence,
    Duration? Function()? evidenceObservedAt,
    Duration? Function()? evidenceValidUntil,
    bool provideEvidence,
    bool clearCommandHold,
  ) {
    messages = StreamIterator(ordered);
    control.listen((message) {
      if (message is BleBridgeClose) {
        (onClose ?? replyToClose)(message);
      }
    });
    worker = runZoned(
      () => WorkerDispatcher(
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
        wiredEvidence: wiredEvidence,
        bleEvidence: provideEvidence
            ? _Evidence(
                () => onEvidence?.call(),
                evidenceObservedAt,
                evidenceValidUntil,
                clearCommandHold,
              )
            : null,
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
      ),
      zoneSpecification: ZoneSpecification(
        runUnary: <R, T>(self, parent, zone, callback, argument) {
          final result = parent.runUnary(zone, callback, argument);
          // Acknowledge only after the actual bridge control callback ran.
          if (argument is BleBridgePreflightResult) {
            _approvalProcessed?.complete(argument.scope);
          }
          return result;
        },
      ),
    );
  }

  final Directory directory;
  final controller = ReceivePort(),
      ordered = ReceivePort(),
      control = ReceivePort();
  final events = StreamController<WorkerEvent>.broadcast();
  final replies = <int, Completer<RequestReply>>{};
  final clock = ManualDeadlineClock();
  final target = BleTarget(selectionId: 'transient-selection');
  late final StreamIterator<Object?> messages;
  late final WorkerDispatcher worker;
  late final BleBridgeAttach attachment;
  int? releaseGeneration;
  void Function(BleBridgeClose)? onClose;
  void Function()? onEvidence;
  Completer<BleBridgeScope>? _approvalProcessed;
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

  Future<RuntimeSnapshot> when(bool Function(RuntimeSnapshot) predicate) {
    final current = worker.snapshot;
    return predicate(current)
        ? Future.value(current)
        : events.stream
              .where((event) => event is SnapshotEvent)
              .cast<SnapshotEvent>()
              .map((event) => event.snapshot)
              .firstWhere(predicate)
              .timeout(const Duration(seconds: 5));
  }

  Future<void> commit(DeviceStartRequest start) async {
    final prepare = send(
      PrepareBleStart(start, clock.now() + const Duration(seconds: 2)),
    );
    approve(await next<BleBridgePreflight>());
    final prepared = (await reply(prepare)).value! as BleStartPrepared;
    expect(
      (await reply(send(CommitBleStart(prepared)))).value,
      isA<Accepted>(),
    );
    await next<BleBridgeCommit>();
  }

  Future<List<String>> history() async {
    final query = await reply(send(const QueryHistory(HistorySelection())));
    final value = query.value! as HistoryPageValue;
    return value.page.items.map((row) => row.runId.value).toList();
  }

  Future<DiagnosticRun> read(String id) async {
    final value =
        (await reply(send(ReadHistory(id)))).value! as HistoryRunValue;
    return value.run;
  }

  Future<void> serveCommands(
    BleBridgeOpen open,
    int nativeGeneration,
    List<int> commands,
  ) async {
    final peer = DiagnosticFixtureTransport();
    var sequence = 1, frame = 0;
    open.replies.send(
      BleBridgeReady(
        runtime: open.runtime,
        attempt: open.attempt,
        sequence: sequence,
        nativeGeneration: nativeGeneration,
        request: open.request,
        sendLimit: 176,
      ),
    );
    final notifications = peer.frames.listen((bytes) {
      open.replies.send(
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          sequence: ++sequence,
          nativeGeneration: nativeGeneration,
          frame: ++frame,
          bytes: bytes,
        ),
      );
    });
    try {
      for (final command in commands) {
        Object event;
        do {
          event = await next<Object>();
        } while (event is BleBridgeFrameConsumed ||
            event is BleBridgeWriteSettled);
        expect(event, isA<BleBridgeWrite>());
        final write = event as BleBridgeWrite;
        expect(write.bytes.first, command);
        open.replies.send(
          BleBridgeWriteResult(
            runtime: open.runtime,
            attempt: open.attempt,
            sequence: ++sequence,
            nativeGeneration: nativeGeneration,
            write: write.write,
          ),
        );
        await peer.sendFrame(write.bytes);
      }
    } finally {
      await notifications.cancel();
      await peer.close();
    }
  }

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

  Future<void> replayApproval(BleBridgePreflight request) async {
    final processed = _approvalProcessed = Completer<BleBridgeScope>();
    try {
      approve(request);
      expect(
        await processed.future.timeout(const Duration(seconds: 5)),
        request.scope,
      );
    } finally {
      _approvalProcessed = null;
    }
  }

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

final class _FailedOpenTransport extends DeviceFixtureTransport {
  _FailedOpenTransport(Completer<void> barrier) : super(openBarrier: barrier);

  @override
  Future<void> open() async {
    await super.open();
    throw StateError('Connection failed');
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
  ConnectionRepository get connections => inner.connections;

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
  const _Evidence(
    this.onRead,
    this.observedAt,
    this.validUntil,
    this.clearCommandHold,
  );
  final void Function() onRead;
  final Duration? Function()? observedAt, validUntil;
  final bool clearCommandHold;

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    onRead();
    if (!clearCommandHold && request.purpose == BleEvidencePurpose.clearHold) {
      return null;
    }
    return BlePathQuiescence(
      runtime: request.runtime,
      target: request.target,
      path: request.path,
      observedAt: observedAt?.call() ?? request.now,
      validUntil:
          validUntil?.call() ?? request.now + const Duration(seconds: 30),
    );
  }
}

Matcher _hostFault(CoordinationFault fault) =>
    isA<RuntimeFault>().having((error) => error.host, 'host fault', fault);

enum _HostCommand {
  sendPrepared,
  commitCount,
  sendLateDiagnosticCommitFacts,
  finishCleanup,
}

final class _HostFixture {
  static Future<_HostFixture> start({bool holdDiagnosticCommit = false}) async {
    final fixture = _HostFixture(holdDiagnosticCommit: holdDiagnosticCommit);
    await fixture.runtime.start();
    fixture.worker = await fixture.next<SendPort>();
    return fixture;
  }

  _HostFixture({required bool holdDiagnosticCommit}) {
    messages = StreamIterator(events);
    runtime = RuntimeController(
      resolveDirectory: () async => '/unused',
      bleDiscovery: BleDiscoveryOwner(backend),
      bleClock: clock,
      entry: _hostFixtureEntry(
        events.sendPort,
        holdDiagnosticCommit: holdDiagnosticCommit,
      ),
    );
  }

  final backend = FakeBleBackend();
  final clock = ManualDeadlineClock();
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
    worker.send(_HostCommand.finishCleanup);
    expect((await runtime.shutdown()).canExit, isTrue);
    await messages.cancel();
    events.close();
    await backend.detach();
  }
}

void Function(WorkerBootstrap) _hostFixtureEntry(
  SendPort observer, {
  required bool holdDiagnosticCommit,
}) => (b) {
  final port = ReceivePort();
  final snapshot = RuntimeSnapshot(
    generation: b.generation,
    phase: RuntimePhase.ready,
    owner: OwnerFact.held,
  );
  int? preparingId;
  PrepareBleStart? preparing;
  DeviceStartRequest? accepted;
  RequestReply? heldReply;
  var commits = 0;
  final cleanup = Completer<void>();
  port.listen((message) async {
    switch (message) {
      case _HostCommand.finishCleanup:
        cleanup.complete();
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
      case _HostCommand.sendLateDiagnosticCommitFacts:
        b.events.send(heldReply!);
        b.events.send(
          SnapshotEvent(
            b.generation,
            RuntimeSnapshot(
              generation: b.generation,
              sequence: 1,
              phase: RuntimePhase.ready,
              owner: OwnerFact.held,
              operation: OperationSnapshot(
                generation: 1,
                attemptId: preparing!.start.id,
                runId: 'late-durable-run',
                done: true,
                coreDoneObserved: true,
                observerCleanupComplete: true,
                coreCleanup: CleanupState.succeeded,
                hostCleanup: CleanupState.notRequired,
                aggregate: CleanupState.succeeded,
              ),
            ),
          ),
        );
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
          case CommitBleStart():
            commits++;
            final reply = RequestReply(
              b.generation,
              id,
              value: const Accepted(),
            );
            if (holdDiagnosticCommit &&
                request.prepared.scope.kind == BleBridgeStartKind.diagnostic) {
              heldReply = reply;
              observer.send(request);
            } else {
              accepted = preparing!.start;
              b.events.send(reply);
            }
          case ShutdownRuntime():
            // Host failure may initiate shutdown before the harness releases
            // the accepted Commit's registration and resource observations.
            if (holdDiagnosticCommit) await cleanup.future;
            // Acknowledged starts in this fixture acquire no native resources.
            final start = accepted;
            b.events.send(
              ReleaseReport(
                b.generation,
                id,
                RuntimeSnapshot(
                  generation: b.generation,
                  phase: RuntimePhase.closed,
                  owner: OwnerFact.released,
                  storage: StorageState.closed,
                  deviceCheck: start is StartDeviceCheck
                      ? DeviceCheckSnapshot(
                          id: start.id,
                          lease: 1,
                          target: start.target,
                          options: start.options,
                          settled: true,
                          gateReleased: true,
                        )
                      : null,
                  operation: start is StartRecordedDiagnostic
                      ? OperationSnapshot(
                          generation: 1,
                          attemptId: start.id,
                          done: true,
                          noResourcesAcquired: true,
                        )
                      : null,
                  stopReceived: true,
                  stopApplied: true,
                  admissionPaused: true,
                ),
                true,
              ),
            );
          default:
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
