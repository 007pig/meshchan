import 'dart:async';
import 'dart:ffi';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/darwin_ble_backend.dart';

import 'support/fake_ble_backend.dart';

const _channel = MethodChannel('meshchan/ble_backend');
const _passive = {
  'version': 1,
  'state': 'uninitialized',
  'authorization': 'unknown',
  'centralAllocations': 0,
  'peripheralAllocations': 0,
};
const _characteristic = BleGattCharacteristic(
  generation: 1,
  service: 20,
  instance: 30,
  uuid: '2A19',
  properties: 0x1e,
  notifying: false,
);
const _characteristicSource = {
  'generation': 1,
  'peripheral': 12,
  'service': 20,
  'characteristic': 30,
};

Future<BleConnection> _attempt(
  FakeBleBackend fixture, {
  int generation = 1,
}) async {
  final opening = fixture.createConnection(
    generation: generation,
    scanGeneration: 7,
    peripheral: 12,
  );
  final request = await fixture.nextRequest();
  expect(request.call.method, 'createConnection');
  expect(request.call.arguments, {
    'version': 1,
    'generation': generation,
    'scanGeneration': 7,
    'peripheral': 12,
  });
  request.reply();
  return opening;
}

Future<void> _terminal(
  FakeBleBackend fixture, {
  int generation = 1,
  String reason = 'disconnected',
  bool localRequested = false,
}) => fixture.emit({
  'type': 'terminal',
  'generation': generation,
  'peripheral': 12,
  'reason': reason,
  'localRequested': localRequested,
  'release': 'released',
});

Matcher _failure(BleFailure failure) =>
    isA<BleBackendException>().having((e) => e.failure, 'failure', failure);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Stop fences a create queued before the native create reply', () async {
    final stopped = <int>[];
    final fence = NativeCallable<Void Function(Int64)>.isolateLocal(
      stopped.add,
    );
    addTearDown(fence.close);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final queued = Completer<MethodCall>();
    final reply = Completer<Object?>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'reserveDispatchFence':
          return {
            'version': 1,
            'generation': 1,
            'dispatchToken': 42,
            'fenceDispatchAddress': fence.nativeFunction.address,
          };
        case 'createConnection':
          queued.complete(call);
          return reply.future;
        default:
          throw StateError('Unexpected native call ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final backend = DarwinBleBackend();
    final opening = expectLater(
      backend.createConnection(
        generation: 1,
        scanGeneration: 7,
        peripheral: 12,
      ),
      throwsA(_failure(BleFailure.dispatchFenced)),
    );
    final create = await queued.future;
    backend.cleanupForConnection(1)!.fenceDispatch();
    final stoppedBeforeReply = List<int>.of(stopped);
    reply.complete({
      'version': 1,
      'generation': 1,
      'rejected': 'dispatchFenced',
    });
    await opening;
    expect(backend.hasConnectionResources, isFalse);
    await backend.detach();

    expect(stoppedBeforeReply, [42]);
    expect(create.arguments, containsPair('dispatchToken', 42));
    expect(calls, ['reserveDispatchFence', 'createConnection']);
  });

  test(
    'Stop calls the native fence synchronously for a pending write',
    () async {
      final stopped = <int>[];
      final fence = NativeCallable<Void Function(Int64)>.isolateLocal(
        stopped.add,
      );
      addTearDown(fence.close);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final queued = Completer<void>();
      final reply = Completer<Object?>();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'reserveDispatchFence':
          case 'createConnection':
            return {
              'version': 1,
              'generation': 1,
              'dispatchToken': 42,
              'fenceDispatchAddress': fence.nativeFunction.address,
            };
          case 'write':
            queued.complete();
            return reply.future;
          case 'retire':
            return 'released';
          default:
            throw StateError('Unexpected native call ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
      final backend = DarwinBleBackend();
      final link = await backend.createConnection(
        generation: 1,
        scanGeneration: 7,
        peripheral: 12,
      );
      final failed = expectLater(
        link.write(1, _characteristic, Uint8List.fromList([0x16, 3])),
        throwsA(_failure(BleFailure.dispatchFenced)),
      );
      await queued.future;

      link.fenceDispatch();
      link.fenceDispatch();
      expect(stopped, [42]);
      expect(calls, ['reserveDispatchFence', 'createConnection', 'write']);
      reply.completeError(PlatformException(code: 'dispatchFenced'));
      await failed;
      expect(link.submission(1), BleWriteSubmission.notSubmitted);
      expect(await link.retire(), BleRelease.released);
      await backend.detach();
    },
  );

  for (final retireFirst in [false, true]) {
    test(
      'Stop prevents create after a held reservation reply, retireFirst=$retireFirst',
      () async {
        final stopped = <int>[];
        final fence = NativeCallable<Void Function(Int64)>.isolateLocal(
          stopped.add,
        );
        addTearDown(fence.close);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final queued = Completer<void>();
        final reply = Completer<Object?>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(_channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'reserveDispatchFence':
              queued.complete();
              return reply.future;
            case 'retire':
              return 'released';
            default:
              throw StateError('Unexpected native call ${call.method}');
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
        final backend = DarwinBleBackend();
        final opening = expectLater(
          backend.createConnection(
            generation: 1,
            scanGeneration: 7,
            peripheral: 12,
          ),
          throwsA(
            _failure(
              retireFirst ? BleFailure.aborted : BleFailure.dispatchFenced,
            ),
          ),
        );
        await queued.future;
        final cleanup = backend.cleanupForConnection(1)!;
        cleanup.fenceDispatch();
        if (retireFirst) expect(await cleanup.retire(), BleRelease.released);
        reply.complete({
          'version': 1,
          'generation': 1,
          'dispatchToken': 42,
          'fenceDispatchAddress': fence.nativeFunction.address,
        });
        await opening;
        if (!retireFirst) expect(await cleanup.retire(), BleRelease.released);
        expect(stopped, retireFirst ? isEmpty : [42]);
        expect(calls, ['reserveDispatchFence', 'retire']);
        expect(backend.hasConnectionResources, isFalse);
        await backend.detach();
      },
    );
  }

  test(
    'an unconfirmed create keeps generation-scoped cleanup available',
    () async {
      final fixture = FakeBleBackend();
      final opening = fixture.createConnection(
        generation: 1,
        scanGeneration: 7,
        peripheral: 12,
      );
      final request = await fixture.nextRequest();
      final rejected = expectLater(
        opening,
        throwsA(_failure(BleFailure.protocol)),
      );
      request.reply(17);
      await rejected;
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );
      final cleanup = fixture.cleanupForConnection(1)!;
      expect(cleanup.release, BleRelease.unknown);
      await expectLater(
        fixture.createConnection(
          generation: 2,
          scanGeneration: 7,
          peripheral: 12,
        ),
        throwsA(_failure(BleFailure.busy)),
      );
      await expectLater(
        fixture.startScan(8, []),
        throwsA(_failure(BleFailure.busy)),
      );
      expect(fixture.hasWaitingRequest, false);

      final cancel = cleanup.cancel();
      final cancelRequest = await fixture.nextRequest();
      expect(cancelRequest.call.method, 'cancel');
      expect(cancelRequest.call.arguments, {'version': 1, 'generation': 1});
      await _terminal(fixture, localRequested: true);
      cancelRequest.reply('released');
      expect(await cancel, BleRelease.released);
      final retire = cleanup.retire();
      final retireRequest = await fixture.nextRequest();
      expect(retireRequest.call.method, 'retire');
      expect(retireRequest.call.arguments, {'version': 1, 'generation': 1});
      retireRequest.reply('released');
      expect(await retire, BleRelease.released);
      expect(fixture.cleanupForConnection(1), isNull);
      await fixture.detach();
    },
  );

  test(
    'cleanup can fence a withheld create reply before late success',
    () async {
      final fixture = FakeBleBackend();
      final opening = fixture.createConnection(
        generation: 1,
        scanGeneration: 7,
        peripheral: 12,
      );
      final createRequest = await fixture.nextRequest();
      await expectLater(
        opening.timeout(Duration.zero),
        throwsA(isA<TimeoutException>()),
      );
      final cleanup = fixture.cleanupForConnection(1)!;
      expect(cleanup.release, BleRelease.pending);
      final cancel = cleanup.cancel();
      final cancelRequest = await fixture.nextRequest();
      expect(cancelRequest.call.method, 'cancel');
      cancelRequest.reply('unknown');
      expect(await cancel, BleRelease.unknown);
      final retire = cleanup.retire();
      final retireRequest = await fixture.nextRequest();
      expect(retireRequest.call.method, 'retire');
      retireRequest.reply('released');
      expect(await retire, BleRelease.released);

      final aborted = expectLater(
        opening,
        throwsA(_failure(BleFailure.aborted)),
      );
      createRequest.reply();
      await aborted;
      expect(fixture.cleanupForConnection(1), isNull);
      await fixture.detach();
    },
  );

  test('only a scoped create rejection releases without cleanup', () async {
    final fixture = FakeBleBackend();
    final opening = fixture.createConnection(
      generation: 1,
      scanGeneration: 7,
      peripheral: 12,
    );
    final request = await fixture.nextRequest();
    final cleanup = fixture.cleanupForConnection(1)!;
    final rejected = expectLater(
      opening,
      throwsA(_failure(BleFailure.unavailable)),
    );
    request.reply({'version': 1, 'generation': 1, 'rejected': 'unavailable'});
    await rejected;
    expect(cleanup.release, BleRelease.released);
    expect(fixture.cleanupForConnection(1), isNull);
    expect(await cleanup.retire(), BleRelease.released);

    final uncertain = fixture.createConnection(
      generation: 2,
      scanGeneration: 7,
      peripheral: 12,
    );
    final uncertainRequest = await fixture.nextRequest();
    final failed = expectLater(
      uncertain,
      throwsA(_failure(BleFailure.unavailable)),
    );
    uncertainRequest.fail('unavailable');
    await failed;
    final pending = fixture.cleanupForConnection(2)!;
    expect(pending.release, BleRelease.unknown);
    final retire = pending.retire();
    (await fixture.nextRequest()).reply('released');
    expect(await retire, BleRelease.released);
    await fixture.detach();
  });

  test('real channel installs passively and distinguishes snapshot from activation', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'snapshot'
          ? _passive
          : {
              ..._passive,
              'state': 'unknown',
              'authorization': 'notDetermined',
              'centralAllocations': 1,
            };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final backend = DarwinBleBackend();
    final events = <BleEvent>[];
    final observer = backend.events.listen(events.add);
    expect(calls, isEmpty);
    final passive = await backend.snapshot();
    expect(passive.state, BleAdapterState.uninitialized);
    expect(passive.authorization, BleAuthorization.unknown);
    expect(passive.centralAllocations, 0);
    expect(passive.peripheralAllocations, 0);
    expect(calls.single.method, 'snapshot');
    expect(calls.single.arguments, {'version': 1});
    final activating = await backend.activate();
    expect(activating.centralAllocations, 1);
    expect(activating.authorization, BleAuthorization.notDetermined);
    expect(calls.map((call) => call.method), ['snapshot', 'activate']);

    final reply = await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(
        const MethodCall('event', {
          'version': 1,
          'sequence': 1,
          'type': 'adapter',
          'state': 'unauthorized',
          'authorization': 'denied',
        }),
      ),
      null,
    );
    expect(_channel.codec.decodeEnvelope(reply!), isNull);
    final loss = events.single as BleAdapterChanged;
    expect(loss.state, BleAdapterState.unauthorized);
    expect(loss.authorization, BleAuthorization.denied);
    await observer.cancel();
    await backend.detach();
    await expectLater(
      backend.snapshot(),
      throwsA(_failure(BleFailure.invalidState)),
    );
  });

  test('scan reports independent observer and stop facts with original generations', () async {
    final fixture = FakeBleBackend();
    final events = <BleEvent>[];
    final observer = fixture.events.listen(events.add);
    final services = ['180F'];
    final start = fixture.startScan(7, services);
    services.add('1234');
    final scan = await fixture.nextRequest();
    expect(scan.call.method, 'scanStart');
    expect(scan.call.arguments, {
      'version': 1,
      'generation': 7,
      'services': ['180F'],
    });
    scan.reply();
    await start;

    final stop = fixture.stopScan(7);
    final stopping = await fixture.nextRequest();
    expect(stopping.call.method, 'scanStop');
    expect(stopping.call.arguments, {'version': 1, 'generation': 7});
    stopping.reply({'stopped': true, 'observerSettled': false});
    expect((await stop).released, isFalse);
    await fixture.emit({
      'type': 'scanStopped',
      'generation': 7,
      'stopped': true,
      'observerSettled': true,
    });
    final next = fixture.startScan(8, const []);
    (await fixture.nextRequest()).reply();
    await next;
    await fixture.emit({
      'type': 'discovery',
      'generation': 7,
      'peripheral': 12,
      'name': 'Late native advertisement',
      'rssi': -44,
    });
    await fixture.emit({
      'type': 'discovery',
      'generation': 8,
      'peripheral': 14,
    });
    expect((events.first as BleScanStopped).stop.released, isTrue);
    final discoveries = events.whereType<BleDiscovery>().toList();
    expect(discoveries.map((event) => event.generation), [7, 8]);
    expect(discoveries.first.rssi, -44);
    expect(discoveries.last.name, isNull);
    final stopped = fixture.stopScan(8);
    (await fixture.nextRequest()).reply({
      'stopped': true,
      'observerSettled': true,
    });
    expect((await stopped).released, isTrue);
    await observer.cancel();
    await fixture.detach();
  });

  test(
    'matching native release fences pending method replies and detach',
    () async {
      final fixture = FakeBleBackend();
      final starting = fixture.startScan(7, const ['180F']);
      final startCall = await fixture.nextRequest();
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );
      await expectLater(
        fixture.createConnection(
          generation: 1,
          scanGeneration: 7,
          peripheral: 1,
        ),
        throwsA(_failure(BleFailure.busy)),
      );
      expect(fixture.hasWaitingRequest, isFalse);

      final stopping = fixture.stopScan(7);
      final stopCall = await fixture.nextRequest();
      await fixture.emit({
        'type': 'scanStopped',
        'generation': 6,
        'stopped': true,
        'observerSettled': true,
      });
      await fixture.emit({
        'type': 'scanStopped',
        'generation': 7,
        'stopped': true,
        'observerSettled': false,
      });
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );
      await fixture.emit({
        'type': 'scanStopped',
        'generation': 7,
        'stopped': false,
        'observerSettled': true,
      });
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );
      await fixture.emit({
        'type': 'scanStopped',
        'generation': 7,
        'stopped': true,
        'observerSettled': true,
      });
      await fixture.detach();

      startCall.reply();
      stopCall.reply({'stopped': false, 'observerSettled': false});
      await starting;
      expect((await stopping).released, isFalse);
      await fixture.detach();
    },
  );

  test(
    'malformed start and unscoped stop failures retain scan ownership',
    () async {
      final fixture = FakeBleBackend();
      final failed = expectLater(
        fixture.startScan(7, const ['180F']),
        throwsA(_failure(BleFailure.protocol)),
      );
      (await fixture.nextRequest()).reply('unexpected start result');
      await failed;
      final unmatched = expectLater(
        fixture.stopScan(7),
        throwsA(_failure(BleFailure.invalidHandle)),
      );
      (await fixture.nextRequest()).fail('invalidHandle');
      await unmatched;
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );
      await expectLater(
        fixture.startScan(8, const ['180F']),
        throwsA(_failure(BleFailure.busy)),
      );
      expect(fixture.hasWaitingRequest, isFalse);

      final malformed = expectLater(
        fixture.stopScan(7),
        throwsA(_failure(BleFailure.protocol)),
      );
      (await fixture.nextRequest()).reply({'stopped': true});
      await malformed;
      await expectLater(
        fixture.detach(),
        throwsA(_failure(BleFailure.invalidState)),
      );

      final stopping = fixture.stopScan(7);
      (await fixture.nextRequest()).reply({
        'stopped': true,
        'observerSettled': true,
      });
      expect((await stopping).released, isTrue);
      await fixture.detach();
    },
  );

  test(
    'maps actual characteristic state and subscribed value or failure',
    () async {
      final fixture = FakeBleBackend();
      final events = <BleEvent>[];
      final observer = fixture.events.listen(events.add);
      final link = await _attempt(fixture);

      final discovery = link.discoverServices();
      final discovering = await fixture.nextRequest();
      expect(discovering.call.method, 'discoverServices');
      discovering.reply();
      await discovery;
      expect(fixture.hasWaitingRequest, isFalse);

      final characteristics = link.discoverCharacteristics();
      final resolving = await fixture.nextRequest();
      expect(resolving.call.method, 'discoverCharacteristics');
      resolving.reply([
        {
          'instance': 20,
          'uuid': '180F',
          'characteristics': [
            {
              'instance': 30,
              'uuid': '2A19',
              'properties': 0x1e,
              'notifying': false,
            },
          ],
        },
      ]);
      final service = (await characteristics).single;
      final characteristic = service.characteristics.single;
      expect(characteristic.generation, link.generation);
      expect(characteristic.service, service.instance);
      expect(characteristic.canRead, isTrue);
      expect(characteristic.canWriteWithoutResponse, isTrue);
      expect(characteristic.canWriteWithResponse, isTrue);
      expect(characteristic.canNotify, isTrue);
      expect(characteristic.notifying, isFalse);
      for (final (type, response) in [
        (BleWriteType.withResponse, 512),
        (BleWriteType.withoutResponse, 173),
      ]) {
        final maximum = link.maximumWriteLength(type);
        final reading = await fixture.nextRequest();
        expect(reading.call.method, 'maximum');
        expect(reading.call.arguments, {
          'version': 1,
          'generation': 1,
          'writeType': type.name,
        });
        reading.reply(response);
        expect(await maximum, response);
      }
      final notify = link.setNotify(characteristic, true);
      final pending = await fixture.nextRequest();
      expect(pending.call.method, 'notify');
      expect(pending.call.arguments, {
        'version': 1,
        'generation': 1,
        'service': 20,
        'characteristic': 30,
        'enabled': true,
      });
      pending.reply(true);
      expect(await notify, isTrue);

      final bytes = Uint8List.fromList([0xA1, 0xB2]);
      for (var copy = 0; copy < 2; copy++) {
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'notifying': true,
          'bytes': bytes,
        });
      }
      await fixture.emit({
        'type': 'notification',
        ..._characteristicSource,
        'notifying': true,
        'bytes': bytes,
        'error': 'operationFailed',
      });
      bytes[0] = 0;
      await fixture.emit({
        'type': 'notification',
        ..._characteristicSource,
        'notifying': true,
        'error': 'authentication',
      });
      await fixture.emit({
        'type': 'notifyState',
        ..._characteristicSource,
        'notifying': false,
      });
      await fixture.emit({
        'type': 'servicesInvalidated',
        'generation': 1,
        'peripheral': 12,
        'services': [20],
      });

      final values = events.whereType<BleNotification>().toList();
      expect(values.map((event) => event.sequence), [1, 2, 3, 4]);
      expect(values.first.bytes, [0xA1, 0xB2]);
      expect(() => values.first.bytes![0] = 0, throwsUnsupportedError);
      expect(values[1].bytes, [0xA1, 0xB2]);
      expect(values[2].bytes, [0xA1, 0xB2]);
      expect(values[2].error, BleFailure.operationFailed);
      expect(values[3].bytes, isNull);
      expect(values[3].error, BleFailure.authentication);
      expect(values.map((event) => event.characteristic), [30, 30, 30, 30]);
      expect((events[4] as BleNotifyState).notifying, isFalse);
      expect((events[5] as BleServicesInvalidated).services, [20]);
      await observer.cancel();
    },
  );

  test(
    'terminal events release the original link before operation failures',
    () async {
      for (final reason in ['connectFailed', 'disconnected']) {
        final fixture = FakeBleBackend();
        final link = await _attempt(fixture);
        final order = <String>[];
        final observer = fixture.events.listen((event) {
          if (event is! BleTerminal) return;
          expect(link.release, BleRelease.released);
          expect(event.localRequested, reason == 'connectFailed');
          order.add('terminal');
        });
        final connecting = link.connect();
        final connectError = expectLater(
          connecting,
          throwsA(_failure(BleFailure.aborted)),
        );
        final command = await fixture.nextRequest();
        expect(command.call.method, 'connect');
        expect(link.pendingOperations, {BleOperation.connect});
        final cancelling = link.cancel();
        final duplicate = link.cancel();
        final cancel = await fixture.nextRequest();
        expect(cancel.call.method, 'cancel');
        expect(fixture.hasWaitingRequest, isFalse);
        await _terminal(
          fixture,
          reason: reason,
          localRequested: reason == 'connectFailed',
        );
        command.fail('aborted');
        await connectError;
        order.add('operation');
        cancel.reply('pending');
        expect(await cancelling, BleRelease.released);
        expect(await duplicate, BleRelease.released);
        expect(order, ['terminal', 'operation']);
        expect(link.pendingOperations, isEmpty);
        expect(await link.cancel(), BleRelease.released);
        expect(fixture.hasWaitingRequest, isFalse);
        await observer.cancel();
      }
    },
  );

  test(
    'terminal before cancel does not submit a redundant native cancellation',
    () async {
      final fixture = FakeBleBackend();
      final link = await _attempt(fixture);
      await _terminal(fixture, reason: 'connectFailed');
      expect(await link.cancel(), BleRelease.released);
      expect(fixture.hasWaitingRequest, isFalse);
    },
  );

  test(
    'cancel preserves newer facts and retire has a separate receipt',
    () async {
      final fixture = FakeBleBackend();
      final link = await _attempt(fixture);
      final cancel = link.cancel();
      (await fixture.nextRequest()).reply('pending');
      expect(await cancel, BleRelease.pending);
      await fixture.emit({
        'type': 'terminal',
        'generation': 1,
        'peripheral': 12,
        'reason': 'adapterLost',
        'localRequested': true,
        'release': 'unknown',
        'error': 'unavailable',
      });
      expect(await link.cancel(), BleRelease.unknown);
      expect(fixture.hasWaitingRequest, isFalse);

      final retiring = link.retire();
      final retireRequest = await fixture.nextRequest();
      await _terminal(fixture);
      retireRequest.reply('unknown');
      expect(await retiring, BleRelease.unknown);
      expect(link.release, BleRelease.released);

      final retry = link.retire();
      (await fixture.nextRequest()).reply('released');
      expect(await retry, BleRelease.released);
      expect(await link.retire(), BleRelease.released);
      expect(fixture.hasWaitingRequest, isFalse);
      await fixture.detach();
    },
  );

  test('pending GATT futures settle independently and missing release stays unknown', () async {
    final fixture = FakeBleBackend();
    final link = await _attempt(fixture);
    final results = <Future<void>>[];
    final discover = link.discoverServices();
    results.add(expectLater(discover, throwsA(_failure(BleFailure.aborted))));
    final discovering = await fixture.nextRequest();
    final notify = link.setNotify(_characteristic, true);
    results.add(expectLater(notify, throwsA(_failure(BleFailure.aborted))));
    final notifying = await fixture.nextRequest();
    final write = link.write(1, _characteristic, Uint8List.fromList([1]));
    results.add(expectLater(write, throwsA(_failure(BleFailure.aborted))));
    final writing = await fixture.nextRequest();

    expect(link.pendingOperations, {
      BleOperation.discover,
      BleOperation.notify,
      BleOperation.write,
    });
    final cancel = link.cancel();
    (await fixture.nextRequest()).reply('unknown');
    expect(await cancel, BleRelease.unknown);
    final retire = link.retire();
    (await fixture.nextRequest()).reply('unknown');
    expect(await retire, BleRelease.unknown);
    expect(link.pendingWrites, {1});
    expect(link.submission(1), BleWriteSubmission.unknown);

    await _terminal(fixture);
    for (final request in [discovering, notifying, writing]) {
      request.fail('aborted');
    }
    await Future.wait(results);
    expect(link.release, BleRelease.released);
    expect(link.pendingOperations, isEmpty);
    expect(link.pendingWrites, isEmpty);
    expect(link.submission(1), BleWriteSubmission.unknown);
  });

  test('a submission fact requires native evidence and survives retirement and rebinding', () async {
    final fixture = FakeBleBackend();
    final first = await _attempt(fixture);
    final data = Uint8List.fromList([6, 9]);
    final sent = first.write(1, _characteristic, data);
    data[0] = 3;
    final writing = await fixture.nextRequest();
    expect(writing.call.method, 'write');
    expect(writing.call.arguments, {
      'version': 1,
      'generation': 1,
      'operation': 1,
      'service': 20,
      'characteristic': 30,
      'bytes': [6, 9],
    });
    expect(first.submission(1), BleWriteSubmission.unknown);
    await fixture.emit({
      'type': 'writeSubmission',
      'generation': 1,
      'peripheral': 12,
      'operation': 1,
      'submission': 'submitted',
    });
    expect(first.submission(1), BleWriteSubmission.submitted);
    expect(first.pendingWrites, {1});
    writing.reply();
    await sent;

    final rejected = first.write(2, _characteristic, data);
    final rejection = expectLater(
      rejected,
      throwsA(_failure(BleFailure.aborted)),
    );
    final rejecting = await fixture.nextRequest();
    await _terminal(fixture);
    rejecting.fail('aborted');
    await rejection;
    final retire = first.retire();
    (await fixture.nextRequest()).reply('released');
    expect(await retire, BleRelease.released);
    expect(await first.retire(), BleRelease.released);
    final second = await _attempt(fixture, generation: 2);
    await fixture.emit({
      'type': 'writeSubmission',
      'generation': 1,
      'peripheral': 12,
      'operation': 2,
      'submission': 'notSubmitted',
    });
    expect(first.submission(1), BleWriteSubmission.submitted);
    expect(first.submission(2), BleWriteSubmission.notSubmitted);
    expect(second.submission(2), BleWriteSubmission.unknown);
    await _terminal(fixture);
    expect(second.release, BleRelease.pending);
    await expectLater(
      second.setNotify(_characteristic, true),
      throwsA(_failure(BleFailure.invalidHandle)),
    );
    const rebound = BleGattCharacteristic(
      generation: 2,
      service: 20,
      instance: 30,
      uuid: '2A19',
      properties: 0x10,
      notifying: false,
    );
    final secondNotify = second.setNotify(rebound, true);
    (await fixture.nextRequest()).reply(true);
    expect(await secondNotify, isTrue);
  });

  test('a native sequence gap faults delivery but preserves cleanup', () async {
    final fixture = FakeBleBackend();
    final events = <BleEvent>[];
    final observer = fixture.events.listen(events.add);
    final link = await _attempt(fixture);

    Map<String, Object?> notification(int generation, int byte) => {
      'type': 'notification',
      ..._characteristicSource,
      'generation': generation,
      'notifying': true,
      'bytes': Uint8List.fromList([byte]),
    };

    await fixture.emit(notification(1, 1));
    fixture.skipEvent();
    await fixture.emit(notification(1, 3));
    await fixture.emit(notification(1, 4));
    expect(events, [isA<BleNotification>(), isA<BleBackendFault>()]);
    expect((events.last as BleBackendFault).failure, BleFailure.protocol);

    await _terminal(fixture);
    expect(events.last, isA<BleTerminal>());
    expect(link.release, BleRelease.released);
    final retirement = link.retire();
    (await fixture.nextRequest()).reply('released');
    expect(await retirement, BleRelease.released);
    await _attempt(fixture, generation: 2);
    await fixture.emit(notification(2, 6));
    expect((events.last as BleNotification).bytes, [6]);
    await observer.cancel();
  });

  test(
    'a terminal event on the first sequence gap still confirms release',
    () async {
      final fixture = FakeBleBackend();
      final events = <BleEvent>[];
      final observer = fixture.events.listen(events.add);
      final link = await _attempt(fixture);
      fixture.skipEvent();
      await _terminal(fixture);
      expect(events, [isA<BleBackendFault>(), isA<BleTerminal>()]);
      expect((events.first as BleBackendFault).failure, BleFailure.protocol);
      expect(link.release, BleRelease.released);
      await observer.cancel();
    },
  );

  for (final (label, invalid) in <(String, Map<String, Object?>)>[
    ('malformed payload', {'error': 'invalid-category'}),
    ('wrong peripheral', {'peripheral': 13}),
    ('duplicate sequence', {'sequence': 1}),
  ]) {
    test(
      'a $label stops notification delivery but keeps cleanup evidence',
      () async {
        final fixture = FakeBleBackend();
        final events = <BleEvent>[];
        final observer = fixture.events.listen(events.add);
        final link = await _attempt(fixture);
        final writing = link.write(1, _characteristic, Uint8List(1));
        final writeRequest = await fixture.nextRequest();
        final notification = {
          'type': 'notification',
          ..._characteristicSource,
          'notifying': true,
          'bytes': Uint8List(1),
        };

        await fixture.emit(notification);
        await fixture.emit({...notification, ...invalid});
        await fixture.emit(notification);
        expect(events, [isA<BleNotification>(), isA<BleBackendFault>()]);
        expect((events.last as BleBackendFault).failure, BleFailure.protocol);

        final rejected = expectLater(
          writing,
          throwsA(_failure(BleFailure.aborted)),
        );
        await fixture.emit({
          'type': 'writeSubmission',
          'generation': 1,
          'peripheral': 12,
          'operation': 1,
          'submission': 'submitted',
        });
        await _terminal(fixture);
        expect(events.last, isA<BleTerminal>());
        expect(link.submission(1), BleWriteSubmission.submitted);
        expect(link.release, BleRelease.released);
        writeRequest.fail('aborted');
        await rejected;
        final retirement = link.retire();
        (await fixture.nextRequest()).reply('released');
        expect(await retirement, BleRelease.released);
        await observer.cancel();
        await fixture.detach();
      },
    );
  }

  test('wire faults are observable and native messages cannot enter logs or exceptions', () async {
    const name = 'PrivateDevice-2250';
    const uuid = '8a43409b-279a-440a-8bbf-56fb122e4141';
    const pin = 'PIN-390144';
    const frame = 'private-frame-4820';
    final output = <String>[];
    await runZoned(
      () async {
        final fixture = FakeBleBackend();
        final events = <BleEvent>[];
        final observer = fixture.events.listen(events.add);
        final link = await _attempt(fixture);
        await fixture.emit({
          'type': 'discovery',
          'generation': 7,
          'peripheral': 12,
          'name': name,
        });
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'notifying': true,
          'bytes': Uint8List.fromList(frame.codeUnits),
        });
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'notifying': true,
          'error': 'authentication',
        });
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'notifying': true,
          'error': '$uuid $pin $frame',
        });
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'sequence': 1,
          'notifying': true,
          'bytes': Uint8List(1),
        });
        await fixture.emit({
          'type': 'notification',
          ..._characteristicSource,
          'peripheral': 13,
          'notifying': true,
          'bytes': Uint8List(1),
        });
        await fixture.emit({
          'version': 1.0,
          'type': 'adapter',
          'state': 'poweredOn',
          'authorization': 'allowedAlways',
        });

        final pending = link.connect();
        final outcome = pending.then<void>(
          (_) {
            fail('Expected a safe failure.');
          },
          onError: (Object error, StackTrace _) {
            expect(error, _failure(BleFailure.operationFailed));
            output.add(error.toString());
          },
        );
        (await fixture.nextRequest()).fail(
          '$uuid $pin',
          message: '$name $frame',
          details: {'uuid': uuid, 'bytes': Uint8List.fromList(frame.codeUnits)},
        );
        await outcome;
        expect((events.first as BleDiscovery).name, name);
        expect(
          String.fromCharCodes((events[1] as BleNotification).bytes!),
          frame,
        );
        expect((events[2] as BleNotification).bytes, isNull);
        expect((events[2] as BleNotification).error, BleFailure.authentication);
        expect(
          events.whereType<BleBackendFault>().map((event) => event.failure),
          [
            BleFailure.protocol,
            BleFailure.protocol,
            BleFailure.protocol,
            BleFailure.protocol,
          ],
        );
        await observer.cancel();
        // The boundary must leave application logging available.
        print('Unrelated application message');
      },
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => output.add(line),
      ),
    );
    expect(output, [
      'Bluetooth backend: operationFailed',
      'Unrelated application message',
    ]);
  });
}
