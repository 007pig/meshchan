import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/diagnostics/outcomes.dart';
import 'package:meshchan_app/runtime/device_check.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../../../packages/meshcore_link/test/support/tcp_ownership_fixture.dart';
import '../tool/device_fixture.dart';
import '../tool/diagnostic_fixture.dart';
import '../tool/tcp_fixture.dart';
import 'diagnostic_admission_test.dart' show ControlledStorage;

enum _Trial {
  check,
  lookup,
  query,
  start,
  read,
  send,
  rejected,
  accepted,
  quiet,
  twice,
}

EffectiveParameterRequest _parameters(_Trial trial) {
  const budgets = BudgetOverrides(
    requestTimeoutSeconds: 1,
    taskTimeoutSeconds: 10,
  );
  const endpoints = EndpointOverrides(localTestId: 1, peerTestId: 2);
  final route = RouteOverrides(routeDescriptor: 255);
  if (trial == _Trial.quiet || trial == _Trial.twice) {
    return RespondParameterRequest(
      overrides: RespondOverrides(
        budgets: budgets,
        endpoints: endpoints,
        route: route,
        sendChannelIndex: 3,
        receiveChannelIndex: 2,
        listenDurationSeconds: 1,
        maxResponses: 2,
      ),
    );
  }
  return PingParameterRequest(
    content: tcpFixtureContent,
    overrides: PingOverrides(
      budgets: budgets,
      endpoints: endpoints,
      route: route,
      sendChannelIndex: 3,
      receiveChannelIndex: 2,
      responseTimeoutSeconds: trial == _Trial.accepted ? 1 : 4,
    ),
  );
}

Future<void> _drive(AppTcpPeer peer, _Trial trial) async {
  if (trial == _Trial.query || trial == _Trial.start) {
    await peer.expectQuery();
    if (trial == _Trial.start) {
      await peer.reply(fixtureDeviceInfo());
      expect((await peer.peer.nextFrame()).first, 1);
    }
    return;
  }
  await peer.initialize();
  if (trial == _Trial.check) return;
  if (trial == _Trial.quiet || trial == _Trial.twice) {
    var supplied = 0, acknowledged = 0;
    while (true) {
      final frame = await peer.peer.nextFrame();
      if (frame.first == 0x0a) {
        if (trial == _Trial.quiet || supplied == 2) {
          await peer.reply([0x0a]);
          if (trial == _Trial.quiet) return;
        } else {
          final ping = MeshchanDiagnosticMessage(
            kind: DiagnosticKind.ping,
            runNonce: Uint8List(16),
            requestId: ++supplied,
            senderTestId: 2,
            targetTestId: 1,
            content: Uint8List(0),
          );
          await peer.reply(
            DiagnosticFixtureTransport().channel(encodeDiagnosticPayload(ping)),
          );
        }
      } else {
        expect(frame.first, 0x3e);
        final pong = decodeDiagnosticPayload(Uint8List.sublistView(frame, 5))
            .message!;
        expect(pong.kind, DiagnosticKind.pong);
        expect(pong.requestId, ++acknowledged);
        await peer.reply([0]);
        if (acknowledged == 2) return;
      }
    }
  }
  await peer.readPing(content: tcpFixtureContent);
  if (trial == _Trial.rejected) {
    await peer.reply([1, 4]);
    return;
  }
  if (trial != _Trial.send) await peer.reply([0]);
  if (trial == _Trial.read) {
    await peer.reply([0x83]);
    expect(await peer.peer.nextFrame(), [0x0a]);
  }
}

// The peer sees an ordinary socket. Only the test controls when the client
// starts the actual native close and when the Check observer can retire.
final class _HeldSocket implements TcpSocket {
  _HeldSocket(this.socket);
  final RawSocket socket;
  final closing = Completer<void>(), allowClose = Completer<void>();
  int closes = 0, completed = 0;

  @override
  Stream<RawSocketEvent> get events => socket;
  @override
  int available() => socket.available();
  @override
  Uint8List? read(int count) => socket.read(count);
  @override
  int write(Uint8List bytes, int offset) => socket.write(bytes, offset);
  @override
  set writeEventsEnabled(bool value) => socket.writeEventsEnabled = value;

  @override
  Future<void> close() async {
    closes++;
    closing.complete();
    await allowClose.future;
    await socket.close();
    completed++;
  }
}

void main() {
  test('Check waits for both socket close and observer cancellation', () async {
    final listener = await OwnedTcpLoopback.bind();
    addTearDown(listener.close);
    final target = TcpTarget(host: 'owned.invalid', port: listener.target.port);
    final observer = Completer<void>(), allowCancel = Completer<void>();
    final evidence = LinkEvidence();
    late _HeldSocket socket;
    var lookups = 0, cancellations = 0;
    final check = FiniteDeviceCheck(
      4,
      target,
      const DeviceCheckOptions(),
      evidence: evidence,
      publish: (_) {},
      createTransport: (_) => TcpTransport(
        target,
        resolver: (_) async {
          lookups++;
          return InternetAddress.loopbackIPv4;
        },
        connector: (host, port) async {
          final task = await RawSocket.startConnect(host, port);
          return TcpConnectionTask(
            socket: task.socket.then((raw) => socket = _HeldSocket(raw)),
            cancel: task.cancel,
          );
        },
      ),
      cancelObserver: (subscription) async {
        cancellations++;
        observer.complete();
        await allowCancel.future;
        await subscription.cancel();
      },
    );
    final work = check.run();
    final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
    await peer.initialize();
    await socket.closing.future.timeout(tcpWatchdog);
    final observed = check.snapshot.resultObservedAt;
    expect(observed, isNotNull);
    expect(check.snapshot.info, isNotNull);
    expect(check.snapshot.settled, isFalse);
    expect((socket.closes, socket.completed, cancellations), (1, 0, 0));
    expect(evidence.resources[LinkResource.socket], ReleaseState.releasing);
    check.cancel();
    socket.allowClose.complete();
    await observer.future.timeout(tcpWatchdog);
    await peer.expectEof([0x16, 1]);
    expect(check.snapshot.settled, isFalse);
    expect((socket.closes, socket.completed, cancellations), (1, 1, 1));
    expect(evidence.resources[LinkResource.socket], ReleaseState.released);
    expect(
      evidence.resources[LinkResource.checkObserver],
      ReleaseState.releasing,
    );
    allowCancel.complete();
    await work.timeout(tcpWatchdog);
    await listener.close();
    expect(
      (lookups, evidence.opens, evidence.deliveries, listener.peers.length),
      (1, 1, 1, 1),
    );
    expect(check.snapshot.resultObservedAt, observed);
    expect(check.snapshot.released, isTrue);
    expect(
      evidence.resources[LinkResource.checkObserver],
      ReleaseState.released,
    );
    expect(evidence.unresolved.map((c) => c.opcode), [0x16, 1]);
  });

  const heldTrials = {_Trial.query, _Trial.start, _Trial.send, _Trial.read};
  final scenarios = [
    for (final trial in _Trial.values)
      for (final recordB in [false, if (heldTrials.contains(trial)) true])
        for (final timing
            in trial == _Trial.send
                ? ['queued OK', 'late OK', 'queued ERR', 'late ERR']
                : [''])
          (trial, recordB, timing),
  ];
  for (final (trial, recordB, timing) in scenarios) {
    final blocked = heldTrials.contains(trial);
    final successor = blocked ? (recordB ? 'Start' : 'Check') : 'none';
    test(
      'Worker correlates ${trial.name} $timing B=$successor with peer EOF and reopened History',
      () async {
        final owner = await TcpOwnershipFixture.bind();
        final listener = owner.endpoint;
        final fixture = await _WorkerFixture.open(
          listener,
          lookupFailure: trial == _Trial.lookup,
        );
        final worker = fixture.worker;
        final target = fixture.target;
        final recorded = trial.index >= _Trial.read.index;
        final request = recorded
            ? StartRecordedDiagnostic(4, target, _parameters(trial))
            : StartDeviceCheck(
                4,
                target,
                const DeviceCheckOptions(requestSeconds: 1),
              );
        await fixture.submit(request);
        final attempt = worker.attempts.latest!;
        final link = attempt.link;
        expect(
          (
            attempt.key.runtime,
            attempt.key.id,
            attempt.key.child,
            attempt.envelope,
          ),
          (7, 4, 1, 91),
        );
        CompanionWork? send;
        QueuedReply? queued;
        QueuedReply generate() {
          final reply = owner.generate(
            send!,
            timing.endsWith('OK') ? [0] : [1, 4],
          );
          owner.enqueue(reply, Owner.a);
          return reply;
        }

        if (trial != _Trial.lookup) {
          final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
          await _drive(peer, trial).timeout(tcpWatchdog);
          if (trial == _Trial.send) {
            send = owner.beginWork(Owner.a, 0x3e);
            if (timing.startsWith('queued')) queued = generate();
          }
          await peer.peer.disconnected.timeout(tcpWatchdog);
        }
        await fixture.settle();
        if (blocked) {
          expect(link.resources[LinkResource.lease], ReleaseState.released);
          final before = fixture.counts;
          final outcome = attempt.terminalOperation;
          final observed = attempt.observedAt;
          if (send != null) expect(owner.isQuiescent, isFalse);
          await fixture.refuse(
            recordB,
            CoordinationFault.commandPathUnverified,
          );
          expect(fixture.counts, before);
          if (send != null) {
            final usb = UsbSerialTarget(portPath: 'fixture-only');
            await fixture.submit(
              recordB
                  ? StartRecordedDiagnostic(100, usb, _parameters(trial))
                  : StartDeviceCheck(100, usb, const DeviceCheckOptions()),
              CoordinationFault.commandPathUnverified,
            );
            expect(fixture.counts, before);
            await owner.write(
              queued ?? generate(),
              replaceDestination: Owner.b,
            );
            expect(owner.audit.last.phase, OwnershipPhase.discarded);
            expect(owner.isQuiescent, isTrue);
            expect(attempt.terminalOperation, same(outcome));
            expect(attempt.observedAt, observed);
          }
          expect(fixture.counts, before);
        }
        await fixture.shutdown();
        final connected = trial == _Trial.lookup ? 0 : 1;
        expect(
          (
            fixture.factories,
            fixture.lookups,
            worker.attempts.requests,
            fixture.storage.records,
            fixture.other.peers.length,
          ),
          (
            1,
            1,
            send != null
                ? 3
                : blocked
                ? 2
                : 1,
            recorded ? 1 : 0,
            0,
          ),
        );
        expect(
          (
            worker.attempts.children,
            link.dnsCalls,
            link.opens,
            link.deliveries,
            listener.peers.length,
          ),
          (1, 1, 1, connected, connected),
        );
        expect(attempt.factoryCalls, 1);
        expect(link.openSucceeded, connected == 1);
        expect(link.temporaryLookupFailure, trial == _Trial.lookup);
        expect(link.resources[LinkResource.lease], ReleaseState.released);
        expect(link.resources[LinkResource.session], ReleaseState.released);
        final wire = [
          for (final peer in listener.peers)
            for (final frame in peer.receivedFrames) frame.first,
        ];
        expect(
          link.commands.where((c) => c.dispatched).map((c) => c.opcode),
          wire,
        );
        expect(link.submissions, wire.length);
        expect(
          link.commands.map((c) => c.ordinal),
          List.generate(link.commands.length, (i) => i + 1),
        );
        if (!recorded) {
          expect(wire, switch (trial) {
            _Trial.lookup => <int>[],
            _Trial.query => [0x16],
            _ => [0x16, 1],
          });
          expect(attempt.recording, isNull);
          expect(attempt.terminalCheck!.info != null, trial == _Trial.check);
        } else {
          final facts = attempt.recording!;
          expect(facts.done, isTrue);
          expect(attempt.terminalOperation!.observedAt, facts.observedAt);
          expect(attempt.operation!.observedAt, facts.observedAt);
          expect(facts.runId!.value, attempt.operation!.runId);
          expect(
            facts.saves.map((s) => s.state),
            everyElement(SaveOutcome.committed),
          );
          expect(
            facts.saves.where((s) => s.phase == RecordingPhase.registration),
            hasLength(1),
          );
          expect(
            facts.saves.where((s) => s.phase == RecordingPhase.logical),
            hasLength(1),
          );
          expect(
            facts.saves.where((s) => s.finalCleanup).single,
            facts.saves.last,
          );
          if (trial == _Trial.send) {
            expect(
              facts.saves.where((s) => s.phase == RecordingPhase.cleanup),
              hasLength(3),
            );
          }
          final receipts = attempt.operation!.saves;
          expect(
            receipts.map((s) => s.snapshot!.runId),
            everyElement(facts.runId),
          );
          expect(
            receipts.map((s) => (s.phase, s.finalCleanup)),
            facts.saves.map((s) => (s.phase, s.finalCleanup)),
          );
          final q = wire.where((op) => op == 0x0a).length;
          expect(q, greaterThanOrEqualTo(1));
          final sends = switch (trial) {
            _Trial.quiet => 0,
            _Trial.twice => 2,
            _ => 1,
          };
          expect((link.submissions, link.datagrams), (2 + q + sends, sends));
          if (sends == 1) {
            expect(q, trial == _Trial.read ? 2 : 1);
            final summary = attempt.operation!.summary! as PingSummary;
            expect(
              summary.send!.deviceAcceptanceConfirmed,
              trial != _Trial.send && trial != _Trial.rejected,
            );
            if (trial == _Trial.rejected) {
              expect(link.commands.last.rejectionObserved, isTrue);
              expect(
                summary.send!.commandFailure?.sessionFailure.kind,
                FailureKind.deviceRejected,
              );
            }
            if (trial == _Trial.send) {
              expect(
                summary.send!.commandFailure?.sessionFailure.kind,
                FailureKind.requestTimeout,
              );
            }
            expect(
              diagnosticResult(summary),
              contains(switch (trial) {
                _Trial.read => 'queue read timed out',
                _Trial.send => 'The device may have accepted the send',
                _Trial.rejected =>
                  'An ERR was observed while waiting for send confirmation.',
                _ => 'No matching PONG was observed',
              }),
            );
            expect(summary.roundTripSucceeded, isFalse);
            expect(link.pongMatches, 0);
          }
        }
        if (const [
          _Trial.query,
          _Trial.start,
          _Trial.send,
          _Trial.read,
        ].contains(trial)) {
          final held = link.commands.last;
          expect(held.disposition, CommandDisposition.unresolved);
          expect(held.responseObserved || held.rejectionObserved, isFalse);
          expect(held.localWriteCompleted, isTrue);
          expect(held.succeeded, isFalse);
        }
        final reader = await CoreStorage.open(dataDirectory: fixture.directory);
        try {
          final rows = (await reader.history.query()).items;
          expect(rows.map((r) => r.runId), [
            if (recorded) attempt.recording!.runId,
          ]);
          if (recorded) {
            expect(
              rows.single.result!.reason,
              attempt.recording!.logicalReason,
            );
            expect(rows.single.logicalEndedAt, attempt.recording!.observedAt);
          }
        } finally {
          await reader.close();
        }
      },
    );
  }
  _barrierTests();
  _proofTests();
}

final class _WorkerFixture {
  _WorkerFixture(this.storage, this.directory, this.other, this.target);
  final ControlledStorage storage;
  final Directory directory;
  final OwnedTcpLoopback other;
  final TcpTarget target;
  late final WorkerDispatcher worker;
  final _released = Completer<ReleaseReport>();
  var _settled = Completer<void>();
  final _pending = <int, Completer<RequestReply>>{};
  int factories = 0, lookups = 0, _id = 90;
  WiredProof? Function(WiredRiskRequest)? evidence;

  static Future<_WorkerFixture> open(
    OwnedTcpLoopback listener, {
    bool lookupFailure = false,
    Future<void> Function()? resolving,
    TcpConnector? connector,
    Future<void> Function(StreamSubscription<MeshCoreSessionEvent>)?
    cancelObserver,
  }) async {
    final directory = Directory.systemTemp.createTempSync('attempt-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final other = await OwnedTcpLoopback.bind();
    addTearDown(other.close);
    final port = ReceivePort();
    addTearDown(port.close);
    final ready = Completer<void>();
    final fixture = _WorkerFixture(
      ControlledStorage(await CoreStorage.open(dataDirectory: directory)),
      directory,
      other,
      TcpTarget(host: 'owned.invalid', port: listener.target.port),
    );
    CompanionTransport create(ConnectionTarget selected) {
      fixture.factories++;
      expect(selected, anyOf(fixture.target, other.target));
      return TcpTransport(
        selected as TcpTarget,
        connector: connector,
        resolver: (host) async {
          fixture.lookups++;
          expect(host, selected.host);
          await resolving?.call();
          if (lookupFailure && fixture.lookups == 1) {
            throw const TemporaryLookupFailure();
          }
          return InternetAddress.loopbackIPv4;
        },
      );
    }

    fixture.worker = WorkerDispatcher(
      WorkerBootstrap(7, directory.path, port.sendPort),
      createCheckTransport: create,
      createDiagnosticTransport: create,
      cancelCheckObserver: cancelObserver,
      wiredEvidence: (request) => fixture.evidence?.call(request),
      openStorage: (_) async => fixture.storage,
      finish: () {},
      send: (event) {
        if (event is ReleaseReport) fixture._released.complete(event);
        if (event is RequestReply) {
          fixture._pending.remove(event.id)?.complete(event);
        }
        if (event is! SnapshotEvent) return;
        final s = event.snapshot;
        if (!ready.isCompleted && s.phase == RuntimePhase.ready) {
          ready.complete();
        }
        if (!fixture._settled.isCompleted &&
            s.gate == DeviceGateState.free &&
            (s.operation?.done == true || s.deviceCheck?.settled == true)) {
          fixture._settled.complete();
        }
      },
    );
    fixture.worker.start();
    await ready.future.timeout(tcpWatchdog);
    return fixture;
  }

  Future<void> submit(
    RuntimeRequest request, [
    CoordinationFault? failure,
  ]) async {
    final reply = _pending[++_id] = Completer<RequestReply>();
    worker.receive(RequestEnvelope(7, _id, request));
    final result = await reply.future.timeout(tcpWatchdog);
    if (failure == null) {
      expect(result.error, isNull);
    } else {
      expect(result.error?.host, failure);
    }
  }

  Future<void> refuse(bool record, CoordinationFault fault) => submit(
    record
        ? StartRecordedDiagnostic(_id, other.target, _parameters(_Trial.send))
        : StartDeviceCheck(_id, other.target, const DeviceCheckOptions()),
    fault,
  );

  (int, int, int, int, int, int, int, int) get counts => (
    worker.attempts.children,
    factories,
    lookups,
    other.peers.length,
    storage.records,
    storage.resolves,
    worker.attempts.latest!.link.submissions,
    worker.attempts.latest!.link.datagrams,
  );

  Future<void> settle() async {
    await _settled.future.timeout(tcpWatchdog);
    _settled = Completer<void>();
  }

  Future<void> shutdown() async {
    worker.receive(RequestEnvelope(7, ++_id, const ShutdownRuntime()));
    expect(
      (await _released.future.timeout(tcpWatchdog)).resourcesReleased,
      isTrue,
    );
    await other.close();
  }
}

void _barrierTests() {
  for (final barrier in ['resolver', 'transfer', 'close and observer']) {
    test('Worker holds the lease through $barrier', () async {
      final listener = await OwnedTcpLoopback.bind();
      addTearDown(listener.close);
      final entered = Completer<void>(), resume = Completer<void>();
      final observer = Completer<void>(), allowCancel = Completer<void>();
      late _HeldSocket socket;
      var canceled = 0;
      final fixture = await _WorkerFixture.open(
        listener,
        resolving: barrier == 'resolver'
            ? () async {
                entered.complete();
                await resume.future;
                throw const TemporaryLookupFailure();
              }
            : null,
        connector: (host, port) async {
          final task = await RawSocket.startConnect(host, port);
          return TcpConnectionTask(
            socket: task.socket.then((raw) async {
              socket = _HeldSocket(raw);
              if (barrier == 'transfer') {
                entered.complete();
                await resume.future;
              }
              return socket;
            }),
            cancel: () {
              canceled++;
            },
          );
        },
        cancelObserver: (subscription) async {
          observer.complete();
          await allowCancel.future;
          await subscription.cancel();
        },
      );
      await fixture.submit(
        StartDeviceCheck(4, fixture.target, const DeviceCheckOptions()),
      );
      final link = fixture.worker.attempts.latest!.link;
      Future<void> bothBlocked() async {
        final before = fixture.counts;
        expect(fixture.worker.gate.state, DeviceGateState.occupied);
        for (final record in [false, true]) {
          await fixture.refuse(record, CoordinationFault.deviceBusy);
          expect(fixture.counts, before);
        }
      }

      if (barrier == 'close and observer') {
        final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
        await peer.initialize();
        await socket.closing.future.timeout(tcpWatchdog);
        expect(link.resources[LinkResource.socket], ReleaseState.releasing);
        await bothBlocked();
        socket.allowClose.complete();
        await peer.expectEof([0x16, 1]);
      } else {
        await entered.future.timeout(tcpWatchdog);
        await fixture.submit(const CancelDeviceCheck(7, 4));
        await bothBlocked();
        resume.complete();
        if (barrier == 'transfer') {
          await socket.closing.future.timeout(tcpWatchdog);
          expect(canceled, 1);
          socket.allowClose.complete();
        }
      }
      await observer.future.timeout(tcpWatchdog);
      expect(
        link.resources[LinkResource.checkObserver],
        ReleaseState.releasing,
      );
      await bothBlocked();
      allowCancel.complete();
      await fixture.settle();
      await fixture.shutdown();
      if (barrier != 'resolver') {
        expect((socket.closes, socket.completed), (1, 1));
      }
      expect(fixture.counts, (
        1,
        1,
        1,
        0,
        0,
        0,
        barrier == 'close and observer' ? 2 : 0,
        0,
      ));
    });
  }
}

void _proofTests() {
  for (final mode in ['independent', 'quiescent', 'unsubmitted']) {
    test('Only a fresh explicit request starts the $mode successor', () async {
      final owner = await TcpOwnershipFixture.bind();
      final listener = owner.endpoint;
      CompanionWork? delayed;
      final isolated = mode == 'independent';
      final lookup = mode == 'unsubmitted';
      final fixture = await _WorkerFixture.open(
        listener,
        lookupFailure: lookup,
      );
      final worker = fixture.worker;
      await fixture.submit(
        isolated
            ? StartRecordedDiagnostic(
                4,
                fixture.target,
                _parameters(_Trial.send),
              )
            : StartDeviceCheck(4, fixture.target, const DeviceCheckOptions()),
      );
      if (!lookup) {
        final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
        await _drive(
          peer,
          isolated ? _Trial.send : _Trial.check,
        ).timeout(tcpWatchdog);
        if (isolated) delayed = owner.beginWork(Owner.a, 0x3e);
        await peer.peer.disconnected.timeout(tcpWatchdog);
      }
      await fixture.settle();
      final a = worker.attempts.latest!;
      final destination = isolated ? fixture.other : listener;
      final target = isolated ? fixture.other.target : fixture.target;
      const clock = ProcessCompanionDeadlineClock();
      if (!lookup) {
        final before = fixture.counts;
        await fixture.submit(
          StartDeviceCheck(5, target, const DeviceCheckOptions()),
          CoordinationFault.commandPathUnverified,
        );
        // Both listeners and all synthetic handlers are owned by this test.
        // A's pending send remains on A in the independent case. In the
        // sequential case both Check replies and EOF have been observed.
        final observed = clock.now();
        fixture.evidence = (request) =>
            request.source == fixture.target && request.target == target
            ? WiredProof(
                runtime: 7,
                source: fixture.target,
                target: target,
                revision: a.lease,
                observedAt: observed,
                validUntil: observed + tcpWatchdog,
                isolated: isolated,
              )
            : null;
        expect(fixture.counts, before);
      } else {
        expect(a.link.submissions, 0);
      }
      final ping = mode == 'quiescent';
      await fixture.submit(
        ping
            ? StartRecordedDiagnostic(6, target, _parameters(_Trial.accepted))
            : StartDeviceCheck(6, target, const DeviceCheckOptions()),
      );
      final b = worker.attempts.latest!;
      final peer = AppTcpPeer(await destination.accept().timeout(tcpWatchdog));
      if (delayed != null) {
        await peer.expectQuery();
        final oldReply = owner.generate(delayed, [0]);
        owner.enqueue(oldReply, Owner.a);
        await owner.write(oldReply);
        expect(owner.audit.last.phase, OwnershipPhase.discarded);
        expect(b.terminalCheck, isNull);
        expect(b.link.submissions, 1);
        await peer.reply(fixtureDeviceInfo());
        expect((await peer.peer.nextFrame().timeout(tcpWatchdog)).first, 1);
        await peer.reply(fixtureSelfInfo());
      } else {
        await _drive(
          peer,
          ping ? _Trial.accepted : _Trial.check,
        ).timeout(tcpWatchdog);
      }
      await peer.peer.disconnected.timeout(tcpWatchdog);
      await fixture.settle();
      if (ping) {
        expect(
          (b.operation!.summary! as PingSummary)
              .send!
              .deviceAcceptanceConfirmed,
          isTrue,
        );
      } else {
        expect(b.checkSucceeded, isTrue);
      }
      if (isolated) {
        final sources = <ConnectionTarget?>{};
        final observed = clock.now();
        fixture.evidence = (request) {
          sources.add(request.source);
          // B has quiesced. This does not account for A's pending handler.
          if (request.source != target) return null;
          return WiredProof(
            runtime: 7,
            source: target,
            target: fixture.target,
            revision: b.lease,
            observedAt: observed,
            validUntil: observed + tcpWatchdog,
            isolated: false,
          );
        };
        await fixture.submit(
          StartDeviceCheck(7, fixture.target, const DeviceCheckOptions()),
          CoordinationFault.commandPathUnverified,
        );
        expect(sources, {fixture.target, target});
        expect(a.link.commands.last.disposition, CommandDisposition.unresolved);
      }
      await fixture.shutdown();
      expect(
        (
          worker.attempts.children,
          fixture.factories,
          fixture.lookups,
          fixture.storage.records,
        ),
        (2, 2, 2, lookup ? 0 : 1),
      );
      expect(
        (listener.peers.length, fixture.other.peers.length),
        (ping ? 2 : 1, isolated ? 1 : 0),
      );
      final reader = await CoreStorage.open(dataDirectory: fixture.directory);
      try {
        expect((await reader.history.query()).items.map((r) => r.runId), [
          if (isolated) a.recording!.runId,
          if (ping) b.recording!.runId,
        ]);
      } finally {
        await reader.close();
      }
    });
  }
}
