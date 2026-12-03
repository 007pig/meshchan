import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;

import 'support/fake_ble_backend.dart';

const _ready = {
  'version': 1,
  'state': 'poweredOn',
  'authorization': 'allowedAlways',
  'centralAllocations': 1,
  'peripheralAllocations': 0,
};
const _initial = {
  'version': 1,
  'state': 'uninitialized',
  'authorization': 'unknown',
  'centralAllocations': 0,
  'peripheralAllocations': 0,
};
const _released = {'stopped': true, 'observerSettled': true};
const _radio = 'private-radio-opaque-handle';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bind, read, reject and retire are passive', () async {
    final test = _DiscoveryFixture();
    final binding = test.binding;
    final changes = binding.changes.listen((_) {});
    expect(binding.snapshot.phase, BleDiscoveryPhase.inactive);
    expect(binding.resourcesReleased, isTrue);
    expect(binding.currentTarget, isNull);
    expect(test.native.hasWaitingRequest, isFalse);

    final read = binding.refreshAdapter();
    (await test.request('snapshot')).reply(_initial);
    await read;
    final cutoff = binding.newCutoff();
    test.clock.jump(BleDiscoveryOwner.scanBudget);
    expect(test.admit(cutoff), isNull);
    expect(test.native.hasWaitingRequest, isFalse);

    final stopped = changes.asFuture<void>();
    await test.close();
    await stopped;
    expect(binding.canScan, isFalse);
    expect(binding.resourcesReleased, isTrue);
  });

  test(
    'one cutoff includes admission, activation and permission wait',
    () async {
      final test = _DiscoveryFixture();
      final cutoff = test.binding.newCutoff();
      test.clock.jump(const Duration(seconds: 6));
      expect(test.admit(cutoff), 1);
      final activate = await test.request('activate');
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.waitingForAdapter);
      await test.adapter('unauthorized', 'notDetermined');
      activate.reply(_ready); // Older reply cannot overwrite the adapter event.
      await _flush();
      expect(test.native.hasWaitingRequest, isFalse);
      test.clock.jump(const Duration(seconds: 4));
      // Permission at the cutoff must lose even if the timer is still queued.
      await test.adapter('poweredOn', 'allowedAlways');
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.frozen);
      expect(test.binding.snapshot.candidates, isEmpty);
      expect(test.releases, [(1, BleDiscoveryRelease.released)]);
      expect(test.clock.pending, 0);
      expect(test.native.hasWaitingRequest, isFalse);
      await test.close();
    },
  );

  test(
    'permission can settle after an initial unknown activation reply',
    () async {
      final test = _DiscoveryFixture();
      expect(test.admit(), 1);
      (await test.request('activate')).reply({
        ..._ready,
        'state': 'unknown',
        'authorization': 'notDetermined',
      });
      await _flush();
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.waitingForAdapter);
      expect(test.native.hasWaitingRequest, isFalse);
      test.clock.jump(const Duration(seconds: 9));
      await test.adapter('poweredOn', 'allowedAlways');
      final start = await test.startCall(1);
      test.clock.jump(const Duration(seconds: 1));
      test.clock.fireDue();
      final stop = await test.stopCall(1);
      start.reply(); // Does not extend either the window or the release budget.
      stop.reply(_released);
      await _flush();
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.frozen);
      expect(test.binding.snapshot.candidates, isEmpty);
      await test.close();
    },
  );

  test(
    'Stop fences dispatch before activation and while activation awaits',
    () async {
      final test = _DiscoveryFixture();
      expect(test.admit(), 1);
      test.binding.stop();
      await _flush();
      expect(test.releases, [(1, BleDiscoveryRelease.released)]);
      expect(test.native.hasWaitingRequest, isFalse);

      expect(test.admit(), 2);
      final activating = await test.request('activate');
      test.binding.stop();
      test.binding.stop();
      await _flush();
      expect(test.releases.last, (2, BleDiscoveryRelease.released));
      expect(test.binding.resourcesReleased, isTrue);
      activating.reply(_ready);
      await _flush();
      expect(test.native.hasWaitingRequest, isFalse);
      expect(test.clock.pending, 0);
      await test.close();
    },
  );

  test(
    'deadline closes discovery both before and after the timer runs',
    () async {
      final test = _DiscoveryFixture();
      final start = await test.start(1);
      test.clock.jump(const Duration(seconds: 9));
      await test.discovery(1, 4, name: 'Before cutoff');
      final first = test.binding.snapshot.candidates.single;
      test.clock.jump(const Duration(seconds: 1));
      await test.discovery(1, 5, name: 'Exactly at cutoff');
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.stopping);
      expect(test.binding.snapshot.candidates, [first]);
      expect(test.binding.select(first.id), isNull);
      final stop = await test.stopCall(1);
      test.clock.fireDue(); // Already canceled by the advertisement-side check.
      await test.stopped(1); // Event establishes release before either reply.
      expect(test.binding.resourcesReleased, isTrue);
      expect(test.binding.select(first.id), isNotNull);

      await test.start(2, confirm: true);
      test.clock.jump(BleDiscoveryOwner.scanBudget);
      test.clock.fireDue();
      final secondStop = await test.stopCall(2);
      await test.discovery(1, 4, name: 'Old generation');
      await test.discovery(2, 4, name: 'Timer ran first');
      start.reply();
      stop.reply(_released);
      await test.stopped(1);
      expect(test.binding.resourcesReleased, isFalse);
      expect(test.binding.snapshot.candidates, isEmpty);
      secondStop.reply(_released);
      await _flush();
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.frozen);
      expect(test.binding.snapshot.candidates, isEmpty);
      await test.close();
    },
  );

  test(
    '64 retained rows preserve identity and accept duplicate updates',
    () async {
      final test = _DiscoveryFixture();
      await test.start(1, confirm: true);
      final updates = <BleDiscoverySnapshot>[];
      final subscriber = test.binding.changes.listen(updates.add)..pause();
      for (var peer = 1; peer <= 65; peer++) {
        await test.discovery(1, peer, name: peer < 3 ? 'Same name' : null);
        if (peer == 63) expect(test.binding.snapshot.full, isFalse);
      }
      final before = test.binding.snapshot;
      expect(before.candidates, hasLength(64));
      expect(before.full, isTrue);
      expect(before.candidates[0].name, before.candidates[1].name);
      expect(before.candidates[0].id, isNot(same(before.candidates[1].id)));
      expect(before.candidates.last.name, 'Unnamed Bluetooth device');
      expect(before.candidates.last.rssi, isNull);
      expect(() => before.candidates.clear(), throwsUnsupportedError);
      expect(test.binding.currentTarget, isNull);
      await test.discovery(
        1,
        1,
        name: '\u202E\x00Changed${'X' * 100}',
        rssi: -51,
      );
      final after = test.binding.snapshot;
      expect(after.candidates.first.id, same(before.candidates.first.id));
      expect(after.candidates.first.name, startsWith('Changed'));
      expect(after.candidates.first.name.runes, hasLength(78));
      expect(after.candidates.first.rssi, -51);
      expect(before.candidates.first.name, 'Same name');
      await test.discovery(1, 1, name: after.candidates.first.name);
      final withoutRssi = test.binding.snapshot;
      expect(withoutRssi.candidates, hasLength(64));
      expect(withoutRssi.candidates.first.id, same(before.candidates.first.id));
      expect(withoutRssi.candidates.first.rssi, isNull);
      expect(updates, isEmpty);
      subscriber.resume();
      await _flush();
      expect(updates, hasLength(1));
      await subscriber.cancel();
      await test.cleanStop(1);
      await test.close();
    },
  );

  test(
    'tokens are explicit, replaceable, scoped and survive normal attempt close',
    () async {
      final test = _DiscoveryFixture();
      await test.start(1, confirm: true);
      await test.discovery(1, 412, name: _radio);
      final row = test.binding.snapshot.candidates.single;
      expect(test.binding.currentTarget, isNull);
      expect(test.binding.select(row.id), isNull);
      await test.cleanStop(1);
      final first = test.binding.select(row.id)!;
      final second = test.binding.select(row.id)!;
      expect(first, isNot(second));
      expect(second.selectionId, isNot(contains(_radio)));
      expect(test.binding.resolve(first), isNull);
      expect(test.binding.resolve(BleTarget(selectionId: 'unknown')), isNull);
      expect(test.binding.resolve(second)?.peripheral, 412);
      expect(test.binding.resolve(second)?.scanGeneration, 1);
      expect(test.binding.resolve(second)?.runtimeGeneration, 1);
      expect(test.native.hasWaitingRequest, isFalse);
      test.binding.stop();
      expect(test.binding.resolve(second), isNotNull);

      // Exercise the real channel seam for an unopened connection and release.
      final creating = test.native.createConnection(
        generation: 1,
        scanGeneration: 1,
        peripheral: 412,
      );
      (await test.request('createConnection')).reply();
      final connection = await creating;
      expect(test.binding.select(row.id), isNull);
      expect(test.binding.clear(), isFalse);
      expect(test.admit(), isNull);
      expect(test.binding.currentTarget, second);
      final cancel = connection.cancel();
      (await test.request('cancel')).reply('released');
      expect(await cancel, BleRelease.released);
      final retire = connection.retire();
      (await test.request('retire')).reply('released');
      expect(await retire, BleRelease.released);
      expect(test.binding.resolve(second)?.peripheral, 412);

      await test.start(2, confirm: true);
      expect(test.binding.resolve(second), isNull);
      await test.cleanStop(2);
      expect(test.binding.snapshot.candidates, isEmpty);
      expect(test.binding.select(row.id), isNull);
      expect(test.binding.currentTarget, isNull);
      await test.close();
    },
  );

  test(
    'retirement clears scope and a later binding never reuses a scan ID',
    () async {
      final test = _DiscoveryFixture();
      await test.start(1, confirm: true);
      await test.discovery(1, 21, name: 'Old binding');
      await test.cleanStop(1);
      final firstBinding = test.binding;
      final firstRow = firstBinding.snapshot.candidates.single;
      final firstTarget = firstBinding.select(firstRow.id)!;
      firstBinding.retire();
      await firstBinding.settled;
      expect(firstBinding.currentTarget, isNull);
      expect(firstBinding.snapshot.candidates, isEmpty);
      test.binding = test.owner.bind(2);
      await test.start(2, confirm: true);
      await test.discovery(1, 21, name: 'Old callback');
      await test.discovery(2, 21, name: 'Reused peripheral handle');
      await test.cleanStop(2);
      expect(test.binding.select(firstRow.id), isNull);
      expect(test.binding.resolve(firstTarget), isNull);
      expect(firstBinding.resolve(firstTarget), isNull);
      final active = test.binding.select(
        test.binding.snapshot.candidates.single.id,
      )!;
      expect(test.binding.resolve(active)?.runtimeGeneration, 2);
      expect(test.binding.resolve(active)?.scanGeneration, 2);
      expect(test.binding.clear(), isTrue);
      expect(test.binding.resolve(active), isNull);
      await test.close();
    },
  );

  for (final (label, state, authorization, failure) in [
    (
      'adapter off',
      'poweredOff',
      'allowedAlways',
      BleDiscoveryFailure.bluetoothOff,
    ),
    (
      'authorization denied',
      'unauthorized',
      'denied',
      BleDiscoveryFailure.authorizationDenied,
    ),
    (
      'authorization restricted',
      'unauthorized',
      'restricted',
      BleDiscoveryFailure.authorizationRestricted,
    ),
    ('reset', 'resetting', 'allowedAlways', BleDiscoveryFailure.adapterReset),
    (
      'unsupported',
      'unsupported',
      'allowedAlways',
      BleDiscoveryFailure.unsupported,
    ),
    (
      'permission no longer determined',
      'unauthorized',
      'notDetermined',
      BleDiscoveryFailure.mappingLost,
    ),
  ]) {
    test(
      '$label revokes the mapping and fences an earlier passive read',
      () async {
        final test = _DiscoveryFixture();
        await test.start(1, confirm: true);
        await test.discovery(1, 99);
        await test.cleanStop(1);
        final row = test.binding.snapshot.candidates.single;
        final token = test.binding.select(row.id)!;
        final read = test.binding.refreshAdapter();
        final response = await test.request('snapshot');
        await test.adapter(state, authorization);
        response.reply(_ready);
        await read;
        expect(test.binding.snapshot.phase, BleDiscoveryPhase.failed);
        expect(test.binding.snapshot.failure, failure);
        expect(test.binding.snapshot.candidates, isEmpty);
        expect(test.binding.resolve(token), isNull);
        await test.adapter('poweredOn', 'allowedAlways');
        expect(test.binding.resolve(token), isNull);
        expect(test.binding.select(row.id), isNull);
        expect(test.native.hasWaitingRequest, isFalse);
        await test.close();
      },
    );
  }

  test('activate cannot restart after a newer denied event', () async {
    final test = _DiscoveryFixture();
    expect(test.admit(), 1);
    final activate = await test.request('activate');
    await test.adapter('unauthorized', 'denied');
    activate.reply(_ready);
    await _flush();
    expect(
      test.binding.snapshot.failure,
      BleDiscoveryFailure.authorizationDenied,
    );
    expect(test.binding.resourcesReleased, isTrue);
    expect(test.native.hasWaitingRequest, isFalse);
    await test.close();
  });

  test(
    'mapping loss and wire fault invalidate only valid matching scope',
    () async {
      final test = _DiscoveryFixture();
      await test.start(1, confirm: true);
      await test.discovery(1, 6);
      await test.cleanStop(1);
      final token = test.binding.select(
        test.binding.snapshot.candidates.single.id,
      )!;
      test.binding.invalidateMapping(2);
      expect(test.binding.resolve(token), isNotNull);
      test.binding.invalidateMapping(1);
      expect(test.binding.resolve(token), isNull);
      expect(test.binding.snapshot.failure, BleDiscoveryFailure.mappingLost);

      await test.start(2, confirm: true);
      await test.discovery(2, 6);
      await test.cleanStop(2);
      final next = test.binding.select(
        test.binding.snapshot.candidates.single.id,
      )!;
      test.native.skipEvent();
      await test.adapter('poweredOn', 'allowedAlways');
      expect(test.binding.snapshot.failure, BleDiscoveryFailure.backendFault);
      expect(test.binding.resolve(next), isNull);
      await test.close();
    },
  );

  test(
    'malformed Start and invalidHandle Stop retain unknown until paired proof',
    () async {
      final test = _DiscoveryFixture();
      final start = await test.start(1);
      start.reply(_radio);
      final stop = await test.stopCall(1);
      stop.fail('invalidHandle', message: _radio);
      await test.stopped(1, stopped: true, observerSettled: false);
      await test.stopped(1, stopped: false, observerSettled: true);
      await test.stopped(2);
      expect(test.binding.resourcesReleased, isFalse);
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.stopping);
      expect(test.binding.snapshot.failure, BleDiscoveryFailure.backendFault);
      expect(test.releases, isEmpty);
      test.clock.jump(BleDiscoveryOwner.releaseBudget);
      test.clock.fireDue();
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.releaseUnconfirmed);
      expect(
        test.binding.snapshot.failure,
        BleDiscoveryFailure.releaseUnconfirmed,
      );
      expect(test.admit(), isNull);
      expect(test.binding.clear(), isFalse);
      test.binding.retire();
      expect(test.binding.resourcesReleased, isFalse);
      expect(() => test.owner.bind(2), throwsStateError);
      expect(test.native.hasWaitingRequest, isFalse);
      await test.stopped(1);
      await test.binding.settled;
      expect(test.releases, [
        (1, BleDiscoveryRelease.unconfirmed),
        (1, BleDiscoveryRelease.released),
      ]);
      expect(test.binding.resourcesReleased, isTrue);
      expect(test.binding.currentTarget, isNull);
      await test.close();
    },
  );

  test(
    'fully paired stop reply wins over late events and repeated Stop',
    () async {
      final test = _DiscoveryFixture();
      final start = await test.start(1);
      test.binding.stop();
      final stop = await test.stopCall(1);
      test.binding.stop();
      stop.reply(_released);
      await test.binding.settled;
      expect(test.binding.resourcesReleased, isTrue);
      await test.discovery(1, 37);
      await test.stopped(1);
      start.reply();
      await _flush();
      expect(test.binding.snapshot.candidates, isEmpty);
      expect(test.releases, [(1, BleDiscoveryRelease.released)]);
      expect(test.native.hasWaitingRequest, isFalse);
      expect(test.clock.pending, 0);
      await test.close();
    },
  );

  test(
    'late stop evidence is observed even when its timer never runs',
    () async {
      final test = _DiscoveryFixture();
      final start = await test.start(1);
      await test.discovery(1, 21, name: _radio);
      test.native.skipEvent();
      await test.adapter('poweredOn', 'allowedAlways');
      final stop = await test.stopCall(1);
      expect(test.binding.snapshot.candidates, isEmpty);
      expect(test.binding.snapshot.failure, BleDiscoveryFailure.backendFault);
      expect(test.binding.resourcesReleased, isFalse);

      test.clock.jump(BleDiscoveryOwner.releaseBudget);
      await test.stopped(1);
      expect(test.releases, [
        (1, BleDiscoveryRelease.unconfirmed),
        (1, BleDiscoveryRelease.released),
      ]);
      expect(test.binding.resourcesReleased, isTrue);
      expect(test.binding.snapshot.phase, BleDiscoveryPhase.failed);
      expect(test.binding.snapshot.failure, BleDiscoveryFailure.backendFault);
      expect(test.clock.pending, 0);
      start.reply();
      stop.reply(_released);
      await test.close();
    },
  );
}

Future<void> _flush() => Future<void>(() {});

final class _DiscoveryFixture {
  final native = FakeBleBackend();
  final clock = _ManualClock();
  late final owner = BleDiscoveryOwner(native, clock: clock);
  late BleDiscoveryBinding binding = owner.bind(1);
  final releases = <(int, BleDiscoveryRelease)>[];

  int? admit([Duration? cutoff]) => binding.admit(
    cutoff: cutoff ?? binding.newCutoff(),
    onRelease: (generation, release) => releases.add((generation, release)),
  );

  Future<FakeBleRequest> request(String method) async {
    final request = await native.nextRequest();
    expect(request.call.method, method);
    return request;
  }

  Future<FakeBleRequest> start(int generation, {bool confirm = false}) async {
    expect(admit(), generation);
    (await request('activate')).reply(_ready);
    final call = await startCall(generation);
    if (confirm) {
      call.reply();
      await _flush();
    }
    return call;
  }

  Future<FakeBleRequest> startCall(int generation) async {
    final call = await request('scanStart');
    expect(call.call.arguments, {
      'version': 1,
      'generation': generation,
      'services': ['6E400001-B5A3-F393-E0A9-E50E24DCCA9E'],
    });
    return call;
  }

  Future<FakeBleRequest> stopCall(int generation) async {
    final call = await request('scanStop');
    expect(call.call.arguments, {'version': 1, 'generation': generation});
    return call;
  }

  Future<void> cleanStop(int generation) async {
    binding.stop();
    (await stopCall(generation)).reply(_released);
    await binding.settled;
  }

  Future<void> discovery(int generation, int peer, {String? name, int? rssi}) =>
      native.emit({
        'type': 'discovery',
        'generation': generation,
        'peripheral': peer,
        'name': name,
        'rssi': ?rssi,
      });

  Future<void> stopped(
    int generation, {
    bool stopped = true,
    bool observerSettled = true,
  }) => native.emit({
    'type': 'scanStopped',
    'generation': generation,
    'stopped': stopped,
    'observerSettled': observerSettled,
  });

  Future<void> adapter(String state, String authorization) => native.emit({
    'type': 'adapter',
    'state': state,
    'authorization': authorization,
  });

  Future<void> close() async {
    binding.retire();
    await binding.settled;
    await native.detach();
  }
}

final class _ManualClock implements BleDiscoveryClock {
  @override
  Duration now = Duration.zero;
  final _timers = <_ManualTimer>[];

  int get pending => _timers.where((timer) => timer.isActive).length;

  void jump(Duration amount) => now += amount;

  void fireDue() {
    for (final timer in _timers.toList()) {
      if (timer.isActive && timer.cutoff <= now) timer.fire();
    }
    _timers.removeWhere((timer) => !timer.isActive);
  }

  @override
  Timer schedule(Duration delay, void Function() wake) {
    final timer = _ManualTimer(now + delay, wake);
    _timers.add(timer);
    return timer;
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.cutoff, this._wake);

  final Duration cutoff;
  final void Function() _wake;
  @override
  bool isActive = true;
  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    isActive = false;
    tick++;
    _wake();
  }
}
