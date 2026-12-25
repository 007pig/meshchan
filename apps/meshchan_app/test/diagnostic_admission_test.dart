import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../../packages/meshchan_core/test/history/support.dart'
    show Fixture, HistoryControl;
import '../tool/ble_recorded_storage.dart' show seedRecordedPresets;
import '../tool/device_fixture.dart';
import '../tool/device_scenario.dart' show deviceState;
import '../tool/diagnostic_fixture.dart';
import 'recording_adapter_test.dart' show ControlledRecording, finishedResult;
import 'support/connection_barrier.dart';

final class ControlledStorage implements CoreStorage {
  ControlledStorage(this.inner, [this.operation]);
  final CoreStorage inner;
  @override
  ConnectionRepository get connections => inner.connections;
  final ControlledRecording? operation;
  Future<void> Function()? beforeResolve;
  void Function()? beforeRecord, afterRecord, beforeFactory;
  RecordingSubscription? subscription;
  int resolves = 0, records = 0;
  @override
  StorageState get state => inner.state;
  @override
  DiagnosticHistory get history => inner.history;
  @override
  DraftRepository get drafts => inner.drafts;
  @override
  ProfileRepository get profiles => inner.profiles;
  @override
  SettingsRepository get settings => inner.settings;
  @override
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest r,
  ) async {
    resolves++;
    await beforeResolve?.call();
    return inner.resolveParameters(r);
  }

  @override
  RecordedOperation record({
    void Function()? beforeRegistration,
    RecordingEvidence? evidence,
    required EffectiveParameters parameters,
    required String appVersion,
    required CompanionTransport Function() createTransport,
    List<RecordingSubscription> subscriptions = const [],
  }) {
    records++;
    beforeRecord?.call();
    final result =
        operation ??
        inner.record(
          beforeRegistration: beforeRegistration,
          evidence: evidence,
          parameters: parameters,
          appVersion: appVersion,
          createTransport: () {
            beforeFactory?.call();
            return createTransport();
          },
          subscriptions: [...subscriptions, ?subscription],
        );
    afterRecord?.call();
    return result;
  }

  @override
  Future<void> close() => inner.close();
}

final class _AdmissionDispatcher {
  _AdmissionDispatcher(
    ControlledStorage storage,
    String path, {
    required List<SerialPortDescription> Function() enumeratePorts,
    required DeviceFixtureTransport Function(ConnectionTarget)
    createCheckTransport,
    required DeviceFixtureTransport Function(ConnectionTarget)
    createDiagnosticTransport,
  }) {
    worker = WorkerDispatcher(
      WorkerBootstrap(1, path, _port.sendPort),
      wiredEvidence: _peers.evidence,
      send: (event) {
        if (event is SnapshotEvent) _snapshots.add(event.snapshot);
        if (event is RequestReply) {
          _reply = event;
          _pending.remove(event.id)?.complete(event);
        }
        if (event is ReleaseReport) _release.complete(event);
      },
      finish: () {},
      openStorage: (_) async => storage,
      enumeratePorts: enumeratePorts,
      createCheckTransport: (target) =>
          _peers.track(target, createCheckTransport(target)),
      createDiagnosticTransport: (target) =>
          _peers.track(target, createDiagnosticTransport(target)),
    );
    addTearDown(() async {
      await _snapshots.close();
      _port.close();
    });
  }

  final _peers = ScriptedPeerOwner();
  final _port = ReceivePort();
  final _snapshots = StreamController<RuntimeSnapshot>.broadcast();
  final _release = Completer<ReleaseReport>();
  late final WorkerDispatcher worker;
  RequestReply? _reply;
  final _pending = <int, Completer<RequestReply>>{};
  int _lastId = 0;

  Future<RequestReply> connection(ConnectionRequest request) {
    final id = ++_lastId;
    final reply = _pending[id] = Completer<RequestReply>();
    worker.receive(RequestEnvelope(1, id, request));
    return reply.future.timeout(const Duration(seconds: 10));
  }

  RequestReply send(RuntimeRequest request, {int generation = 1, int? id}) {
    _peers.observe();
    _reply = null;
    worker.receive(RequestEnvelope(generation, id ?? ++_lastId, request));
    return _reply!;
  }

  Future<RuntimeSnapshot> when(bool Function(RuntimeSnapshot) predicate) async {
    final current = worker.snapshot;
    return predicate(current)
        ? current
        : _snapshots.stream
              .firstWhere(predicate)
              .timeout(const Duration(seconds: 10));
  }

  Future<void> start() async {
    worker.start();
    await when((snapshot) => snapshot.phase == RuntimePhase.ready);
  }

  Future<void> shutdown() async {
    worker.receive(RequestEnvelope(1, ++_lastId, const ShutdownRuntime()));
    expect(
      (await _release.future.timeout(const Duration(seconds: 10)))
          .resourcesReleased,
      isTrue,
    );
  }
}

// Hold the durable commit's return to Core, before factory admission.
class _RegistrationBarrier extends HistoryControl {
  Future<void> Function()? hold;
  @override
  Future<void> commitTransaction(inner) async {
    await super.commitTransaction(inner);
    final barrier = hold;
    hold = null;
    await barrier?.call();
  }
}

void Function(WorkerBootstrap) _registrationEntry(SendPort observer) => (boot) {
  final commands = ReceivePort();
  final control = _RegistrationBarrier();
  final resume = Completer<void>();
  late ControlledStorage store;
  final worker = WorkerDispatcher(
    boot,
    send: boot.events.send,
    finish: commands.close,
    openStorage: (dir) async {
      store = ControlledStorage(
        await Fixture(dataDirectory: dir).open(control: control),
      );
      store.beforeRecord = () {
        control.hold = () {
          observer.send('committed');
          return resume.future;
        };
      };
      return store;
    },
    createDiagnosticTransport: (_) => throw StateError('Unexpected factory'),
  );
  commands.listen((message) {
    if (message == 'resume') {
      if (!resume.isCompleted) resume.complete();
    } else if (message == 'counts') {
      final attempt = worker.attempts.latest!;
      observer.send((
        requests: worker.attempts.requests,
        children: worker.attempts.children,
        records: store.records,
        factories: attempt.factoryCalls,
        opens: attempt.link.opens,
        submissions: attempt.link.submissions,
        datagrams: attempt.link.datagrams,
      ));
      observer.send(
        attempt.recording!.saves
            .where((s) => s.state == SaveOutcome.committed)
            .map((s) => s.phase)
            .toList(),
      );
    } else {
      worker.receive(message);
    }
  });
  observer.send(commands.sendPort);
  boot.events.send(WorkerHello(boot.generation, commands.sendPort));
  worker.start();
};

void main() {
  for (final operation in [
    DiagnosticOperation.ping,
    DiagnosticOperation.respond,
  ]) {
    test(
      'R07c switch after durable ${operation.name} registration skips the factory',
      () async {
        final fixture = Fixture();
        addTearDown(fixture.close);
        final presets = await seedRecordedPresets(fixture.directory);
        final observer = ReceivePort();
        final events = StreamIterator(observer);
        final runtime = RuntimeController(
          resolveDirectory: () async => fixture.directory.path,
          entry: _registrationEntry(observer.sendPort),
        );
        final device = DeviceModel(runtime);
        final diagnostics = DiagnosticsModel(runtime, device);
        SendPort? commands;
        late String run;
        try {
          await runtime.start();
          expect(await events.moveNext(), isTrue);
          commands = events.current as SendPort;
          device.selectMode(DeviceConnectionMode.tcp);
          device.host.text = 'owned.invalid';
          device.port.text = '1234';
          diagnostics.changeOperation(operation);
          if (operation == DiagnosticOperation.ping) {
            diagnostics.mode = ContentMode.hex;
            diagnostics.content.text = '01';
          }
          await diagnostics.select(presets[operation]);
          await diagnostics.startDiagnostic();
          final original = diagnostics.frozenRequest;
          expect(await events.moveNext(), isTrue);
          expect(events.current, 'committed');
          device.stopAndSwitch(
            device.switchIdentity!,
            manual: DeviceConnectionMode.usb,
          );
          await deviceState(
            runtime,
            (s) => s.operation?.cancelRequested == true,
          );
          expect(runtime.switchReleased, isFalse);
          expect(device.mode, DeviceConnectionMode.tcp);
          commands.send('resume');
          await deviceState(runtime, (_) => runtime.switchReleased);
          await runtime.request(const GetStatus());
          expect(device.mode, DeviceConnectionMode.usb);
          expect(diagnostics.frozenRequest, same(original));
          final result = diagnostics.matchingAttempt!;
          expect(result.logical, LogicalReason.canceled);
          expect(result.resourcesReleased, isTrue);
          run = result.runId!;
          commands.send('counts');
          expect(await events.moveNext(), isTrue);
          expect(events.current, (
            requests: 1,
            children: 1,
            records: 1,
            factories: 0,
            opens: 0,
            submissions: 0,
            datagrams: 0,
          ));
          expect(await events.moveNext(), isTrue);
          expect(events.current, [
            RecordingPhase.registration,
            RecordingPhase.logical,
            RecordingPhase.cleanup,
            RecordingPhase.cleanup,
          ]);
        } finally {
          commands?.send('resume');
          diagnostics.dispose();
          device.dispose();
          expect((await runtime.shutdown()).canExit, isTrue);
          await events.cancel();
          observer.close();
        }
        final reader = await fixture.open();
        expect(await fixture.ids(reader), [LocalId(run)]);
        expect((await reader.history.read(LocalId(run))).operation, operation);
      },
    );
  }
  for (final delete in [false, true]) {
    test(
      'Worker fences saved starts during and after ${delete ? "delete" : "edit"}',
      () async {
        final fixture = Fixture();
        addTearDown(fixture.close);
        final inner = await fixture.open();
        final entered = Completer<void>();
        final resume = Completer<void>();
        final storage = ControlledStorage(
          BarrierStorage(
            inner,
            beforeMutation: () {
              entered.complete();
              return resume.future;
            },
          ),
        );
        var factories = 0;
        final dispatcher = _AdmissionDispatcher(
          storage,
          fixture.directory.path,
          enumeratePorts: () => [],
          createCheckTransport: (_) {
            factories++;
            return DeviceFixtureTransport();
          },
          createDiagnosticTransport: (_) {
            factories++;
            return DiagnosticFixtureTransport();
          },
        );
        await dispatcher.start();
        addTearDown(dispatcher.shutdown);
        final target = TcpTarget(host: 'relay.example', port: 5000);
        final content = TcpConnectionContent(
          name: 'Relay',
          host: target.host,
          port: target.port,
        );
        final saved =
            (await dispatcher.connection(WriteConnection(content))).value
                as ConnectionValue;
        final row = saved.record!;
        final confirmed = await dispatcher.connection(
          ConfirmConnection(row, saved.revision, target),
        );
        expect(confirmed.value, isA<LastUsedValue>());
        final source = (
          generation: confirmed.generation,
          id: row.id,
          request: confirmed.id,
        );
        const options = DeviceCheckOptions();
        expect(
          dispatcher
              .send(StartDeviceCheck(1, target, options, source: source))
              .value,
          isA<Accepted>(),
        );
        await dispatcher.when(
          (s) =>
              s.deviceCheck?.settled == true && s.gate == DeviceGateState.free,
        );
        expect(factories, 1);

        // Each send allocates a fresh envelope ID, even while the write awaits
        // storage. Only the saved choice is stale, never the envelope.
        final gate = dispatcher.worker.gate;
        final generation = gate.generation;
        void rejectsSavedStarts() {
          for (final request in [
            StartDeviceCheck(2, target, options, source: source),
            StartRecordedDiagnostic(
              1,
              target,
              diagnosticRequest(),
              source: source,
            ),
          ]) {
            expect(
              dispatcher.send(request).error?.host,
              CoordinationFault.staleRequest,
            );
          }
          expect(gate.generation, generation);
          expect((factories, storage.resolves, storage.records), (1, 0, 0));
        }

        final change = dispatcher.connection(
          delete
              ? DeleteConnection(row.id)
              : WriteConnection(content, id: row.id),
        );
        try {
          await entered.future.timeout(const Duration(seconds: 10));
          rejectsSavedStarts();
        } finally {
          resume.complete();
        }
        expect((await change).value, isA<ConnectionValue>());
        rejectsSavedStarts();
        expect(await fixture.count(inner), 0);

        // The same endpoint and unadmitted command IDs remain valid manually.
        expect(
          dispatcher.send(StartDeviceCheck(2, target, options)).value,
          isA<Accepted>(),
        );
        await dispatcher.when(
          (s) =>
              s.deviceCheck?.settled == true && s.gate == DeviceGateState.free,
        );
        expect(
          dispatcher
              .send(StartRecordedDiagnostic(1, target, diagnosticRequest()))
              .value,
          isA<Accepted>(),
        );
        await dispatcher.when(
          (s) => s.operation?.done == true && s.gate == DeviceGateState.free,
        );
        expect((factories, storage.records), (3, 1));
        expect(await fixture.count(inner), 1);
      },
    );
  }

  test('raw requests reject unsupported targets before taking a lease', () async {
    final fixture = Fixture();
    addTearDown(fixture.close);
    final inner = await fixture.open();
    final storage = ControlledStorage(inner);
    var enumerations = 0, checks = 0, diagnostics = 0;
    final dispatcher = _AdmissionDispatcher(
      storage,
      fixture.directory.path,
      enumeratePorts: () {
        enumerations++;
        return [];
      },
      createCheckTransport: (_) {
        checks++;
        return DeviceFixtureTransport();
      },
      createDiagnosticTransport: (_) {
        diagnostics++;
        return DiagnosticFixtureTransport();
      },
    );
    final gate = dispatcher.worker.gate;
    await dispatcher.start();
    const options = DeviceCheckOptions();
    final usb = UsbSerialTarget(portPath: ' serial\tpath ');
    final tcp = TcpTarget(host: 'relay.example', port: 5000);
    final ble = BleTarget(selectionId: 'test-selection');
    final parameters = diagnosticRequest();
    final check = StartDeviceCheck(1, tcp, options);
    final diagnostic = StartRecordedDiagnostic(1, tcp, parameters);

    void rejects(RuntimeRequest request, CoordinationFault fault) {
      expect(dispatcher.send(request).error?.host, fault);
    }

    rejects(StartDeviceCheck(1, ble, options), CoordinationFault.invalidState);
    rejects(
      StartDeviceCheck(1, tcp, const DeviceCheckOptions(requestSeconds: 0)),
      CoordinationFault.invalidState,
    );
    final rejected = dispatcher.send(
      StartRecordedDiagnostic(1, ble, parameters),
    );
    expect(rejected.error?.host, CoordinationFault.invalidState);
    final intent = dispatcher.worker.attempts.lastRequest!;
    expect(
      (intent.runtime, intent.id, intent.operation),
      (1, 1, DiagnosticOperation.ping),
    );
    expect(
      dispatcher.send(diagnostic, id: rejected.id).error?.host,
      CoordinationFault.staleRequest,
    );
    rejects(
      StartRecordedDiagnostic(1, tcp, const ListenParameterRequest()),
      CoordinationFault.invalidState,
    );
    final paused = dispatcher.send(const PauseAdmission());
    expect(
      dispatcher.send(check, generation: 2, id: 999).error?.host,
      CoordinationFault.staleRequest,
    );
    expect(
      dispatcher.send(diagnostic, id: paused.id).error?.host,
      CoordinationFault.staleRequest,
    );
    rejects(StartDeviceCheck(1, tcp, options), CoordinationFault.stopped);
    rejects(StartDeviceCheck(1, ble, options), CoordinationFault.stopped);
    rejects(
      StartRecordedDiagnostic(1, ble, parameters),
      CoordinationFault.invalidState,
    );
    rejects(diagnostic, CoordinationFault.stopped);
    expect(dispatcher.send(const ResumeAdmission()).value, isA<Accepted>());
    expect(
      (enumerations, checks, diagnostics, storage.resolves, storage.records),
      (0, 0, 0, 0, 0),
    );
    expect(gate.state, DeviceGateState.free);
    expect(gate.generation, 0);
    expect(dispatcher.worker.snapshot.operation, isNull);
    expect(dispatcher.worker.snapshot.deviceCheck, isNull);
    expect(await fixture.count(inner), 0);

    // Reuse unadmitted command IDs with fresh envelope IDs. An invalid request
    // still wins over the busy gate while admission is open.
    expect(dispatcher.send(check).value, isA<Accepted>());
    rejects(StartDeviceCheck(2, ble, options), CoordinationFault.invalidState);
    rejects(StartDeviceCheck(2, usb, options), CoordinationFault.deviceBusy);
    rejects(
      StartRecordedDiagnostic(1, ble, parameters),
      CoordinationFault.invalidState,
    );
    rejects(diagnostic, CoordinationFault.deviceBusy);
    expect(gate.generation, 1);
    expect(
      dispatcher.send(const CancelDeviceCheck(1, 1)).value,
      isA<Accepted>(),
    );
    await dispatcher.when(
      (s) => s.deviceCheck!.settled && s.gate == DeviceGateState.free,
    );
    expect(dispatcher.send(diagnostic).value, isA<Accepted>());
    expect(gate.generation, 2);
    expect(
      dispatcher.send(const CancelRecordedDiagnostic(1, 1)).value,
      isA<Accepted>(),
    );
    await dispatcher.when(
      (s) => s.operation!.done && s.gate == DeviceGateState.free,
    );
    expect(
      (enumerations, checks, diagnostics, storage.resolves, storage.records),
      (0, 0, 0, 0, 0),
    );
    expect(await fixture.count(inner), 0);
    await dispatcher.shutdown();
  });

  for (final tcpCheck in [true, false]) {
    test(
      'USB and TCP share admission and release (TCP Check: $tcpCheck)',
      () async {
        final fixture = Fixture();
        addTearDown(fixture.close);
        final storage = ControlledStorage(await fixture.open());
        final checkClose = Completer<void>();
        final diagnosticClose = Completer<void>();
        final checkTransport = DeviceFixtureTransport(closeBarrier: checkClose);
        final diagnosticTransport = DiagnosticFixtureTransport(
          closeBarrier: diagnosticClose,
        );
        final usb = UsbSerialTarget(portPath: ' exact\tfixture ');
        final tcp = TcpTarget(host: 'Relay.Example.', port: 5000);
        final checkTarget = tcpCheck ? tcp : usb;
        final diagnosticTarget = tcpCheck ? usb : tcp;
        final checkTargets = <ConnectionTarget>[];
        final diagnosticTargets = <ConnectionTarget>[];
        var enumerations = 0;
        final dispatcher = _AdmissionDispatcher(
          storage,
          fixture.directory.path,
          enumeratePorts: () {
            enumerations++;
            return [];
          },
          createCheckTransport: (target) {
            checkTargets.add(target);
            return checkTransport;
          },
          createDiagnosticTransport: (target) {
            diagnosticTargets.add(target);
            return diagnosticTransport;
          },
        );
        const options = DeviceCheckOptions(requestSeconds: 7);
        final diagnostic = StartRecordedDiagnostic(
          1,
          diagnosticTarget,
          diagnosticRequest(),
        );

        try {
          await dispatcher.start();
          expect(
            dispatcher.send(StartDeviceCheck(1, checkTarget, options)).value,
            isA<Accepted>(),
          );
          final checking = await dispatcher.when(
            (s) =>
                s.deviceCheck?.info != null &&
                s.deviceCheck!.sessionCleanup == DeviceCleanup.pending,
          );
          final attempts = dispatcher.worker.attempts;
          final a = attempts.latest!;
          final observed = a.observedAt;
          expect(observed, isNotNull);
          expect(
            a.link.resources[LinkResource.transport],
            ReleaseState.releasing,
          );
          expect(checking.deviceCheck!.info!.target, checkTarget);
          expect(checking.deviceCheck!.options, same(options));
          expect(checking.gate, DeviceGateState.occupied);
          expect(
            dispatcher.send(diagnostic).error?.host,
            CoordinationFault.deviceBusy,
          );
          expect(
            dispatcher.send(const RefreshDevicePorts(1)).error?.host,
            CoordinationFault.deviceBusy,
          );
          expect((enumerations, storage.resolves, storage.records), (0, 0, 0));
          expect(diagnosticTargets, isEmpty);
          expect(
            dispatcher.send(const CancelDeviceCheck(1, 1)).value,
            isA<Accepted>(),
          );
          expect(dispatcher.worker.snapshot.deviceCheck!.cancelApplied, isTrue);
          expect(dispatcher.worker.snapshot.gate, DeviceGateState.occupied);
          expect(attempts.children, 1);
          expect(a.link.resources[LinkResource.lease], ReleaseState.acquired);
          checkClose.complete();
          final checked = await dispatcher.when(
            (s) => s.gate == DeviceGateState.free,
          );
          expect(checked.deviceCheck!.released, isTrue);
          expect(checked.lastDeviceInfo!.target, checkTarget);
          expect(checkTargets, [checkTarget]);
          expect(checkTransport.closes, 1);

          final before = (
            attempts.children,
            storage.records,
            a.link.submissions,
          );
          expect(before, (1, 0, 2));
          expect(a.link.resources[LinkResource.lease], ReleaseState.released);
          expect(dispatcher.send(diagnostic).value, isA<Accepted>());
          final b = attempts.latest!;
          expect(b.key.id, a.key.id);
          expect(b.key.kind, isNot(a.key.kind));
          expect(b.lease, isNot(a.lease));
          await diagnosticTransport.closing.future.timeout(
            const Duration(seconds: 10),
          );
          expect(dispatcher.worker.snapshot.gate, DeviceGateState.occupied);
          expect(
            dispatcher
                .send(StartDeviceCheck(2, checkTarget, options))
                .error
                ?.host,
            CoordinationFault.deviceBusy,
          );
          expect(
            dispatcher.send(const RefreshDevicePorts(2)).error?.host,
            CoordinationFault.deviceBusy,
          );
          expect(
            dispatcher.send(const CancelDeviceCheck(1, 1)).value,
            isA<Accepted>(),
          );
          expect(
            dispatcher.worker.snapshot.operation!.cancelRequested,
            isFalse,
          );
          expect(dispatcher.worker.snapshot.gate, DeviceGateState.occupied);
          expect((enumerations, storage.resolves, storage.records), (0, 1, 1));
          final run = b.recording!.runId;
          expect(run, isNotNull);
          dispatcher.worker.gate.settle(
            a.lease,
            released: true,
            lateEvidence: true,
          );
          dispatcher.worker.gate.settle(a.lease, released: false);
          expect(dispatcher.worker.gate.state, DeviceGateState.occupied);
          expect(b.link.resources[LinkResource.lease], ReleaseState.acquired);
          expect(attempts.retained, [a, b]);
          expect(a.observedAt, observed);
          expect(a.link.submissions, before.$3);
          expect(a.link.unverifiedMatches, {0x16: 1, 1: 1});
          expect(a.link.unresolvedCount, 2);
          expect(a.outstanding, isTrue);
          diagnosticClose.complete();
          final recorded = await dispatcher.when(
            (s) => s.gate == DeviceGateState.free,
          );
          expect(recorded.operation!.fullySuccessful, isTrue);
          expect(recorded.operation!.runId, run!.value);
          expect(
            (attempts.children - before.$1, storage.records - before.$2),
            (1, 1),
          );
          expect(b.link.datagrams, 1);
          expect(b.link.submissions, diagnosticTransport.sent.length);
          expect(b.link.resources[LinkResource.lease], ReleaseState.released);
          expect(a.link.submissions, before.$3);
          expect(recorded.lastDeviceInfo!.target, checkTarget);
          expect(diagnosticTargets, [diagnosticTarget]);
          expect(diagnosticTransport.closes, 1);
        } finally {
          if (!checkClose.isCompleted) checkClose.complete();
          if (!diagnosticClose.isCompleted) diagnosticClose.complete();
          await dispatcher.shutdown();
        }
      },
    );
  }

  test('each run retains its resolved parameters across profile edits and deletion', () async {
    final fixture = Fixture();
    addTearDown(fixture.close);
    final inner = await fixture.open();
    final storage = ControlledStorage(inner);
    final dispatcher = _AdmissionDispatcher(
      storage,
      fixture.directory.path,
      enumeratePorts: () => [],
      createCheckTransport: (_) => throw StateError('Unexpected Check'),
      createDiagnosticTransport: (_) => DiagnosticFixtureTransport(),
    );
    await dispatcher.start();
    final target = TcpTarget(host: 'owned.invalid', port: 4321);
    final initial =
        (await inner.resolveParameters(diagnosticRequest())).parameters
            as PingProfileParameters;
    final profile = await inner.profiles.save(
      ProfileContent(name: 'Test', parameters: initial),
    );
    final request = PingParameterRequest(
      profileId: profile.id,
      content: [1, 2],
    );
    late final PingSummary firstSummary;
    for (final id in [1, 2]) {
      if (id == 2) {
        final updated = await inner.resolveParameters(
          PingParameterRequest(
            profileId: profile.id,
            content: [1, 2],
            overrides: const PingOverrides(
              responseTimeoutSeconds: 4,
              sendChannelIndex: 6,
            ),
          ),
        );
        await inner.profiles.save(
          ProfileContent(name: 'Edited', parameters: updated.parameters),
          id: profile.id,
        );
      }
      expect(
        dispatcher.send(StartRecordedDiagnostic(id, target, request)).value,
        isA<Accepted>(),
      );
      await dispatcher.when(
        (s) =>
            s.operation?.attemptId == id &&
            s.operation!.done &&
            s.gate == DeviceGateState.free,
      );
      if (id == 1) {
        final captured =
            dispatcher.worker.attempts.latest!.request
                as StartRecordedDiagnostic;
        final metadata = captured.parameters as PingParameterRequest;
        expect(metadata.content, isNull);
        expect(metadata.profileId, profile.id);
        expect(request.content, [1, 2]);
        firstSummary =
            dispatcher.worker.attempts.latest!.operation!.summary!
                as PingSummary;
      }
    }
    await inner.profiles.delete(profile.id);
    final attempts = dispatcher.worker.attempts.retained;
    expect(attempts.first.terminalOperation!.summary, same(firstSummary));
    expect(attempts.first.recording!.logicalSummary, same(firstSummary));
    expect(attempts.first.link.commands, isEmpty);
    expect(
      attempts.first.link.unresolvedCount,
      attempts.first.link.submissions,
    );
    expect(attempts.first.link.datagrams, 1);
    expect(attempts.first.outstanding, isTrue);
    expect(
      attempts.map((a) {
        final p = a.resolvedParameters! as PingProfileParameters;
        return (
          p.sendChannelIndex,
          p.responseTimeoutSeconds,
          p.route.routeDescriptor,
        );
      }),
      [(3, 2, 255), (6, 4, 255)],
    );
    expect(
      attempts.first.recording!.runId,
      isNot(attempts.last.recording!.runId),
    );
    await dispatcher.shutdown();
  });

  test('each recorded factory starts after registration commits', () async {
    final fixture = Fixture();
    addTearDown(fixture.close);
    final control = HistoryControl();
    final inner = await fixture.open(control: control);
    var registrationCommitted = false;
    final storage = ControlledStorage(inner)
      ..beforeRecord = () {
        registrationCommitted = false;
        control.afterCommit = () => registrationCommitted = true;
      };
    final transports = <DiagnosticFixtureTransport>[];
    final entries = <(ConnectionTarget, bool, int)>[];
    final dispatcher = _AdmissionDispatcher(
      storage,
      fixture.directory.path,
      enumeratePorts: () => throw StateError('Unexpected enumeration'),
      createCheckTransport: (_) => throw StateError('Unexpected Check'),
      createDiagnosticTransport: (target) {
        final transport = DiagnosticFixtureTransport();
        transports.add(transport);
        entries.add((target, registrationCommitted, transport.opens));
        return transport;
      },
    );
    await dispatcher.start();
    const path = ' exact\tfixture ';
    for (final respond in [false, true]) {
      await inner.history.waitForMaintenance();
      final id = respond ? 2 : 1;
      final target = respond
          ? UsbSerialTarget(portPath: path)
          : TcpTarget(host: 'Relay.Example.', port: 5000);
      final request = StartRecordedDiagnostic(
        id,
        target,
        diagnosticRequest(respond: respond),
      );
      expect(dispatcher.send(request).value, isA<Accepted>());
      expect(entries, hasLength(id - 1));
      if (respond) {
        expect(
          dispatcher.send(const CancelRecordedDiagnostic(1, 1)).error?.host,
          CoordinationFault.staleRequest,
        );
      }
      final snapshot = await dispatcher.when(
        (s) =>
            s.operation?.attemptId == id &&
            s.operation!.done &&
            s.gate == DeviceGateState.free,
      );
      expect(
        snapshot.operation!.registration!.state,
        RecordingSaveState.committed,
      );
      expect(snapshot.operation!.fullySuccessful, isTrue);
      expect(entries, hasLength(id));
      expect(entries.last, (target, true, 0));
      expect(transports.last.opens, 1);
      expect(transports.last.closes, 1);
    }
    expect(transports[0], isNot(same(transports[1])));
    expect(storage.resolves, 2);
    expect(storage.records, 2);
    await dispatcher.shutdown();
    final reopened = await fixture.open();
    final rows = (await reopened.history.query()).items;
    expect(
      rows.map((r) => r.operation),
      unorderedEquals([DiagnosticOperation.ping, DiagnosticOperation.respond]),
    );
  });

  for (final mode in [
    'resolve failure',
    'cancel during resolve',
    'registration failure',
    'cancel after durable registration',
    'cancel during commit',
    'cancel before record returns',
  ]) {
    test(
      '$mode does not execute transport or subscription factories',
      () async {
        final fixture = Fixture();
        addTearDown(fixture.close);
        final control = HistoryControl();
        final storage = ControlledStorage(await fixture.open(control: control));
        var factories = 0, subscriptions = 0;
        storage.subscription = RecordingSubscription(
          stage: HostCleanupStage.signalSubscription,
          subscribe: (_) {
            subscriptions++;
            return const Stream<Object?>.empty().listen((_) {});
          },
        );
        final dispatcher = _AdmissionDispatcher(
          storage,
          fixture.directory.path,
          enumeratePorts: () => throw StateError('Unexpected enumeration'),
          createCheckTransport: (_) => throw StateError('Unexpected Check'),
          createDiagnosticTransport: (_) {
            factories++;
            return DiagnosticFixtureTransport();
          },
        );
        void cancel() {
          expect(
            dispatcher.send(const CancelRecordedDiagnostic(1, 1)).value,
            isA<Accepted>(),
          );
          expect(dispatcher.worker.gate.state, DeviceGateState.occupied);
        }

        final entered = Completer<void>(), resume = Completer<void>();
        Future<void> hold() async {
          entered.complete();
          await resume.future;
        }

        switch (mode) {
          case 'resolve failure':
            storage.beforeResolve = () async =>
                throw StateError('private resolve');
          case 'cancel during resolve':
            storage.beforeResolve = hold;
          case 'registration failure':
            storage.beforeRecord = () {
              control.beforeCommit = () async =>
                  throw StateError('private commit');
            };
          case 'cancel after durable registration':
            storage.beforeRecord = () => control.afterCommit = cancel;
          case 'cancel during commit':
            storage.beforeRecord = () => control.beforeCommit = hold;
          case 'cancel before record returns':
            storage.afterRecord = cancel;
        }
        await dispatcher.start();
        expect(
          dispatcher
              .send(
                StartRecordedDiagnostic(
                  1,
                  TcpTarget(host: 'Relay.Example.', port: 5000),
                  diagnosticRequest(),
                ),
              )
              .value,
          isA<Accepted>(),
        );
        if (mode == 'cancel during resolve' || mode == 'cancel during commit') {
          await entered.future;
          cancel();
          expect((factories, subscriptions), (0, 0));
          resume.complete();
        }
        final registration = await dispatcher.when(
          (s) => s.operation?.registration != null || s.operation?.done == true,
        );
        final settled = await dispatcher.when(
          (s) => s.operation!.done && s.gate == DeviceGateState.free,
        );
        final operation = settled.operation!;
        expect((factories, subscriptions), (0, 0));
        expect(storage.resolves, 1);
        switch (mode) {
          case 'resolve failure':
          case 'cancel during resolve':
            expect(storage.records, 0);
            expect(operation.registration, isNull);
            expect(operation.logical, isNull);
          case 'registration failure':
            expect(storage.records, 1);
            expect(operation.registration!.state, RecordingSaveState.failed);
            expect(operation.logical, isNull);
            expect(
              operation.logicalSave!.state,
              RecordingSaveState.notAttempted,
            );
            expect(
              operation.cleanupSave!.state,
              RecordingSaveState.notAttempted,
            );
          case 'cancel before record returns':
            // The public call ran, but the transaction has not inserted a row.
            expect(storage.records, 1);
            expect(
              operation.registration!.state,
              RecordingSaveState.notAttempted,
            );
            expect(operation.logical, isNull);
            expect(operation.resourcesReleased, isTrue);
          case 'cancel after durable registration':
          case 'cancel during commit':
            expect(storage.records, 1);
            expect(operation.registration!.state, RecordingSaveState.committed);
            expect(operation.logical, LogicalReason.canceled);
            expect(operation.resourcesReleased, isTrue);
        }
        final attempts = dispatcher.worker.attempts;
        expect((attempts.requests, attempts.children), (1, 1));
        final child = attempts.retained.single;
        if (mode == 'registration failure' ||
            mode == 'cancel before record returns') {
          final first = registration.operation!.observedAt;
          expect(first?.isUtc, isTrue);
          expect(operation.observedAt, first);
          expect(child.observedAt, first);
          expect(child.recording!.observedAt, isNull);
        }
        expect(child.key.runtime, 1);
        expect(child.key.id, operation.attemptId);
        expect(child.lease, operation.generation);
        expect(
          (child.link.opens, child.link.deliveries, child.link.submissions),
          (0, 0, 0),
        );
        expect(child.link.resources[LinkResource.session], ReleaseState.unused);
        expect(child.link.resources[LinkResource.lease], ReleaseState.released);
        final recording = child.recording!;
        await dispatcher.shutdown();
        if (mode == 'cancel before record returns') {
          expect(recording.saves, isEmpty);
          expect(recording.runId, isNull);
          expect(await fixture.ids(await fixture.open()), isEmpty);
        }
        if (mode == 'cancel after durable registration') {
          expect(child.factoryCalls, 0);
          expect(recording.logicalReason, LogicalReason.canceled);
          expect(recording.runId!.value, operation.runId);
          expect(recording.saves.map((s) => (s.phase, s.finalCleanup)), [
            (RecordingPhase.registration, false),
            (RecordingPhase.logical, false),
            (RecordingPhase.cleanup, false),
            (RecordingPhase.cleanup, true),
          ]);
          expect(
            recording.saves.every((s) => s.state == SaveOutcome.committed),
            isTrue,
          );
          final reader = await fixture.open();
          expect(await fixture.ids(reader), [recording.runId]);
          expect((factories, subscriptions, storage.records), (0, 0, 1));
        }
      },
    );
  }

  for (final mode in [
    'initial',
    'unconfirmed',
    'pending',
    'scopeFailure',
    'saveFailure',
    'cleanupUnconfirmed',
    'observerFailure',
  ]) {
    test('tracked preparation/cleanup offline capability: $mode', () async {
      final dir = Directory.systemTemp.createTempSync(
        'meshchan-diagnostic-admission-',
      );
      final op = ControlledRecording();
      final inner = await CoreStorage.open(dataDirectory: dir);
      final storage = ControlledStorage(inner, op);
      final port = ReceivePort();
      final events = <WorkerEvent>[];
      final dispatcher = WorkerDispatcher(
        WorkerBootstrap(1, dir.path, port.sendPort),
        send: events.add,
        finish: () {},
        openStorage: (_) async => storage,
      );
      Future<void> until(bool Function() predicate) async {
        while (!predicate()) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      dispatcher.start();
      await until(() => dispatcher.snapshot.phase == RuntimePhase.ready);
      var id = 0;
      void send(RuntimeRequest request) =>
          dispatcher.receive(RequestEnvelope(1, ++id, request));
      send(
        StartRecordedDiagnostic(
          7,
          UsbSerialTarget(portPath: ' explicit fixture '),
          diagnosticRequest(),
        ),
      );
      expect(events.whereType<RequestReply>().last.value, isA<Accepted>());
      expect(dispatcher.snapshot.operation!.attemptId, 7);
      expect(dispatcher.snapshot.operation!.runId, null);
      expect(dispatcher.snapshot.operation!.logical, null);
      send(
        StartRecordedDiagnostic(
          8,
          UsbSerialTarget(portPath: 'other'),
          diagnosticRequest(),
        ),
      );
      expect(events.whereType<RequestReply>().last.error, isNotNull);
      await until(() => storage.records == 1);
      if (mode != 'initial') {
        op.cleanups.add(
          CleanupSummary(
            core: CleanupScopeSummary(
              state: mode == 'unconfirmed'
                  ? CleanupState.unconfirmed
                  : CleanupState.pending,
            ),
            hostSubscriptions: CleanupScopeSummary(
              state: CleanupState.pending,
              failures: mode == 'scopeFailure'
                  ? const [
                      FailureSummary(
                        domain: FailureDomain.host,
                        kind: FailureKind.cleanup,
                      ),
                    ]
                  : const [],
            ),
            aggregate: CleanupState.pending,
          ),
        );
      }
      if (mode == 'saveFailure' || mode == 'cleanupUnconfirmed') {
        op.logicalSaveValue.complete(
          RecordingSave(
            RecordingPhase.logical,
            RecordingSaveState.failed,
            error: CoreException(
              CoreErrorCode.storageWriteFailed,
              cleanupUnconfirmed: mode == 'cleanupUnconfirmed',
            ),
          ),
        );
      }
      if (mode == 'observerFailure') {
        op.cleanups.addError(StateError('PRIVATE sentinel port route content'));
      }
      await Future<void>.delayed(Duration.zero);
      const decision = DraftDecision(1, 3, target: EditorTarget.settings);
      send(const BeginDraftDecision(decision));
      final healthy = ![
        'scopeFailure',
        'cleanupUnconfirmed',
        'observerFailure',
      ].contains(mode);
      expect(events.whereType<RequestReply>().last.error == null, healthy);
      if (healthy) {
        send(
          WriteSettings(
            AppSettings(diagnosticHistoryLimit: 1234),
            decision: decision,
          ),
        );
        final saveId = id;
        await until(
          () => events.whereType<RequestReply>().any((e) => e.id == saveId),
        );
        expect(events.whereType<RequestReply>().last.error, null);
        send(WriteSettings(AppSettings(), decision: decision));
        expect(events.whereType<RequestReply>().last.error, isNotNull);
        send(const EndDraftDecision(decision));
        expect(events.whereType<RequestReply>().last.error, null);
      }
      // Scoped cancel ACK never waits for the still-pending fake logical signal.
      if (mode == 'observerFailure') {
        expect(dispatcher.snapshot.phase, RuntimePhase.fault);
        expect(dispatcher.snapshot.operation!.done, isFalse);
      }
      send(const CancelRecordedDiagnostic(1, 7));
      expect(events.whereType<RequestReply>().last.value, isA<Accepted>());
      expect(op.cancels, 1);
      op.result.complete(
        finishedResult(
          cleanup: healthy ? CleanupState.succeeded : CleanupState.failed,
        ),
      );
      await until(
        () =>
            dispatcher.snapshot.operation!.done &&
            dispatcher.snapshot.gate != DeviceGateState.occupied,
      );
      expect(
        dispatcher.snapshot.gate,
        healthy ? DeviceGateState.free : DeviceGateState.quarantined,
      );
      send(const ShutdownRuntime());
      await until(() => events.whereType<ReleaseReport>().isNotEmpty);
      expect(events.whereType<ReleaseReport>().last.resourcesReleased, healthy);
      // Explicit test reclamation of a fake ambiguous handle, never a product
      // release assertion. Product shutdown retained its owner above.
      if (!healthy) await inner.close();
      await op.streamsClose();
      port.close();
      dir.deleteSync(recursive: true);
    });
  }
}
