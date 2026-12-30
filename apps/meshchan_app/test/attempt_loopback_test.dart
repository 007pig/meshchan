import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/diagnostics/outcomes.dart';
import 'package:meshchan_app/runtime/controller.dart';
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
import 'support/connection_ui.dart';
import 'support/manual_deadline_clock.dart';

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

Future<void> _drive(
  AppTcpPeer peer,
  _Trial trial, {
  void Function(bool)? onReply,
}) async {
  Future<void> acknowledge({bool rejected = false}) async {
    await peer.reply(rejected ? [1, 4] : [0]);
    onReply?.call(rejected);
  }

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
        await acknowledge();
        if (acknowledged == 2) return;
      }
    }
  }
  await peer.readPing(content: tcpFixtureContent);
  if (trial == _Trial.rejected) {
    await acknowledge(rejected: true);
    return;
  }
  if (trial != _Trial.send) await acknowledge();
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
  final progress = <int>[];

  @override
  Stream<RawSocketEvent> get events => socket;
  @override
  int available() => socket.available();
  @override
  Uint8List? read(int count) => socket.read(count);
  @override
  int write(Uint8List bytes, int offset) {
    final written = socket.write(bytes, offset);
    progress.add(written);
    return written;
  }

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
  _handoffTests();
  _switchTests();
  test('Check waits for both socket close and observer cancellation', () async {
    final listener = await OwnedTcpLoopback.bind();
    addTearDown(listener.close);
    final target = TcpTarget(host: 'owned.invalid', port: listener.target.port);
    final observer = Completer<void>(), allowCancel = Completer<void>();
    final evidence = LinkEvidence();
    late _HeldSocket socket;
    var lookups = 0, cancellations = 0, canceled = 0;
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
        canceled++;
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
    expect(canceled, 0);
    // Two three-byte headers and payloads of two and sixteen bytes.
    expect(socket.progress.length, greaterThanOrEqualTo(2));
    expect(socket.progress.reduce((a, b) => a + b), 24);
    final writes = socket.progress.length;
    allowCancel.complete();
    await work.timeout(tcpWatchdog);
    await listener.close();
    expect(
      (lookups, evidence.opens, evidence.deliveries, listener.peers.length),
      (1, 1, 1, 1),
    );
    expect((socket.progress.length, canceled), (writes, 1));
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
        final sockets = <_HeldSocket>[];
        final fixture = await _WorkerFixture.open(
          listener,
          lookupFailure: trial == _Trial.lookup,
          connector: (host, port) async {
            final task = await RawSocket.startConnect(host, port);
            return TcpConnectionTask(
              socket: task.socket.then((raw) {
                final socket = _HeldSocket(raw)..allowClose.complete();
                sockets.add(socket);
                return socket;
              }),
              cancel: task.cancel,
            );
          },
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

        final peerRejections = <bool>[];
        if (trial != _Trial.lookup) {
          final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
          await _drive(
            peer,
            trial,
            onReply: peerRejections.add,
          ).timeout(tcpWatchdog);
          if (trial == _Trial.send) {
            send = owner.beginWork(Owner.a, 0x3e);
            if (timing.startsWith('queued')) queued = generate();
          }
          await peer.peer.disconnected.timeout(tcpWatchdog);
        }
        await fixture.settle();
        final calls = [for (final socket in sockets) ...socket.progress];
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
        expect(sockets, hasLength(connected));
        for (final socket in sockets) {
          expect((socket.closes, socket.completed), (1, 1));
          expect(socket.progress, calls);
        }
        // A short write can require multiple calls. Compare byte progress
        // with independently decoded payloads and their framing overhead.
        final bytes = calls.fold<int>(0, (total, n) => total + n);
        expect(calls.length, greaterThanOrEqualTo(wire.length));
        expect(
          bytes,
          listener.peers
              .expand((p) => p.receivedFrames)
              .fold<int>(0, (total, frame) => total + 3 + frame.length),
        );
        if (Platform.environment['MESHCHAN_TEST_COUNTS'] == '1') {
          stdout.writeln(
            'TCP ${trial.name} $timing B=$successor calls=${calls.length} bytes=$bytes',
          );
        }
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
          // Only the fixture knows this peer has no competing writers.
          // Successful exchanges cannot grant the App future ownership.
          final sent = link.commands.where((c) => c.opcode == 0x3e);
          expect(sent.any((c) => c.attributable), isFalse);
          expect(
            sent
                .where((c) => c.responseObserved || c.rejectionObserved)
                .map((c) => c.rejectionObserved),
            peerRejections,
          );
          final confirmed = sent
              .where((c) => c.responseObserved && c.succeeded == true)
              .length;
          expect(confirmed, switch (trial) {
            _Trial.send || _Trial.rejected => 0,
            _ => sends,
          });
          final intermediate = facts.saves
              .where(
                (s) => s.phase == RecordingPhase.cleanup && !s.finalCleanup,
              )
              .length;
          if (Platform.environment['MESHCHAN_TEST_COUNTS'] == '1') {
            stdout.writeln(
              'RUN ${trial.name} $timing B=$successor q=$q ok=$confirmed '
              'intermediate=$intermediate final=1',
            );
          }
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

// The fixture drains its real owners through a private channel. The app
// receives no start acknowledgment, device snapshots or release receipt.
void Function(WorkerBootstrap) _unobservedPing(SendPort audit) => (boot) {
  final port = ReceivePort();
  late WorkerDispatcher dispatcher;
  var dropped = false, closing = false;
  dispatcher = WorkerDispatcher(
    boot,
    finish: port.close,
    send: (event) {
      if (!dropped) {
        boot.events.send(event);
      } else if (event is SnapshotEvent &&
          event.snapshot.operation?.done == true &&
          event.snapshot.gate == DeviceGateState.free &&
          !closing) {
        closing = true;
        port.sendPort.send(
          RequestEnvelope(boot.generation, 2, const ShutdownRuntime()),
        );
      } else if (event is ReleaseReport) {
        final attempts = dispatcher.attempts;
        final first = attempts.latest!;
        audit.send((
          event.resourcesReleased,
          attempts.children,
          first.envelope,
          first.link.submissions,
          first.link.datagrams,
        ));
        port.sendPort.send(ReleaseAcknowledged(boot.generation));
      }
    },
  );
  port.listen((message) {
    if (message is RequestEnvelope &&
        message.request is StartRecordedDiagnostic) {
      dropped = true;
    }
    dispatcher.receive(message);
  });
  boot.events.send(WorkerHello(boot.generation, port.sendPort));
  dispatcher.start();
};

void _handoffTests() {
  test('BLE exposure starts at Commit and survives unrelated history', () {
    final initial = CommandHandoff(7);
    final target = BleTarget(selectionId: 'transient-selection');
    final start = StartDeviceCheck(4, target, const DeviceCheckOptions());
    const cutoff = Duration(seconds: 5);
    expect(
      initial
          .beforeDispatch(RequestEnvelope(7, 1, PrepareBleStart(start, cutoff)))
          .restricted,
      isFalse,
    );
    const prepared = BleStartPrepared(
      BleBridgeScope(
        runtime: 7,
        lease: 1,
        start: 4,
        kind: BleBridgeStartKind.check,
        preflight: 1,
      ),
      cutoff,
    );
    final committed = initial.beforeDispatch(
      const RequestEnvelope(7, 2, CommitBleStart(prepared)),
    );
    expect(
      (initial.restricted, committed.bleCommit, committed.wired),
      (false, true, false),
    );
    final wired = StartDeviceCheck(
      4,
      UsbSerialTarget(portPath: 'fixture-only'),
      const DeviceCheckOptions(),
    );
    var summary = committed;
    for (var i = 0; i <= DeviceAttempts.historyAttemptLimit; i++) {
      summary = summary.beforeDispatch(RequestEnvelope(7, i + 3, wired));
    }
    final later = CommandHandoff(8, inherited: summary);
    expect((later.wired, later.bleCommit), (true, true));
    expect(later.beforeDispatch(RequestEnvelope(7, 1, wired)), same(later));
  });

  for (final ok in [true, false]) {
    test(
      'Lost Ping preserves the hold before a late ${ok ? "OK" : "ERR"}',
      () async {
        final owner = await TcpOwnershipFixture.bind();
        final directory = Directory.systemTemp.createTempSync('lost-ping-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final audit = ReceivePort();
        addTearDown(audit.close);
        final runtime = RuntimeController(
          resolveDirectory: () async => directory.path,
          entry: _unobservedPing(audit.sendPort),
        );
        await runtime.start();
        final clean = runtime.commandHandoff;
        final request = StartRecordedDiagnostic(
          4,
          owner.endpoint.target,
          _parameters(_Trial.send),
        );
        final failed = expectLater(
          runtime.request(request),
          throwsA(
            isA<RuntimeFault>().having(
              (e) => e.host,
              'unknown dispatch result',
              CoordinationFault.requestUnknown,
            ),
          ),
        );
        expect((clean.restricted, runtime.commandHandoff.wired), (false, true));
        final peer = AppTcpPeer(
          await owner.endpoint.accept().timeout(tcpWatchdog),
        );
        await peer.initialize();
        final ping = await peer.readPing(content: tcpFixtureContent);
        final old = owner.beginWork(Owner.a, 0x3e);
        expect(await audit.first.timeout(tcpWatchdog), (true, 1, 1, 4, 1));
        await failed.timeout(tcpWatchdog);
        expect(runtime.snapshot.workerExited, isTrue);
        expect(runtime.snapshot.operation, isNull);
        expect((await runtime.shutdown()).canExit, isFalse);
        final lost = runtime.retirement;
        expect(lost.canReplace || lost.writersSettled, isFalse);
        expect(
          lost.pendingWrites.map((write) => write.kind),
          unorderedEquals([
            WriteKind.registration,
            WriteKind.logicalSave,
            WriteKind.cleanupSave,
          ]),
        );
        for (final write in lost.pendingWrites) {
          expect(
            (write.request, write.operation, write.objectId),
            (1, 4, null),
          );
        }

        // A separate isolated dispatcher exercises the admission API with
        // an empty ledger. It cannot access the lost Worker's directory.
        final fixture = await _WorkerFixture.open(
          owner.endpoint,
          inherited: lost.commands,
        );
        final dispatcher = fixture.worker;
        expect(dispatcher.bootstrap.generation, isNot(runtime.generation));
        expect(
          dispatcher.snapshot.restrictions,
          contains(DeviceRestriction.ownership),
        );
        await fixture.submit(request, CoordinationFault.commandPathUnverified);
        await owner.respond(old, ok ? [0] : [1, 4], destination: Owner.b);
        expect(owner.audit.last.phase, OwnershipPhase.discarded);
        await fixture.submit(
          StartDeviceCheck(4, fixture.other.target, const DeviceCheckOptions()),
          CoordinationFault.commandPathUnverified,
        );
        if (ok) {
          final pong = MeshchanDiagnosticMessage(
            kind: DiagnosticKind.pong,
            runNonce: ping.runNonce,
            requestId: ping.requestId,
            senderTestId: ping.targetTestId,
            targetTestId: ping.senderTestId,
            content: ping.content,
          );
          await owner.respond(
            owner.beginWork(Owner.a, 0x0a),
            DiagnosticFixtureTransport().channel(encodeDiagnosticPayload(pong)),
            destination: Owner.otherInterface,
          );
          expect(owner.audit.last.phase, OwnershipPhase.discarded);
        }
        await fixture.submit(const ReadSettings());
        expect(
          (
            dispatcher.attempts.children,
            fixture.lookups,
            fixture.factories,
            fixture.storage.records,
          ),
          (0, 0, 0, 0),
        );
        expect(owner.endpoint.peers, hasLength(1));
        expect(fixture.other.peers, isEmpty);
        await fixture.shutdown();
        final reader = await CoreStorage.open(dataDirectory: directory);
        try {
          expect((await reader.history.query()).items, hasLength(1));
        } finally {
          await reader.close();
        }
      },
    );
  }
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
    CommandHandoff? inherited,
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

    if (inherited != null) fixture._id = 0;
    fixture.worker = WorkerDispatcher(
      WorkerBootstrap(
        inherited == null ? 7 : inherited.generation + 1,
        directory.path,
        port.sendPort,
        inheritedCommands: inherited,
      ),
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
    worker.receive(RequestEnvelope(worker.bootstrap.generation, _id, request));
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
    worker.receive(
      RequestEnvelope(
        worker.bootstrap.generation,
        ++_id,
        const ShutdownRuntime(),
      ),
    );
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
        expect((socket.closes, socket.completed), (1, 0));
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
      if (barrier != 'resolver') {
        expect((socket.closes, socket.completed), (1, 1));
      }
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

enum _Switch { independent, blocked, quit, lookup, query, undo, expired }

void Function(WorkerBootstrap) _switchWorker(
  SendPort events,
  _Switch trial,
  int portC,
) => (boot) {
  final commands = ReceivePort();
  late ControlledStorage store;
  late WorkerDispatcher worker;
  final clock = ManualDeadlineClock();
  final resolving = Completer<void>(), observer = Completer<void>();
  final sockets = <_HeldSocket>[];
  final attempts = <DeviceAttempt>[];
  var dns = 0, dials = 0, cancels = 0, confirms = 0, discoveries = 0;
  var aborting = false;
  CompanionTransport create(ConnectionTarget target) {
    attempts.add(worker.attempts.latest!);
    return TcpTransport(
      target as TcpTarget,
      resolver: (_) async {
        dns++;
        if (trial == _Switch.lookup) {
          events.send('resolving');
          await resolving.future;
        }
        return InternetAddress.loopbackIPv4;
      },
      connector: (host, port) async {
        dials++;
        final task = await RawSocket.startConnect(host, port);
        return TcpConnectionTask(
          socket: task.socket.then((raw) {
            final socket = _HeldSocket(raw);
            sockets.add(socket);
            if (sockets.length == 1 && !aborting) {
              socket.closing.future.then((_) => events.send('closing'));
            } else {
              socket.allowClose.complete();
            }
            return socket;
          }),
          cancel: task.cancel,
        );
      },
    );
  }

  worker = WorkerDispatcher(
    boot,
    send: boot.events.send,
    finish: commands.close,
    openStorage: (dir) async =>
        store = ControlledStorage(await CoreStorage.open(dataDirectory: dir)),
    createCheckTransport: create,
    createDiagnosticTransport: create,
    bleClock: clock,
    cancelCheckObserver: (subscription) async {
      if (attempts.length == 1) {
        events.send('observer');
        await observer.future;
      }
      await subscription.cancel();
    },
    // Both handlers are owned by this test. Each serves only its own socket
    // on a separate listener and shares no commands, queue or replies.
    wiredEvidence: trial != _Switch.independent
        ? null
        : (request) {
            final first = attempts.first;
            if (request.source != first.request.target ||
                request.revision != first.lease ||
                (request.target as TcpTarget).port != portC) {
              return null;
            }
            return WiredProof(
              runtime: boot.generation,
              source: first.request.target,
              target: request.target,
              revision: first.lease,
              observedAt: request.now,
              validUntil: request.now + tcpWatchdog,
              isolated: true,
            );
          },
  );
  commands.listen((message) {
    switch (message) {
      case 'resolve':
        resolving.complete();
      case 'close':
        sockets.first.allowClose.complete();
      case 'observe':
        observer.complete();
      case 'advance':
        clock.current += const Duration(minutes: 1);
        clock.fireDue();
      case 'late release':
        final old = attempts.first.lease;
        worker.gate.settle(old, released: true, lateEvidence: true);
        worker.gate.settle(old, released: false);
        events.send((worker.gate.generation, worker.gate.state));
      case 'abort':
        aborting = true;
        if (!resolving.isCompleted) resolving.complete();
        for (final socket in sockets) {
          if (!socket.allowClose.isCompleted) socket.allowClose.complete();
        }
        if (!observer.isCompleted) observer.complete();
      case 'counts':
        events.send({
          'requests': worker.attempts.requests,
          'children': worker.attempts.children,
          'factories': attempts.length,
          'dns': dns,
          'dials': dials,
          'registrations': store.records,
          'cancels': cancels,
          'confirms': confirms,
          'discoveries': discoveries,
          'closes': [
            for (final socket in sockets) (socket.closes, socket.completed),
          ],
          'links': [
            for (final attempt in attempts)
              (
                attempt.key.id,
                attempt.lease,
                attempt.request.source?.id,
                attempt.link.opens,
                attempt.link.deliveries,
                attempt.link.submissions,
                attempt.link.datagrams,
                attempt.link.resources[LinkResource.lease],
              ),
          ],
        });
      default:
        if (message is RequestEnvelope) {
          if (message.request is CancelDeviceCheck) cancels++;
          if (message.request is ConfirmConnection) confirms++;
          if (message.request is RefreshDevicePorts ||
              message.request is ReserveBleScan) {
            discoveries++;
          }
        }
        worker.receive(message);
    }
  });
  events.send(commands.sendPort);
  boot.events.send(WorkerHello(boot.generation, commands.sendPort));
  worker.start();
};

void _switchTests() {
  for (final trial in _Switch.values) {
    testWidgets('E05 saved Check switch ${trial.name}', (tester) async {
      final dir = Directory.systemTemp.createTempSync('meshchan-switch-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final peers = <OwnedTcpLoopback>[];
      final ids = <LocalId>[];
      final events = <Object>[];
      late ConnectionUi ui;
      late SendPort control;
      await tester.runAsync(() async {
        final seed = await CoreStorage.open(dataDirectory: dir);
        try {
          for (final name in ['A', 'B', 'C']) {
            final peer = await OwnedTcpLoopback.bind();
            peers.add(peer);
            addTearDown(peer.close);
            ids.add(
              (await seed.connections.save(
                TcpConnectionContent(
                  name: name,
                  host: 'owned.invalid',
                  port: peer.target.port,
                ),
              )).id,
            );
          }
        } finally {
          await seed.close();
        }
        final port = ReceivePort();
        port.listen((dynamic e) => events.add(e as Object));
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: _switchWorker(port.sendPort, trial, peers.last.target.port),
        );
        await runtime.start();
        control = events.removeAt(0) as SendPort;
        addTearDown(() async {
          control.send('abort');
          await runtime.shutdown();
          port.close();
        });
        ui = ConnectionUi(tester, runtime);
      });
      Future<Object> next() async {
        await ui.until(() => events.isNotEmpty);
        return events.removeAt(0);
      }

      await ui.mount();
      await ui.tap('open', ids.first);
      await ui.until(() => ui.session.phase == ConnectionPhase.pending);
      final confirm = find.byKey(const ValueKey('confirm-tcp'));
      await ui.click(confirm);
      await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
      final runtime = ui.runtime;
      final device = ui.quit.device;
      final lookup = trial == _Switch.lookup;
      final query = trial == _Switch.query;
      final success = !lookup && !query;
      final a = ids.first, b = ids[1], c = ids.last;
      final original = ui.session.target!;
      final opcodes = [if (!lookup) 0x16, if (success) 1];
      Future<void> verifyStore(LocalId pointer) async {
        await tester.runAsync(() async {
          final reader = await CoreStorage.open(dataDirectory: dir);
          try {
            expect((await reader.connections.restore())?.id, pointer);
            expect((await reader.history.query()).items, isEmpty);
          } finally {
            await reader.close();
          }
        });
      }

      Future<void> sample({
        required int cancels,
        bool socketDone = false,
        bool released = false,
        bool confirmed = false,
        bool checked = false,
        int refused = 0,
      }) async {
        final n = checked ? 2 : 1;
        final connected = lookup ? 0 : n;
        // The marker is ordered after all previous UI requests on this port.
        control.send('counts');
        expect(await next(), {
          'requests': n + refused,
          'children': n,
          'factories': n,
          'dns': n,
          'dials': connected,
          'registrations': 0,
          'cancels': cancels,
          'confirms': confirmed ? 2 : 1,
          'discoveries': 0,
          'closes': [if (!lookup) (1, socketDone ? 1 : 0), if (checked) (1, 1)],
          'links': [
            (
              1,
              1,
              a,
              1,
              lookup ? 0 : 1,
              opcodes.length,
              0,
              released ? ReleaseState.released : ReleaseState.acquired,
            ),
            if (checked) (2, 2, c, 1, 1, 2, 0, ReleaseState.released),
          ],
        });
        expect(runtime.deviceIntentCount, n);
        expect(peers.map((peer) => peer.peers.length), [
          lookup ? 0 : 1,
          0,
          checked ? 1 : 0,
        ]);
        expect(
          (await tester.runAsync(ui.session.lastUsed))!.id,
          confirmed ? c : a,
        );
      }

      final stop = find.text('Stop and switch…');
      final change = find.text('Change destination');
      Future<void> preview(LocalId id, {bool first = false}) async {
        await ui.click(first ? stop : change);
        final destination = find.byKey(ValueKey('switch-${id.value}'));
        await ui.until(() => destination.evaluate().isNotEmpty);
        // Advance only the fake dialog animation. Socket and observer gates
        // remain under explicit command-port control.
        await tester.pump(const Duration(milliseconds: 350));
        await ui.click(destination);
      }

      Future<void> choose(LocalId id, {bool first = false}) async {
        await preview(id, first: first);
        await ui.click(
          find.text(first ? 'Stop and switch' : 'Update destination'),
        );
        await tester.pump(const Duration(milliseconds: 350));
        await ui.until(() => change.evaluate().isNotEmpty);
        expect(
          find.textContaining(id == b ? 'Next: B' : 'Next: C'),
          findsOneWidget,
        );
        expect(ui.session.candidate?.id, a);
        expect(
          device.canCheck || device.canDiscover || ui.quit.diagnostics.canStart,
          isFalse,
        );
      }

      await ui.click(find.text('Check device'));
      late AppTcpPeer peerA;
      if (lookup) {
        expect(await next(), 'resolving');
      } else {
        await tester.runAsync(() async {
          peerA = AppTcpPeer(await peers.first.accept().timeout(tcpWatchdog));
          if (query) {
            await peerA.expectQuery();
          } else {
            await peerA.initialize();
          }
        });
        if (success) expect(await next(), 'closing');
      }
      await ui.until(
        () =>
            runtime.snapshot.deviceCheck != null &&
            (!success || runtime.snapshot.deviceCheck!.info != null),
      );
      final cancelA = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel check'))
          .onPressed!;
      final before = runtime.snapshot.deviceCheck!;
      final observed = before.resultObservedAt;
      if (success) {
        expect(observed, isNotNull);
        expect(before.info!.target, original);
        await sample(cancels: 0);
      }
      expect(stop, findsOneWidget);
      VoidCallback? stale;
      if (trial == _Switch.expired || trial == _Switch.independent) {
        await preview(b, first: true);
        stale = tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Stop and switch'),
            )
            .onPressed!;
        if (trial == _Switch.expired) {
          control.send('close');
          expect(await next(), 'observer');
          await tester.runAsync(() => peerA.expectEof(opcodes));
          control.send('observe');
          await ui.until(() => runtime.snapshot.deviceCheck!.gateReleased);
          await ui.until(() => find.text('Stop and switch').evaluate().isEmpty);
          stale();
          await tester.pump();
        }
        if (trial == _Switch.independent) {
          expect(await ui.commands.invoke('cancelDialog'), isTrue);
          await tester.pump();
        } else {
          await ui.click(find.text('Dismiss'));
        }
        await tester.pump(const Duration(milliseconds: 350));
        expect(ui.session.source?.id, a);
        if (trial == _Switch.expired) {
          await sample(cancels: 0, socketDone: true, released: true);
          expect(runtime.snapshot.deviceCheck!.resultObservedAt, observed);
          await ui.close();
          await verifyStore(a);
          return;
        }
        await sample(cancels: 0);
      }
      await choose(b, first: true);
      if (query) expect(await next(), 'closing');
      await ui.until(() => runtime.snapshot.deviceCheck!.cancelApplied);
      await sample(cancels: 1);
      if (trial == _Switch.independent) {
        await ui.click(find.text('Diagnostics').first);
        await ui.until(
          () => find.text('Start and record').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Next: B'), findsOneWidget);
      }
      await choose(c);
      if (trial == _Switch.independent) {
        await ui.click(find.text('Device').first);
        await ui.until(() => find.text('Check device').evaluate().isNotEmpty);
        expect(find.textContaining('Next: C'), findsOneWidget);
      }
      await sample(cancels: 1);
      final undo = trial == _Switch.undo;
      if (undo) await ui.click(find.text('Cancel switch'));
      control.send(lookup ? 'resolve' : 'close');
      expect(await next(), 'observer');
      if (!lookup) await tester.runAsync(() => peerA.expectEof(opcodes));
      expect(runtime.snapshot.deviceCheck!.gateReleased, isFalse);
      expect(ui.session.candidate?.id, isNot(c));
      expect(
        device.canCheck || device.canDiscover || ui.quit.diagnostics.canStart,
        isFalse,
      );
      await sample(cancels: 1, socketDone: true);
      if (!undo) {
        await choose(b);
        await choose(c);
      }
      control.send('observe');
      await ui.until(
        () =>
            runtime.snapshot.deviceCheck!.gateReleased &&
            (undo || ui.session.candidate?.id == c),
      );
      await ui.click(find.text('Diagnostics').first);
      await ui.until(() => find.text('Start and record').evaluate().isNotEmpty);
      control.send('advance');
      await ui.click(find.text('Device').first);
      await ui.until(
        () =>
            runtime.pendingCount == 0 &&
            find.text('Check device').evaluate().isNotEmpty,
      );
      final after = runtime.snapshot.deviceCheck!;
      expect(after.released, isTrue);
      expect((after.id, after.target), (before.id, original));
      if (success) {
        expect(after.resultObservedAt, observed);
        expect(after.info!.observedAt, before.info!.observedAt);
        expect(after.info!.target, original);
      } else {
        expect(after.info, isNull);
      }
      await sample(cancels: 1, socketDone: true, released: true);
      if (undo) {
        expect(ui.session.candidate?.id, isNot(anyOf(b, c)));
      } else {
        expect(ui.session.phase, ConnectionPhase.pending);
        expect(ui.session.candidate!.id, c);
        expect(ui.session.source, isNull);
        expect(device.selectedTarget, isNull);
        expect(device.canCheckAgain, isFalse);
      }
      final apply = !undo && trial != _Switch.quit;
      if (apply) {
        await ui.click(confirm);
        await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
        await sample(
          cancels: 1,
          socketDone: true,
          released: true,
          confirmed: true,
        );
        if (trial == _Switch.independent) {
          await ui.until(() => device.canCheck);
          await ui.click(find.text('Check device'));
          await tester.runAsync(() async {
            final peer = AppTcpPeer(
              await peers.last.accept().timeout(tcpWatchdog),
            );
            await peer.expectQuery();
            stale!();
            cancelA();
            control.send('late release');
            await expectLater(
              runtime.cancelDeviceCheck((
                generation: runtime.generation,
                id: before.id,
              )),
              throwsA(
                isA<RuntimeFault>().having(
                  (e) => e.host,
                  'host',
                  CoordinationFault.staleRequest,
                ),
              ),
            );
            final current = runtime.snapshot.deviceCheck!;
            expect(current.id, isNot(before.id));
            expect(current.cancelApplied || current.settled, isFalse);
            expect(current.resultObservedAt, isNull);
            await peer.reply(fixtureDeviceInfo());
            expect((await peer.peer.nextFrame().timeout(tcpWatchdog)).first, 1);
            await peer.reply(fixtureSelfInfo());
            await peer.expectEof([0x16, 1]);
          });
          expect(await next(), (2, DeviceGateState.occupied));
          await ui.until(() => runtime.snapshot.deviceCheck!.gateReleased);
          expect(runtime.snapshot.deviceCheck!.info!.target, ui.session.target);
          await sample(
            cancels: 2,
            socketDone: true,
            released: true,
            confirmed: true,
            checked: true,
          );
        } else if (!lookup) {
          expect(device.restrictions, contains(DeviceRestriction.ownership));
          expect(device.canCheck || ui.quit.diagnostics.canStart, isFalse);
          final target = ui.session.target!;
          final source = ui.session.source!;
          await tester.runAsync(() async {
            for (final request in [
              StartDeviceCheck(
                80,
                target,
                const DeviceCheckOptions(),
                source: source,
              ),
              StartRecordedDiagnostic(
                81,
                target,
                _parameters(_Trial.send),
                source: source,
              ),
            ]) {
              await expectLater(
                runtime.request(request),
                throwsA(
                  isA<RuntimeFault>().having(
                    (e) => e.host,
                    'host',
                    CoordinationFault.commandPathUnverified,
                  ),
                ),
              );
            }
          });
          await sample(
            cancels: 1,
            socketDone: true,
            released: true,
            confirmed: true,
            refused: 2,
          );
        }
      }
      await ui.close();
      if (trial == _Switch.quit) {
        late RuntimeController fresh;
        await tester.runAsync(() async {
          fresh = RuntimeController(resolveDirectory: () async => dir.path);
          addTearDown(fresh.shutdown);
          await fresh.start();
        });
        final reopened = ConnectionUi(tester, fresh);
        await reopened.mount();
        expect(fresh.connections.candidate?.id, a);
        expect(fresh.connections.phase, ConnectionPhase.pending);
        expect(fresh.deviceIntentCount, 0);
        expect(change, findsNothing);
        await reopened.close();
      }
      await verifyStore(apply ? c : a);
    });
  }
}
