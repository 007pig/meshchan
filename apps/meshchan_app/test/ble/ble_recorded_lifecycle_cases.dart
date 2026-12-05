part of 'ble_recorded_process_test.dart';

void _lifecycleCases() {
  group('BLE recorded lifecycle', () {
    for (final fault in [
      CompanionFixtureFailure.connect,
      CompanionFixtureFailure.peerAuthorizationOnSubscribe,
    ]) {
      test(
        'selected Ping records ${fault.name} failure without a write',
        () async {
          final fixture = await _Fixture.open('selected-${fault.name}', [
            RecordedPeerMode.check,
            RecordedPeerMode.ping,
          ]);
          fixture.backend
            ..failure = fault
            ..holdDisconnect = true;
          final id = await fixture.start(DiagnosticOperation.ping);
          final native = await fixture.backend.awaitAttempt(1);
          final pending = await _pendingRecord(fixture, id, native);
          expect(pending.logical, LogicalReason.initializationFailed);
          expect(native.connecting.isCompleted, isTrue);
          expect(
            native.subscribing.isCompleted,
            fault != CompanionFixtureFailure.connect,
          );
          expect(native.writeCount, 0);
          expect(fixture.peer.attempts, isEmpty);
          native.proveRelease();
          final failed = await _assertFinal(fixture, id, pending);
          fixture.backend
            ..failure = null
            ..holdDisconnect = false;
          final next = await fixture.start(DiagnosticOperation.ping);
          expect(next, isNot(id));
          final successful = await fixture.settled(next);
          expect(successful.runId, isNot(failed.runId));
          await fixture.readExact(successful, DiagnosticOperation.ping);
          await fixture.finish();
        },
      );
    }

    for (final phase in ['connect', 'subscribe']) {
      test(
        'Cancel fences held $phase before any initialization write',
        () async {
          final fixture = await _Fixture.open('cancel-$phase', [
            RecordedPeerMode.check,
            RecordedPeerMode.ping,
          ]);
          fixture.backend
            ..holdConnect = phase == 'connect'
            ..holdSubscription = phase == 'subscribe'
            ..holdDisconnect = true;
          final id = await fixture.start(DiagnosticOperation.ping);
          final native = await fixture.backend.awaitAttempt(1);
          await (phase == 'connect'
              ? native.connecting.future
              : native.subscribing.future);
          final handle = await _cancel(fixture, id);
          final pending = await _pendingRecord(fixture, id, native);
          expect(pending.logical, LogicalReason.canceled);
          expect(native.writeCount, 0);
          expect(fixture.peer.attempts, isEmpty);
          if (phase == 'connect') {
            // The retired attempt receives the late native connection event.
            fixture.backend.publish(
              BleConnected(
                fixture.backend.nextSequence(),
                generation: native.generation,
                peripheral: native.peripheral,
              ),
            );
          }
          native.proveRelease();
          await _assertFinal(fixture, id, pending);
          expect(native.subscribing.isCompleted, phase == 'subscribe');
          expect(native.writeCount, 0);
          await fixture.runtime.cancelRecordedDiagnostic(handle);
          fixture.backend
            ..holdConnect = false
            ..holdSubscription = false
            ..holdDisconnect = false;
          final next = await fixture.start(DiagnosticOperation.ping);
          expect(next, isNot(id));
          final result = await fixture.settled(next);
          await fixture.readExact(result, DiagnosticOperation.ping);
          expect(
            fixture.backend.attempts.last.generation,
            isNot(native.generation),
          );
          await fixture.finish();
        },
      );
    }

    test('Cancel fences a queued Ping write before native submission', () async {
      final fixture = await _Fixture.open('cancel-before-native', [
        RecordedPeerMode.ping,
        RecordedPeerMode.ping,
      ], holdPingBeforeNative: true);
      fixture.backend.holdDisconnect = true;
      final id = await fixture.start(DiagnosticOperation.ping);
      final relay = fixture.writeRelay!;
      final write = await relay.pingWrite.future;
      final native = fixture.backend.attempts.single;
      expect(native.appStart.isCompleted, isTrue);
      expect(
        fixture.peer.attempts.every((peer) => peer.receivedPing == 0),
        isTrue,
      );
      final nativeCalls = native.writeCount;
      final handle = await _cancel(fixture, id);
      final pending = await _pendingRecord(fixture, id, native);
      expect(pending.logical, LogicalReason.canceled);
      // Make the held ordered messages arrive after Close has fenced the path.
      relay.releaseOrdered();
      native.proveRelease();
      final receipt = await relay.pingRelease.future;
      expect(receipt.runtime, write.runtime);
      expect(receipt.attempt, write.attempt);
      expect(receipt.write, write.write);
      expect(receipt.nativeGeneration, native.generation);
      expect(receipt.submission, BleWriteSubmission.notSubmitted);
      final finished = await _assertFinal(fixture, id, pending);
      expect(native.writeCount, nativeCalls);
      expect(
        fixture.peer.attempts.every((peer) => peer.receivedPing == 0),
        isTrue,
      );
      fixture.receipts['pendingWrite'] = _writeReceipt(
        write,
        receipt,
        native,
        finished,
      );

      fixture.backend
        ..holdDisconnect = false
        ..holdSubscription = true;
      final next = await fixture.start(DiagnosticOperation.ping);
      final successor = await fixture.backend.awaitAttempt(2);
      await successor.subscribing.future;
      await expectLater(
        fixture.runtime.cancelRecordedDiagnostic(handle),
        throwsA(
          isA<RuntimeFault>().having(
            (error) => error.host,
            'host',
            CoordinationFault.staleRequest,
          ),
        ),
      );
      expect(successor.canceled.isCompleted, isFalse);
      successor.confirmSubscription();
      final result = await fixture.settled(next);
      expect(result.runId, isNot(finished.runId));
      await fixture.readExact(result, DiagnosticOperation.ping);
      expect(fixture.peer.attempts.last.receivedPing, 1);
      await fixture.finish();
    });

    test(
      'Cancel and remote disconnect keep their first known logical result',
      () async {
        final fixture = await _Fixture.open('cancel-and-disconnect', [
          RecordedPeerMode.holdPingWrite,
          RecordedPeerMode.holdPingWrite,
          RecordedPeerMode.holdResponderInbox,
          RecordedPeerMode.ping,
          RecordedPeerMode.ping,
        ], traceWrites: true);
        fixture.backend.holdDisconnect = true;
        final expected = <String, Map<String, Object?>>{};
        final observed = <Map<String, Object?>>[];
        for (final cancelFirst in [true, false]) {
          final id = await fixture.start(DiagnosticOperation.ping);
          final ordinal = cancelFirst ? 1 : 2;
          final native = await fixture.backend.awaitAttempt(ordinal);
          // Observe independent command acceptance while its native result is held.
          await fixture.peerReached('pingDecoded', ordinal: ordinal);
          final write = await fixture.writeRelay!.nextPingWrite();
          final peer = fixture.peer.attempts.last;
          expect(peer.receivedPing, 1);
          expect(peer.queuedReplies, 1);
          final nativeWrites = native.writeCount;
          if (cancelFirst) {
            await _cancel(fixture, id);
          } else {
            fixture.backend.publish(
              BleTerminal(
                fixture.backend.nextSequence(),
                generation: native.generation,
                peripheral: native.peripheral,
                reason: BleTerminalReason.disconnected,
                localRequested: false,
                release: BleRelease.pending,
              ),
            );
          }
          final pending = await _pendingRecord(fixture, id, native);
          final logical = pending.logical;
          if (cancelFirst) {
            expect(logical, LogicalReason.canceled);
          } else {
            expect(
              pending.summary?.failure?.session?.kind,
              FailureKind.disconnected,
            );
            expect(logical, isNot(LogicalReason.canceled));
            expect(fixture.diagnostics.attempt?.cancelRequested, isFalse);
            await _cancel(fixture, id);
            expect(
              fixture.diagnostics.attempt?.summary?.reason,
              pending.logical,
            );
            expect(
              fixture.diagnostics.attempt?.summary?.failure?.session?.kind,
              FailureKind.disconnected,
            );
          }
          native.proveRelease();
          final release = await fixture.writeRelay!.nextPingRelease();
          expect(release.runtime, write.runtime);
          expect(release.attempt, write.attempt);
          expect(release.write, write.write);
          expect(release.submission, BleWriteSubmission.submitted);
          final settled = await _assertFinal(fixture, id, pending);
          expect(native.writeCount, nativeWrites);
          expect(peer.receivedPing, 1);
          expect(peer.queuedReplies, 1);
          final row = await fixture.readHistory(settled.runId!);
          expected[row.runId.value] = _runFacts(row);
          observed.add({
            'first': cancelFirst ? 'cancel' : 'remoteDisconnect',
            'oldRepliesAtPeer': peer.queuedReplies,
            ..._writeReceipt(write, release, native, settled),
          });
        }

        final responder = await fixture.start(DiagnosticOperation.respond);
        final native = await fixture.backend.awaitAttempt(3);
        await fixture.peerReached('inboxHeld');
        final peer = fixture.peer.attempts.last;
        expect(native.appStart.isCompleted, isTrue);
        expect(peer.reads, 1);
        await _cancel(fixture, responder);
        final pending = await _pendingRecord(fixture, responder, native);
        expect(pending.logical, LogicalReason.canceled);
        final summary = pending.summary! as RespondSummary;
        expect(summary.responseAttempts, 0);
        expect(summary.localResponsesConfirmed, 0);
        final writes = native.writeCount;
        native.proveRelease();
        final stopped = await _assertFinal(fixture, responder, pending);
        expect(native.writeCount, writes);
        expect(peer.receivedPong, 0);
        final stoppedRow = await fixture.readHistory(stopped.runId!);
        expected[stoppedRow.runId.value] = _runFacts(stoppedRow);
        observed.add({
          'first': 'cancelAtInbox',
          'attempt': responder,
          'runId': stopped.runId,
          'nativeWrites': writes,
          'queueReads': peer.reads,
          'peerPongs': peer.receivedPong,
          'logical': stopped.logical?.name,
        });

        fixture.backend.holdDisconnect = false;
        for (var index = 0; index < 2; index++) {
          final next = await fixture.start(DiagnosticOperation.ping);
          final result = await fixture.settled(next);
          await fixture.readExact(result, DiagnosticOperation.ping);
          final row = fixture.history.detail!;
          expected[row.runId.value] = _runFacts(row);
        }
        await _exportFaultContinuation(fixture, expected, observed);
        final draft = await fixture.runtime.saveDraft(
          title: lifecycleDraftTitle,
          body: lifecycleDraftBody,
          session: 8,
        );
        fixture.receipts.addAll({
          'draftId': draft.id,
          'lifecycleRuns': expected,
          'observations': observed,
        });
        await fixture.finish();
        fixture.checkPersistedProjection();
      },
    );

    for (final quitFirst in [true, false]) {
      test(
        'active Ping preserves the first outcome with ${quitFirst ? 'Quit' : 'remote disconnect'} first',
        () async {
          final fixture = await _Fixture.open(
            quitFirst ? 'quit-before-disconnect' : 'disconnect-before-quit',
            [RecordedPeerMode.holdPingWrite],
            traceWrites: true,
            holdQuitCompletion: quitFirst,
          );
          fixture.backend.holdDisconnect = true;
          final id = await fixture.start(DiagnosticOperation.ping);
          await fixture.peerReached('pingDecoded');
          final write = await fixture.writeRelay!.nextPingWrite();
          final native = fixture.backend.attempts.single;
          final writes = native.writeCount;
          OperationSnapshot? earlier;
          if (!quitFirst) {
            fixture.backend.publish(
              BleTerminal(
                fixture.backend.nextSequence(),
                generation: native.generation,
                peripheral: native.peripheral,
                reason: BleTerminalReason.disconnected,
                localRequested: false,
                release: BleRelease.pending,
              ),
            );
            earlier = await _pendingRecord(fixture, id, native);
            expect(earlier.logical, LogicalReason.sendFailed);
            expect(
              earlier.summary?.failure?.session?.kind,
              FailureKind.disconnected,
            );
            expect(earlier.cancelRequested, isFalse);
          }

          var quitReturned = false;
          final shutdown = fixture.runtime.shutdown().then((outcome) {
            quitReturned = true;
            return outcome;
          });
          await fixture.state(
            (state) => state.stopReceived && state.operation?.attemptId == id,
          );
          await native.canceled.future;
          expect(quitReturned, isFalse);
          expect(fixture.runtime.snapshot.owner, OwnerFact.held);
          expect(fixture.runtime.snapshot.workerExited, isFalse);
          expect(native.release, BleRelease.pending);
          if (fixture.quitBarrier case final barrier?) {
            final held = await barrier.next<({int shutdown, int deferred})>();
            expect(held.deferred, greaterThan(0));
            final terminal = await barrier.next<BleBridgeTerminal>();
            expect(terminal.shutdown, held.shutdown);
            expect(terminal.runtime, write.runtime);
            expect(terminal.attempt, write.attempt);
            expect(terminal.nativeGeneration, write.nativeGeneration);
            expect(terminal.failure, BleBridgeFailure.closed);
            final aborted = await barrier.next<BleBridgeWriteResult>();
            expect(aborted.runtime, write.runtime);
            expect(aborted.attempt, write.attempt);
            expect(aborted.nativeGeneration, write.nativeGeneration);
            expect(aborted.write, write.write);
            expect(aborted.sequence, terminal.sequence + 1);
            expect(aborted.failure, BleBridgeFailure.closed);
            expect(fixture.runtime.snapshot.operation?.logical, isNull);
            expect(fixture.runtime.snapshot.operation?.logicalSave, isNull);
            expect(quitReturned, isFalse);

            await barrier.release();
            await fixture.state(
              (state) =>
                  state.operation?.attemptId == id &&
                  state.operation?.cancelRequested == true &&
                  state.operation?.logical == LogicalReason.canceled &&
                  state.operation?.logicalSave?.state ==
                      RecordingSaveState.committed,
            );
            expect(native.release, BleRelease.pending);
            expect(quitReturned, isFalse);
          }
          native.proveRelease();
          final release = await fixture.writeRelay!.nextPingRelease();
          expect(release.runtime, write.runtime);
          expect(release.attempt, write.attempt);
          expect(release.write, write.write);
          expect(release.submission, BleWriteSubmission.submitted);
          final outcome = await shutdown;
          expect(outcome.canExit, isTrue);
          final settled = await fixture.settled(id);
          expect(
            settled.logical,
            quitFirst ? LogicalReason.canceled : LogicalReason.sendFailed,
          );
          if (earlier != null) {
            expect(settled.runId, earlier.runId);
            expect(
              logicalFacts(settled.summary!),
              logicalFacts(earlier.summary!),
            );
          }
          expect(settled.registration?.state, RecordingSaveState.committed);
          expect(settled.logicalSave?.state, RecordingSaveState.committed);
          expect(settled.cleanupSave?.state, RecordingSaveState.committed);
          expect(native.writeCount, writes);
          expect(fixture.peer.attempts.single.queuedReplies, 1);
          fixture.receipts['quitOrder'] = _writeReceipt(
            write,
            release,
            native,
            settled,
          );
          await fixture.finish();
        },
      );
    }

    test(
      'logical save failure preserves release and leaves one prepared row',
      () async {
        final fixture = await _Fixture.open('logical-save-failed', [
          RecordedPeerMode.ping,
        ], failLogicalSave: true);
        final id = await fixture.start(DiagnosticOperation.ping);
        final result = await fixture.settled(id);
        expect(result.registration?.state, RecordingSaveState.committed);
        expect(result.logical, LogicalReason.completed);
        checkSuccessfulResult(result.summary!);
        expect(result.logicalSave?.state, RecordingSaveState.failed);
        expect(result.logicalSave?.error, CoreErrorCode.storageWriteFailed);
        expect(result.cleanupSave?.state, RecordingSaveState.committed);
        expect(result.cleanupSave?.finalCleanup, isTrue);
        expect(result.fullySuccessful, isFalse);
        final row = await fixture.readHistory(result.runId!);
        expect(row.recordState, DiagnosticRecordState.prepared);
        expect(row.result, isNull);
        expect(row.cleanup.core.state, CleanupState.succeeded);
        await fixture.history.apply();
        expect(fixture.history.page?.items.single.runId.value, result.runId);
        expect(fixture.backend.attempts, hasLength(1));
        expect(fixture.peer.attempts.single.receivedPing, 1);
        fixture.receipts['logicalSaveFailure'] = {
          'runId': result.runId,
          'observedLogical': result.logical?.name,
          'stored': _runFacts(row),
          'finalCleanupSaved': result.cleanupSave?.finalCleanup,
          'nativeConnects': fixture.backend.attempts.length,
          'peerPings': fixture.peer.attempts.single.receivedPing,
        };
        await fixture.finish();
      },
    );

    for (final settleBeforeLoss in [false, true]) {
      final mode = settleBeforeLoss
          ? 'settled-worker-loss'
          : 'prepared-worker-loss';
      test('$mode blocks clean Quit and preserves the exact durable phase', () async {
        final fixture = await _Fixture.open(mode, [
          RecordedPeerMode.holdPingWrite,
        ]);
        fixture.backend.holdDisconnect = true;
        final id = await fixture.start(DiagnosticOperation.ping);
        await fixture.peerReached('pingDecoded');
        final native = fixture.backend.attempts.single;
        expect(native.registeredRunsAtCreate, 1);
        await fixture.state((state) => state.operation?.runId != null);
        final runId = fixture.diagnostics.attempt!.runId!;
        if (settleBeforeLoss) {
          await _cancel(fixture, id);
          final pending = await _pendingRecord(fixture, id, native);
          expect(pending.logical, LogicalReason.canceled);
        }
        final row = await fixture.readHistory(runId);
        expect(
          row.recordState,
          settleBeforeLoss
              ? DiagnosticRecordState.settled
              : DiagnosticRecordState.prepared,
        );
        expect(
          row.result?.reason,
          settleBeforeLoss ? LogicalReason.canceled : null,
        );
        expect(
          row.cleanup.core.state,
          settleBeforeLoss ? CleanupState.pending : CleanupState.unconfirmed,
        );
        expect(fixture.peer.attempts.single.receivedPing, 1);
        expect(fixture.peer.attempts.single.queuedReplies, 1);
        final draft = await fixture.runtime.saveDraft(
          title: lifecycleDraftTitle,
          body: lifecycleDraftBody,
          session: 8,
        );
        (await fixture.workerCommands.future).send(
          CompanionFixtureControl.exit,
        );
        await fixture.state((state) => state.workerExited);
        await native.canceled.future;
        try {
          final outcome = await fixture.runtime.shutdown();
          expect(outcome.workerExited, isTrue);
          expect(outcome.resourcesReleased, isFalse);
          expect(outcome.canExit, isFalse);
          expect(fixture.runtime.snapshot.owner, OwnerFact.unknown);
          expect(fixture.runtime.snapshot.gate, DeviceGateState.occupied);
          expect(fixture.runtime.ordinaryAdmissionOpen, isFalse);
          expect(native.retired, isFalse);
          fixture.receipts.addAll({
            'draftId': draft.id,
            'interruptedRun': {'runId': runId, ..._runFacts(row)},
            'attempt': id,
            'nativeGeneration': native.generation,
            'nativeWrites': native.writeCount,
            'deviceQueuedReplies': 1,
            'workerExited': outcome.workerExited,
            'storageReleaseReported': outcome.resourcesReleased,
            'nativeReleasedAtShutdown': native.retired,
            'canExit': outcome.canExit,
            'lastWorkerGate': fixture.runtime.snapshot.gate.name,
          });
          // Retire only fixture-owned native resources after observing refusal.
          // The dead worker cannot deliver a storage shutdown acknowledgment.
          native.proveRelease();
          await fixture.backend.observersRetired.future;
          expect(native.retired, isTrue);
          expect((await fixture.runtime.shutdown()).canExit, isFalse);
          fixture.receipts['fixtureNativeRetired'] = native.retired;
          fixture.writeReceipt();
        } finally {
          if (native.release != BleRelease.released) native.proveRelease();
          fixture.finished = true;
          await fixture.disposeFixture();
        }
      });
    }
  });
}

Future<DiagnosticHandle> _cancel(_Fixture fixture, int id) async {
  final model = fixture.diagnostics;
  final handle = model.handle!;
  expect(handle.id, id);
  expect(model.canCancel, isTrue);
  final initial = model.cancelDiagnostic();
  expect(model.cancelRequested, id);
  expect(model.canCancel, isFalse);
  await initial;
  expect(model.cancelFailure, isNull);
  await fixture.runtime.cancelRecordedDiagnostic(handle);
  await fixture.state((state) => state.operation?.cancelRequested == true);
  return handle;
}

Future<OperationSnapshot> _pendingRecord(
  _Fixture fixture,
  int id,
  CompanionFixtureConnection native,
) async {
  await native.canceled.future;
  await fixture.state((state) {
    final operation = state.operation;
    return operation?.attemptId == id &&
        operation?.logicalSave?.state == RecordingSaveState.committed &&
        operation?.cleanupSave?.state == RecordingSaveState.committed;
  });
  final snapshot = fixture.diagnostics.attempt!;
  expect(snapshot.registration?.state, RecordingSaveState.committed);
  expect(snapshot.cleanupSave?.finalCleanup, isFalse);
  expect(snapshot.coreCleanup, CleanupState.pending);
  expect(snapshot.resourcesReleased, isFalse);
  expect(snapshot.done, isFalse);
  expect(fixture.runtime.snapshot.gate, DeviceGateState.occupied);
  expect(fixture.diagnostics.canStart, isFalse);
  expect(fixture.device.canCheck, isFalse);
  final stored = await fixture.readHistory(snapshot.runId!);
  expect(stored.recordState, DiagnosticRecordState.settled);
  expect(stored.result?.reason, snapshot.logical);
  expect(stored.cleanup.core.state, CleanupState.pending);
  return snapshot;
}

Future<OperationSnapshot> _assertFinal(
  _Fixture fixture,
  int id,
  OperationSnapshot pending,
) async {
  final finalStatus = await fixture.settled(id);
  expect(finalStatus.runId, pending.runId);
  expect(logicalFacts(finalStatus.summary!), logicalFacts(pending.summary!));
  expect(finalStatus.cleanupSave?.state, RecordingSaveState.committed);
  expect(finalStatus.coreCleanup, CleanupState.succeeded);
  expect(finalStatus.hostCleanup, CleanupState.notRequired);
  final row = await fixture.readHistory(finalStatus.runId!);
  expect(row.result?.reason, pending.logical);
  expect(row.cleanup.aggregate, CleanupState.succeeded);
  return finalStatus;
}

Map<String, Object?> _runFacts(DiagnosticRun row) => {
  'operation': row.operation.name,
  'recordState': row.recordState.name,
  'logical': row.result?.reason?.name,
  'coreCleanup': row.cleanup.core.state.name,
  'hostCleanup': row.cleanup.hostSubscriptions.state.name,
};

Map<String, Object?> _writeReceipt(
  BleBridgeWrite write,
  BleBridgeRelease release,
  CompanionFixtureConnection native,
  OperationSnapshot settled,
) => {
  'runtime': write.runtime,
  'attempt': write.attempt,
  'write': write.write,
  'close': release.request,
  'nativeGeneration': native.generation,
  'registrationCountAtOpen': native.registeredRunsAtCreate,
  'nativeWrites': native.writeCount,
  'submission': release.submission.name,
  'release': release.release.name,
  'logical': settled.logical?.name,
  'runId': settled.runId,
};

void _logicalSaveFault(Directory directory, {required bool enabled}) {
  final database = sqlite3.open('${directory.path}/meshchan.sqlite');
  try {
    if (!enabled) {
      database.execute('DROP TRIGGER IF EXISTS fixture_fail_logical_save');
      return;
    }
    database.execute('''
      CREATE TRIGGER fixture_fail_logical_save
      BEFORE UPDATE ON stored_runs
      WHEN NEW.record_state = 'settled' AND OLD.record_state = 'prepared'
      BEGIN
        SELECT RAISE(ABORT, 'Owned fixture rejected logical save');
      END
    ''');
  } finally {
    database.close();
  }
}

/// The relay can hold one ordered Ping while independent Close remains live.
/// Release is forwarded unchanged to the original worker reply port.
final class _WriteRelay {
  _WriteRelay(this.holdPing) {
    ordered.listen((message) {
      if (message is BleBridgeEndpoint) {
        _orderedRoot = message.ordered;
        return;
      }
      if (message is BleBridgeWrite && message.bytes.first == 0x3e) {
        _pendingPings.add(message);
        _pingEvents.add(message);
        if (!pingWrite.isCompleted) {
          pingWrite.complete(message);
          _holding = holdPing;
        }
      }
      if (_holding) {
        _orderedBacklog.add(message);
      } else {
        _orderedRoot.send(message);
      }
    });
    control.listen((message) {
      if (message is BleBridgeEndpoint) {
        _controlRoot = message.control;
        return;
      }
      if (message is! BleBridgeClose ||
          !_pendingPings.any(
            (write) =>
                write.runtime == message.runtime &&
                write.attempt == message.attempt &&
                write.write == message.write,
          )) {
        _controlRoot.send(message);
        return;
      }
      final key = (message.runtime, message.attempt, message.request);
      final tap = _releaseTaps.putIfAbsent(key, () {
        final port = ReceivePort();
        port.listen((event) {
          message.reply.send(event);
          if (event is BleBridgeRelease &&
              event.release == BleBridgeReleaseFact.released) {
            _releaseEvents.add(event);
            if (!pingRelease.isCompleted) pingRelease.complete(event);
          }
        });
        return port;
      });
      _controlRoot.send(
        BleBridgeClose(
          runtime: message.runtime,
          attempt: message.attempt,
          request: message.request,
          write: message.write,
          shutdown: message.shutdown,
          reply: tap.sendPort,
        ),
      );
    });
  }

  final bool holdPing;
  final ordered = ReceivePort(), control = ReceivePort();
  final pingWrite = Completer<BleBridgeWrite>();
  final pingRelease = Completer<BleBridgeRelease>();
  final _pendingPings = <BleBridgeWrite>[];
  final _orderedBacklog = <Object?>[];
  final _releaseTaps = <(int, int, int), ReceivePort>{};
  final _pingEvents = StreamController<BleBridgeWrite>();
  final _releaseEvents = StreamController<BleBridgeRelease>();
  late final _pingIterator = StreamIterator(_pingEvents.stream);
  late final _releaseIterator = StreamIterator(_releaseEvents.stream);
  late SendPort _orderedRoot, _controlRoot;
  bool _holding = false;

  Future<BleBridgeWrite> nextPingWrite() async {
    await _pingIterator.moveNext();
    return _pingIterator.current;
  }

  Future<BleBridgeRelease> nextPingRelease() async {
    await _releaseIterator.moveNext();
    return _releaseIterator.current;
  }

  void releaseOrdered() {
    _holding = false;
    for (final message in _orderedBacklog) {
      _orderedRoot.send(message);
    }
    _orderedBacklog.clear();
  }

  void dispose() {
    ordered.close();
    control.close();
    for (final port in _releaseTaps.values) {
      port.close();
    }
    unawaited(_pingEvents.close());
    unawaited(_releaseEvents.close());
  }
}

void Function(WorkerBootstrap) _relayWorker(
  SendPort observer,
  SendPort ordered,
  SendPort control,
  SendPort? quitBarrier,
) => (bootstrap) {
  final endpoint = bootstrap.bleBridge!;
  ordered.send(endpoint);
  control.send(endpoint);
  void start() => companionFixtureWorker(observer)(
    WorkerBootstrap(
      bootstrap.generation,
      bootstrap.directory,
      bootstrap.events,
      fixtureWrites: bootstrap.fixtureWrites,
      bleBridge: BleBridgeEndpoint(
        runtime: endpoint.runtime,
        ordered: ordered,
        control: control,
      ),
    ),
  );
  if (quitBarrier == null) {
    start();
  } else {
    _deferQuitMicrotasks(quitBarrier, start);
  }
};

final class _QuitCompletionBarrier {
  _QuitCompletionBarrier() {
    messages = StreamIterator(port);
    resume = next<SendPort>();
  }

  final port = ReceivePort();
  late final StreamIterator<Object?> messages;
  late final Future<SendPort> resume;
  bool _released = false;

  Future<T> next<T>() async {
    expect(
      await messages.moveNext().timeout(const Duration(seconds: 5)),
      isTrue,
    );
    return messages.current as T;
  }

  Future<void> release() async {
    if (_released) return;
    _released = true;
    (await resume).send(null);
  }
}

void _deferQuitMicrotasks(SendPort observer, void Function() start) {
  final resume = ReceivePort();
  final deferred = <void Function()>[];
  var inQuitDispatch = false, released = false;
  int? shutdown;
  resume.listen((_) {
    resume.close();
    released = true;
    for (final schedule in deferred) {
      schedule();
    }
    deferred.clear();
  });
  observer.send(resume.sendPort);
  runZoned(
    start,
    zoneSpecification: ZoneSpecification(
      // Let Stop mark cancellation and synchronously send Close. Pause the
      // resulting logical settlement continuations while the mailbox stays live.
      scheduleMicrotask: (self, parent, zone, callback) {
        if (inQuitDispatch && !released) {
          deferred.add(() => parent.scheduleMicrotask(zone, callback));
        } else {
          parent.scheduleMicrotask(zone, callback);
        }
      },
      runUnary: <R, T>(self, parent, zone, callback, argument) {
        if (argument is RequestEnvelope &&
            (argument.request is StopRuntime ||
                argument.request is ShutdownRuntime)) {
          inQuitDispatch = true;
          try {
            final result = parent.runUnary(zone, callback, argument);
            if (shutdown == null && !released) {
              shutdown = argument.id;
              observer.send((shutdown: argument.id, deferred: deferred.length));
            }
            return result;
          } finally {
            inQuitDispatch = false;
          }
        }
        final result = parent.runUnary(zone, callback, argument);
        // Report delivery only after the actual worker ReceivePort callback ran.
        if (shutdown != null && !released && argument is BleBridgeData) {
          observer.send(argument);
        }
        return result;
      },
    ),
  );
}

Future<void> _exportFaultContinuation(
  _Fixture fixture,
  Map<String, Map<String, Object?>> expected,
  List<Map<String, Object?>> observed,
) async {
  final history = fixture.history
    ..operation = null
    ..size = expected.length;
  await history.apply();
  expect(
    history.page?.items.map((row) => row.runId.value),
    expected.keys.toList().reversed,
  );
  await fixture.export.start(history.selection!);
  expect(fixture.export.job?.published, isTrue);
  final published = File(fixture.platform.target).readAsStringSync();
  expect(published, fixture.platform.stagedJson);
  fixture.checkPrivate(published, extra: fixture.profileIds.values);
  final json = jsonDecode(published) as Map<String, dynamic>;
  checkExport(json, {
    for (final entry in expected.entries) entry.key: entry.value['operation'],
  }, successful: false);
  final rows = (json['runs'] as List).cast<Map<String, dynamic>>();
  final canceledResponder = rows.singleWhere(
    (row) => row['operation'] == 'respond',
  );
  expect(canceledResponder['runId'], observed[2]['runId']);
  expect(canceledResponder['result']['reason'], 'canceled');
  expect(canceledResponder['result']['responseAttempts'], 0);
  expect(canceledResponder['result']['lastSend']['attempted'], isFalse);
  expect(
    canceledResponder['result']['lastSend']['localWriteCompleted'],
    isNull,
  );
  final canceledPing = rows.singleWhere(
    (row) => row['runId'] == observed[0]['runId'],
  );
  expect(canceledPing['result']['roundTripSucceeded'], isFalse);
  expect(canceledPing['result']['applicationRttUs'], isNull);

  history
    ..operation = DiagnosticOperation.ping
    ..size = 1;
  await history.apply();
  await history.next();
  final cursor = history.page!.nextCursor!;
  await history.next();
  final bounded = history.selection!;
  final failedId = observed[1]['runId']! as String;
  expect(bounded.after, cursor);
  expect(bounded.filter?.operation, DiagnosticOperation.ping);
  expect(bounded.size, 1);
  expect(history.page?.items.single.runId.value, failedId);
  fixture.platform.target = '${fixture.directory.path}/bounded-summary.json';
  await fixture.export.start(bounded);
  expect(fixture.export.job?.published, isTrue);
  expect(fixture.export.job?.count, 1);
  expect(fixture.export.job?.more, isTrue);
  final filtered = File(fixture.platform.target).readAsStringSync();
  expect(filtered, fixture.platform.stagedJson);
  fixture.checkPrivate(filtered, extra: fixture.profileIds.values);
  final boundedJson = jsonDecode(filtered) as Map<String, dynamic>;
  checkExport(boundedJson, {failedId: 'ping'}, successful: false);
  final failed = (boundedJson['runs'] as List).single as Map<String, dynamic>;
  expect(failed['result']['failure']['session']['kind'], 'disconnected');
  fixture.receipts['lifecycleExport'] = {
    'boundedRun': failedId,
    'inputCursorRun': cursor.runId.value,
    'excludedResponder': canceledResponder['runId'],
    'nextRun': canceledPing['runId'],
    'boundedBytes': utf8.encode(filtered).length,
  };
}
