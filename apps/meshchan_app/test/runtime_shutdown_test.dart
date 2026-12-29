import 'dart:async';
import 'dart:isolate';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show FilledButton, Size, ValueKey;
import 'package:meshchan_app/app.dart';

import 'support/connection_ui.dart';

import 'package:meshchan_app/runtime/recovery.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';

import 'package:flutter_test/flutter_test.dart';
import "package:meshchan_core/meshchan_core.dart"
    show CleanupState, RecordingSaveState, StorageState;
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget, TcpTarget;

import '../tool/diagnostic_fixture.dart' show diagnosticRequest;
import 'ble/support/fake_ble_backend.dart';

void main() {
  testWidgets(
    'R08 keeps text and refuses recovery after exit without Shutdown',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final probe = _WorkerProbe();
      addTearDown(probe.dispose);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused',
        entry: _controlledEntry(probe.port.sendPort, false),
      );
      final ui = ConnectionUi(tester, runtime);
      var attempts = 0;
      final session = RuntimeRecovery(
        runtime,
        ui.quit,
        permitted: () => true,
        create: (_) {
          attempts++;
          throw StateError('Unexpected recovery');
        },
      );
      await tester.runAsync(runtime.start);
      await ui.until(() => probe.seen.whereType<_WorkerReady>().isNotEmpty);
      final worker = probe.seen.whereType<_WorkerReady>().single;
      await tester.runAsync(
        () => ui.quit.editor.select(
          'fixture',
          ({required unknown}) async => LeaveChoice.continueEditing,
        ),
      );
      addTearDown(() => worker.commands.send(_WorkerControl.exit));
      MeshchanApp window() => MeshchanApp(
        recovery: session,
        desktopCommands: ui.commands,
        probe: (_) => throw StateError('Unexpected probe'),
      );
      await tester.pumpWidget(window());
      await ui.until(() => runtime.pendingCount == 0);
      const local = '中文  ';
      await tester.enterText(find.byKey(const ValueKey('draft-body')), local);
      worker.commands.send(_WorkerControl.exit);
      await ui.until(() => runtime.openPortCount == 0);
      // The port count alone does not settle the shared close observation.
      ShutdownOutcome? observed;
      unawaited(runtime.shutdown().then((result) => observed = result));
      await ui.until(() => observed != null);
      expect(observed!.canExit, isFalse);
      expect(runtime.retirement.owner, OwnerFact.unknown);
      expect(find.text(local), findsOneWidget);
      final button = find.widgetWithText(FilledButton, 'Recover runtime');
      for (var i = 0; i < 2; i++) {
        expect(tester.widget<FilledButton>(button).onPressed, isNull);
        await tester.tap(button);
        await tester.pumpWidget(window());
        await tester.pump(const Duration(minutes: 1));
      }
      await ui.click(find.text('Device').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Saving is unavailable'), findsOneWidget);
      await tester.tap(find.text('Continue editing'));
      await tester.pumpAndSettle();
      expect(find.text(local), findsOneWidget);
      expect(attempts, 0);
      expect(probe.seen.whereType<_ShutdownSeen>(), isEmpty);
      await ui.unmount();
    },
  );

  test('exit before proof enables only one explicit replacement', () async {
    final probe = _WorkerProbe();
    addTearDown(probe.dispose);
    final dir = Directory.systemTemp.createTempSync();
    final backend = FakeBleBackend();
    final discovery = BleDiscoveryOwner(backend);
    final runtime = RuntimeController(
      bleDiscovery: discovery,
      resolveDirectory: () async => dir.path,
      entry: _controlledEntry(probe.port.sendPort, false),
    );
    final old = DraftQuitCoordinator(runtime);
    final generations = [runtime];
    final session = RuntimeRecovery(
      runtime,
      old,
      permitted: () => true,
      create: (prior) {
        final next = RuntimeController(
          bleDiscovery: discovery,
          resolveDirectory: () async => dir.path,
          inheritedCommands: prior.retirement.commands,
        );
        generations.add(next);
        return next;
      },
    );
    await runtime.start();
    final worker = await probe.waitFor<_WorkerReady>((_) => true);
    addTearDown(() async {
      worker.commands.send(_WorkerControl.exit);
      if (session.owner.openPortCount != 0) await session.owner.shutdown();
      old.disposeEditors();
      if (old != session.documents) session.documents.disposeEditors();
      await backend.detach();
      if (session.owner.retirement.canReplace) dir.deleteSync(recursive: true);
    });
    final g = runtime.generation;
    runtime.reportHostFailure();
    final close = await probe.waitFor<_ShutdownSeen>((_) => true);
    worker.commands.send(_WorkerControl.exit);
    await _state(runtime, (s) => s.workerExited);
    expect(runtime.openPortCount, 1);
    expect(await session.recover(g), isFalse);
    worker.events.send(_release(g + 1, close.id));
    worker.events.send(_release(g, close.id + 1));
    worker.events.send(
      ReleaseReport(
        g,
        close.id,
        RuntimeSnapshot(
          generation: g,
          phase: RuntimePhase.closed,
          owner: OwnerFact.held,
          storage: StorageState.open,
        ),
        true,
      ),
    );
    expect(await session.recover(g), isFalse);
    expect(generations, hasLength(1));
    expect(dir.listSync(), isEmpty);
    final done = runtime.changes.drain<void>();
    worker.events.send(_release(g, close.id));
    await done;
    expect(runtime.openPortCount, 0);
    expect(runtime.retirement.bridgePortCount, 0);
    expect(session.canRecover, isTrue);
    expect(generations, hasLength(1));
    expect(dir.listSync(), isEmpty);
    final first = session.recover(g);
    expect(identical(first, session.recover(g)), isTrue);
    expect(await first, isTrue, reason: session.failure);
    expect(generations, hasLength(2));
    expect(session.documents.history.page!.items, isEmpty);
    expect(session.owner.snapshot.owner, OwnerFact.held);
    expect(session.owner.openPortCount, 3);
    expect(probe.seen.whereType<_ShutdownSeen>(), hasLength(1));
    expect(await session.requestQuit(), isTrue);
    expect(session.owner.openPortCount, 0);
    expect(session.owner.retirement.bridgePortCount, 0);
    expect(backend.hasWaitingRequest, isFalse);
  });

  for (final hostFailure in [false, true]) {
    test(
      'late handshake delivers fault stop before Quit, hostFailure=$hostFailure',
      () async {
        final entered = Completer<void>(), allow = Completer<void>();
        final probe = _WorkerProbe();
        addTearDown(probe.dispose);
        final entry = _controlledEntry(probe.port.sendPort, true);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused',
          deadline: const Duration(milliseconds: 500),
          spawn: (boot, errors, exits) async {
            entered.complete();
            await allow.future;
            return Isolate.spawn(entry, boot, onError: errors, onExit: exits);
          },
        );
        final starting = runtime.start();
        await entered.future;
        if (hostFailure) runtime.reportHostFailure();
        await starting;
        allow.complete();
        final worker = await probe.waitFor<_WorkerReady>((_) => true);
        addTearDown(() => worker.commands.send(_WorkerControl.exit));
        await probe
            .waitFor<StopRuntime>((_) => true)
            .timeout(const Duration(seconds: 2));
        expect(probe.seen.whereType<_ShutdownSeen>(), isEmpty);
        expect(runtime.retirement.canReplace, isFalse);
        final closing = runtime.shutdown();
        await probe.waitFor<_Acknowledged>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        expect((await closing).canExit, isTrue);
        expect(probe.seen.whereType<StopRuntime>(), hasLength(1));
        expect(
          runtime.retirement.fault,
          hostFailure
              ? CoordinationFault.observationFailed
              : CoordinationFault.requestUnknown,
        );
      },
    );
  }

  for (final reject in [false, true]) {
    test(
      'spawn remains unresolved across both deadlines, rejected=$reject',
      () async {
        final entered = Completer<void>(), allow = Completer<void>();
        final probe = _WorkerProbe();
        addTearDown(probe.dispose);
        final entry = _controlledEntry(probe.port.sendPort, true);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused',
          deadline: const Duration(milliseconds: 200),
          spawn: (boot, errors, exits) async {
            entered.complete();
            await allow.future;
            if (reject) throw StateError('creation rejected');
            return Isolate.spawn(entry, boot, onError: errors, onExit: exits);
          },
        );
        final queued = expectLater(
          runtime.request(const ReadOffline()),
          throwsA(
            isA<RuntimeFault>().having((f) => f.dispatched, 'sent', false),
          ),
        );
        final starting = runtime.start();
        await entered.future;
        await starting;
        await queued;
        final first = await runtime.shutdown();
        expect(first.canExit, false);
        expect(runtime.retirement.spawnPending, true);
        expect(runtime.retirement.canReplace, false);
        allow.complete();
        if (!reject) {
          final worker = await probe.waitFor<_WorkerReady>((_) => true);
          addTearDown(() => worker.commands.send(_WorkerControl.exit));
          await probe.waitFor<_Acknowledged>((_) => true);
          expect(runtime.retirement.canReplace, false);
          worker.commands.send(_WorkerControl.exit);
        }
        await runtime.changes.drain<void>();
        final finalFacts = runtime.retirement;
        expect(finalFacts.canReplace, true);
        expect(finalFacts.fault, CoordinationFault.requestUnknown);
        expect(finalFacts.workerWasSpawned, !reject);
        expect(finalFacts.workerExited, !reject);
        expect((await runtime.shutdown()).canExit, true);
        expect(first.canExit, false);
        expect(probe.seen.whereType<_ReadSeen>(), isEmpty);
        expect(probe.seen.whereType<StopRuntime>(), isEmpty);
        expect(
          probe.seen.whereType<_ShutdownSeen>(),
          hasLength(reject ? 0 : 1),
        );
      },
    );
  }

  for (final failObserver in [false, true]) {
    test(
      'observer cancellation after Worker release and exit, failed=$failObserver',
      () async {
        final backend = _PendingObserverBackend();
        addTearDown(backend.dispose);
        final probe = _WorkerProbe();
        addTearDown(probe.dispose);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused',
          entry: _controlledEntry(probe.port.sendPort, true),
          bleDiscovery: BleDiscoveryOwner(backend),
        );
        await runtime.start();
        final worker = await probe.waitFor<_WorkerReady>((_) => true);
        final closing = runtime.shutdown();
        await probe.waitFor<_Acknowledged>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        await _state(runtime, (s) => s.workerExited);
        expect(runtime.retirement.owner, OwnerFact.released);
        expect(
          runtime.retirement.blockers,
          contains(RetirementBlocker.observer),
        );
        expect(runtime.retirement.canReplace, false);
        final last = runtime.changes.last;
        if (failObserver) {
          backend.failObserver();
        } else {
          backend.releaseObserver();
        }
        expect((await closing).canExit, !failObserver);
        final snapshot = await last;
        expect(runtime.retirement.canReplace, !failObserver);
        if (failObserver) {
          expect(snapshot.phase, RuntimePhase.fault);
          expect(snapshot.error?.host, CoordinationFault.releaseUnconfirmed);
          expect(snapshot.error?.cleanupUnconfirmed, isTrue);
          expect(
            runtime.retirement.fault,
            CoordinationFault.releaseUnconfirmed,
          );
          expect(runtime.retirement.observer, RetirementFact.failed);
          expect(runtime.retirement.native, RetirementFact.released);
          expect(runtime.retirement.owner, OwnerFact.released);
          expect((await runtime.shutdown()).canExit, isFalse);
        }
        expect(runtime.retirement.bridgePortCount, 0);
        expect(backend.nativeCalls, 0);
      },
    );
  }
  test(
    'only the correlated closing owner can settle a pending shutdown',
    () async {
      final probe = _WorkerProbe();
      addTearDown(probe.dispose);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused',
        entry: _controlledEntry(probe.port.sendPort, false),
      );
      await runtime.start();
      final worker = await probe.waitFor<_WorkerReady>((_) => true);
      addTearDown(() => worker.commands.send(_WorkerControl.exit));
      final g = runtime.generation;
      final closing = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      final valid = _release(g, id);
      worker.events.send(SnapshotEvent(g, valid.snapshot));
      worker.events.send(_release(g + 1, id));
      worker.events.send(_release(g, id + 1));
      worker.events.send(
        ReleaseReport(g, id, _release(g + 1, id).snapshot, true),
      );
      for (final invalid in [
        RuntimeSnapshot(generation: g, phase: RuntimePhase.closed),
        RuntimeSnapshot(
          generation: g,
          phase: RuntimePhase.closed,
          owner: OwnerFact.held,
        ),
        RuntimeSnapshot(
          generation: g,
          phase: RuntimePhase.closed,
          owner: OwnerFact.released,
          storage: StorageState.open,
        ),
        RuntimeSnapshot(
          generation: g,
          phase: RuntimePhase.closed,
          owner: OwnerFact.released,
          storage: StorageState.closed,
          gate: DeviceGateState.occupied,
        ),
      ]) {
        worker.events.send(ReleaseReport(g, id, invalid, true));
      }
      worker.events.send(
        SnapshotEvent(g, RuntimeSnapshot(generation: g + 1, sequence: 99)),
      );
      worker.events.send(
        SnapshotEvent(
          g,
          RuntimeSnapshot(
            generation: g,
            sequence: 3,
            phase: RuntimePhase.closing,
            owner: OwnerFact.held,
          ),
        ),
      );
      await _state(runtime, (s) => s.sequence == 3);
      expect(runtime.retirement.writersSettled, false);
      expect(runtime.retirement.canReplace, false);
      worker.events.send(valid);
      worker.events.send(valid);
      worker.events.send(ReleaseReport(g, id, valid.snapshot, false));
      await probe.waitFor<_Acknowledged>((_) => true);
      worker.commands.send(_WorkerControl.exit);
      expect((await closing).canExit, true);
      expect(runtime.retirement.canReplace, true);
      expect(probe.seen.whereType<_Acknowledged>(), hasLength(1));
    },
  );
  for (final diagnostic in [false, true]) {
    test(
      'a prior cleanup hold needs matching release evidence even with a free gate, diagnostic=$diagnostic',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        var sequence = 1;
        RuntimeSnapshot observation({
          DeviceRestriction? hold,
          int identity = 1,
        }) => RuntimeSnapshot(
          generation: g,
          sequence: ++sequence,
          phase: hold == null ? RuntimePhase.closed : RuntimePhase.closing,
          owner: hold == null ? OwnerFact.released : OwnerFact.held,
          storage: hold == null ? StorageState.closed : StorageState.open,
          checkCleanup: diagnostic ? null : hold,
          diagnosticCleanup: diagnostic ? hold : null,
          deviceCheck: diagnostic
              ? null
              : DeviceCheckSnapshot(
                  id: 1,
                  lease: identity,
                  target: TcpTarget(host: 'owned.invalid', port: 434),
                  options: const DeviceCheckOptions(),
                  settled: true,
                  gateReleased: true,
                ),
          operation: diagnostic
              ? OperationSnapshot(
                  generation: 1,
                  attemptId: identity,
                  runId: 'run',
                  done: true,
                  coreDoneObserved: true,
                  observerCleanupComplete: true,
                  coreCleanup: CleanupState.succeeded,
                  hostCleanup: CleanupState.succeeded,
                  aggregate: CleanupState.succeeded,
                )
              : null,
        );
        worker.events.send(
          SnapshotEvent(g, observation(hold: DeviceRestriction.busy)),
        );
        await _state(runtime, (s) => s.sequence == 2);
        runtime.reportHostFailure();
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        worker.events.send(_release(g, id));
        worker.events.send(
          ReleaseReport(g, id, observation(identity: 2), true),
        );
        // The matching hold update follows both invalid receipts on the same port.
        worker.events.send(
          SnapshotEvent(g, observation(hold: DeviceRestriction.quarantined)),
        );
        final held = await _state(
          runtime,
          (s) =>
              s.owner == OwnerFact.released ||
              (s.checkCleanup ?? s.diagnosticCleanup) ==
                  DeviceRestriction.quarantined,
        );
        expect(held.owner, isNot(OwnerFact.released));
        expect(runtime.retirement.writersSettled, isFalse);
        worker.events.send(ReleaseReport(g, id, observation(), true));
        await probe.waitFor<_Acknowledged>((_) => true);
        expect(runtime.snapshot.checkCleanup, isNull);
        expect(runtime.snapshot.diagnosticCleanup, isNull);
        expect(runtime.retirement.canReplace, isFalse);
        worker.commands.send(_WorkerControl.exit);
        expect((await close).canExit, isTrue);
        expect(runtime.retirement.canReplace, isTrue);
        expect(runtime.retirement.fault, CoordinationFault.observationFailed);
        expect(probe.seen.whereType<_Acknowledged>(), hasLength(1));
      },
    );

    test('local cleanup holds block shutdown ACK, diagnostic=$diagnostic', () async {
      final (runtime, worker, probe) = await _startControlled(deferStart: true);
      final g = runtime.generation;
      final target = TcpTarget(host: 'owned.invalid', port: 434);
      final accepted = runtime.request(
        diagnostic
            ? StartRecordedDiagnostic(1, target, diagnosticRequest())
            : StartDeviceCheck(1, target, const DeviceCheckOptions()),
      );
      final request = await probe.waitFor<RequestEnvelope>(
        (e) => e.request is DeviceStartRequest,
      );
      worker.events.send(RequestReply(g, request.id, value: const Accepted()));
      await accepted;
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      void report(DeviceRestriction? hold) {
        worker.events.send(
          ReleaseReport(
            g,
            id,
            RuntimeSnapshot(
              generation: g,
              phase: RuntimePhase.closed,
              owner: OwnerFact.released,
              storage: StorageState.closed,
              checkCleanup: diagnostic ? null : hold,
              diagnosticCleanup: diagnostic ? hold : null,
              deviceCheck: diagnostic
                  ? null
                  : DeviceCheckSnapshot(
                      id: 1,
                      lease: 1,
                      target: target,
                      options: const DeviceCheckOptions(),
                      settled: true,
                      gateReleased: true,
                    ),
              operation: diagnostic
                  ? const OperationSnapshot(
                      generation: 1,
                      attemptId: 1,
                      done: true,
                      coreDoneObserved: true,
                      observerCleanupComplete: true,
                      coreCleanup: CleanupState.succeeded,
                      hostCleanup: CleanupState.succeeded,
                      aggregate: CleanupState.succeeded,
                    )
                  : null,
            ),
            true,
          ),
        );
      }

      report(DeviceRestriction.busy);
      report(DeviceRestriction.quarantined);
      // The event port delivers this barrier after both contradictory reports.
      worker.events.send(
        SnapshotEvent(
          g,
          RuntimeSnapshot(
            generation: g,
            sequence: 2,
            phase: RuntimePhase.closing,
            owner: OwnerFact.held,
          ),
        ),
      );
      await _state(
        runtime,
        (s) => s.sequence == 2 || s.owner == OwnerFact.released,
      );
      expect(runtime.retirement.writersSettled, isFalse);
      report(null);
      await probe.waitFor<_Acknowledged>((_) => true);
      worker.commands.send(_WorkerControl.exit);
      expect((await close).canExit, isTrue);
      expect(runtime.retirement.canReplace, isTrue);
      expect(probe.seen.whereType<_Acknowledged>(), hasLength(1));
    });
  }
  for (final faultBeforeFinal in [true, false]) {
    test(
      'cleanup writes await the final save, fault=$faultBeforeFinal',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        await runtime.request(
          StartRecordedDiagnostic(
            7,
            TcpTarget(host: 'owned.invalid', port: 434),
            diagnosticRequest(),
          ),
        );
        await runtime.historyRequest(const StartMaintenance(7));
        const saved = SaveSnapshot(RecordingSaveState.committed, false, null);
        OperationSnapshot recording({bool finalSave = false}) =>
            OperationSnapshot(
              generation: 3,
              attemptId: 7,
              runId: 'run',
              registration: saved,
              logicalSave: saved,
              cleanupSave: SaveSnapshot(
                RecordingSaveState.committed,
                finalSave,
                null,
              ),
              done: finalSave,
              observerCleanupComplete: finalSave,
              coreDoneObserved: finalSave,
              coreCleanup: CleanupState.succeeded,
              hostCleanup: CleanupState.succeeded,
              aggregate: CleanupState.succeeded,
            );
        Future<void> observe(int sequence, bool done) async {
          worker.events.send(
            SnapshotEvent(
              g,
              RuntimeSnapshot(
                generation: g,
                sequence: sequence,
                phase: RuntimePhase.ready,
                owner: OwnerFact.held,
                operation: recording(finalSave: done),
                maintenanceAction: MaintenanceActionSnapshot(7, done: true),
              ),
            ),
          );
          await _state(runtime, (s) => s.sequence == sequence);
        }

        await observe(2, false);
        final pending = runtime.retirement.pendingWrites.single;
        expect(pending.kind, WriteKind.cleanupSave);
        expect(pending.objectId, 'run');
        if (faultBeforeFinal) {
          runtime.reportHostFailure();
        } else {
          await observe(3, true);
          expect(runtime.retirement.pendingWrites, isEmpty);
        }
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        worker.events.send(
          ReleaseReport(
            g,
            id,
            RuntimeSnapshot(
              generation: g,
              sequence: 4,
              phase: RuntimePhase.closed,
              owner: OwnerFact.released,
              storage: StorageState.closed,
              operation: recording(finalSave: true),
            ),
            true,
          ),
        );
        await probe.waitFor<_Acknowledged>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        expect((await close).canExit, true);
        expect(
          runtime.retirement.pendingWrites,
          faultBeforeFinal ? [pending] : isEmpty,
        );
      },
    );
  }

  test('maintenance acceptance is not a terminal history mutation', () async {
    final (runtime, worker, probe) = await _startControlled();
    final g = runtime.generation;
    await runtime.historyRequest(const StartMaintenance(8));
    expect(runtime.retirement.pendingWrites.single.operation, 8);
    Future<void> observe(
      int seq,
      int id,
      bool done, {
      RuntimeFault? error,
    }) async {
      worker.events.send(
        SnapshotEvent(
          g,
          RuntimeSnapshot(
            generation: g,
            sequence: seq,
            phase: RuntimePhase.ready,
            owner: OwnerFact.held,
            maintenanceAction: MaintenanceActionSnapshot(
              id,
              done: done,
              error: error,
            ),
            operation: const OperationSnapshot(
              generation: 1,
              attemptId: 8,
              done: true,
              noResourcesAcquired: true,
            ),
          ),
        ),
      );
      await _state(runtime, (s) => s.sequence == seq);
    }

    await observe(2, 7, true);
    await observe(3, 8, false);
    expect(runtime.retirement.pendingWrites.single.objectId, isNull);
    await observe(4, 8, true);
    expect(runtime.retirement.pendingWrites, isEmpty);
    await runtime.historyRequest(const StartMaintenance(9));
    await observe(
      5,
      9,
      true,
      error: const RuntimeFault(host: CoordinationFault.observationFailed),
    );
    expect(runtime.retirement.pendingWrites.single.operation, 9);
    await runtime.historyRequest(const StartMaintenance(10));
    runtime.reportHostFailure();
    final close = runtime.shutdown();
    final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
    worker.events.send(_release(g, id));
    await probe.waitFor<_Acknowledged>((_) => true);
    worker.commands.send(_WorkerControl.exit);
    expect((await close).canExit, true);
    expect(
      runtime.retirement.pendingWrites.map((w) => w.operation),
      unorderedEquals([9, 10]),
    );
  });

  test(
    'late observer cleanup settles after the final recording save',
    () async {
      final (runtime, worker, probe) = await _startControlled();
      final g = runtime.generation;
      await runtime.request(
        StartRecordedDiagnostic(
          7,
          TcpTarget(host: 'owned.invalid', port: 434),
          diagnosticRequest(),
        ),
      );
      const saved = SaveSnapshot(RecordingSaveState.committed, false, null);
      final observed = DateTime.utc(2026);
      OperationSnapshot operation({bool done = true, String run = 'run'}) =>
          OperationSnapshot(
            generation: 3,
            attemptId: 7,
            runId: run,
            observedAt: done ? null : observed,
            registration: saved,
            logicalSave: saved,
            cleanupSave: const SaveSnapshot(
              RecordingSaveState.committed,
              true,
              null,
            ),
            coreCleanup: CleanupState.succeeded,
            hostCleanup: CleanupState.succeeded,
            aggregate: CleanupState.succeeded,
            coreDoneObserved: done,
            observerCleanup: done
                ? CleanupState.succeeded
                : CleanupState.pending,
            observerCleanupComplete: done,
            done: done,
          );
      void publish(int sequence, OperationSnapshot op, DeviceGateState gate) {
        worker.events.send(
          SnapshotEvent(
            g,
            RuntimeSnapshot(
              generation: g,
              sequence: sequence,
              phase: RuntimePhase.ready,
              owner: OwnerFact.held,
              operation: op,
              gate: gate,
              diagnosticCleanup: op.done ? null : DeviceRestriction.busy,
            ),
          ),
        );
      }

      publish(2, operation(done: false), DeviceGateState.occupied);
      await _state(runtime, (s) => s.sequence == 2);
      expect(runtime.retirement.pendingWrites, isEmpty);
      runtime.reportHostFailure();
      final fault = runtime.snapshot.error;
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      publish(3, operation(run: 'other'), DeviceGateState.free);
      publish(4, operation(), DeviceGateState.occupied);
      final cancelled = await _state(
        runtime,
        (s) => s.operation?.done == true,
      ).timeout(const Duration(seconds: 5));
      expect(cancelled.gate, DeviceGateState.occupied);
      expect(cancelled.diagnosticCleanup, isNull);
      publish(5, operation(), DeviceGateState.free);
      final settled = await _state(
        runtime,
        (s) => s.gate == DeviceGateState.free,
      ).timeout(const Duration(seconds: 5));
      expect(settled.operation?.done, isTrue);
      expect(settled.operation?.observerCleanupComplete, isTrue);
      expect(settled.operation?.observerCleanup, CleanupState.succeeded);
      expect(settled.operation?.observedAt, observed);
      expect(settled.diagnosticCleanup, isNull);
      expect(settled.error, same(fault));
      expect(runtime.retirement.canReplace, isFalse);
      worker.events.send(_release(g, id));
      await probe.waitFor<_Acknowledged>((_) => true);
      worker.commands.send(_WorkerControl.exit);
      expect((await close).canExit, true);
    },
  );

  for (final previous in BleBridgeStartKind.values) {
    for (final next in BleBridgeStartKind.values) {
      for (final snapshotFirst in [false, true]) {
        test(
          'shared gate rejects stale leases from ${previous.name} to ${next.name}, snapshotFirst=$snapshotFirst',
          () async {
            final (runtime, worker, probe) = await _startControlled(
              deferCheck: true,
            );
            final g = runtime.generation;
            final target = TcpTarget(host: 'owned.invalid', port: 434);
            const options = DeviceCheckOptions();
            DeviceCheckSnapshot checked(int id, int lease) =>
                DeviceCheckSnapshot(
                  id: id,
                  lease: lease,
                  target: target,
                  options: options,
                  settled: true,
                  gateReleased: true,
                );
            OperationSnapshot cancelled(int attempt, int lease) =>
                OperationSnapshot(
                  attemptId: attempt,
                  generation: lease,
                  done: true,
                  noResourcesAcquired: true,
                );
            final priorCheck = previous == BleBridgeStartKind.check
                ? checked(1, 3)
                : null;
            final priorDiagnostic = previous == BleBridgeStartKind.diagnostic
                ? cancelled(1, 3)
                : null;
            Future<void> start(BleBridgeStartKind kind, int id) async {
              if (kind == BleBridgeStartKind.diagnostic) {
                await runtime.request(
                  StartRecordedDiagnostic(id, target, diagnosticRequest()),
                );
                return;
              }
              final accepted = runtime.request(
                StartDeviceCheck(id, target, options),
              );
              final request = await probe.waitFor<RequestEnvelope>(
                (e) =>
                    e.request is StartDeviceCheck &&
                    (e.request as StartDeviceCheck).id == id,
              );
              worker.events.send(
                RequestReply(g, request.id, value: const Accepted()),
              );
              await accepted;
            }

            await start(previous, 1);
            worker.events.send(
              SnapshotEvent(
                g,
                RuntimeSnapshot(
                  generation: g,
                  sequence: 2,
                  phase: RuntimePhase.ready,
                  owner: OwnerFact.held,
                  deviceCheck: priorCheck,
                  operation: priorDiagnostic,
                ),
              ),
            );
            await _state(runtime, (s) => s.sequence == 2);
            final diagnostic = next == BleBridgeStartKind.diagnostic;
            await start(next, 2);
            runtime.reportHostFailure();
            final closing = runtime.shutdown();
            final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
            var sequence = 2;
            RuntimeSnapshot evidence(int lease, {bool closed = true}) =>
                RuntimeSnapshot(
                  generation: g,
                  sequence: ++sequence,
                  phase: closed ? RuntimePhase.closed : RuntimePhase.closing,
                  owner: closed ? OwnerFact.released : OwnerFact.held,
                  storage: closed ? StorageState.closed : StorageState.open,
                  deviceCheck: diagnostic ? priorCheck : checked(2, lease),
                  operation: diagnostic ? cancelled(2, lease) : priorDiagnostic,
                );

            // Only the first accepted report can update the frozen snapshot.
            for (final lease in [2, 3]) {
              if (snapshotFirst) {
                worker.events.send(
                  SnapshotEvent(g, evidence(lease, closed: false)),
                );
              } else {
                worker.events.send(ReleaseReport(g, id, evidence(lease), true));
              }
            }
            worker.events.send(ReleaseReport(g, id, evidence(4), true));
            await probe
                .waitFor<_Acknowledged>((_) => true)
                .timeout(const Duration(seconds: 3));
            final snapshot = runtime.snapshot;
            expect(
              diagnostic
                  ? snapshot.operation?.attemptId
                  : snapshot.deviceCheck?.id,
              2,
            );
            expect(
              diagnostic
                  ? snapshot.operation?.generation
                  : snapshot.deviceCheck?.lease,
              4,
            );
            expect(runtime.retirement.canReplace, isFalse);
            worker.commands.send(_WorkerControl.exit);
            expect((await closing).canExit, isTrue);
            expect(probe.seen.whereType<_Acknowledged>(), hasLength(1));
            expect(runtime.retirement.canReplace, isTrue);
            expect(
              runtime.retirement.fault,
              CoordinationFault.observationFailed,
            );
          },
        );
      }
    }
  }

  for (final previous in [false, true]) {
    test(
      'late cancellation during resolution settles without acquisition, previous=$previous',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        final target = TcpTarget(host: 'owned.invalid', port: 434);
        Future<void> start(int id) async {
          await runtime.request(
            StartRecordedDiagnostic(id, target, diagnosticRequest()),
          );
        }

        var sequence = 1;
        void publish(int id, int lease, {bool done = false, String? runId}) {
          worker.events.send(
            SnapshotEvent(
              g,
              RuntimeSnapshot(
                generation: g,
                sequence: ++sequence,
                phase: RuntimePhase.ready,
                owner: OwnerFact.held,
                gate: done ? DeviceGateState.free : DeviceGateState.occupied,
                operation: OperationSnapshot(
                  generation: lease,
                  attemptId: id,
                  runId: runId,
                  preparation: done
                      ? DiagnosticPreparation.settled
                      : DiagnosticPreparation.resolving,
                  done: done,
                  noResourcesAcquired: done,
                ),
              ),
            ),
          );
        }

        if (previous) {
          await start(1);
          publish(1, 3, done: true);
          await _state(runtime, (s) => s.operation?.done == true);
        }
        await start(2);
        if (!previous) {
          publish(2, 4);
          await _state(runtime, (s) => s.operation?.attemptId == 2);
        }
        runtime.reportHostFailure();
        final fault = runtime.snapshot.error;
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        if (previous) {
          publish(3, 5); // No start was dispatched for this attempt.
          publish(
            2,
            3,
            runId: 'stale',
          ); // Reuses the completed attempt's lease.
          publish(2, 4);
          final resolving = await _state(
            runtime,
            (s) => s.operation?.attemptId != 1,
          ).timeout(const Duration(seconds: 5));
          expect(resolving.operation?.attemptId, 2);
          expect(resolving.operation?.generation, 4);
          expect(resolving.gate, DeviceGateState.occupied);
          expect(runtime.retirement.pendingWrites.map((w) => w.objectId), [
            null,
            null,
            null,
          ]);
        }
        publish(2, 4, done: true);
        final settled = await _state(runtime, (s) => s.operation?.done == true);
        expect(settled.operation?.noResourcesAcquired, isTrue);
        expect(settled.operation?.resourcesReleased, isTrue);
        expect(settled.gate, DeviceGateState.free);
        expect(settled.error, same(fault));
        expect(runtime.retirement.canReplace, isFalse);
        worker.events.send(_release(g, id));
        await probe.waitFor<_Acknowledged>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        expect((await close).canExit, isTrue);
      },
    );
  }

  for (final diagnostic in [false, true]) {
    test(
      'only a late release reports final cleanup, diagnostic=$diagnostic',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        final time = DateTime.utc(2026);
        final target = TcpTarget(host: 'owned.invalid', port: 434);
        if (diagnostic) {
          worker.events.send(
            SnapshotEvent(
              g,
              RuntimeSnapshot(
                generation: g,
                sequence: 2,
                phase: RuntimePhase.ready,
                owner: OwnerFact.held,
                operation: const OperationSnapshot(
                  generation: 3,
                  attemptId: 1,
                  done: true,
                  noResourcesAcquired: true,
                ),
              ),
            ),
          );
          await _state(runtime, (s) => s.sequence == 2);
          await runtime.request(
            StartRecordedDiagnostic(2, target, diagnosticRequest()),
          );
        }
        RuntimeSnapshot observation(
          int sequence, {
          bool closed = false,
          int lease = 4,
        }) => RuntimeSnapshot(
          generation: g,
          sequence: sequence,
          phase: closed ? RuntimePhase.closed : RuntimePhase.closing,
          owner: closed ? OwnerFact.released : OwnerFact.held,
          storage: closed ? StorageState.closed : StorageState.open,
          gate: closed ? DeviceGateState.free : DeviceGateState.occupied,
          deviceCheck: diagnostic
              ? null
              : DeviceCheckSnapshot(
                  id: 2,
                  lease: lease,
                  target: target,
                  options: const DeviceCheckOptions(),
                  resultObservedAt: time,
                  failure: closed ? null : const DeviceFailure('timeout'),
                  observerCleanup: closed
                      ? DeviceCleanup.succeeded
                      : DeviceCleanup.pending,
                  settled: closed,
                  gateReleased: closed,
                ),
          operation: !diagnostic
              ? null
              : OperationSnapshot(
                  generation: lease,
                  attemptId: 2,
                  runId: lease == 3 ? 'stale' : 'current',
                  observedAt: closed ? null : time,
                  fullySuccessful: closed,
                  done: closed,
                  coreDoneObserved: closed,
                  observerCleanupComplete: closed,
                  coreCleanup: CleanupState.succeeded,
                  hostCleanup: CleanupState.succeeded,
                  aggregate: CleanupState.succeeded,
                ),
        );
        if (!diagnostic) {
          worker.events.send(SnapshotEvent(g, observation(2)));
          await _state(runtime, (s) => s.sequence == 2);
        }
        runtime.reportHostFailure();
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        if (diagnostic) {
          worker.events.send(SnapshotEvent(g, observation(3, lease: 3)));
          worker.events.send(SnapshotEvent(g, observation(4)));
          await _state(runtime, (s) => s.operation?.runId == 'current');
        }
        worker.commands.send(_WorkerControl.exit);
        await _state(runtime, (s) => s.workerExited);
        expect((await close).canExit, isFalse);
        worker.events.send(
          ReleaseReport(g, id, observation(5, closed: true), true),
        );
        await runtime.changes.drain<void>();
        expect(runtime.retirement.canReplace, isTrue);
        expect(
          runtime.snapshot.error?.host,
          CoordinationFault.observationFailed,
        );
        if (diagnostic) {
          final op = runtime.snapshot.operation!;
          expect(op.resourcesReleased, isTrue);
          expect(op.observerCleanupComplete, isTrue);
          expect(op.observedAt, time);
          expect(op.fullySuccessful, isFalse);
          expect(runtime.retirement.pendingWrites.map((w) => w.objectId), [
            'current',
            'current',
            'current',
          ]);
        } else {
          final check = runtime.snapshot.deviceCheck!;
          expect(check.gateReleased, isTrue);
          expect(check.released, isTrue);
          expect(check.resultObservedAt, time);
          expect(check.failure?.kind, 'timeout');
        }
      },
    );
  }

  for (final mismatch in [
    'Check lease',
    'diagnostic generation',
    'diagnostic run ID',
  ]) {
    test('exit before first wired snapshot rejects wrong $mismatch', () async {
      final (runtime, worker, probe) = await _startControlled(deferCheck: true);
      final g = runtime.generation;
      final diagnostic = mismatch.startsWith('diagnostic');
      final target = TcpTarget(host: 'owned.invalid', port: 434);
      const options = DeviceCheckOptions();
      if (diagnostic) {
        await runtime.request(
          StartRecordedDiagnostic(2, target, diagnosticRequest()),
        );
      } else {
        final accepted = runtime.request(StartDeviceCheck(2, target, options));
        final request = await probe.waitFor<RequestEnvelope>(
          (e) => e.request is StartDeviceCheck,
        );
        worker.events.send(
          RequestReply(g, request.id, value: const Accepted()),
        );
        await accepted;
      }
      runtime.reportHostFailure();
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      worker.commands.send(_WorkerControl.exit);
      await _state(runtime, (s) => s.workerExited);
      expect((await close).canExit, isFalse);

      RuntimeSnapshot evidence(
        int sequence, {
        bool closed = false,
        bool wrong = false,
      }) {
        final lease = wrong && mismatch != 'diagnostic run ID' ? 5 : 4;
        return RuntimeSnapshot(
          generation: g,
          sequence: sequence,
          phase: closed ? RuntimePhase.closed : RuntimePhase.closing,
          owner: closed ? OwnerFact.released : OwnerFact.held,
          storage: closed ? StorageState.closed : StorageState.open,
          gate: closed ? DeviceGateState.free : DeviceGateState.occupied,
          checkCleanup: !closed && !diagnostic ? DeviceRestriction.busy : null,
          diagnosticCleanup: !closed && diagnostic
              ? DeviceRestriction.busy
              : null,
          deviceCheck: diagnostic
              ? null
              : DeviceCheckSnapshot(
                  id: 2,
                  lease: lease,
                  target: target,
                  options: options,
                  settled: closed,
                  gateReleased: closed,
                ),
          operation: !diagnostic
              ? null
              : OperationSnapshot(
                  generation: lease,
                  attemptId: 2,
                  runId: wrong && mismatch == 'diagnostic run ID'
                      ? 'other'
                      : 'current',
                  done: closed,
                  coreDoneObserved: closed,
                  observerCleanupComplete: closed,
                  coreCleanup: CleanupState.succeeded,
                  hostCleanup: CleanupState.succeeded,
                  aggregate: CleanupState.succeeded,
                ),
        );
      }

      final observations = runtime.changes.toList();
      worker.events.send(SnapshotEvent(g, evidence(2)));
      worker.events.send(
        ReleaseReport(g, id, evidence(3, closed: true, wrong: true), true),
      );
      worker.events.send(ReleaseReport(g, id, evidence(4, closed: true), true));
      final states = await observations;
      final last = states.last;
      expect(
        diagnostic ? last.operation?.generation : last.deviceCheck?.lease,
        4,
      );
      if (diagnostic) {
        expect(last.operation?.runId, 'current');
        expect(runtime.retirement.pendingWrites.map((w) => w.objectId), [
          'current',
          'current',
          'current',
        ]);
      }
      final held = states.firstWhere((s) => s.gate == DeviceGateState.occupied);
      expect(held.owner, OwnerFact.unknown);
      expect(
        diagnostic ? held.diagnosticCleanup : held.checkCleanup,
        DeviceRestriction.busy,
      );
      expect(last.error?.host, CoordinationFault.observationFailed);
      expect(last.gate, DeviceGateState.free);
      expect(runtime.retirement.canReplace, isTrue);
    });
  }

  for (final mismatch in [
    'Check lease',
    'Check target',
    'Check ID',
    'Check missing',
    'Check bridge failed',
    'Check bridge unknown',
    'diagnostic lease',
    'diagnostic snapshot',
    'diagnostic ID',
    'diagnostic missing',
  ]) {
    test('first late BLE evidence rejects wrong $mismatch', () async {
      final (runtime, worker, probe) = await _startControlled(ble: true);
      final g = runtime.generation;
      final diagnostic = mismatch.startsWith('diagnostic');
      final target = BleTarget(selectionId: 'original');
      await runtime.request(
        diagnostic
            ? StartRecordedDiagnostic(2, target, diagnosticRequest())
            : StartDeviceCheck(2, target, const DeviceCheckOptions()),
      );
      runtime.reportHostFailure();
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      RuntimeSnapshot evidence(int sequence, {required bool valid}) {
        final wrongLease =
            mismatch == 'Check lease' ||
            mismatch == 'diagnostic lease' ||
            mismatch == 'diagnostic snapshot';
        final lease = !valid && wrongLease ? 5 : 4;
        final attempt = !valid && mismatch.endsWith('ID') ? 3 : 2;
        final missing = !valid && mismatch.endsWith('missing');
        final closing = !valid && mismatch == 'diagnostic snapshot';
        return RuntimeSnapshot(
          generation: g,
          sequence: sequence,
          phase: closing ? RuntimePhase.closing : RuntimePhase.closed,
          owner: closing ? OwnerFact.held : OwnerFact.released,
          storage: closing ? StorageState.open : StorageState.closed,
          deviceCheck: diagnostic || missing
              ? null
              : DeviceCheckSnapshot(
                  id: attempt,
                  lease: lease,
                  target: !valid && mismatch == 'Check target'
                      ? BleTarget(selectionId: 'other')
                      : target,
                  options: const DeviceCheckOptions(),
                  bleRelease: switch (mismatch) {
                    'Check bridge failed' when !valid =>
                      BleBridgeReleaseFact.failed,
                    'Check bridge unknown' when !valid =>
                      BleBridgeReleaseFact.unknown,
                    _ => BleBridgeReleaseFact.released,
                  },
                  settled: true,
                  gateReleased: true,
                ),
          operation: !diagnostic || missing
              ? null
              : OperationSnapshot(
                  generation: lease,
                  attemptId: attempt,
                  runId: valid ? 'current' : 'stale',
                  done: true,
                  coreDoneObserved: true,
                  observerCleanupComplete: true,
                  coreCleanup: CleanupState.succeeded,
                  hostCleanup: CleanupState.succeeded,
                  aggregate: CleanupState.succeeded,
                ),
        );
      }

      final invalid = evidence(2, valid: false);
      if (mismatch == 'diagnostic snapshot') {
        worker.events.send(SnapshotEvent(g, invalid));
      } else {
        worker.events.send(ReleaseReport(g, id, invalid, true));
      }
      worker.events.send(ReleaseReport(g, id, evidence(3, valid: true), true));
      await probe
          .waitFor<_Acknowledged>((_) => true)
          .timeout(const Duration(seconds: 3));
      worker.commands.send(_WorkerControl.exit);
      await close;
      await runtime.changes.drain<void>();
      expect(runtime.retirement.canReplace, isTrue);
      if (diagnostic) {
        expect(runtime.retirement.pendingWrites.map((w) => w.objectId), [
          'current',
          'current',
          'current',
        ]);
        expect(runtime.snapshot.operation?.generation, 4);
      } else {
        expect(runtime.snapshot.deviceCheck?.lease, 4);
        expect(runtime.snapshot.deviceCheck?.target, target);
        expect(
          runtime.snapshot.deviceCheck?.bleRelease,
          BleBridgeReleaseFact.released,
        );
      }
    });
  }

  test('unresolved diagnostic requires its own release evidence', () async {
    final (runtime, worker, probe) = await _startControlled();
    final g = runtime.generation;
    await runtime.request(
      StartRecordedDiagnostic(
        7,
        TcpTarget(host: 'owned.invalid', port: 434),
        diagnosticRequest(),
      ),
    );
    OperationSnapshot operation({
      int generation = 3,
      int attempt = 7,
      String? run = 'run',
      bool done = true,
    }) => OperationSnapshot(
      generation: generation,
      attemptId: attempt,
      runId: run,
      done: done,
      observerCleanupComplete: done,
      coreDoneObserved: done,
      coreCleanup: CleanupState.succeeded,
      hostCleanup: CleanupState.succeeded,
      aggregate: CleanupState.succeeded,
    );
    worker.events.send(
      SnapshotEvent(
        g,
        RuntimeSnapshot(
          generation: g,
          sequence: 2,
          phase: RuntimePhase.ready,
          owner: OwnerFact.held,
          gate: DeviceGateState.occupied,
          operation: operation(done: false),
          diagnosticCleanup: DeviceRestriction.quarantined,
        ),
      ),
    );
    await _state(runtime, (s) => s.sequence == 2);
    runtime.reportHostFailure();
    final close = runtime.shutdown();
    final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
    void release(OperationSnapshot? op) => worker.events.send(
      ReleaseReport(
        g,
        id,
        RuntimeSnapshot(
          generation: g,
          sequence: 3,
          phase: RuntimePhase.closed,
          owner: OwnerFact.released,
          storage: StorageState.closed,
          operation: op,
        ),
        true,
      ),
    );
    release(null);
    release(operation(attempt: 8));
    release(operation(generation: 4));
    release(operation(run: null));
    release(operation(run: 'other'));
    // A later matching observation is a FIFO barrier for the invalid reports.
    worker.events.send(
      SnapshotEvent(
        g,
        RuntimeSnapshot(
          generation: g,
          sequence: 4,
          phase: RuntimePhase.closing,
          owner: OwnerFact.held,
          operation: operation(),
        ),
      ),
    );
    await _state(
      runtime,
      (s) => s.owner == OwnerFact.released || s.operation?.done == true,
    );
    expect(runtime.retirement.writersSettled, false);
    expect(runtime.snapshot.diagnosticCleanup, isNull);
    release(operation());
    await probe.waitFor<_Acknowledged>((_) => true);
    worker.commands.send(_WorkerControl.exit);
    expect((await close).canExit, true);
  });

  test('a different Check lease cannot release a faulted attempt', () async {
    final (runtime, worker, probe) = await _startControlled();
    final g = runtime.generation;
    final target = TcpTarget(host: 'owned.invalid', port: 434);
    final time = DateTime.utc(2026);
    DeviceCheckSnapshot check(int lease, {bool done = true}) =>
        DeviceCheckSnapshot(
          id: 1,
          lease: lease,
          target: target,
          options: const DeviceCheckOptions(),
          resultObservedAt: time,
          failure: const DeviceFailure('timeout'),
          settled: done,
          gateReleased: done,
        );
    worker.events.send(
      SnapshotEvent(
        g,
        RuntimeSnapshot(
          generation: g,
          sequence: 2,
          phase: RuntimePhase.ready,
          owner: OwnerFact.held,
          gate: DeviceGateState.occupied,
          deviceCheck: check(4, done: false),
          checkCleanup: DeviceRestriction.busy,
        ),
      ),
    );
    await _state(runtime, (s) => s.sequence == 2);
    runtime.reportHostFailure();
    final closing = runtime.shutdown();
    final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
    void release(int lease) => worker.events.send(
      ReleaseReport(
        g,
        id,
        RuntimeSnapshot(
          generation: g,
          sequence: 3,
          phase: RuntimePhase.closed,
          owner: OwnerFact.released,
          storage: StorageState.closed,
          deviceCheck: check(lease),
        ),
        true,
      ),
    );
    release(3);
    worker.events.send(
      SnapshotEvent(
        g,
        RuntimeSnapshot(
          generation: g,
          sequence: 4,
          phase: RuntimePhase.closing,
          owner: OwnerFact.held,
          deviceCheck: check(4),
        ),
      ),
    );
    await _state(runtime, (s) => s.deviceCheck?.gateReleased == true);
    expect(runtime.snapshot.checkCleanup, isNull);
    expect(runtime.retirement.writersSettled, false);
    expect(runtime.snapshot.deviceCheck?.resultObservedAt, time);
    expect(runtime.snapshot.deviceCheck?.failure?.kind, 'timeout');
    release(4);
    await probe.waitFor<_Acknowledged>((_) => true);
    worker.commands.send(_WorkerControl.exit);
    expect((await closing).canExit, true);
    expect(runtime.retirement.canReplace, true);
  });

  for (final reportOnly in [false, true]) {
    test(
      'late storage close failure retires ports after exit, reportOnly=$reportOnly',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        worker.commands.send(_WorkerControl.exit);
        await _state(runtime, (s) => s.workerExited);
        expect((await close).canExit, isFalse);
        final drained = runtime.changes.drain<void>();
        final failure = RuntimeSnapshot(
          generation: g,
          sequence: 2,
          phase: RuntimePhase.fault,
          owner: OwnerFact.unknown,
          storage: StorageState.closeUnconfirmed,
        );
        if (reportOnly) {
          worker.events.send(ReleaseReport(g, id, failure, false));
        } else {
          worker.events.send(SnapshotEvent(g, failure));
          worker.events.send(_release(g, id));
        }
        // A second shutdown request would itself trigger reconciliation.
        await drained.timeout(const Duration(seconds: 3));
        expect(runtime.retirement.fault, CoordinationFault.workerExited);
        expect(runtime.retirement.directory, RetirementFact.failed);
        expect(runtime.retirement.owner, OwnerFact.unknown);
        expect(runtime.retirement.canReplace, isFalse);
        expect(runtime.openPortCount, 0);
        expect((await runtime.shutdown()).canExit, isFalse);
      },
    );
  }

  for (final ble in [false, true]) {
    for (final diagnostic in [false, true]) {
      test(
        'unanswered start rejects unrelated ID, ble=$ble diagnostic=$diagnostic',
        () async {
          final (runtime, worker, probe) = await _startControlled(
            ble: ble,
            deferStart: true,
          );
          final g = runtime.generation;
          final target = ble
              ? BleTarget(selectionId: 'original')
              : TcpTarget(host: 'owned.invalid', port: 434);
          const options = DeviceCheckOptions();
          final pending = runtime.request(
            diagnostic
                ? StartRecordedDiagnostic(2, target, diagnosticRequest())
                : StartDeviceCheck(2, target, options),
          );
          final unknown = expectLater(pending, throwsA(isA<RuntimeFault>()));
          await probe.waitFor<RequestEnvelope>(
            (e) =>
                e.request is CommitBleStart || e.request is DeviceStartRequest,
          );
          runtime.reportHostFailure();
          await unknown;
          final close = runtime.shutdown();
          final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
          var sequence = 1;
          for (final start in [3, 2]) {
            worker.events.send(
              ReleaseReport(
                g,
                id,
                RuntimeSnapshot(
                  generation: g,
                  sequence: ++sequence,
                  phase: RuntimePhase.closed,
                  owner: OwnerFact.released,
                  storage: StorageState.closed,
                  deviceCheck: diagnostic
                      ? null
                      : DeviceCheckSnapshot(
                          id: start,
                          lease: 4,
                          target: target,
                          options: options,
                          settled: true,
                          gateReleased: true,
                        ),
                  operation: diagnostic
                      ? OperationSnapshot(
                          generation: 4,
                          attemptId: start,
                          runId: 'run-$start',
                          done: true,
                          coreDoneObserved: true,
                          observerCleanupComplete: true,
                          coreCleanup: CleanupState.succeeded,
                          hostCleanup: CleanupState.succeeded,
                          aggregate: CleanupState.succeeded,
                        )
                      : null,
                ),
                true,
              ),
            );
          }
          await probe
              .waitFor<_Acknowledged>((_) => true)
              .timeout(const Duration(seconds: 3));
          worker.commands.send(_WorkerControl.exit);
          await close;
          await runtime.changes.drain<void>();
          expect(
            diagnostic
                ? runtime.snapshot.operation?.attemptId
                : runtime.snapshot.deviceCheck?.id,
            2,
          );
          expect(runtime.retirement.canReplace, isTrue);
        },
      );
    }
  }

  test('rejected start requires no operation in the release report', () async {
    final (runtime, worker, probe) = await _startControlled(deferCheck: true);
    final start = runtime.startDeviceCheck(
      TcpTarget(host: 'owned.invalid', port: 434),
      const DeviceCheckOptions(),
    );
    final rejected = expectLater(start.accepted, throwsA(isA<RuntimeFault>()));
    final request = await probe.waitFor<RequestEnvelope>(
      (e) => e.request is StartDeviceCheck,
    );
    worker.events.send(
      RequestReply(
        runtime.generation,
        request.id,
        error: const RuntimeFault(host: CoordinationFault.invalidState),
      ),
    );
    await rejected;
    final close = runtime.shutdown();
    await probe.waitFor<_ShutdownSeen>((_) => true);
    worker.commands.send(_WorkerControl.release);
    await probe.waitFor<_Acknowledged>((_) => true);
    worker.commands.send(_WorkerControl.exit);
    expect((await close).canExit, isTrue);
  });

  for (final source in ['matching report', 'unrelated report', 'snapshot']) {
    test('first ownership evidence after exit from $source', () async {
      final probe = _WorkerProbe();
      addTearDown(probe.dispose);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused',
        entry: _controlledEntry(probe.port.sendPort, false, sendReady: false),
        deadline: const Duration(milliseconds: 300),
      );
      final starting = runtime.start();
      final worker = await probe.waitFor<_WorkerReady>((_) => true);
      addTearDown(() => worker.commands.send(_WorkerControl.exit));
      await starting;
      expect(runtime.retirement.fault, CoordinationFault.requestUnknown);
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      worker.commands.send(_WorkerControl.exit);
      await _state(runtime, (s) => s.workerExited);
      expect((await close).canExit, isFalse);
      final g = runtime.generation;
      final observations = runtime.changes.toList();
      final held = RuntimeSnapshot(
        generation: g,
        sequence: 1,
        phase: RuntimePhase.fault,
        gate: DeviceGateState.quarantined,
        owner: OwnerFact.held,
        storage: StorageState.open,
      );
      worker.events.send(
        source == 'snapshot'
            ? SnapshotEvent(g, held)
            : ReleaseReport(
                g,
                source == 'matching report' ? id : id + 1,
                held,
                false,
              ),
      );
      // Only correlated evidence rules out nonacquisition. Once accepted,
      // a receipt is final, so the resulting owner identifies which won.
      worker.events.send(
        ReleaseReport(
          g,
          id,
          RuntimeSnapshot(
            generation: g,
            phase: RuntimePhase.closed,
            owner: OwnerFact.none,
          ),
          true,
        ),
      );
      worker.events.send(_release(g, id));
      final states = await observations;
      expect(states.map((s) => s.owner), isNot(contains(OwnerFact.held)));
      expect(
        runtime.retirement.owner,
        source == 'unrelated report' ? OwnerFact.none : OwnerFact.released,
      );
      expect(runtime.retirement.fault, CoordinationFault.requestUnknown);
      expect(runtime.retirement.canReplace, isTrue);
    });
  }

  for (final failedReport in [false, true]) {
    test(
      'exit invalidates a post-fault holding observation, failedReport=$failedReport',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        runtime.reportHostFailure();
        final close = runtime.shutdown();
        final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
        final held = RuntimeSnapshot(
          generation: g,
          sequence: 2,
          phase: failedReport ? RuntimePhase.fault : RuntimePhase.closing,
          gate: failedReport
              ? DeviceGateState.quarantined
              : DeviceGateState.free,
          owner: OwnerFact.held,
          storage: StorageState.open,
        );
        if (failedReport) {
          worker.events.send(ReleaseReport(g, id, held, false));
          await _state(runtime, (s) => s.owner == OwnerFact.held);
        } else {
          worker.events.send(SnapshotEvent(g, held));
          // A frozen business snapshot need not emit a change for ownership alone.
          final wait = Stopwatch()..start();
          while (runtime.retirement.owner != OwnerFact.held &&
              wait.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        final beforeExit = runtime.retirement;
        expect(beforeExit.owner, OwnerFact.held);
        worker.commands.send(_WorkerControl.exit);
        await _state(runtime, (s) => s.workerExited);
        final first = await close;
        final afterExit = runtime.retirement;
        expect(afterExit.owner, OwnerFact.unknown);
        expect(runtime.snapshot.owner, OwnerFact.unknown);
        expect(afterExit.fault, CoordinationFault.observationFailed);
        expect(afterExit.canReplace, isFalse);
        expect(afterExit.blockers, contains(RetirementBlocker.directory));
        // Prior acquisition rules out a late claim of nonacquisition.
        worker.events.send(
          ReleaseReport(
            g,
            id,
            RuntimeSnapshot(
              generation: g,
              phase: RuntimePhase.closed,
              owner: OwnerFact.none,
            ),
            true,
          ),
        );
        worker.events.send(_release(g, id));
        await runtime.changes.drain<void>();
        expect(runtime.retirement.owner, OwnerFact.released);
        expect(runtime.retirement.fault, CoordinationFault.observationFailed);
        expect(runtime.retirement.canReplace, isTrue);
        expect(first.canExit, isFalse);
        expect((await runtime.shutdown()).canExit, isTrue);
      },
    );
  }

  test(
    'unexpected exit cannot authorize an unsolicited owner receipt',
    () async {
      final probe = _WorkerProbe();
      addTearDown(probe.dispose);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused',
        entry: _controlledEntry(probe.port.sendPort, false),
      );
      await runtime.start();
      final worker = await probe.waitFor<_WorkerReady>((_) => true);
      final editor = await _edit(runtime);
      final documents = DraftQuitCoordinator(runtime);
      addTearDown(documents.disposeEditors);
      var creations = 0;
      final session = RuntimeRecovery(
        runtime,
        documents,
        permitted: () => true,
        create: (_) {
          creations++;
          throw StateError('Unexpected recovery');
        },
      );
      final read = expectLater(
        runtime.request(const ReadOffline()),
        throwsA(isA<RuntimeFault>().having((f) => f.dispatched, 'sent', true)),
      );
      await probe.waitFor<_ReadSeen>((_) => true);
      worker.commands.send(_WorkerControl.exit);
      await read;
      await _state(runtime, (s) => s.workerExited);
      expect(runtime.retirement.canReplace, isFalse);
      worker.events.send(_release(runtime.generation, 1));
      expect((await runtime.shutdown()).canExit, isFalse);
      await runtime.changes.drain<void>();
      expect(runtime.retirement.owner, OwnerFact.unknown);
      expect((await runtime.shutdown()).canExit, false);
      expect(runtime.pendingCount, 0);
      _retained(editor);
      expect(runtime.retirement.canReplace, isFalse);
      expect(runtime.openPortCount, 0);
      expect(probe.seen.whereType<_ShutdownSeen>(), isEmpty);
      expect(await session.recover(runtime.generation), isFalse);
      expect(await session.recover(runtime.generation), isFalse);
      expect(creations, 0);
    },
  );

  test(
    'older release settles ownership without erasing a terminal result',
    () async {
      final probe = _WorkerProbe();
      addTearDown(probe.dispose);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused',
        entry: _controlledEntry(probe.port.sendPort, false),
      );
      await runtime.start();
      final worker = await probe.waitFor<_WorkerReady>((_) => true);
      addTearDown(() => worker.commands.send(_WorkerControl.exit));
      final g = runtime.generation;
      final observed = DateTime.utc(2026);
      worker.events.send(
        SnapshotEvent(
          g,
          RuntimeSnapshot(
            generation: g,
            sequence: 10,
            phase: RuntimePhase.ready,
            owner: OwnerFact.held,
            operation: OperationSnapshot(
              generation: 1,
              observedAt: observed,
              done: true,
              noResourcesAcquired: true,
              fullySuccessful: false,
            ),
          ),
        ),
      );
      await _state(runtime, (s) => s.sequence == 10);
      runtime.reportHostFailure();
      final close = runtime.shutdown();
      final id = (await probe.waitFor<_ShutdownSeen>((_) => true)).id;
      worker.events.send(_release(g, id));
      await probe.waitFor<_Acknowledged>((_) => true);
      expect(runtime.snapshot.operation?.observedAt, observed);
      expect(runtime.snapshot.operation?.fullySuccessful, false);
      expect(runtime.snapshot.sequence, 10);
      expect(runtime.retirement.canReplace, false);
      worker.commands.send(_WorkerControl.exit);
      expect((await close).canExit, true);
      expect(runtime.retirement.canReplace, true);
      expect(runtime.snapshot.error?.host, CoordinationFault.observationFailed);
    },
  );

  for (final reportFirst in [false, true]) {
    test(
      'first late TCP Check rejects an unauthorized retry, reportFirst=$reportFirst',
      () async {
        final (runtime, worker, probe) = await _startControlled(
          deferCheck: true,
        );
        final g = runtime.generation;
        final target = TcpTarget(host: 'owned.invalid', port: 434);
        const options = DeviceCheckOptions(retryTemporaryDns: true);
        final start = runtime.startDeviceCheck(target, options);
        final unknown = expectLater(
          start.accepted,
          throwsA(isA<RuntimeFault>()),
        );
        await probe.waitFor<RequestEnvelope>(
          (e) => e.request is StartDeviceCheck,
        );
        runtime.reportHostFailure();
        await unknown;
        final fault = runtime.snapshot.error;
        final closing = runtime.shutdown();
        final shutdown = await probe.waitFor<_ShutdownSeen>((_) => true);
        var sequence = 1;
        RuntimeSnapshot observation({
          int child = 1,
          int lease = 4,
          DeviceRestriction? hold,
          bool closed = false,
        }) {
          final done = hold == null;
          return RuntimeSnapshot(
            generation: g,
            sequence: ++sequence,
            phase: closed ? RuntimePhase.closed : RuntimePhase.closing,
            owner: closed ? OwnerFact.released : OwnerFact.held,
            storage: closed ? StorageState.closed : StorageState.open,
            gate: done ? DeviceGateState.free : DeviceGateState.occupied,
            checkCleanup: hold,
            deviceCheck: DeviceCheckSnapshot(
              id: start.id,
              lease: lease,
              target: target,
              options: options,
              settled: done,
              gateReleased: done,
            ),
            retry: CheckRetryStatus(
              start.id,
              child,
              [],
              null,
              done ? RetryEnd.revoked : null,
            ),
          );
        }

        // The parent was dispatched, but the host never confirmed a retry.
        if (reportFirst) {
          worker.events.send(
            ReleaseReport(
              g,
              shutdown.id,
              observation(child: 2, lease: 5, closed: true),
              true,
            ),
          );
        } else {
          worker.events.send(
            SnapshotEvent(
              g,
              observation(child: 2, lease: 5, hold: DeviceRestriction.busy),
            ),
          );
        }
        worker.events.send(
          SnapshotEvent(g, observation(hold: DeviceRestriction.busy)),
        );
        final first = await _state(
          runtime,
          (s) => s.deviceCheck?.id == start.id,
        );
        expect(first.retry?.child, 1);
        expect(first.deviceCheck?.lease, 4);
        expect(first.retry?.id, start.id);
        expect(first.gate, DeviceGateState.occupied);
        worker.events.send(
          ReleaseReport(
            g,
            shutdown.id,
            observation(child: 2, closed: true),
            true,
          ),
        );
        worker.events.send(SnapshotEvent(g, observation(child: 2)));
        worker.events.send(SnapshotEvent(g, observation(lease: 5)));
        worker.events.send(
          SnapshotEvent(g, observation(hold: DeviceRestriction.quarantined)),
        );
        final held = await _state(
          runtime,
          (s) =>
              s.owner == OwnerFact.released ||
              s.deviceCheck?.gateReleased == true ||
              s.checkCleanup == DeviceRestriction.quarantined,
        );
        expect(runtime.retirement.writersSettled, isFalse);
        expect(held.deviceCheck?.gateReleased, isFalse);
        worker.events.send(SnapshotEvent(g, observation()));
        final settled = await _state(
          runtime,
          (s) => s.deviceCheck?.gateReleased == true,
        );
        expect(settled.checkCleanup, isNull);
        expect(settled.gate, DeviceGateState.free);
        expect(settled.error, same(fault));
        expect(runtime.deviceMutationOpen, isFalse);
        worker.commands.send(VerifyCheckRetry(g, start.id, 2, 1));
        final retry = await probe.waitFor<ConfirmCheckRetry>((_) => true);
        expect(retry.allowed, isFalse);
        worker.events.send(
          ReleaseReport(g, shutdown.id, observation(closed: true), true),
        );
        await probe.waitFor<_Acknowledged>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        expect((await closing).canExit, isTrue);
        expect(runtime.snapshot.deviceCheck?.released, isTrue);
        expect(runtime.retirement.fault, CoordinationFault.observationFailed);
      },
    );
  }

  for (final exitFirst in [false, true]) {
    test(
      'confirmed DNS retry first observed after fault, exitFirst=$exitFirst',
      () async {
        final (runtime, worker, probe) = await _startControlled();
        final g = runtime.generation;
        final target = TcpTarget(host: 'owned.invalid', port: 434);
        const options = DeviceCheckOptions(retryTemporaryDns: true);
        final start = runtime.startDeviceCheck(target, options);
        await start.accepted;
        final original = runtime.snapshot;
        worker.commands.send(VerifyCheckRetry(g, start.id, 2, 1));
        expect(
          (await probe.waitFor<ConfirmCheckRetry>((_) => true)).allowed,
          isTrue,
        );
        runtime.reportHostFailure();
        final closing = runtime.shutdown();
        final shutdown = await probe.waitFor<_ShutdownSeen>((_) => true);
        if (exitFirst) {
          worker.commands.send(_WorkerControl.exit);
          await _state(runtime, (s) => s.workerExited);
          expect((await closing).canExit, isFalse);
        }
        var sequence = original.sequence;
        RuntimeSnapshot evidence(int child, int lease, {bool closed = false}) =>
            RuntimeSnapshot(
              generation: g,
              sequence: ++sequence,
              phase: closed ? RuntimePhase.closed : RuntimePhase.closing,
              owner: closed ? OwnerFact.released : OwnerFact.held,
              storage: closed ? StorageState.closed : StorageState.open,
              gate: closed ? DeviceGateState.free : DeviceGateState.occupied,
              checkCleanup: closed ? null : DeviceRestriction.busy,
              deviceCheck: DeviceCheckSnapshot(
                id: start.id,
                lease: lease,
                target: target,
                options: options,
                resultObservedAt: DateTime.utc(2026, 2),
                settled: closed,
                gateReleased: closed,
              ),
              retry: CheckRetryStatus(
                start.id,
                child,
                [],
                null,
                closed ? RetryEnd.canceled : null,
              ),
            );
        final observations = runtime.changes.toList();
        // Confirmation is outstanding. An empty receipt cannot establish
        // whether the Worker started child 2 or stopped during backoff.
        worker.events.send(_release(g, shutdown.id));
        worker.events.send(SnapshotEvent(g, evidence(3, 5))); // no confirmation
        worker.events.send(SnapshotEvent(g, evidence(2, 3))); // reused lease
        worker.events.send(SnapshotEvent(g, evidence(2, 4)));
        void release(int child, int lease) => worker.events.send(
          ReleaseReport(
            g,
            shutdown.id,
            evidence(child, lease, closed: true),
            true,
          ),
        );
        release(1, 3);
        release(1, 4);
        release(2, 5);
        worker.events.send(_release(g, shutdown.id));
        release(2, 4);
        if (!exitFirst) {
          await probe
              .waitFor<_Acknowledged>((_) => true)
              .timeout(const Duration(seconds: 3));
          worker.commands.send(_WorkerControl.exit);
          expect((await closing).canExit, isTrue);
        }
        final states = await observations.timeout(const Duration(seconds: 3));
        expect(states.last.deviceCheck?.lease, 4);
        final occupied = states.firstWhere(
          (s) => s.gate == DeviceGateState.occupied,
        );
        expect(occupied.deviceCheck?.lease, 4);
        expect(occupied.checkCleanup, DeviceRestriction.busy);
        expect(occupied.deviceCheck?.gateReleased, isFalse);
        expect(states.last.retry, same(original.retry));
        expect(runtime.deviceMutationOpen, isFalse);
        expect(
          states.last.deviceCheck?.resultObservedAt,
          original.deviceCheck?.resultObservedAt,
        );
        expect(states.last.deviceCheck?.gateReleased, isTrue);
        expect(states.last.checkCleanup, isNull);
        expect(runtime.retirement.fault, CoordinationFault.observationFailed);
        expect(runtime.retirement.canReplace, isTrue);
      },
    );
  }

  for (final child in [1, 2]) {
    test(
      'Worker loss during backoff accepts a final receipt for child $child',
      () async {
        final probe = _WorkerProbe();
        addTearDown(probe.dispose);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused',
          entry: _controlledEntry(probe.port.sendPort, false),
        );
        await runtime.start();
        final worker = await probe.waitFor<_WorkerReady>((_) => true);
        addTearDown(() => worker.commands.send(_WorkerControl.exit));
        final generation = runtime.generation;
        final target = TcpTarget(host: 'owned.invalid', port: 434);
        const options = DeviceCheckOptions(retryTemporaryDns: true);
        final first = runtime.startDeviceCheck(target, options);
        await first.accepted;
        expect(runtime.snapshot.gate, DeviceGateState.free);
        expect(runtime.snapshot.retry?.active, isTrue);
        expect(runtime.deviceMutationOpen, isFalse);
        worker.commands.send(VerifyCheckRetry(generation - 1, first.id, 2, 1));
        worker.commands.send(VerifyCheckRetry(generation, first.id, 2, 2));
        final reply = await probe.waitFor<ConfirmCheckRetry>(
          (e) => e.schedule == 2,
        );
        expect(reply.allowed, isTrue);
        expect(probe.seen.whereType<ConfirmCheckRetry>(), hasLength(1));
        final shutdown = runtime.shutdown();
        final close = await probe.waitFor<_ShutdownSeen>((_) => true);
        worker.commands.send(_WorkerControl.exit);
        await _state(runtime, (s) => s.workerExited);
        expect((await shutdown).canExit, isFalse);
        expect(runtime.snapshot.phase, RuntimePhase.fault);
        expect(runtime.deviceMutationOpen, isFalse);
        expect(runtime.pendingCount, 0);
        expect(runtime.deviceIntentCount, 1);
        // Confirmation may or may not have reached the Worker. The receipt is
        // the first observation of which child ended the parent.
        worker.events.send(
          ReleaseReport(
            generation,
            close.id,
            RuntimeSnapshot(
              generation: generation,
              phase: RuntimePhase.closed,
              owner: OwnerFact.released,
              storage: StorageState.closed,
              deviceCheck: child == 1
                  ? runtime.snapshot.deviceCheck
                  : DeviceCheckSnapshot(
                      id: first.id,
                      lease: 4,
                      target: target,
                      options: options,
                      settled: true,
                      gateReleased: true,
                    ),
              retry: CheckRetryStatus(
                first.id,
                child,
                [],
                null,
                RetryEnd.revoked,
              ),
            ),
            true,
          ),
        );
        await runtime.changes.drain<void>().timeout(const Duration(seconds: 3));
        expect(runtime.snapshot.deviceCheck?.lease, child == 1 ? 3 : 4);
        expect(runtime.deviceMutationOpen, isFalse);
        expect(runtime.openPortCount, 0);
        expect(runtime.retirement.canReplace, isTrue);
      },
    );
  }

  for (final order in _ReleaseOrder.values) {
    test(
      'timed-out shutdown reconciles $order without closing again',
      () async {
        final probe = _WorkerProbe();
        addTearDown(probe.dispose);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused',
          entry: _controlledEntry(
            probe.port.sendPort,
            order == _ReleaseOrder.beforeExitTimeout,
          ),
          deadline: const Duration(seconds: 2),
        );
        await runtime.start();
        final worker = await probe.waitFor<_WorkerReady>((_) => true);
        addTearDown(() => worker.commands.send(_WorkerControl.exit));

        final editor = await _edit(runtime);
        var requestCompletions = 0;
        final pending = runtime
            .request(const ReadOffline())
            .then<Object?>(
              (value) {
                requestCompletions++;
                return value;
              },
              onError: (Object error) {
                requestCompletions++;
                return error;
              },
            );
        final read = await probe.waitFor<_ReadSeen>((_) => true);
        final firstShutdown = runtime.shutdown();
        expect(identical(firstShutdown, runtime.shutdown()), true);
        final close = await probe.waitFor<_ShutdownSeen>((_) => true);
        final unknown = await firstShutdown;
        expect(unknown.canExit, false);
        _retained(editor);
        expect(runtime.retirement.canReplace, false);
        expect(runtime.pendingCount, 0);
        expect(runtime.openPortCount, 3);
        expect(
          await pending,
          isA<RuntimeFault>().having(
            (e) => e.host,
            'request outcome',
            CoordinationFault.requestUnknown,
          ),
        );
        expect(requestCompletions, 1);

        if (order == _ReleaseOrder.afterExit) {
          worker.commands.send(_WorkerControl.exit);
          await _state(runtime, (s) => s.workerExited);
          expect(runtime.snapshot.owner, OwnerFact.unknown);
          expect(runtime.openPortCount, 1);
          expect((await runtime.shutdown()).canExit, false);
          // Model a final release message delivered on the event port after the
          // independent onExit port. The worker has no native resources in this
          // client-protocol fixture; only these controlled facts are simulated.
          worker.events.send(_release(runtime.generation, close.id));
        } else {
          if (order == _ReleaseOrder.afterTimeout) {
            worker.commands.send(_WorkerControl.release);
          }
          await _state(runtime, (s) => s.owner == OwnerFact.released);
          await probe.waitFor<_Acknowledged>((_) => true);
          expect(runtime.snapshot.workerExited, false);
          expect((await runtime.shutdown()).canExit, false);
          expect(runtime.openPortCount, 3);
          // A timed-out request's late reply must remain ignored even though
          // authoritative release/exit facts can later permit application quit.
          worker.events.send(
            RequestReply(
              runtime.generation,
              read.id,
              value: OfflineSnapshot(null, 1000, [], null),
            ),
          );
          worker.commands.send(_WorkerControl.exit);
        }

        await _state(
          runtime,
          (s) => s.owner == OwnerFact.released && s.workerExited,
        );
        // Disposal is triggered by the late facts themselves, before another
        // caller asks permission to quit.
        await runtime.changes.drain<void>();
        expect(runtime.openPortCount, 0);
        final reconciled = runtime.shutdown();
        expect(identical(reconciled, runtime.shutdown()), true);
        final verified = await reconciled;
        expect(verified.canExit, true);
        _retained(editor);
        expect(runtime.retirement.canReplace, true);
        expect(runtime.retirement.blockers, isEmpty);
        expect(verified.resourcesReleased, true);
        expect(verified.workerWasSpawned, true);
        expect(verified.workerExited, true);
        expect(runtime.openPortCount, 0);
        expect(runtime.pendingCount, 0);
        expect(requestCompletions, 1);
        expect(
          (await firstShutdown).canExit,
          false,
          reason: 'The earlier unknown observation remains immutable',
        );
        expect(probe.seen.whereType<_ShutdownSeen>().length, 1);
        expect(close.count, 1);
      },
    );
  }

  test(
    'rejected Isolate.spawn owns nothing and permits exit without onExit',
    () async {
      final backend = FakeBleBackend();
      addTearDown(backend.detach);
      final unsendable = ReceivePort();
      addTearDown(unsendable.close);
      var resolutions = 0;
      final runtime = RuntimeController(
        resolveDirectory: () async {
          resolutions++;
          return '/unused';
        },
        entry: _unsendableEntry(unsendable),
        bleDiscovery: BleDiscoveryOwner(backend),
      );
      final pending = expectLater(
        runtime.request(const ReadOffline()),
        throwsA(
          isA<RuntimeFault>()
              .having(
                (e) => e.host,
                'creation failure',
                CoordinationFault.spawnFailed,
              )
              .having((e) => e.cleanupUnconfirmed, 'no owner', false),
        ),
      );
      final start = runtime.start();
      expect(identical(start, runtime.start()), true);
      await start;
      await pending;
      expect(resolutions, 1);
      expect(runtime.snapshot.phase, RuntimePhase.fault);
      expect(runtime.snapshot.owner, OwnerFact.none);
      expect(runtime.snapshot.workerExited, false);
      expect(runtime.snapshot.error!.cleanupUnconfirmed, false);
      expect(runtime.pendingCount, 0);
      expect(runtime.openPortCount, 0);
      final shutdown = runtime.shutdown();
      expect(identical(shutdown, runtime.shutdown()), true);
      final result = await shutdown;
      expect(result.canExit, true);
      expect(result.resourcesReleased, true);
      expect(result.workerWasSpawned, false);
      expect(result.workerExited, false);
      expect(backend.hasWaitingRequest, isFalse);
    },
  );

  test('bootstrap failure reports no native owner while Quit awaits passive retirement', () async {
    final backend = _PendingObserverBackend();
    addTearDown(backend.dispose);
    final runtime = RuntimeController(
      prepareForResources: () async =>
          throw StateError('Fixture bootstrap failure'),
      resolveDirectory: () async => '/unused',
      bleDiscovery: BleDiscoveryOwner(backend),
    );
    await runtime.start();
    expect(backend.retiring, isTrue);
    expect(runtime.snapshot.owner, OwnerFact.none);
    expect(runtime.snapshot.error?.host, CoordinationFault.spawnFailed);
    expect(runtime.snapshot.error?.cleanupUnconfirmed, isFalse);

    var exited = false;
    final shutdown = runtime.shutdown().then((outcome) {
      exited = true;
      return outcome;
    });
    await Future<void>.delayed(Duration.zero);
    expect(exited, isFalse);
    backend.releaseObserver();
    final result = await shutdown;
    expect(result.canExit, isTrue);
    expect(result.workerWasSpawned, isFalse);
    expect(runtime.snapshot.error?.cleanupUnconfirmed, isFalse);
    expect(backend.nativeCalls, 0);
  });
}

final class _PendingObserverBackend implements BleBackend {
  final _released = Completer<void>();
  late final _events = StreamController<BleEvent>(
    onCancel: () {
      retiring = true;
      return _released.future;
    },
  );
  bool retiring = false;
  int nativeCalls = 0;

  @override
  Stream<BleEvent> get events => _events.stream;

  @override
  bool get hasConnectionResources => false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    nativeCalls++;
    return super.noSuchMethod(invocation);
  }

  void releaseObserver() {
    if (!_released.isCompleted) _released.complete();
  }

  void failObserver() {
    _released.completeError(
      StateError('Synthetic observer cancellation failure'),
    );
  }

  Future<void> dispose() {
    releaseObserver();
    return _events.close();
  }
}

Future<(RuntimeController, _WorkerReady, _WorkerProbe)> _startControlled({
  bool deferCheck = false,
  bool deferStart = false,
  bool ble = false,
}) async {
  final probe = _WorkerProbe();
  addTearDown(probe.dispose);
  final runtime = RuntimeController(
    resolveDirectory: () async => '/unused',
    entry: _controlledEntry(
      probe.port.sendPort,
      false,
      deferCheck: deferCheck,
      deferStart: deferStart,
    ),
    bleDiscovery: ble ? BleDiscoveryOwner(FakeBleBackend()) : null,
  );
  await runtime.start();
  final worker = await probe.waitFor<_WorkerReady>((_) => true);
  addTearDown(() => worker.commands.send(_WorkerControl.exit));
  return (runtime, worker, probe);
}

Future<RuntimeSnapshot> _state(
  RuntimeController runtime,
  bool Function(RuntimeSnapshot) predicate,
) async {
  if (predicate(runtime.snapshot)) return runtime.snapshot;
  return runtime.changes.firstWhere(predicate);
}

enum _ReleaseOrder { afterTimeout, beforeExitTimeout, afterExit }

enum _WorkerControl { release, exit }

final class _WorkerReady {
  const _WorkerReady(this.commands, this.events);
  final SendPort commands, events;
}

final class _ShutdownSeen {
  const _ShutdownSeen(this.id, this.count);
  final int id, count;
}

final class _ReadSeen {
  const _ReadSeen(this.id);
  final int id;
}

final class _Acknowledged {
  const _Acknowledged();
}

final class _WorkerProbe {
  _WorkerProbe() {
    subscription = port.listen((event) {
      seen.add(event);
      events.add(event);
    });
  }
  final port = ReceivePort();
  final seen = <Object?>[];
  final events = StreamController<Object?>.broadcast(sync: true);
  late final StreamSubscription<Object?> subscription;
  Future<T> waitFor<T>(bool Function(T) predicate) async {
    for (final event in seen.whereType<T>()) {
      if (predicate(event)) return event;
    }
    return await events.stream.where((e) => e is T && predicate(e)).first as T;
  }

  Future<void> dispose() async {
    await subscription.cancel();
    port.close();
    await events.close();
  }
}

// Separate factories keep closure capture graphs small and reviewable. One
// entry captures only sendable values; the other deliberately captures an
// unsendable ReceivePort so the real SDK rejects creation before worker entry.
void Function(WorkerBootstrap) _controlledEntry(
  SendPort observer,
  bool releaseEarly, {
  bool deferCheck = false,
  bool deferStart = false,
  bool sendReady = true,
}) =>
    (bootstrap) => _controlledWorker(
      bootstrap,
      observer,
      releaseEarly,
      deferCheck,
      deferStart,
      sendReady,
    );
void Function(WorkerBootstrap) _unsendableEntry(ReceivePort unsendable) =>
    (bootstrap) => unsendable.sendPort.send(bootstrap.generation);

ReleaseReport _release(int generation, int id) => ReleaseReport(
  generation,
  id,
  RuntimeSnapshot(
    generation: generation,
    sequence: 2,
    phase: RuntimePhase.closed,
    owner: OwnerFact.released,
    storage: StorageState.closed,
  ),
  true,
);

void _controlledWorker(
  WorkerBootstrap bootstrap,
  SendPort observer,
  bool releaseEarly,
  bool deferCheck,
  bool deferStart,
  bool sendReady,
) {
  final commands = ReceivePort();
  var shutdownId = 0, shutdownCount = 0;
  commands.listen((message) {
    if (message is VerifyCheckRetry) {
      bootstrap.events.send(message);
      return;
    }
    if (message is ConfirmCheckRetry) {
      observer.send(message);
      return;
    }
    if (message == _WorkerControl.exit) {
      commands.close();
      return;
    }
    if (message == _WorkerControl.release) {
      bootstrap.events.send(_release(bootstrap.generation, shutdownId));
      return;
    }
    if (message is ReleaseAcknowledged) {
      observer.send(const _Acknowledged());
      return; // Exit is held independently until the test permits it.
    }
    if (message is! RequestEnvelope) return;
    if (deferStart &&
        (message.request is DeviceStartRequest ||
            message.request is CommitBleStart)) {
      observer.send(message);
      return;
    }
    if (message.request is StopRuntime) observer.send(message.request);
    if (message.request case PrepareBleStart(
      :final start,
      :final originCutoff,
    )) {
      bootstrap.events.send(
        RequestReply(
          bootstrap.generation,
          message.id,
          value: BleStartPrepared(
            BleBridgeScope(
              runtime: bootstrap.generation,
              lease: 4,
              start: start.id,
              kind: start.kind,
              preflight: message.id,
            ),
            originCutoff,
          ),
        ),
      );
      return;
    }
    if (message.request case StartDeviceCheck start) {
      if (deferCheck) {
        observer.send(message);
        return;
      }
      bootstrap.events.send(
        SnapshotEvent(
          bootstrap.generation,
          RuntimeSnapshot(
            generation: bootstrap.generation,
            sequence: 2,
            phase: RuntimePhase.ready,
            owner: OwnerFact.held,
            deviceCheck: DeviceCheckSnapshot(
              id: start.id,
              lease: 3,
              target: start.target,
              options: start.options,
              resultObservedAt: DateTime.utc(2026),
              settled: true,
              gateReleased: true,
            ),
            retry: CheckRetryStatus(
              start.id,
              1,
              [],
              const Duration(seconds: 1),
              null,
            ),
          ),
        ),
      );
    }
    if (message.request is ShutdownRuntime) {
      shutdownId = message.id;
      observer.send(_ShutdownSeen(shutdownId, ++shutdownCount));
      if (releaseEarly) {
        bootstrap.events.send(_release(bootstrap.generation, shutdownId));
      }
    } else if (message.request case ReadDraft(:final id)) {
      final time = DateTime.utc(2026);
      bootstrap.events.send(
        RequestReply(
          bootstrap.generation,
          message.id,
          value: DraftValue(
            DraftSnapshot(id, 7, 'Fixture', 'saved', time, time, 5),
          ),
        ),
      );
    } else if (message.request is RestoreConnection ||
        message.request is ListDrafts) {
      bootstrap.events.send(
        RequestReply(
          bootstrap.generation,
          message.id,
          value: message.request is RestoreConnection
              ? const ConnectionValue(null, 0)
              : DraftPage([], null),
        ),
      );
    } else if (message.request is ReadOffline) {
      observer.send(_ReadSeen(message.id));
    } else {
      bootstrap.events.send(
        RequestReply(bootstrap.generation, message.id, value: const Accepted()),
      );
    }
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  if (sendReady) {
    bootstrap.events.send(
      SnapshotEvent(
        bootstrap.generation,
        RuntimeSnapshot(
          generation: bootstrap.generation,
          sequence: 1,
          phase: RuntimePhase.ready,
          owner: OwnerFact.held,
        ),
      ),
    );
  }
  observer.send(_WorkerReady(commands.sendPort, bootstrap.events));
}

Future<DraftEditor> _edit(RuntimeController runtime) async {
  final editor = DraftEditor(runtime);
  addTearDown(editor.dispose);
  expect(
    await editor.select(
      'fixture',
      ({required unknown}) async => LeaveChoice.continueEditing,
    ),
    true,
  );
  expect(editor.baseline?.revision, 7);
  editor.body.text = 'local edit';
  expect(editor.dirty, true);
  return editor;
}

void _retained(DraftEditor editor) {
  expect(editor.baseline?.revision, 7);
  expect(editor.body.text, 'local edit');
  expect(editor.dirty, true);
  expect(editor.canSave, false);
  expect(editor.runtime.snapshot.phase, RuntimePhase.fault);
}
