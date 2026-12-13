import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;

import '../../tool/ble_bridge_process.dart';
import '../../tool/ble_recorded_peer.dart';
import '../../tool/ble_recorded_storage.dart';
import '../support/connection_ui.dart';
import '../support/connection_worker.dart';

const _name = '  BLE_UI_PRIVATE 🌲  ';
const _hint = '  临窗\n📻  ';
const _advert = 'DISCOVERY_ONLY_FIXTURE';

// Observe the actual saved-use and Prepare envelopes without replacing
// admission, the transport factories, or the real worker's storage.
void Function(WorkerBootstrap) _observe(SendPort observer, bool controlled) =>
    (bootstrap) {
      final replies = ReceivePort(), commands = ReceivePort();
      final root = bootstrap.bleBridge!;
      final ordered = ReceivePort();
      ordered.listen((message) {
        if (message is BleBridgeOpen) observer.send(message.attempt);
        root.ordered.send(message);
      });
      replies.listen((event) {
        if (event is WorkerHello) {
          commands.listen((message) {
            if (message is RequestEnvelope &&
                (message.request is RestoreConnection ||
                    message.request is ConfirmConnection ||
                    message.request is PrepareBleStart ||
                    message.request is CommitBleStart)) {
              observer.send(message);
            }
            event.commands.send(message);
            if (message is ReleaseAcknowledged) {
              ordered.close();
              commands.close();
              replies.close();
            }
          });
          bootstrap.events.send(
            WorkerHello(event.generation, commands.sendPort),
          );
        } else {
          bootstrap.events.send(event);
        }
      });
      final run = controlled
          ? companionFixtureWorker(observer)
          : runtimeWorkerEntry;
      run(
        WorkerBootstrap(
          bootstrap.generation,
          bootstrap.directory,
          replies.sendPort,
          bleBridge: BleBridgeEndpoint(
            runtime: root.runtime,
            ordered: ordered.sendPort,
            control: root.control,
          ),
        ),
      );
    };

Directory _dir(WidgetTester tester) {
  tester.view.physicalSize = const Size(1100, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('saved-ble-ui-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

final class _App {
  _App(this.tester, this.dir);
  final WidgetTester tester;
  final Directory dir;
  late final CompanionFixtureBackend backend;
  late final RuntimeController runtime;
  late final ui = ConnectionUi(tester, runtime);
  late final device = ui.quit.device;
  late final diagnostics = ui.quit.diagnostics;
  late final session = runtime.connections;
  late final editor = device.connectionEditor;
  final events = <Object>[];
  Iterable<RequestEnvelope> get requests => events.whereType<RequestEnvelope>();
  late final SendPort control;
  BleDiscoverySnapshot get scan => runtime.bleSnapshot!;
  BleTarget get target => device.selectedTarget! as BleTarget;
  LocalId get id => session.candidate!.id;
  Finder row(int index) => find.byKey(ObjectKey(scan.candidates[index].id));
  VoidCallback? callback(int index) => tester
      .widget<TextButton>(
        find.descendant(of: row(index), matching: find.byType(TextButton)),
      )
      .onPressed;

  Future<void> start({
    BleRecordedPeer? peer,
    bool controlled = false,
    bool failRestore = false,
  }) async {
    await tester.runAsync(() async {
      final port = ReceivePort();
      port.listen((dynamic message) => events.add(message as Object));
      backend = peer == null
          ? CompanionFixtureBackend(dir, sameNamePeers: true)
          : recordedBackend(dir, peer);
      runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: peer == null
            ? connectionWorker(port.sendPort)
            : _observe(port.sendPort, controlled),
        bleDiscovery: BleDiscoveryOwner(backend),
      );
      addTearDown(() async {
        if (peer == null && events.isNotEmpty) {
          (events.first as SendPort).send(ConnectionAction.proceed);
        }
        await runtime.shutdown();
        await backend.dispose();
        port.close();
      });
      await runtime.start();
    });
    if (peer == null) {
      await ui.until(() => events.isNotEmpty);
      control = events.first as SendPort;
      if (failRestore) control.send(ConnectionAction.holdRestore);
    }
    await ui.mount(waitForRestore: !failRestore);
    if (failRestore) {
      await wait('held');
      control.send(ConnectionAction.deliverReadFailure);
      await idle();
    }
    expect(backend.nativeCalls, 0);
    expect(device.selectedBleLabel, isNull);
    expect(scan.candidates, isEmpty);
    blocked();
  }

  void blocked() {
    expect(device.selectedTarget, isNull);
    expect(device.selectedSource, isNull);
    expect(device.canCheck, isFalse);
    expect(diagnostics.canStart, isFalse);
  }

  Future<void> pointer(LocalId? value) async {
    expect((await tester.runAsync(session.lastUsed))!.id, value);
  }

  Future<void> idle() => ui.until(
    () => !editor.pending && !editor.loading && runtime.pendingCount == 0,
  );
  Future<void> wait(String event) => ui.until(() => events.remove(event));

  Future<void> offline() async {
    control.send(ConnectionAction.counts);
    await ui.until(() => events.length == 2);
    // No serial enumeration or transport factory (including TCP).
    expect(events.removeLast(), [0, 0]);
    expect(backend.nativeCalls, 0);
    expect(backend.attempts, isEmpty);
    blocked();
  }

  Future<LocalId> create({String? hint = _hint}) async {
    await ui.tap('new');
    await ui.type('BLE');
    await ui.enter('name', _name);
    if (hint != null) await ui.enter('hint', hint);
    await ui.tap('save');
    await idle();
    final saved = session.page!.items.singleWhere((r) => r.id == editor.saved);
    expect((saved.content as BleConnectionContent).hint, hint);
    return saved.id;
  }

  Future<void> open(LocalId key) async {
    await ui.tap('open', key);
    await ui.until(
      () =>
          session.candidate?.id == key &&
          session.phase == ConnectionPhase.pending,
    );
    expect(device.mode, DeviceConnectionMode.ble);
    blocked();
  }

  Future<void> delete(LocalId key) async {
    await ui.tap('delete', key);
    await tester.pumpAndSettle();
    await ui.tap('confirm-delete');
    await tester.pumpAndSettle();
    await idle();
    expect(session.page!.items.map((row) => row.id), isNot(contains(key)));
  }

  void advertise(int generation, {String name = _advert}) {
    backend.publish(
      BleDiscovery(
        backend.nextSequence(),
        generation: generation,
        peripheral: 1,
        peerIdentity: '79EAA38B-0CD2-4F81-A478-DF9789FD378D',
        name: name,
        rssi: -27,
      ),
    );
  }

  Future<void> freeze({bool empty = false}) async {
    final old = scan.scanNumber;
    final previous = runtime.bleTarget;
    backend.suppressResults = empty;
    await ui.click(find.text('Scan'));
    await ui.until(
      () => scan.scanNumber != old && scan.phase == BleDiscoveryPhase.scanning,
    );
    blocked();
    expect(device.selectedBleLabel, isNull);
    if (previous != null) expect(runtime.resolveBleSelection(previous), isNull);
    final number = scan.scanNumber!;
    if (old != null) {
      expect(number, greaterThan(old));
      advertise(old, name: 'STALE_ADVERTISEMENT');
      backend.publish(
        BleScanStopped(
          backend.nextSequence(),
          old,
          const BleScanStop(stopped: true, observerSettled: true),
        ),
      );
      await tester.pump();
      expect(scan.phase, BleDiscoveryPhase.scanning);
    }
    if (!empty) {
      await ui.until(() => scan.candidates.isNotEmpty);
      expect(callback(0), isNull);
      final first = scan.candidates.first.id;
      advertise(number);
      await tester.pump();
      expect(scan.candidates.first.id, same(first));
      expect(scan.candidates.first.rssi, -27);
    }
    await ui.click(find.text('Stop scan'));
    await ui.until(() => device.canSelectBle);
    expect(scan.phase, BleDiscoveryPhase.frozen);
    expect(scan.scanNumber, number);
    expect(session.currentScan, isTrue);
    expect(runtime.snapshot.gate, DeviceGateState.free);
    expect(
      scan.candidates,
      hasLength(
        empty
            ? 0
            : backend.sameNamePeers
            ? 2
            : 1,
      ),
    );
    expect(find.textContaining('STALE_ADVERTISEMENT'), findsNothing);
    expect(find.textContaining('Choose Scan, then click'), findsNothing);
    if (empty) {
      expect(find.textContaining('No Companion devices found'), findsOneWidget);
      expect(device.canScanBle, isTrue);
    } else {
      expect(
        find.text('Scan complete. Select a Bluetooth device.'),
        findsOneWidget,
      );
      expect(scan.candidates.map((c) => c.name), everyElement(_advert));
    }
    blocked();
  }

  Future<BleTarget> select([int index = 0]) async {
    final count = backend.nativeCalls;
    await ui.click(row(index));
    await ui.until(() => session.phase == ConnectionPhase.confirmed);
    final scope = runtime.resolveBleSelection(target)!;
    expect(
      (scope.runtimeGeneration, scope.scanGeneration, scope.peripheral),
      (runtime.generation, scan.scanNumber, index + 1),
    );
    expect(device.selectedBleCandidate, same(scan.candidates[index].id));
    expect(device.selectedSource?.id, id);
    expect(device.canCheck && diagnostics.canStart, isTrue);
    expect(backend.nativeCalls, count);
    expect(find.textContaining(target.selectionId), findsNothing);
    expect(find.textContaining('79EAA38B'), findsNothing);
    await pointer(id);
    return target;
  }

  Future<BleTarget> prepare() async {
    await start();
    await open(await create());
    await freeze();
    return select();
  }

  Future<void> close(
    LocalId? expected, {
    int runs = 0,
    int attempts = 0,
  }) async {
    await ui.close();
    expect(backend.eventsObserved, isFalse);
    expect(backend.attempts, hasLength(attempts));
    expect(backend.hasConnectionResources, isFalse);
    await tester.runAsync(() async {
      final storage = await CoreStorage.open(dataDirectory: dir);
      try {
        expect((await storage.connections.lastUsed()).id, expected);
        expect((await storage.history.query()).items, hasLength(runs));
      } finally {
        await storage.close();
      }
    });
  }

  Future<void> invoke(
    String profile, {
    required bool ping,
    required bool allowed,
  }) async {
    final selected = target;
    final source = device.selectedSource!;
    final confirmation = requests.lastWhere(
      (e) => e.request is ConfirmConnection,
    );
    expect(source, (
      generation: runtime.generation,
      id: id,
      request: confirmation.id,
    ));
    expect((confirmation.request as ConfirmConnection).target, selected);
    final calls = backend.nativeCalls;
    expect(runtime.resolveBleSelection(selected), isNotNull);
    expect(runtime.snapshot.gate, DeviceGateState.free);
    if (ping) {
      await ui.click(find.text('Diagnostics').first);
      await ui.until(() => find.text('Start and record').evaluate().isNotEmpty);
      expect(
        find.text('Saved connection · Selected for this session'),
        findsOneWidget,
      );
      await tester.runAsync(() => diagnostics.select(profile));
      diagnostics.mode = ContentMode.hex;
      diagnostics.content.text = fixturePingHex;
      await tester.pump();
      await ui.click(find.text('Preview parameters'));
      await ui.until(() => diagnostics.result != null);
      expect(
        diagnostics.result!.parameters.operation,
        DiagnosticOperation.ping,
      );
      expect(diagnostics.canStart, isTrue);
      await ui.click(find.text('Start and record'));
    } else {
      expect(device.options!.valid, isTrue);
      expect(device.canCheck, isTrue);
      await ui.click(find.text('Check device'));
    }
    await ui.until(
      () =>
          requests.any((event) => event.request is PrepareBleStart) &&
          !diagnostics.starting &&
          !device.starting &&
          device.canAccess,
    );
    final start = requests
        .map((e) => e.request)
        .whereType<PrepareBleStart>()
        .single
        .start;
    expect(start.validInputs, isTrue);
    expect(
      (start.id, start.target, start.source),
      (ping ? diagnostics.handle!.id : device.handle!.id, selected, source),
    );
    expect(
      start,
      ping ? isA<StartRecordedDiagnostic>() : isA<StartDeviceCheck>(),
    );
    final fault = ping ? diagnostics.actionFailure : device.checkRequestFailure;
    expect(events.whereType<int>(), allowed ? [1] : isEmpty);
    if (allowed) {
      expect(fault, isNull);
      final native = backend.attempts.single;
      expect(native.registeredRunsAtCreate, ping ? 1 : 0);
      expect(native.retired, isTrue);
      if (ping) {
        expect(runtime.snapshot.deviceCheck, isNull);
        expect(diagnostics.attempt!.resourcesReleased, isTrue);
        expect(find.textContaining('Round trip succeeded: true'), findsWidgets);
      } else {
        expect(device.checkAttempt!.released, isTrue);
        expect(device.checkAttempt!.info!.target, selected);
        expect(
          find.text('Check succeeded. Device information received.'),
          findsOneWidget,
        );
      }
    } else {
      expect(fault?.host, CoordinationFault.commandPathUnverified);
      for (final marker in [
        _name,
        _hint,
        _advert,
        id.value,
        selected.selectionId,
      ]) {
        expect(fault.toString(), isNot(contains(marker)));
      }
      expect(
        find.textContaining('could not verify the Companion command path'),
        findsOneWidget,
      );
      expect(
        requests.map((e) => e.request).whereType<CommitBleStart>(),
        isEmpty,
      );
      expect(runtime.snapshot.operation, isNull);
      expect(runtime.snapshot.deviceCheck, isNull);
      expect(backend.attempts, isEmpty);
      expect(backend.nativeCalls, calls);
    }
    events.removeWhere(
      (e) => e is RequestEnvelope && e.request is PrepareBleStart,
    );
    if (ping) {
      await ui.click(find.text('Device').first);
      await ui.until(
        () =>
            find.text('Scan').evaluate().isNotEmpty &&
            runtime.pendingCount == 0,
      );
    }
    expect(target, selected);
    expect(device.selectedSource, source);
    expect(runtime.resolveBleSelection(selected), isNotNull);
    await pointer(id);
  }
}

void main() {
  testWidgets(
    'USE-00 failed restore leaves the BLE pointer available for retry',
    (tester) async {
      final app = _App(tester, _dir(tester));
      await app.prepare();
      final id = app.id;
      await app.close(id);
      final next = _App(tester, app.dir);
      await next.start(failRestore: true);
      expect(next.session.candidate, isNull);
      expect(next.session.failure?.core, CoreErrorCode.storageReadFailed);
      expect(
        find.textContaining('Could not load a saved connection'),
        findsOneWidget,
      );
      await next.pointer(id);
      await next.open(id);
      expect(find.textContaining(_hint), findsWidgets);
      await next.offline();
      await next.close(id);
    },
  );

  for (final index in [0, 1]) {
    testWidgets(
      'BLE-05 same-name click maps only row ${index + 1} and rejects stale callbacks',
      (tester) async {
        final app = _App(tester, _dir(tester));
        await app.start();
        await app.open(await app.create(hint: _advert));
        await app.freeze();
        await app.pointer(null);
        final click = app.callback(index)!;
        final original = await app.select(index);
        click();
        await app.idle();
        expect(app.target, original);
        final clear = tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Clear selection'),
            )
            .onPressed!;
        final replacement = await app.select(1 - index);
        expect(app.runtime.resolveBleSelection(original), isNull);
        click();
        clear();
        await app.idle();
        expect(app.target, replacement);
        await app.ui.click(find.text('Clear selection'));
        click();
        await app.idle();
        app.blocked();
        expect(app.runtime.resolveBleSelection(replacement), isNull);
        final sameScan = await app.select(index);
        expect(sameScan, isNot(original));
        final old = app.callback(1 - index)!;
        await app.freeze();
        old();
        await app.idle();
        app.blocked();
        expect(await app.select(1 - index), isNot(replacement));
        app.control.send(ConnectionAction.usbCounts);
        await app.ui.until(() => app.events.length == 2);
        expect(app.events.last, (
          enumerations: 0,
          confirmations: 4,
          commits: 4,
          records: 0,
        ));
        await app.close(app.id);
      },
    );
  }

  for (final selected in [false, true]) {
    testWidgets('BLE-06 empty scan and explicit retry, selected=$selected', (
      tester,
    ) async {
      final app = _App(tester, _dir(tester));
      await app.start();
      await app.open(await app.create());
      if (selected) {
        await app.freeze();
        await app.select();
      }
      await app.freeze(empty: true);
      expect(find.textContaining(_advert), findsNothing);
      await app.pointer(selected ? app.id : null);
      await app.freeze();
      await app.pointer(selected ? app.id : null);
      await app.select();
      await app.close(app.id);
    });
  }

  testWidgets(
    'BLE-03 failed write and held retry publish only after acknowledgment',
    (tester) async {
      final app = _App(tester, _dir(tester));
      await app.start();
      await app.open(await app.create());
      await app.freeze();
      app.control.send(ConnectionAction.holdCommit);
      await app.ui.click(app.row(0));
      await app.wait('waiting');
      final failed = app.runtime.bleTarget!;
      app.blocked();
      app.control.send(ConnectionAction.fail);
      await app.idle();
      expect(app.runtime.resolveBleSelection(failed), isNull);
      expect(find.textContaining('The local update failed'), findsOneWidget);
      await app.pointer(null);
      app.blocked();
      app.control.send(ConnectionAction.holdReply);
      await app.ui.click(app.row(1));
      await app.wait('held');
      final pending = app.runtime.bleTarget!;
      expect(app.session.phase, ConnectionPhase.confirming);
      expect(find.text('Confirming selection…'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Check device'),
            )
            .onPressed,
        isNull,
      );
      await app.ui.click(find.text('Diagnostics').first);
      await app.ui.until(
        () => find.text('Start and record').evaluate().isNotEmpty,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Start and record'),
            )
            .onPressed,
        isNull,
      );
      app.blocked();
      await app.pointer(app.id);
      app.control.send(ConnectionAction.deliver);
      await app.idle();
      expect(app.target, pending);
      expect(app.device.selectedSource?.id, app.id);
      expect(app.diagnostics.canStart, isTrue);
      await app.close(app.id);
    },
  );

  testWidgets(
    'USE-01 manual selection and offline Save leave the BLE pointer unchanged',
    (tester) async {
      final app = _App(tester, _dir(tester));
      final saved = await app.prepare();
      final id = app.id;
      final manual = find.byKey(const ValueKey('use-manual'));
      await app.ui.click(manual);
      await app.idle();
      expect(app.runtime.resolveBleSelection(saved), isNull);
      await app.freeze();
      final oldClick = app.callback(0)!;
      await app.ui.click(app.row(1));
      final temporary = app.target;
      expect(app.device.selectedSource, isNull);
      final created = await app.create(hint: null);
      expect(app.target, temporary);
      expect(app.device.selectedSource, isNull);
      await app.pointer(id);
      await app.open(created);
      expect(app.runtime.resolveBleSelection(temporary), isNull);
      expect(find.textContaining(_advert), findsNothing);
      await app.ui.click(manual);
      oldClick();
      await app.idle();
      app.blocked();
      await app.ui.click(app.row(0));
      expect(app.target, isNot(temporary));
      expect(app.device.selectedSource, isNull);
      final manualTarget = app.target;
      await app.ui.click(app.row(0));
      expect(app.target, isNot(manualTarget));
      expect(app.runtime.resolveBleSelection(manualTarget), isNull);
      await app.close(id);
      final next = _App(tester, app.dir);
      await next.start();
      expect(next.id, id);
      await next.close(id);
    },
  );

  testWidgets(
    'BLE-04 and USE-02 delete only matching candidates and pointers',
    (tester) async {
      final app = _App(tester, _dir(tester));
      final selected = await app.prepare();
      final used = app.id;
      final other = await app.create(hint: null);
      await app.delete(other);
      expect(app.target, selected);
      await app.pointer(used);
      final pending = await app.create(hint: null);
      await app.open(pending);
      await app.delete(pending);
      expect(app.session.candidate, isNull);
      await app.pointer(used);
      final remaining = await app.create(hint: null);
      await app.open(remaining);
      await app.delete(used);
      expect(app.id, remaining);
      app.blocked();
      await app.close(null);
      final next = _App(tester, app.dir);
      await next.start();
      expect(next.session.page!.items.single.id, remaining);
      expect(next.session.candidate, isNull);
      await next.close(null);
    },
  );

  testWidgets(
    'BLE-01 and USE-00 restore an off-page hint once without discovery',
    (tester) async {
      final app = _App(tester, _dir(tester));
      await app.start();
      for (var i = 0; i < 4; i++) {
        await app.create();
      }
      if (app.editor.pageNumber == 1) await app.ui.tap('next');
      await app.ui.until(() => app.session.page?.items.length == 1);
      final id = app.session.page!.items.single.id;
      await app.ui.tap('edit', id);
      await app.ui.enter('name', 'Updated');
      await app.ui.tap('save');
      await app.idle();
      await app.open(id);
      await app.offline();
      await app.freeze();
      final calls = app.backend.nativeCalls;
      await app.ui.click(find.text('Diagnostics').first);
      await app.ui.until(
        () => find.text('Start and record').evaluate().isNotEmpty,
      );
      expect(
        find.text(
          'Select a Bluetooth device from the completed scan on Device.',
        ),
        findsOneWidget,
      );
      app.blocked();
      await app.ui.click(find.text('Device').first);
      await app.idle();
      expect(app.backend.nativeCalls, calls);
      await app.select();
      await app.close(id);
      final next = _App(tester, app.dir);
      await next.start();
      expect(next.id, id);
      expect(next.session.page!.items.map((r) => r.id), isNot(contains(id)));
      expect(find.textContaining('Saved connection: Updated'), findsWidgets);
      expect(find.textContaining(_hint), findsWidgets);
      await next.ui.click(find.text('Diagnostics').first);
      await next.ui.until(
        () => find.text('Start and record').evaluate().isNotEmpty,
      );
      await next.ui.click(find.text('Device').first);
      await next.idle();
      await next.offline();
      await next.close(id);
      expect(next.backend.nativeCalls, 0);
    },
  );

  for (final mode in [null, RecordedPeerMode.check, RecordedPeerMode.ping]) {
    testWidgets(
      'Saved BLE controls use a fresh source for ${mode?.name ?? 'ordinary refusal'}',
      (tester) async {
        final dir = _dir(tester);
        final profiles = (await tester.runAsync(
          () => seedRecordedPresets(dir),
        ))!;
        final profile = profiles[DiagnosticOperation.ping]!;
        final controlled = mode != null;
        final first = _App(tester, dir);
        await first.start(peer: BleRecordedPeer([]));
        await first.open(await first.create());
        final id = first.id;
        late BleTarget old;
        for (var i = 0; i < (controlled ? 1 : 2); i++) {
          await first.freeze();
          old = await first.select();
          if (!controlled) {
            await first.invoke(profile, ping: false, allowed: false);
            await first.invoke(profile, ping: true, allowed: false);
          }
        }
        await first.close(id);
        expect(first.runtime.resolveBleSelection(old), isNull);
        final next = _App(tester, dir);
        final peer = BleRecordedPeer([?mode]);
        await next.start(peer: peer, controlled: controlled);
        expect(next.id, id);
        expect(next.device.mode, DeviceConnectionMode.ble);
        expect(find.textContaining(_hint), findsWidgets);
        expect(find.textContaining(_advert), findsNothing);
        expect(next.runtime.resolveBleSelection(old), isNull);
        await next.freeze();
        expect(await next.select(), isNot(old));
        if (mode != RecordedPeerMode.ping) {
          await next.invoke(profile, ping: false, allowed: controlled);
        }
        if (mode != RecordedPeerMode.check) {
          await next.invoke(profile, ping: true, allowed: controlled);
        }
        if (mode == RecordedPeerMode.ping) {
          expect(peer.attempts.single.receivedPing, 1);
        }
        expect(
          next.requests.where((r) => r.request is RestoreConnection),
          hasLength(1),
        );
        await next.close(
          id,
          runs: mode == RecordedPeerMode.ping ? 1 : 0,
          attempts: controlled ? 1 : 0,
        );
      },
    );
  }
}
