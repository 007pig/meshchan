import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/device_check.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../tool/device_fixture.dart';
import 'support/manual_deadline_clock.dart';

Future<void> turn() => Future<void>.delayed(Duration.zero);
void main() {
  for (final (step, factories) in [('before', 0), ('during', 1)]) {
    test('startup consumes the remaining budget $step construction', () async {
      final clock = ManualDeadlineClock();
      final cutoff = clock.now() + const Duration(seconds: 5);
      final transport = DeviceFixtureTransport();
      var calls = 0;
      final check = FiniteDeviceCheck(
        1,
        TcpTarget(host: 'owned.invalid', port: 4321),
        const DeviceCheckOptions(
          initializationSeconds: 5,
          startupMilliseconds: 500,
        ),
        initializationLimit: (
          clock: clock,
          cutoff: cutoff,
          error: const CompanionDeadlineExpired(
            CompanionDeadlineKind.initialization,
          ),
        ),
        createTransport: (_) {
          calls++;
          clock.current = cutoff - const Duration(milliseconds: 500);
          return transport;
        },
        publish: (_) {},
      );
      final run = check.run();
      if (step == 'before') {
        clock.current = cutoff - const Duration(milliseconds: 500);
      }
      await run;
      expect(check.snapshot.failure?.kind, 'initializationTimeout');
      expect(
        (calls, transport.opens, transport.closes),
        (factories, 0, factories),
      );
      expect(check.snapshot.released, isTrue);
      expect(clock.hasActiveTimers, isFalse);
    });
  }

  for (final outcome in ['lookup', 'cancel', 'timeout', 'permanent', 'dial']) {
    test(
      'only resolver failure during Open proves a temporary lookup ($outcome)',
      () async {
        final clock = ManualDeadlineClock();
        final cutoff = clock.now() + const Duration(seconds: 5);
        final started = Completer<void>();
        final lookup = Completer<InternetAddress>();
        final evidence = LinkEvidence();
        var dials = 0;
        final check = FiniteDeviceCheck(
          1,
          TcpTarget(host: 'owned.invalid', port: 4321),
          const DeviceCheckOptions(),
          evidence: evidence,
          initializationLimit: (
            clock: clock,
            cutoff: cutoff,
            error: const CompanionDeadlineExpired(
              CompanionDeadlineKind.initialization,
            ),
          ),
          createTransport: (target) => TcpTransport(
            target as TcpTarget,
            resolver: (_) {
              started.complete();
              return lookup.future;
            },
            connector: (_, _) {
              dials++;
              // Even the same exception from the connector is insufficient.
              throw const TemporaryLookupFailure();
            },
          ),
          publish: (_) {},
        );
        final run = check.run();
        await started.future;
        if (outcome == 'cancel') check.cancel();
        if (outcome == 'timeout') {
          clock.current = cutoff;
          clock.fireDue();
        }
        if (outcome == 'cancel' || outcome == 'timeout') {
          await turn();
          expect(check.snapshot.released, isFalse);
          expect(check.snapshot.settled, isFalse);
          expect(
            evidence.resources[LinkResource.connector],
            ReleaseState.releasing,
          );
        }
        if (outcome == 'dial') {
          evidence.temporaryLookupFailure = true; // Conflicting observation.
          lookup.complete(InternetAddress.loopbackIPv4);
        } else {
          lookup.completeError(
            outcome == 'permanent'
                ? const SocketException('TemporaryLookupFailure')
                : const TemporaryLookupFailure(),
          );
        }
        await run;
        expect(
          check.snapshot.failure?.temporaryLookupFailure,
          outcome == 'lookup',
        );
        expect(check.snapshot.failure?.kind, switch (outcome) {
          'cancel' => 'canceled',
          'timeout' => 'initializationTimeout',
          _ => 'transport',
        });
        expect(
          (evidence.dnsCalls, evidence.dnsSettled, evidence.opens),
          (1, 1, 1),
        );
        expect(
          (dials, evidence.deliveries, evidence.submissions),
          (outcome == 'dial' ? 1 : 0, 0, 0),
        );
        expect(check.snapshot.released, isTrue);
        expect(clock.hasActiveTimers, isFalse);
      },
    );
  }

  test('fresh real sessions publish info before actual close; only initialization pair', () async {
    for (final input in [
      UsbSerialTarget(portPath: ' exact\tpath '),
      TcpTarget(host: 'Relay.Example.', port: 5000),
    ]) {
      final release = Completer<void>();
      final transport = DeviceFixtureTransport(closeBarrier: release);
      final seen = <DeviceCheckSnapshot>[];
      final check = FiniteDeviceCheck(
        1,
        input,
        const DeviceCheckOptions(),
        createTransport: (target) {
          expect(target, same(input));
          return transport;
        },
        publish: seen.add,
      );
      final work = check.run();
      expect(check.run(), same(work));
      await transport.closing.future;
      expect(check.snapshot.info, isNotNull);
      final info = check.snapshot.info!;
      expect(info.target, input);
      expect(check.snapshot.target, input);
      expect(info.observedAt.isUtc, true);
      expect(info.protocolVersion, 14);
      expect(info.appTargetVersion, 3);
      expect(info.txPowerDbm, -4);
      expect(info.radioFrequencyKhz, 869525);
      expect(info.radioBandwidthHz, 250000);
      expect(info.repeatEnabled, false);
      expect(info.pathHashMode, 99);
      expect(check.snapshot.sessionCleanup, DeviceCleanup.pending);
      expect(check.snapshot.released, false);
      expect(transport.sent[0], [0x16, 3]);
      expect(transport.sent[1], encodeAppStart());
      expect(transport.sent.length, 2);
      expect(seen.any((s) => s.state == MeshCoreSessionState.opening), true);
      check.cancel();
      check.cancel(reason: DeviceCheckCancellation.fault);
      release.complete();
      await work;
      expect(transport.closes, 1);
      expect(check.snapshot.released, true);
      expect(check.snapshot.info, same(info));
    }
  });
  for (final stage in [
    'before construction',
    'open',
    'startup',
    'device response',
    'self response',
  ]) {
    test('scoped cancel during $stage uses one real close', () async {
      final opening = stage == 'open' ? Completer<void>() : null;
      final transport = DeviceFixtureTransport(
        openBarrier: opening,
        respondThrough: stage == 'self response' ? 1 : 0,
      );
      var constructed = 0;
      final check = FiniteDeviceCheck(
        1,
        TcpTarget(host: 'Relay.Example.', port: 5000),
        DeviceCheckOptions(startupMilliseconds: stage == 'startup' ? 5000 : 0),
        createTransport: (_) {
          constructed++;
          return transport;
        },
        publish: (_) {},
      );
      final work = check.run();
      if (stage != 'before construction') {
        await transport.opened.future;
        await turn();
      }
      check.cancel();
      check.cancel();
      opening?.complete();
      await work;
      expect(constructed, stage == 'before construction' ? 0 : 1);
      expect(transport.closes, stage == 'before construction' ? 0 : 1);
      expect(check.snapshot.cancelApplied, true);
      expect(check.snapshot.cancellation, DeviceCheckCancellation.requested);
      expect(check.snapshot.released, true);
      if (stage != 'before construction') {
        expect(check.snapshot.failure!.kind, 'canceled');
      }
    });
  }
  test(
    'fault teardown before Session creation leaves the result unobserved',
    () async {
      final check = FiniteDeviceCheck(
        1,
        BleTarget(selectionId: 'owned-fault-fixture'),
        const DeviceCheckOptions(),
        createTransport: (_) =>
            throw StateError('Fault should prevent construction.'),
        publish: (_) {},
      );

      final work = check.run();
      check.cancel(reason: DeviceCheckCancellation.fault);
      check.cancel();
      await work;

      expect(check.snapshot.state, MeshCoreSessionState.idle);
      expect(check.snapshot.cancellation, DeviceCheckCancellation.fault);
      expect(check.snapshot.resultObservedAt, isNull);
      expect(check.snapshot.info, isNull);
      expect(check.snapshot.failure, isNull);
      expect(check.snapshot.released, isTrue);
    },
  );

  test(
    'primary protocol failure remains after close success and later cancel',
    () async {
      final release = Completer<void>();
      final t = DeviceFixtureTransport(
        respondThrough: 0,
        closeBarrier: release,
      );
      final check = FiniteDeviceCheck(
        1,
        UsbSerialTarget(portPath: 'A'),
        const DeviceCheckOptions(),
        createTransport: (_) => t,
        publish: (_) {},
      );
      final work = check.run();
      await t.opened.future;
      await turn();
      t.received.add(fixtureSelfInfo().sublist(0, 2));
      await t.closing.future;
      await turn();
      check.cancel();
      release.complete();
      await work;
      expect(check.snapshot.failure!.kind, 'protocol');
      expect(check.snapshot.released, true);
    },
  );
  test('successful information survives close failure', () async {
    final target = TcpTarget(host: 'Relay.Example.', port: 5000);
    final check = FiniteDeviceCheck(
      1,
      target,
      const DeviceCheckOptions(),
      createTransport: (_) => DeviceFixtureTransport(failClose: true),
      publish: (_) {},
    );
    await check.run();
    expect(check.snapshot.info?.target, target);
    expect(check.snapshot.failure, null);
    expect(check.snapshot.cleanupFailure!.kind, 'cleanup');
    expect(check.snapshot.sessionCleanup, DeviceCleanup.failed);
    expect(check.snapshot.released, false);
  });
  test('factory failure leaves both cleanup scopes not required', () async {
    final check = FiniteDeviceCheck(
      1,
      UsbSerialTarget(portPath: 'A'),
      const DeviceCheckOptions(),
      createTransport: (_) => throw StateError('private construction failure'),
      publish: (_) {},
    );
    await check.run();
    expect(check.snapshot.failure?.kind, 'observationFailed');
    expect(check.snapshot.sessionCleanup, DeviceCleanup.notRequired);
    expect(check.snapshot.observerCleanup, DeviceCleanup.notRequired);
    expect(check.snapshot.released, true);
  });
  for (final failClose in [false, true]) {
    test(
      'a rejected Check leaves the active owner intact, failClose=$failClose',
      () async {
        final evidence = LinkEvidence();
        final opening = Completer<void>();
        final closing = Completer<void>();
        final original = DeviceFixtureTransport(openBarrier: opening);
        final rejected = DeviceFixtureTransport(
          closeBarrier: closing,
          failClose: failClose,
        );
        FiniteDeviceCheck check(int id, DeviceFixtureTransport transport) =>
            FiniteDeviceCheck(
              id,
              TcpTarget(host: 'owned.invalid', port: 5000),
              const DeviceCheckOptions(),
              createTransport: (_) => transport,
              evidence: evidence,
              publish: (_) {},
            );
        final first = check(1, original);
        final firstRun = first.run();
        await original.opened.future;
        final resources = Map.of(evidence.resources);
        expect(resources[LinkResource.transport], ReleaseState.acquired);
        final second = check(2, rejected);
        final secondRun = second.run();
        try {
          await rejected.closing.future;
          final duringClose = Map.of(evidence.resources);
          expect(second.snapshot.sessionCleanup, DeviceCleanup.pending);
          closing.complete();
          await secondRun;
          expect(second.snapshot.failure, isNotNull);
          expect(
            second.snapshot.sessionCleanup,
            failClose ? DeviceCleanup.failed : DeviceCleanup.succeeded,
          );
          expect(second.snapshot.observerCleanup, DeviceCleanup.notRequired);
          expect((rejected.opens, rejected.closes), (0, 1));
          expect(original.closes, 0);
          expect(evidence.resources, resources);
          expect(duringClose, resources);
        } finally {
          if (!closing.isCompleted) closing.complete();
          opening.complete();
          await firstRun;
        }
        expect(first.snapshot.info, isNotNull);
        expect(original.closes, 1);
        expect(
          evidence.resources[LinkResource.transport],
          ReleaseState.released,
        );
        expect((evidence.opens, evidence.submissions), (1, 2));
      },
    );
  }

  test('session constructor failure safely closes transport not yet owned by session', () async {
    final release = Completer<void>();
    final evidence = LinkEvidence();
    final t = DeviceFixtureTransport(closeBarrier: release);
    final check = FiniteDeviceCheck(
      1,
      UsbSerialTarget(portPath: 'A'),
      const DeviceCheckOptions(),
      createTransport: (_) => t,
      createSession: (_, _) => throw StateError('construct'),
      evidence: evidence,
      publish: (_) {},
    );
    final work = check.run();
    await t.closing.future;
    expect(evidence.resources[LinkResource.transport], ReleaseState.unused);
    expect(check.snapshot.sessionCleanup, DeviceCleanup.pending);
    expect(check.snapshot.settled, false);
    release.complete();
    await work;
    expect(t.opens, 0);
    expect(t.closes, 1);
    expect(check.snapshot.released, true);
  });
  test(
    'native success and host observer cleanup failure remain separate',
    () async {
      final observerEntered = Completer<void>(), release = Completer<void>();
      final evidence = LinkEvidence();
      final check = FiniteDeviceCheck(
        1,
        TcpTarget(host: 'Relay.Example.', port: 5000),
        const DeviceCheckOptions(),
        createTransport: (_) => DeviceFixtureTransport(),
        evidence: evidence,
        cancelObserver: (s) async {
          await s.cancel();
          observerEntered.complete();
          await release.future;
          throw StateError('observer');
        },
        publish: (_) {},
      );
      final work = check.run();
      await observerEntered.future;
      final observedAt = check.snapshot.resultObservedAt;
      expect(observedAt, isNotNull);
      expect(evidence.resources[LinkResource.session], ReleaseState.released);
      expect(
        evidence.resources[LinkResource.checkObserver],
        ReleaseState.releasing,
      );
      expect(check.snapshot.sessionCleanup, DeviceCleanup.succeeded);
      expect(check.snapshot.observerCleanup, DeviceCleanup.pending);
      expect(check.snapshot.settled, false);
      release.complete();
      await work;
      expect(check.snapshot.sessionCleanup, DeviceCleanup.succeeded);
      expect(check.snapshot.observerCleanup, DeviceCleanup.failed);
      expect(
        evidence.resources[LinkResource.checkObserver],
        ReleaseState.failed,
      );
      expect(check.snapshot.resultObservedAt, observedAt);
      expect(check.snapshot.released, false);
    },
  );
  for (final requestTimeout in [true, false]) {
    test(
      'real session ${requestTimeout ? 'request' : 'initialization'} timeout never retries',
      () async {
        final t = DeviceFixtureTransport(respondThrough: 0);
        final check = FiniteDeviceCheck(
          1,
          UsbSerialTarget(portPath: 'A'),
          DeviceCheckOptions(
            requestSeconds: requestTimeout ? 1 : 5,
            initializationSeconds: requestTimeout ? 5 : 1,
          ),
          createTransport: (_) => t,
          publish: (_) {},
        );
        await check.run();
        expect(
          check.snapshot.failure!.kind,
          requestTimeout ? 'requestTimeout' : 'initializationTimeout',
        );
        expect(t.sent.length, 1);
        expect(t.closes, 1);
        expect(check.snapshot.released, true);
      },
    );
  }
}
