import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';

import '../../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../../tool/device_scenario.dart' show deviceState;
import '../support/connection_barrier.dart';

enum _Race { beforeCommit, afterCommit, delayedWithdrawal }

enum _Signal { boundary, resume, heldWithdrawal, deliverWithdrawal }

void main() {
  test(
    'Opening saved TCP retires a manual BLE token before returning to BLE',
    () async {
      final directory = await Directory.systemTemp.createTemp('ble-manual-');
      final backend = CompanionFixtureBackend(directory);
      final runtime = RuntimeController(
        resolveDirectory: () async => directory.path,
        bleDiscovery: BleDiscoveryOwner(backend),
      );
      final device = DeviceModel(runtime);
      addTearDown(() async {
        device.dispose();
        await runtime.shutdown();
        await backend.dispose();
        await directory.delete(recursive: true);
      });
      await runtime.start();
      final tcp = await runtime.connections.save(
        TcpConnectionContent(
          name: 'Saved',
          host: 'fixture.invalid',
          port: 4321,
        ),
      );
      device.selectMode(DeviceConnectionMode.ble);
      await device.scanBle();
      await backend.scanning.future;
      device.stopBleScan();
      await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
      final row = device.bleSnapshot!.candidates.single.id;
      final manual = device.selectBle(row)!;
      expect(device.selectedTarget, manual);
      await runtime.connections.read(tcp.id);
      expect(device.mode, DeviceConnectionMode.tcp);
      device.selectMode(DeviceConnectionMode.ble);
      expect(device.mode, DeviceConnectionMode.ble);
      expect(device.selectedTarget, isNull);
      expect(runtime.resolveBleSelection(manual), isNull);
      expect(device.selectedBleCandidate, isNull);
      final fresh = device.selectBle(row)!;
      expect(fresh, isNot(manual));
      expect(device.selectedTarget, fresh);
      expect((await runtime.connections.lastUsed()).id, isNull);
      expect(backend.attempts, isEmpty);
    },
  );

  for (final race in _Race.values) {
    test('BLE invalidation during saved confirmation: ${race.name}', () async {
      final directory = await Directory.systemTemp.createTemp('ble-withdraw-');
      addTearDown(() => directory.delete(recursive: true));
      final events = ReceivePort();
      final messages = StreamIterator(events);
      Future<Object?> next() async {
        expect(await messages.moveNext(), isTrue);
        return messages.current;
      }

      final backend = CompanionFixtureBackend(directory);
      final runtime = RuntimeController(
        resolveDirectory: () async => directory.path,
        bleDiscovery: BleDiscoveryOwner(backend),
        entry: _worker(events.sendPort, race),
      );
      final device = DeviceModel(runtime);
      final diagnostics = DiagnosticsModel(runtime, device);
      late final LocalId expected;
      SendPort? control;
      try {
        await runtime.start();
        control = await next() as SendPort;
        final connections = runtime.connections;
        final a = await connections.save(
          TcpConnectionContent(
            name: 'Prior',
            host: 'prior.invalid',
            port: 4321,
          ),
        );
        await connections.read(a.id);
        await connections.confirmTcp();
        final b = await connections.save(BleConnectionContent(name: 'Pending'));
        await connections.read(b.id);
        expect(backend.nativeCalls, 0);
        await device.scanBle();
        await backend.scanning.future;
        device.stopBleScan();
        await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
        final count = backend.nativeCalls;
        final confirmation = connections.confirmBle(
          device.bleSnapshot!.candidates.single.id,
        );
        final canceled = race == _Race.beforeCommit;
        expected = canceled ? a.id : b.id;
        final settled = expectLater(
          confirmation,
          canceled
              ? throwsA(
                  isA<RuntimeFault>().having(
                    (e) => e.core,
                    'rollback',
                    CoreErrorCode.conflict,
                  ),
                )
              : completes,
        );
        expect(await next(), _Signal.boundary);
        expect(connections.phase, ConnectionPhase.confirming);
        final target = runtime.bleTarget!;
        runtime.invalidateBleMapping(runtime.resolveBleSelection(target)!);
        expect(runtime.resolveBleSelection(target), isNull);
        expect(device.selectedTarget, isNull);
        expect(await next(), switch (race) {
          _Race.beforeCommit => WithdrawalOrder.beforeCommit,
          _Race.afterCommit => WithdrawalOrder.committed,
          _Race.delayedWithdrawal => _Signal.heldWithdrawal,
        });
        expect(connections.phase, ConnectionPhase.invalidated);
        control.send(_Signal.resume);
        await settled;
        expect(connections.phase, ConnectionPhase.invalidated);
        expect(connections.target, isNull);
        expect(connections.source, isNull);
        expect(device.canCheck, isFalse);
        expect(diagnostics.canStart, isFalse);
        await device.check();
        await diagnostics.startDiagnostic();
        expect(device.handle, isNull);
        expect(diagnostics.handle, isNull);
        expect(backend.nativeCalls, count);
        expect(backend.attempts, isEmpty);
        if (race == _Race.delayedWithdrawal) {
          control.send(_Signal.deliverWithdrawal);
          expect(await next(), WithdrawalOrder.committed);
        }
      } finally {
        control?.send(_Signal.resume);
        control?.send(_Signal.deliverWithdrawal);
        diagnostics.dispose();
        device.dispose();
        expect((await runtime.shutdown()).canExit, isTrue);
        await messages.cancel();
        events.close();
        await backend.dispose();
      }

      final reopened = RuntimeController(
        resolveDirectory: () async => directory.path,
      );
      try {
        await reopened.start();
        await reopened.connections.restore();
        expect(reopened.connections.candidate!.id, expected);
        expect(reopened.connections.phase, ConnectionPhase.pending);
        expect(reopened.connections.target, isNull);
        final history = await reopened.historyRequest(
          const QueryHistory(HistorySelection(size: 2)),
        );
        expect((history as HistoryPageValue).page.items, isEmpty);
      } finally {
        expect((await reopened.shutdown()).canExit, isTrue);
      }
    });
  }
}

void Function(WorkerBootstrap) _worker(SendPort observer, _Race race) =>
    (bootstrap) {
      final commands = ReceivePort();
      final resume = Completer<void>();
      int? confirming;
      RequestReply? committed;
      RequestEnvelope? withdrawal;
      final dispatcher = WorkerDispatcher(
        bootstrap,
        openStorage: (directory) async => BarrierStorage(
          await CoreStorage.open(dataDirectory: directory),
          beforeCommit: () async {
            if (confirming != null && race != _Race.afterCommit) {
              observer.send(_Signal.boundary);
              await resume.future;
            }
          },
        ),
        send: (event) {
          if (event is RequestReply) {
            if (event.id == confirming && race == _Race.afterCommit) {
              committed = event;
              observer.send(_Signal.boundary);
              return;
            }
            if (event.value case WithdrawalValue(:final order)
                when confirming != null) {
              observer.send(order);
            }
          }
          bootstrap.events.send(event);
        },
        finish: commands.close,
      );
      commands.listen((message) {
        switch (message) {
          case _Signal.resume:
            if (!resume.isCompleted) resume.complete();
            if (committed != null) bootstrap.events.send(committed);
            committed = null;
          case _Signal.deliverWithdrawal:
            if (withdrawal != null) dispatcher.receive(withdrawal);
            withdrawal = null;
          case RequestEnvelope(
            request: ConfirmConnection(
              record: SavedConnection(content: BleConnectionContent()),
            ),
          ):
            confirming = message.id;
            dispatcher.receive(message);
          case RequestEnvelope(request: WithdrawConnection())
              when confirming != null && race == _Race.delayedWithdrawal:
            withdrawal = message;
            observer.send(_Signal.heldWithdrawal);
          default:
            dispatcher.receive(message);
        }
      });
      observer.send(commands.sendPort);
      bootstrap.events.send(
        WorkerHello(bootstrap.generation, commands.sendPort),
      );
      dispatcher.start();
    };
