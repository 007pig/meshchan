import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/diagnostics/view.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/export/coordinator.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show TcpTarget, UsbSerialTarget;

import '../../tool/device_scenario.dart' show deviceState;
import '../../tool/diagnostic_fixture.dart' show diagnosticRequest;
import '../../tool/profile_fixture.dart' show fixtureProfile;
import 'support/fake_ble_backend.dart';

const _fixtureName = 'Advertised name privacy sentinel';
const _fixturePeripheral = 70020949;
const _passive = {
  'version': 1,
  'state': 'uninitialized',
  'authorization': 'unknown',
  'centralAllocations': 0,
  'peripheralAllocations': 0,
};
const _ready = {
  'version': 1,
  'state': 'poweredOn',
  'authorization': 'allowedAlways',
  'centralAllocations': 1,
  'peripheralAllocations': 0,
};
const _released = {'stopped': true, 'observerSettled': true};
const _pendingRelease = {'stopped': true, 'observerSettled': false};

Future<LeaveChoice> _discard({required bool unknown}) async =>
    LeaveChoice.discard;

Matcher _runtimeFault([CoordinationFault? host]) => host == null
    ? isA<RuntimeFault>()
    : isA<RuntimeFault>().having((fault) => fault.host, 'host', host);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Quit fences a queued Open and the Device Check settles as canceled',
    () async {
      final events = ReceivePort();
      final messages = StreamIterator<Object?>(events);
      addTearDown(() async {
        await messages.cancel();
        events.close();
      });
      final fixture = _RuntimeFixture(entry: _holdShutdown(events.sendPort));
      await fixture.start();
      expect(await messages.moveNext(), isTrue);
      final worker = messages.current! as SendPort;
      final runtime = fixture.runtime;
      final scanning = runtime.startBleScan();
      final scan = await fixture.startAtChannel();
      await scanning;
      await fixture.advertise(scan);
      runtime.stopBleScan();
      (await fixture.stopAtChannel(scan)).reply(_released);
      await fixture.waitFree();
      final target = runtime.selectBle(
        runtime.bleSnapshot!.candidates.single.id,
      )!;

      final check = runtime.startDeviceCheck(
        target,
        const DeviceCheckOptions(),
      );
      await check.accepted;
      expect(await messages.moveNext(), isTrue);
      expect(messages.current, isA<BleBridgeOpen>());
      final quitting = runtime.shutdown();
      try {
        worker.send(_FixtureControl.deliverOpen);
        // The relay sends a probe behind Open and collects both replies on
        // the same port. Its result proves that the root processed queued Open
        // while Stop and Shutdown are still held in the worker.
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, isFalse, reason: 'premature Open reply');
        expect(fixture.backend.hasWaitingRequest, isFalse);
      } finally {
        if (fixture.backend.hasWaitingRequest) {
          (await fixture.backend.nextRequest()).fail('invalidHandle');
        }
        worker.send(_FixtureControl.releaseShutdown);
        expect((await quitting).canExit, isTrue);
      }
      final result = runtime.snapshot.deviceCheck!;
      expect(result.id, check.id);
      expect(result.cancelApplied, isTrue);
      expect(result.failure?.kind, 'canceled');
      expect(result.released, isTrue);
    },
  );

  test(
    'production model scans through the real worker and keeps BLE local',
    () async {
      final fixture = _RuntimeFixture();
      final runtime = fixture.runtime;
      final device = fixture.quit.device;
      final diagnostics = fixture.quit.diagnostics;
      expect(fixture.backend.hasWaitingRequest, isFalse);

      final reading = fixture.backend.snapshot();
      (await fixture.request('snapshot')).reply(_passive);
      expect((await reading).centralAllocations, 0);
      await fixture.start();
      expect(device.mode, DeviceConnectionMode.ble);
      expect(device.bleSnapshot!.phase, BleDiscoveryPhase.inactive);
      expect(device.bleSnapshot!.candidates, isEmpty);
      expect(diagnostics.canStart, isFalse);
      await diagnostics.startDiagnostic();
      expect(diagnostics.handle, isNull);
      expect(fixture.backend.hasWaitingRequest, isFalse);

      final started = device.scanBle();
      final duplicate = expectLater(
        runtime.startBleScan(),
        throwsA(_runtimeFault()),
      );
      final generation = await fixture.startAtChannel();
      await started;
      await duplicate;
      expect(runtime.snapshot.gate, DeviceGateState.occupied);
      await fixture.advertise(generation);
      final row = device.bleSnapshot!.candidates.single;
      expect(row.name, _fixtureName);
      expect(row.rssi, -53);
      expect(device.bleTarget, isNull);
      expect(diagnostics.canStart, isFalse);
      expect(device.selectBle(row.id), isNull);
      expect(device.clearBleSelection(), isFalse);
      device.selectMode(DeviceConnectionMode.tcp);
      expect(device.mode, DeviceConnectionMode.ble);

      await expectLater(
        runtime.refreshDevicePorts(1),
        throwsA(_runtimeFault()),
      );
      for (final target in [
        UsbSerialTarget(portPath: 'fixture'),
        TcpTarget(host: 'fixture.invalid', port: 5000),
      ]) {
        await expectLater(
          runtime.startDeviceCheck(target, const DeviceCheckOptions()).accepted,
          throwsA(_runtimeFault()),
        );
        await expectLater(
          runtime.startRecordedDiagnostic(target, diagnosticRequest()).accepted,
          throwsA(_runtimeFault()),
        );
      }
      expect(await runtime.listDrafts(), isA<DraftPage>());
      expect(runtime.snapshot.deviceCheck, isNull);
      expect(runtime.snapshot.operation, isNull);
      device.stopBleScan();
      final stop = await fixture.stopAtChannel(generation);
      stop.reply(_pendingRelease);
      await fixture.stopped(generation, observerSettled: false);
      expect(device.bleSnapshot!.phase, BleDiscoveryPhase.stopping);
      expect(runtime.snapshot.gate, DeviceGateState.occupied);
      expect(device.selectBle(row.id), isNull);
      expect(diagnostics.canStart, isFalse);
      await fixture.stopped(generation);
      await fixture.waitFree();
      expect(device.bleSnapshot!.phase, BleDiscoveryPhase.frozen);

      final selected = device.selectBle(row.id)!;
      final scope = runtime.resolveBleSelection(selected)!;
      expect(scope.runtimeGeneration, runtime.generation);
      expect(scope.scanGeneration, generation);
      expect(scope.peripheral, _fixturePeripheral);
      expect(selected.selectionId, isNot(contains('$_fixturePeripheral')));
      expect(selected.selectionId, isNot(contains(_fixtureName)));
      device.stopBleScan();
      expect(device.bleTarget, selected);
      expect(runtime.resolveBleSelection(selected)?.scanGeneration, generation);
      expect(device.selectedTarget, selected);
      device.request.text = '-1';
      expect(device.canCheck, isFalse);
      expect(diagnostics.canStart, isTrue);
      await diagnostics.startDiagnostic();
      expect(diagnostics.handle, isNotNull);
      expect(diagnostics.frozenTarget, selected);
      expect(
        diagnostics.actionFailure?.host,
        CoordinationFault.commandPathUnverified,
      );
      expect(diagnostics.attempt, isNull);
      device.request.text = '5';
      await device.check();

      await runtime.pauseAdmission();
      await expectLater(runtime.startBleScan(), throwsA(_runtimeFault()));
      expect(device.clearBleSelection(), isFalse);
      expect(device.bleTarget, selected);
      expect(diagnostics.canStart, isFalse);
      await runtime.resumeAdmission();

      final rejected = <String>[];
      for (final request in [
        StartDeviceCheck(99, selected, const DeviceCheckOptions()),
        StartRecordedDiagnostic(99, selected, diagnosticRequest()),
      ]) {
        try {
          await runtime.request(request);
          fail('BLE business request was accepted');
        } on RuntimeFault catch (error) {
          expect(error.host, CoordinationFault.commandPathUnverified);
          rejected.add(error.toString());
        }
      }
      final history = await runtime.historyRequest(
        const QueryHistory(HistorySelection()),
      );
      expect((history as HistoryPageValue).page.items, isEmpty);
      final export = await runtime.historyRequest(
        const ExportHistoryPage(HistorySelection()),
      );
      final safeOutput =
          '${rejected.join('\n')}\n${(export as HistoryExportValue).page.json}';
      for (final sentinel in [
        _fixtureName,
        '$_fixturePeripheral',
        selected.selectionId,
      ]) {
        expect(safeOutput, isNot(contains(sentinel)));
      }
      expect(fixture.backend.hasWaitingRequest, isFalse);
      device.selectMode(DeviceConnectionMode.tcp);
      expect(device.bleTarget, isNull);
      expect(runtime.resolveBleSelection(selected), isNull);
      device.host.text = 'Fixture.Invalid.';
      device.port.text = '5000';
      expect(
        device.selectedTarget,
        TcpTarget(host: 'Fixture.Invalid.', port: 5000),
      );
      expect(fixture.quit.diagnostics.canStart, isTrue);
      device.selectMode(DeviceConnectionMode.ble);
      expect(device.bleTarget, isNull);
      expect(diagnostics.canStart, isFalse);
      expect(device.bleSnapshot!.candidates.single.id, row.id);
      expect(device.selectBle(row.id), isNot(selected));
      expect(fixture.backend.hasWaitingRequest, isFalse);
      expect(await fixture.quit.requestQuit(), isTrue);
      expect(device.bleTarget, isNull);
      expect(fixture.backend.hasWaitingRequest, isFalse);
    },
  );

  test(
    'Switching to TCP retires an admitted BLE scan awaiting activation',
    () async {
      final fixture = _RuntimeFixture();
      await fixture.start();
      final runtime = fixture.runtime;
      final device = fixture.quit.device;
      final connections = runtime.connections;
      final tcp = await connections.save(
        TcpConnectionContent(name: 'TCP', host: 'fixture.invalid', port: 1234),
      );
      final ble = await connections.save(BleConnectionContent(name: 'BLE'));
      await connections.read(ble.id);
      await device.scanBle();
      final activation = await fixture.request('activate');
      expect(device.bleSnapshot!.phase, BleDiscoveryPhase.waitingForAdapter);
      await connections.read(tcp.id);
      expect(device.mode, DeviceConnectionMode.tcp);
      // Releasing an unsubmitted scan must not wait for the adapter reply.
      await fixture.waitFree();
      await connections.confirmTcp();
      expect(device.canCheck, isTrue);
      activation.reply(_ready);
      await runtime.request(const GetStatus());
      if (fixture.backend.hasWaitingRequest) {
        final start = await fixture.request('scanStart');
        final generation = (start.call.arguments as Map)['generation'] as int;
        start.reply();
        runtime.stopBleScan();
        (await fixture.stopAtChannel(generation)).reply(_released);
        fail('Superseded activation started a native scan');
      }
      expect(runtime.deviceMutationOpen, isTrue);
    },
  );

  test(
    'E05 a switch waits for native scan release and retires the frozen rows',
    () async {
      final fixture = _RuntimeFixture();
      await fixture.start();
      final device = fixture.quit.device;
      await device.scanBle();
      final generation = await fixture.startAtChannel();
      await fixture.advertise(generation);
      final row = device.bleSnapshot!.candidates.single;
      device.stopAndSwitch(
        device.switchIdentity!,
        manual: DeviceConnectionMode.tcp,
      );
      final stop = await fixture.stopAtChannel(generation);
      expect(device.canAccess, isFalse);
      device.stopAndSwitch(
        device.switchIdentity!,
        manual: DeviceConnectionMode.ble,
      );
      expect(fixture.backend.hasWaitingRequest, isFalse);
      stop.reply(_released);
      await fixture.waitFree();
      await deviceState(
        fixture.runtime,
        (_) => device.switchDestination == null,
      );
      expect(device.canScanBle, isTrue);
      expect(device.hasCurrentBleList, isFalse);
      expect(device.selectBle(row.id), isNull);
      expect(fixture.backend.hasWaitingRequest, isFalse);
    },
  );

  test('E05 stop before a delayed Scan grant prevents activation', () async {
    final events = ReceivePort();
    final messages = StreamIterator<Object?>(events);
    addTearDown(() async {
      await messages.cancel();
      events.close();
    });
    final fixture = _RuntimeFixture(entry: _holdScanGrant(events.sendPort));
    await fixture.start();
    expect(await messages.moveNext(), isTrue);
    final control = messages.current as SendPort;
    final device = fixture.quit.device;
    final scanning = device.scanBle();
    expect(await messages.moveNext(), isTrue);
    expect(messages.current, isA<BleScanGranted>());
    device.stopAndSwitch(
      device.switchIdentity!,
      manual: DeviceConnectionMode.tcp,
    );
    await scanning;
    expect(device.mode, DeviceConnectionMode.ble);
    control.send(_FixtureControl.grant);
    await fixture.waitFree();
    await deviceState(fixture.runtime, (_) => device.switchDestination == null);
    expect(device.mode, DeviceConnectionMode.tcp);
    expect(fixture.backend.hasWaitingRequest, isFalse);
  });

  test('Deleting the BLE candidate stops an active native scan', () async {
    final fixture = _RuntimeFixture();
    await fixture.start();
    final runtime = fixture.runtime;
    final connections = runtime.connections;
    final ble = await connections.save(BleConnectionContent(name: 'BLE'));
    await connections.read(ble.id);
    await fixture.quit.device.scanBle();
    final generation = await fixture.startAtChannel();
    await connections.delete(ble.id);
    final stop = await fixture.stopAtChannel(generation);
    expect(runtime.snapshot.gate, DeviceGateState.occupied);
    expect(runtime.deviceMutationOpen, isFalse);
    stop.reply(_released);
    await fixture.waitFree();
    expect(runtime.deviceMutationOpen, isTrue);
    expect(fixture.backend.hasWaitingRequest, isFalse);
  });

  for (final manual in [false, true]) {
    test(
      'Superseded BLE scan grant returns the lease before activation, manual=$manual',
      () async {
        final events = ReceivePort();
        final messages = StreamIterator<Object?>(events);
        addTearDown(() async {
          await messages.cancel();
          events.close();
        });
        final fixture = _RuntimeFixture(entry: _holdScanGrant(events.sendPort));
        await fixture.start();
        expect(await messages.moveNext(), isTrue);
        final control = messages.current as SendPort;
        final runtime = fixture.runtime;
        final device = fixture.quit.device;
        final connections = runtime.connections;
        final tcp = await connections.save(
          TcpConnectionContent(
            name: 'TCP',
            host: 'fixture.invalid',
            port: 1234,
          ),
        );
        final ble = await connections.save(BleConnectionContent(name: 'BLE'));
        if (!manual) await connections.read(ble.id);
        final scanning = device.scanBle();
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, isA<BleScanGranted>());
        await connections.read(tcp.id);
        expect(device.mode, DeviceConnectionMode.tcp);
        // A manual selection has a null candidate on both sides of the switch.
        if (manual) await connections.useManual();
        control.send(_FixtureControl.grant);
        await scanning;
        await runtime.request(const GetStatus());
        if (fixture.backend.hasWaitingRequest) {
          (await fixture.request('activate')).fail('unexpected');
          fail('A superseded scan activated the backend');
        }
        await fixture.waitFree();
        expect(device.actionFailure, isNull);
        expect(runtime.deviceMutationOpen, isTrue);
        if (!manual) {
          expect(connections.candidate!.id, tcp.id);
          await connections.confirmTcp();
          expect(device.canCheck, isTrue);
        }
        await connections.read(ble.id);
        final fresh = device.scanBle();
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, isA<BleScanGranted>());
        control.send(_FixtureControl.grant);
        final generation = await fixture.startAtChannel();
        await fresh;
        await fixture.advertise(generation);
        device.stopBleScan();
        (await fixture.stopAtChannel(generation)).reply(_released);
        await fixture.waitFree();
        await connections.confirmBle(device.bleSnapshot!.candidates.single.id);
        expect((await connections.lastUsed()).id, ble.id);
        expect((await runtime.shutdown()).canExit, isTrue);
      },
    );
  }

  for (final freeze in [
    'pause',
    'pause-resume',
    'draft',
    'draft-end',
    'stop',
  ]) {
    test(
      '$freeze before a delayed worker grant never starts native work',
      () async {
        final events = ReceivePort();
        final messages = StreamIterator<Object?>(events);
        addTearDown(() async {
          await messages.cancel();
          events.close();
        });
        final fixture = _RuntimeFixture(entry: _holdScanGrant(events.sendPort));
        final runtime = fixture.runtime;
        await fixture.start();
        expect(await messages.moveNext(), isTrue);
        final control = messages.current as SendPort;

        final first = runtime.startBleScan();
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, isA<BleScanGranted>());
        control.send(_FixtureControl.grant);
        final generation = await fixture.startAtChannel();
        await first;
        await fixture.advertise(generation);
        fixture.quit.device.stopBleScan();
        (await fixture.stopAtChannel(generation)).reply(_released);
        await fixture.waitFree();
        final device = fixture.quit.device;
        final row = device.bleSnapshot!.candidates.single;
        final target = device.selectBle(row.id)!;

        final denied = expectLater(
          runtime.startBleScan(),
          throwsA(_runtimeFault()),
        );
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, isA<BleScanGranted>());
        DraftDecision? decision;
        switch (freeze) {
          case 'pause':
            await runtime.pauseAdmission();
          case 'pause-resume':
            await runtime.pauseAdmission();
            await runtime.resumeAdmission();
          case 'draft':
            decision = await runtime.beginDraftDecision(1);
          case 'draft-end':
            final finished = await runtime.beginDraftDecision(1);
            await runtime.endDraftDecision(finished);
          case 'stop':
            expect(device.bleSnapshot!.phase, BleDiscoveryPhase.preparing);
            expect(device.canStopBleScan, isTrue);
            device.stopBleScan();
            expect(device.bleSnapshot!.phase, BleDiscoveryPhase.stopping);
            expect(device.canStopBleScan, isFalse);
            expect(device.canScanBle, isFalse);
            expect(device.bleSnapshot!.candidates.single.id, row.id);
            expect(device.bleTarget, target);
        }
        expect(fixture.backend.hasWaitingRequest, isFalse);
        control.send(_FixtureControl.grant);
        await denied;
        await fixture.waitFree();
        if (decision != null) await runtime.endDraftDecision(decision);
        if (freeze == 'pause') await runtime.resumeAdmission();
        expect(fixture.backend.hasWaitingRequest, isFalse);
        expect(device.bleSnapshot!.candidates.single.id, row.id);
        expect(device.bleTarget, target);
        expect(runtime.resolveBleSelection(target)?.scanGeneration, generation);
        expect((await runtime.shutdown()).canExit, isTrue);
      },
    );
  }

  for (final stale in [true, false]) {
    test(
      '${stale ? 'stale' : 'matching'} CancelOperation with a delayed scan grant',
      () async {
        final events = ReceivePort();
        final messages = StreamIterator<Object?>(events);
        addTearDown(() async {
          await messages.cancel();
          events.close();
        });
        final fixture = _RuntimeFixture(entry: _holdScanGrant(events.sendPort));
        final runtime = fixture.runtime;
        await fixture.start();
        expect(await messages.moveNext(), isTrue);
        final control = messages.current as SendPort;

        final first = runtime.startBleScan();
        expect(await messages.moveNext(), isTrue);
        final prior = messages.current as BleScanGranted;
        control.send(_FixtureControl.grant);
        final generation = await fixture.startAtChannel();
        await first;
        runtime.stopBleScan();
        (await fixture.stopAtChannel(generation)).reply(_released);
        await fixture.waitFree();

        final admitted = runtime.startBleScan().then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );
        expect(await messages.moveNext(), isTrue);
        final current = messages.current as BleScanGranted;
        expect(current.lease, greaterThan(prior.lease));
        if (stale) {
          await expectLater(
            runtime.request(CancelOperation(prior.lease)),
            throwsA(_runtimeFault(CoordinationFault.staleRequest)),
          );
        } else {
          expect(
            await runtime.request(CancelOperation(current.lease)),
            isA<Accepted>(),
          );
          expect(
            await admitted.timeout(const Duration(seconds: 5)),
            _runtimeFault(CoordinationFault.stopped),
          );
        }
        expect(fixture.backend.hasWaitingRequest, isFalse);

        control.send(_FixtureControl.grant);
        if (stale) {
          expect(await admitted, isNull);
          final next = await fixture.startAtChannel();
          expect(next, greaterThan(generation));
          runtime.stopBleScan();
          (await fixture.stopAtChannel(next)).reply(_released);
        }
        await fixture.waitFree();
        expect(fixture.backend.hasWaitingRequest, isFalse);
        expect((await runtime.shutdown()).canExit, isTrue);
      },
    );
  }

  for (final confirmedRejection in [true, false]) {
    test(
      confirmedRejection
          ? 'Quit can retry after the paused worker rejects its provisional decision'
          : 'An unknown Quit decision outcome keeps ordinary admission frozen',
      () async {
        final fixture = _RuntimeFixture(
          entry: confirmedRejection ? null : _hideDecisionRejection,
        );
        final runtime = fixture.runtime;
        final quit = fixture.quit;
        await fixture.start();
        await _dirty(quit, EditorTarget.draft);
        quit.prompt = _discard;
        await runtime.pauseAdmission();

        expect(await quit.requestQuit(), isFalse);
        await expectLater(runtime.listDrafts(), throwsA(_runtimeFault()));
        expect(quit.editor.needsDecision, isTrue);

        await runtime.resumeAdmission();
        expect(runtime.snapshot.phase, RuntimePhase.ready);
        if (confirmedRejection) {
          expect(await runtime.listDrafts(), isA<DraftPage>());
          expect(await quit.requestQuit(), isTrue);
          expect(runtime.snapshot.workerExited, isTrue);
        } else {
          await expectLater(runtime.listDrafts(), throwsA(_runtimeFault()));
          expect(await quit.requestQuit(), isFalse);
        }
      },
    );
  }

  test(
    'Cancel Quit during scan quarantine allows Quit after late release',
    () async {
      final clock = _ScanClock();
      final fixture = _RuntimeFixture(clock: clock);
      final quit = fixture.quit;
      final runtime = fixture.runtime;
      await fixture.start();
      final scanning = quit.device.scanBle();
      final generation = await fixture.startAtChannel();
      await scanning;
      await _dirty(quit, EditorTarget.draft);

      final prompted = Completer<void>();
      final decide = Completer<LeaveChoice>();
      quit.prompt = ({required unknown}) {
        prompted.complete();
        return decide.future;
      };
      final firstQuit = quit.requestQuit();
      await prompted.future;

      // Let discovery expire while the dialog is open, then withhold positive
      // stop evidence until the release observation has also expired.
      await fixture.quarantine(generation, clock);

      decide.complete(LeaveChoice.continueEditing);
      expect(await firstQuit, isFalse);
      expect(runtime.snapshot.gate, DeviceGateState.quarantined);
      await expectLater(runtime.listDrafts(), throwsA(_runtimeFault()));
      expect(quit.editor.needsDecision, isTrue);

      await fixture.stopped(generation);
      await fixture.waitFree();
      expect(runtime.snapshot.phase, RuntimePhase.ready);
      expect(runtime.snapshot.admissionPaused, isFalse);
      expect(await runtime.listDrafts(), isA<DraftPage>());
      quit.prompt = _discard;
      expect(await quit.requestQuit(), isTrue);
      expect(runtime.snapshot.workerExited, isTrue);
    },
  );

  test('History export can publish after a late BLE scan release', () async {
    final clock = _ScanClock();
    final fixture = _RuntimeFixture(clock: clock);
    final runtime = fixture.runtime;
    final destination = File('${fixture.directory.path}/summary.json');
    final platform = _RecoveryExportPlatform(destination);
    final output = ExportCoordinator(runtime, platform: platform);
    addTearDown(() async {
      output.stop();
      await output.drain();
      output.dispose();
    });
    await fixture.start();
    final scanning = runtime.startBleScan();
    final generation = await fixture.startAtChannel();
    await scanning;

    const selection = HistorySelection();
    final first = output.start(selection);
    await platform.firstPanelOpened.future.timeout(const Duration(seconds: 5));
    final canceled = output.job!;
    await fixture.quarantine(generation, clock);
    await first;
    expect(canceled.canceled, isTrue);
    expect(canceled.writerAdmitted, isFalse);
    await output.start(selection);
    expect(output.job, same(canceled));

    await fixture.stopped(generation);
    await fixture.waitFree();
    await output.start(selection);
    expect(output.job, isNot(same(canceled)));
    expect(output.job!.published, isTrue);
    expect(jsonDecode(await destination.readAsString())['runs'], isEmpty);
  });

  test(
    'Quit started during scan quarantine freezes admission after release',
    () async {
      final clock = _ScanClock();
      final fixture = _RuntimeFixture(clock: clock);
      final runtime = fixture.runtime;
      final quit = fixture.quit;
      await fixture.start();
      final scanning = runtime.startBleScan();
      final generation = await fixture.startAtChannel();
      await scanning;
      await _dirty(quit, EditorTarget.draft);

      await fixture.quarantine(generation, clock);

      final prompted = Completer<void>();
      final decide = Completer<LeaveChoice>();
      quit.prompt = ({required unknown}) {
        prompted.complete();
        return decide.future;
      };
      final quitting = quit.requestQuit();
      try {
        await prompted.future.timeout(const Duration(seconds: 5));
        await fixture.stopped(generation);
        await fixture.waitFree();
        expect(runtime.snapshot.phase, RuntimePhase.ready);
        expect(runtime.ordinaryAdmissionOpen, isFalse);
        expect(runtime.deviceMutationOpen, isFalse);
        await expectLater(runtime.listDrafts(), throwsA(_runtimeFault()));
        await expectLater(runtime.startBleScan(), throwsA(_runtimeFault()));
      } finally {
        decide.complete(LeaveChoice.continueEditing);
        expect(await quitting, isFalse);
      }
      expect(await runtime.listDrafts(), isA<DraftPage>());
      expect(quit.editor.needsDecision, isTrue);
      quit.prompt = _discard;
      expect(await quit.requestQuit(), isTrue);
    },
  );

  for (final target in EditorTarget.values) {
    test(
      'Quit can save dirty $target before quarantined scan release',
      () async {
        final clock = _ScanClock();
        final fixture = _RuntimeFixture(clock: clock);
        final runtime = fixture.runtime;
        final quit = fixture.quit;
        await fixture.start();
        final scanning = runtime.startBleScan();
        final generation = await fixture.startAtChannel();
        await scanning;
        await _dirty(quit, target);
        await fixture.quarantine(generation, clock);

        quit.prompt = ({required unknown}) async => LeaveChoice.save;
        var completed = false;
        final quitting = quit.requestQuit().then((allowed) {
          completed = true;
          return allowed;
        });
        // The coordinator records shutdown intent only after the save succeeds.
        await deviceState(runtime, (snapshot) => snapshot.stopReceived);
        expect(runtime.snapshot.gate, DeviceGateState.quarantined);
        expect(completed, isFalse);
        await fixture.stopped(generation);
        await fixture.waitFree();
        expect(await quitting, isTrue);
        await _verifyStored(fixture.directory, target, true);
      },
    );
  }

  for (final target in EditorTarget.values) {
    for (final choice in LeaveChoice.values) {
      test('healthy scan + dirty $target + quit $choice', () async {
        final fixture = _RuntimeFixture();
        final quit = fixture.quit;
        final runtime = fixture.runtime;
        await fixture.start();
        final scanning = quit.device.scanBle();
        final generation = await fixture.startAtChannel();
        await scanning;
        await _dirty(quit, target);

        final prompted = Completer<void>();
        final decide = Completer<LeaveChoice>();
        var prompts = 0;
        quit.prompt = ({required unknown}) {
          prompts++;
          prompted.complete();
          return decide.future;
        };
        var exited = false;
        final first = quit.requestQuit().then((allowed) {
          exited = true;
          return allowed;
        });
        final shared = quit.requestQuit();
        await prompted.future;
        expect(runtime.snapshot.admissionPaused, isTrue);
        expect(fixture.backend.hasWaitingRequest, isFalse);
        decide.complete(choice);
        Future<bool> finishing = first;
        if (choice == LeaveChoice.continueEditing) {
          expect(await first, isFalse);
          expect(await shared, isFalse);
          expect(runtime.snapshot.admissionPaused, isFalse);
          expect(runtime.snapshot.gate, DeviceGateState.occupied);
          expect(quit.device.bleSnapshot!.phase, BleDiscoveryPhase.scanning);
          expect(fixture.backend.hasWaitingRequest, isFalse);
          await runtime.listDrafts();
          quit.prompt = _discard;
          exited = false;
          finishing = quit.requestQuit().then((allowed) {
            exited = true;
            return allowed;
          });
        }
        final stop = await fixture.stopAtChannel(generation);
        await deviceState(runtime, (snapshot) => snapshot.stopReceived);
        expect(runtime.snapshot.owner, OwnerFact.held);
        expect(runtime.snapshot.gate, DeviceGateState.occupied);
        expect(runtime.snapshot.workerExited, isFalse);
        expect(exited, isFalse);
        stop.reply(_pendingRelease);
        await fixture.stopped(generation, observerSettled: false);
        expect(exited, isFalse);
        await fixture.stopped(generation);
        expect(await finishing, isTrue);
        if (choice != LeaveChoice.continueEditing) expect(await shared, isTrue);
        expect(prompts, 1);
        expect(runtime.pendingCount, 0);
        expect(runtime.openPortCount, 0);
        expect(runtime.snapshot.workerExited, isTrue);
        expect(runtime.snapshot.gate, DeviceGateState.free);
        expect(runtime.snapshot.owner, OwnerFact.released);
        await _verifyStored(
          fixture.directory,
          target,
          choice == LeaveChoice.save,
        );
      });
    }
  }

  for (final lost in [false, true]) {
    test(
      'E05 retired scan switch stays retired after late release, Worker lost=$lost',
      () async {
        final clock = _ScanClock();
        final events = ReceivePort();
        final ready = events.first;
        addTearDown(events.close);
        final fixture = _RuntimeFixture(
          clock: clock,
          entry: _unreportedExit(events.sendPort),
        );
        await fixture.start();
        final control = await ready as SendPort;
        final device = fixture.quit.device;
        device.host.text = 'retained.invalid';
        await device.scanBle();
        final generation = await fixture.startAtChannel();
        device.stopAndSwitch(
          device.switchIdentity!,
          manual: DeviceConnectionMode.tcp,
        );
        final stop = await fixture.stopAtChannel(generation);
        expect(device.switchDestination, 'Manual TCP');
        if (lost) {
          control.send(_FixtureControl.exitUnreported);
          await deviceState(fixture.runtime, (s) => s.workerExited);
          expect(fixture.runtime.snapshot.owner, OwnerFact.unknown);
          expect(device.switchDestination, isNull);
          stop.reply(_released);
          await fixture.stopped(generation);
          await deviceState(
            fixture.runtime,
            (_) =>
                fixture.runtime.bleSnapshot!.phase == BleDiscoveryPhase.frozen,
          );
          expect((await fixture.runtime.shutdown()).canExit, isFalse);
          fixture.verifiedUnreportedExit();
        } else {
          clock.now += BleDiscoveryOwner.releaseBudget;
          stop.reply(_pendingRelease);
          await fixture.stopped(generation, observerSettled: false);
          await deviceState(
            fixture.runtime,
            (s) => s.gate == DeviceGateState.quarantined,
          );
          expect(device.canAccess, isFalse);
          // Scan quarantine projects a fault while the Worker retains the
          // lease. The shared restriction outlives the discarded switch.
          expect(device.snapshot.phase, RuntimePhase.fault);
          expect(device.snapshot.scanQuarantined, isTrue);
          expect(fixture.runtime.retirement.fault, isNull);
          expect(device.restrictionMessage, contains('unconfirmed'));
          expect(device.switchDestination, isNull);
          expect(device.switchIdentity, isNull);
          await fixture.stopped(generation + 1);
          await fixture.runtime.request(const GetStatus());
          expect(device.canAccess, isFalse);
          expect(device.snapshot.scanQuarantined, isTrue);
          await fixture.stopped(generation);
          await fixture.waitFree();
          expect(device.snapshot.scanQuarantined, isFalse);
          expect(device.snapshot.phase, RuntimePhase.ready);
        }
        expect(device.mode, DeviceConnectionMode.ble);
        expect(device.host.text, 'retained.invalid');
        expect(device.switchDestination, isNull);
        expect(fixture.runtime.deviceIntentCount, 0);
        expect(fixture.backend.hasWaitingRequest, isFalse);
      },
    );
  }

  test(
    'loss of the passive BLE stream fences the runtime without a scan',
    () async {
      final fixture = _RuntimeFixture();
      await fixture.start(selectBle: false);
      final runtime = fixture.runtime;
      expect(runtime.retirement.bridgePortCount, 2);
      await fixture.backend.detach();
      expect(runtime.snapshot.error?.host, CoordinationFault.observationFailed);
      expect(runtime.ordinaryAdmissionOpen, isFalse);
      expect(runtime.retirement.canReplace, isFalse);
      expect((await runtime.shutdown()).canExit, isTrue);
      expect(runtime.retirement.canReplace, isTrue);
      expect(runtime.retirement.bridgePortCount, 0);
      expect(fixture.backend.hasWaitingRequest, isFalse);
    },
  );

  test('unreported worker exit independently initiates root scan cleanup', () async {
    final events = ReceivePort();
    final firstEvent = events.first;
    addTearDown(events.close);
    final fixture = _RuntimeFixture(entry: _unreportedExit(events.sendPort));
    final runtime = fixture.runtime;
    await fixture.start();
    final control = await firstEvent as SendPort;
    final accepted = runtime.startBleScan();
    final generation = await fixture.startAtChannel();
    await accepted;
    await fixture.advertise(generation);
    expect(runtime.bleSnapshot!.candidates, hasLength(1));

    control.send(_FixtureControl.exitUnreported);
    final stop = await fixture.stopAtChannel(generation);
    await deviceState(runtime, (snapshot) => snapshot.workerExited);
    expect(runtime.stopIntent, isFalse);
    expect(runtime.snapshot.phase, RuntimePhase.fault);
    expect(runtime.snapshot.owner, OwnerFact.unknown);
    expect(runtime.snapshot.error?.cleanupUnconfirmed, isTrue);
    expect(runtime.bleSnapshot!.candidates, isEmpty);
    final vetoed = await runtime.shutdown();
    expect(vetoed.workerExited, isTrue);
    expect(vetoed.canExit, isFalse);
    expect(runtime.retirement.bridgePortCount, 0);
    expect(runtime.retirement.canReplace, isFalse);

    stop.reply(_released);
    await fixture.stopped(generation);
    await deviceState(
      runtime,
      (_) => runtime.bleSnapshot!.phase == BleDiscoveryPhase.frozen,
    );
    expect((await runtime.shutdown()).resourcesReleased, isFalse);
    expect(runtime.snapshot.owner, OwnerFact.unknown);
    expect(runtime.retirement.canReplace, isFalse);
    // The test worker independently closed its owned database without emitting
    // the release report. Root still has no authoritative SQLite observation.
    final storage = await CoreStorage.open(dataDirectory: fixture.directory);
    await storage.close();
    fixture.verifiedUnreportedExit();
  });

  testWidgets(
    'BLE controls stay passive until Scan and explain default Start refusals',
    (tester) async {
      tester.view.physicalSize = const Size(560, 490);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late final _RuntimeFixture fixture;
      await tester.runAsync(() async {
        fixture = _RuntimeFixture();
        await fixture.start(selectBle: false);
      });
      final runtime = fixture.runtime;
      final device = fixture.quit.device;
      final scan = find.text('Scan');
      final stop = find.text('Stop scan');
      final check = find.widgetWithText(FilledButton, 'Check device');
      final diagnostics = fixture.quit.diagnostics;
      final start = find.widgetWithText(FilledButton, 'Start and record');
      bool enabled(String label) =>
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, label))
              .onPressed !=
          null;
      Future<void> showDevice() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: device)),
        ),
      );
      Future<void> showDiagnostics() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiagnosticsView(
              model: diagnostics,
              profiles: fixture.quit.profiles,
              chooseDevice: showDevice,
            ),
          ),
        ),
      );

      await showDevice();
      expect(fixture.backend.hasWaitingRequest, isFalse);
      await tester.tap(find.text('Connection: USB'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('BLE'));
      await tester.pumpAndSettle();
      expect(find.text('Connection: BLE'), findsOneWidget);
      expect(find.text('Refresh'), findsNothing);
      expect(find.text('Select a port'), findsNothing);
      expect(find.text('Selected Bluetooth device: None'), findsOneWidget);
      expect(tester.widget<FilledButton>(check).onPressed, isNull);
      expect(enabled('Scan'), isTrue);
      expect(enabled('Stop scan'), isFalse);
      await showDiagnostics();
      expect(
        find.text('Scan for and select a BLE Companion on Device.'),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      await showDevice();
      for (final (label, available) in [
        ('Scan', true),
        ('Stop scan', false),
        ('Check device', false),
        ('Cancel check', false),
      ]) {
        await tester.ensureVisible(find.text(label));
        await tester.pump();
        expect(
          tester.getSemantics(find.bySemanticsLabel(label)),
          isSemantics(
            label: label,
            isButton: true,
            hasEnabledState: true,
            isEnabled: available,
            isFocusable: available,
            hasFocusAction: available,
            hasTapAction: available,
          ),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await showDevice();
      expect(device.mode, DeviceConnectionMode.ble);
      expect(fixture.backend.hasWaitingRequest, isFalse);

      final activate = await tester.runAsync(() async {
        await tester.tap(scan);
        return fixture.request('activate');
      });
      await tester.pump();
      expect(find.textContaining('Waiting for Bluetooth'), findsOneWidget);
      expect(enabled('Scan'), isFalse);
      expect(enabled('Stop scan'), isTrue);
      final generation = (await tester.runAsync(() async {
        final generation = await fixture.startAtChannel(activation: activate);
        await fixture.advertise(generation);
        await fixture.backend.emit({
          'type': 'discovery',
          'generation': generation,
          'peripheral': _fixturePeripheral + 1,
          'name': _fixtureName,
          'rssi': -62,
        });
        await fixture.backend.emit({
          'type': 'discovery',
          'generation': generation,
          'peripheral': _fixturePeripheral + 2,
          'name': ' \n ',
        });
        for (
          var index = 3;
          index <= BleDiscoveryOwner.candidateLimit;
          index++
        ) {
          await fixture.backend.emit({
            'type': 'discovery',
            'generation': generation,
            'peripheral': _fixturePeripheral + index,
            'name': 'Candidate $index',
          });
        }
        await fixture.backend.emit({
          'type': 'discovery',
          'generation': generation,
          'peripheral': _fixturePeripheral,
          'name': _fixtureName,
          'rssi': -62,
        });
        return generation;
      }))!;
      await tester.pump();
      final firstName = '$_fixtureName (device 1)';
      final secondName = '$_fixtureName (device 2)';
      final first = '$firstName · -62 dBm';
      final second = '$secondName · -62 dBm';
      expect(find.text('Scanning for Companion devices…'), findsOneWidget);
      expect(find.textContaining('has reached 64 devices'), findsOneWidget);
      expect(device.bleSnapshot!.candidates, hasLength(64));
      expect(find.textContaining('-53 dBm'), findsNothing);
      expect(find.text(first), findsOneWidget);
      expect(find.text(second), findsOneWidget);
      expect(find.text('Unnamed Bluetooth device (device 3)'), findsOneWidget);
      expect(enabled(first), isFalse);

      await tester.runAsync(() async {
        await tester.tap(stop);
        (await fixture.stopAtChannel(generation)).reply(_pendingRelease);
        await fixture.stopped(generation, observerSettled: false);
      });
      await tester.pump();
      expect(
        find.textContaining('Stopping the Bluetooth scan'),
        findsOneWidget,
      );
      expect(enabled('Scan'), isFalse);
      expect(enabled(first), isFalse);
      await tester.runAsync(() async {
        await fixture.stopped(generation);
        await fixture.waitFree();
      });
      await tester.pump();
      expect(find.textContaining('Scan complete.'), findsOneWidget);
      expect(find.text('Selected Bluetooth device: None'), findsOneWidget);
      await tester.ensureVisible(find.text(first));
      await tester.pump();
      expect(find.bySemanticsLabel(first), findsOneWidget);
      await tester.tap(find.text(first));
      await tester.pump();
      expect(find.text('Selected · $first'), findsOneWidget);
      expect(
        find.text('Selected Bluetooth device: $firstName · Scan 1'),
        findsOneWidget,
      );
      expect(
        runtime.resolveBleSelection(device.bleTarget!)!.peripheral,
        _fixturePeripheral,
      );
      final firstToken = device.bleTarget!;
      await tester.tap(find.text('Clear selection'));
      await tester.pump();
      expect(runtime.resolveBleSelection(firstToken), isNull);
      await tester.ensureVisible(find.text(second));
      await tester.tap(find.text(second));
      await tester.pump();
      expect(find.text('Selected · $second'), findsOneWidget);
      expect(
        find.text('Selected Bluetooth device: $secondName · Scan 1'),
        findsOneWidget,
      );
      expect(
        runtime.resolveBleSelection(device.bleTarget!)!.peripheral,
        _fixturePeripheral + 1,
      );
      expect(find.bySemanticsLabel('Selected · $second'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp(
            '$_fixturePeripheral|${RegExp.escape(device.bleTarget!.selectionId)}',
          ),
        ),
        findsNothing,
      );

      await tester.ensureVisible(check);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(check).onPressed, isNotNull);
      await tester.runAsync(() async {
        final refused = Completer<void>();
        void observe() {
          if (!refused.isCompleted &&
              device.checkRequestFailure?.host ==
                  CoordinationFault.commandPathUnverified) {
            refused.complete();
          }
        }

        device.addListener(observe);
        try {
          await tester.tap(check);
          await refused.future.timeout(const Duration(seconds: 5));
          await fixture.waitFree();
        } finally {
          device.removeListener(observe);
        }
      });
      await tester.pump();
      expect(
        find.text(
          'Check could not start because Meshchan could not verify the Companion command path.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Request status observed:'), findsOneWidget);
      expect(find.text('Check target: $secondName · Scan 1'), findsOneWidget);
      expect(runtime.snapshot.deviceCheck, isNull);
      expect(runtime.snapshot.lastDeviceInfo, isNull);
      expect(runtime.snapshot.operation, isNull);
      expect(fixture.backend.hasWaitingRequest, isFalse);

      await showDiagnostics();
      for (final (index, operation) in [
        DiagnosticOperation.ping,
        DiagnosticOperation.respond,
      ].indexed) {
        diagnostics.changeOperation(operation);
        await tester.pump();
        expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
        expect(find.text('Selected connection: BLE'), findsOneWidget);
        await tester.ensureVisible(start);
        await tester.pump();
        await tester.runAsync(() async {
          final refused = Completer<void>();
          void observe() {
            if (!refused.isCompleted &&
                diagnostics.handle?.id == index + 1 &&
                !diagnostics.starting) {
              refused.complete();
            }
          }

          diagnostics.addListener(observe);
          try {
            await tester.tap(start);
            await refused.future.timeout(const Duration(seconds: 5));
          } finally {
            diagnostics.removeListener(observe);
          }
        });
        await tester.pump();
        expect(
          find.textContaining('could not verify the Companion command path'),
          findsOneWidget,
        );
        expect(diagnostics.frozenRequest!.operation, operation);
        expect(diagnostics.attempt, isNull);
        expect(find.textContaining(_fixtureName), findsNothing);
        expect(
          find.textContaining(device.bleTarget!.selectionId),
          findsNothing,
        );
      }
      expect(fixture.backend.hasWaitingRequest, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Bluetooth permission, adapter, and empty scan outcomes explain recovery',
    (tester) async {
      final clock = _ScanClock();
      late final _RuntimeFixture fixture;
      await tester.runAsync(() async {
        fixture = _RuntimeFixture(clock: clock);
        await fixture.start();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: fixture.quit.device)),
        ),
      );
      final scan = find.widgetWithText(TextButton, 'Scan');
      VoidCallback? staleStop;
      for (final (state, authorization, message) in [
        ('unauthorized', 'denied', 'Bluetooth access was denied.'),
        ('unauthorized', 'restricted', 'macOS restricts Bluetooth access.'),
        ('poweredOff', 'allowedAlways', 'Bluetooth is off.'),
        ('unsupported', 'allowedAlways', 'Bluetooth is unavailable'),
      ]) {
        await tester.runAsync(() async {
          await tester.tap(scan);
          final activation = await fixture.request('activate');
          await tester.pump();
          staleStop ??= tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Stop scan'))
              .onPressed!;
          activation.reply({
            ..._ready,
            'state': state,
            'authorization': authorization,
          });
          await fixture.waitFree();
        });
        await tester.pump();
        expect(find.textContaining(message), findsOneWidget);
        expect(tester.widget<TextButton>(scan).onPressed, isNotNull);
        expect(fixture.backend.hasWaitingRequest, isFalse);
      }

      final generation = (await tester.runAsync(() async {
        await tester.tap(scan);
        return fixture.startAtChannel();
      }))!;
      staleStop!();
      expect(
        fixture.quit.device.bleSnapshot!.phase,
        BleDiscoveryPhase.scanning,
      );
      await tester.runAsync(() => fixture.quarantine(generation, clock));
      await tester.pump();
      expect(
        find.textContaining('Bluetooth scan release is unconfirmed.'),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(scan).onPressed, isNull);
      await tester.runAsync(() async {
        await fixture.stopped(generation);
        await fixture.waitFree();
      });
      await tester.pump();
      expect(
        find.text('No Companion devices found. Choose Scan to try again.'),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(scan).onPressed, isNotNull);
      expect(fixture.backend.hasWaitingRequest, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('shutdown before directory resolution remains fully passive', () async {
    final resolving = Completer<String>();
    final called = Completer<void>();
    final backend = FakeBleBackend();
    final runtime = RuntimeController(
      resolveDirectory: () {
        called.complete();
        return resolving.future;
      },
      bleDiscovery: BleDiscoveryOwner(backend),
    );
    final startup = runtime.start();
    await called.future;
    final closing = runtime.shutdown();
    resolving.complete('/unused-scan-fixture');
    await startup;
    final outcome = await closing;
    expect(outcome.canExit, isTrue);
    expect(outcome.workerWasSpawned, isFalse);
    expect(runtime.openPortCount, 0);
    expect(backend.hasWaitingRequest, isFalse);
    await backend.detach();
  });
}

class _RuntimeFixture {
  _RuntimeFixture({
    void Function(WorkerBootstrap)? entry,
    BleDiscoveryClock? clock,
  }) {
    runtime = RuntimeController(
      resolveDirectory: () async => directory.path,
      bleDiscovery: BleDiscoveryOwner(backend, clock: clock),
      entry: entry ?? runtimeWorkerEntry,
    );
    quit = DraftQuitCoordinator(runtime);
    addTearDown(() async {
      quit.disposeEditors();
      final closing = runtime.shutdown();
      // Reclaim the owned fixture if an earlier assertion interrupted a script.
      // Passing tests already observed normal release before reaching teardown.
      if (_activeGeneration case final generation?) {
        await stopped(generation);
      }
      if ((await closing).canExit || _unreportedExitVerified) {
        await backend.detach();
        directory.deleteSync(recursive: true);
      }
    });
  }

  final directory = Directory.systemTemp.createTempSync(
    'meshchan-ble-runtime-',
  );
  final backend = FakeBleBackend();
  late final RuntimeController runtime;
  late final DraftQuitCoordinator quit;
  int? _activeGeneration;
  bool _unreportedExitVerified = false;

  void verifiedUnreportedExit() {
    _activeGeneration = null;
    _unreportedExitVerified = true;
  }

  Future<void> start({bool selectBle = true}) async {
    await runtime.start();
    expect(runtime.snapshot.phase, RuntimePhase.ready);
    if (selectBle) quit.device.selectMode(DeviceConnectionMode.ble);
  }

  Future<FakeBleRequest> request(String method) async {
    final call = await backend.nextRequest().timeout(
      const Duration(seconds: 5),
    );
    expect(call.call.method, method);
    return call;
  }

  Future<int> startAtChannel({FakeBleRequest? activation}) async {
    (activation ?? await request('activate')).reply(_ready);
    final start = await request('scanStart');
    final arguments = start.call.arguments as Map;
    final generation = arguments['generation'] as int;
    expect(generation, isPositive);
    expect(arguments['services'], ['6E400001-B5A3-F393-E0A9-E50E24DCCA9E']);
    _activeGeneration = generation;
    start.reply();
    return generation;
  }

  Future<FakeBleRequest> stopAtChannel(int generation) async {
    final stop = await request('scanStop');
    expect(stop.call.arguments, {'version': 1, 'generation': generation});
    return stop;
  }

  Future<void> quarantine(int generation, _ScanClock clock) async {
    clock.now += BleDiscoveryOwner.scanBudget;
    await advertise(generation);
    final stop = await stopAtChannel(generation);
    clock.now += BleDiscoveryOwner.releaseBudget;
    stop.reply(_pendingRelease);
    await stopped(generation, observerSettled: false);
    await deviceState(
      runtime,
      (snapshot) => snapshot.gate == DeviceGateState.quarantined,
    );
  }

  Future<void> waitFree() async {
    await deviceState(
      runtime,
      (snapshot) => snapshot.gate == DeviceGateState.free,
    );
    _activeGeneration = null;
  }

  Future<void> advertise(int generation) => backend.emit({
    'type': 'discovery',
    'generation': generation,
    'peripheral': _fixturePeripheral,
    'name': _fixtureName,
    'rssi': -53,
  });

  Future<void> stopped(int generation, {bool observerSettled = true}) =>
      backend.emit({
        'type': 'scanStopped',
        'generation': generation,
        'stopped': true,
        'observerSettled': observerSettled,
      });
}

final class _ScanClock implements BleDiscoveryClock {
  @override
  Duration now = Duration.zero;

  @override
  Timer schedule(Duration delay, void Function() wake) => Timer(delay, wake);
}

final class _RecoveryExportPlatform implements ExportPlatform {
  _RecoveryExportPlatform(this.destination);

  final File destination;
  final firstPanelOpened = Completer<void>();
  final _firstChoice = Completer<String?>();

  @override
  Future<String?> choose(int job, String suggestedName) async {
    if (firstPanelOpened.isCompleted) return destination.path;
    firstPanelOpened.complete();
    return _firstChoice.future;
  }

  @override
  Future<void> cancelPanel(int job) async {
    if (!_firstChoice.isCompleted) _firstChoice.complete(null);
  }

  @override
  Future<void> publish(int job, String staging, String target) async {
    await File(staging).rename(target);
  }
}

enum _FixtureControl { grant, exitUnreported, deliverOpen, releaseShutdown }

void Function(WorkerBootstrap) _holdShutdown(SendPort observer) => (bootstrap) {
  final commands = ReceivePort();
  final ordered = ReceivePort();
  final replies = ReceivePort();
  final root = bootstrap.bleBridge!;
  final held = <RequestEnvelope>[];
  BleBridgeOpen? queuedOpen;
  var sawOpenReply = false;
  ordered.listen((message) {
    if (message is BleBridgeOpen) {
      queuedOpen = message;
      observer.send(message);
    } else {
      root.ordered.send(message);
    }
  });
  replies.listen((message) {
    if (message is BleBridgePreflightResult) {
      observer.send(sawOpenReply);
    } else {
      sawOpenReply = true;
      queuedOpen!.replies.send(message);
    }
  });
  final dispatcher = WorkerDispatcher(
    WorkerBootstrap(
      bootstrap.generation,
      bootstrap.directory,
      bootstrap.events,
      fixtureWrites: bootstrap.fixtureWrites,
      bleBridge: BleBridgeEndpoint(
        runtime: root.runtime,
        ordered: ordered.sendPort,
        control: root.control,
      ),
    ),
    send: bootstrap.events.send,
    bleEvidence: const _QuitEvidence(),
    finish: () {
      ordered.close();
      replies.close();
      commands.close();
    },
  );
  var holding = true;
  commands.listen((message) {
    if (message == _FixtureControl.deliverOpen) {
      final open = queuedOpen!;
      root.ordered.send(
        BleBridgeOpen(
          grant: open.grant,
          attempt: open.attempt,
          request: open.request,
          sequence: open.sequence,
          cutoff: open.cutoff,
          evidenceCutoff: open.evidenceCutoff,
          replies: replies.sendPort,
        ),
      );
      final scope = open.grant.scope;
      root.ordered.send(
        BleBridgePreflight(
          scope: BleBridgeScope(
            runtime: scope.runtime,
            lease: scope.lease,
            start: scope.start,
            kind: scope.kind,
            preflight: scope.preflight + 1,
          ),
          target: open.grant.target,
          cutoff: open.cutoff,
          reply: replies.sendPort,
        ),
      );
    } else if (message == _FixtureControl.releaseShutdown) {
      holding = false;
      for (final request in held) {
        dispatcher.receive(request);
      }
    } else if (holding &&
        message is RequestEnvelope &&
        (message.request is StopRuntime ||
            message.request is ShutdownRuntime)) {
      held.add(message);
    } else {
      dispatcher.receive(message);
    }
  });
  observer.send(commands.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
};

final class _QuitEvidence implements BlePathEvidenceProvider {
  const _QuitEvidence();

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) =>
      BlePathQuiescence(
        runtime: request.runtime,
        target: request.target,
        path: request.path,
        observedAt: request.now,
        validUntil: request.now + const Duration(minutes: 1),
      );
}

void Function(WorkerBootstrap) _holdScanGrant(SendPort observer) =>
    (bootstrap) {
      final commands = ReceivePort();
      BleScanGranted? held;
      final dispatcher = WorkerDispatcher(
        bootstrap,
        send: (event) {
          if (event is BleScanGranted) {
            held = event;
            observer.send(event);
          } else {
            bootstrap.events.send(event);
          }
        },
        finish: commands.close,
      );
      commands.listen((message) {
        if (message == _FixtureControl.grant) {
          bootstrap.events.send(held!);
          held = null;
        } else {
          dispatcher.receive(message);
        }
      });
      observer.send(commands.sendPort);
      bootstrap.events.send(
        WorkerHello(bootstrap.generation, commands.sendPort),
      );
      dispatcher.start();
    };

void _hideDecisionRejection(WorkerBootstrap bootstrap) {
  final commands = ReceivePort();
  int? beginId;
  final dispatcher = WorkerDispatcher(
    bootstrap,
    send: (event) {
      if (event is RequestReply && event.id == beginId && event.error != null) {
        bootstrap.events.send(
          RequestReply(
            event.generation,
            event.id,
            error: const RuntimeFault(host: CoordinationFault.requestUnknown),
          ),
        );
      } else {
        bootstrap.events.send(event);
      }
    },
    finish: commands.close,
  );
  commands.listen((message) {
    if (message is RequestEnvelope && message.request is BeginDraftDecision) {
      beginId = message.id;
    }
    dispatcher.receive(message);
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
}

void Function(WorkerBootstrap) _unreportedExit(SendPort observer) =>
    (bootstrap) {
      final commands = ReceivePort();
      late final CoreStorage storage;
      final dispatcher = WorkerDispatcher(
        bootstrap,
        send: bootstrap.events.send,
        finish: commands.close,
        openStorage: (directory) async =>
            storage = await CoreStorage.open(dataDirectory: directory),
      );
      commands.listen((message) async {
        if (message == _FixtureControl.exitUnreported) {
          // Reclaim this fixture independently, then exercise the actual onExit
          // path with no worker release acknowledgement or gate settlement.
          await storage.close();
          Isolate.exit();
        }
        dispatcher.receive(message);
      });
      observer.send(commands.sendPort);
      bootstrap.events.send(
        WorkerHello(bootstrap.generation, commands.sendPort),
      );
      dispatcher.start();
    };

Future<void> _dirty(DraftQuitCoordinator quit, EditorTarget target) async {
  quit.auxiliaryActive = target != EditorTarget.draft;
  switch (target) {
    case EditorTarget.draft:
      await quit.editor.newDraft(_discard);
      quit.editor.body.text = 'saved while scanning';
    case EditorTarget.profile:
      await quit.profiles.newProfile(_discard);
      quit.profiles.form.load(
        fixtureProfile(DiagnosticOperation.send).parameters,
      );
      quit.profiles.name.text = 'saved while scanning';
    case EditorTarget.settings:
      await quit.profiles.openSettings(_discard);
      quit.profiles.history.text = '1234';
  }
}

Future<void> _verifyStored(
  Directory directory,
  EditorTarget target,
  bool saved,
) async {
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    final drafts = (await storage.drafts.list()).items;
    expect(drafts, hasLength(saved && target == EditorTarget.draft ? 1 : 0));
    if (drafts.isNotEmpty) {
      expect(drafts.single.body, 'saved while scanning');
      expect(drafts.single.revision, 1);
    }
    final profiles = (await storage.profiles.list()).items;
    expect(
      profiles,
      hasLength(saved && target == EditorTarget.profile ? 1 : 0),
    );
    if (profiles.isNotEmpty) {
      expect(profiles.single.name, 'saved while scanning');
    }
    expect(
      (await storage.settings.read()).diagnosticHistoryLimit,
      saved && target == EditorTarget.settings ? 1234 : 1000,
    );
    expect((await storage.history.query()).items, isEmpty);
  } finally {
    await storage.close();
  }
}
