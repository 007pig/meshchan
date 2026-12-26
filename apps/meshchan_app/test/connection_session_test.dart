import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart'
    show TextEditingValue, TextRange, TextSelection;
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../tool/device_scenario.dart' show deviceState;
import '../tool/diagnostic_fixture.dart';
import 'support/connection_worker.dart';

const _path = fixturePath;
final _tcp = TcpConnectionContent(
  name: 'private-name',
  host: 'Private.Invalid.',
  port: 62981,
);

typedef _Action = ConnectionAction;

class _Fixture {
  final dir = Directory.systemTemp.createTempSync('meshchan-connections-');
  final events = ReceivePort();
  late final messages = StreamIterator(events);
  late final runtime = RuntimeController(
    resolveDirectory: () async => dir.path,
    entry: connectionWorker(events.sendPort),
  );
  late final session = runtime.connections;
  late final device = DeviceModel(runtime);
  late final diagnostics = DiagnosticsModel(runtime, device);
  late final SendPort control;
  late final LocalId a, b;

  Future<dynamic> next() async {
    expect(await messages.moveNext(), isTrue);
    return messages.current;
  }

  Future<void> start() async {
    await runtime.start();
    control = await next() as SendPort;
    addTearDown(() async {
      control.send(_Action.proceed);
      diagnostics.dispose();
      device.dispose();
      await runtime.shutdown();
      await messages.cancel();
      events.close();
      dir.deleteSync(recursive: true);
    });
    a = (await session.save(_tcp)).id;
    b = (await session.save(_tcp)).id;
    await session.read(a);
    await session.confirmTcp();
    await session.read(b);
    expect(device.selectedTarget, isNull);
    expect(session.phase, ConnectionPhase.pending);
  }

  Future<void> configurePing() async {
    final parameters = await runtime.resolveParameters(diagnosticRequest());
    final profile = await runtime.saveProfile(
      ProfileContent(name: 'Preset', parameters: parameters.parameters),
      session: 1,
    );
    await diagnostics.select(profile.id.value);
    diagnostics.mode = ContentMode.hex;
    diagnostics.content.text = '0080ff';
  }

  Future<void> blocked() async {
    expect(device.canCheck, isFalse);
    expect(diagnostics.canStart, isFalse);
    await device.check();
    await diagnostics.startDiagnostic();
    expect(runtime.snapshot.operation, isNull);
    expect(runtime.snapshot.deviceCheck, isNull);
  }

  Future<void> verify(
    LocalId? id, {
    List<int> counts = const [0, 0],
    int runs = 0,
  }) async {
    control.send(_Action.counts);
    expect(await next(), counts);
    expect((await runtime.shutdown()).canExit, isTrue);
    final reopened = RuntimeController(resolveDirectory: () async => dir.path);
    try {
      await reopened.start();
      await reopened.connections.restore();
      expect(reopened.connections.candidate?.id, id);
      expect(reopened.connections.target, isNull);
      final pointer =
          await reopened.request(const ReadLastUsed()) as LastUsedValue;
      expect(pointer.selection.id, id);
      final history = await reopened.historyRequest(
        const QueryHistory(HistorySelection()),
      ) as HistoryPageValue;
      expect(history.page.items, hasLength(runs));
    } finally {
      expect((await reopened.shutdown()).canExit, isTrue);
    }
  }
}

Future<void> _switchDone(DeviceModel model) async {
  final done = Completer<void>();
  void observe() {
    if (!done.isCompleted && model.switchDestination == null) done.complete();
  }

  model.addListener(observe);
  observe();
  try {
    await done.future.timeout(const Duration(seconds: 10));
  } finally {
    model.removeListener(observe);
  }
}

void main() {
  for (final usb in [true, false]) {
    test(
      'E05 saved discovery destination requires a fresh list, USB=$usb',
      () async {
        final f = _Fixture();
        await f.start();
        await f.session.confirmTcp();
        final row = await f.session.save(
          usb
              ? UsbConnectionContent(name: 'USB', portPath: _path)
              : BleConnectionContent(name: 'BLE', hint: 'Test'),
        );
        final page = await f.device.switchPage();
        f.control.send(_Action.holdOpen);
        await f.device.check();
        expect(await f.next(), f.session.target);
        f.device.stopAndSwitch(
          f.device.switchIdentity!,
          saved: row,
          revision: page.revisions[row.id],
        );
        f.control.send(_Action.proceed);
        await _switchDone(f.device);
        expect(f.session.candidate?.id, row.id);
        expect(f.session.phase, ConnectionPhase.pending);
        expect(f.device.hasCurrentBleList, isFalse);
        expect(f.device.usbReady, isFalse);
        expect(f.device.selectedTarget, isNull);
        expect(f.device.canCheck, isFalse);
        expect(f.diagnostics.canStart, isFalse);
        await f.verify(f.b, counts: [0, 1, 1, 1]);
      },
    );
  }
  test(
    'E05 a displaced confirmation must report before a manual switch completes',
    () async {
      final f = _Fixture();
      await f.start();
      f.control.send(_Action.holdReply);
      final receipt = f.session.confirmTcp();
      expect(await f.next(), 'held');
      expect(await f.session.useManual(), WithdrawalOrder.committed);
      f.device.useManual(DeviceConnectionMode.tcp);
      f.device.host.text = 'manual.invalid';
      f.device.port.text = '434';
      f.control.send(_Action.holdOpen);
      await f.device.check();
      expect(await f.next(), f.device.selectedTarget);
      f.device.stopAndSwitch(
        f.device.switchIdentity!,
        manual: DeviceConnectionMode.usb,
      );
      f.control.send(_Action.proceed);
      await deviceState(f.runtime, (s) => s.deviceCheck?.gateReleased == true);
      expect(f.device.mode, DeviceConnectionMode.tcp);
      expect(f.device.switchDestination, 'Manual USB');
      f.control.send(_Action.deliver);
      await receipt;
      await _switchDone(f.device);
      expect(f.device.mode, DeviceConnectionMode.usb);
      expect(f.device.selectedSource, isNull);
      await f.verify(f.b, counts: [0, 1, 1, 1]);
    },
  );

  test('E05 switching during USB Refresh waits for the reply and discards its rows', () async {
    final f = _Fixture();
    await f.start();
    f.device.useManual(DeviceConnectionMode.usb);
    f.control.send(_Action.holdPorts);
    final reading = f.device.refresh();
    expect(await f.next(), 'held');
    f.device.stopAndSwitch(
      f.device.switchIdentity!,
      manual: DeviceConnectionMode.usb,
    );
    expect(f.device.canAccess, isFalse);
    f.control.send(_Action.deliver);
    await reading;
    await _switchDone(f.device);
    expect(f.device.ports, isEmpty);
    expect(f.device.listed, isFalse);
    expect(f.device.canCheck, isFalse);
    await f.verify(f.a, counts: [1, 0]);
  });
  for (final outcome in [
    'replace',
    'failure',
    'cancel',
    'deleted',
    'edited',
    'read error',
    'quit',
  ]) {
    test(
      'E05 destination read survives only its own version: $outcome',
      () async {
        final f = _Fixture();
        await f.start();
        await f.session.confirmTcp();
        final original = f.session.source;
        final device = f.device;
        f.control.send(_Action.holdOpen);
        await device.check();
        expect(await f.next(), f.session.target);
        final page = await device.switchPage();
        final b = page.items.singleWhere((row) => row.id == f.a);
        void choose() => device.stopAndSwitch(
          device.switchIdentity!,
          saved: b,
          revision: page.revisions[b.id],
        );
        final first = device.switchIdentity!;
        choose();
        final version = device.switchVersion;
        device.stopAndSwitch(first, manual: DeviceConnectionMode.tcp);
        expect(device.switchVersion, version);
        expect(f.session.source, original);
        expect(device.canChooseTarget, isFalse);
        f.control.send(_Action.holdReply);
        f.control.send(_Action.proceed);
        expect(await f.next(), 'held');
        expect(device.canCheck, isFalse);
        expect(f.session.source, original);
        switch (outcome) {
          case 'replace' || 'failure':
            device.stopAndSwitch(
              device.switchIdentity!,
              manual: DeviceConnectionMode.usb,
            );
            choose();
            device.cancelSwitch(version);
            await deviceState(
              f.runtime,
              (_) => device.switchDestination == null,
            );
            expect(f.session.candidate?.id, f.a);
            expect(f.session.phase, ConnectionPhase.pending);
            expect(device.selectedSource, isNull);
          case 'cancel':
            device.cancelSwitch(version);
          case 'quit':
            device.connectionEditor.quitting = true;
            device.connectionEditor.quitting = false;
          case 'deleted':
            await f.session.delete(b.id);
          case 'edited':
            await f.session.save(
              TcpConnectionContent(
                name: 'Edited',
                host: _tcp.host,
                port: _tcp.port,
              ),
              id: b.id,
            );
            await f.session.save(_tcp, id: b.id);
          case 'read error':
            break;
        }
        final before = device.switchVersion;
        f.control.send(
          outcome == 'failure' || outcome == 'read error'
              ? _Action.deliverReadFailure
              : _Action.deliver,
        );
        await f.runtime.request(const GetStatus());
        expect(device.switchDestination, isNull);
        if (outcome != 'read error') expect(device.switchVersion, before);
        if (outcome == 'replace' || outcome == 'failure') {
          expect(f.session.candidate?.id, f.a);
          expect(device.switchNotice, isNull);
        } else {
          expect(f.session.source, original);
          expect(
            device.switchNotice,
            outcome == 'cancel' || outcome == 'quit'
                ? isNull
                : contains('Open it again'),
          );
          if (outcome == 'read error') {
            device.useManual(DeviceConnectionMode.tcp);
            expect(device.switchNotice, isNull);
          }
        }
        await f.verify(f.b, counts: [0, 1, 1, 1]);
      },
    );
  }

  test(
    'E05 edit back to identical values invalidates an old list revision',
    () async {
      final f = _Fixture();
      await f.start();
      await f.session.confirmTcp();
      f.control.send(_Action.holdOpen);
      await f.device.check();
      expect(await f.next(), f.session.target);
      final page = await f.device.switchPage();
      final b = page.items.singleWhere((row) => row.id == f.a);
      await f.session.save(
        UsbConnectionContent(name: 'Other', portPath: _path),
        id: b.id,
      );
      await f.session.save(_tcp, id: b.id);
      f.device.stopAndSwitch(
        f.device.switchIdentity!,
        saved: b,
        revision: page.revisions[b.id],
      );
      f.control.send(_Action.proceed);
      await _switchDone(f.device);
      expect(f.device.switchNotice, contains('Open it again'));
      expect(f.session.candidate?.id, f.b);
      await f.session.list();
      expect(f.device.switchNotice, contains('Open it again'));
      await f.session.read(b.id);
      expect(f.device.switchNotice, isNull);
      await f.session.confirmTcp();
      expect(f.device.switchNotice, isNull);
      await f.verify(b.id, counts: [0, 1, 1, 1]);
    },
  );

  test('TCP edits respect saved candidates and composing text', () async {
    final f = _Fixture();
    await f.start();
    f.device.selectMode(DeviceConnectionMode.usb);
    f.device.selectMode(DeviceConnectionMode.tcp);
    await f.session.read(f.b);
    f.device.host.text = 'manual.example';
    f.device.port.text = '1234';
    f.device.selectMode(DeviceConnectionMode.tcp);
    expect(f.session.phase, ConnectionPhase.pending);
    await f.session.confirmTcp();
    final source = f.session.source!;
    f.device.port.text = '2345';
    expect(f.device.selectedSource, source);
    await f.session.delete(f.b);
    f.device.host.value = const TextEditingValue(
      text: 'next.example',
      composing: TextRange(start: 0, end: 4),
    );
    expect(f.session.phase, ConnectionPhase.invalidated);
    expect(f.device.selectedTarget, isNull);
    f.device.host.clearComposing();
    expect(f.session.phase, ConnectionPhase.manual);
    expect(
      f.device.selectedTarget,
      TcpTarget(host: 'next.example', port: 2345),
    );
    await f.verify(null);
  });

  for (final action in ['host', 'port', 'reselect']) {
    test('Manual TCP after deleting a saved connection: $action', () async {
      final f = _Fixture();
      await f.start();
      f.device.selectMode(DeviceConnectionMode.usb);
      f.device.selectMode(DeviceConnectionMode.tcp);
      f.device.host.text = 'manual.example';
      f.device.port.text = '1234';
      await f.session.read(f.b);
      await f.session.confirmTcp();
      expect(f.device.selectedSource?.id, f.b);
      await f.session.delete(f.b);
      expect(f.device.mode, DeviceConnectionMode.tcp);
      f.device.request.text = '6';
      f.device.host.selection = const TextSelection.collapsed(offset: 1);
      expect(f.session.phase, ConnectionPhase.invalidated);
      await f.blocked();

      switch (action) {
        case 'host':
          f.device.host.text = 'new.example';
        case 'port':
          f.device.port.text = '4567';
        case 'reselect':
          f.device.selectMode(DeviceConnectionMode.tcp);
      }
      expect(f.session.phase, ConnectionPhase.manual);
      expect(f.device.selectedSource, isNull);
      expect(
        f.device.selectedTarget,
        TcpTarget(
          host: f.device.host.text,
          port: int.parse(f.device.port.text),
        ),
      );
      expect(f.device.canCheck, isTrue);
      expect(f.diagnostics.canStart, isTrue);
      await f.device.check();
      expect(f.device.checkRequestFailure, isNull);
      await deviceState(
        f.runtime,
        (s) => s.deviceCheck?.settled == true && s.gate == DeviceGateState.free,
      );
      // The scripted peer's proof arrives after the release snapshot.
      await deviceState(f.runtime, (_) => f.diagnostics.canStart);
      expect(f.diagnostics.canStart, isTrue);
      await f.configurePing();
      await f.diagnostics.startDiagnostic();
      expect(f.diagnostics.actionFailure, isNull);
      expect(f.diagnostics.frozenTarget, f.device.selectedTarget);
      await deviceState(f.runtime, (s) => s.operation?.done == true);
      await f.verify(null, counts: [0, 2, 1, 1, 1, 1], runs: 1);
    });
  }

  for (final result in [_Action.emptyPorts, _Action.failPorts, null]) {
    test(
      'Superseded manual USB Refresh cannot revive a port after ${result?.name ?? 'manual reentry'}',
      () async {
        final f = _Fixture();
        await f.start();
        f.device.selectMode(DeviceConnectionMode.usb);
        await f.device.refresh();
        f.device.select(_path);
        expect(f.device.canCheck, isTrue);
        if (result != null) f.control.send(result);
        f.control.send(_Action.holdReply);
        final refresh = f.device.refresh();
        expect(await f.next(), 'held');
        expect(f.device.stale, isTrue);
        await f.session.read(f.b);
        expect(f.device.mode, DeviceConnectionMode.tcp);
        if (result == null) await f.session.useManual();
        f.control.send(_Action.deliver);
        await refresh;
        expect(f.device.refreshFailure, isNull);
        f.device.selectMode(DeviceConnectionMode.usb);
        expect(f.device.selectedTarget, isNull);
        expect(f.device.stale, isTrue);
        await f.blocked();
        if (result == null) {
          await f.device.refresh();
          expect(f.device.stale, isFalse);
          f.device.select(_path);
          expect(f.device.canCheck, isTrue);
        }
        await f.verify(f.a, counts: [result == null ? 3 : 2, 0]);
      },
    );
  }

  test('Raw Refresh withdraws a saved USB choice before the reply', () async {
    final f = _Fixture();
    await f.start();
    await f.session.save(
      UsbConnectionContent(name: 'USB', portPath: _path),
      id: f.b,
    );
    await f.device.refresh();
    await f.session.confirmUsb(_path);
    final old = f.session.source!;
    f.control.send(_Action.holdReply);
    final refresh = f.runtime.request(const RefreshDevicePorts(2));
    expect(await f.next(), 'held');
    final suspended = f.session.target == null;
    f.control.send(_Action.deliver);
    await refresh;
    expect(suspended, isTrue);
    await f.blocked();
    await f.session.confirmUsb(_path);
    expect(f.session.source, isNot(old));
    f.control.send(_Action.emptyPorts);
    final empty = await f.runtime.request(
      const RefreshDevicePorts(3),
    ) as DevicePortsValue;
    expect(empty.ports, isEmpty);
    expect(empty.failure, isNull);
    await f.blocked();
    await expectLater(
      f.session.confirmUsb(_path),
      throwsA(isA<RuntimeFault>()),
    );
    f.device.select(_path);
    await f.blocked();
    expect(f.device.stale, isTrue);
    expect(f.session.candidate?.id, f.b);
    await f.verify(f.b, counts: [3, 0]);
  });

  test('Failed raw Refresh cannot reuse the previous USB list', () async {
    final f = _Fixture();
    await f.start();
    await f.session.save(
      UsbConnectionContent(name: 'USB', portPath: _path),
      id: f.b,
    );
    await f.device.refresh();
    await f.session.confirmUsb(_path);
    f.control.send(_Action.failPorts);
    final result = await f.runtime.request(
      const RefreshDevicePorts(2),
    ) as DevicePortsValue;
    expect(result.failure?.kind, 'enumerationFailed');
    await f.blocked();
    await expectLater(
      f.session.confirmUsb(_path),
      throwsA(isA<RuntimeFault>()),
    );
    f.device.select(_path);
    await f.blocked();
    expect(f.device.stale, isTrue);
    expect(f.session.candidate?.id, f.b);
    await f.verify(f.b, counts: [2, 0]);
  });

  test('Direct Refresh supersedes manual USB metadata even with the same request generation', () async {
    final f = _Fixture();
    await f.start();
    f.device.selectMode(DeviceConnectionMode.usb);
    await f.device.refresh();
    f.device.select(_path);
    expect(f.device.canCheck, isTrue);
    f.control.send(_Action.holdReply);
    final pending = f.runtime.refreshDevicePorts(f.device.listGeneration);
    expect(await f.next(), 'held');
    final suspended = f.device.selectedTarget == null;
    f.control.send(_Action.deliver);
    final result = await pending;
    expect(result.ports.single.path, _path);
    expect(suspended, isTrue);
    f.device.select(_path);
    await f.blocked();
    await f.device.refresh();
    expect(f.device.stale, isFalse);
    f.device.select(_path);
    expect(f.device.canCheck, isTrue);
    expect(f.diagnostics.canStart, isTrue);
    await f.verify(f.a, counts: [3, 0]);
  });

  for (final restore in [false, true]) {
    for (final action in ['edit', 'delete', 'failed edit', 'delete loaded']) {
      test(
        'Loading restore=$restore across $action respects the affected ID',
        () async {
          final f = _Fixture();
          await f.start();
          f.control.send(_Action.holdReply);
          final loading = restore ? f.session.restore() : f.session.read(f.a);
          expect(await f.next(), 'held');
          final matching = action == 'delete loaded';
          switch (action) {
            case 'edit':
              await f.session.save(_tcp, id: f.b);
            case 'failed edit':
              f.control.send(_Action.holdChange);
              final edit = f.session.save(_tcp, id: f.b);
              expect(await f.next(), 'waiting');
              f.control.send(_Action.fail);
              await expectLater(edit, throwsA(isA<RuntimeFault>()));
            default:
              await f.session.delete(matching ? f.a : f.b);
          }
          f.control.send(_Action.deliver);
          await loading;
          expect(f.session.candidate?.id, matching ? null : f.a);
          expect(
            f.session.phase,
            matching ? ConnectionPhase.invalidated : ConnectionPhase.pending,
          );
          await f.blocked();
          await f.verify(matching ? null : f.a);
        },
      );
    }
  }

  test(
    'A delayed enumeration cannot authorize a replacement USB candidate',
    () async {
      final f = _Fixture();
      await f.start();
      await f.session.save(
        UsbConnectionContent(name: 'USB', portPath: _path),
        id: f.b,
      );
      f.control.send(_Action.holdReply);
      final old = f.device.refresh();
      expect(await f.next(), 'held');
      await f.session.read(f.b);
      f.control.send(_Action.deliver);
      await old;
      expect(f.device.ports, isEmpty);
      await expectLater(
        f.session.confirmUsb(_path),
        throwsA(isA<RuntimeFault>()),
      );
      await f.verify(f.a, counts: [1, 0]);
    },
  );

  test(
    'A saved diagnostic retains the original target through cleanup',
    () async {
      final f = _Fixture();
      await f.start();
      await f.configurePing();
      await f.session.confirmTcp();
      f.control.send(_Action.holdOpen);
      await f.diagnostics.startDiagnostic();
      expect(f.diagnostics.actionFailure, isNull);
      expect(await f.next(), f.session.target);
      final original = f.session.target!;
      await f.session.delete(f.b);
      expect(f.device.selectedTarget, isNull);
      f.control.send(_Action.proceed);
      await deviceState(f.runtime, (s) => s.operation?.done == true);
      expect(f.diagnostics.attemptTarget, original);
      expect(f.runtime.snapshot.operation!.resourcesReleased, isTrue);
      expect(
        f.runtime.snapshot.operation!.registration!.state,
        RecordingSaveState.committed,
      );
      await f.verify(null, counts: [0, 1, 1, 1], runs: 1);
    },
  );

  for (final fail in [true, false]) {
    test(
      'Withdrawal after the commit gate awaits actual settlement fail=$fail',
      () async {
        final f = _Fixture();
        await f.start();
        f.control.send(_Action.holdGate);
        final confirmation = f.session.confirmTcp();
        expect(await f.next(), 'waiting');
        WithdrawalOrder? observed;
        final order = f.session.useManual()!.then((value) => observed = value);
        await f.runtime.request(const GetStatus());
        expect(observed, isNull);
        final done = fail
            ? expectLater(confirmation, throwsA(isA<RuntimeFault>()))
            : confirmation;
        f.control.send(fail ? _Action.fail : _Action.proceed);
        expect(
          await order,
          fail ? WithdrawalOrder.failed : WithdrawalOrder.committed,
        );
        await done;
        expect(f.session.target, isNull);
        await f.verify(fail ? f.a : f.b);
      },
    );
  }

  test(
    'A different saved source at the same endpoint remains usable',
    () async {
      final f = _Fixture();
      await f.start();
      await f.session.confirmTcp();
      final selected = f.session.source!;
      f.control.send(_Action.holdChange);
      final mutation = f.session.delete(f.a);
      expect(await f.next(), 'waiting');
      expect(f.session.source, selected);
      await f.device.check();
      await deviceState(f.runtime, (s) => s.deviceCheck?.settled == true);
      f.control.send(_Action.proceed);
      await mutation;
      expect(f.session.source, selected);
      await f.verify(f.b, counts: [0, 1, 1, 1]);
    },
  );

  for (final before in [true, false]) {
    test(
      'Manual replacement orders withdrawal before commit: $before',
      () async {
        final f = _Fixture();
        await f.start();
        f.device.selectMode(DeviceConnectionMode.usb);
        f.device.selectMode(DeviceConnectionMode.tcp);
        f.device.host.text = _tcp.host;
        f.device.port.text = '${_tcp.port}';
        await f.session.read(f.b);
        expect(f.device.selectedTarget, isNull);
        f.control.send(before ? _Action.holdCommit : _Action.holdReply);
        final confirmation = f.session.confirmTcp();
        expect(await f.next(), before ? 'waiting' : 'held');
        expect(
          await f.session.useManual(),
          before ? WithdrawalOrder.beforeCommit : WithdrawalOrder.committed,
        );
        final done = before
            ? expectLater(confirmation, throwsA(isA<RuntimeFault>()))
            : confirmation;
        f.control.send(before ? _Action.proceed : _Action.deliver);
        await done;
        expect(
          f.device.selectedTarget,
          TcpTarget(host: _tcp.host, port: _tcp.port),
        );
        expect(f.device.selectedSource, isNull);
        await f.verify(before ? f.a : f.b);
      },
    );
  }
  for (final delete in [false, true]) {
    for (final recording in [false, true]) {
      test(
        'Out-of-order start envelope is rejected recording=$recording delete=$delete',
        () async {
          final f = _Fixture();
          await f.start();
          await f.session.confirmTcp();
          f.control.send(_Action.holdStart);
          final start = recording
              ? f.diagnostics.startDiagnostic()
              : f.device.check();
          expect(await f.next(), f.session.source!);
          f.control.send(_Action.holdChange);
          final mutation = delete
              ? f.session.delete(f.b)
              : f.session.save(_tcp, id: f.b);
          expect(await f.next(), 'waiting');
          f.control.send(_Action.forward);
          await start;
          final error = recording
              ? f.diagnostics.actionFailure
              : f.device.checkRequestFailure;
          expect(error?.host, CoordinationFault.staleRequest);
          f.control.send(_Action.proceed);
          await mutation;
          await f.blocked();
          await f.verify(delete ? null : f.b);
        },
      );
    }
    for (final fail in [false, true]) {
      test(
        'Held pointer reply cannot publish during mutation delete=$delete fail=$fail',
        () async {
          final f = _Fixture();
          await f.start();
          f.control.send(_Action.holdReply);
          final confirmation = f.session.confirmTcp();
          expect(await f.next(), 'held');
          f.control.send(_Action.holdChange);
          final change = delete
              ? f.session.delete(f.b)
              : f.session.save(_tcp, id: f.b);
          expect(await f.next(), 'waiting');
          f.control.send(_Action.deliver);
          await confirmation;
          await f.blocked();
          expect(f.session.phase, ConnectionPhase.changing);
          f.control.send(fail ? _Action.fail : _Action.proceed);
          if (fail) {
            await expectLater(change, throwsA(isA<RuntimeFault>()));
          } else {
            await change;
          }
          expect(f.session.target, isNull);
          expect(f.session.candidate?.id, delete && !fail ? null : f.b);
          await f.verify(delete && !fail ? null : f.b);
        },
      );
    }
    test(
      'Controller rejects cached starts during and after mutation delete=$delete',
      () async {
        final f = _Fixture();
        await f.start();
        await f.session.confirmTcp();
        final source = f.session.source!;
        final target = f.session.target!;
        f.control.send(_Action.holdChange);
        f.control.send(_Action.holdReply);
        final change = delete
            ? f.session.delete(f.b)
            : f.session.save(_tcp, id: f.b);
        for (final point in ['waiting', 'held']) {
          expect(await f.next(), point);
          await f.blocked();
          final stale = throwsA(
            isA<RuntimeFault>().having(
              (e) => e.host,
              'reason',
              CoordinationFault.staleRequest,
            ),
          );
          await expectLater(
            f.runtime
                .startDeviceCheck(
                  target,
                  const DeviceCheckOptions(),
                  source: source,
                )
                .accepted,
            stale,
          );
          await expectLater(
            f.runtime
                .startRecordedDiagnostic(
                  target,
                  diagnosticRequest(),
                  source: source,
                )
                .accepted,
            stale,
          );
          f.control.send(
            point == 'waiting' ? _Action.proceed : _Action.deliver,
          );
        }
        await change;
        expect(f.session.target, isNull);
        await f.runtime
            .startDeviceCheck(target, const DeviceCheckOptions())
            .accepted;
        await deviceState(f.runtime, (s) => s.deviceCheck?.settled == true);
        await f.verify(delete ? null : f.b, counts: [0, 1, 1, 1]);
      },
    );
    test(
      'Admitted check keeps its original target across mutation delete=$delete',
      () async {
        final f = _Fixture();
        await f.start();
        await f.session.confirmTcp();
        f.control.send(_Action.holdOpen);
        await f.device.check();
        expect(await f.next(), f.session.target);
        if (delete) {
          await f.session.delete(f.b);
        } else {
          await f.session.save(
            UsbConnectionContent(name: 'Edited', portPath: _path),
            id: f.b,
          );
        }
        expect(f.device.selectedTarget, isNull);
        f.control.send(_Action.proceed);
        await deviceState(f.runtime, (s) => s.deviceCheck?.settled == true);
        expect(
          f.runtime.snapshot.deviceCheck!.info?.target,
          TcpTarget(host: _tcp.host, port: _tcp.port),
        );
        await f.verify(delete ? null : f.b, counts: [0, 1, 1, 1]);
      },
    );
  }
  for (final recording in [false, true]) {
    test(
      'Reject cached start until edit failure arrives recording=$recording',
      () async {
        final f = _Fixture();
        await f.start();
        await f.session.confirmTcp();
        final source = f.session.source!;
        final target = f.session.target!;
        f.control.send(_Action.holdChange);
        f.control.send(_Action.holdReply);
        final change = expectLater(
          f.session.save(_tcp, id: f.b),
          throwsA(
            isA<RuntimeFault>().having(
              (e) => e.core,
              'reason',
              CoreErrorCode.storageWriteFailed,
            ),
          ),
        );
        expect(await f.next(), 'waiting');
        f.control.send(_Action.fail);
        expect(await f.next(), 'held');
        Future<void> start() => recording
            ? f.runtime
                  .startRecordedDiagnostic(
                    target,
                    diagnosticRequest(),
                    source: source,
                  )
                  .accepted
            : f.runtime
                  .startDeviceCheck(
                    target,
                    const DeviceCheckOptions(),
                    source: source,
                  )
                  .accepted;
        try {
          expect(f.session.phase, ConnectionPhase.changing);
          await expectLater(
            start(),
            throwsA(
              isA<RuntimeFault>().having(
                (e) => e.host,
                'reason',
                CoordinationFault.staleRequest,
              ),
            ),
          );
        } finally {
          f.control.send(_Action.deliver);
          await change;
        }
        expect(f.session.source, source);
        expect(f.session.target, target);
        f.control.send(_Action.counts);
        expect(await f.next(), [0, 0]);
        await start();
        await deviceState(
          f.runtime,
          (s) => recording
              ? s.operation?.done == true
              : s.deviceCheck?.settled == true,
        );
        await f.verify(f.b, counts: [0, 1, 1, 1], runs: recording ? 1 : 0);
      },
    );
  }

  test('Known edit failure resumes only an already published choice', () async {
    final f = _Fixture();
    await f.start();
    await f.session.confirmTcp();
    final source = f.session.source!;
    f.control.send(_Action.holdChange);
    final change = f.session.save(_tcp, id: f.b);
    expect(await f.next(), 'waiting');
    await f.blocked();
    f.control.send(_Action.fail);
    await expectLater(change, throwsA(isA<RuntimeFault>()));
    expect(f.session.source, source);
    expect(f.session.failure?.core, CoreErrorCode.storageWriteFailed);
    await f.verify(f.b);
  });

  for (final kind in ['restore', 'read', 'missing', 'list', 'confirm']) {
    test(
      'Delayed $kind and duplicate replies leave a newer selection intact',
      () async {
        final f = _Fixture();
        await f.start();
        f.control.send(_Action.holdReply);
        final old = switch (kind) {
          'restore' => f.session.restore(),
          'read' => f.session.read(f.a),
          'missing' => f.session.read(LocalId('0' * 32)),
          'list' => f.session.list(),
          _ => f.session.confirmTcp(),
        };
        expect(await f.next(), 'held');
        await f.session.delete(f.a);
        await f.session.read(f.b);
        await f.session.confirmTcp();
        await f.session.list();
        final source = f.session.source!;
        f.control.send(_Action.deliver);
        if (kind == 'missing') {
          await expectLater(old, throwsA(isA<RuntimeFault>()));
        } else {
          await old;
        }
        expect(f.session.source, source);
        expect(f.session.failure, isNull);
        expect(f.session.page!.items.single.id, f.b);
        await f.verify(f.b);
      },
    );
  }
  test(
    'USB needs a fresh exact click and ordinary storage honors pause and Stop',
    () async {
      final f = _Fixture();
      await f.start();
      await f.session.save(
        UsbConnectionContent(name: 'USB', portPath: _path),
        id: f.b,
      );
      final denied = throwsA(isA<RuntimeFault>());
      await expectLater(f.session.confirmUsb(_path), denied);
      await f.device.refresh();
      await expectLater(f.session.confirmUsb(_path.trim()), denied);
      await f.session.confirmUsb(_path);
      expect(f.device.selectedTarget, UsbSerialTarget(portPath: _path));
      await f.device.refresh();
      await f.blocked();
      await f.session.confirmUsb(_path);
      await f.runtime.request(const PauseAdmission());
      await expectLater(f.session.delete(f.b), denied);
      expect(await f.session.useManual(), WithdrawalOrder.committed);
      await f.runtime.request(const ResumeAdmission());
      await f.runtime.request(const StopRuntime());
      await expectLater(f.session.list(), denied);
      await f.verify(f.b, counts: [2, 0]);
    },
  );
}
