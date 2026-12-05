import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/ble_bridge_process.dart';
import '../../tool/device_scenario.dart' show deviceState;

void main() {
  test(
    'default worker refuses a selected BLE Check without creating a Session',
    () async {
      final f = await _Fixture.open(productionAdmission: true);
      final diagnostics = DiagnosticsModel(f.runtime, f.model);
      addTearDown(diagnostics.dispose);
      expect(f.model.canCheck, isTrue);
      expect(f.model.selectedTarget, isNull);
      for (final operation in [
        DiagnosticOperation.ping,
        DiagnosticOperation.respond,
      ]) {
        diagnostics.changeOperation(operation);
        expect(diagnostics.canStart, isFalse);
        await diagnostics.startDiagnostic();
        expect(diagnostics.handle, isNull);
      }

      await f.model.check();
      expect(
        f.model.checkRequestFailure?.host,
        CoordinationFault.commandPathUnverified,
      );
      expect(f.model.checkRequestResolvedAt, isNotNull);
      expect(f.model.checkAttempt, isNull);
      expect(f.runtime.snapshot.deviceCheck, isNull);
      expect(f.runtime.snapshot.lastDeviceInfo, isNull);
      expect(f.runtime.snapshot.operation, isNull);
      expect(f.backend.attempts, isEmpty);
      expect(f.model.canCheck, isTrue);
    },
  );

  test('an old scan row and token cannot open the next generation', () async {
    final f = await _Fixture.open();
    final oldTarget = f.model.bleTarget!;
    final oldRow = f.model.bleSnapshot!.candidates.single.id;
    final newRow = f.runtime.bleChanges!.firstWhere(
      (s) => s.candidates.isNotEmpty && s.candidates.single.id != oldRow,
    );
    await f.model.scanBle();
    await newRow;
    f.model.stopBleScan();
    await f.state((s) => s.gate == DeviceGateState.free);
    expect(f.model.selectBle(oldRow), isNull);
    expect(f.model.canCheck, isFalse);
    await f.model.check();
    expect(f.model.handle, isNull);
    await expectLater(
      f.runtime
          .startDeviceCheck(oldTarget, const DeviceCheckOptions())
          .accepted,
      throwsA(
        isA<RuntimeFault>().having(
          (fault) => fault.host,
          'admission fault',
          CoordinationFault.bleSelectionUnavailable,
        ),
      ),
    );
    expect(f.runtime.snapshot.deviceCheck, isNull);
    expect(f.backend.attempts, isEmpty);
  });

  test('both protocol replies precede Check success, followed by independent release and a canceled retry', () async {
    final f = await _Fixture.open();
    final selected = f.model.bleTarget;
    f.backend
      ..holdSubscription = true
      ..holdResponses = true
      ..holdDisconnect = true;
    await f.model.check();
    final first = f.model.handle!.id;
    final connection = await f.backend.awaitAttempt(1);
    await connection.subscribing.future;
    expect(connection.writeCount, 0);
    expect(f.model.checkAttempt?.info, isNull);
    connection.confirmSubscription();
    await connection.query.future;
    expect(f.model.snapshot.lastDeviceInfo, isNull);
    connection.replyToQuery();
    await connection.appStart.future;
    expect(f.model.snapshot.lastDeviceInfo, isNull);
    connection.replyToAppStart();
    await connection.canceled.future;

    await f.state((s) => s.deviceCheck?.info != null);
    final info = f.model.snapshot.lastDeviceInfo!;
    final observedAt = info.observedAt;
    expect(info.target, selected);
    expect(info.nodeName, 'PROTOCOL_ONLY_FIXTURE');
    expect(f.model.checkAttempt?.resultObservedAt, observedAt);
    expect(f.model.checkAttempt?.sessionCleanup, DeviceCleanup.pending);
    expect(f.model.checkAttempt?.gateReleased, isFalse);
    expect(f.model.canCheck, isFalse);
    expect(f.model.canScanBle, isFalse);
    await f.model.check();
    expect(f.model.handle!.id, first);
    expect(connection.writeCount, 2);
    expect(connection.registeredRunsAtCreate, 0);

    connection.proveRelease();
    await f.released(first);
    expect(connection.retired, isTrue);
    expect(f.model.checkAttempt?.observerCleanup, DeviceCleanup.succeeded);
    expect(f.model.bleTarget, selected);

    f.backend.holdSubscription = false;
    final secondStart = f.model.check();
    final second = f.model.handle!.id;
    expect(second, isNot(first));
    expect(f.model.checkAttempt, isNull);
    expect(f.model.snapshot.lastDeviceInfo?.observedAt, observedAt);
    expect(f.model.snapshot.lastDeviceInfo?.nodeName, info.nodeName);
    expect(f.model.snapshot.lastDeviceInfo?.target, selected);
    final retry = await f.backend.awaitAttempt(2);
    await retry.query.future;
    await secondStart;
    final cancel = f.model.cancel();
    expect(f.model.cancelRequested, second);
    expect(f.model.canCancelCheck, isFalse);
    await f.model.cancel();
    await cancel;
    await retry.canceled.future;
    await f.state((s) => s.deviceCheck?.cancelApplied == true);
    expect(f.model.checkAttempt?.id, second);
    expect(f.model.checkAttempt?.info, isNull);
    expect(f.model.canAccess, isFalse);
    retry.proveRelease();
    await f.released(second);
    expect(f.model.checkAttempt?.resultObservedAt, isNotNull);
    expect(f.model.snapshot.lastDeviceInfo?.observedAt, observedAt);
    expect(f.model.snapshot.lastDeviceInfo?.target, selected);
    expect(f.runtime.snapshot.operation, isNull);
    expect(retry.registeredRunsAtCreate, 0);
  });

  test(
    'Cancel fences held subscription before any initialization write',
    () async {
      final f = await _Fixture.open(
        holdFirstReply: CompanionFixtureHold.commit,
      );
      f.backend.holdSubscription = true;
      final start = f.model.check();
      await f.replyHeld.future;
      final connection = await f.backend.awaitAttempt(1);
      await connection.subscribing.future;
      expect(f.model.starting, isTrue);
      expect(f.model.canCancelCheck, isTrue);
      final id = f.model.handle!.id;
      final cancel = f.model.cancel();
      expect(f.model.cancelRequested, id);
      expect(f.model.canCancelCheck, isFalse);
      await cancel;
      await f.released(id);
      expect(f.model.checkAttempt?.cancelApplied, isTrue);
      expect(connection.writeCount, 0);
      expect(connection.retired, isTrue);
      f.worker.send(CompanionFixtureControl.sendHeldReply);
      await start;
      expect(f.model.checkAttempt?.cancelApplied, isTrue);
      expect(f.model.canCheck, isTrue);
    },
  );

  test('Cancel fences held native connect before GATT discovery', () async {
    final f = await _Fixture.open();
    f.backend.holdConnect = true;
    await f.model.check();
    final id = f.model.handle!.id;
    final connection = await f.backend.awaitAttempt(1);
    await connection.connecting.future;
    expect(f.model.canCancelCheck, isTrue);
    await f.model.cancel();
    await f.released(id);
    expect(f.model.checkAttempt?.cancelApplied, isTrue);
    expect(f.model.checkAttempt?.info, isNull);
    expect(connection.subscribing.isCompleted, isFalse);
    expect(connection.writeCount, 0);
    expect(connection.retired, isTrue);
  });

  test(
    'normal Quit waits for an active BLE Check and the real worker exit',
    () async {
      final f = await _Fixture.open();
      f.backend
        ..holdResponses = true
        ..holdDisconnect = true;
      await f.model.check();
      final connection = await f.backend.awaitAttempt(1);
      await connection.query.future;
      final quit = f.runtime.shutdown();
      await connection.canceled.future;
      await f.state((s) => s.deviceCheck?.cancelApplied == true);
      expect(f.runtime.snapshot.owner, OwnerFact.held);
      expect(f.runtime.snapshot.workerExited, isFalse);
      expect(f.model.canCheck, isFalse);
      expect(f.model.checkAttempt?.gateReleased, isFalse);
      connection.proveRelease();
      final outcome = await quit;
      expect(outcome.canExit, isTrue);
      expect(connection.retired, isTrue);
      expect(f.backend.eventsObserved, isFalse);
      expect(f.runtime.openPortCount, 0);
      expect(f.runtime.pendingCount, 0);
    },
  );

  for (final expire in [false, true]) {
    test(
      'held Prepare can be ${expire ? 'expired' : 'canceled'} and retried with a new request',
      () async {
        final clock = _PrepareClock();
        final f = await _Fixture.open(
          holdFirstReply: CompanionFixtureHold.prepare,
          clock: clock,
        );
        final start = f.model.check();
        await f.replyHeld.future;
        final first = f.model.handle!.id;
        expect(f.model.canCancelCheck, isTrue);
        if (expire) {
          clock.timer!.fire();
        } else {
          await f.model.cancel();
          expect(f.model.cancelRequested, first);
        }
        await start;
        expect(
          f.model.checkRequestFailure?.host,
          expire
              ? CoordinationFault.bleAdmissionTimeout
              : CoordinationFault.startCanceled,
        );
        expect(f.model.checkAttempt, isNull);
        expect(f.backend.attempts, isEmpty);
        await f.state((s) => s.gate == DeviceGateState.free);
        f.worker.send(CompanionFixtureControl.sendHeldReply);
        await f.runtime.request(const GetStatus());
        await f.model.check();
        final second = f.model.handle!.id;
        expect(second, isNot(first));
        await f.released(second);
        expect(f.backend.attempts, hasLength(1));
        expect(f.model.checkAttempt?.info, isNotNull);
      },
    );
  }

  test('lost Commit reply is unknown even when a matching late release proves cleanup', () async {
    const deadline = Duration(seconds: 37);
    _ManualTimer? requestTimer;
    final f = await _Fixture.open(
      holdFirstReply: CompanionFixtureHold.commit,
      deadline: deadline,
    );
    f.backend.holdDisconnect = true;
    final start = runZoned(
      f.model.check,
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, callback) {
          if (delay == deadline) return requestTimer = _ManualTimer(callback);
          return parent.createTimer(zone, delay, callback);
        },
      ),
    );
    await f.replyHeld.future;
    final connection = await f.backend.awaitAttempt(1);
    await connection.canceled.future;
    final id = f.model.handle!.id;
    requestTimer!.fire();
    await start;
    expect(f.model.checkRequestFailure?.host, CoordinationFault.requestUnknown);
    expect(f.model.canCheck, isFalse);
    expect(f.model.checkAttempt?.gateReleased, isFalse);
    f.worker.send(CompanionFixtureControl.sendHeldReply);
    connection.proveRelease();
    await f.released(id);
    expect(f.model.checkAttempt?.info, isNotNull);
    expect(f.model.checkRequestFailure?.host, CoordinationFault.requestUnknown);
    expect(f.model.canCheck, isFalse);
  });

  for (final (fixtureFailure, bridgeFailure, stage) in [
    (
      CompanionFixtureFailure.connect,
      BleBridgeFailure.io,
      BleBridgeStage.connect,
    ),
    (
      CompanionFixtureFailure.incompatible,
      BleBridgeFailure.incompatibleGatt,
      BleBridgeStage.discover,
    ),
    (
      CompanionFixtureFailure.authentication,
      BleBridgeFailure.authentication,
      BleBridgeStage.subscribe,
    ),
    (CompanionFixtureFailure.disconnect, BleBridgeFailure.disconnected, null),
    (CompanionFixtureFailure.write, BleBridgeFailure.io, BleBridgeStage.write),
  ]) {
    test(
      'maps ${fixtureFailure.name} from the real broker and proves release',
      () async {
        final f = await _Fixture.open();
        f.backend.failure = fixtureFailure;
        await f.model.check();
        await f.released(f.model.handle!.id);
        final failure = f.model.checkAttempt!.failure!;
        expect(failure.bleFailure, bridgeFailure);
        expect(failure.bleStage, stage);
        if (bridgeFailure == BleBridgeFailure.disconnected) {
          expect(failure.kind, MeshCoreSessionFailureKind.disconnected.name);
          expect(failure.stage, MeshCoreSessionState.initializing.name);
        }
        expect(f.model.checkAttempt?.resultObservedAt, isNotNull);
        expect(f.model.checkAttempt?.info, isNull);
        expect(f.backend.attempts.single.retired, isTrue);
        final safe = [
          failure.kind,
          failure.stage,
          failure.bleFailure,
          failure.bleStage,
        ].join(' ');
        expect(safe, isNot(contains('DISCOVERY_ONLY_FIXTURE')));
        expect(safe, isNot(contains('79EAA38B')));
        expect(
          safe,
          isNot(contains((f.model.checkTarget! as BleTarget).selectionId)),
        );
      },
    );
  }

  test('a missing Session response times out without inferring an authentication failure', () async {
    final f = await _Fixture.open();
    f.backend.holdResponses = true;
    f.model.request.text = '1';
    await f.model.check();
    await f.released(f.model.handle!.id);
    final failure = f.model.checkAttempt!.failure!;
    expect(failure.kind, MeshCoreSessionFailureKind.requestTimeout.name);
    expect(failure.bleFailure, isNull);
    expect(f.backend.attempts.single.writeCount, 1);
    expect(f.model.checkAttempt?.info, isNull);
  });
}

final class _Fixture {
  _Fixture(
    this.directory, {
    required this.productionAdmission,
    this.holdFirstReply,
    this.clock,
    required this.deadline,
  }) {
    backend = CompanionFixtureBackend(directory);
    control.listen((message) {
      if (message is SendPort) workerReady.complete(message);
      if (message is CompanionFixtureHold) replyHeld.complete(message);
    });
    runtime = RuntimeController(
      resolveDirectory: () async => directory.path,
      bleDiscovery: BleDiscoveryOwner(backend),
      deadline: deadline,
      bleClock: clock ?? const ProcessCompanionDeadlineClock(),
      entry: productionAdmission
          ? runtimeWorkerEntry
          : companionFixtureWorker(
              control.sendPort,
              holdFirstReply: holdFirstReply,
            ),
    );
    model = DeviceModel(runtime);
  }

  final Directory directory;
  final bool productionAdmission;
  final CompanionFixtureHold? holdFirstReply;
  final CompanionDeadlineClock? clock;
  final Duration deadline;
  final control = ReceivePort();
  final workerReady = Completer<SendPort>();
  final replyHeld = Completer<CompanionFixtureHold>();
  late final CompanionFixtureBackend backend;
  late final RuntimeController runtime;
  late final DeviceModel model;
  late final SendPort worker;

  static Future<_Fixture> open({
    bool productionAdmission = false,
    CompanionFixtureHold? holdFirstReply,
    CompanionDeadlineClock? clock,
    Duration deadline = const Duration(seconds: 30),
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'ble-device-check-',
    );
    final fixture = _Fixture(
      directory,
      productionAdmission: productionAdmission,
      holdFirstReply: holdFirstReply,
      clock: clock,
      deadline: deadline,
    );
    addTearDown(fixture.close);
    await fixture.runtime.start();
    if (!productionAdmission) fixture.worker = await fixture.workerReady.future;
    final model = fixture.model;
    model.selectMode(DeviceConnectionMode.ble);
    expect(fixture.backend.nativeCalls, 0);
    await model.scanBle();
    await fixture.backend.scanning.future;
    model.stopBleScan();
    await fixture.state((s) => s.gate == DeviceGateState.free);
    final row = model.bleSnapshot!.candidates.single;
    expect(model.selectBle(row.id), isNotNull);
    return fixture;
  }

  Future<void> state(bool Function(RuntimeSnapshot) predicate) =>
      deviceState(runtime, predicate);

  Future<void> released(int id) => state(
    (s) =>
        s.deviceCheck?.id == id &&
        s.deviceCheck?.gateReleased == true &&
        s.gate == DeviceGateState.free,
  );

  Future<void> close() async {
    backend.holdDisconnect = false;
    for (final connection in backend.attempts) {
      if (connection.canceled.isCompleted &&
          connection.release != BleRelease.released) {
        connection.proveRelease();
      }
    }
    try {
      expect((await runtime.shutdown()).canExit, isTrue);
      expect(backend.eventsObserved, isFalse);
    } finally {
      model.dispose();
      control.close();
      await backend.dispose();
      await directory.delete(recursive: true);
    }
  }
}

final class _PrepareClock implements CompanionDeadlineClock {
  _ManualTimer? timer;

  @override
  Duration now() => const ProcessCompanionDeadlineClock().now();

  @override
  Timer schedule(Duration delay, void Function() wake) =>
      timer = _ManualTimer(wake);
}

final class _ManualTimer implements Timer {
  _ManualTimer(this._callback);
  final void Function() _callback;

  @override
  bool isActive = true;
  @override
  int tick = 0;

  void fire() {
    expect(isActive, isTrue);
    isActive = false;
    tick++;
    _callback();
  }

  @override
  void cancel() => isActive = false;
}
