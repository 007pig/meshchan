import 'dart:isolate';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/history/model.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/codec.dart'
    show encodeCleanupSummary, encodeLogicalSummary;
import 'package:meshcore_link/meshcore_link.dart' show TcpTarget;
import 'package:sqlite3/sqlite3.dart';

import '../../../packages/meshchan_core/test/history/support.dart'
    show Fixture, fixtureId, sample;
import '../tool/diagnostic_fixture.dart' show diagnosticRequest;
import 'support/draft_runtime.dart';

// No directory or transport is acquired in this old isolate. Supply the run
// identity only in the final report, after the three save receipts were lost.
void _unobservedWrites(WorkerBootstrap boot) {
  final port = ReceivePort(), g = boot.generation;
  port.listen((event) {
    if (event is ReleaseAcknowledged) port.close();
    if (event is! RequestEnvelope) return;
    if (event.request is ShutdownRuntime) {
      boot.events.send(
        ReleaseReport(
          g,
          event.id,
          RuntimeSnapshot(
            generation: g,
            sequence: 2,
            phase: RuntimePhase.closed,
            owner: OwnerFact.released,
            storage: StorageState.closed,
            operation: OperationSnapshot(
              generation: 1,
              attemptId: 7,
              runId: fixtureId(2).value,
              done: true,
              observerCleanupComplete: true,
              coreDoneObserved: true,
              coreCleanup: CleanupState.succeeded,
              hostCleanup: CleanupState.succeeded,
              aggregate: CleanupState.succeeded,
            ),
          ),
          true,
        ),
      );
    } else if (event.request is DeleteHistory) {
      boot.events.send(
        RequestReply(
          g,
          event.id,
          error: const RuntimeFault(host: CoordinationFault.observationFailed),
        ),
      );
    } else {
      boot.events.send(RequestReply(g, event.id, value: const Accepted()));
    }
  });
  boot.events.send(WorkerHello(g, port.sendPort));
  boot.events.send(
    SnapshotEvent(
      g,
      RuntimeSnapshot(
        generation: g,
        sequence: 1,
        phase: RuntimePhase.ready,
        owner: OwnerFact.held,
        maintenance: const MaintenanceSnapshot(
          HistoryMaintenanceState.failed,
          CoreErrorCode.storageReadFailed,
          1,
        ),
      ),
    ),
  );
}

void main() {
  test('exclusive Worker reopen archives interrupted rows once and reviews each missing receipt by run ID', () async {
    final fixture = Fixture();
    addTearDown(fixture.close);
    final owner = await fixture.open();
    final before = [
      sample(
        1,
        state: DiagnosticRecordState.prepared,
        cleanup: CleanupSummary(),
      ),
      sample(
        2,
        operation: DiagnosticOperation.ping,
        cleanup: CleanupSummary(
          core: CleanupScopeSummary(
            state: CleanupState.failed,
            failures: [
              const FailureSummary(
                domain: FailureDomain.cleanup,
                kind: FailureKind.cleanup,
              ),
            ],
          ),
          hostSubscriptions: CleanupScopeSummary(state: CleanupState.pending),
          aggregate: CleanupState.pending,
        ),
      ),
      sample(3),
      sample(4, state: DiagnosticRecordState.recoveredArchived),
    ];
    await fixture.seed(owner, before);
    expect(await fixture.count(owner), 4);
    await owner.close();

    // Inspect the closed database before startup recovery can modify it.
    void inspectClosed(List<DiagnosticRun> expected) {
      final db = sqlite3.open(
        '${fixture.directory.path}/meshchan.sqlite',
        mode: OpenMode.readOnly,
      );
      try {
        expect(db.select('PRAGMA user_version').single.values.single, 2);
        final stored = db.select('SELECT * FROM stored_runs');
        expect(stored, hasLength(expected.length));
        for (final run in expected) {
          final row = stored.singleWhere((r) => r['run_id'] == run.runId.value);
          expect(row['record_state'], run.recordState.code);
          expect(row['prepared_at_us'], run.preparedAt.microsecondsSinceEpoch);
          expect(
            row['logical_ended_at_us'],
            run.logicalEndedAt?.microsecondsSinceEpoch,
          );
          expect(
            row['result_json'],
            run.result == null ? null : encodeLogicalSummary(run.result!),
          );
          expect(row['cleanup_json'], encodeCleanupSummary(run.cleanup));
          expect(
            row['recovered_at_us'],
            run.recoveredAt?.microsecondsSinceEpoch,
          );
          expect(row['recovery_reason'], run.recoveryReason?.code);
        }
      } finally {
        db.close();
      }
    }

    inspectClosed(before);

    final source = RuntimeController(
      resolveDirectory: () async => fixture.directory.path,
      entry: _unobservedWrites,
    );
    final old = HistoryModel(source);
    addTearDown(old.dispose);
    addTearDown(source.shutdown);
    await source.start();
    await source.request(
      StartRecordedDiagnostic(
        7,
        TcpTarget(host: 'owned.invalid', port: 434),
        diagnosticRequest(),
      ),
    );
    await source.historyRequest(const StartMaintenance(7));
    await expectLater(
      source.historyRequest(DeleteHistory(fixtureId(5).value)),
      throwsA(isA<RuntimeFault>()),
    );
    source.reportHostFailure();
    expect((await source.shutdown()).canExit, isTrue);
    expect(source.retirement.canReplace, isTrue);
    expect(source.retirement.pendingWrites, hasLength(5));
    old.selectedId = fixtureId(2).value;
    old.from.text = '2026-';
    old.selection = HistorySelection(
      size: 1,
      after: HistoryCursor(
        preparedAt: before.first.preparedAt,
        runId: before.first.runId,
      ),
    );
    old.size = 1;

    Future<HistoryModel> reopen(HistoryModel previous) async {
      final runtime = RuntimeController(
        resolveDirectory: () async => fixture.directory.path,
        inheritedCommands:
            (previous.runtime as RuntimeController).retirement.commands,
      );
      addTearDown(runtime.shutdown);
      await runtime.start();
      expect(runtime.snapshot.owner, OwnerFact.held);
      expect(runtime.commandHandoff.restricted, isTrue);
      final model = HistoryModel(runtime);
      addTearDown(model.dispose);
      await model.recoverFrom(previous);
      expect(model.maintenance, isNotNull);
      expect(model.priorWarnings[source.generation]?.failureCount, 1);
      expect(model.reviews.length, 5);
      expect(
        model.reviews.keys.every((key) => key.generation == source.generation),
        isTrue,
      );
      final reviews = {
        for (final entry in model.reviews.entries)
          entry.key.write.kind: entry.value,
      };
      expect(reviews[WriteKind.registration], contains('recoveredArchived'));
      expect(reviews[WriteKind.logicalSave], contains('canceled'));
      expect(reviews[WriteKind.cleanupSave], contains('unconfirmedAfterExit'));
      expect(reviews[WriteKind.maintenance], contains('unknown'));
      expect(reviews[WriteKind.history], contains('Missing'));
      expect(model.from.text, '2026-');
      expect(model.unapplied, isTrue);
      expect(model.canPrevious, isFalse);
      expect(model.selection!.after, isNull);
      expect(model.page!.items.single.runId, fixtureId(4));
      expect(model.detail!.runId, fixtureId(2));
      await model.reset();
      expect(model.page!.items, hasLength(4));
      return model;
    }

    final first = await reopen(old);
    final rows = first.page!.items.reversed.toList();
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i], original = before[i];
      expect(row.runId, original.runId);
      expect(row.preparedAt, original.preparedAt);
      expect(row.logicalEndedAt, original.logicalEndedAt);
      expect(row.result?.reason, original.result?.reason);
      expect(row.result?.stage, original.result?.stage);
    }
    expect(rows[0].recordState, DiagnosticRecordState.recoveredArchived);
    expect(rows[0].recoveryReason, RecoveryReason.interrupted);
    expect(rows[0].cleanup.core.state, CleanupState.unconfirmedAfterExit);
    expect(
      rows[0].cleanup.hostSubscriptions.state,
      CleanupState.unconfirmedAfterExit,
    );
    expect(rows[1].recordState, DiagnosticRecordState.recoveredArchived);
    expect(rows[1].recoveryReason, RecoveryReason.cleanupUnconfirmed);
    expect(rows[1].cleanup.core.state, CleanupState.failed);
    expect(rows[1].cleanup.core.failureCount, 1);
    expect(
      rows[1].cleanup.hostSubscriptions.state,
      CleanupState.unconfirmedAfterExit,
    );
    expect(rows[2].recordState, DiagnosticRecordState.settled);
    expect(rows[2].recoveredAt, isNull);
    expect(rows[3].recoveredAt, before[3].recoveredAt);
    for (final row in rows.take(2)) {
      expect(row.recoveredAt, isNotNull);
    }
    first.size = 1;
    await first.apply();
    await first.next();
    first.from.text = '2026-';
    (first.runtime as RuntimeController).reportHostFailure();
    expect((await first.runtime.shutdown()).canExit, isTrue);
    inspectClosed(rows);
    final second = await reopen(first);
    final after = second.page!.items.reversed.toList();
    for (var i = 0; i < rows.length; i++) {
      expect(after[i].runId, rows[i].runId);
      expect(after[i].recoveredAt, rows[i].recoveredAt);
      expect(after[i].recoveryReason, rows[i].recoveryReason);
      expect(after[i].cleanup.aggregate, rows[i].cleanup.aggregate);
    }
    expect((await second.runtime.shutdown()).canExit, isTrue);
    inspectClosed(rows);
  });

  test('diagnostic input preserves raw overrides and selection without transferring an invocation', () {
    DiagnosticsModel create() {
      final runtime = DraftRuntime();
      final device = DeviceModel(runtime);
      final model = DiagnosticsModel(runtime, device);
      addTearDown(runtime.states.close);
      addTearDown(device.dispose);
      addTearDown(model.dispose);
      return model;
    }

    final old = create(), next = create();
    old.changeOperation(DiagnosticOperation.respond);
    old.mode = ContentMode.hex;
    old.content.value = const TextEditingValue(
      text: '测试  \n',
      selection: TextSelection.collapsed(offset: 1),
    );
    const key = ParameterField.maxResponses;
    old.form.explicit.add(key);
    old.form.inputs[key]!.text = '0x';
    old.starting = true;
    old.cancelRequested = 1;
    next.captureFrom(old);
    expect(next.form.operation, DiagnosticOperation.respond);
    expect(next.mode, ContentMode.hex);
    expect(next.content.value, old.content.value);
    expect(next.form.explicit, contains(key));
    expect(next.form.inputs[key]!.text, '0x');
    expect(next.starting, isFalse);
    expect(next.handle, isNull);
    expect(next.cancelRequested, isNull);
    expect(next.canStart, isFalse);
  });
}
