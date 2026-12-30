import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show CompanionTransportKind, TcpTarget, UsbSerialTarget;
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../tool/device_fixture.dart';
import '../tool/device_scenario.dart';
import '../tool/profile_fixture.dart';
import 'support/manual_deadline_clock.dart';

void _retryEntry(WorkerBootstrap boot) {
  final commands = ReceivePort();
  final worker = WorkerDispatcher(
    boot,
    send: boot.events.send,
    finish: commands.close,
    bleClock: ManualDeadlineClock(),
    createCheckTransport: (target) => TcpTransport(
      target as TcpTarget,
      resolver: (_) async => throw const TemporaryLookupFailure(),
    ),
  );
  commands.listen(worker.receive);
  boot.events.send(WorkerHello(boot.generation, commands.sendPort));
  worker.start();
}

void main() {
  for (final useHandle in [false, true]) {
    test('reused Check ID cannot block Quit, useHandle=$useHandle', () async {
      final dir = Directory.systemTemp.createTempSync('meshchan-check-id-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final port = ReceivePort();
      addTearDown(port.close);
      final runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: deviceFixtureEntry(port.sendPort),
        deadline: const Duration(seconds: 3),
      );
      await runtime.start();
      final worker = await port.first as DeviceFixtureReady;
      final original = TcpTarget(host: 'owned.invalid', port: 5000);
      final other = TcpTarget(host: 'owned.invalid', port: 5001);
      const options = DeviceCheckOptions();
      await runtime.request(StartDeviceCheck(1, original, options));
      worker.commands.send(DeviceFixtureControl.release);
      await deviceState(runtime, (s) => s.deviceCheck?.gateReleased == true);

      await expectLater(
        useHandle
            ? runtime.startDeviceCheck(other, options).accepted
            : runtime.request(StartDeviceCheck(1, other, options)),
        throwsA(
          isA<RuntimeFault>().having(
            (fault) => fault.host,
            'host',
            CoordinationFault.invalidState,
          ),
        ),
      );
      expect(runtime.snapshot.deviceCheck?.target, original);
      expect((await runtime.shutdown()).canExit, isTrue);
      expect(runtime.retirement.canReplace, isTrue);
    });
  }

  test('Quit retires retries before a connection prompt and Continue cannot restore them', () async {
    final dir = Directory.systemTemp.createTempSync('meshchan-retry-quit-');
    final runtime = RuntimeController(
      resolveDirectory: () async => dir.path,
      entry: _retryEntry,
    );
    final quit = DraftQuitCoordinator(runtime);
    addTearDown(() async {
      await runtime.shutdown();
      quit.disposeEditors();
      dir.deleteSync(recursive: true);
    });
    await runtime.start();
    final device = quit.device;
    device.selectMode(DeviceConnectionMode.tcp);
    device.host.text = 'owned.invalid';
    device.port.text = '434';
    Future<DeviceCheckKey> start() async {
      device.setRetryTemporaryDns(true);
      await device.check();
      final key = device.handle!.key;
      await deviceState(
        runtime,
        (s) => s.retry?.id == key.id && s.retry?.waiting != null,
      );
      return key;
    }

    final first = await start();
    await runtime.cancelDeviceCheck(first);
    await runtime.cancelDeviceCheck(first);
    expect(runtime.snapshot.retry?.end, RetryEnd.canceled);
    final second = await start();
    expect(second.id, isNot(first.id));
    await rejects(runtime.cancelDeviceCheck(first));
    final stale = (generation: second.generation - 1, id: second.id);
    await rejects(runtime.cancelDeviceCheck(stale));
    await rejects(
      runtime.request(CancelDeviceCheck(stale.generation, stale.id)),
    );
    runtime.retireCheckRetry(key: first);
    runtime.retireCheckRetry(key: stale);
    expect(runtime.snapshot.retry?.active, isTrue);
    expect(runtime.deviceMutationOpen, isFalse);
    await rejects(runtime.refreshDevicePorts(1));
    final editor = device.connectionEditor;
    editor.begin(CompanionTransportKind.tcp);
    editor.name.text = 'New';
    final prompted = Completer<void>();
    final decision = Completer<LeaveChoice>();
    quit.prompt = ({required unknown}) {
      prompted.complete();
      return decision.future;
    };
    final closing = quit.requestQuit();
    expect(identical(closing, quit.requestQuit()), isTrue);
    await prompted.future;
    await deviceState(runtime, (s) => s.retry?.end == RetryEnd.revoked);
    expect(runtime.snapshot.admissionPaused, isFalse);
    expect(runtime.ordinaryAdmissionOpen, isTrue);
    expect(runtime.deviceMutationOpen, isFalse);
    final target = TcpTarget(host: 'owned.invalid', port: 434);
    for (final request in [
      const RefreshDevicePorts(2),
      StartDeviceCheck(3, target, const DeviceCheckOptions()),
      StartRecordedDiagnostic(3, target, PingParameterRequest()),
    ]) {
      await expectLater(
        runtime.request(request),
        throwsA(
          isA<RuntimeFault>().having(
            (fault) => fault.host,
            'device barrier',
            CoordinationFault.stopped,
          ),
        ),
      );
    }
    decision.complete(LeaveChoice.continueEditing);
    expect(await closing, isFalse);
    expect(runtime.snapshot.retry?.end, RetryEnd.revoked);
    expect(runtime.snapshot.retry?.child, 1);
    expect(device.retryTemporaryDns, isFalse);
    expect(device.canCheckAgain, isTrue);
    await start();
    quit.prompt = ({required unknown}) async => LeaveChoice.discard;
    expect(await quit.requestQuit(), isTrue);
    expect(runtime.openPortCount, 0);
    expect(runtime.pendingCount, 0);
  });
  for (final choice in LeaveChoice.values) {
    test(
      'E05 Quit during Check cleanup clears the destination: $choice',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'meshchan-switch-quit-',
        );
        final port = ReceivePort();
        final ready = port.first;
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: deviceFixtureEntry(port.sendPort),
        );
        final quit = DraftQuitCoordinator(runtime);
        await runtime.start();
        final commands = ((await ready) as DeviceFixtureReady).commands;
        port.close();
        addTearDown(() async {
          commands.send(DeviceFixtureControl.release);
          await runtime.shutdown();
          quit.disposeEditors();
          dir.deleteSync(recursive: true);
        });
        Future<LeaveChoice> discard({required bool unknown}) async =>
            LeaveChoice.discard;
        await quit.editor.newDraft(discard);
        quit.editor.body.text = 'Pending edit';
        final device = quit.device;
        device.selectMode(DeviceConnectionMode.tcp);
        device.host.text = 'owned.invalid';
        device.port.text = '5000';
        await device.check();
        await deviceState(runtime, (s) => s.deviceCheck?.info != null);
        final observed = runtime.snapshot.deviceCheck!.resultObservedAt;
        device.stopAndSwitch(
          device.switchIdentity!,
          manual: DeviceConnectionMode.usb,
        );
        expect(device.switchDestination, 'Manual USB');
        quit.prompt = ({required unknown}) async => choice;
        final closing = quit.requestQuit();
        expect(device.switchDestination, isNull);
        if (choice == LeaveChoice.continueEditing) {
          expect(await closing, isFalse);
          expect(quit.editor.body.text, 'Pending edit');
          expect(device.mode, DeviceConnectionMode.tcp);
          quit.prompt = discard;
        }
        final closed = choice == LeaveChoice.continueEditing
            ? quit.requestQuit()
            : closing;
        await deviceState(runtime, (s) => s.stopReceived);
        expect(runtime.snapshot.deviceCheck!.released, isFalse);
        commands.send(DeviceFixtureControl.release);
        expect(await closed, isTrue);
        expect(runtime.snapshot.deviceCheck!.resultObservedAt, observed);
        expect(device.switchDestination, isNull);
        final store = await CoreStorage.open(dataDirectory: dir);
        try {
          expect(
            (await store.drafts.list()).items.length,
            choice == LeaveChoice.save ? 1 : 0,
          );
          expect((await store.history.query()).items, isEmpty);
        } finally {
          await store.close();
        }
      },
    );
  }
  for (final target in EditorTarget.values) {
    for (final choice in LeaveChoice.values) {
      test('occupied check + dirty $target + quit $choice', () async {
        final dir = Directory.systemTemp.createTempSync(
          'meshchan-device-quit-',
        );
        final port = ReceivePort();
        final ready = port.first;
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: deviceFixtureEntry(port.sendPort),
        );
        await runtime.start();
        final commands = ((await ready) as DeviceFixtureReady).commands;
        port.close();
        final handle = runtime.startDeviceCheck(
          target == EditorTarget.draft
              ? TcpTarget(host: 'Relay.Example.', port: 5000)
              : UsbSerialTarget(portPath: 'A'),
          const DeviceCheckOptions(),
        );
        await handle.accepted;
        await deviceState(runtime, (s) => s.deviceCheck?.info != null);
        final quit = DraftQuitCoordinator(runtime)
          ..auxiliaryActive = target != EditorTarget.draft;
        Future<LeaveChoice> discard({required bool unknown}) async =>
            LeaveChoice.discard;
        if (target == EditorTarget.draft) {
          await quit.editor.newDraft(discard);
          quit.editor.body.text = 'saved during check';
        } else if (target == EditorTarget.profile) {
          await quit.profiles.newProfile(discard);
          quit.profiles.form.load(
            fixtureProfile(DiagnosticOperation.send).parameters,
          );
          quit.profiles.name.text = 'saved during check';
        } else {
          await quit.profiles.openSettings(discard);
          quit.profiles.history.text = '1234';
        }
        final prompted = Completer<void>();
        var prompts = 0;
        quit.prompt = ({required unknown}) async {
          prompts++;
          if (!prompted.isCompleted) prompted.complete();
          return choice;
        };
        final a = quit.requestQuit(), b = quit.requestQuit();
        await prompted.future;
        if (choice == LeaveChoice.continueEditing) {
          expect(await a, false);
          expect(await b, false);
          expect(runtime.snapshot.gate, DeviceGateState.occupied);
          expect(runtime.snapshot.admissionPaused, false);
          await runtime.listDrafts();
          quit.prompt = discard;
          final finishing = quit.requestQuit();
          commands.send(DeviceFixtureControl.release);
          expect(await finishing, true);
        } else {
          await deviceState(runtime, (s) => s.stopReceived);
          expect(runtime.snapshot.owner, OwnerFact.held);
          expect(runtime.snapshot.deviceCheck!.released, false);
          commands.send(DeviceFixtureControl.release);
          expect(await a, true);
          expect(await b, true);
        }
        expect(prompts, 1);
        expect(runtime.pendingCount, 0);
        expect(runtime.openPortCount, 0);
        quit.disposeEditors();
        final storage = await CoreStorage.open(dataDirectory: dir);
        final saved = choice == LeaveChoice.save;
        if (target == EditorTarget.draft) {
          expect((await storage.drafts.list()).items.length, saved ? 1 : 0);
        }
        if (target == EditorTarget.profile) {
          expect((await storage.profiles.list()).items.length, saved ? 1 : 0);
        }
        if (target == EditorTarget.settings) {
          expect(
            (await storage.settings.read()).diagnosticHistoryLimit,
            saved ? 1234 : 1000,
          );
        }
        expect((await storage.history.query()).items, isEmpty);
        await storage.close();
        dir.deleteSync(recursive: true);
      });
    }
  }
  test('pending profile create A, edit B, occupied check and quit Save retain one ID', () async {
    final dir = Directory.systemTemp.createTempSync('meshchan-device-create-');
    final port = ReceivePort();
    final ready = Completer<DeviceFixtureReady>(),
        committed = Completer<void>();
    final subscription = port.listen((v) {
      if (v is DeviceFixtureReady) ready.complete(v);
      if (v is DeviceFixtureFact) committed.complete();
    });
    final runtime = RuntimeController(
      resolveDirectory: () async => dir.path,
      entry: deviceFixtureEntry(port.sendPort, holdProfileCreate: true),
    );
    await runtime.start();
    final commands = (await ready.future).commands;
    await runtime
        .startDeviceCheck(
          UsbSerialTarget(portPath: 'A'),
          const DeviceCheckOptions(),
        )
        .accepted;
    await deviceState(runtime, (s) => s.deviceCheck?.info != null);
    final quit = DraftQuitCoordinator(runtime)..auxiliaryActive = true;
    await quit.profiles.newProfile(
      ({required unknown}) async => LeaveChoice.discard,
    );
    quit.profiles.form.load(
      fixtureProfile(DiagnosticOperation.send).parameters,
    );
    quit.profiles.name.text = 'A';
    final saving = quit.profiles.save();
    await committed.future;
    quit.profiles.name.text = 'B';
    quit.prompt = ({required unknown}) async => LeaveChoice.save;
    final exiting = quit.requestQuit();
    commands.send(DeviceFixtureControl.releaseProfileAck);
    expect(await saving, true);
    await deviceState(runtime, (s) => s.stopReceived);
    commands.send(DeviceFixtureControl.release);
    expect(await exiting, true);
    quit.disposeEditors();
    await subscription.cancel();
    port.close();
    final storage = await CoreStorage.open(dataDirectory: dir);
    final profiles = (await storage.profiles.list()).items;
    expect(profiles.length, 1);
    expect(profiles.single.name, 'B');
    await storage.close();
    dir.deleteSync(recursive: true);
  });
  test(
    'lost TCP Start ACK retains info and cleanup; late release closes normally',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'meshchan-device-unknown-',
      );
      final port = ReceivePort(), ready = Completer<DeviceFixtureReady>();
      final subscription = port.listen(
        (v) => ready.complete(v as DeviceFixtureReady),
      );
      final runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: deviceFixtureEntry(port.sendPort, delayAck: true),
        deadline: const Duration(seconds: 2),
      );
      await runtime.start();
      final commands = (await ready.future).commands;
      final target = TcpTarget(host: 'Relay.Example.', port: 5000);
      const options = DeviceCheckOptions(requestSeconds: 7);
      final handle = runtime.startDeviceCheck(target, options);
      final rejected = expectLater(
        handle.accepted,
        throwsA(isA<RuntimeFault>()),
      );
      await deviceState(runtime, (s) => s.deviceCheck?.info != null);
      final info = runtime.snapshot.lastDeviceInfo;
      await rejected;
      expect(runtime.snapshot.phase, RuntimePhase.fault);
      expect(runtime.snapshot.lastDeviceInfo!.observedAt, info!.observedAt);
      expect(runtime.snapshot.lastDeviceInfo!.target, target);
      expect(runtime.snapshot.deviceCheck!.options.requestSeconds, 7);
      expect(
        runtime.snapshot.deviceCheck!.sessionCleanup,
        DeviceCleanup.pending,
      );
      commands.send(DeviceFixtureControl.release);
      await deviceState(runtime, (s) => s.deviceCheck?.released == true);
      expect(runtime.snapshot.phase, RuntimePhase.fault);
      expect(runtime.snapshot.admissionPaused, true);
      expect(runtime.snapshot.lastDeviceInfo!.observedAt, info.observedAt);
      expect((await runtime.shutdown()).canExit, true);
      await subscription.cancel();
      port.close();
      dir.deleteSync(recursive: true);
    },
  );

  test('a host fault before dispatch preserves the cause of a queued Check rejection', () async {
    final runtime = RuntimeController(
      resolveDirectory: () async => throw StateError('Worker must not start.'),
    );
    addTearDown(runtime.shutdown);
    final check = runtime.startDeviceCheck(
      TcpTarget(host: 'device.example', port: 5000),
      const DeviceCheckOptions(),
    );
    final rejected = expectLater(
      check.accepted,
      throwsA(
        isA<RuntimeFault>().having(
          (fault) => fault.host,
          'host',
          CoordinationFault.observationFailed,
        ),
      ),
    );
    runtime.reportHostFailure();
    await rejected;
    expect(runtime.snapshot.deviceCheck, isNull);
  });

  test(
    'a startup timeout refuses a queued Check before worker dispatch',
    () async {
      final directory = Completer<String>();
      final runtime = RuntimeController(
        resolveDirectory: () => directory.future,
        deadline: const Duration(milliseconds: 100),
      );
      final starting = runtime.start();
      addTearDown(() async {
        directory.complete('/unused');
        await starting;
        final outcome = await runtime.shutdown();
        expect(outcome.canExit, isTrue);
        expect(outcome.workerWasSpawned, isFalse);
      });
      final check = runtime.startDeviceCheck(
        TcpTarget(host: 'device.example', port: 5000),
        const DeviceCheckOptions(),
      );

      await expectLater(
        check.accepted,
        throwsA(
          isA<RuntimeFault>().having(
            (fault) => fault.host,
            'Check fault',
            CoordinationFault.checkDispatchTimeout,
          ),
        ),
      );
      expect(runtime.snapshot.error?.host, CoordinationFault.requestUnknown);
      expect(runtime.snapshot.deviceCheck, isNull);
    },
  );

  for (final mode in [DeviceConnectionMode.usb, DeviceConnectionMode.tcp]) {
    testWidgets(
      'a fault during ${mode.name.toUpperCase()} Check acknowledgment preserves its result',
      (tester) async {
        final (runtime, model, commands) = (await tester.runAsync(() async {
          final directory = await Directory.systemTemp.createTemp(
            'meshchan-check-ack-',
          );
          final port = ReceivePort();
          final ready = port.first;
          final runtime = RuntimeController(
            resolveDirectory: () async => directory.path,
            entry: deviceFixtureEntry(port.sendPort, delayAck: true),
          );
          final model = DeviceModel(runtime);
          SendPort? commands;
          addTearDown(() async {
            model.dispose();
            commands?.send(DeviceFixtureControl.release);
            expect((await runtime.shutdown()).canExit, isTrue);
            port.close();
            await directory.delete(recursive: true);
          });
          await runtime.start();
          commands = ((await ready) as DeviceFixtureReady).commands;
          model.selectMode(mode);
          if (mode == DeviceConnectionMode.usb) {
            await model.refresh();
            model.select(model.ports.first.path);
          } else {
            model.host.text = 'device.example';
            model.port.text = '5000';
          }
          return (runtime, model, commands);
        }))!;
        final (start, info) = (await tester.runAsync(() async {
          final start = model.check();
          await deviceState(runtime, (s) => s.deviceCheck?.info != null);
          return (start, model.checkAttempt!.info!);
        }))!;
        expect(model.starting, isTrue);
        expect(model.checkAttempt?.sessionCleanup, DeviceCleanup.pending);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: DeviceView(model: model)),
          ),
        );

        runtime.reportHostFailure();
        await tester.runAsync(() async => start);
        await tester.pump();
        expect(find.textContaining('Check could not start'), findsNothing);
        expect(
          find.textContaining('The Check start acknowledgment is unknown.'),
          findsOneWidget,
        );
        expect(find.text('Last successful device information'), findsOneWidget);
        expect(
          model.checkRequestFailure?.host,
          CoordinationFault.requestUnknown,
        );
        expect(
          runtime.snapshot.error?.host,
          CoordinationFault.observationFailed,
        );
        expect(model.checkAttempt?.info?.observedAt, info.observedAt);

        await tester.runAsync(() async {
          commands.send(DeviceFixtureControl.release);
          await deviceState(
            runtime,
            (s) => s.deviceCheck?.gateReleased == true,
          );
        });
        await tester.pump();
        expect(find.text('Last successful device information'), findsOneWidget);
        expect(model.checkAttempt?.info?.observedAt, info.observedAt);
      },
    );
  }

  test('Quit observation times out while TCP cleanup owns the gate', () async {
    final dir = Directory.systemTemp.createTempSync('meshchan-tcp-quit-');
    final port = ReceivePort();
    final ready = port.first;
    final runtime = RuntimeController(
      resolveDirectory: () async => dir.path,
      entry: deviceFixtureEntry(port.sendPort),
      deadline: const Duration(seconds: 2),
    );
    SendPort? commands;
    try {
      await runtime.start();
      commands = ((await ready.timeout(
        const Duration(seconds: 10),
      )) as DeviceFixtureReady).commands;
      await runtime
          .startDeviceCheck(
            TcpTarget(host: 'Relay.Example.', port: 5000),
            const DeviceCheckOptions(),
          )
          .accepted;
      await deviceState(
        runtime,
        (s) =>
            s.deviceCheck?.info != null &&
            s.deviceCheck!.sessionCleanup == DeviceCleanup.pending,
      );
      final firstQuit = runtime.shutdown();
      await deviceState(runtime, (s) => s.stopReceived);
      final initial = await firstQuit;
      expect(initial.canExit, isFalse);
      expect(initial.resourcesReleased, isFalse);
      expect(initial.workerExited, isFalse);
      expect(runtime.snapshot.error?.host, CoordinationFault.requestUnknown);
      expect(runtime.snapshot.gate, DeviceGateState.occupied);
      expect(runtime.snapshot.deviceCheck!.released, isFalse);
      expect(runtime.openPortCount, greaterThan(0));
      commands.send(DeviceFixtureControl.release);
      await deviceState(runtime, (s) => s.workerExited);
      final later = await runtime.shutdown();
      expect(later.canExit, isTrue);
      expect(later.resourcesReleased, isTrue);
      expect(later.workerExited, isTrue);
      expect(initial.canExit, isFalse);
      expect(runtime.snapshot.gate, DeviceGateState.free);
      expect(runtime.pendingCount, 0);
      expect(runtime.openPortCount, 0);
      final reopened = await CoreStorage.open(dataDirectory: dir);
      try {
        expect((await reopened.history.query()).items, isEmpty);
      } finally {
        await reopened.close();
      }
    } finally {
      commands?.send(DeviceFixtureControl.release);
      await runtime.shutdown();
      port.close();
      dir.deleteSync(recursive: true);
    }
  });
}
