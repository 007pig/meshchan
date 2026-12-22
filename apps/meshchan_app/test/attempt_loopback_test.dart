import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/device_check.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../tool/device_fixture.dart';
import '../tool/diagnostic_fixture.dart';
import '../tool/tcp_fixture.dart';

enum _Trial { check, lookup, query, start, read, send, accepted, quiet, twice }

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

  for (final trial in _Trial.values) {
    test(
      'Worker correlates ${trial.name} with peer EOF and reopened History',
      () async {
        final directory = Directory.systemTemp.createTempSync('attempt-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final listener = await OwnedTcpLoopback.bind();
        addTearDown(listener.close);
        final port = ReceivePort();
        addTearDown(port.close);
        final ready = Completer<void>(), settled = Completer<void>();
        final released = Completer<ReleaseReport>();
        var factories = 0, lookups = 0;
        final target = TcpTarget(
          host: 'owned.invalid',
          port: listener.target.port,
        );
        CompanionTransport create(ConnectionTarget selected) {
          expect(selected, target);
          factories++;
          return TcpTransport(
            target,
            resolver: (host) async {
              expect(host, target.host);
              lookups++;
              if (trial == _Trial.lookup) throw const TemporaryLookupFailure();
              return InternetAddress.loopbackIPv4;
            },
          );
        }

        final worker = WorkerDispatcher(
          WorkerBootstrap(7, directory.path, port.sendPort),
          createCheckTransport: create,
          createDiagnosticTransport: create,
          finish: () {},
          send: (event) {
            if (event is ReleaseReport) released.complete(event);
            if (event is RequestReply) expect(event.error, isNull);
            if (event is! SnapshotEvent) return;
            final s = event.snapshot;
            if (!ready.isCompleted && s.phase == RuntimePhase.ready) {
              ready.complete();
            }
            if (!settled.isCompleted &&
                s.gate == DeviceGateState.free &&
                (s.operation?.done == true || s.deviceCheck?.settled == true)) {
              settled.complete();
            }
          },
        );
        worker.start();
        await ready.future.timeout(tcpWatchdog);
        final recorded = trial.index >= _Trial.read.index;
        final request = recorded
            ? StartRecordedDiagnostic(4, target, _parameters(trial))
            : StartDeviceCheck(
                4,
                target,
                const DeviceCheckOptions(requestSeconds: 1),
              );
        worker.receive(RequestEnvelope(7, 91, request));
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
        if (trial != _Trial.lookup) {
          final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
          await _drive(peer, trial).timeout(tcpWatchdog);
          await peer.peer.disconnected.timeout(tcpWatchdog);
        }
        await settled.future.timeout(tcpWatchdog);
        worker.receive(const RequestEnvelope(7, 92, ShutdownRuntime()));
        expect(
          (await released.future.timeout(tcpWatchdog)).resourcesReleased,
          isTrue,
        );
        await listener.close();
        final connected = trial == _Trial.lookup ? 0 : 1;
        expect((factories, lookups, worker.attempts.requests), (1, 1, 1));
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
              trial != _Trial.send,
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
        final reader = await CoreStorage.open(dataDirectory: directory);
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
}
