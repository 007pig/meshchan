import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart'
    show CoreStorage, LogicalReason, PingSummary, RespondSummary;
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/serial_transport.dart'
    show serialTransportForTest, usbInitializationTransportForTest;
import 'package:meshcore_link/src/transport/tcp_transport.dart'
    show TcpTransport, TemporaryLookupFailure;

import '../../../packages/meshcore_link/test/serial_transport_test.dart'
    show TestClock, TestConnection;
import '../../../packages/meshcore_link/test/support/controlled_tcp.dart';
import '../tool/device_fixture.dart';
import '../tool/diagnostic_fixture.dart';
import 'diagnostic_admission_test.dart' show ControlledStorage;
import 'support/manual_deadline_clock.dart';

final class _Clock extends ManualDeadlineClock {
  @override
  Duration now() => read?.call() ?? current;
  Duration Function()? read;
}

void main() {
  const end = Duration(seconds: 10);
  final destination = TcpTarget(host: 'owned.invalid', port: 5000);
  final source = UsbSerialTarget(portPath: 'owned');
  late WorkerDispatcher worker;
  late ControlledStorage storage;
  late _Clock clock;
  late DeviceFixtureTransport peer;
  CompanionTransport? transport;
  late StreamController<WorkerEvent> events;
  late List<RequestReply> replies;
  void Function()? expireBeforeOpen;
  var quarantineOnSettlement = false;
  late int envelope, factories;
  WiredProof? Function(WiredRiskRequest)? provider;
  WiredProof isolated(WiredRiskRequest r, {Duration until = end}) => WiredProof(
    runtime: r.runtime,
    source: r.source,
    target: r.target,
    revision: r.revision,
    observedAt: Duration.zero,
    validUntil: until,
    isolated: true,
  );
  RequestReply send(RuntimeRequest request) {
    worker.receive(RequestEnvelope(7, ++envelope, request));
    return replies.last;
  }

  DeviceAttempt seed(int id, ConnectionTarget target) {
    final lease = worker.gate.acquire();
    final a = worker.attempts.admit(
      StartDeviceCheck(id, target, const DeviceCheckOptions()),
      envelope: id,
      lease: lease,
    );
    a.link.resources[LinkResource.lease] = ReleaseState.released;
    worker.gate.settle(lease, released: true);
    return a;
  }

  Future<void> settled() => events.stream.firstWhere(
    (event) =>
        event is SnapshotEvent &&
        event.snapshot.gate == DeviceGateState.free &&
        (event.snapshot.deviceCheck?.settled == true ||
            event.snapshot.operation?.done == true),
  );
  void denyBoth({int priorChecks = 0}) {
    final children = worker.attempts.children;
    for (final request in [
      StartDeviceCheck(200, destination, const DeviceCheckOptions()),
      StartRecordedDiagnostic(200, destination, diagnosticRequest()),
    ]) {
      expect(send(request).error, isNotNull);
      expect(
        (
          worker.attempts.children,
          factories,
          storage.records,
          peer.opens,
          peer.sent.length,
        ),
        (children, priorChecks, 0, priorChecks, 2 * priorChecks),
      );
    }
  }

  setUp(() async {
    final dir = Directory.systemTemp.createTempSync('admission-');
    final port = ReceivePort();
    clock = _Clock();
    events = StreamController.broadcast();
    replies = [];
    envelope = factories = 0;
    provider = null;
    expireBeforeOpen = null;
    quarantineOnSettlement = false;
    transport = null;
    peer = DeviceFixtureTransport();
    storage = ControlledStorage(await CoreStorage.open(dataDirectory: dir));
    CompanionTransport create(ConnectionTarget target) {
      factories++;
      expireBeforeOpen?.call();
      return transport ?? peer;
    }

    worker = WorkerDispatcher(
      WorkerBootstrap(7, dir.path, port.sendPort),
      bleClock: clock,
      wiredEvidence: (r) => provider?.call(r),
      createCheckTransport: create,
      createDiagnosticTransport: create,
      openStorage: (_) async => storage,
      send: (e) {
        if (quarantineOnSettlement &&
            e is SnapshotEvent &&
            e.snapshot.deviceCheck?.settled == true) {
          quarantineOnSettlement = false;
          worker.gate.settle(worker.gate.generation, released: false);
        }
        events.add(e);
        if (e is RequestReply) replies.add(e);
      },
      finish: () {},
    );
    final ready = events.stream.firstWhere(
      (e) => e is SnapshotEvent && e.snapshot.phase == RuntimePhase.ready,
    );
    worker.start();
    await ready;
    addTearDown(() async {
      final released = events.stream.firstWhere((e) => e is ReleaseReport);
      worker.receive(RequestEnvelope(7, ++envelope, const ShutdownRuntime()));
      expect((await released as ReleaseReport).resourcesReleased, isTrue);
      await events.close();
      port.close();
      dir.deleteSync(recursive: true);
    });
  });

  const retry = DeviceCheckOptions(retryTemporaryDns: true);
  Future<void> startRetry({bool quarantined = false}) async {
    transport = TcpTransport(
      destination,
      resolver: (_) async => throw const TemporaryLookupFailure(),
      connector: (_, _) => fail('Unexpected dial'),
    );
    quarantineOnSettlement = quarantined;
    final settled = events.stream.firstWhere(
      (e) =>
          e is SnapshotEvent &&
          (quarantined
              ? e.snapshot.retry?.end == RetryEnd.cleanup
              : e.snapshot.retry?.waiting != null),
    );
    expect(
      send(StartDeviceCheck(10, destination, retry)).value,
      isA<Accepted>(),
    );
    await settled;
  }

  test(
    'backoff rejects direct competing starts and discovery without a lease',
    () async {
      expect(send(StartDeviceCheck(1, source, retry)).error, isNotNull);
      await startRetry();
      final lease = worker.gate.generation;
      for (final request in [
        StartDeviceCheck(11, destination, retry),
        StartRecordedDiagnostic(11, destination, diagnosticRequest()),
        const RefreshDevicePorts(2),
        const ReserveBleScan(),
      ]) {
        expect(send(request).error, isNotNull);
      }
      expect(worker.gate.generation, lease);
      expect(worker.snapshot.gate, DeviceGateState.free);
      expect((worker.attempts.children, factories, storage.records), (1, 1, 0));
      for (var i = 0; i < 2; i++) {
        expect(send(const CancelDeviceCheck(7, 10)).value, isA<Accepted>());
      }
      expect(clock.hasActiveTimers, isFalse);
      expect(worker.snapshot.retry!.end, RetryEnd.canceled);
    },
  );

  test('a late matching release never revives a quarantined retry', () async {
    await startRetry(quarantined: true);
    final a = worker.attempts.latest!;
    expect(retryableLookup(a), isFalse);
    for (final lease in [a.lease - 1, a.lease]) {
      worker.gate.settle(lease, released: true, lateEvidence: true);
      expect(worker.snapshot.deviceCheck!.gateReleased, lease == a.lease);
      expect(worker.snapshot.retry!.end, RetryEnd.cleanup);
      expect(clock.hasActiveTimers, isFalse);
    }
  });

  for (final cancel in [true, false]) {
    test(
      'selection confirmation cannot outlive ${cancel ? 'Cancel' : 'the budget'}',
      () async {
        await startRetry();
        final pending = events.stream.firstWhere((e) => e is VerifyCheckRetry);
        clock.current += const Duration(seconds: 1);
        clock.fireDue();
        final verify = await pending as VerifyCheckRetry;
        void confirm(int generation, int child, int schedule) {
          worker.receive(
            ConfirmCheckRetry(generation, verify.id, child, schedule, true),
          );
        }

        confirm(6, verify.child, verify.schedule);
        confirm(7, verify.child - 1, verify.schedule);
        confirm(7, verify.child, verify.schedule - 1);
        expect(worker.attempts.children, 1);
        if (cancel) send(const CancelDeviceCheck(7, 10));
        clock.current += const Duration(seconds: 14);
        clock.fireDue();
        confirm(7, verify.child, verify.schedule);
        expect(
          worker.snapshot.retry!.end,
          cancel ? RetryEnd.canceled : RetryEnd.budget,
        );
        expect(worker.attempts.children, 1);
        expect(clock.hasActiveTimers, isFalse);
      },
    );
  }

  test('missing or contradictory facts cannot authorize a wake', () async {
    await startRetry();
    final a = worker.attempts.latest!;
    expect(retryableLookup(a), isTrue);
    final link = a.link;
    for (final resource in [
      LinkResource.lease,
      LinkResource.socket,
      LinkResource.socketReader,
      LinkResource.connector,
      LinkResource.frames,
      LinkResource.transport,
      LinkResource.session,
      LinkResource.checkObserver,
    ]) {
      final old = link.resources.remove(resource)!;
      expect(retryableLookup(a), isFalse);
      link.resources[resource] = ReleaseState.failed;
      expect(retryableLookup(a), isFalse);
      link.resources[resource] = old;
    }
    link.dnsCalls = null;
    expect(retryableLookup(a), isFalse);
    link.dnsCalls = 1;
    link.deliveries++;
    expect(retryableLookup(a), isFalse);
    clock.current += const Duration(seconds: 1);
    clock.fireDue();
    expect(worker.snapshot.retry!.active, isFalse);
    expect((worker.attempts.children, factories), (1, 1));
  });

  for (final renew in [false, true]) {
    test(
      'a retry rechecks old replies and preserves the initial permit (renew = $renew)',
      () async {
        seed(1, source).link.reserve(1)
          ..dispatch()
          ..written();
        provider = isolated;
        await startRetry();
        provider = renew
            ? (r) => isolated(r, until: const Duration(minutes: 1))
            : null;
        clock.current = renew ? end : const Duration(seconds: 2);
        clock.fireDue();
        expect(worker.snapshot.retry!.end, RetryEnd.access);
        expect(clock.hasActiveTimers, isFalse);
        expect((worker.attempts.children, factories), (2, 1));
      },
    );
  }

  test('R07d irreversible Stop rejects both kinds even after Resume', () {
    send(const StopRuntime());
    expect(send(const ResumeAdmission()).error, isNotNull);
    denyBoth();
    expect(
      worker.lastAdmission!.restrictions,
      contains(DeviceRestriction.stopped),
    );
  });

  test(
    'recovery observations never reserve a lease or replace admission',
    () async {
      final a = seed(1, source);
      a.link.reserve(1)
        ..dispatch()
        ..written();
      final lease = worker.gate.generation;
      Future<RecoveryObservation> observe(ConnectionTarget target) async {
        final result = events.stream.firstWhere(
          (e) => e is RecoveryObservation,
        );
        worker.receive(
          ObserveRecovery(7, worker.snapshot.sequence, 1, target, null),
        );
        return await result as RecoveryObservation;
      }

      expect(
        worker.snapshot.restrictions,
        contains(DeviceRestriction.ownership),
      );
      expect(
        (await observe(source)).restrictions,
        contains(DeviceRestriction.ownership),
      );
      expect(
        (await observe(destination)).restrictions,
        contains(DeviceRestriction.ownership),
      );
      final before = worker.snapshot.sequence;
      provider = isolated;
      worker.recoveryEvidenceChanged();
      expect(worker.snapshot.sequence, before + 1);
      expect(
        (await observe(source)).restrictions,
        contains(DeviceRestriction.ownership),
      );
      final eligible = await observe(destination);
      expect(eligible.restrictions, isEmpty);
      expect(eligible.remaining, end - clock.current);
      clock.current = end;
      expect(
        (await observe(destination)).restrictions,
        contains(DeviceRestriction.expired),
      );
      expect(worker.lastAdmission, isNull);
      expect(worker.gate.generation, lease);
      expect(
        (
          worker.attempts.requests,
          worker.attempts.children,
          factories,
          storage.records,
        ),
        (0, 1, 0, 0),
      );
      // A stale click after eligibility changed still reaches the final gate.
      denyBoth();
      expect(worker.attempts.requests, 2);
      expect(
        worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.expired),
      );
    },
  );

  test('R04 matching release removes only quarantine', () async {
    // Report uncertainty at the actual Check settlement boundary. The
    // ordinary completion cannot silently promote this lease to released.
    quarantineOnSettlement = true;
    final quarantined = events.stream.firstWhere(
      (e) =>
          e is SnapshotEvent && e.snapshot.gate == DeviceGateState.quarantined,
    );
    expect(
      send(StartDeviceCheck(1, source, const DeviceCheckOptions())).value,
      isA<Accepted>(),
    );
    await quarantined;
    final a = worker.attempts.latest!;
    final lease = a.lease;
    expect(a.link.submissions, 2);
    expect(a.link.resources[LinkResource.lease], ReleaseState.unknown);
    provider = (r) => isolated(r, until: clock.now());
    final firstResult = worker.snapshot.deviceCheck!.resultObservedAt;
    final version = worker.snapshot.sequence;
    for (final proof in [null, lease - 1, lease]) {
      if (proof != null) {
        worker.gate.settle(proof, released: true, lateEvidence: true);
      }
      worker.gate.settle(lease, released: false);
      expect(worker.snapshot.checkSubmissions, 2);
      expect(worker.snapshot.deviceCheck!.resultObservedAt, firstResult);
      expect(worker.snapshot.deviceCheck!.gateReleased, proof == lease);
      expect(worker.snapshot.sequence, version + (proof == lease ? 1 : 0));
      expect(
        worker.snapshot.checkCleanup,
        proof == lease ? isNull : DeviceRestriction.quarantined,
      );
      expect(
        worker.snapshot.restrictions,
        contains(DeviceRestriction.ownership),
      );
      denyBoth(priorChecks: 1);
      expect(
        a.link.resources[LinkResource.lease],
        proof == lease ? ReleaseState.released : ReleaseState.unknown,
      );
      expect(
        worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.expired),
      );
      expect(
        worker.lastAdmission!.restrictions.contains(
          DeviceRestriction.quarantined,
        ),
        proof != lease,
      );
    }
  });

  test(
    'all sources including a USB child and compacted reads require proof',
    () {
      final a = seed(1, source);
      a.link.current = a.link.reserve(0x16)
        ..dispatch()
        ..written();
      final extra = a.link.extraQuery()
        ..dispatch()
        ..writeFailed();
      expect(extra.parent, 1);
      final b = seed(2, TcpTarget(host: 'other.invalid', port: 1));
      for (var i = 0; i <= LinkEvidence.emptyReadDetailLimit; i++) {
        b.link.reserve(0x0a)
          ..dispatch()
          ..written()
          ..reply(rejected: false, attributable: false)
          ..finish(success: true, emptyRead: true);
      }
      seed(3, source);
      expect(b.link.unresolvedEmptyReadsInSummary, 1);
      expect(
        b.link.compactedMatches,
        hasLength(LinkEvidence.emptyReadDetailLimit),
      );
      for (final covered in [source, b.request.target]) {
        provider = (r) => r.source == covered ? isolated(r) : null;
        denyBoth();
      }
      provider = (r) {
        if (r.source != source) clock.current = end;
        return isolated(r, until: r.source == source ? end : end * 2);
      };
      denyBoth();
      expect(
        worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.expired),
      );
    },
  );

  test(
    'a summarized overflow cannot be isolated by spelling or late receipts',
    () {
      for (var i = 1; i <= 100; i++) {
        seed(i, TcpTarget(host: 'owned.invalid', port: i)).link.reserve(0x16)
          ..dispatch()
          ..writeFailed();
      }
      final summary = worker.attempts.summarizedHolds[null]!;
      expect(summary.unresolvedCount, 3);
      provider = isolated;
      denyBoth();
      expect(
        worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.ownership),
      );
    },
  );

  test(
    'the admission that trims history still needs the old source at open',
    () async {
      final old = seed(1, source);
      final receipt = old.link.reserve(0x16)..dispatch();
      for (var i = 2; i <= 65; i++) {
        seed(i, source).link.reserve(0x16).dispatch();
      }
      expect(worker.attempts.historyIncomplete, isFalse);
      provider = (r) => worker.attempts.historyIncomplete ? null : isolated(r);
      final done = settled();
      expect(
        send(StartDeviceCheck(200, destination, const DeviceCheckOptions()))
            .value,
        isA<Accepted>(),
      );
      await done;
      expect(worker.attempts.historyIncomplete, isTrue);
      expect(factories, 0);
      receipt.proveUnsubmitted();
      expect(worker.attempts.summarizedHolds[source]!.unresolvedCount, 1);
      expect(
        worker.lastAdmission!.restrictions,
        contains(DeviceRestriction.ownership),
      );
    },
  );

  test('failed or mismatched proof cannot authorize an unknown write', () {
    final a = seed(1, source);
    a.link.reserve(1)
      ..dispatch()
      ..reply(rejected: false, attributable: false)
      ..writeFailed()
      ..finish(success: false);
    provider = (_) => throw StateError('private');
    denyBoth();
    for (final field in [
      'runtime',
      'source',
      'target',
      'revision',
      'future',
      'equal',
    ]) {
      provider = (r) => WiredProof(
        runtime: field == 'runtime' ? 6 : 7,
        source: field == 'source' ? destination : source,
        target: field == 'target' ? source : destination,
        revision: field == 'revision' ? 0 : r.revision,
        observedAt: field == 'future' ? end : r.now,
        validUntil: end,
        isolated: field != 'equal',
      );
      denyBoth();
    }
  });

  test('inner deadline blocks open without a Worker cutoff', () async {
    final inner = _ExpiringPeer();
    inner.clock.current = inner.cutoff;
    peer = inner;
    final done = settled();
    expect(
      send(StartDeviceCheck(1, destination, const DeviceCheckOptions())).value,
      isA<Accepted>(),
    );
    await done;
    expect(inner.opens, 0);
    expect(inner.sent, isEmpty);
    expect(worker.attempts.latest!.checkSucceeded, isFalse);
  });

  for (final expireInner in [true, false]) {
    test(
      'idle wired Check respects both clock domains expireInner=$expireInner',
      () async {
        seed(1, source).link.reserve(1).dispatch();
        provider = isolated;
        final inner = _ExpiringPeer();
        peer = inner;
        final done = settled();
        expect(
          send(
            StartDeviceCheck(
              2,
              destination,
              const DeviceCheckOptions(requestSeconds: 1),
            ),
          ).value,
          isA<Accepted>(),
        );
        await inner.waiting.future.timeout(const Duration(seconds: 5));
        expect(inner.clock.hasActiveTimers, isTrue);
        expect(clock.hasActiveTimers, isTrue);
        if (expireInner) {
          inner.clock.current = inner.cutoff;
          inner.clock.fireDue();
        } else {
          clock.current = end;
          clock.fireDue();
        }
        await done.timeout(const Duration(seconds: 5));
        expect(worker.snapshot.deviceCheck!.failure?.kind, 'transport');
        expect(inner.sent, hasLength(1));
        expect(inner.closes, 1);
        expect(inner.clock.hasActiveTimers, isFalse);
        expect(clock.hasActiveTimers, isFalse);
      },
    );
  }

  test('TCP transfer at expiry closes the socket without a reader', () async {
    seed(1, source).link.reserve(1).dispatch();
    provider = isolated;
    final tcp = ControlledTcp(target: destination);
    transport = tcp.transport;
    tcp.provideTask();
    final done = settled();
    expect(
      send(StartDeviceCheck(2, destination, const DeviceCheckOptions())).value,
      isA<Accepted>(),
    );
    await Future<void>.delayed(Duration.zero);
    expect(tcp.calls, hasLength(1));
    clock.current = end;
    tcp.provideSocket();
    await done.timeout(const Duration(seconds: 5));
    final link = worker.attempts.latest!.link;
    expect(link.deliveries, 1);
    expect(tcp.socket.closeCalls, 1);
    expect(tcp.socket.listenCalls, 0);
    expect(tcp.socket.readiness, isEmpty);
    expect(link.openSucceeded, isFalse);
    expect(link.submissions, 0);
    expect(link.resources[LinkResource.socket], ReleaseState.released);
    expect(link.resources[LinkResource.socketReader], ReleaseState.unused);
  });

  test('expiry during explicit DNS prevents connector invocation', () async {
    seed(1, source).link.reserve(1).dispatch();
    provider = isolated;
    final resolving = Completer<void>();
    final answer = Completer<InternetAddress>();
    var dials = 0;
    transport = TcpTransport(
      destination,
      resolver: (_) {
        resolving.complete();
        return answer.future;
      },
      connector: (_, _) async {
        dials++;
        throw StateError('Unexpected dial');
      },
    );
    final done = settled();
    expect(
      send(StartDeviceCheck(2, destination, const DeviceCheckOptions())).value,
      isA<Accepted>(),
    );
    await resolving.future;
    clock.current = end;
    answer.complete(InternetAddress.loopbackIPv4);
    await done;
    final link = worker.attempts.latest!.link;
    expect((link.dnsCalls, link.dnsSettled), (1, 1));
    expect(dials, 0);
    expect((link.opens, link.deliveries, link.submissions), (1, 0, 0));
    expect(link.resources[LinkResource.connector], ReleaseState.released);
    expect(link.resources[LinkResource.socket], ReleaseState.unused);
    expect(link.openSucceeded, isFalse);
    expect(link.wiredEvidenceValidAfterOpen, isNull);
  });

  for (final phase in ['metadata', 'connection creation']) {
    test('expiry during USB $phase prevents native open', () async {
      seed(1, destination).link.reserve(1).dispatch();
      provider = isolated;
      final serial = TestConnection();
      var visits = 0;
      void expire() {
        visits++;
        clock.current = end;
      }

      transport = phase == 'metadata'
          ? usbInitializationTransportForTest(
              metadata: SerialPortDescription(path: source.portPath),
              onDescribe: expire,
              connection: serial,
              appCompletionQueries: true,
            )
          : UsbInitializationTransport(
              serialTransportForTest(
                portPath: source.portPath,
                createConnection: (_) {
                  expire();
                  return serial;
                },
              ),
            );
      final done = settled();
      expect(
        send(StartDeviceCheck(2, source, const DeviceCheckOptions())).value,
        isA<Accepted>(),
      );
      await done;
      expect(visits, 1);
      expect(serial.calls, isNot(contains('open')));
      expect(serial.calls, phase == 'metadata' ? isEmpty : ['stop', 'dispose']);
      final link = worker.attempts.latest!.link;
      expect((link.opens, link.submissions), (1, 0));
      expect(link.openSucceeded, isFalse);
      expect(link.wiredEvidenceValidAfterOpen, isNull);
      expect(
        link.resources[LinkResource.serialConnection],
        phase == 'metadata' ? ReleaseState.unused : ReleaseState.released,
      );
    });
  }

  for (final usb in [false, true]) {
    test(
      '${usb ? 'USB' : 'TCP'} expires before the first native write',
      () async {
        seed(1, usb ? destination : source).link.reserve(1).dispatch();
        provider = isolated;
        final tcp = ControlledTcp(target: destination);
        final serial = TestConnection();
        if (usb) {
          transport = UsbInitializationTransport(
            serialTransportForTest(
              portPath: source.portPath,
              createConnection: (_) => serial,
            ),
          );
        } else {
          tcp.provideTask();
          tcp.provideSocket();
          transport = tcp.transport;
        }
        clock.read = () {
          final attempt = worker.attempts.latest;
          if (attempt?.key.id == 2 &&
              attempt?.link.current?.dispatched == true) {
            clock.current = end;
          }
          return clock.current;
        };
        final done = settled();
        expect(
          send(
            StartDeviceCheck(
              2,
              usb ? source : destination,
              const DeviceCheckOptions(),
            ),
          ).value,
          isA<Accepted>(),
        );
        await done.timeout(const Duration(seconds: 5));
        final facts = worker.attempts.latest!;
        expect(clock.current, end);
        expect(usb ? serial.writes : tcp.socket.writes, isEmpty);
        expect(facts.checkSucceeded, isFalse);
        final command = facts.link.commands.single;
        expect(command.writeCalls, isNull);
        expect(command.disposition, CommandDisposition.unsubmitted);
        expect(facts.link.unresolvedCount, 0);
        expect(facts.outstanding, isFalse);
      },
    );

    for (final count in [0, 2]) {
      test(
        '${usb ? 'USB' : 'TCP'} stops after $count bytes when permission expires before retry',
        () async {
          seed(1, usb ? destination : source).link.reserve(1).dispatch();
          provider = isolated;
          final paused = Completer<void>();
          final tcp = ControlledTcp(target: destination);
          final serial = TestConnection();
          final retry = TestClock()..gate = Completer<void>();
          if (usb) {
            serial.writeOverride = (bytes) {
              if (serial.writes.length > 1) return bytes.length;
              paused.complete();
              return count;
            };
            transport = UsbInitializationTransport(
              serialTransportForTest(
                portPath: source.portPath,
                createConnection: (_) => serial,
                createClock: () => retry,
              ),
            );
          } else {
            tcp.socket.writeSizes.add(count);
            tcp.socket.onWriteInterest = (enabled) {
              if (enabled) paused.complete();
            };
            tcp.provideTask();
            tcp.provideSocket();
            transport = tcp.transport;
          }
          final done = settled();
          expect(
            send(
              StartDeviceCheck(
                2,
                usb ? source : destination,
                const DeviceCheckOptions(requestSeconds: 1),
              ),
            ).value,
            isA<Accepted>(),
          );
          await paused.future.timeout(const Duration(seconds: 5));
          clock.current = end;
          if (usb) {
            retry.gate!.complete();
          } else {
            tcp.socket.writable();
          }
          await done.timeout(const Duration(seconds: 5));
          final facts = worker.attempts.latest!;
          expect(usb ? serial.writes.length : tcp.socket.writes.length, 1);
          expect(
            usb
                ? serial.calls.where((c) => c == 'close').length
                : tcp.socket.closeCalls,
            1,
          );
          if (!usb) expect(tcp.socket.accepted, hasLength(count));
          final command = facts.link.commands.single;
          expect((command.writeCalls, command.bytes), (1, count));
          expect(command.disposition, CommandDisposition.unresolved);
          expect(facts.checkSucceeded, isFalse);
        },
      );
    }
  }

  for (final expired in [false, true]) {
    for (final mode in ['plain', 'deadline', 'USB']) {
      test('$mode receipt after cached SelfInfo expired=$expired', () async {
        final usb = mode == 'USB';
        seed(1, usb ? destination : source).link.reserve(1).dispatch();
        provider = isolated;
        final held = mode == 'deadline'
            ? _DeadlineReceipt()
            : _HeldReceipt(usb: usb);
        transport = usb ? UsbInitializationTransport(held) : held;
        final done = settled();
        expect(
          send(
            StartDeviceCheck(
              2,
              usb ? source : destination,
              const DeviceCheckOptions(),
            ),
          ).value,
          isA<Accepted>(),
        );
        await held.waiting.future.timeout(const Duration(seconds: 5));
        final facts = worker.attempts.latest!;
        final start = facts.link.commands[usb ? 2 : 1];
        expect(start.responseObserved, isTrue);
        expect(start.succeeded, isNull);
        clock.current = expired ? end : end - const Duration(microseconds: 1);
        if (usb) {
          held.received.add(fixtureDeviceInfo());
        } else {
          held.receipt.complete();
        }
        await done.timeout(const Duration(seconds: 5));
        expect(facts.checkSucceeded, !expired);
        expect(start.localWriteCompleted, isTrue);
        expect(start.localWriteFailed, isFalse);
        if (expired) expect(start.disposition, CommandDisposition.unresolved);
        expect(held.closes, 1);
      });
    }

    test('final wired reply at evidence cutoff expired=$expired', () async {
      seed(1, source).link.reserve(1).dispatch();
      provider = isolated;
      final held = _HeldSelfInfo();
      peer = held;
      final done = settled();
      expect(
        send(StartDeviceCheck(2, destination, const DeviceCheckOptions()))
            .value,
        isA<Accepted>(),
      );
      await held.waiting.future;
      clock.current = expired ? end : end - const Duration(microseconds: 1);
      held.received.add(fixtureSelfInfo());
      await done;
      final facts = worker.attempts.latest!;
      expect(facts.checkSucceeded, !expired);
      expect(facts.link.commands.last.responseObserved, !expired);
      expect(facts.link.submissions, 2);
      expect(held.closes, 1);
      expect(clock.hasActiveTimers, isFalse);
      if (expired) {
        expect(
          facts.link.commands.last.disposition,
          CommandDisposition.unresolved,
        );
      }
    });
  }

  test('wired access expires between SelfInfo and ready', () async {
    seed(1, source).link.reserve(1).dispatch();
    provider = isolated;
    final held = _HeldSelfInfo();
    peer = held;
    final done = settled();
    expect(
      send(StartDeviceCheck(2, destination, const DeviceCheckOptions())).value,
      isA<Accepted>(),
    );
    await held.waiting.future;
    await Future<void>.delayed(Duration.zero);
    final facts = worker.attempts.latest!;
    final start = facts.link.commands.last;
    expect(start.localWriteCompleted, isTrue);
    clock.current = end - const Duration(microseconds: 1);
    held.received.add(fixtureSelfInfo());
    // Run after asynchronous frame delivery but before the ready microtask.
    await Future<void>.value();
    clock.current = end;
    expect(start.responseObserved, isTrue);
    expect(start.succeeded, isTrue);
    await done.timeout(const Duration(seconds: 5));
    expect(facts.checkSucceeded, isFalse);
    expect(held.closes, 1);
    expect(clock.hasActiveTimers, isFalse);
  });

  for (final respond in [false, true]) {
    test('History preserves write at cutoff respond=$respond', () async {
      seed(1, source).link.reserve(1).dispatch();
      provider = isolated;
      peer = _ExpireOnSendReceipt(() => clock.current = end)
        ..responding = respond;
      final done = settled();
      expect(
        send(
          StartRecordedDiagnostic(
            2,
            destination,
            diagnosticRequest(respond: respond),
          ),
        ).value,
        isA<Accepted>(),
      );
      await done.timeout(const Duration(seconds: 5));
      final row = (await storage.history.query()).items.single;
      final run = await storage.history.read(row.runId);
      final facts = respond
          ? (run.result as RespondSummary).lastSend!
          : (run.result as PingSummary).send!;
      final command = worker.attempts.latest!.link.commands.singleWhere(
        (command) => command.opcode == 0x3e,
      );
      expect(command.localWriteCompleted, isTrue);
      expect(command.disposition, CommandDisposition.unresolved);
      expect(facts.deviceAcceptanceConfirmed, isFalse);
      expect(facts.localWriteCompleted, isTrue);
      expect(facts.commandFailure!.localWriteCompleted, isTrue);
    });
  }

  for (final (expired, timerFirst, expected) in [
    (false, false, LogicalReason.completed),
    (true, true, LogicalReason.receptionFailed),
    (true, false, LogicalReason.sessionFailed),
  ]) {
    test(
      'silent wired Responder expired=$expired timerFirst=$timerFirst',
      () async {
        seed(1, source).link.reserve(1).dispatch();
        final cutoff = clock.now() + const Duration(seconds: 1);
        provider = (r) => isolated(r, until: cutoff);
        final quiet = _QuietPeer();
        peer = quiet;
        final done = settled();
        expect(
          send(
            StartRecordedDiagnostic(
              2,
              destination,
              diagnosticRequest(respond: true),
            ),
          ).value,
          isA<Accepted>(),
        );
        await quiet.empty.future.timeout(const Duration(seconds: 5));
        final link = worker.attempts.latest!.link;
        expect(link.commands.last.succeeded, isTrue);
        clock.current = cutoff - const Duration(microseconds: 1);
        clock.fireFirst();
        expect(link.resources[LinkResource.inbox], ReleaseState.acquired);
        if (expired) clock.current = cutoff;
        if (timerFirst) clock.fireDue();
        await done.timeout(const Duration(seconds: 5));
        expect(worker.snapshot.operation!.logical, expected);
        expect(link.resources[LinkResource.inbox], ReleaseState.released);
        expect(quiet.sent, hasLength(3));
        expect(quiet.closes, 1);
        expect(clock.hasActiveTimers, isFalse);
      },
    );
  }

  for (final phase in ['registration', 'factory', 'open', 'second write']) {
    test('permission expires at $phase', () async {
      seed(1, source).link.reserve(1).dispatch();
      provider = isolated;
      void expire() => clock.current = end;
      if (phase == 'registration') storage.beforeRecord = expire;
      if (phase == 'factory') storage.beforeFactory = expire;
      if (phase == 'open') expireBeforeOpen = expire;
      if (phase == 'second write') peer = _ExpireOnWrite(expire);
      final done = settled();
      final recorded = phase == 'registration' || phase == 'factory';
      expect(
        send(
          recorded
              ? StartRecordedDiagnostic(2, destination, diagnosticRequest())
              : StartDeviceCheck(2, destination, const DeviceCheckOptions()),
        ).value,
        isA<Accepted>(),
      );
      await done;
      final facts = worker.attempts.latest!;
      expect(worker.attempts.children, 2);
      expect(facts.recording?.runId != null, phase == 'factory');
      if (phase == 'registration') {
        expect(
          facts.terminalOperation!.error?.host,
          CoordinationFault.commandPathUnverified,
        );
        expect(
          worker.snapshot.operation!.error?.host,
          CoordinationFault.commandPathUnverified,
        );
        expect(facts.recording!.saves, isEmpty);
        expect(facts.operation!.resourcesReleased, isTrue);
      }
      expect(factories, recorded ? 0 : 1);
      expect(peer.opens, phase == 'second write' ? 1 : 0);
      expect(peer.sent.length, phase == 'second write' ? 1 : 0);
      expect(facts.link.submissions, peer.sent.length);
      expect(
        facts.link.wiredEvidenceValidAfterOpen,
        phase == 'second write' ? true : null,
      );
    });
  }
}

final class _ExpiringPeer extends DeviceFixtureTransport
    implements ExpiringCompanionTransport {
  _ExpiringPeer() : super(respondThrough: 0);
  final clock = ManualDeadlineClock()..current = const Duration(days: 3);
  final cutoff = const Duration(days: 3, seconds: 1);
  final waiting = Completer<void>();
  @override
  CompanionAccessDeadline get accessDeadline =>
      (clock: clock, cutoff: cutoff, error: StateError('Expired'));
  @override
  Future<void> sendFrame(Uint8List content) async {
    await super.sendFrame(content);
    waiting.complete();
  }
}

final class _ExpireOnSendReceipt extends DiagnosticFixtureTransport {
  _ExpireOnSendReceipt(this.expire);
  final void Function() expire;

  @override
  Future<void> sendFrame(Uint8List bytes) async {
    if (bytes.first != 0x3e) return super.sendFrame(bytes);
    sent.add(Uint8List.fromList(bytes));
    expire();
  }
}

final class _QuietPeer extends DiagnosticFixtureTransport {
  final empty = Completer<void>();
  @override
  Future<void> sendFrame(Uint8List bytes) async {
    await super.sendFrame(bytes);
    if (bytes.first == 0x0a) Timer.run(empty.complete);
  }
}

class _HeldReceipt extends DeviceFixtureTransport {
  _HeldReceipt({this.usb = false}) : super(respondThrough: usb ? 3 : 2);
  final bool usb;
  final waiting = Completer<void>(), receipt = Completer<void>();

  @override
  Future<void> sendFrame(Uint8List content) async {
    await super.sendFrame(content);
    if (sent.length != (usb ? 4 : 2)) return;
    // Let Session consume SelfInfo before releasing the write or USB query.
    Timer.run(waiting.complete);
    if (!usb) await receipt.future;
  }
}

final class _DeadlineReceipt extends _HeldReceipt
    implements DeadlineCompanionTransport {
  @override
  CompanionDeadlineClock get deadlineClock =>
      const ProcessCompanionDeadlineClock();
  @override
  Future<void> openBefore(CompanionDeadline deadline) => open();
  @override
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  }) => sendFrame(content);
  @override
  void commandSettled(int commandId, CompanionCommandDisposition disposition) {}
}

final class _ExpireOnWrite extends DeviceFixtureTransport {
  _ExpireOnWrite(this.expire);
  final void Function() expire;
  @override
  Future<void> sendFrame(Uint8List content) async {
    await super.sendFrame(content);
    expire();
  }
}

final class _HeldSelfInfo extends DeviceFixtureTransport {
  _HeldSelfInfo() : super(respondThrough: 1);
  final waiting = Completer<void>();
  @override
  Future<void> sendFrame(Uint8List content) async {
    await super.sendFrame(content);
    if (sent.length == 2) waiting.complete();
  }
}
