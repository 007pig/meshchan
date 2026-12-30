import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../../tool/device_fixture.dart' show fixtureDeviceInfo, fixtureSelfInfo;
import '../../tool/device_scenario.dart' show deviceState;
import '../../tool/diagnostic_fixture.dart' show diagnosticRequest;
import '../diagnostic_admission_test.dart' show ControlledStorage;

PingParameterRequest _timeoutPing() => PingParameterRequest(
  content: const [0, 128, 255],
  overrides: PingOverrides(
    budgets: const BudgetOverrides(
      requestTimeoutSeconds: 1,
      taskTimeoutSeconds: 10,
    ),
    sendChannelIndex: 3,
    receiveChannelIndex: 2,
    route: RouteOverrides(routeDescriptor: 255),
    endpoints: const EndpointOverrides(localTestId: 1, peerTestId: 2),
    responseTimeoutSeconds: 4,
  ),
);

void main() {
  for (final marker in ['OK', 'ERR']) {
    test(
      'E04 recorded BLE Ping retains a mirrored $marker on both wired paths',
      () async {
        final submitted = Completer<void>();
        final peer = _QueuedCompanion();
        final commands = <int>[];
        final fixture = await _Runtime.start(
          createBackend: (dir) => CompanionFixtureBackend(
            dir,
            onTaskCommand: (link, bytes) async {
              commands.add(bytes.first);
              if (bytes.first == 0x0a) {
                link.notifyTaskFrame(Uint8List.fromList([0x0a]));
              } else {
                submitted.complete();
              }
            },
          ),
        );
        final runtime = fixture.runtime;
        final ble = await fixture.select();
        await fixture.prove(ble);
        final ping = runtime.startRecordedDiagnostic(ble, _timeoutPing());
        (await fixture.preflight(ping.id)).deliver();
        await ping.accepted;
        await submitted.future.timeout(const Duration(seconds: 5));
        expect((await fixture.effects()).writes, 4);
        await fixture.advance(
          fixture.clock.now() + const Duration(seconds: 1),
          fireWorker: true,
        );
        await deviceState(
          runtime,
          (s) => s.operation?.done == true && s.gate == DeviceGateState.free,
        );
        final original = runtime.snapshot.operation!;
        expect(commands, [0x0a, 0x3e]);
        expect(original.resourcesReleased, isTrue);
        expect(original.cleanupSave?.finalCleanup, isTrue);
        final send = (original.summary! as PingSummary).send!;
        expect(
          send.commandFailure?.sessionFailure.kind,
          FailureKind.requestTimeout,
        );
        expect(send.deviceAcceptanceConfirmed, isFalse);
        final baseline = await fixture.effects();
        expect(
          (
            baseline.commits,
            baseline.registrations,
            baseline.opens,
            baseline.connects,
            baseline.writes,
            baseline.closes,
            baseline.rows,
          ),
          (1, 1, 1, 1, 4, 1, 1),
        );
        for (final late in [false, true]) {
          if (late) {
            peer.accept(0x3e, marker, destinations: [_Lane.tcp, _Lane.usb]);
            await fixture.advance(const Duration(minutes: 1), fireWorker: true);
          }
          for (final lane in [_Lane.tcp, _Lane.usb]) {
            for (final record in [false, true]) {
              await _expectFault(
                fixture
                    .begin(_wiredTarget(lane, 'shared'), diagnostic: record)
                    .$2,
                CoordinationFault.commandPathUnverified,
              );
              expect(await fixture.effects(), baseline);
              expect(fixture.facts.whereType<_Barrier>().last.children, 1);
            }
            expect(peer.markers(lane), [if (late) marker]);
          }
        }
        expect(runtime.snapshot.operation!.runId, original.runId);
        expect(runtime.snapshot.operation!.observedAt, original.observedAt);
        expect(runtime.deviceIntentCount, 9);
        await fixture.quit();
      },
    );
  }

  for (final queued in [true, false]) {
    for (final rejection in [true, false]) {
      test(
        'E04 recorded TCP Ping fences USB and BLE with '
        '${queued ? 'queued' : 'late'} ${rejection ? 'ERR' : 'OK'}',
        () async {
          final fixture = await _Runtime.start();
          final runtime = fixture.runtime;
          final peer = _QueuedCompanion();
          final tcp = _wiredTarget(_Lane.tcp, 'shared');
          final usb = _wiredTarget(_Lane.usb, 'shared');
          final unknown = _wiredTarget(_Lane.usb, 'unknown');
          final ble = await fixture.select();
          await fixture.prove(usb);
          await fixture.prove(ble);
          fixture.routeRetainedReply(peer);
          final ping = runtime.startRecordedDiagnostic(tcp, _timeoutPing());
          await ping.accepted;
          (await fixture.next<_WiredOpen>()).allow();
          for (final opcode in [0x16, 1, 0x0a, 0x3e]) {
            final write = await fixture.next<_WiredWrite>();
            expect((write.target, write.opcode), (tcp, opcode));
            if (opcode == 0x3e) break;
            peer.accept(opcode, 'original', destinations: [_Lane.tcp]);
            peer.deliver(_Lane.tcp, write.reply.send);
          }
          void mirror() => peer.accept(
            0x3e,
            rejection ? 'ERR' : 'OK',
            destinations: [_Lane.usb, _Lane.ble],
          );
          if (queued) mirror();
          expect((await fixture.next<_WiredClose>()).target, tcp);
          await deviceState(
            runtime,
            (s) => s.operation?.done == true && s.gate == DeviceGateState.free,
          );
          final original = runtime.snapshot.operation!;
          expect(original.attemptId, ping.id);
          expect(original.resourcesReleased, isTrue);
          expect(original.logicalSave?.state, RecordingSaveState.committed);
          expect(original.cleanupSave?.state, RecordingSaveState.committed);
          expect(original.cleanupSave?.finalCleanup, isTrue);
          final send = (original.summary! as PingSummary).send!;
          expect(
            send.commandFailure?.sessionFailure.kind,
            FailureKind.requestTimeout,
          );
          expect(send.deviceAcceptanceConfirmed, isFalse);
          expect(runtime.deviceIntentCount, 1);
          final baseline = await fixture.effects();
          expect(baseline, (
            commits: 0,
            registrations: 1,
            factories: 1,
            opens: 1,
            connects: 0,
            writes: 4,
            closes: 1,
            rows: 1,
          ));
          expect(fixture.facts.whereType<_Barrier>().last.children, 1);

          Future<void> refuseRelated() async {
            final prior = await fixture.effects();
            final children = fixture.facts.whereType<_Barrier>().last.children;
            final intents = runtime.deviceIntentCount;
            for (final target in [usb, unknown, ble]) {
              for (final record in [false, true]) {
                await _expectFault(
                  fixture.begin(target, diagnostic: record).$2,
                  CoordinationFault.commandPathUnverified,
                );
                expect(await fixture.effects(), prior);
                expect(
                  fixture.facts.whereType<_Barrier>().last.children,
                  children,
                );
              }
            }
            expect(runtime.deviceIntentCount, intents + 6);
          }

          await refuseRelated();
          if (!queued) mirror();
          await refuseRelated();
          // A private USB responder gets only its own replies. Proving
          // isolation for this destination cannot drain the mirrored queues.
          final isolated = _wiredTarget(_Lane.usb, 'private');
          await fixture.prove(isolated, independent: true);
          await fixture.completeWiredCheck(
            fixture.check(isolated),
            _QueuedCompanion(),
            isolated,
            _Lane.usb,
            'private',
          );
          await fixture.advance(const Duration(minutes: 1), fireWorker: true);
          await refuseRelated();
          expect(await fixture.effects(), (
            commits: 0,
            registrations: 1,
            factories: 2,
            opens: 2,
            connects: 0,
            writes: 6,
            closes: 2,
            rows: 1,
          ));
          expect(fixture.facts.whereType<_Barrier>().last.children, 2);
          for (final lane in [_Lane.usb, _Lane.ble]) {
            expect(peer.markers(lane), [rejection ? 'ERR' : 'OK']);
          }
          await fixture.quit();
          final reader = await CoreStorage.open(
            dataDirectory: fixture.directory,
          );
          try {
            final row = (await reader.history.query()).items.single;
            expect(row.runId.value, original.runId);
            expect(row.logicalEndedAt, original.observedAt);
            expect(row.result!.reason, original.logical);
          } finally {
            await reader.close();
          }
        },
      );
    }
  }

  test(
    'retained Companion reply survives reselection and normal Quit',
    () async {
      final directory = await Directory.systemTemp.createTemp('ble-retained-');
      addTearDown(() => directory.delete(recursive: true));
      final peer = _QueuedCompanion();
      final before = await _Runtime.start(directory: directory);
      final selected = await before.select();
      await before.prove(selected);
      final first = before.check(selected);
      final old = await before.preflight(first.id);
      old.deliver();
      await first.accepted;
      final connection = await before.backend.awaitAttempt(1);
      await connection.query.future;
      peer.accept(0x16, 'old', destinations: [_Lane.ble]);
      await before.runtime.cancelDeviceCheck(first.key);
      final canceled = await before.checkDone(first.id);
      expect(canceled.cancelApplied, isTrue);
      expect(canceled.released, isTrue);
      expect(connection.writeCount, 1);
      expect(connection.retired, isTrue);
      expect(peer.markers(_Lane.ble), ['old']);

      final reselected = await before.select();
      expect(reselected, isNot(selected));
      expect((await before.runtime.refreshDevicePorts(1)).ports, hasLength(1));
      before.routeRetainedReply(peer);
      final refused = before.diagnostic(reselected);
      final reselection = await before.preflight(refused.id);
      expect(reselection.grant.path, old.grant.path);
      expect(reselection.grant.scope.lease, greaterThan(old.grant.scope.lease));
      final priorEffects = await before.effects();
      reselection.deliver();
      await _expectFault(
        refused.accepted,
        CoordinationFault.commandPathUnverified,
      );
      expect(await before.effects(), priorEffects);
      expect(peer.markers(_Lane.ble), ['old']);
      await before.quit();

      final after = await _Runtime.start(directory: directory);
      final current = await after.select();
      after.routeRetainedReply(peer);
      final initial = await after.effects();
      expect(initial, (
        commits: 0,
        registrations: 0,
        factories: 0,
        opens: 0,
        connects: 0,
        writes: 0,
        closes: 0,
        rows: 0,
      ));
      final expires = after.diagnostic(current);
      final expired = await after.preflight(expires.id);
      expect(expired.grant.scope.runtime, isNot(old.grant.scope.runtime));
      // Feed the retired runtime's real approval into the current reply port.
      expired.deliver(old.result);
      await after.advance(expired.grant.cutoff, fireWorker: true);
      await _expectFault(
        expires.accepted,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(await after.effects(), initial);

      final replay = after.diagnostic(current);
      final preparing = await after.preflight(replay.id);
      expect(
        preparing.grant.scope.lease,
        greaterThan(expired.grant.scope.lease),
      );
      // Approval replays and the real approval share the worker's reply port.
      // A replay that settles this Prepare instead of the real grant changes
      // its correlated result or reaches registration before this barrier.
      preparing.deliver(old.result);
      preparing.deliver(expired.result);
      preparing.deliver();
      await _expectFault(
        replay.accepted,
        CoordinationFault.commandPathUnverified,
      );
      expect(await after.effects(), initial);
      expect(peer.markers(_Lane.ble), ['old']);
      expect(peer.delivered, isEmpty);

      expect(peer.drain(), ['old']);
      await after.prove(current);
      final fresh = after.check(current);
      final freshPrepare = await after.preflight(fresh.id);
      freshPrepare.deliver(old.result);
      freshPrepare.deliver();
      await after.completeBleCheck(fresh, peer, 'fresh');
      expect(peer.delivered, ['fresh', 'fresh']);
      expect(after.backend.attempts.single.writeCount, 2);
      expect((await after.runtime.refreshDevicePorts(2)).ports, hasLength(1));
      final retry = after.check(current);
      final retryPrepare = await after.preflight(retry.id);
      expect(
        retryPrepare.grant.scope.lease,
        greaterThan(freshPrepare.grant.scope.lease),
      );
      retryPrepare.deliver();
      await after.completeBleCheck(retry, peer, 'check-again');
      expect(peer.delivered, ['fresh', 'fresh', 'check-again', 'check-again']);
      expect(after.backend.attempts.map((link) => link.writeCount), [2, 2]);
      expect(await after.rows(), 0);
      await after.quit();
    },
  );

  for (final submission in BleWriteSubmission.values) {
    test(
      'Cancel fences the same command with ${submission.name} submission evidence',
      () async {
        final heldBeforeNative = submission == BleWriteSubmission.notSubmitted;
        final fixture = await _Runtime.start(
          holdWrites: heldBeforeNative,
          obscureSubmission: submission == BleWriteSubmission.unknown,
        );
        final peer = _QueuedCompanion();
        final selected = await fixture.select();
        await fixture.prove(selected);
        final check = fixture.check(selected);
        (await fixture.preflight(check.id)).deliver();
        await check.accepted;
        final write = await fixture.next<BleBridgeWrite>();
        final connection = await fixture.backend.awaitAttempt(1);
        expect(write.bytes.first, 0x16);
        if (heldBeforeNative) {
          expect(connection.query.isCompleted, isFalse);
        } else {
          await connection.query.future;
          peer.accept(0x16, 'old', destinations: [_Lane.ble]);
        }
        await fixture.runtime.cancelDeviceCheck(check.key);
        final release = await fixture.next<BleBridgeRelease>();
        expect(release.attempt, write.attempt);
        expect(release.write, write.write);
        expect(release.release, BleBridgeReleaseFact.released);
        expect(release.submission, submission);
        expect((await fixture.checkDone(check.id)).cancelApplied, isTrue);
        expect(connection.retired, isTrue);
        expect(connection.writeCount, heldBeforeNative ? 0 : 1);
        await fixture.command(_ReleaseWrites());
        final next = fixture.check(selected);
        final preparation = await fixture.preflight(next.id);
        final effects = await fixture.effects();
        preparation.deliver();
        if (heldBeforeNative) {
          final result = await fixture.completeBleCheck(
            next,
            peer,
            'follow-on',
          );
          expect(result.info?.nodeName, 'follow-on');
          expect(peer.delivered, ['follow-on', 'follow-on']);
        } else {
          await _expectFault(
            next.accepted,
            CoordinationFault.commandPathUnverified,
          );
          expect(await fixture.effects(), effects);
          expect(peer.markers(_Lane.ble), ['old']);
        }
        expect(connection.writeCount, heldBeforeNative ? 0 : 1);
      },
    );
  }

  for (final hostFirst in [true, false]) {
    for (final diagnostic in [true, false]) {
      test('earlier host cutoff remains recoverable for '
          '${diagnostic ? 'diagnostic' : 'Check'}, host timer first=$hostFirst', () async {
        final fixture = await _Runtime.start();
        final peer = _QueuedCompanion();
        final selected = await fixture.select();
        await fixture.prove(selected);
        final (id, accepted) = fixture.begin(selected, diagnostic: diagnostic);
        final pending = await fixture.preflight(id);
        expect(
          pending.grant.cutoff,
          fixture.clock.now() + const Duration(seconds: 2),
        );
        final prior = await fixture.effects();
        if (hostFirst) {
          fixture.clock.current = pending.grant.cutoff;
          fixture.clock.fireDue();
        } else {
          await fixture.advance(pending.grant.cutoff, fireWorker: true);
        }
        await _expectFault(accepted, CoordinationFault.bleAdmissionTimeout);
        if (!hostFirst) fixture.clock.fireDue();
        await deviceState(
          fixture.runtime,
          (s) => s.gate == DeviceGateState.free,
        );
        expect(fixture.runtime.snapshot.phase, RuntimePhase.ready);
        expect(await fixture.effects(), prior);
        expect(fixture.runtime.snapshot.operation, isNull);
        expect(fixture.runtime.snapshot.deviceCheck, isNull);

        // The retired approval is also delivered during an explicit successor.
        await fixture.advance(pending.grant.cutoff);
        final next = fixture.check(selected);
        final current = await fixture.preflight(next.id);
        expect(
          current.grant.scope.lease,
          greaterThan(pending.grant.scope.lease),
        );
        current.deliver(pending.result);
        current.deliver();
        expect(
          (await fixture.completeBleCheck(
            next,
            peer,
            'current',
          )).info?.nodeName,
          'current',
        );
        expect(
          fixture.facts.whereType<BleBridgeCommit>().single.scope,
          current.grant.scope,
        );
        expect(
          fixture.facts.whereType<BleBridgeOpen>().single.grant.scope,
          current.grant.scope,
        );
      });
    }
  }

  for (final lane in [_Lane.usb, _Lane.tcp]) {
    for (final diagnostic in [true, false]) {
      test(
        '${lane.name} ${diagnostic ? 'diagnostic' : 'Check'} cannot inherit queued replies across interfaces',
        () async {
          final fixture = await _Runtime.start();
          final peer = _QueuedCompanion();
          final shared = _wiredTarget(lane, 'shared');
          final unknown = _wiredTarget(lane, 'unknown');
          final independent = _wiredTarget(lane, 'independent');
          final selected = await fixture.select();
          await fixture.prove(selected);
          final check = fixture.check(selected);
          (await fixture.preflight(check.id)).deliver();
          await fixture.completeBleCheck(
            check,
            peer,
            'ble-first',
            mirror: lane,
          );
          expect(peer.markers(lane), ['ble-first', 'ble-first']);
          expect(peer.markers(_Lane.ble), isEmpty);

          Future<void> refuseWired(ConnectionTarget target) async {
            final prior = await fixture.effects();
            await _expectFault(
              fixture.begin(target, diagnostic: diagnostic).$2,
              CoordinationFault.commandPathUnverified,
            );
            expect(await fixture.effects(), prior);
          }

          await refuseWired(shared);
          await refuseWired(unknown);
          expect(
            (await fixture.runtime.refreshDevicePorts(1)).ports,
            hasLength(1),
          );
          await refuseWired(shared);
          // Only this destination is independently isolated. It can complete
          // a real Session without consuming the shared endpoint's next reply.
          await fixture.prove(independent, independent: true);
          final isolatedCheck = fixture.check(independent);
          await fixture.completeWiredCheck(
            isolatedCheck,
            _QueuedCompanion(),
            independent,
            lane,
            'independent',
          );
          expect(peer.markers(lane), ['ble-first', 'ble-first']);
          await refuseWired(shared);
          // The private peer has completed both commands and retired its queue.
          await fixture.prove(independent, independent: true);

          expect(peer.drain(), ['ble-first', 'ble-first']);
          await fixture.prove(shared);
          final (wiredId, wiredAccepted) = fixture.begin(
            shared,
            diagnostic: diagnostic,
          );
          await wiredAccepted;
          (await fixture.next<_WiredOpen>((event) => event.target == shared))
              .allow();
          final wiredWrite = await fixture.next<_WiredWrite>(
            (event) => event.target == shared,
          );
          expect(wiredWrite.opcode, 0x16);
          peer.accept(
            wiredWrite.opcode,
            'wired-pending',
            destinations: [_Lane.ble],
          );
          await fixture.cancel(wiredId, diagnostic: diagnostic);
          await fixture.next<_WiredClose>((event) => event.target == shared);
          await fixture.canceled(wiredId, diagnostic: diagnostic);
          expect(peer.markers(_Lane.ble), ['wired-pending']);

          Future<void> refuseBle(BleTarget target) async {
            final prior = await fixture.effects();
            final (_, accepted) = fixture.begin(target, diagnostic: diagnostic);
            await _expectFault(
              accepted,
              CoordinationFault.commandPathUnverified,
            );
            expect(await fixture.effects(), prior);
          }

          // This selection still has the proof captured before the wired
          // operation. A new token for the same Companion also cannot help.
          await refuseBle(selected);
          final reselected = await fixture.select();
          await refuseBle(reselected);
          expect(peer.markers(_Lane.ble), ['wired-pending']);
          expect(peer.drain(), ['wired-pending']);
          await fixture.prove(reselected);
          final fresh = fixture.check(reselected);
          (await fixture.preflight(fresh.id)).deliver();
          expect(
            (await fixture.completeBleCheck(
              fresh,
              peer,
              'ble-fresh',
              mirror: lane,
            )).info?.nodeName,
            'ble-fresh',
          );
          // The once-valid destination evidence predates this latest submission.
          await refuseWired(shared);
          expect(peer.delivered, [
            'ble-first',
            'ble-first',
            'ble-fresh',
            'ble-fresh',
          ]);

          // A native submission with a still-unanswered command also holds
          // both destinations even when local disconnect has settled.
          expect(peer.drain(), ['ble-fresh', 'ble-fresh']);
          await fixture.prove(shared);
          final pending = fixture.check(reselected);
          final ordinal = fixture.backend.attempts.length + 1;
          (await fixture.preflight(pending.id)).deliver();
          await pending.accepted;
          final pendingLink = await fixture.backend.awaitAttempt(ordinal);
          await pendingLink.query.future;
          peer.accept(0x16, 'ble-pending', destinations: [_Lane.ble, lane]);
          await fixture.cancel(pending.id, diagnostic: false);
          await fixture.canceled(pending.id, diagnostic: false);
          expect(pendingLink.retired, isTrue);
          expect(pendingLink.writeCount, 1);
          await refuseWired(shared);
          await refuseWired(unknown);
          final isolatedAgain = fixture.check(independent);
          await fixture.completeWiredCheck(
            isolatedAgain,
            _QueuedCompanion(),
            independent,
            lane,
            'isolated-again',
          );
          await refuseWired(shared);
          expect(peer.markers(lane), ['ble-pending']);
          expect(peer.markers(_Lane.ble), ['ble-pending']);
          expect(peer.drain(), ['ble-pending', 'ble-pending']);
          await fixture.prove(shared);
          final newWired = fixture.check(shared);
          await fixture.completeWiredCheck(
            newWired,
            peer,
            shared,
            lane,
            'wired-fresh',
          );
          expect(peer.delivered.sublist(peer.delivered.length - 2), [
            'wired-fresh',
            'wired-fresh',
          ]);
          expect(await fixture.rows(), diagnostic ? 1 : 0);

          // Admission is timely, but the adapter holds Open through the
          // evidence cutoff. The first command must never reach the adapter.
          final expiresAt = await fixture.prove(shared);
          final beforeExpiry = await fixture.effects();
          final (expiringId, expiringStart) = fixture.begin(
            shared,
            diagnostic: diagnostic,
          );
          await expiringStart;
          final opening = await fixture.next<_WiredOpen>(
            (event) => event.target == shared,
          );
          await fixture.advance(expiresAt);
          opening.allow();
          if (diagnostic) {
            await deviceState(
              fixture.runtime,
              (s) =>
                  s.operation?.attemptId == expiringId &&
                  s.operation!.done &&
                  s.gate == DeviceGateState.free,
            );
            final result = fixture.runtime.snapshot.operation!;
            expect(result.logical, LogicalReason.initializationFailed);
            expect(result.resourcesReleased, isTrue);
            expect(result.cleanupSave?.finalCleanup, isTrue);
          } else {
            final result = await fixture.checkDone(expiringId);
            expect(result.failure?.kind, 'transport');
            expect(result.released, isTrue);
          }
          final afterExpiry = await fixture.effects();
          expect(afterExpiry.opens, beforeExpiry.opens + 1);
          expect(afterExpiry.closes, beforeExpiry.closes + 1);
          expect(afterExpiry.writes, beforeExpiry.writes);
          expect(afterExpiry.rows, beforeExpiry.rows + (diagnostic ? 1 : 0));
        },
      );
    }
  }
}

enum _Lane { ble, usb, tcp }

ConnectionTarget _wiredTarget(_Lane lane, String label) => switch (lane) {
  _Lane.usb => UsbSerialTarget(portPath: '/owned/$label'),
  _Lane.tcp => TcpTarget(host: '$label.mesh.test', port: 7250),
  _Lane.ble => throw ArgumentError.value(lane),
};

/// The simulated device retains complete responses for each interface. The
/// reply has no host runtime, GATT generation, lease or write identity.
final class _QueuedCompanion {
  final _pending = <_Lane, Queue<({String marker, Uint8List bytes})>>{
    for (final lane in _Lane.values) lane: Queue(),
  };
  final delivered = <String>[];

  void accept(int opcode, String marker, {required List<_Lane> destinations}) {
    final bytes = switch (opcode) {
      0x16 =>
        fixtureDeviceInfo()
          ..fillRange(20, 60, 0)
          ..setRange(20, 20 + marker.length, ascii.encode(marker)),
      0x01 => Uint8List.fromList([
        ...fixtureSelfInfo().take(58),
        ...ascii.encode(marker),
      ]),
      0x0a => Uint8List.fromList([0x0a]),
      0x3e => Uint8List.fromList(marker == 'ERR' ? [1, 4] : [0]),
      _ => throw StateError('Unexpected Companion command'),
    };
    for (final lane in destinations) {
      _pending[lane]!.add((marker: marker, bytes: bytes));
    }
  }

  List<String> markers(_Lane lane) =>
      _pending[lane]!.map((reply) => reply.marker).toList();

  void deliver(_Lane lane, void Function(Uint8List) receive) {
    final reply = _pending[lane]!.removeFirst();
    delivered.add(reply.marker);
    receive(reply.bytes);
  }

  List<String> drain() {
    final markers = [
      for (final queue in _pending.values)
        ...queue.map((reply) => reply.marker),
    ];
    for (final queue in _pending.values) {
      queue.clear();
    }
    return markers;
  }
}

final class _Preflight {
  const _Preflight(this.request, this.result);
  final BleBridgePreflight request;
  final BleBridgePreflightResult result;
  BleBridgeGrant get grant => result.grant!;

  void deliver([BleBridgePreflightResult? replay]) =>
      request.reply.send(replay ?? result);
}

sealed class _Command {}

final class _Advance extends _Command {
  _Advance(this.now, this.fire);
  final Duration now;
  final bool fire;
}

final class _ReleaseWrites extends _Command {}

final class _Proof extends _Command {
  _Proof(this.runtime, this.target, this.observed, {this.independent = false});
  final int runtime;
  final ConnectionTarget target;
  final Duration observed;
  final bool independent;
  Duration get cutoff => observed + const Duration(seconds: 30);
}

final class _Barrier extends _Command {
  _Barrier([this.children = 0]);
  final int children;
}

enum _Fact { registration, factory }

final class _Runtime {
  _Runtime(
    this.directory, {
    CompanionFixtureBackend Function(Directory)? createBackend,
    required bool holdWrites,
    required bool obscureSubmission,
  }) {
    backend =
        createBackend?.call(directory) ??
        (CompanionFixtureBackend(directory)..holdResponses = true);
    runtime = RuntimeController(
      resolveDirectory: () async => directory.path,
      bleDiscovery: BleDiscoveryOwner(backend, clock: _DiscoveryClock(clock)),
      bleClock: clock,
      deadline: const Duration(seconds: 2),
      entry: _worker(
        observer.sendPort,
        holdWrites: holdWrites,
        obscureSubmission: obscureSubmission,
      ),
    );
    observation = observer.listen((event) {
      facts.add(event);
      updates.add(event);
    });
  }
  final Directory directory;
  final clock = _Clock();
  final observer = ReceivePort();
  final facts = <Object?>[];
  final _consumed = <Object>{};
  final updates = StreamController<Object?>.broadcast(sync: true);
  late final StreamSubscription<Object?> observation;
  late final CompanionFixtureBackend backend;
  late final RuntimeController runtime;
  late final SendPort commands;

  static Future<_Runtime> start({
    Directory? directory,
    CompanionFixtureBackend Function(Directory)? createBackend,
    bool holdWrites = false,
    bool obscureSubmission = false,
  }) async {
    final home =
        directory ?? await Directory.systemTemp.createTemp('ble-reply-');
    if (directory == null) addTearDown(() => home.delete(recursive: true));
    final fixture = _Runtime(
      home,
      createBackend: createBackend,
      holdWrites: holdWrites,
      obscureSubmission: obscureSubmission,
    );
    addTearDown(() async {
      // A stalled assertion must not leave the owned worker or reply ports alive.
      try {
        await fixture.quit();
      } finally {
        await fixture.observation.cancel();
        fixture.observer.close();
        await fixture.updates.close();
        await fixture.backend.dispose();
      }
    });
    await fixture.runtime.start();
    fixture.commands = await fixture.next<SendPort>();
    return fixture;
  }

  Future<T> next<T>([bool Function(T)? where]) async {
    bool matches(Object? event) =>
        event is T &&
        !_consumed.contains(event) &&
        (where?.call(event) ?? true);
    final event =
        facts.where(matches).firstOrNull ??
        await updates.stream
            .firstWhere(matches)
            .timeout(const Duration(seconds: 5));
    _consumed.add(event!);
    return event as T;
  }

  Future<BleTarget> select() async {
    await runtime.startBleScan();
    final snapshot = runtime.bleSnapshot!;
    if (snapshot.candidates.isEmpty) {
      await runtime.bleChanges!.firstWhere(
        (state) => state.candidates.isNotEmpty,
      );
    }
    runtime.stopBleScan();
    await deviceState(runtime, (state) => state.gate == DeviceGateState.free);
    return runtime.selectBle(runtime.bleSnapshot!.candidates.single.id)!;
  }

  void routeRetainedReply(_QueuedCompanion peer) {
    // If admission lets a new native connection reach DEVICE_QUERY, deliver
    // the queued reply as a notification owned by that new connection.
    unawaited(
      backend.awaitAttempt(backend.attempts.length + 1).then((link) async {
        await link.query.future;
        if (peer.markers(_Lane.ble).isNotEmpty) {
          peer.deliver(_Lane.ble, link.notifyTaskFrame);
        }
      }),
    );
  }

  DeviceCheckHandle check(ConnectionTarget target) =>
      runtime.startDeviceCheck(target, const DeviceCheckOptions());
  DiagnosticHandle diagnostic(ConnectionTarget target) =>
      runtime.startRecordedDiagnostic(target, diagnosticRequest());

  (int, Future<void>) begin(
    ConnectionTarget target, {
    required bool diagnostic,
  }) {
    if (diagnostic) {
      final handle = this.diagnostic(target);
      return (handle.id, handle.accepted);
    }
    final handle = check(target);
    return (handle.id, handle.accepted);
  }

  Future<void> cancel(int id, {required bool diagnostic}) => diagnostic
      ? runtime.request(CancelRecordedDiagnostic(runtime.generation, id))
      : runtime.cancelDeviceCheck((generation: runtime.generation, id: id));

  Future<void> canceled(int id, {required bool diagnostic}) async {
    if (diagnostic) {
      await deviceState(
        runtime,
        (s) =>
            s.operation?.attemptId == id &&
            s.operation!.done &&
            s.gate == DeviceGateState.free,
      );
      final result = runtime.snapshot.operation!;
      expect(result.logical, LogicalReason.canceled);
      expect(result.resourcesReleased, isTrue);
      expect(result.logicalSave?.state, RecordingSaveState.committed);
      expect(result.cleanupSave?.finalCleanup, isTrue);
    } else {
      final result = await checkDone(id);
      expect(result.cancelApplied, isTrue);
      expect(result.released, isTrue);
    }
  }

  Future<_Preflight> preflight(int attempt) =>
      next<_Preflight>((event) => event.grant.scope.start == attempt);

  Future<DeviceCheckSnapshot> checkDone(int attempt) async {
    await deviceState(
      runtime,
      (state) =>
          state.deviceCheck?.id == attempt &&
          state.deviceCheck!.settled &&
          state.gate == DeviceGateState.free,
    );
    return runtime.snapshot.deviceCheck!;
  }

  Future<DeviceCheckSnapshot> completeBleCheck(
    DeviceCheckHandle check,
    _QueuedCompanion peer,
    String marker, {
    _Lane? mirror,
  }) async {
    final ordinal = backend.attempts.length + 1;
    await check.accepted;
    final connection = await backend.awaitAttempt(ordinal);
    await connection.query.future;
    peer.accept(0x16, marker, destinations: [_Lane.ble, ?mirror]);
    peer.deliver(_Lane.ble, connection.notifyTaskFrame);
    await connection.appStart.future;
    peer.accept(0x01, marker, destinations: [_Lane.ble, ?mirror]);
    peer.deliver(_Lane.ble, connection.notifyTaskFrame);
    final result = await checkDone(check.id);
    _expectChecked(result, marker);
    return result;
  }

  Future<void> completeWiredCheck(
    DeviceCheckHandle check,
    _QueuedCompanion peer,
    ConnectionTarget target,
    _Lane lane,
    String marker,
  ) async {
    await check.accepted;
    (await next<_WiredOpen>((event) => event.target == target)).allow();
    for (final opcode in [0x16, 0x01]) {
      final write = await next<_WiredWrite>((event) => event.target == target);
      expect(write.opcode, opcode);
      peer.accept(opcode, marker, destinations: [lane]);
      peer.deliver(lane, write.reply.send);
    }
    _expectChecked(await checkDone(check.id), marker);
  }

  void _expectChecked(DeviceCheckSnapshot result, String marker) {
    expect(result.failure, isNull);
    expect(result.released, isTrue);
    expect(result.info?.hardwareModel, marker);
    expect(result.info?.nodeName, marker);
  }

  Future<void> command(_Command command) async {
    commands.send(command);
    // The following request travels on the same host-to-worker command port.
    await runtime.request(const GetStatus());
  }

  Future<Duration> prove(
    ConnectionTarget target, {
    bool independent = false,
  }) async {
    await advance(clock.now() + const Duration(microseconds: 1));
    final proof = _Proof(
      runtime.generation,
      target,
      clock.now(),
      independent: independent,
    );
    await command(proof);
    return proof.cutoff;
  }

  Future<void> advance(Duration time, {bool fireWorker = false}) {
    clock.current = time;
    return command(_Advance(time, fireWorker));
  }

  Future<int> rows() async {
    final page = await runtime.request(
      const QueryHistory(HistorySelection()),
    ) as HistoryPageValue;
    return page.page.items.length;
  }

  Future<
    ({
      int commits,
      int registrations,
      int factories,
      int opens,
      int connects,
      int writes,
      int closes,
      int rows,
    })
  >
  effects() async {
    commands.send(_Barrier());
    await next<_Barrier>();
    final connections = backend.attempts;
    return (
      commits: facts.whereType<BleBridgeCommit>().length,
      registrations: facts.where((value) => value == _Fact.registration).length,
      factories: facts.where((value) => value == _Fact.factory).length,
      opens:
          facts.whereType<BleBridgeOpen>().length +
          facts.whereType<_WiredOpen>().length,
      connects: connections.where((link) => link.connecting.isCompleted).length,
      writes:
          connections.fold(0, (total, link) => total + link.writeCount) +
          facts.whereType<_WiredWrite>().length,
      closes:
          connections.where((link) => link.canceled.isCompleted).length +
          facts.whereType<_WiredClose>().length,
      rows: await rows(),
    );
  }

  Future<void> quit() async {
    final receipt = await runtime.shutdown();
    expect(receipt.canExit, isTrue);
    expect(receipt.resourcesReleased, isTrue);
    expect(receipt.workerExited, isTrue);
    expect(backend.hasConnectionResources, isFalse);
    expect(backend.eventsObserved, isFalse);
  }
}

Future<void> _expectFault(Future<void> accepted, CoordinationFault reason) =>
    expectLater(
      accepted,
      throwsA(
        isA<RuntimeFault>().having((error) => error.host, 'host fault', reason),
      ),
    );

void Function(WorkerBootstrap) _worker(
  SendPort observer, {
  required bool holdWrites,
  required bool obscureSubmission,
}) => (bootstrap) {
  final commands = ReceivePort(),
      ordered = ReceivePort(),
      control = ReceivePort(),
      approvals = ReceivePort(),
      releases = ReceivePort();
  final root = bootstrap.bleBridge!;
  final pending = <BleBridgeScope, BleBridgePreflight>{};
  final closes = <int, BleBridgeClose>{};
  final writes = <BleBridgeWrite>[];
  var blockWrites = holdWrites;
  final clock = _Clock();
  final evidence = _Evidence();
  ordered.listen((message) {
    switch (message) {
      case BleBridgePreflight():
        pending[message.scope] = message;
        root.ordered.send(
          BleBridgePreflight(
            scope: message.scope,
            target: message.target,
            cutoff: message.cutoff,
            reply: approvals.sendPort,
          ),
        );
      case BleBridgeWrite() when blockWrites:
        writes.add(message);
        observer.send(message);
      case _Barrier():
        observer.send(message);
      default:
        if (message is BleBridgeOpen ||
            message is BleBridgeCommit ||
            message is BleBridgeWrite) {
          observer.send(message);
        }
        root.ordered.send(message);
    }
  });
  approvals.listen((message) {
    final result = message as BleBridgePreflightResult;
    observer.send(_Preflight(pending.remove(result.scope)!, result));
  });
  control.listen((message) {
    if (message is BleBridgeClose) {
      closes[message.request] = message;
      root.control.send(
        BleBridgeClose(
          runtime: message.runtime,
          attempt: message.attempt,
          request: message.request,
          write: message.write,
          shutdown: message.shutdown,
          reply: releases.sendPort,
        ),
      );
    } else {
      root.control.send(message);
    }
  });
  releases.listen((message) {
    final release = message as BleBridgeRelease;
    final close = closes[release.request]!;
    if (release.release != BleBridgeReleaseFact.unknown) {
      closes.remove(release.request);
    }
    if (release.write case final int write when obscureSubmission) {
      BleBridgeRelease project(int id, BleWriteSubmission submission) =>
          BleBridgeRelease(
            runtime: release.runtime,
            attempt: release.attempt,
            request: release.request,
            nativeGeneration: release.nativeGeneration,
            write: id,
            release: release.release,
            submission: submission,
          );
      // Affirmative evidence for a different write cannot clear this command.
      close.reply.send(project(write + 1, BleWriteSubmission.notSubmitted));
      final withoutDisposition = project(write, BleWriteSubmission.unknown);
      observer.send(withoutDisposition);
      close.reply.send(withoutDisposition);
    } else {
      observer.send(release);
      close.reply.send(release);
    }
  });
  final dispatcher = WorkerDispatcher(
    WorkerBootstrap(
      bootstrap.generation,
      bootstrap.directory,
      bootstrap.events,
      bleBridge: BleBridgeEndpoint(
        runtime: bootstrap.generation,
        ordered: ordered.sendPort,
        control: control.sendPort,
      ),
    ),
    send: bootstrap.events.send,
    finish: () {
      for (final port in [commands, ordered, control, approvals, releases]) {
        port.close();
      }
    },
    enumeratePorts: () => const [SerialPortDescription(path: '/owned/fixture')],
    createCheckTransport: (target) {
      observer.send(_Fact.factory);
      return _WiredLink(target, observer);
    },
    createDiagnosticTransport: (target) => _WiredLink(target, observer),
    openStorage: (directory) async =>
        ControlledStorage(await CoreStorage.open(dataDirectory: directory))
          ..beforeRecord = (() => observer.send(_Fact.registration))
          ..beforeFactory = (() => observer.send(_Fact.factory)),
    bleClock: clock,
    bleEvidence: evidence,
    wiredEvidence: evidence.wired,
  );
  commands.listen((message) {
    switch (message) {
      case _Advance(:final now, :final fire):
        clock.current = now;
        if (fire) clock.fireDue();
      case _Proof():
        evidence.proofs[message.target] = message;
      case _ReleaseWrites():
        blockWrites = false;
        writes.forEach(root.ordered.send);
        writes.clear();
      case _Barrier():
        ordered.sendPort.send(_Barrier(dispatcher.attempts.children));
      default:
        dispatcher.receive(message);
    }
  });
  observer.send(commands.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
};

final class _WiredOpen {
  const _WiredOpen(this.target, this.reply);
  final ConnectionTarget target;
  final SendPort reply;
  void allow() => reply.send(null);
}

final class _WiredClose {
  const _WiredClose(this.target);
  final ConnectionTarget target;
}

final class _WiredWrite {
  const _WiredWrite(this.target, this.opcode, this.reply);
  final ConnectionTarget target;
  final int opcode;
  final SendPort reply;
}

/// A synthetic serial/TCP adapter. The peer in the test owns reply delivery
/// so that its queue can survive this adapter's real Session close.
final class _WiredLink implements CompanionTransport {
  _WiredLink(this.target, this.observer);
  final ConnectionTarget target;
  final SendPort observer;
  final replies = ReceivePort();
  final received = StreamController<Uint8List>();
  final _open = Completer<void>();

  @override
  Stream<Uint8List> get frames => received.stream;

  @override
  Future<void> open() {
    replies.listen((event) {
      if (event case final Uint8List frame) {
        received.add(frame);
      } else {
        _open.complete();
      }
    });
    observer.send(_WiredOpen(target, replies.sendPort));
    return _open.future;
  }

  @override
  Future<void> sendFrame(Uint8List content) async {
    observer.send(_WiredWrite(target, content.first, replies.sendPort));
  }

  @override
  Future<void> close() async {
    replies.close();
    if (!_open.isCompleted) _open.complete();
    unawaited(received.close());
    observer.send(_WiredClose(target));
  }
}

final class _Evidence implements BlePathEvidenceProvider {
  final proofs = <ConnectionTarget, _Proof>{};

  WiredProof? wired(WiredRiskRequest request) {
    final source = proofs[request.source];
    final destination = proofs[request.target];
    // Independent peers have a private responder per session. The shared
    // responder requires a new observation after its mirrored queues drain.
    final privateSource = source?.independent == true;
    final proof = privateSource ? source : destination;
    if (proof == null) return null;
    return WiredProof(
      runtime: proof.runtime,
      source: request.source,
      target: request.target,
      revision: request.revision,
      observedAt: proof.observed,
      validUntil: proof.cutoff,
      isolated: proof.independent && request.source != request.target,
    );
  }

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    final proof = proofs[request.target];
    // This fixture owns one known Companion and names its single root path.
    const path = 1;
    if (proof == null ||
        request.path != path ||
        request.runtime != proof.runtime) {
      return null;
    }
    return proof.independent
        ? BleIsolatedEndpoint(
            runtime: proof.runtime,
            target: proof.target,
            path: path,
            observedAt: proof.observed,
            validUntil: proof.cutoff,
          )
        : BlePathQuiescence(
            runtime: proof.runtime,
            target: proof.target,
            path: path,
            observedAt: proof.observed,
            validUntil: proof.cutoff,
          );
  }
}

final class _DiscoveryClock implements BleDiscoveryClock {
  const _DiscoveryClock(this.clock);
  final _Clock clock;
  @override
  Duration get now => clock.now();
  @override
  Timer schedule(Duration delay, void Function() wake) =>
      clock.schedule(delay, wake);
}

final class _Clock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 1);
  final timers = <_ManualTimer>[];

  @override
  Duration now() => current;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    final timer = _ManualTimer(current + delay, callback);
    timers.add(timer);
    return timer;
  }

  void fireDue() {
    for (final timer in timers.toList()) {
      if (timer.isActive && current >= timer.cutoff) timer.fire();
    }
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.cutoff, this.callback);
  final Duration cutoff;
  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;

  void fire() {
    cancel();
    tick++;
    callback();
  }

  @override
  void cancel() => isActive = false;
}
