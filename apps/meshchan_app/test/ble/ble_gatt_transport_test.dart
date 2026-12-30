import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/ble/ble_worker_proxy.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshcore_link/meshcore_link.dart';

import 'support/fake_ble_backend.dart';

const _service = 20;
const _rx = 31;
const _tx = 32;
const _peripheral = 12;
const _nusUuid = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E';
const _rxUuid = '6E400002-B5A3-F393-E0A9-E50E24DCCA9E';
const _txUuid = '6E400003-B5A3-F393-E0A9-E50E24DCCA9E';
const _readyAdapter = {
  'version': 1,
  'state': 'poweredOn',
  'authorization': 'allowedAlways',
  'centralAllocations': 1,
  'peripheralAllocations': 0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Root broker', () {
    for (final failObserver in [false, true]) {
      test(
        'passive cancellation gates retirement, failed=$failObserver',
        () async {
          final native = FakeBleBackend();
          addTearDown(native.detach);
          final observer = Completer<void>();
          final waiting = Completer<void>();
          final backend = _GatedObserverBackend(
            native,
            observer.future,
            waiting.complete,
            gatePassive: true,
          );
          final owner = BleDiscoveryOwner(backend);
          final binding = owner.bind(1);
          final broker = BleRootBroker(binding);
          expect(broker.endpoint.runtime, 1);
          final result = _Outcome(broker.retire(peerLost: true));
          expect(broker.openPortCount, 2);
          expect(binding.observerRetired, isFalse);
          broker.workerExited();
          await waiting.future;
          expect(broker.openPortCount, 0);
          expect(binding.nativeResourcesReleased, isTrue);
          expect(binding.resourcesReleased, isFalse);
          expect(result.completed, isFalse);
          if (failObserver) {
            observer.completeError(
              StateError('Synthetic cancellation failure'),
            );
          } else {
            observer.complete();
          }
          await result.done;
          expect(backend._observations, 1);
          expect(backend.started, [1]);
          expect(backend.completed, failObserver ? isEmpty : equals([1]));
          expect(binding.observerRetired, !failObserver);
          expect(binding.observerReleaseFailed, failObserver);
          expect(binding.resourcesReleased, !failObserver);
          if (failObserver) {
            expect(result.error, _failure(BleGattFailure.cleanup));
            expect(() => owner.bind(2), throwsStateError);
          } else {
            expect(result.error, isNull);
          }
          expect(native.hasWaitingRequest, isFalse);
        },
      );
    }

    test(
      'a retained saved grant still needs a live physical mapping',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        final scope = fixture.discovery.resolve(grant.target)!;
        bridge.broker.retireSelection(grant.target);
        expect(fixture.discovery.currentTarget, isNull);
        fixture.discovery.invalidateMapping(scope.scanGeneration);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        expect(
          (await bridge.next<BleBridgeOpenFailed>()).failure,
          BleBridgeFailure.stale,
        );
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          BleBridgeFailure.stale,
        );
        bridge.close(1);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    test(
      'retiring the source during GATT setup preserves only that attempt',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        final enable = await fixture.enable();
        bridge.broker.retireSelection(grant.target);
        expect(fixture.discovery.currentTarget, isNull);
        enable.reply(true);
        await bridge.next<BleBridgeReady>();
        bridge.close(1);
        await bridge.next<BleBridgeTerminal>();
        await fixture.release(allowDisable: true);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        expect(
          (await bridge.preflightResult(2)).failure,
          BleBridgeFailure.stale,
        );
      },
    );

    for (final (step, failure, stage) in [
      ('connect', BleBridgeFailure.io, BleBridgeStage.connect),
      (
        'incompatible',
        BleBridgeFailure.incompatibleGatt,
        BleBridgeStage.discover,
      ),
      ('notify', BleBridgeFailure.io, BleBridgeStage.subscribe),
      ('unavailable', BleBridgeFailure.unavailable, BleBridgeStage.subscribe),
      (
        'peerAuthorization',
        BleBridgeFailure.peerAuthorization,
        BleBridgeStage.subscribe,
      ),
    ]) {
      test('projects $step failure and matching release', () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);

        switch (step) {
          case 'connect':
            final native = await fixture.advanceThrough('connect');
            native.fail('operationFailed', message: 'private-device-uuid');
          case 'incompatible':
            await fixture.discover([]);
          case 'notify':
            (await fixture.enable()).reply(false);
          case 'unavailable':
            (await fixture.enable()).fail('unavailable');
          case 'peerAuthorization':
            (await fixture.enable()).fail('peerAuthorization');
        }

        final opening = await bridge.next<BleBridgeOpenFailed>();
        expect(opening.failure, failure);
        expect(opening.stage, stage);
        final terminal = await bridge.next<BleBridgeTerminal>();
        expect(terminal.failure, failure);
        expect(terminal.stage, stage);
        expect('$opening $terminal', isNot(contains('private-device-uuid')));
        bridge.close(1);
        await fixture.release(allowDisable: stage == BleBridgeStage.subscribe);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
      });
    }

    test(
      'forced bridge retirement during notification setup has its own reason',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        await fixture.enable();

        final retirement = bridge.broker.retire(peerLost: true);
        expect(
          (await bridge.next<BleBridgeOpenFailed>()).failure,
          BleBridgeFailure.bridgeRetired,
        );
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          BleBridgeFailure.bridgeRetired,
        );
        bridge.close(1);
        await fixture.release(allowDisable: true);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        bridge.broker.workerExited();
        await retirement;
      },
    );

    test(
      'Worker exit fences writes and closes both ports before GATT settlement',
      () async {
        final observer = Completer<void>();
        final waiting = Completer<void>();
        final fixture = await _Fixture.selected(
          observerGate: observer.future,
          onObserverWait: waiting.complete,
        );
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        bridge.write(
          ready,
          1,
          Uint8List.fromList([0x16, 3]),
          budget: const Duration(seconds: 5),
        );
        final write = await fixture.request('write');
        await fixture.submission(1, BleWriteSubmission.submitted);
        expect(bridge.broker.openPortCount, 2);

        final observers = fixture.backend as _GatedObserverBackend;
        // Passive discovery is first, then the live GATT transport.
        expect(observers._observations, 2);
        expect(observers.started, isEmpty);
        // No Close from the vanished Worker. The native owner is independent.
        final retiring = _Outcome(bridge.broker.settled);
        bridge.broker.workerExited();
        await fixture.unconfirmedCancel();
        expect(bridge.broker.openPortCount, 0);
        expect(fixture.discovery.nativeResourcesReleased, isFalse);
        expect(retiring.completed, isFalse);
        await fixture.terminal(generation: fixture.generation + 1);
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(retiring.completed, isFalse);
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await waiting.future;
        expect(fixture.native.hasConnectionResources, isFalse);
        expect(fixture.discovery.nativeResourcesReleased, isFalse);
        expect(fixture.discovery.observerRetired, isFalse);
        expect(retiring.completed, isFalse);
        expect(observers.started, [2]);
        expect(observers.completed, isEmpty);
        write.reply();
        observer.complete();
        await retiring.done;
        expect(observers.started, [2, 1]);
        expect(observers.completed, [2, 1]);
        expect(retiring.error, isNull);
        expect(fixture.discovery.resourcesReleased, isTrue);
        expect(fixture.discovery.observerRetired, isTrue);
        expect(bridge.broker.idle, isTrue);
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    for (final phase in [
      'createConnection',
      'connect',
      'discoverServices',
      'discoverCharacteristics',
      'notify',
    ]) {
      test('Stop fences GATT preparation after a held $phase reply', () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        final held = await fixture.advanceThrough(phase);

        final retiring = _Outcome(bridge.broker.retire(peerLost: false));
        if (phase == 'connect') await fixture.connected();
        fixture.complete(held);
        // All local continuations run before the next event-loop turn.
        await _settle();
        expect(
          (await bridge.preflightResult(2)).failure,
          BleBridgeFailure.unavailable,
        );
        expect(fixture.native.hasWaitingRequest, isFalse);

        bridge.close(1, shutdown: 99);
        final failed = await bridge.next<BleBridgeOpenFailed>();
        expect(failed.failure, BleBridgeFailure.closed);
        expect(failed.nativeGeneration, fixture.generation);
        expect((await bridge.next<BleBridgeTerminal>()).shutdown, 99);
        await fixture.release(allowDisable: phase == 'notify');
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        bridge.broker.workerExited();
        await retiring.done;
        expect(retiring.error, isNull);
      });
    }

    for (final (error, failure) in [
      ('authentication', BleBridgeFailure.authentication),
      ('aborted', BleBridgeFailure.closed),
      ('dispatchFenced', BleBridgeFailure.closed),
      ('initializationDeadlineExpired', BleBridgeFailure.closed),
      ('evidenceExpired', BleBridgeFailure.closed),
    ]) {
      test('Stop reports a held discovery $error as ${failure.name}', () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        final discovery = await fixture.advanceThrough('discoverServices');

        final retiring = _Outcome(bridge.broker.retire(peerLost: false));
        discovery.fail(error);
        await _settle();
        final cleanupStartedBeforeClose = fixture.native.hasWaitingRequest;

        bridge.close(1, shutdown: 99);
        final open = await bridge.next<BleBridgeOpenFailed>();
        final terminal = await bridge.next<BleBridgeTerminal>();
        await fixture.release();
        final release = await bridge.next<BleBridgeRelease>();
        bridge.broker.workerExited();
        await retiring.done;

        final independentFailure = failure != BleBridgeFailure.closed;
        expect(open.failure, failure);
        expect(open.nativeGeneration, fixture.generation);
        expect(terminal.failure, failure);
        if (independentFailure) {
          expect(open.stage, BleBridgeStage.discover);
          expect(terminal.stage, BleBridgeStage.discover);
        }
        expect(terminal.shutdown, independentFailure ? isNull : 99);
        expect(cleanupStartedBeforeClose, independentFailure);
        expect(release.release, BleBridgeReleaseFact.released);
        expect(retiring.error, isNull);
      });
    }

    test(
      'retirement fences a queued write and Close reports no submission',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        await fixture.notification(Uint8List.fromList([42]));
        final frame = await bridge.next<BleBridgeFrame>();

        bridge.write(
          ready,
          5,
          Uint8List.fromList([7]),
          budget: const Duration(seconds: 5),
        );
        final retiring = _Outcome(bridge.broker.retire(peerLost: false));
        bridge.consume(frame, sequence: 3);
        // The reply proves that the root has processed both ordered messages
        // before the worker sends Close on the independent control port.
        final barrier = await bridge.preflightResult(2);
        expect(barrier.failure, BleBridgeFailure.unavailable);
        final nativeWrite = fixture.native.hasWaitingRequest
            ? await fixture.request('write')
            : null;

        bridge.close(1, write: 5, shutdown: 99);
        final terminal = await bridge.next<BleBridgeTerminal>();
        final result = await bridge.next<BleBridgeWriteResult>();
        await fixture.release(allowDisable: true);
        nativeWrite?.reply();
        final release = await bridge.next<BleBridgeRelease>();
        expect(nativeWrite, isNull);
        expect(terminal.shutdown, 99);
        expect(result.write, 5);
        expect(result.failure, BleBridgeFailure.closed);
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.submission, BleWriteSubmission.notSubmitted);
        bridge.broker.workerExited();
        await retiring.done;
        expect(retiring.error, isNull);
      },
    );

    test(
      'a platform-fenced write leaves cancellation to worker Close',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        bridge.write(
          ready,
          5,
          Uint8List.fromList([0x16, 3]),
          budget: const Duration(seconds: 5),
        );
        final queued = await fixture.request('write');

        final retiring = _Outcome(bridge.broker.retire(peerLost: false));
        queued.fail('dispatchFenced');
        await _settle();
        final cleanupStartedBeforeClose = fixture.native.hasWaitingRequest;
        bridge.close(1, write: 5, shutdown: 99);
        final terminal = await bridge.next<BleBridgeTerminal>();
        final result = await bridge.next<BleBridgeWriteResult>();
        await fixture.release(allowDisable: true);
        final release = await bridge.next<BleBridgeRelease>();
        bridge.broker.workerExited();
        await retiring.done;

        expect(cleanupStartedBeforeClose, isFalse);
        expect(terminal.shutdown, 99);
        expect(result.failure, BleBridgeFailure.closed);
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.submission, BleWriteSubmission.notSubmitted);
        expect(retiring.error, isNull);
      },
    );

    for (final (label, fireTimer, nativeError, submission, failure) in [
      (
        'root timer',
        true,
        'dispatchFenced',
        BleWriteSubmission.notSubmitted,
        BleBridgeFailure.closed,
      ),
      (
        'native expiry',
        false,
        'writeDeadlineExpired',
        BleWriteSubmission.notSubmitted,
        BleBridgeFailure.closed,
      ),
      (
        'late success',
        false,
        null,
        BleWriteSubmission.submitted,
        BleBridgeFailure.closed,
      ),
      (
        'independent write failure',
        false,
        'authentication',
        BleWriteSubmission.unknown,
        BleBridgeFailure.authentication,
      ),
    ]) {
      test('Stop handles $label before worker Close', () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        const budget = Duration(seconds: 5);
        bridge.write(ready, 5, Uint8List.fromList([0x16, 3]), budget: budget);
        final queued = await fixture.request('write');

        final retiring = _Outcome(bridge.broker.retire(peerLost: false));
        if (fireTimer) {
          fixture.clock.elapse(budget);
        } else {
          fixture.clock.jump(budget);
        }
        if (nativeError == null) {
          await fixture.submission(1, submission);
          queued.reply();
        } else {
          queued.fail(nativeError);
        }
        await _settle();
        final cleanupStartedBeforeClose = fixture.native.hasWaitingRequest;
        bridge.close(1, write: 5, shutdown: 99);
        final events = [
          await bridge.next<BleBridgeData>(),
          await bridge.next<BleBridgeData>(),
        ];
        await fixture.release(allowDisable: true);
        final release = await bridge.next<BleBridgeRelease>();
        bridge.broker.workerExited();
        await retiring.done;

        final independentFailure = failure != BleBridgeFailure.closed;
        expect(cleanupStartedBeforeClose, independentFailure);
        expect(
          events.whereType<BleBridgeTerminal>().single.shutdown,
          independentFailure ? isNull : 99,
        );
        expect(
          events.whereType<BleBridgeWriteResult>().single.failure,
          failure,
        );
        if (independentFailure) {
          expect(
            events.whereType<BleBridgeTerminal>().single.stage,
            BleBridgeStage.write,
          );
          expect(
            events.whereType<BleBridgeWriteResult>().single.stage,
            BleBridgeStage.write,
          );
        }
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.submission, submission);
        expect(retiring.error, isNull);
      });
    }

    test('native discovery failure at the Open cutoff reports initialization expiry', () async {
      final fixture = await _Fixture.selected();
      final bridge = _BridgeDriver(fixture);
      addTearDown(bridge.dispose);
      final grant = await bridge.prepare(1);
      bridge.commit(grant);
      bridge.open(grant, attempt: 1);
      final discovery = await fixture.advanceThrough('discoverServices');
      fixture.clock.jump(const Duration(seconds: 15));
      discovery.fail('operationFailed');
      final open = await bridge.next<BleBridgeOpenFailed>();
      expect(open.failure, BleBridgeFailure.expired);
      expect(open.nativeGeneration, fixture.generation);
      expect((await bridge.next<BleBridgeTerminal>()).failure, open.failure);
      bridge.close(1);
      await fixture.release();
      expect(
        (await bridge.next<BleBridgeRelease>()).release,
        BleBridgeReleaseFact.released,
      );
    });

    test('preflight keeps path identity across scans without I/O', () async {
      final fixture = _Fixture();
      final bridge = _BridgeDriver(fixture);
      addTearDown(bridge.dispose);
      const peer = '3CF6B0D8-3351-4DA2-9A61-B9E56C461551';
      await fixture.scanAndSelect(1, peerIdentity: peer);
      final first = await bridge.prepare(1);
      expect(first.path, greaterThan(0));
      expect(fixture.native.hasWaitingRequest, isFalse);
      expect(fixture.discovery.canScan, isTrue);

      await fixture.scanAndSelect(
        2,
        peerIdentity: peer.toLowerCase(),
        peripheral: 33,
      );
      final second = await bridge.prepare(2);
      expect(second.path, first.path);
      expect(second.target, isNot(first.target));

      await fixture.scanAndSelect(
        3,
        peerIdentity: '1136a831-1a97-404c-921a-8802e16db847',
        peripheral: 33,
      );
      final third = await bridge.prepare(3);
      expect(third.path, isNot(first.path));

      await fixture.scanAndSelect(4);
      expect((await bridge.prepare(4)).path, 0);
      expect(fixture.native.hasWaitingRequest, isFalse);
    });

    for (final length in [0, BleGattTransport.maxFrameLength + 1]) {
      test(
        'projects invalid incoming frame length $length at receive stage',
        () async {
          final fixture = await _Fixture.selected();
          final bridge = _BridgeDriver(fixture);
          addTearDown(bridge.dispose);
          final grant = await bridge.prepare(1);
          bridge.commit(grant);
          bridge.open(grant, attempt: 9);
          final notify = await fixture.enable();
          notify.reply(true);
          await bridge.next<BleBridgeReady>();

          await fixture.notification(Uint8List(length));
          final terminal = await bridge.next<BleBridgeTerminal>();
          bridge.close(9);
          await fixture.release(allowDisable: true);
          expect(
            (await bridge.next<BleBridgeRelease>()).release,
            BleBridgeReleaseFact.released,
          );
          expect(terminal.failure, BleBridgeFailure.capacity);
          expect(terminal.stage, BleBridgeStage.receive);
        },
      );
    }

    test(
      'Ready orders frames and root shares 16 credits with the mailbox',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 9);
        final notify = await fixture.enable();

        final payloads = [
          for (final size in [1, 173, 174, 176]) Uint8List(size),
        ];
        payloads[1][172] = 173;
        payloads[2][173] = 174;
        payloads[3][175] = 176;
        for (final payload in payloads) {
          await fixture.notification(payload);
        }
        final original = Uint8List.fromList(payloads.last);
        payloads.last[175] = 0;
        notify.reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        expect(ready.sequence, 1);
        expect(ready.sendLimit, 176);
        expect(ready.nativeGeneration, fixture.generation);

        // Leaving credit outstanding models frames in the worker mailbox and
        // frames transferred to a consumer that has yet to acknowledge them.
        for (var index = 0; index < 12; ++index) {
          await fixture.notification(original);
        }
        for (var index = 0; index < 16; ++index) {
          final frame = await bridge.next<BleBridgeFrame>();
          expect(frame.frame, index + 1);
          expect(frame.sequence, index + 2);
          expect(frame.bytes, index < 3 ? payloads[index] : original);
        }
        await fixture.notification(original);
        final terminal = await bridge.next<BleBridgeTerminal>();
        expect(terminal.sequence, 18);
        expect(terminal.failure, BleBridgeFailure.receiveOverflow);
        expect(fixture.discovery.canScan, isFalse);

        bridge.close(9);
        await fixture.release(allowDisable: true);
        final release = await bridge.next<BleBridgeRelease>();
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.nativeGeneration, fixture.generation);
        expect(fixture.discovery.canScan, isTrue);
        bridge.close(9);
        final replay = await bridge.next<BleBridgeRelease>();
        expect(replay.attempt, release.attempt);
        expect(replay.request, release.request);
        expect(replay.release, release.release);
        expect(replay.nativeGeneration, release.nativeGeneration);
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    test('Close can overtake Open and replay a no-submission fence', () async {
      final fixture = await _Fixture.selected();
      final bridge = _BridgeDriver(fixture);
      addTearDown(bridge.dispose);
      final grant = await bridge.prepare(1);
      bridge.commit(grant);
      bridge.close(9, write: 7);
      final first = await bridge.next<BleBridgeRelease>();
      expect(first.release, BleBridgeReleaseFact.released);
      expect(first.submission, BleWriteSubmission.notSubmitted);
      expect(first.nativeGeneration, isNull);
      bridge.open(grant, attempt: 9);
      // A correlated ordered reply fences the late Open's delivery.
      await bridge.prepare(2);
      bridge.close(9, write: 7);
      final duplicate = await bridge.next<BleBridgeRelease>();
      expect(duplicate.release, first.release);
      expect(duplicate.submission, first.submission);
      expect(fixture.native.hasWaitingRequest, isFalse);
    });

    test(
      'bridge dwell expires Open before allocating native resources',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1, budget: const Duration(seconds: 1));
        fixture.clock.jump(const Duration(seconds: 1));
        final failed = await bridge.next<BleBridgeOpenFailed>();
        expect(failed.failure, BleBridgeFailure.expired);
        expect(failed.nativeGeneration, isNull);
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          failed.failure,
        );
        bridge.close(1);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    test(
      'root mailbox dwell can expire evidence before the Session deadline',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(
          grant,
          attempt: 1,
          evidenceCutoff: fixture.clock.now + const Duration(seconds: 1),
        );
        fixture.clock.jump(const Duration(seconds: 1));
        final failed = await bridge.next<BleBridgeOpenFailed>();
        expect(failed.failure, BleBridgeFailure.evidenceExpired);
        expect(failed.nativeGeneration, isNull);
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          failed.failure,
        );
        bridge.close(1);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    test(
      'evidence expiring while native create is pending prevents connect',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(
          grant,
          attempt: 1,
          evidenceCutoff: fixture.clock.now + const Duration(seconds: 1),
        );
        final create = await fixture.request('createConnection');
        fixture.clock.jump(const Duration(seconds: 1));
        create.reply();
        final failed = await bridge.next<BleBridgeOpenFailed>();
        expect(failed.failure, BleBridgeFailure.evidenceExpired);
        expect(failed.nativeGeneration, fixture.generation);
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          failed.failure,
        );
        bridge.close(1);
        await fixture.release();
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
      },
    );

    test(
      'evidence expiring while notification enable is pending prevents Ready',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(
          grant,
          attempt: 1,
          evidenceCutoff: fixture.clock.now + const Duration(seconds: 1),
        );
        final notify = await fixture.enable();
        fixture.clock.jump(const Duration(seconds: 1));
        notify.reply(true);

        final failed = await bridge.next<BleBridgeOpenFailed>();
        expect(failed.failure, BleBridgeFailure.evidenceExpired);
        expect(failed.nativeGeneration, fixture.generation);
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          failed.failure,
        );
        bridge.close(1);
        await fixture.release(allowDisable: true);
        expect(
          (await bridge.next<BleBridgeRelease>()).release,
          BleBridgeReleaseFact.released,
        );
      },
    );

    for (final (nativeFailure, bridgeFailure) in [
      ('evidenceExpired', BleBridgeFailure.evidenceExpired),
      ('initializationDeadlineExpired', BleBridgeFailure.expired),
    ]) {
      test(
        'native connect rejects $nativeFailure before starting the radio',
        () async {
          final fixture = await _Fixture.selected();
          final bridge = _BridgeDriver(fixture);
          addTearDown(bridge.dispose);
          final grant = await bridge.prepare(1);
          bridge.commit(grant);
          const budget = Duration(seconds: 15);
          final initializationCutoff = fixture.clock.now + budget;
          final evidenceCutoff =
              fixture.clock.now + const Duration(seconds: 11);
          bridge.open(
            grant,
            attempt: 1,
            budget: budget,
            evidenceCutoff: evidenceCutoff,
          );
          final create = await fixture.request('createConnection');
          create.reply();
          final connect = await fixture.request('connect');
          // The native rejection must remain typed even if no Dart timer fired.
          connect.fail(nativeFailure);
          final failed = await bridge.next<BleBridgeOpenFailed>();
          final terminal = await bridge.next<BleBridgeTerminal>();
          bridge.close(1);
          await fixture.release();
          final release = await bridge.next<BleBridgeRelease>();

          expect(
            create.call.arguments,
            containsPair(
              'initializationCutoffMicros',
              initializationCutoff.inMicroseconds,
            ),
          );
          expect(
            create.call.arguments,
            containsPair('evidenceCutoffMicros', evidenceCutoff.inMicroseconds),
          );
          expect(failed.failure, bridgeFailure);
          expect(terminal.failure, bridgeFailure);
          expect(release.release, BleBridgeReleaseFact.released);
          expect(fixture.native.hasWaitingRequest, isFalse);
        },
      );
    }

    for (final whileArming in [false, true]) {
      test(
        'first write preserves no-submission evidence when proof expires '
        '${whileArming ? 'while arming the timer' : 'in the root mailbox'}',
        () async {
          final fixture = await _Fixture.selected();
          final bridge = _BridgeDriver(fixture);
          addTearDown(bridge.dispose);
          final grant = await bridge.prepare(1);
          bridge.commit(grant);
          const lifetime = Duration(seconds: 1);
          bridge.open(
            grant,
            attempt: 1,
            evidenceCutoff: fixture.clock.now + lifetime,
          );
          (await fixture.enable()).reply(true);
          final ready = await bridge.next<BleBridgeReady>();
          if (whileArming) {
            fixture.clock.onNextSchedule = () => fixture.clock.jump(lifetime);
          }
          bridge.write(
            ready,
            5,
            encodeDeviceQuery(
              appTargetVersion: meshCoreSessionAppTargetVersion,
            ),
            budget: const Duration(seconds: 5),
          );
          if (!whileArming) fixture.clock.jump(lifetime);

          final firstNativeCall = await fixture.native.nextRequest();
          final submitted = firstNativeCall.call.method == 'write';
          // Finish either path so an unexpected write fails without stranding
          // the test fixture's native cleanup.
          firstNativeCall.reply(submitted ? null : false);
          final first = await bridge.next<BleBridgeData>();
          bridge.close(1, write: 5);
          final second = await bridge.next<BleBridgeData>();
          await fixture.release(allowDisable: submitted);
          final release = await bridge.next<BleBridgeRelease>();

          expect(firstNativeCall.call.method, 'notify');
          expect((firstNativeCall.call.arguments as Map)['enabled'], isFalse);
          expect(
            first,
            isA<BleBridgeTerminal>().having(
              (terminal) => terminal.failure,
              'failure',
              BleBridgeFailure.evidenceExpired,
            ),
          );
          final result = second as BleBridgeWriteResult;
          expect(result.write, 5);
          expect(result.failure, BleBridgeFailure.evidenceExpired);
          expect(result.timeout, isNull);
          expect(release.release, BleBridgeReleaseFact.released);
          expect(release.submission, BleWriteSubmission.notSubmitted);
        },
      );
    }

    test(
      'native expiry after channel dwell is reported with no submission',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        const lifetime = Duration(seconds: 1);
        final evidenceCutoff = fixture.clock.now + lifetime;
        bridge.open(grant, attempt: 1, evidenceCutoff: evidenceCutoff);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        bridge.write(
          ready,
          5,
          encodeDeviceQuery(appTargetVersion: meshCoreSessionAppTargetVersion),
          budget: const Duration(seconds: 5),
        );
        final request = await fixture.request('write');
        fixture.clock.jump(lifetime);
        // The scoped method rejection arrives without a submission event.
        request.fail('evidenceExpired');
        final terminal = await bridge.next<BleBridgeTerminal>();
        final result = await bridge.next<BleBridgeWriteResult>();
        bridge.close(1, write: 5);
        await fixture.release(allowDisable: true);
        final release = await bridge.next<BleBridgeRelease>();

        expect(
          (request.call.arguments as Map)['evidenceCutoffMicros'],
          evidenceCutoff.inMicroseconds,
        );
        expect(terminal.failure, BleBridgeFailure.evidenceExpired);
        expect(result.failure, BleBridgeFailure.evidenceExpired);
        expect(result.write, 5);
        expect(result.timeout, isNull);
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.write, 5);
        expect(release.submission, BleWriteSubmission.notSubmitted);
      },
    );

    for (final timeout in BleBridgeTimeout.values) {
      test(
        'native Session expiry on a later write preserves $timeout',
        () async {
          final fixture = await _Fixture.selected();
          final bridge = _BridgeDriver(fixture);
          addTearDown(bridge.dispose);
          final grant = await bridge.prepare(1);
          bridge.commit(grant);
          bridge.open(grant, attempt: 1);
          (await fixture.enable()).reply(true);
          final ready = await bridge.next<BleBridgeReady>();
          const budget = Duration(seconds: 1);
          final cutoff = fixture.clock.now + budget;
          bridge.write(ready, 5, Uint8List.fromList([0x16, 3]), budget: budget);
          final first = await fixture.request('write');
          first.reply();
          expect((await bridge.next<BleBridgeWriteResult>()).failure, isNull);
          bridge._endpoint.ordered.send(
            BleBridgeWriteSettled(
              runtime: ready.runtime,
              attempt: ready.attempt,
              nativeGeneration: ready.nativeGeneration!,
              sequence: 3,
              write: 5,
            ),
          );

          fixture.clock.jump(const Duration(milliseconds: 250));
          final laterCutoff = fixture.clock.now + budget;
          bridge.write(
            ready,
            6,
            Uint8List.fromList([0x01]),
            budget: budget,
            sequence: 4,
            timeout: timeout,
          );
          final later = await fixture.request('write');
          // The native rejection alone must identify the timeout and prove that
          // this operation was never submitted, without a timer or event first.
          later.fail('writeDeadlineExpired');
          final reply = await bridge.next<BleBridgeData>();
          final terminal = await bridge.next<BleBridgeData>();
          bridge.close(1, write: 6);
          await fixture.release(allowDisable: true);
          final release = await bridge.next<BleBridgeRelease>();

          expect(
            (first.call.arguments as Map)['writeCutoffMicros'],
            cutoff.inMicroseconds,
          );
          expect(
            later.call.arguments,
            containsPair('writeCutoffMicros', laterCutoff.inMicroseconds),
          );
          expect(
            (later.call.arguments as Map)['evidenceCutoffMicros'],
            (first.call.arguments as Map)['evidenceCutoffMicros'],
          );
          expect(reply, isA<BleBridgeWriteResult>());
          final result = reply as BleBridgeWriteResult;
          expect(result.failure, BleBridgeFailure.expired);
          expect(result.write, 6);
          expect(result.timeout, timeout);
          expect(
            terminal,
            isA<BleBridgeTerminal>().having(
              (event) => event.failure,
              'failure',
              BleBridgeFailure.expired,
            ),
          );
          expect(release.release, BleBridgeReleaseFact.released);
          expect(release.write, 6);
          expect(release.submission, BleWriteSubmission.notSubmitted);
        },
      );
    }

    test(
      'cutoff reached while arming a write reports no native submission',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        bridge.open(grant, attempt: 1);
        (await fixture.enable()).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        const budget = Duration(seconds: 1);
        fixture.clock.onNextSchedule = () => fixture.clock.jump(budget);
        bridge.write(ready, 5, Uint8List.fromList([7]), budget: budget);

        final firstNativeCall = await fixture.native.nextRequest();
        if (firstNativeCall.call.method == 'write') {
          firstNativeCall.reply();
        } else {
          firstNativeCall.reply(false);
        }
        final failed = await bridge.next<BleBridgeWriteResult>();
        expect(failed.write, 5);
        expect(failed.failure, BleBridgeFailure.expired);
        expect(failed.timeout, BleBridgeTimeout.request);
        expect(
          (await bridge.next<BleBridgeTerminal>()).failure,
          failed.failure,
        );
        bridge.close(1, write: 5);
        await fixture.release(
          allowDisable: firstNativeCall.call.method == 'write',
        );
        final release = await bridge.next<BleBridgeRelease>();
        expect(release.release, BleBridgeReleaseFact.released);
        expect(firstNativeCall.call.method, 'notify');
        expect((firstNativeCall.call.arguments as Map)['enabled'], isFalse);
        expect(release.submission, BleWriteSubmission.notSubmitted);
      },
    );

    test(
      'write uses Session budget and late release carries native submission',
      () async {
        final fixture = await _Fixture.selected();
        final bridge = _BridgeDriver(fixture);
        addTearDown(bridge.dispose);
        final grant = await bridge.prepare(1);
        bridge.commit(grant);
        final evidenceCutoff = fixture.clock.now + const Duration(minutes: 1);
        bridge.open(
          grant,
          attempt: 1,
          budget: const Duration(seconds: 30),
          evidenceCutoff: evidenceCutoff,
        );
        final create = await fixture.request('createConnection');
        fixture.clock.elapse(const Duration(seconds: 16));
        expect(fixture.native.hasWaitingRequest, isFalse);
        create.reply();
        final connect = await fixture.request('connect');
        await fixture.connected();
        connect.reply();
        (await fixture.request('discoverServices')).reply();
        (await fixture.request('discoverCharacteristics')).reply(_gatt());
        (await fixture.request('maximum')).reply(176);
        (await fixture.request('notify')).reply(true);
        final ready = await bridge.next<BleBridgeReady>();
        final source = Uint8List.fromList([7, 8, 9]);
        const writeBudget = Duration(seconds: 12);
        final writeCutoff = fixture.clock.now + writeBudget;
        bridge.write(ready, 5, source, budget: writeBudget);
        source[2] = 100;
        final sending = await fixture.write(
          1,
          [7, 8, 9],
          writeCutoff: writeCutoff,
          evidenceCutoff: evidenceCutoff,
        );
        await fixture.submission(1, BleWriteSubmission.submitted);
        fixture.clock.elapse(const Duration(seconds: 6));
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.notification(Uint8List.fromList([42]));
        expect((await bridge.next<BleBridgeFrame>()).bytes, [42]);
        sending.reply();
        expect((await bridge.next<BleBridgeWriteResult>()).failure, isNull);

        final normalRetirement = _Outcome(
          bridge.broker.retire(peerLost: false),
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
        bridge.close(1, write: 5, shutdown: 99);
        expect((await bridge.next<BleBridgeTerminal>()).shutdown, 99);
        await fixture.unconfirmedCancel();
        fixture.clock.elapse(const Duration(seconds: 10));
        final unknown = await bridge.next<BleBridgeRelease>();
        expect(unknown.release, BleBridgeReleaseFact.unknown);
        expect(unknown.submission, BleWriteSubmission.submitted);
        expect(fixture.discovery.canScan, isFalse);
        expect(normalRetirement.completed, isFalse);

        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        final released = await bridge.next<BleBridgeRelease>();
        expect(released.release, BleBridgeReleaseFact.released);
        expect(released.submission, BleWriteSubmission.submitted);
        expect(released.nativeGeneration, fixture.generation);
        expect(normalRetirement.completed, isFalse);
        bridge.broker.workerExited();
        await normalRetirement.done;
        expect(normalRetirement.error, isNull);
      },
    );
  });

  group('Attempt admission', () {
    test(
      'construction and close before open are passive and single-use',
      () async {
        final fixture = _Fixture();
        final link = fixture.owner.createTransport(
          BleTarget(selectionId: 'private-unresolved-token'),
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
        final done = link.frames.drain<void>();
        final close = link.close();
        expect(link.close(), same(close));
        await close;
        await done;
        await expectLater(
          Future.sync(link.open),
          throwsA(isA<BleGattException>()),
        );
        expect(() => link.frames.listen((_) {}), throwsStateError);
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );

    test(
      'open without a consumer and canceled or paused consumers do no I/O',
      () async {
        final fixture = await _Fixture.selected();
        final missing = fixture.link();
        await expectLater(
          Future.sync(missing.open),
          throwsA(isA<BleGattException>()),
        );
        await missing.close();
        for (final pause in [false, true]) {
          final link = fixture.link();
          final subscription = link.frames.listen((_) {});
          if (pause) {
            subscription.pause();
          } else {
            await subscription.cancel();
          }
          await expectLater(
            Future.sync(link.open),
            throwsA(isA<BleGattException>()),
          );
          await link.close();
          await subscription.cancel();
        }
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );

    test('an unresolved, replaced, prior scan, or prior runtime token never creates', () async {
      final fixture = await _Fixture.selected();
      final earlier = fixture.selectedTarget;
      final replaced = fixture.discovery.select(
        fixture.discovery.snapshot.candidates.single.id,
      )!;
      final invalid = [
        BleTarget(selectionId: 'private-unresolved-token'),
        earlier,
      ];
      for (final target in invalid) {
        final link = fixture.link(target: target);
        final observed = _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        await _settle();
        expect(opening.error, isNotNull);
        expect('${opening.error}', isNot(contains(target.selectionId)));
        await link.close();
        await observed.subscription.cancel();
        expect(fixture.native.hasWaitingRequest, isFalse);
      }

      await fixture.scanAndSelect(2);
      final oldScan = fixture.link(target: replaced);
      _Frames(oldScan);
      await expectLater(
        Future.sync(oldScan.open),
        throwsA(isA<BleGattException>()),
      );
      await oldScan.close();
      final oldRuntimeToken = fixture.selectedTarget;
      await fixture.owner.retire();
      fixture.owner = fixture.root.bindOwnedHarness(2);
      await fixture.scanAndSelect(3);
      final oldRuntime = fixture.link(target: oldRuntimeToken);
      _Frames(oldRuntime);
      await expectLater(
        Future.sync(oldRuntime.open),
        throwsA(isA<BleGattException>()),
      );
      await oldRuntime.close();
      expect(fixture.native.hasWaitingRequest, isFalse);
      await fixture.dispose();
    });

    test(
      'the synchronous lease fences scans and selection before create',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        expect(fixture.native.hasConnectionResources, isFalse);
        expect(fixture.discovery.canScan, isFalse);
        expect(fixture.discovery.clear(), isFalse);
        expect(
          fixture.discovery.select(
            fixture.discovery.snapshot.candidates.single.id,
          ),
          isNull,
        );

        final second = fixture.link();
        _Frames(second);
        await expectLater(
          Future.sync(second.open),
          throwsA(isA<BleGattException>()),
        );
        final create = await fixture.request('createConnection');
        await expectLater(
          Future.sync(link.open),
          throwsA(isA<BleGattException>()),
        );
        final close = link.close();
        await fixture.release();
        await close;
        await opening.done;
        expect(opening.error, isNotNull);
        create.reply();
        await _settle();
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
        expect(fixture.native.hasWaitingRequest, isFalse);
        await second.close();
        await fixture.dispose();
      },
    );

    test(
      'invalidating after admission fences the pre-create continuation',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final scan = fixture.discovery
            .resolve(fixture.selectedTarget)!
            .scanGeneration;
        fixture.discovery.invalidateMapping(scan);
        await opening.done;
        expect(opening.error, isNotNull);
        await link.close();
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNull);
        await fixture.dispose();
      },
    );

    test(
      'an expired originating cutoff does not submit native create',
      () async {
        final fixture = await _Fixture.selected();
        final cutoff = fixture.discovery.cutoffAfter(
          const Duration(seconds: 1),
        );
        fixture.clock.elapse(const Duration(seconds: 1));
        final link = fixture.link(cutoff: cutoff);
        _Frames(link);
        await expectLater(
          Future.sync(link.open),
          throwsA(isA<BleGattException>()),
        );
        await link.close();
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );
  });

  group('GATT identity and readiness', () {
    final rx = _characteristic(_rx, _rxUuid, 0x0c);
    final tx = _characteristic(_tx, _txUuid, 0x10);
    final normal = _gatt();
    final incompatible = <String, List<Map<String, Object?>>>{
      'missing service': [],
      'duplicate NUS': [
        ...normal,
        _serviceRow(21, [rx, tx]),
      ],
      'missing RX': [
        _serviceRow(_service, [tx]),
      ],
      'missing TX': [
        _serviceRow(_service, [rx]),
      ],
      'duplicate RX': [
        _serviceRow(_service, [rx, tx, _characteristic(33, _rxUuid, 0x08)]),
      ],
      'duplicate TX': [
        _serviceRow(_service, [rx, tx, _characteristic(33, _txUuid, 0x10)]),
      ],
      'one instance in two roles': [
        _serviceRow(_service, [rx, _characteristic(_rx, _txUuid, 0x10)]),
      ],
      'RX supports only without-response': [
        _serviceRow(_service, [_characteristic(_rx, _rxUuid, 0x04), tx]),
      ],
      'TX supports only indicate': [
        _serviceRow(_service, [rx, _characteristic(_tx, _txUuid, 0x20)]),
      ],
    };

    for (final item in incompatible.entries) {
      test(
        '${item.key} fails before enabling TX and keeps the scan mapping',
        () async {
          final fixture = await _Fixture.selected();
          final link = fixture.link();
          final frames = _Frames(link);
          final opening = _Outcome(Future.sync(link.open));
          await fixture.discover(item.value);
          await opening.done;
          expect(opening.error, isNotNull);
          await fixture.release();
          await link.close();
          expect(frames.values, isEmpty);
          expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
          expect(fixture.native.hasWaitingRequest, isFalse);
          await fixture.dispose();
        },
      );
    }

    test('zero API maximum fails before enabling TX', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      _Frames(link);
      final opening = _Outcome(Future.sync(link.open));
      await fixture.discover(_gatt());
      (await fixture.request('maximum')).reply(0);
      await opening.done;
      expect(opening.error, _failure(BleGattFailure.incompatibleGatt));
      await fixture.release();
      await link.close();
      expect(fixture.native.hasWaitingRequest, isFalse);
      await fixture.dispose();
    });

    test('a successful notify reply at the originating cutoff cannot open', () async {
      final fixture = await _Fixture.selected();
      final budget = const Duration(seconds: 3);
      final link = fixture.link(cutoff: fixture.discovery.cutoffAfter(budget));
      final frames = _Frames(link);
      final opening = _Outcome(Future.sync(link.open));
      final enable = await fixture.enable();
      await fixture.notification(Uint8List.fromList([20]));
      // The reply path must check the same cutoff even before the queued timer.
      fixture.clock.jump(budget);
      enable.reply(true);
      await opening.done;
      expect(opening.error, _failure(BleGattFailure.deadline));
      await fixture.release(allowDisable: true);
      await link.close();
      expect(frames.values, isEmpty);
      expect(frames.errors, [_failure(BleGattFailure.deadline)]);
      await fixture.dispose();
    });

    test(
      'matching early notifications are published in order after ready',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link(observeWithoutResponseMaximum: true);
        final order = <String>[];
        final frames = _Frames(
          link,
          onData: (bytes) => order.add('frame:${bytes.first}'),
        );
        final opening = _Outcome(
          Future.sync(link.open).then((_) => order.add('ready')),
        );
        final enable = await fixture.enable(withoutResponseMaximum: 181);
        final source = Uint8List.fromList([0xff, 1, 2, 0xee]);
        final view = Uint8List.sublistView(source, 1, 3);
        final nativeValue = fixture.notification(view);
        source.fillRange(0, source.length, 0);
        await nativeValue;
        await fixture.notifyState();
        await fixture.notification(Uint8List.fromList([1, 2]));
        await fixture.notification(Uint8List.fromList([3]));
        await _settle();
        expect(order, isEmpty);
        expect(opening.completed, isFalse);

        enable.reply(true);
        await opening.done;
        await _settle();
        expect(opening.error, isNull);
        expect(link.withResponseMaximum, 512);
        expect(link.withoutResponseMaximum, 181);
        expect(link.sendLimit, 176);
        expect(order, ['ready', 'frame:1', 'frame:1', 'frame:3']);
        expect(frames.values, [
          [1, 2],
          [1, 2],
          [3],
        ]);
        await fixture.closeReady(link);
        expect(frames.errors, isEmpty);
        await fixture.dispose();
      },
    );

    for (final returnedState in [false, null]) {
      test(
        'failed or unconfirmed notify enable retires all staged frames ($returnedState)',
        () async {
          final fixture = await _Fixture.selected();
          final link = fixture.link();
          final frames = _Frames(link);
          final opening = _Outcome(Future.sync(link.open));
          final enable = await fixture.enable();
          await fixture.notification(Uint8List.fromList([1]));
          if (returnedState == null) {
            enable.fail('authentication', message: 'private-pin-and-device');
          } else {
            enable.reply(returnedState);
          }
          await opening.done;
          expect(opening.error, isNotNull);
          expect('${opening.error}', isNot(contains('private-pin-and-device')));
          await fixture.release(allowDisable: true);
          await link.close();
          expect(frames.values, isEmpty);
          await fixture.dispose();
        },
      );
    }
  });

  group('Frame and write semantics', () {
    test(
      '1 through 176 bytes pass as one write and one notification each',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        await fixture.open(link);
        for (final (index, length) in [1, 173, 174, 175, 176].indexed) {
          final operation = index + 1;
          final contents = Uint8List.fromList(
            List.generate(length, (i) => (i * 13 + length) & 0xff),
          );
          final storage = Uint8List(length + 4)
            ..setRange(2, 2 + length, contents);
          final sending = _Outcome(
            Future.sync(
              () =>
                  link.sendFrame(Uint8List.sublistView(storage, 2, 2 + length)),
            ),
          );
          storage.fillRange(0, storage.length, 0);
          final write = await fixture.write(operation, contents);
          expect(link.lastWriteOperation, operation);
          expect(link.submission(operation), BleWriteSubmission.unknown);

          await fixture.notification(contents);
          await _settle();
          expect(frames.values.last, contents);
          expect(sending.completed, isFalse);
          await fixture.submission(operation, BleWriteSubmission.submitted);
          write.reply();
          await sending.done;
          expect(sending.error, isNull);
          expect(link.submission(operation), BleWriteSubmission.submitted);
          expect(fixture.native.hasWaitingRequest, isFalse);
        }
        expect(frames.values.map((bytes) => bytes.length), [
          1,
          173,
          174,
          175,
          176,
        ]);
        await fixture.closeReady(link);
        await fixture.dispose();
      },
    );

    for (final (api, qualified, limit) in <(int, int?, int)>[
      (173, null, 173),
      (175, null, 175),
      (176, null, 176),
      (512, 81, 81),
      (512, null, 176),
    ]) {
      test('send capacity uses min(176, $api, $qualified) = $limit', () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link(qualified: qualified);
        final frames = _Frames(link);
        await fixture.open(link, maximum: api);
        expect(link.sendLimit, limit);
        for (final bytes in [
          Uint8List(0),
          Uint8List(limit + 1),
          Uint8List(177),
        ]) {
          await expectLater(
            Future.sync(() => link.sendFrame(bytes)),
            throwsA(isA<BleGattException>()),
          );
        }
        expect(link.lastWriteOperation, 0);
        expect(fixture.native.hasWaitingRequest, isFalse);

        final maximum = Uint8List(limit)..[limit - 1] = 100;
        final sending = Future.sync(() => link.sendFrame(maximum));
        (await fixture.write(1, maximum)).reply();
        await sending;
        expect(link.submission(1), BleWriteSubmission.unknown);
        await fixture.notification(Uint8List(176)..[175] = 71);
        await _settle();
        expect(frames.values.single.length, 176);
        expect(frames.values.single.last, 71);
        await fixture.closeReady(link);
        await expectLater(
          Future.sync(() => link.sendFrame(maximum)),
          throwsA(isA<BleGattException>()),
        );
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      });
    }

    test(
      'one logical write and a late submission fact stay operation-scoped',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        await fixture.open(link);
        final first = Future.sync(
          () => link.sendFrame(Uint8List.fromList([1])),
        );
        final write = await fixture.write(1, [1]);
        await expectLater(
          Future.sync(() => link.sendFrame(Uint8List.fromList([2]))),
          throwsA(isA<BleGattException>()),
        );
        expect(link.lastWriteOperation, 1);
        expect(fixture.native.hasWaitingRequest, isFalse);
        write.reply();
        await first;

        final second = _Outcome(
          Future.sync(() => link.sendFrame(Uint8List.fromList([2]))),
        );
        final next = await fixture.write(2, [2]);
        await fixture.submission(1, BleWriteSubmission.submitted);
        await fixture.notification(Uint8List.fromList([0]));
        await _settle();
        expect(frames.values, [
          [0],
        ]);
        expect(link.submission(1), BleWriteSubmission.submitted);
        expect(link.submission(2), BleWriteSubmission.unknown);
        expect(second.completed, isFalse);
        next.reply();
        await second.done;
        expect(second.error, isNull);
        await fixture.closeReady(link);
        await fixture.dispose();
      },
    );

    test('an expired write cutoff rejects before native write', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      _Frames(link);
      await fixture.open(link);
      final cutoff = fixture.discovery.cutoffAfter(const Duration(seconds: 1));
      fixture.clock.elapse(const Duration(seconds: 1));
      await expectLater(
        Future.sync(
          () => link.sendFrameBefore(Uint8List.fromList([1]), cutoff: cutoff),
        ),
        throwsA(_failure(BleGattFailure.deadline)),
      );
      expect(link.lastWriteOperation, 0);
      await fixture.closeReady(link);
      expect(fixture.native.hasWaitingRequest, isFalse);
      await fixture.dispose();
    });

    test(
      'a timed-out write retains unknown submission until native evidence',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        await fixture.open(link);
        final sending = _Outcome(
          Future.sync(() => link.sendFrame(Uint8List.fromList([4]))),
        );
        final write = await fixture.write(1, [4]);
        fixture.clock.elapse(const Duration(seconds: 5));
        await sending.done;
        expect(sending.error, _failure(BleGattFailure.deadline));
        expect(link.submission(1), BleWriteSubmission.unknown);
        await fixture.closeReady(link);
        await fixture.submission(1, BleWriteSubmission.submitted);
        write.reply();
        await _settle();
        expect(link.submission(1), BleWriteSubmission.submitted);
        expect(frames.errors, [_failure(BleGattFailure.deadline)]);
        await fixture.dispose();
      },
    );
  });

  group('Receiving and scoped control', () {
    for (final (error, failure) in [
      (null, BleGattFailure.subscriptionLost),
      (BleFailure.authentication, BleGattFailure.backend),
    ]) {
      test(
        'notifying false with no bytes projects ${error?.name ?? 'subscription loss'} through the Darwin channel',
        () async {
          final fixture = await _Fixture.selected();
          final link = fixture.link();
          final frames = _Frames(link);
          await fixture.open(link);
          await fixture.notification(
            null,
            notifying: false,
            error: error?.name,
          );
          await fixture.release(allowDisable: true);
          await link.close();
          await _settle();
          expect(frames.values, isEmpty);
          expect(frames.errors, [_failure(failure)]);
          expect(
            (frames.errors.single as BleGattException).backendFailure,
            error,
          );
          await fixture.dispose();
        },
      );
    }

    final faults = <String, Future<void> Function(_Fixture)>{
      'notification error with a value': (fixture) =>
          fixture.notification(Uint8List(1), error: 'authentication'),
      'notification error without a value': (fixture) =>
          fixture.notification(null, error: 'operationFailed'),
      'successful notification with no value': (fixture) =>
          fixture.notification(null),
      'empty value': (fixture) => fixture.notification(Uint8List(0)),
      'oversize value': (fixture) => fixture.notification(Uint8List(177)),
      'wrong peripheral': (fixture) =>
          fixture.notification(Uint8List(1), peripheral: _peripheral + 1),
      'wrong service': (fixture) =>
          fixture.notification(Uint8List(1), service: _service + 1),
      'wrong characteristic': (fixture) =>
          fixture.notification(Uint8List(1), characteristic: _rx),
      'notification with no actual subscription': (fixture) =>
          fixture.notification(Uint8List(1), notifying: false),
      'unexpected notify-state loss': (fixture) =>
          fixture.notifyState(notifying: false),
      'selected service invalidation': (fixture) => fixture.native.emit({
        'type': 'servicesInvalidated',
        'generation': fixture.generation,
        'peripheral': _peripheral,
        'services': [_service],
      }),
      'sequence gap': (fixture) {
        fixture.native.skipEvent();
        return fixture.notification(Uint8List(1));
      },
      'duplicate sequence': (fixture) =>
          fixture.notification(Uint8List(1), sequence: 1),
    };

    for (final item in faults.entries) {
      test(
        '${item.key} faults the attempt without publishing a value',
        () async {
          final fixture = await _Fixture.selected();
          final link = fixture.link();
          final frames = _Frames(link);
          await fixture.open(link);
          await item.value(fixture);
          await fixture.release(allowDisable: true);
          await link.close();
          await _settle();
          expect(frames.values, isEmpty);
          expect(frames.errors, hasLength(1));
          expect(fixture.native.hasWaitingRequest, isFalse);
          await fixture.dispose();
        },
      );
    }

    test(
      'adapter loss invalidates selection without proving native release',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        await fixture.open(link);
        await fixture.native.emit({
          'type': 'adapter',
          'state': 'unauthorized',
          'authorization': 'denied',
        });
        final close = _Outcome(link.close());
        await fixture.unconfirmedCancel();
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNull);
        expect(fixture.discovery.canScan, isFalse);
        expect(close.completed, isFalse);
        await fixture.terminal(reason: 'adapterLost', release: 'unknown');
        await _settle();
        expect(close.completed, isFalse);
        expect(fixture.native.hasConnectionResources, isTrue);
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await close.done;
        expect(close.error, isNull);
        expect(frames.errors, hasLength(1));
        await fixture.dispose();
      },
    );

    test(
      'the seventeenth pre-ready value faults and bypasses the full queue',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final enable = await fixture.enable();
        for (var index = 0; index < 16; index++) {
          await fixture.notification(Uint8List.fromList([index]));
        }
        expect(opening.completed, isFalse);
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(frames.values, isEmpty);
        await fixture.notification(Uint8List.fromList([16]));
        await fixture.release(allowDisable: true);
        await link.close();
        await opening.done;
        enable.reply(true);
        await _settle();
        expect(opening.error, isNotNull);
        expect(frames.errors, hasLength(1));
        expect(frames.values, isEmpty);
        await fixture.dispose();
      },
    );

    test(
      'sixteen staged values deliver once with an unpaused consumer',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        final ready = Future.sync(link.open);
        final enable = await fixture.enable();
        for (var index = 0; index < 16; index++) {
          await fixture.notification(Uint8List.fromList([index]));
        }
        enable.reply(true);
        await ready;
        await _settle();
        expect(frames.values, [
          for (var index = 0; index < 16; index++) [index],
        ]);
        await fixture.notification(Uint8List.fromList([16]));
        await _settle();
        expect(frames.values.last, [16]);
        expect(frames.errors, isEmpty);
        await fixture.closeReady(link);
        await fixture.dispose();
      },
    );

    test(
      'pausing after one staged value retires the rest and never stalls close',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        late final _Frames frames;
        frames = _Frames(link, onData: (_) => frames.subscription.pause());
        final opening = Future.sync(link.open);
        final enable = await fixture.enable();
        for (var index = 0; index < 16; index++) {
          await fixture.notification(Uint8List.fromList([index]));
        }
        enable.reply(true);
        await opening;
        await _settle();
        expect(frames.values, [
          [0],
        ]);
        await fixture.closeReady(link);
        expect(frames.finished, isFalse);
        expect(fixture.native.hasConnectionResources, isFalse);
        frames.subscription.resume();
        await _settle();
        expect(frames.values, [
          [0],
        ]);
        expect(frames.finished, isTrue);
        await fixture.dispose();
      },
    );

    test('a canceled consumer does not hold connection settlement', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      final frames = _Frames(link);
      await fixture.open(link);
      final canceled = frames.subscription.cancel();
      await fixture.release(allowDisable: true);
      await link.close();
      await canceled;
      expect(frames.errors, isEmpty);
      expect(fixture.native.hasConnectionResources, isFalse);
      await fixture.dispose();
    });
  });

  group('Independent close and release', () {
    for (final stage in [
      'createConnection',
      'connect',
      'discoverServices',
      'discoverCharacteristics',
      'maximum',
      'notify',
    ]) {
      test('close safely fences a withheld $stage reply', () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final pending = await fixture.advanceThrough(stage);
        final close = link.close();
        expect(link.close(), same(close));
        await fixture.release(allowDisable: true);
        await close;
        await opening.done;
        expect(opening.error, isNotNull);

        fixture.complete(pending);
        await _settle();
        expect(frames.values, isEmpty);
        expect(frames.errors, isEmpty);
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
        expect(await link.releaseObservation, BleRelease.released);
        await fixture.dispose();
      });
    }

    test(
      'a terminal fence does not wait for missing create and cancel replies',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final create = await fixture.request('createConnection');
        final close = link.close();
        final cancel = await fixture.request('cancel');
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await close;
        await opening.done;
        expect(opening.error, _failure(BleGattFailure.stopped));
        expect(await link.releaseObservation, BleRelease.released);
        cancel.reply('unknown');
        create.reply();
        await _settle();
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );

    test(
      'retire can fence a missing create at the native no-owner boundary',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final create = await fixture.request('createConnection');
        final close = link.close();
        (await fixture.request('cancel')).reply('unknown');
        // The scripted native gate affirms absence for this exact generation.
        (await fixture.request('retire')).reply('released');
        await close;
        await opening.done;
        expect(opening.error, _failure(BleGattFailure.stopped));
        final replacement = fixture.discovery.select(
          fixture.discovery.snapshot.candidates.single.id,
        )!;
        create.reply({
          'version': 1,
          'generation': fixture.generation,
          'rejected': 'invalidHandle',
        });
        await _settle();
        expect(fixture.discovery.resolve(replacement), isNotNull);
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );

    test(
      'malformed create still leaves generation-scoped cleanup available',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final create = await fixture.request('createConnection');
        create.reply(17);
        await opening.done;
        expect(opening.error, isNotNull);
        await fixture.release();
        await link.close();
        expect(await link.releaseObservation, BleRelease.released);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
        await fixture.dispose();
      },
    );

    test(
      'affirmative current create rejection releases without cancel',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final create = await fixture.request('createConnection');
        create.reply({
          'version': 1,
          'generation': fixture.generation,
          'rejected': 'unavailable',
        });
        await opening.done;
        expect(opening.error, isNotNull);
        await link.close();
        expect(await link.releaseObservation, BleRelease.released);
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
        await fixture.dispose();
      },
    );

    test('only affirmed current mapping loss invalidates a token on create rejection', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      _Frames(link);
      final opening = _Outcome(Future.sync(link.open));
      final create = await fixture.request('createConnection');
      create.reply({
        'version': 1,
        'generation': fixture.generation,
        'rejected': 'invalidHandle',
      });
      await opening.done;
      expect(opening.error, isNotNull);
      await link.close();
      expect(fixture.discovery.resolve(fixture.selectedTarget), isNull);
      expect(fixture.native.hasWaitingRequest, isFalse);
      await fixture.dispose();
    });

    test(
      'root retirement closes an in-flight connection independent of discovery',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final connect = await fixture.advanceThrough('connect');
        final retiring = _Outcome(fixture.owner.retire());
        await fixture.unconfirmedCancel();
        await _settle();
        expect(retiring.completed, isFalse);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNull);
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await retiring.done;
        expect(retiring.error, isNull);
        await opening.done;
        expect(opening.error, isNotNull);
        connect.reply();
        await _settle();
        expect(fixture.native.hasWaitingRequest, isFalse);
        expect(await link.releaseObservation, BleRelease.released);
        await fixture.dispose();
      },
    );

    test('native release precedes local observer settlement and reopening admission', () async {
      final observer = Completer<void>();
      final fixture = await _Fixture.selected(observerGate: observer.future);
      final link = fixture.link();
      _Frames(link);
      await fixture.open(link);
      final close = _Outcome(link.close());
      await fixture.release(allowDisable: true);
      await _settle();
      expect(fixture.native.hasConnectionResources, isFalse);
      expect(fixture.discovery.canScan, isFalse);
      expect(fixture.discovery.clear(), isFalse);
      expect(close.completed, isFalse);
      final second = fixture.link();
      _Frames(second);
      await expectLater(
        Future.sync(second.open),
        throwsA(isA<BleGattException>()),
      );
      await second.close();
      expect(fixture.native.hasWaitingRequest, isFalse);

      observer.complete();
      await close.done;
      expect(close.error, isNull);
      expect(fixture.discovery.canScan, isTrue);
      expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);
      await fixture.dispose();
    });

    test(
      'a local observer cancellation failure cannot release the root lease',
      () async {
        final observer = Completer<void>();
        final fixture = await _Fixture.selected(observerGate: observer.future);
        final link = fixture.link();
        _Frames(link);
        await fixture.open(link);
        final close = _Outcome(link.close());
        await fixture.release(allowDisable: true);
        await _settle();
        observer.completeError(StateError('private-observer-details'));
        await close.done;
        expect(close.error, _failure(BleGattFailure.cleanup));
        expect('${close.error}', isNot(contains('private-observer-details')));
        expect(await link.releaseObservation, BleRelease.unknown);
        expect(fixture.native.hasConnectionResources, isFalse);
        expect(fixture.discovery.canScan, isFalse);
        expect(fixture.discovery.clear(), isFalse);
        await expectLater(
          fixture.owner.retire(),
          throwsA(_failure(BleGattFailure.cleanup)),
        );
        await fixture.native.detach();
        expect(fixture.clock.pending, 0);
      },
    );

    test(
      'a failed native retirement leaves the root attempt quarantined',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        await fixture.open(link);
        final closing = _Outcome(link.close());
        final retire = await fixture.release(
          allowDisable: true,
          replyToRetire: false,
        );
        retire.fail('operationFailed', message: 'private-token-and-frame');
        await _settle();
        if (fixture.native.hasWaitingRequest) {
          (await fixture.request('retire')).reply('unknown');
          await _settle();
        }
        expect(closing.completed, isFalse);
        expect(fixture.native.hasConnectionResources, isTrue);
        expect(fixture.discovery.canScan, isFalse);
        expect(fixture.discovery.clear(), isFalse);
        fixture.clock.elapse(const Duration(seconds: 10));
        await _settle();
        expect(await link.releaseObservation, BleRelease.unknown);
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await closing.done;
        expect(closing.error, isNull);
        await fixture.dispose();
      },
    );

    test(
      'close bypasses a stalled disable and retires a stalled write',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final frames = _Frames(link);
        await fixture.open(link);
        final sending = _Outcome(
          Future.sync(() => link.sendFrame(Uint8List.fromList([1]))),
        );
        final write = await fixture.write(1, [1]);
        await fixture.submission(1, BleWriteSubmission.submitted);
        final closing = link.close();
        final disable = await fixture.request('notify');
        expect(disable.call.arguments, containsPair('enabled', false));
        await fixture.release();
        await closing;
        await sending.done;
        expect(sending.error, isNotNull);
        expect(frames.errors, isEmpty);
        expect(link.submission(1), BleWriteSubmission.submitted);
        disable.reply(false);
        write.reply();
        await _settle();
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.dispose();
      },
    );

    test(
      '10-second observation can expire before proof and a later attempt',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        _Frames(link);
        final opening = _Outcome(Future.sync(link.open));
        final connect = await fixture.advanceThrough('connect');
        final close = _Outcome(link.close());
        await fixture.unconfirmedCancel();
        await fixture.connected(); // Closing cannot advance to discovery.
        await _settle();
        expect(close.completed, isFalse);
        expect(fixture.discovery.canScan, isFalse);
        expect(fixture.discovery.clear(), isFalse);
        fixture.clock.elapse(const Duration(seconds: 10));
        expect(await link.releaseObservation, BleRelease.unknown);
        expect(close.completed, isFalse);
        expect(fixture.native.hasConnectionResources, isTrue);
        expect(fixture.native.hasWaitingRequest, isFalse);

        final denied = fixture.link();
        _Frames(denied);
        await expectLater(
          Future.sync(denied.open),
          throwsA(isA<BleGattException>()),
        );
        await denied.close();
        await fixture.terminal();
        (await fixture.request('retire')).reply('released');
        await close.done;
        await opening.done;
        connect.reply();
        expect(close.error, isNull);
        expect(opening.error, isNotNull);
        expect(fixture.discovery.resolve(fixture.selectedTarget), isNotNull);

        final second = fixture.link();
        final frames = _Frames(second);
        await fixture.open(second);
        expect(fixture.generation, 2);
        await fixture.native.emit({
          'type': 'connected',
          'generation': 1,
          'peripheral': _peripheral,
        });
        await fixture.native.emit({
          'type': 'servicesInvalidated',
          'generation': 1,
          'peripheral': _peripheral,
          'services': [_service],
        });
        await fixture.native.emit({
          'type': 'notifyState',
          'generation': 1,
          'peripheral': _peripheral,
          'service': _service,
          'characteristic': _tx,
          'notifying': false,
        });
        await fixture.notification(
          Uint8List(1),
          generation: 1,
          peripheral: _peripheral + 1,
          characteristic: _rx,
        );
        await fixture.terminal(generation: 1, localRequested: false);
        await fixture.notification(Uint8List.fromList([9]));
        await _settle();
        expect(frames.errors, isEmpty);
        expect(frames.values, [
          [9],
        ]);
        await fixture.closeReady(second);
        await fixture.dispose();
      },
    );

    test('a terminal stream event wins over the derived write abort', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      final order = <String>[];
      _Frames(link, onTerminal: () => order.add('stream terminal'));
      await fixture.open(link);
      final sending = _Outcome(
        Future.sync(() => link.sendFrame(Uint8List.fromList([1])))
            .whenComplete(() => order.add('write abort')),
      );
      final write = await fixture.write(1, [1]);
      await fixture.submission(1, BleWriteSubmission.notSubmitted);
      await fixture.terminal(localRequested: false);
      write.fail('aborted');
      final close = link.close();
      (await fixture.request('retire')).reply('released');
      await close;
      await sending.done;
      expect(sending.error, isNotNull);
      expect(order.indexOf('stream terminal'), 0);
      expect(order.indexOf('write abort'), greaterThan(0));
      expect(link.submission(1), BleWriteSubmission.notSubmitted);
      await fixture.dispose();
    });
  });

  group('Companion Session', () {
    test(
      'generic initialization and one finite reception own the link',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final session = await fixture.readySession(link);
        final reception = session.createReception(
          duration: const Duration(seconds: 5),
          maxEntries: 1,
          maxReadsPerBatch: 1,
        );
        final entries = <CompanionResponse>[];
        final listener = reception.entries.listen(entries.add);
        await reception.start();
        await expectLater(
          Future.sync(session.readNextMessage),
          throwsStateError,
        );

        // Consume the initial no-more-entries response before a fresh waiting hint.
        final initial = await fixture.write(3, encodeSyncNextMessage());
        initial.reply();
        await fixture.notification(Uint8List.fromList([0x0a]));
        await _settle();
        expect(fixture.native.hasWaitingRequest, isFalse);
        await fixture.notification(Uint8List.fromList([0x83]));
        final read = await fixture.write(4, encodeSyncNextMessage());
        final payload = Uint8List.fromList(
          List.generate(165, (index) => index),
        );
        await fixture.notification(_channelValue(165, payload));
        await _settle();
        expect(entries.single, isA<ChannelDataResponse>());
        expect((entries.single as ChannelDataResponse).payload, payload);
        final completion = _Outcome(reception.done);
        await _settle();
        expect(completion.completed, isFalse);
        read.reply();
        await completion.done;
        expect(completion.error, isNull);
        expect(
          completion.value!.reason,
          MeshCoreReceptionStopReason.entryLimit,
        );
        expect(completion.value!.publishedEntries, 1);
        expect(completion.value!.dispatchedReads, 2);
        expect(completion.value!.completedReads, 2);
        expect(fixture.native.hasWaitingRequest, isFalse);

        final close = session.close();
        await fixture.release(allowDisable: true);
        await close;
        await listener.cancel();
        await fixture.dispose();
      },
    );

    test('declared channel truncation is a Session protocol failure', () async {
      final fixture = await _Fixture.selected();
      final link = fixture.link();
      final session = await fixture.readySession(link);
      final reply = _Outcome(Future.sync(session.readNextMessage));
      final read = await fixture.write(3, encodeSyncNextMessage());
      read.reply();
      await fixture.notification(_channelValue(165, Uint8List(164)));
      await reply.done;
      expect(session.lastFailure?.kind, MeshCoreSessionFailureKind.protocol);
      expect(session.lastFailure?.cause, isA<CompanionProtocolException>());
      expect(reply.error, isA<MeshCoreSessionCommandFailure>());
      await fixture.release(allowDisable: true);
      await session.close();
      await fixture.dispose();
    });

    test(
      'a remote disconnect with a pending write is a Session disconnect',
      () async {
        final fixture = await _Fixture.selected();
        final link = fixture.link();
        final session = await fixture.readySession(link);
        final reply = _Outcome(Future.sync(session.readNextMessage));
        final read = await fixture.write(3, encodeSyncNextMessage());
        await fixture.terminal(localRequested: false);
        read.fail('aborted');
        await reply.done;
        expect(
          session.lastFailure?.kind,
          MeshCoreSessionFailureKind.disconnected,
        );
        (await fixture.request('retire')).reply('released');
        await session.close();
        await fixture.dispose();
      },
    );
  });

  group('Darwin channel through worker Session', () {
    const second = Duration(seconds: 1);
    const microsecond = Duration(microseconds: 1);
    for (final (label, initialization, request, opening, expectedKind) in [
      ('Open', 15, 5, true, MeshCoreSessionFailureKind.initializationTimeout),
      (
        'shorter request',
        15,
        5,
        false,
        MeshCoreSessionFailureKind.requestTimeout,
      ),
      (
        'shorter initialization',
        4,
        5,
        false,
        MeshCoreSessionFailureKind.initializationTimeout,
      ),
      (
        'tied deadlines',
        5,
        5,
        false,
        MeshCoreSessionFailureKind.initializationTimeout,
      ),
    ]) {
      for (final timerFirst in [false, true]) {
        test('$label expiry with Session timer first=$timerFirst', () async {
          final bridge = await _SessionBridge.start(
            initialization: second * initialization,
            request: second * request,
          );
          final fixture = bridge.fixture;
          final cutoff =
              second *
              (opening || initialization < request ? initialization : request);
          final notify = await fixture.enable();
          bridge.expectOpenCutoff(second * initialization);
          FakeBleRequest operation = notify;
          if (!opening) {
            notify.reply(true);
            operation = await bridge.query(cutoff);
            await fixture.submission(1, BleWriteSubmission.submitted);
          }
          final sessionTimer = bridge.operationTimers[opening ? 0 : 2];
          expect(sessionTimer.cutoff, cutoff);
          expect(sessionTimer.isActive, isTrue);
          fixture.clock.jump(cutoff);

          if (timerFirst) {
            sessionTimer.fire();
            await bridge.connecting.done;
          }
          // A successful native reply at the originating cutoff cannot give
          // the proxy an on-time Ready or WriteResult. Leave the root's timer
          // pending to exercise its dispatch/completion check.
          operation.reply(opening ? true : null);
          await bridge.expectConnectFailure(expectedKind);
          final failure = bridge.session.lastFailure!;
          if (timerFirst) {
            expect(failure.cause, isNull);
          } else {
            expect(failure.cause, isA<CompanionDeadlineExpired>());
            expect(sessionTimer.tick, 0);
          }
          expect(bridge.writes, opening ? isEmpty : [1]);
          await bridge.release();
          expect(
            bridge.dispositions,
            opening ? isEmpty : [(1, BlePathWriteDisposition.uncertain)],
          );
          expect(bridge.session.lastFailure, same(failure));
        });
      }
    }

    for (final (label, timerFirst, expired, expected) in [
      (
        'at cutoff before timer',
        false,
        true,
        MeshCoreSessionFailureKind.requestTimeout,
      ),
      ('after timer', true, true, MeshCoreSessionFailureKind.requestTimeout),
      (
        'before cutoff',
        false,
        false,
        MeshCoreSessionFailureKind.deviceRejected,
      ),
    ]) {
      test('matched ERR after local WriteResult $label', () async {
        final bridge = await _SessionBridge.start();
        final fixture = bridge.fixture;
        (await fixture.enable()).reply(true);
        final query = await bridge.query(second * 5);
        await fixture.submission(1, BleWriteSubmission.submitted);
        final proxyTimer = bridge.operationTimers[3];
        query.reply();
        await proxyTimer.cancelled;
        expect(bridge.connecting.completed, isFalse);
        expect(bridge.dispositions, isEmpty);

        fixture.clock.jump(
          second * 5 - (expired ? Duration.zero : microsecond),
        );
        if (timerFirst) {
          bridge.operationTimers[2].fire();
          await bridge.connecting.done;
        }
        await fixture.notification(Uint8List.fromList([0x01, 4]));
        await bridge.expectConnectFailure(expected);
        expect(bridge.writes, [1]);
        await bridge.release();
        expect(bridge.dispositions, [
          (
            1,
            expired
                ? BlePathWriteDisposition.uncertain
                : BlePathWriteDisposition.response,
          ),
        ]);
      });
    }

    for (final malformed in [false, true]) {
      for (final expired in [false, true]) {
        test('startup delay ${malformed ? 'decoder fault' : 'disconnect'} '
            '${expired ? 'at' : 'before'} initialization cutoff', () async {
          final bridge = await _SessionBridge.start(startup: second * 3);
          final fixture = bridge.fixture;
          final notify = await fixture.enable();
          bridge.expectOpenCutoff(second * 15);
          fixture.clock.jump(second * 13);
          notify.reply(true);
          await bridge.initializing.future;
          fixture.clock.jump(
            second * 2 - (expired ? Duration.zero : microsecond),
          );
          if (malformed) {
            await fixture.notification(Uint8List.fromList([0x0d]));
          } else {
            await fixture.terminal(localRequested: false, release: 'pending');
          }
          await bridge.expectConnectFailure(
            expired
                ? MeshCoreSessionFailureKind.initializationTimeout
                : malformed
                ? MeshCoreSessionFailureKind.protocol
                : MeshCoreSessionFailureKind.disconnected,
          );
          expect(bridge.clock.timers.every((timer) => timer.tick == 0), isTrue);
          expect(bridge.writes, isEmpty);
          await bridge.release();
        });
      }
    }

    for (final (label, cutoffAfter) in [
      ('DEVICE_QUERY continuation crosses cutoff', 1),
      ('APP_START continuation crosses cutoff', 2),
      ('both continuation steps finish before cutoff', null),
    ]) {
      test(label, () async {
        final bridge = await _SessionBridge.start(
          initialization: second * 4,
          onResponse: (fixture, write) {
            // After both the reply and WriteResult settle, before the queued
            // Session continuation can dispatch APP_START or publish ready.
            if (write == cutoffAfter) fixture.clock.jump(microsecond);
          },
        );
        final fixture = bridge.fixture;
        (await fixture.enable()).reply(true);
        final query = await bridge.query(second * 4);
        fixture.clock.jump(second * 4 - microsecond);
        await fixture.notification(_deviceInfo());
        expect(bridge.connecting.completed, isFalse);
        expect(bridge.dispositions, isEmpty);
        query.reply();
        if (cutoffAfter != 1) {
          final start = await bridge.appStart(second * 4);
          expect(bridge.dispositions, [(1, BlePathWriteDisposition.response)]);
          await fixture.notification(_selfInfo());
          expect(bridge.connecting.completed, isFalse);
          start.reply();
        }
        if (cutoffAfter == null) {
          await bridge.connecting.done;
          expect(bridge.connecting.error, isNull);
          expect(bridge.session.state, MeshCoreSessionState.ready);
          expect(bridge.session.info, isNotNull);
        } else {
          await bridge.expectConnectFailure(
            MeshCoreSessionFailureKind.initializationTimeout,
          );
          expect(bridge.session.lastFailure?.commandOpcode, isNull);
          expect(bridge.operationTimers.first.tick, 0);
        }
        final count = cutoffAfter == 1 ? 1 : 2;
        expect(bridge.writes, [
          for (var index = 1; index <= count; index++) index,
        ]);
        expect(bridge.dispositions, [
          for (var index = 1; index <= count; index++)
            (index, BlePathWriteDisposition.response),
        ]);
        await bridge.release(expectedFailures: cutoffAfter == null ? 0 : 1);
      });
    }

    test('provisional release preserves Session fault and both leases until matching proof', () async {
      final bridge = await _SessionBridge.start();
      final fixture = bridge.fixture;
      (await fixture.enable()).reply(true);
      final query = await bridge.query(second * 5);
      await fixture.submission(1, BleWriteSubmission.submitted);
      await fixture.terminal(localRequested: false, release: 'pending');
      await bridge.expectConnectFailure(
        MeshCoreSessionFailureKind.disconnected,
      );
      final originalFailure = bridge.session.lastFailure;
      final closing = _Outcome(bridge.session.close());
      await fixture.unconfirmedCancel();
      fixture.clock.elapse(second * 10);
      expect(
        await bridge.proxy.releaseObservation,
        BleBridgeReleaseFact.unknown,
      );
      expect(bridge.releases, [BleBridgeReleaseFact.unknown]);
      expect(bridge.dispositions, isEmpty);
      expect(closing.completed, isFalse);
      expect(bridge.worker.activeAttempt, 1);
      expect(fixture.discovery.canScan, isFalse);
      expect(fixture.native.hasConnectionResources, isTrue);

      await fixture.terminal(generation: fixture.generation + 1);
      query.fail('operationFailed');
      await _settle();
      expect(closing.completed, isFalse);
      expect(fixture.native.hasWaitingRequest, isFalse);
      expect(bridge.session.lastFailure, same(originalFailure));
      expect(bridge.releases, [BleBridgeReleaseFact.unknown]);

      await fixture.terminal();
      (await fixture.request('retire')).reply('released');
      await closing.done;
      expect(closing.error, isNull);
      bridge.expectReleased(
        observations: [
          BleBridgeReleaseFact.unknown,
          BleBridgeReleaseFact.released,
        ],
      );
      expect(bridge.dispositions, [(1, BlePathWriteDisposition.uncertain)]);
      expect(bridge.session.lastFailure, same(originalFailure));
      await bridge.dispose();
    });

    test('observer failure after native release retains quarantine and original Session fault', () async {
      final observer = Completer<void>();
      final observerWaiting = Completer<void>();
      final bridge = await _SessionBridge.start(
        observerGate: observer.future,
        onObserverWait: observerWaiting.complete,
      );
      final fixture = bridge.fixture;
      (await fixture.enable()).reply(true);
      final query = await bridge.query(second * 5);
      await fixture.submission(1, BleWriteSubmission.submitted);
      await fixture.terminal(localRequested: false, release: 'pending');
      await bridge.expectConnectFailure(
        MeshCoreSessionFailureKind.disconnected,
      );
      final originalFailure = bridge.session.lastFailure;
      final closing = _Outcome(bridge.session.close());
      await fixture.release(allowDisable: true);
      await observerWaiting.future;
      expect(closing.completed, isFalse);
      expect(fixture.native.hasConnectionResources, isFalse);
      observer.completeError(StateError('Synthetic observer cleanup failure.'));
      await closing.done;
      query.fail('operationFailed');
      expect(bridge.session.lastFailure, same(originalFailure));
      expect(bridge.session.cleanupFailures, hasLength(1));
      expect(bridge.releases.last, BleBridgeReleaseFact.failed);
      expect(bridge.dispositions, [(1, BlePathWriteDisposition.uncertain)]);
      expect(fixture.discovery.canScan, isFalse);
      expect(fixture.native.hasConnectionResources, isFalse);
      expect(fixture.native.hasWaitingRequest, isFalse);
      bridge.worker.dispose();
      bridge.broker.workerExited();
      await expectLater(
        bridge.broker.settled,
        throwsA(_failure(BleGattFailure.cleanup)),
      );
      expect(bridge.broker.openPortCount, 0);
      expect(fixture.discovery.nativeResourcesReleased, isFalse);
      expect(fixture.discovery.resourcesReleased, isFalse);
      await fixture.native.detach();
    });
  });
}

Map<String, Object?> _characteristic(
  int instance,
  String uuid,
  int properties,
) => {
  'instance': instance,
  'uuid': uuid,
  'properties': properties,
  'notifying': false,
};

Map<String, Object?> _serviceRow(
  int instance,
  List<Map<String, Object?>> characteristics,
) => {
  'instance': instance,
  'uuid': _nusUuid,
  'characteristics': characteristics,
};

List<Map<String, Object?>> _gatt() => [
  _serviceRow(_service, [
    _characteristic(_rx, _rxUuid, 0x0c),
    _characteristic(_tx, _txUuid, 0x10),
  ]),
];

Matcher _failure(BleGattFailure failure) => isA<BleGattException>().having(
  (error) => error.failure,
  'failure',
  failure,
);

Uint8List _channelValue(int length, Uint8List payload) => Uint8List.fromList([
  0x1b,
  0xfc,
  0,
  0,
  2,
  0xff,
  0x34,
  0x12,
  length,
  ...payload,
]);

// Synthetic minimum layouts with no names or real device data.
Uint8List _deviceInfo() =>
    Uint8List(82)..setRange(0, 8, [0x0d, 14, 25, 8, 0x78, 0x56, 0x34, 0x12]);

Uint8List _selfInfo() => Uint8List.fromList([
  0x05,
  1,
  20,
  22,
  ...List.filled(32, 0xab),
  ...List.filled(12, 0),
  0x95,
  0x44,
  0x0d,
  0,
  0x90,
  0xd0,
  3,
  0,
  11,
  7,
]);

// All operations triggered by channel replies run in microtasks. A new
// event-loop turn lets them settle without waiting for any elapsed interval.
Future<void> _settle() => Future(() {});

final class _Frames {
  _Frames(
    BleGattTransport link, {
    void Function(Uint8List)? onData,
    void Function()? onTerminal,
  }) {
    subscription = link.frames.listen(
      (bytes) {
        values.add(bytes);
        onData?.call(bytes);
      },
      onError: (Object error) {
        errors.add(error);
        onTerminal?.call();
      },
      onDone: () {
        finished = true;
        onTerminal?.call();
      },
    );
  }

  final values = <Uint8List>[];
  final errors = <Object>[];
  late final StreamSubscription<Uint8List> subscription;
  bool finished = false;
}

final class _Outcome<T> {
  _Outcome(Future<T> future) {
    done = future.then<void>(
      (result) {
        value = result;
        completed = true;
      },
      onError: (Object failure, StackTrace _) {
        error = failure;
        completed = true;
      },
    );
  }

  T? value;
  Object? error;
  bool completed = false;
  late final Future<void> done;
}

final class _SessionBridge {
  _SessionBridge(this.fixture)
    : broker = BleRootBroker(fixture.discovery),
      clock = _WorkerClock(fixture.clock);

  final _Fixture fixture;
  final BleRootBroker broker;
  final _WorkerClock clock;
  final writes = <int>[];
  final dispositions = <(int, BlePathWriteDisposition)>[];
  final events = <MeshCoreSessionEvent>[];
  final releases = <BleBridgeReleaseFact>[];
  final evidenceCutoff = const Duration(minutes: 1);
  // The access timer spans the entire session, beyond these short requests.
  List<_ManualTimer> get operationTimers =>
      clock.timers.where((timer) => timer.cutoff != evidenceCutoff).toList();
  final initializing = Completer<void>();
  late final BleWorkerBridge worker;
  late final BleWorkerProxy proxy;
  late final MeshCoreSession session;
  late final _Outcome<MeshCoreSessionInfo> connecting;
  static const appName = 'Synthetic test host';

  static Future<_SessionBridge> start({
    Duration initialization = const Duration(seconds: 15),
    Duration request = const Duration(seconds: 5),
    Duration startup = Duration.zero,
    Future<void>? observerGate,
    void Function()? onObserverWait,
    void Function(_Fixture, int)? onResponse,
  }) async {
    final bridge = _SessionBridge(
      await _Fixture.selected(
        observerGate: observerGate,
        onObserverWait: onObserverWait,
      ),
    );
    final endpoint = bridge.broker.endpoint;
    final worker = bridge.worker = BleWorkerBridge(
      endpoint: endpoint,
      clock: bridge.clock,
      onPeerRetired: () => fail('Unexpected root retirement.'),
    );
    addTearDown(worker.dispose);
    addTearDown(bridge.broker.workerExited);
    final grant = await worker.preflight(
      scope: BleBridgeScope(
        runtime: endpoint.runtime,
        lease: 1,
        start: 1,
        kind: BleBridgeStartKind.check,
        preflight: 1,
      ),
      target: bridge.fixture.selectedTarget,
      cutoff: const Duration(seconds: 5),
    );
    worker.commit(grant);
    bridge.proxy = worker.createTransport(
      grant,
      evidenceCutoff: bridge.evidenceCutoff,
      onOpened: () {},
      onWriteDispatched: bridge.writes.add,
      onWriteSettled: (write, fact) {
        bridge.dispositions.add((write, fact));
        if (fact == BlePathWriteDisposition.response) {
          onResponse?.call(bridge.fixture, write);
        }
      },
      onRelease: bridge.releases.add,
    );
    bridge.session = MeshCoreSession(
      transport: bridge.proxy,
      appName: appName,
      initializationTimeout: initialization,
      requestTimeout: request,
      startupDelay: startup,
    );
    bridge.session.events.listen((event) {
      bridge.events.add(event);
      if (event case MeshCoreSessionStateChanged(
        state: MeshCoreSessionState.initializing,
      )) {
        bridge.initializing.complete();
      }
    });
    bridge.connecting = _Outcome(bridge.session.connect());
    return bridge;
  }

  void expectOpenCutoff(Duration cutoff) {
    expect(
      fixture.createArguments,
      containsPair('initializationCutoffMicros', cutoff.inMicroseconds),
    );
    expect(
      fixture.createArguments,
      containsPair('evidenceCutoffMicros', evidenceCutoff.inMicroseconds),
    );
  }

  Future<FakeBleRequest> query(Duration cutoff) => fixture.write(
    1,
    encodeDeviceQuery(appTargetVersion: meshCoreSessionAppTargetVersion),
    writeCutoff: cutoff,
    evidenceCutoff: evidenceCutoff,
  );

  Future<FakeBleRequest> appStart(Duration cutoff) => fixture.write(
    2,
    encodeAppStart(appName: appName),
    writeCutoff: cutoff,
    evidenceCutoff: evidenceCutoff,
  );

  Future<void> expectConnectFailure(MeshCoreSessionFailureKind kind) async {
    await connecting.done;
    expect(connecting.error, same(session.lastFailure));
    expect(session.lastFailure?.kind, kind);
    expect(session.info, isNull);
    expect(session.state, MeshCoreSessionState.failed);
  }

  Future<void> release({int expectedFailures = 1}) async {
    final closing = _Outcome(session.close());
    expect(worker.activeAttempt, 1);
    expect(fixture.discovery.canScan, isFalse);
    expect(fixture.native.hasConnectionResources, isTrue);
    final retire = await fixture.release(
      allowDisable: true,
      replyToRetire: false,
    );
    expect(closing.completed, isFalse);
    expect(releases, isEmpty);
    retire.reply('released');
    await closing.done;
    expect(closing.error, isNull);
    expectReleased(expectedFailures: expectedFailures);
    await dispose();
  }

  void expectReleased({
    int expectedFailures = 1,
    List<BleBridgeReleaseFact> observations = const [
      BleBridgeReleaseFact.released,
    ],
  }) {
    expect(releases, observations);
    expect(
      events.whereType<MeshCoreSessionFailed>(),
      hasLength(expectedFailures),
    );
    expect(
      events.whereType<MeshCoreSessionStateChanged>().where(
        (event) => event.state == MeshCoreSessionState.ready,
      ),
      hasLength(expectedFailures == 0 ? 1 : 0),
    );
    expect(clock.timers.where((timer) => timer.isActive), isEmpty);
    expect(worker.activeAttempt, isNull);
    expect(fixture.discovery.canScan, isTrue);
    expect(fixture.native.hasConnectionResources, isFalse);
    expect(fixture.native.hasWaitingRequest, isFalse);
  }

  Future<void> dispose() async {
    worker.dispose();
    broker.workerExited();
    await broker.settled;
    await fixture.dispose();
  }
}

final class _BridgeDriver {
  _BridgeDriver(this.fixture) : broker = BleRootBroker(fixture.discovery);

  final _Fixture fixture;
  final BleRootBroker broker;
  final _replies = ReceivePort('BLE test replies');
  late final _messages = StreamIterator<Object?>(_replies);
  late final _endpoint = broker.endpoint;

  Future<T> next<T>() async {
    expect(await _messages.moveNext(), isTrue);
    final message = _messages.current;
    expect(message, isA<T>());
    return message as T;
  }

  Future<BleBridgeGrant> prepare(int id) async {
    final result = await preflightResult(id);
    expect(result.failure, isNull);
    return result.grant!;
  }

  Future<BleBridgePreflightResult> preflightResult(int id) async {
    final scope = BleBridgeScope(
      runtime: _endpoint.runtime,
      lease: id,
      start: id,
      kind: BleBridgeStartKind.check,
      preflight: id,
    );
    _endpoint.ordered.send(
      BleBridgePreflight(
        scope: scope,
        target: fixture.selectedTarget,
        cutoff: fixture.clock.now + const Duration(seconds: 5),
        reply: _replies.sendPort,
      ),
    );
    final result = await next<BleBridgePreflightResult>();
    expect(result.scope, scope);
    return result;
  }

  void commit(BleBridgeGrant grant) => _endpoint.ordered.send(
    BleBridgeCommit(scope: grant.scope, acceptedAt: fixture.clock.now),
  );

  void open(
    BleBridgeGrant grant, {
    required int attempt,
    Duration budget = const Duration(seconds: 15),
    Duration? evidenceCutoff,
  }) => _endpoint.ordered.send(
    BleBridgeOpen(
      grant: grant,
      attempt: attempt,
      request: 1,
      sequence: 1,
      cutoff: fixture.clock.now + budget,
      evidenceCutoff:
          evidenceCutoff ?? fixture.clock.now + const Duration(minutes: 1),
      replies: _replies.sendPort,
    ),
  );

  void write(
    BleBridgeReady ready,
    int write,
    Uint8List payload, {
    required Duration budget,
    int sequence = 2,
    BleBridgeTimeout timeout = BleBridgeTimeout.request,
  }) => _endpoint.ordered.send(
    BleBridgeWrite(
      runtime: _endpoint.runtime,
      attempt: ready.attempt,
      nativeGeneration: ready.nativeGeneration,
      sequence: sequence,
      write: write,
      cutoff: fixture.clock.now + budget,
      timeout: timeout,
      bytes: payload,
    ),
  );

  void consume(BleBridgeFrame frame, {required int sequence}) =>
      _endpoint.ordered.send(
        BleBridgeFrameConsumed(
          runtime: frame.runtime,
          attempt: frame.attempt,
          nativeGeneration: frame.nativeGeneration!,
          sequence: sequence,
          frame: frame.frame,
        ),
      );

  void close(int attempt, {int? write, int? shutdown}) =>
      _endpoint.control.send(
        BleBridgeClose(
          runtime: _endpoint.runtime,
          attempt: attempt,
          request: 2,
          write: write,
          shutdown: shutdown,
          reply: _replies.sendPort,
        ),
      );

  Future<void> dispose() async {
    broker.workerExited();
    await broker.settled;
    _replies.close();
    await _messages.cancel();
    await fixture.dispose();
  }
}

final class _Fixture {
  late final BleBackend backend;
  _Fixture({Future<void>? observerGate, void Function()? onObserverWait}) {
    backend = observerGate == null
        ? native
        : _GatedObserverBackend(native, observerGate, onObserverWait);
    root = BleDiscoveryOwner(backend, clock: clock);
    owner = root.bindOwnedHarness(1);
  }

  static Future<_Fixture> selected({
    Future<void>? observerGate,
    void Function()? onObserverWait,
  }) async {
    final fixture = _Fixture(
      observerGate: observerGate,
      onObserverWait: onObserverWait,
    );
    await fixture.scanAndSelect(1);
    return fixture;
  }

  final native = FakeBleBackend();
  final clock = _ManualClock();
  late final BleDiscoveryOwner root;
  late BleOwnedConnectionScope owner;
  late BleTarget selectedTarget;
  late int generation;
  late Map<Object?, Object?> createArguments;

  BleDiscoveryBinding get discovery => owner.discovery;

  Future<void> scanAndSelect(
    int scan, {
    String? peerIdentity,
    int peripheral = _peripheral,
  }) async {
    expect(
      discovery.admit(cutoff: discovery.newCutoff(), onRelease: (_, _) {}),
      scan,
    );
    (await request('activate')).reply(_readyAdapter);
    (await request('scanStart')).reply();
    await native.emit({
      'type': 'discovery',
      'generation': scan,
      'peripheral': peripheral,
      'name': 'private-advertised-name',
      'peerIdentity': ?peerIdentity,
    });
    discovery.stop();
    (await request('scanStop'))
        .reply({'stopped': true, 'observerSettled': true});
    await discovery.settled;
    selectedTarget = discovery.select(discovery.snapshot.candidates.single.id)!;
  }

  BleGattTransport link({
    BleTarget? target,
    Duration? cutoff,
    int? qualified,
    bool observeWithoutResponseMaximum = false,
  }) => owner.createTransport(
    target ?? selectedTarget,
    initializationCutoff: cutoff,
    qualifiedSendLimit: qualified,
    observeWithoutResponseMaximum: observeWithoutResponseMaximum,
  );

  Future<FakeBleRequest> request(String method) async {
    final result = await native.nextRequest();
    expect(result.call.method, method);
    if (method == 'createConnection') {
      final args = createArguments = result.call.arguments as Map;
      generation = args['generation'] as int;
      expect(
        args['scanGeneration'],
        discovery.resolve(selectedTarget)?.scanGeneration,
      );
      expect(args['peripheral'], _peripheral);
    }
    return result;
  }

  Future<void> connected() => native.emit({
    'type': 'connected',
    'generation': generation,
    'peripheral': _peripheral,
  });

  Future<FakeBleRequest> advanceThrough(String phase) async {
    for (final method in [
      'createConnection',
      'connect',
      'discoverServices',
      'discoverCharacteristics',
      'maximum',
      'notify',
    ]) {
      final pending = await request(method);
      if (method == phase) return pending;
      if (method == 'connect') await connected();
      complete(pending);
    }
    throw ArgumentError.value(phase, 'phase');
  }

  void complete(FakeBleRequest pending) {
    switch (pending.call.method) {
      case 'discoverCharacteristics':
        pending.reply(_gatt());
      case 'maximum':
        pending.reply(512);
      case 'notify':
        pending.reply(true);
      default:
        pending.reply();
    }
  }

  Future<void> discover(List<Map<String, Object?>> services) async {
    (await advanceThrough('discoverCharacteristics')).reply(services);
  }

  Future<FakeBleRequest> enable({
    int maximum = 512,
    int? withoutResponseMaximum,
  }) async {
    await discover(_gatt());
    final withResponse = await request('maximum');
    expect(
      withResponse.call.arguments,
      containsPair('writeType', 'withResponse'),
    );
    withResponse.reply(maximum);
    if (withoutResponseMaximum != null) {
      final withoutResponse = await request('maximum');
      expect(
        withoutResponse.call.arguments,
        containsPair('writeType', 'withoutResponse'),
      );
      withoutResponse.reply(withoutResponseMaximum);
    }
    final notify = await request('notify');
    expect(notify.call.arguments, {
      'version': 1,
      'generation': generation,
      'service': _service,
      'characteristic': _tx,
      'enabled': true,
    });
    return notify;
  }

  Future<void> open(BleGattTransport link, {int maximum = 512}) async {
    final ready = Future.sync(link.open);
    (await enable(maximum: maximum)).reply(true);
    await ready;
  }

  Future<MeshCoreSession> readySession(BleGattTransport link) async {
    const appName = 'Synthetic test host';
    final session = MeshCoreSession(transport: link, appName: appName);
    final ready = _Outcome(session.connect());
    (await enable()).reply(true);
    final query = await write(
      1,
      encodeDeviceQuery(appTargetVersion: meshCoreSessionAppTargetVersion),
    );
    await notification(_deviceInfo());
    await _settle();
    expect(ready.completed, isFalse);
    expect(native.hasWaitingRequest, isFalse);
    query.reply();
    final start = await write(2, encodeAppStart(appName: appName));
    await notification(_selfInfo());
    await _settle();
    expect(ready.completed, isFalse);
    start.reply();
    await ready.done;
    expect(ready.error, isNull);
    expect(session.state, MeshCoreSessionState.ready);
    expect(native.hasWaitingRequest, isFalse);
    return session;
  }

  Future<void> notification(
    Uint8List? bytes, {
    int? generation,
    int peripheral = _peripheral,
    int service = _service,
    int characteristic = _tx,
    bool notifying = true,
    String? error,
    int? sequence,
  }) => native.emit({
    'type': 'notification',
    'generation': generation ?? this.generation,
    'peripheral': peripheral,
    'service': service,
    'characteristic': characteristic,
    'notifying': notifying,
    'bytes': ?bytes,
    'error': ?error,
    'sequence': ?sequence,
  });

  Future<void> notifyState({bool notifying = true}) => native.emit({
    'type': 'notifyState',
    'generation': generation,
    'peripheral': _peripheral,
    'service': _service,
    'characteristic': _tx,
    'notifying': notifying,
  });

  Future<FakeBleRequest> write(
    int operation,
    List<int> bytes, {
    Duration? writeCutoff,
    Duration? evidenceCutoff,
  }) async {
    final request = await this.request('write');
    expect(request.call.arguments, {
      'version': 1,
      'generation': generation,
      'operation': operation,
      'service': _service,
      'characteristic': _rx,
      'bytes': bytes,
      'writeCutoffMicros':
          (writeCutoff ?? clock.now + BleGattTransport.sendBudget)
              .inMicroseconds,
      if (evidenceCutoff != null)
        'evidenceCutoffMicros': evidenceCutoff.inMicroseconds,
    });
    return request;
  }

  Future<void> submission(int operation, BleWriteSubmission value) =>
      native.emit({
        'type': 'writeSubmission',
        'generation': generation,
        'peripheral': _peripheral,
        'operation': operation,
        'submission': value.name,
      });

  Future<void> terminal({
    int? generation,
    bool localRequested = true,
    String reason = 'disconnected',
    String release = 'released',
  }) => native.emit({
    'type': 'terminal',
    'generation': generation ?? this.generation,
    'peripheral': _peripheral,
    'reason': reason,
    'localRequested': localRequested,
    'release': release,
  });

  Future<FakeBleRequest> _cancel({bool allowDisable = false}) async {
    var request = await native.nextRequest();
    if (allowDisable && request.call.method == 'notify') {
      expect(request.call.arguments, containsPair('enabled', false));
      request.reply(false);
      request = await native.nextRequest();
    }
    expect(request.call.method, 'cancel');
    expect(request.call.arguments, {'version': 1, 'generation': generation});
    return request;
  }

  Future<void> unconfirmedCancel() async {
    (await _cancel(allowDisable: true)).reply('unknown');
    await _settle();
    if (native.hasWaitingRequest) (await request('retire')).reply('unknown');
    await _settle();
  }

  Future<FakeBleRequest> release({
    bool allowDisable = false,
    bool replyToRetire = true,
  }) async {
    (await _cancel(allowDisable: allowDisable)).reply('pending');
    await terminal();
    final retiring = await request('retire');
    expect(retiring.call.arguments, {'version': 1, 'generation': generation});
    if (replyToRetire) retiring.reply('released');
    return retiring;
  }

  Future<void> closeReady(BleGattTransport link) async {
    final close = link.close();
    await release(allowDisable: true);
    await close;
  }

  Future<void> dispose() async {
    await owner.retire();
    await native.detach();
    expect(clock.pending, 0);
  }
}

/// Adds a controllable local cleanup boundary around the existing production
/// backend observer while forwarding native operations and wire events intact.
final class _GatedObserverBackend implements BleBackend {
  _GatedObserverBackend(
    this._native,
    this._observerGate,
    this._onObserverWait, {
    this.gatePassive = false,
  });

  final bool gatePassive;
  final BleBackend _native;
  final Future<void> _observerGate;
  final void Function()? _onObserverWait;
  int _observations = 0;
  final started = <int>[], completed = <int>[];

  @override
  Stream<BleEvent> get events {
    late final StreamController<BleEvent> controller;
    late final StreamSubscription<BleEvent> upstream;
    late final bool gate;
    late final int ordinal;
    controller = StreamController<BleEvent>(
      sync: true,
      onListen: () {
        ordinal = ++_observations;
        gate = ordinal > 1 || gatePassive;
        upstream = _native.events.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () async {
        started.add(ordinal);
        await upstream.cancel();
        if (gate) {
          _onObserverWait?.call();
          await _observerGate;
        }
        completed.add(ordinal);
      },
    );
    return controller.stream;
  }

  @override
  bool get hasConnectionResources => _native.hasConnectionResources;

  @override
  Future<BleBackendSnapshot> snapshot() => _native.snapshot();

  @override
  Future<BleBackendSnapshot> activate() => _native.activate();

  @override
  Future<void> startScan(int generation, List<String> services) =>
      _native.startScan(generation, services);

  @override
  Future<BleScanStop> stopScan(int generation) => _native.stopScan(generation);

  @override
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  }) => _native.createConnection(
    generation: generation,
    scanGeneration: scanGeneration,
    peripheral: peripheral,
    initializationCutoff: initializationCutoff,
    evidenceCutoff: evidenceCutoff,
  );

  @override
  BleConnectionCleanup? cleanupForConnection(int generation) =>
      _native.cleanupForConnection(generation);
}

final class _ManualClock implements BleDiscoveryClock {
  @override
  Duration now = Duration.zero;
  final _timers = <_ManualTimer>[];
  void Function()? onNextSchedule;

  int get pending => _timers.where((timer) => timer.isActive).length;

  void jump(Duration elapsed) => now += elapsed;

  void elapse(Duration elapsed) {
    jump(elapsed);
    for (final timer in _timers.toList()) {
      if (timer.isActive && timer.cutoff <= now) timer.fire();
    }
    _timers.removeWhere((timer) => !timer.isActive);
  }

  @override
  Timer schedule(Duration delay, void Function() wake) {
    final timer = _ManualTimer(now + delay, wake);
    _timers.add(timer);
    final hook = onNextSchedule;
    onNextSchedule = null;
    hook?.call();
    return timer;
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.cutoff, this._wake);

  final Duration cutoff;
  final void Function() _wake;
  final _cancelled = Completer<void>();
  Future<void> get cancelled => _cancelled.future;

  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() {
    if (!isActive) return;
    isActive = false;
    _cancelled.complete();
  }

  void fire() {
    cancel();
    tick++;
    _wake();
  }
}

/// Shares the root fixture's monotonic clock while leaving timer delivery
/// under independent control for Session and worker-side observations.
final class _WorkerClock implements CompanionDeadlineClock {
  _WorkerClock(this._root);

  final _ManualClock _root;
  final timers = <_ManualTimer>[];

  @override
  Duration now() => _root.now;

  @override
  Timer schedule(Duration delay, void Function() wake) {
    final timer = _ManualTimer(now() + delay, wake);
    timers.add(timer);
    return timer;
  }
}
