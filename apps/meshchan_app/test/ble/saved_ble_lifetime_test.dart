import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;

import '../../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../../tool/device_scenario.dart' show deviceState;
import '../support/connection_worker.dart';

final class _Session {
  final dir = Directory.systemTemp.createTempSync('ble-lifetime-');
  final events = ReceivePort();
  late final messages = StreamIterator(events);
  late final backend = CompanionFixtureBackend(dir);
  late final runtime = RuntimeController(
    resolveDirectory: () async => dir.path,
    bleDiscovery: BleDiscoveryOwner(backend),
    entry: connectionWorker(events.sendPort),
    deadline: const Duration(seconds: 3),
  );
  late final session = runtime.connections;
  late final device = DeviceModel(runtime);
  late final SendPort control;
  late final SavedConnection row;
  late final BleCandidateId candidate;

  Future<Object?> next() async {
    expect(await messages.moveNext(), isTrue);
    return messages.current;
  }

  Future<void> start() async {
    await runtime.start();
    control = await next() as SendPort;
    addTearDown(() async {
      control.send(ConnectionAction.proceed);
      device.dispose();
      final result = await runtime.shutdown();
      await messages.cancel();
      events.close();
      await backend.dispose();
      await dir.delete(recursive: true);
      expect(result.canExit, isTrue);
      expect(backend.attempts, isEmpty);
    });
    final saved = await session.save(
      BleConnectionContent(name: 'BLE lifetime'),
    );
    await session.read(saved.id);
    row = session.candidate!;
    await device.scanBle();
    await backend.scanning.future;
    device.stopBleScan();
    await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
    candidate = device.bleSnapshot!.candidates.single.id;
  }

  Future<BleTarget> select() async {
    await device.confirm(row, bleRow: candidate);
    expect(device.selectedSource!.id, row.id);
    return device.selectedTarget! as BleTarget;
  }
}

void main() {
  for (final failure in [
    BleDiscoveryFailure.bluetoothOff,
    BleDiscoveryFailure.authorizationDenied,
    BleDiscoveryFailure.adapterReset,
    BleDiscoveryFailure.mappingLost,
  ]) {
    test(
      'BLE-07 $failure and late events never restore a saved token',
      () async {
        final f = _Session();
        await f.start();
        final target = await f.select();
        final scope = f.runtime.resolveBleSelection(target)!;
        final backend = f.backend;
        if (failure == BleDiscoveryFailure.mappingLost) {
          f.runtime.invalidateBleMapping(scope);
        } else {
          backend.publish(
            BleAdapterChanged(
              backend.nextSequence(),
              switch (failure) {
                BleDiscoveryFailure.bluetoothOff => BleAdapterState.poweredOff,
                BleDiscoveryFailure.adapterReset => BleAdapterState.resetting,
                _ => BleAdapterState.unauthorized,
              },
              failure == BleDiscoveryFailure.authorizationDenied
                  ? BleAuthorization.denied
                  : BleAuthorization.allowedAlways,
            ),
          );
        }
        expect(f.device.selectedTarget, isNull);
        expect(f.device.bleSnapshot!.failure, failure);
        backend.publish(
          BleAdapterChanged(
            backend.nextSequence(),
            BleAdapterState.poweredOn,
            BleAuthorization.allowedAlways,
          ),
        );
        backend.publish(
          BleDiscovery(
            backend.nextSequence(),
            generation: scope.scanGeneration,
            peripheral: scope.peripheral,
          ),
        );
        backend.publish(
          BleScanStopped(
            backend.nextSequence(),
            scope.scanGeneration,
            const BleScanStop(stopped: true, observerSettled: true),
          ),
        );
        await f.device.confirm(f.row, bleRow: f.candidate);
        expect((await f.session.lastUsed()).id, f.row.id);
        expect(f.device.bleSnapshot!.candidates, isEmpty);
        expect(f.runtime.resolveBleSelection(target), isNull);
        expect(f.device.selectedSource, isNull);
        expect(f.device.canCheck, isFalse);
        expect(f.session.phase, ConnectionPhase.invalidated);
      },
    );
  }

  for (final change in ['reopen', 'rename', 'type', 'other', 'mode']) {
    test('BLE-07 $change requires a fresh saved scan', () async {
      final f = _Session();
      await f.start();
      final target = await f.select();
      final id = f.row.id;
      switch (change) {
        case 'mode':
          f.device.selectMode(DeviceConnectionMode.tcp);
          expect(f.runtime.resolveBleSelection(target), isNull);
          f.device.selectMode(DeviceConnectionMode.ble);
          expect(f.device.selectedTarget, isNull);
          await f.session.read(id);
        case 'reopen':
          await f.session.read(id);
        case 'rename':
          await f.session.save(BleConnectionContent(name: 'Changed'), id: id);
        case 'type':
          await f.session.save(
            TcpConnectionContent(
              name: 'Changed',
              host: 'fixture.invalid',
              port: 1234,
            ),
            id: id,
          );
        case 'other':
          final other = await f.session.save(
            BleConnectionContent(name: 'Other'),
          );
          await f.session.read(other.id);
      }
      expect(f.session.currentScan, isFalse);
      await f.device.confirm(f.row, bleRow: f.candidate);
      await f.device.confirm(f.session.candidate!, bleRow: f.candidate);
      expect(f.runtime.resolveBleSelection(target), isNull);
      expect(f.device.selectedTarget, isNull);
      expect(f.device.selectedSource, isNull);
      expect((await f.session.lastUsed()).id, id);
      expect(f.session.phase, ConnectionPhase.pending);
    });
  }

  test(
    'USE-03 failed BLE confirmation retires the unpublished token',
    () async {
      final f = _Session();
      await f.start();
      f.control.send(ConnectionAction.holdCommit);
      final pending = f.device.confirm(f.row, bleRow: f.candidate);
      expect(await f.next(), 'waiting');
      final token = f.runtime.bleTarget!;
      expect(f.device.selectedTarget, isNull);
      f.control.send(ConnectionAction.fail);
      await pending;
      expect(f.session.failure?.core, CoreErrorCode.storageWriteFailed);
      expect((await f.session.lastUsed()).id, isNull);
      expect(f.runtime.resolveBleSelection(token), isNull);
      expect(await f.select(), isNot(token));
    },
  );

  for (final delete in [false, true]) {
    for (final outcome in ['failed', 'invalidated', 'unknown']) {
      test('USE-03 BLE mutation $outcome delete=$delete', () async {
        final f = _Session();
        await f.start();
        final target = await f.select();
        final source = f.device.selectedSource;
        final unknown = outcome == 'unknown';
        f.control.send(
          unknown ? ConnectionAction.holdReply : ConnectionAction.holdChange,
        );
        final mutation = delete
            ? f.session.delete(f.row.id)
            : f.session.save(
                BleConnectionContent(name: 'Changed'),
                id: f.row.id,
              );
        expect(f.device.selectedTarget, isNull);
        final settled = expectLater(mutation, throwsA(isA<RuntimeFault>()));
        expect(await f.next(), unknown ? 'held' : 'waiting');
        if (outcome == 'invalidated') {
          f.runtime.invalidateBleMapping(
            f.runtime.resolveBleSelection(target)!,
          );
        }
        if (!unknown) f.control.send(ConnectionAction.fail);
        await settled;
        if (unknown) {
          f.control.send(ConnectionAction.deliver);
          expect((await f.runtime.shutdown()).canExit, isTrue);
          final db = await CoreStorage.open(dataDirectory: f.dir);
          try {
            expect(
              (await db.connections.lastUsed()).id,
              delete ? null : f.row.id,
            );
            expect(
              (await db.connections.restore())?.content.name,
              delete ? null : 'Changed',
            );
          } finally {
            await db.close();
          }
        } else {
          expect((await f.session.lastUsed()).id, f.row.id);
        }
        final resume = outcome == 'failed';
        expect(f.device.selectedTarget, resume ? target : null);
        expect(f.device.selectedSource, resume ? source : null);
        if (unknown) expect(f.session.phase, ConnectionPhase.unknown);
      });
    }
  }
}
