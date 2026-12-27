import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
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
      expect(f.model.selectedTarget, f.model.bleTarget);
      for (final operation in [
        DiagnosticOperation.ping,
        DiagnosticOperation.respond,
      ]) {
        diagnostics.changeOperation(operation);
        expect(diagnostics.canStart, isTrue);
        await diagnostics.startDiagnostic();
        expect(
          diagnostics.actionFailure?.host,
          CoordinationFault.commandPathUnverified,
        );
        expect(diagnostics.attempt, isNull);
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
    final diagnostics = DiagnosticsModel(f.runtime, f.model);
    addTearDown(diagnostics.dispose);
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
    expect(diagnostics.canStart, isFalse);
    await diagnostics.startDiagnostic();
    expect(diagnostics.handle, isNull);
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

  testWidgets(
    'BLE results retain the requested peer across selection and scan changes',
    (tester) async {
      final f = (await tester.runAsync(
        () => _Fixture.open(sameNamePeers: true),
      ))!;
      const first = 'DISCOVERY_ONLY_FIXTURE (device 1) · Scan 1';
      const second = 'DISCOVERY_ONLY_FIXTURE (device 2) · Scan 1';
      const rescanned = 'DISCOVERY_ONLY_FIXTURE (device 1) · Scan 2';
      final rows = f.model.bleSnapshot!.candidates;
      expect(rows.map((row) => row.name).toSet(), hasLength(1));
      expect(rows.map((row) => row.rssi).toSet(), hasLength(1));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: f.model)),
        ),
      );
      expect(find.text('Selected Bluetooth device: $first'), findsOneWidget);

      await tester.runAsync(() async {
        await f.model.check();
        await f.released(f.model.handle!.id);
      });
      await tester.pump();
      expect(find.text('Check target: $first'), findsOneWidget);
      expect(find.textContaining('Source target: BLE $first'), findsOneWidget);

      expect(f.model.selectBle(rows[1].id), isNotNull);
      await tester.pump();
      expect(find.text('Selected Bluetooth device: $second'), findsOneWidget);
      expect(find.text('Check target: $first'), findsOneWidget);
      expect(find.textContaining('Source target: BLE $first'), findsOneWidget);

      await tester.runAsync(() async {
        f.backend.failure = CompanionFixtureFailure.connect;
        await f.model.check();
        await f.released(f.model.handle!.id);
        expect(f.model.checkAttempt?.failure, isNotNull);
        final nextScan = f.runtime.bleChanges!.firstWhere(
          (scan) => scan.scanNumber == 2 && scan.candidates.length == 2,
        );
        await f.model.scanBle();
        await nextScan;
        f.model.stopBleScan();
        await f.state((s) => s.gate == DeviceGateState.free);
      });
      expect(
        f.model.selectBle(f.model.bleSnapshot!.candidates.first.id),
        isNotNull,
      );
      await tester.pump();
      expect(
        find.text('Selected Bluetooth device: $rescanned'),
        findsOneWidget,
      );
      expect(find.text('Check target: $second'), findsOneWidget);
      expect(find.textContaining('Source target: BLE $first'), findsOneWidget);

      await tester.runAsync(() async {
        f.backend.failure = null;
        await f.model.check();
        await f.released(f.model.handle!.id);
      });
      await tester.pump();
      expect(find.text('Check target: $rescanned'), findsOneWidget);
      expect(
        find.textContaining('Source target: BLE $rescanned'),
        findsOneWidget,
      );
      expect(find.textContaining('Source target: BLE $first'), findsNothing);
    },
  );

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
      expect(
        f.model.checkAttempt?.cancellation,
        DeviceCheckCancellation.requested,
      );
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

  testWidgets('a runtime fault makes an unfinished BLE Check result unknown', (
    tester,
  ) async {
    final f = (await tester.runAsync(_Fixture.open))!;
    final quit = DraftQuitCoordinator(f.runtime);
    addTearDown(quit.disposeEditors);
    final model = quit.device;
    model.selectMode(DeviceConnectionMode.ble);
    expect(model.selectBle(model.bleSnapshot!.candidates.single.id), isNotNull);
    await tester.pumpWidget(
      MeshchanApp(
        runtime: f.runtime,
        quitCoordinator: quit,
        probe: (_) async => {},
      ),
    );
    await tester.tap(find.text('Device').first);
    await tester.pumpAndSettle();

    final connection = (await tester.runAsync(() async {
      f.backend
        ..holdSubscription = true
        ..holdDisconnect = true;
      await model.check();
      final connection = await f.backend.awaitAttempt(1);
      await connection.subscribing.future;
      await f.state(
        (s) => s.deviceCheck?.state == MeshCoreSessionState.opening,
      );
      return connection;
    }))!;
    await tester.pump();
    final id = model.handle!.id;
    final opening = find.textContaining('Device check $id: opening');
    final connecting = find.textContaining('Connecting over Bluetooth');
    final cancel = find.widgetWithText(TextButton, 'Cancel check');
    expect(opening, findsOneWidget);
    expect(connecting, findsOneWidget);
    expect(tester.widget<TextButton>(cancel).onPressed, isNotNull);

    f.runtime.reportHostFailure();
    await tester.pump();
    expect(model.checkAttempt?.state, MeshCoreSessionState.opening);
    expect(model.checkAttempt?.resultObservedAt, isNull);
    expect(opening, findsNothing);
    expect(
      find.textContaining('Device check $id: last observed opening'),
      findsOneWidget,
    );
    expect(connecting, findsNothing);
    expect(find.text('The Check result is unknown.'), findsOneWidget);
    expect(find.text('Check resource release is unconfirmed.'), findsOneWidget);
    expect(tester.widget<TextButton>(cancel).onPressed, isNull);

    await tester.runAsync(() async {
      await connection.canceled.future;
      connection.proveRelease();
      await f.released(id);
    });
    await tester.pump();
    expect(
      model.checkAttempt?.failure?.bleFailure,
      BleBridgeFailure.bridgeRetired,
    );
    expect(model.checkAttempt?.cancellation, DeviceCheckCancellation.fault);
    expect(find.text('The Check result is unknown.'), findsOneWidget);
    expect(find.textContaining('Observed:'), findsNothing);
    expect(
      find.text('The Check received the cancellation request.'),
      findsNothing,
    );
    expect(find.textContaining('Check Bluetooth in macOS'), findsNothing);
    expect(find.textContaining('device gate were released'), findsOneWidget);
    expect(
      find.textContaining('Device check $id: last observed'),
      findsOneWidget,
    );
    await tester.tap(find.text('Drafts').first);
    await tester.pumpAndSettle();
    expect(find.text('Latest Check result'), findsNothing);
    expect(
      find.textContaining('Device check $id: last observed'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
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

  test('Quit observation expires with a held BLE release and later verifies the same shutdown', () async {
    const deadline = Duration(seconds: 37);
    final f = await _Fixture.open(deadline: deadline);
    f.backend
      ..holdQuery = true
      ..holdDisconnect = true;
    await f.model.check();
    final connection = await f.backend.awaitAttempt(1);
    await connection.query.future;

    final observationTimers = <_ManualTimer>[];
    var closeReturned = false;
    final quit =
        runZoned(
          f.runtime.shutdown,
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              if (delay != deadline) {
                return parent.createTimer(zone, delay, callback);
              }
              final timer = _ManualTimer(callback);
              observationTimers.add(timer);
              return timer;
            },
          ),
        ).then((result) {
          closeReturned = true;
          return result;
        });
    await connection.canceled.future;
    await f.state((s) => s.deviceCheck?.cancelApplied == true);
    expect(closeReturned, isFalse);
    expect(connection.release, BleRelease.pending);
    expect(f.runtime.snapshot.owner, OwnerFact.held);
    expect(f.runtime.snapshot.workerExited, isFalse);
    expect(f.model.checkAttempt?.gateReleased, isFalse);
    // Stop's acknowledgment and the Quit observation each have a timer.
    // Advance the observation independently of the worker's Stop reply.
    expect(observationTimers, hasLength(2));
    await Future<void>(observationTimers.last.fire);

    final unknown = await quit;
    expect(unknown.canExit, isFalse);
    expect(unknown.resourcesReleased, isFalse);
    expect(unknown.workerExited, isFalse);
    expect(f.runtime.retirement.canReplace, isFalse);
    expect(f.runtime.retirement.bridgePortCount, 2);
    expect((await f.runtime.shutdown()), same(unknown));
    expect(connection.retired, isFalse);
    expect(connection.writeCount, 1);
    expect(f.model.canCheck, isFalse);
    expect(f.model.checkAttempt?.info, isNull);

    connection.proveRelease();
    await f.state((s) => s.workerExited && s.owner == OwnerFact.released);
    await f.runtime.changes.drain<void>().timeout(const Duration(seconds: 5));
    final reconciled = await f.runtime.shutdown();
    expect(reconciled.canExit, isTrue);
    expect(reconciled.resourcesReleased, isTrue);
    expect(reconciled.workerExited, isTrue);
    expect(f.runtime.retirement.canReplace, isTrue);
    expect(f.runtime.retirement.bridgePortCount, 0);
    expect(unknown.canExit, isFalse);
    expect(connection.retired, isTrue);
    expect(connection.writeCount, 1);
    expect(f.backend.attempts, hasLength(1));
    expect(f.runtime.pendingCount, 0);
    expect(f.runtime.openPortCount, 0);
  });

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

  test(
    'a fault while Prepare is held prevents BLE Check from starting',
    () async {
      final f = await _Fixture.open(
        holdFirstReply: CompanionFixtureHold.prepare,
      );
      final start = f.model.check();
      await f.replyHeld.future;

      f.runtime.reportHostFailure();
      await start;

      expect(
        f.model.checkRequestFailure?.host,
        CoordinationFault.observationFailed,
      );
      expect(f.model.checkAttempt, isNull);
      expect(f.backend.attempts, isEmpty);
      expect(f.runtime.retirement.canReplace, isFalse);
      f.worker.send(CompanionFixtureControl.sendHeldReply);
      expect((await f.runtime.shutdown()).canExit, isTrue);
      expect(f.runtime.retirement.canReplace, isTrue);
      expect(f.backend.attempts, isEmpty);
    },
  );

  testWidgets(
    'an unrelated request timeout during Prepare is a known Check refusal',
    (tester) async {
      const deadline = Duration(seconds: 37);
      final f = (await tester.runAsync(
        () => _Fixture.open(
          holdFirstReply: CompanionFixtureHold.prepare,
          deadline: deadline,
        ),
      ))!;
      await tester.runAsync(() async {
        final start = f.model.check();
        await f.replyHeld.future;

        _ManualTimer? statusTimeout;
        final status = runZoned(
          () => f.runtime.request(const GetStatus()),
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              if (delay == deadline) {
                return statusTimeout = _ManualTimer(callback);
              }
              return parent.createTimer(zone, delay, callback);
            },
          ),
        );
        final timedOut = expectLater(
          status,
          throwsA(
            isA<RuntimeFault>().having(
              (error) => error.host,
              'host',
              CoordinationFault.requestUnknown,
            ),
          ),
        );
        statusTimeout!.fire();
        await timedOut;
        await start;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: f.model)),
        ),
      );

      expect(
        find.textContaining('The Check start acknowledgment is unknown.'),
        findsNothing,
      );
      expect(
        find.text(
          'Check could not start because Bluetooth preparation was interrupted.',
        ),
        findsOneWidget,
      );
      expect(f.runtime.snapshot.error?.host, CoordinationFault.requestUnknown);
      expect(
        f.model.checkRequestFailure?.host,
        CoordinationFault.bleAdmissionInterrupted,
      );
      expect(f.model.checkAttempt, isNull);

      await tester.runAsync(() async {
        f.worker.send(CompanionFixtureControl.sendHeldReply);
        expect((await f.runtime.shutdown()).canExit, isTrue);
      });
      expect(f.model.checkAttempt, isNull);
      expect(f.backend.attempts, isEmpty);
    },
  );

  testWidgets(
    'a matching Check settles admission after a fault interrupts Commit',
    (tester) async {
      final f = (await tester.runAsync(
        () => _Fixture.open(
          holdFirstReply: CompanionFixtureHold.commitAndCheckSnapshot,
        ),
      ))!;
      final (start, connection) = (await tester.runAsync(() async {
        f.backend.holdDisconnect = true;
        final start = f.model.check();
        await f.replyHeld.future;
        final connection = await f.backend.awaitAttempt(1);
        await connection.canceled.future;
        return (start, connection);
      }))!;
      final id = f.model.handle!.id;
      expect(f.model.checkAttempt, isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: f.model)),
        ),
      );

      f.runtime.reportHostFailure();
      await tester.runAsync(() async => start);
      await tester.pump();
      final rejection = find.textContaining('Check could not start');
      final unknown = find.textContaining(
        'The Check start acknowledgment is unknown.',
      );
      final success = find.text(
        'Check succeeded. Device information received.',
      );
      expect(f.model.checkAttempt, isNull);
      expect(rejection, findsNothing);
      expect(unknown, findsOneWidget);
      expect(
        f.model.checkRequestFailure?.host,
        CoordinationFault.requestUnknown,
      );
      expect(
        f.runtime.snapshot.error?.host,
        CoordinationFault.observationFailed,
      );

      await tester.runAsync(() async {
        f.worker.send(CompanionFixtureControl.sendHeldCheckSnapshot);
        await f.state(
          (s) => s.deviceCheck?.id == id && s.deviceCheck?.info != null,
        );
      });
      await tester.pump();
      expect(rejection, findsNothing);
      expect(unknown, findsNothing);
      expect(success, findsOneWidget);
      expect(find.textContaining('Request status observed:'), findsNothing);

      await tester.runAsync(() async {
        connection.proveRelease();
        await f.released(id);
      });
      await tester.pump();
      expect(success, findsOneWidget);
      expect(find.textContaining('device gate were released'), findsOneWidget);
    },
  );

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
    (
      CompanionFixtureFailure.peerAuthorizationOnSubscribe,
      BleBridgeFailure.peerAuthorization,
      BleBridgeStage.subscribe,
    ),
    (
      CompanionFixtureFailure.peerAuthorizationOnWrite,
      BleBridgeFailure.peerAuthorization,
      BleBridgeStage.write,
    ),
    (CompanionFixtureFailure.disconnect, BleBridgeFailure.disconnected, null),
    (
      CompanionFixtureFailure.disconnectDuringSubscription,
      BleBridgeFailure.disconnected,
      BleBridgeStage.subscribe,
    ),
    (
      CompanionFixtureFailure.authenticationDisconnect,
      BleBridgeFailure.disconnected,
      null,
    ),
    (
      CompanionFixtureFailure.authenticationDisconnectDuringSubscription,
      BleBridgeFailure.disconnected,
      BleBridgeStage.subscribe,
    ),
    (
      CompanionFixtureFailure.subscriptionLost,
      BleBridgeFailure.subscriptionLost,
      BleBridgeStage.receive,
    ),
    (
      CompanionFixtureFailure.subscriptionLostFromValue,
      BleBridgeFailure.subscriptionLost,
      BleBridgeStage.receive,
    ),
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
        expect(
          failure.bleAuthenticationFailed,
          fixtureFailure == CompanionFixtureFailure.authenticationDisconnect ||
              fixtureFailure ==
                  CompanionFixtureFailure
                      .authenticationDisconnectDuringSubscription,
        );
        if (bridgeFailure == BleBridgeFailure.disconnected) {
          expect(failure.kind, MeshCoreSessionFailureKind.disconnected.name);
          expect(
            failure.stage,
            stage == null
                ? MeshCoreSessionState.initializing.name
                : MeshCoreSessionState.opening.name,
          );
        }
        if (bridgeFailure == BleBridgeFailure.subscriptionLost) {
          expect(failure.kind, MeshCoreSessionFailureKind.transport.name);
          expect(failure.stage, MeshCoreSessionState.initializing.name);
          final connection = f.backend.attempts.single;
          expect(connection.writeCount, 1);
          expect(connection.appStart.isCompleted, isFalse);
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
          isNot(contains((f.model.selectedTarget! as BleTarget).selectionId)),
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

  test(
    'a matched response can still time out while the native write is held',
    () async {
      final f = await _Fixture.open();
      f.backend.holdQuery = true;
      f.model.request.text = '1';
      await f.model.check();
      final connection = await f.backend.awaitAttempt(1);
      await connection.query.future;
      connection.replyToQuery();
      await f.released(f.model.handle!.id);
      expect(
        f.model.checkAttempt?.failure?.kind,
        MeshCoreSessionFailureKind.requestTimeout.name,
      );
      expect(connection.appStart.isCompleted, isFalse);
      expect(f.model.checkAttempt?.info, isNull);
    },
  );
}

final class _Fixture {
  _Fixture(
    this.directory, {
    required this.productionAdmission,
    required bool sameNamePeers,
    this.holdFirstReply,
    this.clock,
    required this.deadline,
  }) {
    backend = CompanionFixtureBackend(directory, sameNamePeers: sameNamePeers);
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
    bool sameNamePeers = false,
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
      sameNamePeers: sameNamePeers,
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
    final rows = model.bleSnapshot!.candidates;
    expect(rows, hasLength(sameNamePeers ? 2 : 1));
    expect(model.selectBle(rows.first.id), isNotNull);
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
