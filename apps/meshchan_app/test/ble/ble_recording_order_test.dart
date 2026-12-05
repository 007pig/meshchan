import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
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
    show Fixture, HistoryControl;
import '../../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../../tool/device_scenario.dart' show deviceState;
import '../../tool/diagnostic_fixture.dart' show diagnosticRequest;
import '../diagnostic_admission_test.dart' show ControlledStorage;

void main() {
  for (final qualified in [true, false]) {
    test(
      'BLE registration and connection ordering with qualified evidence=$qualified',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'ble-recording-order-',
        );
        final observer = ReceivePort();
        final inspected = StreamIterator<Object?>(observer);
        final backend = CompanionFixtureBackend(directory)..holdConnect = true;
        final runtime = RuntimeController(
          resolveDirectory: () async => directory.path,
          bleDiscovery: BleDiscoveryOwner(backend),
          entry: _orderingWorker(observer.sendPort, qualified: qualified),
        );
        SendPort? commands;
        Future<Object?> next() async {
          expect(await inspected.moveNext(), isTrue);
          return inspected.current;
        }

        try {
          await runtime.start();
          commands = await next() as SendPort;
          await runtime.startBleScan();
          await backend.scanning.future;
          runtime.stopBleScan();
          await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
          final selection = runtime.selectBle(
            runtime.bleSnapshot!.candidates.single.id,
          )!;
          final nativeCallsAfterScan = backend.nativeCalls;
          final start = runtime.startRecordedDiagnostic(
            selection,
            diagnosticRequest(),
          );
          if (qualified) {
            await start.accepted;
            expect(await next(), _Checkpoint.registrationPending);
            expect(_runStates(directory), isEmpty);
            expect(backend.nativeCalls, nativeCallsAfterScan);
            commands.send(_Permission.commitRegistration);

            final committed = await next() as _Receipt;
            final factory = await next() as _Receipt;
            final openScope = await next() as BleBridgeScope;
            expect(committed.checkpoint, _Checkpoint.registrationCommitted);
            expect(factory.checkpoint, _Checkpoint.factory);
            final runId = committed.rows.keys.single;
            expect(committed.rows, {runId: 'prepared'});
            expect(factory.rows, committed.rows);
            expect(openScope.start, start.id);
            expect(openScope.kind, BleBridgeStartKind.diagnostic);
            expect(openScope.runtime, start.generation);
            // The relay is holding Open at the production broker's input
            // boundary. Neither createConnection nor connect can have run.
            expect(backend.attempts, isEmpty);
            expect(backend.nativeCalls, nativeCallsAfterScan);
            commands.send(_Permission.deliverOpen);

            final connection = await backend.awaitAttempt(1);
            await connection.connecting.future;
            expect(connection.registeredRunsAtCreate, 1);
            expect(_runStates(directory), {runId: 'prepared'});
            expect(connection.writeCount, 0);

            await runtime.cancelRecordedDiagnostic(start);
            await deviceState(
              runtime,
              (s) =>
                  s.operation?.done == true && s.gate == DeviceGateState.free,
            );
            final completed = runtime.snapshot.operation!;
            expect(completed.attemptId, start.id);
            expect(completed.runId, runId);
            expect(completed.logical, LogicalReason.canceled);
            expect(completed.resourcesReleased, isTrue);
            expect(completed.cleanupSave?.state, RecordingSaveState.committed);
            expect(completed.cleanupSave?.finalCleanup, isTrue);
            expect(connection.retired, isTrue);
          } else {
            await expectLater(
              start.accepted,
              throwsA(
                isA<RuntimeFault>().having(
                  (fault) => fault.host,
                  'admission reason',
                  CoordinationFault.commandPathUnverified,
                ),
              ),
            );
            expect(_runStates(directory), isEmpty);
            expect(runtime.snapshot.operation, isNull);
            expect(backend.attempts, isEmpty);
            expect(backend.nativeCalls, nativeCallsAfterScan);
          }
          final stopped = await runtime.shutdown();
          expect(stopped.canExit, isTrue);
          expect(stopped.workerExited, isTrue);
          expect(stopped.resourcesReleased, isTrue);
          // In the default-policy case, no registration, factory, or Open
          // receipt is allowed ahead of this worker barrier.
          expect(await next(), _Checkpoint.finished);
          expect(backend.eventsObserved, isFalse);
        } finally {
          commands?.send(_Permission.commitRegistration);
          commands?.send(_Permission.deliverOpen);
          await runtime.shutdown();
          await inspected.cancel();
          observer.close();
          await backend.dispose();
          await directory.delete(recursive: true);
        }
      },
    );
  }
}

enum _Checkpoint {
  registrationPending,
  registrationCommitted,
  factory,
  finished,
}

enum _Permission { commitRegistration, deliverOpen }

final class _Receipt {
  const _Receipt(this.checkpoint, this.rows);
  final _Checkpoint checkpoint;
  final Map<String, String> rows;
}

Map<String, String> _runStates(Directory directory) {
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

void Function(WorkerBootstrap) _orderingWorker(
  SendPort observer, {
  required bool qualified,
}) => (bootstrap) {
  final commands = ReceivePort(), ordered = ReceivePort();
  final registration = Completer<void>(), open = Completer<void>();
  final root = bootstrap.bleBridge!;
  final directory = Directory(bootstrap.directory);
  ordered
      .asyncMap((message) async {
        if (message is BleBridgeOpen) {
          observer.send(message.grant.scope);
          await open.future;
        }
        root.ordered.send(message);
      })
      .listen((_) {});
  final dispatcher = WorkerDispatcher(
    WorkerBootstrap(
      bootstrap.generation,
      bootstrap.directory,
      bootstrap.events,
      bleBridge: BleBridgeEndpoint(
        runtime: root.runtime,
        ordered: ordered.sendPort,
        control: root.control,
      ),
    ),
    send: bootstrap.events.send,
    finish: () {
      ordered.close();
      commands.close();
      observer.send(_Checkpoint.finished);
    },
    bleEvidence: qualified ? const _QualifiedEvidence() : null,
    openStorage: (_) async {
      final control = HistoryControl();
      final fixture = Fixture(dataDirectory: directory);
      final inner = await fixture.open(control: control);
      await inner.history.waitForMaintenance();
      void receipt(_Checkpoint checkpoint) {
        // A separate read-only connection can see only the committed row.
        observer.send(_Receipt(checkpoint, _runStates(directory)));
      }

      return ControlledStorage(inner)
        ..beforeRecord = () {
          control.beforeCommit = () async {
            observer.send(_Checkpoint.registrationPending);
            await registration.future;
          };
          control.afterCommit = () =>
              receipt(_Checkpoint.registrationCommitted);
        }
        ..beforeFactory = () => receipt(_Checkpoint.factory);
    },
  );
  commands.listen((message) {
    switch (message) {
      case _Permission.commitRegistration:
        if (!registration.isCompleted) registration.complete();
      case _Permission.deliverOpen:
        if (!open.isCompleted) open.complete();
      default:
        dispatcher.receive(message);
    }
  });
  observer.send(commands.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
};

final class _QualifiedEvidence implements BlePathEvidenceProvider {
  const _QualifiedEvidence();

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    if (request.target is! BleTarget) return null;
    return BlePathQuiescence(
      runtime: request.runtime,
      target: request.target,
      path: request.path,
      observedAt: request.now,
      validUntil: request.now + const Duration(seconds: 30),
    );
  }
}
