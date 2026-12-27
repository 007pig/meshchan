import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        CompanionTransportKind,
        ConnectionTarget,
        TcpTarget,
        UsbSerialTarget;

import '../tool/diagnostic_fixture.dart';
import '../tool/device_scenario.dart' show deviceState;

void main() {
  test('rejected duplicate cannot clear an earlier Start admission latch', () async {
    final observer = ReceivePort();
    final control = Completer<SendPort>();
    final firstSeen = Completer<void>();
    final observed = <StartRecordedDiagnostic>[];
    final subscription = observer.listen((message) {
      if (message is SendPort) control.complete(message);
      if (message is StartRecordedDiagnostic) {
        observed.add(message);
        if (!firstSeen.isCompleted) firstSeen.complete();
      }
    });
    final runtime = RuntimeController(
      resolveDirectory: () async => '/unused-admission-fixture',
      entry: _delayedAdmission(observer.sendPort),
    );
    addTearDown(() async {
      await runtime.shutdown();
      await subscription.cancel();
      observer.close();
    });
    await runtime.start();
    final tcp = TcpTarget(host: 'fixture.invalid', port: 5000);
    final first = runtime.startRecordedDiagnostic(tcp, diagnosticRequest());
    final duplicate = runtime.startRecordedDiagnostic(
      UsbSerialTarget(portPath: ' explicit fixture '),
      diagnosticRequest(),
    );
    // Rejections are observed by the controller even if a caller attaches later.
    await Future<void>.delayed(Duration.zero);
    final busy = isA<RuntimeFault>().having(
      (e) => e.host,
      'admission still pending',
      CoordinationFault.deviceBusy,
    );
    await expectLater(duplicate.accepted, throwsA(busy));
    expect(runtime.lastDeviceIntent?.operation, DiagnosticOperation.ping);
    expect(runtime.lastDeviceIntent?.id, duplicate.id);
    await expectLater(
      runtime.startDeviceCheck(tcp, const DeviceCheckOptions()).accepted,
      throwsA(busy),
    );
    final third = runtime.startRecordedDiagnostic(
      tcp,
      SendParameterRequest(payload: [42]),
    );
    final thirdObserved = expectLater(third.accepted, throwsA(busy));
    expect(runtime.pendingCount, 1);
    await thirdObserved;
    expect(runtime.deviceIntentCount, 4);
    expect(runtime.lastDeviceIntent?.id, third.id);
    expect(runtime.lastDeviceIntent?.operation, DiagnosticOperation.send);
    expect(runtime.lastDeviceIntent?.runtime, runtime.generation);
    await expectLater(
      runtime.cancelDeviceCheck((generation: runtime.generation - 1, id: 1)),
      throwsA(
        isA<RuntimeFault>().having(
          (e) => e.host,
          'scope',
          CoordinationFault.staleRequest,
        ),
      ),
    );
    // The bridge is still usable, although no occupied snapshot or ACK arrived.
    await runtime.request(const GetStatus());
    await firstSeen.future;
    expect(observed, hasLength(1));
    expect(observed.single.target, tcp);
    expect((observed.single.parameters as PingParameterRequest).content, [
      0,
      128,
      255,
    ]);
    (await control.future).send(true);
    await first.accepted;
    final ble = BleTarget(selectionId: 'test-selection');
    final noBridge = throwsA(
      isA<RuntimeFault>().having(
        (e) => e.host,
        'BLE runtime endpoint',
        CoordinationFault.bleSelectionUnavailable,
      ),
    );
    final invalidInput = throwsA(
      isA<RuntimeFault>().having(
        (e) => e.host,
        'invalid Start input',
        CoordinationFault.invalidState,
      ),
    );
    await expectLater(
      runtime.startRecordedDiagnostic(ble, diagnosticRequest()).accepted,
      noBridge,
    );
    await expectLater(
      runtime.startDeviceCheck(ble, const DeviceCheckOptions()).accepted,
      noBridge,
    );
    await expectLater(
      runtime.request(
        StartDeviceCheck(
          3,
          tcp,
          const DeviceCheckOptions(initializationSeconds: 0),
        ),
      ),
      invalidInput,
    );
    await expectLater(
      runtime.request(StartRecordedDiagnostic(4, tcp, SendParameterRequest())),
      invalidInput,
    );
    await expectLater(
      runtime
          .startRecordedDiagnostic(tcp, SendParameterRequest(payload: [99]))
          .accepted,
      invalidInput,
    );
    expect(runtime.lastDeviceIntent?.operation, DiagnosticOperation.send);
    await runtime.request(const GetStatus());
    expect(observed, hasLength(1));
    expect(runtime.pendingCount, 0);
    expect((await runtime.shutdown()).canExit, true);
  });
  for (final (target, snapshotBeforeFault) in [
    (UsbSerialTarget(portPath: ' explicit fixture '), true),
    (TcpTarget(host: 'fixture.invalid', port: 5000), false),
  ]) {
    test(
      'dispatched ${target.kind.name} Start keeps its matching result when ACK is unknown',
      () async {
        final observer = ReceivePort();
        final events = StreamIterator<Object?>(observer);
        final runtime = RuntimeController(
          resolveDirectory: () async => '/unused-admission-fixture',
          entry: _delayedAdmission(observer.sendPort),
        );
        addTearDown(() async {
          expect((await runtime.shutdown()).canExit, isTrue);
          await events.cancel();
          observer.close();
        });
        await runtime.start();
        expect(await events.moveNext(), isTrue);
        final control = events.current as SendPort;

        final rejected = runtime.startRecordedDiagnostic(
          target,
          diagnosticRequest(),
        );
        expect(await events.moveNext(), isTrue);
        expect((events.current as StartRecordedDiagnostic).id, rejected.id);
        const busy = RuntimeFault(host: CoordinationFault.deviceBusy);
        control.send(busy);
        await expectLater(
          rejected.accepted,
          throwsA(isA<RuntimeFault>().having((f) => f.host, 'host', busy.host)),
        );
        expect(runtime.snapshot.operation, isNull);

        final start = runtime.startRecordedDiagnostic(
          target,
          diagnosticRequest(),
        );
        expect(await events.moveNext(), isTrue);
        expect((events.current as StartRecordedDiagnostic).id, start.id);
        final matching = OperationSnapshot(
          generation: 1,
          attemptId: start.id,
          runId: 'wired-diagnostic-run',
          done: true,
        );
        Future<void> publishMatchingResult() async {
          control.send(matching);
          await deviceState(runtime, (s) => s.operation?.attemptId == start.id);
        }

        if (snapshotBeforeFault) await publishMatchingResult();
        // Host observation failures arrive independently of worker snapshots.
        await Future<void>.microtask(runtime.reportHostFailure);
        await expectLater(
          start.accepted,
          throwsA(
            isA<RuntimeFault>()
                .having((f) => f.host, 'host', CoordinationFault.requestUnknown)
                .having(
                  (f) => f.cleanupUnconfirmed,
                  'cleanup unconfirmed',
                  isTrue,
                ),
          ),
        );
        if (!snapshotBeforeFault) await publishMatchingResult();
        expect(
          runtime.snapshot.error?.host,
          CoordinationFault.observationFailed,
        );
        expect(runtime.snapshot.phase, RuntimePhase.fault);
        expect(runtime.snapshot.operation?.runId, matching.runId);
        expect(runtime.pendingCount, 0);
      },
    );
  }
  for (final hostFault in [false, true]) {
    test(hostFault ? 'a terminal host fault disables diagnostic Cancel' : 'an unfinished diagnostic can still be canceled after a worker observation fault', () async {
      final observer = ReceivePort();
      final events = StreamIterator<Object?>(observer);
      final runtime = RuntimeController(
        resolveDirectory: () async => '/unused-admission-fixture',
        entry: _delayedAdmission(observer.sendPort),
      );
      final device = DeviceModel(runtime);
      final diagnostics = DiagnosticsModel(runtime, device);
      addTearDown(() async {
        diagnostics.dispose();
        device.dispose();
        expect((await runtime.shutdown()).canExit, isTrue);
        await events.cancel();
        observer.close();
      });
      await runtime.start();
      expect(await events.moveNext(), isTrue);
      final control = events.current as SendPort;
      device.selectMode(DeviceConnectionMode.tcp);
      device.host.text = 'fixture.invalid';
      device.port.text = '5000';
      final start = diagnostics.startDiagnostic();
      expect(await events.moveNext(), isTrue);
      final attemptId = (events.current as StartRecordedDiagnostic).id;
      control.send(true);
      await start;
      control.send(
        OperationSnapshot(
          generation: 1,
          attemptId: attemptId,
          done: false,
          observationFailure: !hostFault,
        ),
      );
      await deviceState(runtime, (s) => s.operation?.attemptId == attemptId);
      if (hostFault) {
        await Future<void>.microtask(runtime.reportHostFailure);
      }
      expect(runtime.snapshot.phase, RuntimePhase.fault);
      expect(runtime.snapshot.error?.host, CoordinationFault.observationFailed);
      expect(diagnostics.canStart, isFalse);
      expect(diagnostics.canCancel, !hostFault);

      await diagnostics.cancelDiagnostic();
      if (hostFault) {
        expect(diagnostics.cancelRequested, isNull);
      } else {
        expect(
          await events.moveNext().timeout(const Duration(seconds: 5)),
          isTrue,
        );
        final cancel = events.current as CancelRecordedDiagnostic;
        expect(cancel.generation, runtime.snapshot.generation);
        expect(cancel.id, attemptId);
        expect(diagnostics.cancelFailure, isNull);
        expect(diagnostics.canCancel, isFalse);
      }
    });
  }
  for (final respond in [false, true]) {
    test(
      'R07 recorded factory failure preserves the form until explicit Start, respond=$respond',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'meshchan-new-start-',
        );
        final seed = await CoreStorage.open(dataDirectory: directory);
        final parameters = await seed.resolveParameters(
          diagnosticRequest(respond: respond),
        );
        final profile = await seed.profiles.save(
          ProfileContent(
            name: 'Manual recovery',
            parameters: parameters.parameters,
          ),
        );
        await seed.close();
        final observer = ReceivePort();
        final runtime = RuntimeController(
          resolveDirectory: () async => directory.path,
          entry: diagnosticFixtureEntry(
            observer.sendPort,
            failFirstFactory: true,
          ),
        );
        final device = DeviceModel(runtime);
        final model = DiagnosticsModel(runtime, device);
        addTearDown(() async {
          model.dispose();
          device.dispose();
          await runtime.shutdown();
          observer.close();
          directory.deleteSync(recursive: true);
        });
        await runtime.start();
        await device.refresh();
        device.select(device.ports.first.path);
        model.changeOperation(profile.parameters.operation);
        await model.select(profile.id.value);
        model.mode = ContentMode.text;
        model.content.text = '中文';
        const field = ParameterField.taskTimeoutSeconds;
        model.form.explicit.add(field);
        final timeout = model.form.inputs[field]!..text = '11';

        Future<OperationSnapshot> start() async {
          await model.startDiagnostic();
          final handle = model.handle!;
          await deviceState(
            runtime,
            (s) =>
                s.operation?.attemptId == handle.id &&
                s.operation!.done &&
                s.gate == DeviceGateState.free,
          );
          final result = model.matchingAttempt!;
          expect(
            result.logicalSave!.snapshot!.logicalEndedAt,
            result.observedAt,
          );
          expect(result.observedAt, isNotNull);
          expect(result.resourcesReleased, isTrue);
          return result;
        }

        final a = await start();
        expect(a.summary!.reason, isNot(LogicalReason.completed));
        expect(a.runId, isNotNull);
        expect(model.profileId, profile.id.value);
        expect(model.mode, ContentMode.text);
        expect(model.content.text, '中文');
        expect(model.form.explicit, contains(field));
        expect(timeout.text, '11');
        expect(model.canStart, isTrue);
        timeout.text = '12';
        model.content.text = '中文🙂';
        expect(runtime.deviceIntentCount, 1);
        final b = await start();
        expect(b.summary!.reason, LogicalReason.completed);
        expect(b.runId, isNot(a.runId));
        expect(runtime.deviceIntentCount, 2);
        expect(runtime.snapshot.deviceCheck, isNull);
        expect((await runtime.shutdown()).canExit, isTrue);
        final reader = await CoreStorage.open(dataDirectory: directory);
        try {
          final runs = (await reader.history.query()).items;
          expect(
            runs.map((r) => r.runId.value),
            unorderedEquals([a.runId, b.runId]),
          );
          for (final run in runs) {
            final first = run.runId.value == a.runId;
            expect(run.logicalEndedAt, (first ? a : b).observedAt);
            expect(
              run.configuration.budgets.taskTimeoutSeconds,
              first ? 11 : 12,
            );
            if (!respond) {
              expect(
                (run.configuration as PingConfiguration).contentByteLength,
                first ? 6 : 10,
              );
            }
          }
        } finally {
          await reader.close();
        }
      },
    );
  }
  test('UI sends exact Check, Ping and Responder worker targets', () async {
    const diagnosticPath = ' explicit\tfixture ';
    final dir = Directory.systemTemp.createTempSync(
      'meshchan-typed-recording-',
    );
    // Produce closed historical records through the public recorder, then let
    // the current App worker open the same directory sequentially.
    final historical = await CoreStorage.open(dataDirectory: dir);
    final historicalIds = <LocalId, String>{};
    for (final version in ['0.1.0-beta.1+5', '0.1.0-dev.3']) {
      final operation = historical.record(
        parameters: await historical.resolveParameters(diagnosticRequest()),
        appVersion: version,
        createTransport: DiagnosticFixtureTransport.new,
      );
      final result = await operation.done;
      expect(result.fullySuccessful, true);
      historicalIds[result.registration.snapshot!.runId] = version;
    }
    final profiles = <bool, ConnectionProfile>{};
    for (final respond in [false, true]) {
      profiles[respond] = await historical.profiles.save(
        ProfileContent(
          name: respond ? 'Fixture Responder' : 'Fixture Ping',
          portHint: 'different profile port',
          parameters: (await historical.resolveParameters(
            diagnosticRequest(respond: respond),
          )).parameters,
        ),
      );
    }
    await historical.close();
    final observer = ReceivePort();
    final runtime = RuntimeController(
      resolveDirectory: () async => dir.path,
      entry: diagnosticFixtureEntry(
        observer.sendPort,
        expectedPortPath: diagnosticPath,
      ),
    );
    final facts = <String>[];
    final observedTargets = <ConnectionTarget>[];
    final factoriesObserved = Completer<void>();
    final subscription = observer.listen((e) {
      if (e is DiagnosticFact) facts.add(e.name);
      if (e is ConnectionTarget) {
        observedTargets.add(e);
        if (observedTargets.length == 4) factoriesObserved.complete();
      }
    });
    final device = DeviceModel(runtime);
    final diagnostics = DiagnosticsModel(runtime, device);
    addTearDown(() async {
      diagnostics.dispose();
      device.dispose();
      await runtime.shutdown();
      await subscription.cancel();
      observer.close();
      dir.deleteSync(recursive: true);
    });

    await runtime.start();
    await device.refresh();
    expect(device.selected, isNull);
    for (final respond in [false, true]) {
      final profile = profiles[respond]!;
      diagnostics.changeOperation(profile.parameters.operation);
      await diagnostics.select(profile.id.value);
      expect(diagnostics.inherited?.portHint, 'different profile port');
      if (!respond) {
        expect(diagnostics.canStart, false);
        diagnostics.mode = ContentMode.hex;
        diagnostics.content.text = '0080ff';
      }
      device.select(diagnosticPath);
      await deviceState(runtime, (_) => diagnostics.canStart);
      final starting = diagnostics.startDiagnostic();
      final handle = diagnostics.handle!;
      device.select(diagnosticFixtureCheckPath);
      expect(device.selected, diagnosticPath);
      await starting;
      expect(diagnostics.actionFailure, isNull);
      await deviceState(
        runtime,
        (s) =>
            s.operation?.attemptId == handle.id &&
            s.operation!.done &&
            s.gate == DeviceGateState.free,
      );
      expect(
        diagnostics.attemptTarget,
        UsbSerialTarget(portPath: diagnosticPath),
      );
      final op = runtime.snapshot.operation!;
      expect(op.runId, isNotNull);
      expect(op.resourcesReleased, true);
      expect(op.registration!.state, RecordingSaveState.committed);
      expect(op.logicalSave!.state, RecordingSaveState.committed);
      expect(op.cleanupSave!.state, RecordingSaveState.committed);
      expect(op.cleanupSave!.finalCleanup, true);
      expect(op.summary, respond ? isA<RespondSummary>() : isA<PingSummary>());
      if (respond) {
        final result = op.summary as RespondSummary;
        expect(result.reason, LogicalReason.completed);
        expect(result.responseAttempts, 0);
        expect(result.localResponsesConfirmed, 0);
        expect(result.listenStopReason, ListenStopReason.durationElapsed);
        expect(result.lastSend!.attempted, false);
        expect(result.lastSend!.deviceAcceptanceConfirmed, false);
      } else {
        final result = op.summary as PingSummary;
        expect(result.roundTripSucceeded, true);
        expect(result.applicationRttUs, isNotNull);
      }
      await runtime.cancelRecordedDiagnostic(handle); // Settled idempotence.
      device.select(diagnosticFixtureCheckPath);
      await deviceState(runtime, (_) => device.canCheck);
      final checking = device.check();
      final checkId = device.handle!.id;
      device.select(diagnosticPath);
      expect(device.selected, diagnosticFixtureCheckPath);
      await checking;
      expect(device.actionFailure, isNull);
      await deviceState(
        runtime,
        (s) =>
            s.deviceCheck?.id == checkId &&
            s.deviceCheck!.released &&
            s.gate == DeviceGateState.free,
      );
      final checkTarget = UsbSerialTarget(portPath: diagnosticFixtureCheckPath);
      expect(runtime.snapshot.deviceCheck!.target, checkTarget);
      expect(runtime.snapshot.lastDeviceInfo!.target, checkTarget);
    }
    await factoriesObserved.future;
    expect(observedTargets, everyElement(isA<UsbSerialTarget>()));
    expect(
      observedTargets.map((target) => target.kind),
      everyElement(CompanionTransportKind.usbSerial),
    );
    expect(observedTargets.cast<UsbSerialTarget>().map((t) => t.portPath), [
      diagnosticPath,
      diagnosticFixtureCheckPath,
      diagnosticPath,
      diagnosticFixtureCheckPath,
    ]);
    expect(facts.where((s) => s == 'factory').length, 2);
    expect((await runtime.shutdown()).canExit, true);
    final storage = await CoreStorage.open(dataDirectory: dir);
    final runs = (await storage.history.query()).items;
    expect(runs.length, 4);
    expect(runs.map((r) => r.operation).toSet(), {
      DiagnosticOperation.ping,
      DiagnosticOperation.respond,
    });
    expect(
      runs
          .where((r) => !historicalIds.containsKey(r.runId))
          .every((r) => r.appVersion == '0.1.0-rc.1+10'),
      true,
    );
    for (final entry in historicalIds.entries) {
      expect((await storage.history.read(entry.key)).appVersion, entry.value);
    }
    await storage.close();
    final reopened = await CoreStorage.open(dataDirectory: dir);
    for (final entry in historicalIds.entries) {
      expect((await reopened.history.read(entry.key)).appVersion, entry.value);
    }
    await reopened.close();
  });
}

/// Deliberately withholds both the occupied snapshot and Start ACK, without
/// storage or hardware. Only test code can choose this worker entry.
void Function(WorkerBootstrap) _delayedAdmission(SendPort observer) => (b) {
  final commands = ReceivePort();
  final held = <RequestEnvelope>[];
  OperationSnapshot? observed;
  var sequence = 1;
  void releaseStarts({RuntimeFault? rejection}) {
    for (final message in held) {
      final start = message.request as StartRecordedDiagnostic;
      if (rejection == null && observed?.attemptId != start.id) {
        // This fixture accepts the request without acquiring a transport.
        observed = OperationSnapshot(generation: start.id, attemptId: start.id);
      }
      b.events.send(
        RequestReply(
          b.generation,
          message.id,
          value: rejection == null ? const Accepted() : null,
          error: rejection,
        ),
      );
    }
    held.clear();
  }

  observer.send(commands.sendPort);
  b.events.send(WorkerHello(b.generation, commands.sendPort));
  b.events.send(
    SnapshotEvent(
      b.generation,
      RuntimeSnapshot(
        generation: b.generation,
        sequence: sequence,
        phase: RuntimePhase.ready,
      ),
    ),
  );
  commands.listen((message) {
    if (message is ReleaseAcknowledged) {
      commands.close();
    } else if (message == true) {
      releaseStarts();
    } else if (message is RuntimeFault) {
      releaseStarts(rejection: message);
    } else if (message is OperationSnapshot) {
      observed = message;
      b.events.send(
        SnapshotEvent(
          b.generation,
          RuntimeSnapshot(
            generation: b.generation,
            sequence: ++sequence,
            phase: message.observationFailure
                ? RuntimePhase.fault
                : RuntimePhase.ready,
            error: message.observationFailure
                ? const RuntimeFault(
                    host: CoordinationFault.observationFailed,
                    cleanupUnconfirmed: true,
                  )
                : null,
            operation: message,
          ),
        ),
      );
    } else if (message is RequestEnvelope) {
      if (message.request case final StartRecordedDiagnostic start) {
        held.add(message);
        observer.send(start);
      } else if (message.request is ShutdownRuntime) {
        releaseStarts();
        final attempt = observed;
        b.events.send(
          ReleaseReport(
            b.generation,
            message.id,
            RuntimeSnapshot(
              generation: b.generation,
              sequence: ++sequence,
              phase: RuntimePhase.closed,
              // This fixture never acquires storage or a transport. Correlate
              // that fact with the attempt previously sent to the controller.
              operation: attempt == null
                  ? null
                  : OperationSnapshot(
                      generation: attempt.generation,
                      attemptId: attempt.attemptId,
                      runId: attempt.runId,
                      done: true,
                      noResourcesAcquired: true,
                    ),
            ),
            true,
          ),
        );
      } else {
        if (message.request is CancelRecordedDiagnostic) {
          observer.send(message.request);
        }
        b.events.send(
          RequestReply(b.generation, message.id, value: const Accepted()),
        );
      }
    }
  });
};
