import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';
import 'package:test/test.dart';

import 'support/controlled_tcp.dart';
import 'support/session_test_support.dart';

void main() {
  for (final progress in [0, 2]) {
    test(
      'stop after dispatch with $progress bytes withdraws only the queued send',
      () {
        fakeAsync((clock) {
          final harness = _Session(clock)..ready();
          final socket = harness.tcp.socket..writeSizes.add(progress);
          final before = socket.accepted.length;
          final active = Outcome(sendData(harness.session));
          final queued = Outcome(sendData(harness.session));
          clock.flushMicrotasks();
          expect(socket.accepted.length - before, progress);
          expect(socket.writeArmed, isTrue);
          final facts = harness.session.evidence!;
          final first = facts.commands[2], second = facts.commands[3];
          expect((first.writeCalls, first.bytes), (1, progress));
          expect(second.disposition, CommandDisposition.queued);
          expect(facts.datagrams, 1);
          expect(harness.commands, [0x16, 1, 0x3e]);
          harness.stop();
          expect(
            (active.error! as MeshCoreSessionCommandFailure).dispatched,
            isTrue,
          );
          expect(
            (queued.error! as MeshCoreSessionCommandFailure).dispatched,
            isFalse,
          );
          expect(first.disposition, CommandDisposition.unresolved);
          expect(second.disposition, CommandDisposition.unsubmitted);
          expect(second.dispatched, isFalse);
          // A late readiness event and a stale reply cannot finish the
          // partial write or turn the queued send into a submission.
          socket.event(RawSocketEvent.write);
          harness.frame([0]);
          clock.elapse(const Duration(minutes: 1));
          expect((socket.closeCalls, socket.cancelCalls), (1, 1));
          expect(socket.accepted.length - before, progress);
          expect((first.writeCalls, first.bytes), (1, progress));
          expect(first.responseObserved, isFalse);
          expect(first.disposition, CommandDisposition.unresolved);
          expect(second.disposition, CommandDisposition.unsubmitted);
          expect(facts.submissions, 3);
          expect(facts.datagrams, 1);
          expect(harness.commands, [0x16, 1, 0x3e]);
        });
      },
    );
  }

  test('initialization waits for local write and first matching reply in either order', () {
    fakeAsync((clock) {
      final harness = _Session(clock);
      final session = harness.session;
      expect(session.startupDelay, Duration.zero);
      expect(session.requestTimeout, const Duration(seconds: 5));
      expect(session.initializationTimeout, const Duration(seconds: 15));
      harness.tcp.socket.writeSizes.add(2);
      final connecting = harness.connect();
      expect(harness.commands, [0x16]);
      expect(harness.tcp.socket.writes.first, [0x3c, 2, 0, 0x16, 3]);
      harness.frame(deviceInfo(model: 'first'));
      harness.frame(deviceInfo(model: 'duplicate'));
      clock.flushMicrotasks();
      expect(harness.commands, [0x16]);
      expect(connecting.done, isFalse);

      harness.tcp.socket.writable();
      clock.flushMicrotasks();
      expect(harness.commands, [0x16, 0x16, 1]);
      expect(harness.tcp.socket.writeOffsets, [0, 2, 0]);
      final query = session.evidence!.commands.first;
      expect((query.writeCalls, query.bytes), (2, 5));
      expect(query.responseOrder, lessThan(query.writeOrder!));
      expect(query.succeeded, isTrue);
      expect(session.evidence!.submissions, 2);
      expect(
        harness.tcp.socket.writes.last,
        encodeSerialFrame(encodeAppStart()),
      );
      expect(connecting.done, isFalse);
      harness.frame(selfInfo());
      clock.flushMicrotasks();
      expect(connecting.error, isNull);
      expect(connecting.value!.deviceInfo.hardwareModel, 'first');
      expect(session.state, MeshCoreSessionState.ready);
      harness.stop();
    });
  });

  test('two valid responses reach Session before the bad outer frame aborts a partial write', () async {
    late FakeAsync clock;
    late Outcome<void> close;
    fakeAsync((current) {
      clock = current;
      final harness = _Session(clock)..ready();
      final session = harness.session;
      final observed = <String>[];
      final observation = session.events.listen((event) {
        if (event is MeshCoreSessionUnassociatedResponse) {
          observed.add('frame ${event.opcode}');
        }
        if (event is MeshCoreSessionFailed) observed.add('failed');
      });
      addTearDown(observation.cancel);
      final socket = harness.tcp.socket;
      socket.writeSizes.add(2);
      final command = Outcome(sendData(session));
      clock.flushMicrotasks();
      expect(command.done, isFalse);
      socket.input([
        ...peerFrame([0x83]), // The first frame is observed as a push.
        ...peerFrame([0]), // The second frame matches the pending send.
        0x3e, 0, 0,
        ...peerFrame([0x7f]),
      ]);
      expect(socket.closeCalls, 1);
      expect(session.state, MeshCoreSessionState.ready);
      clock.flushMicrotasks();
      final error = command.error! as MeshCoreSessionCommandFailure;
      expect(error.dispatched, isTrue);
      expect(error.localWriteCompleted, isFalse);
      expect(error.matchingResponseObserved, isTrue);
      final fact = session.evidence!.commands.last;
      expect(fact.responseObserved, isTrue);
      expect(fact.succeeded, isFalse);
      expect(fact.disposition, CommandDisposition.response);
      expect(observed, ['frame 131', 'failed']);
      expect(error.sessionFailure, same(session.lastFailure));
      expect(error.sessionFailure.kind, MeshCoreSessionFailureKind.transport);
      expect(error.sessionFailure.stage, MeshCoreSessionState.ready);
      expect(
        error.sessionFailure.cause,
        _transport(TcpTransportFailureKind.framing),
      );
      expect(harness.commands, [0x16, 1, 0x3e]);
      expect(socket.writeOffsets, [0, 0, 0]);
      expect(socket.cancelCalls, 1);
      close = harness.stop();
    });
    await _eventTurn(clock);
    expect(close.done, isTrue);
    expect(close.error, isNull);
  });

  test('clean EOF is disconnected while a zero write awaits readiness', () {
    fakeAsync((clock) {
      final harness = _Session(clock)..ready();
      final socket = harness.tcp.socket..writeSizes.add(0);
      final command = Outcome(sendData(harness.session));
      clock.flushMicrotasks();
      expect(command.done, isFalse);
      socket.queue(
        Uint8List.fromList([
          ...peerFrame([0x83]),
          ...peerFrame([0x7e]),
        ]),
      );
      socket.event(RawSocketEvent.readClosed);
      clock.flushMicrotasks();
      final error = command.error! as MeshCoreSessionCommandFailure;
      expect(
        error.sessionFailure.kind,
        MeshCoreSessionFailureKind.disconnected,
      );
      expect(error.sessionFailure.stage, MeshCoreSessionState.ready);
      expect(error.matchingResponseObserved, isFalse);
      expect(error.localWriteCompleted, isFalse);
      expect(harness.commands, [0x16, 1, 0x3e]);
      expect(socket.closeCalls, 1);
      harness.stop();
    });
  });

  for (final fault in [
    'throw',
    'SDK stream error',
    'generic socket error',
    'local stop',
  ]) {
    test('$fault first preserves the effective Session cause', () {
      fakeAsync((clock) {
        final harness = _Session(clock)..ready();
        final socket = harness.tcp.socket;
        final command = Outcome(sendData(harness.session));
        if (fault == 'throw') {
          socket.writeFault = StateError('private write context');
        } else {
          socket.writeSizes.add(0);
        }
        clock.flushMicrotasks();
        switch (fault) {
          case 'throw':
            break;
          case 'SDK stream error':
            socket.fault(const SocketException('Write failed', port: 54321));
          case 'generic socket error':
            socket.fault(
              const SocketException(
                'Write failed is not this event',
                port: 54321,
              ),
            );
          case 'local stop':
            harness.stop();
        }
        socket.event(RawSocketEvent.readClosed);
        clock.flushMicrotasks();
        final error = command.error! as MeshCoreSessionCommandFailure;
        if (fault == 'local stop') {
          expect(
            error.sessionFailure.kind,
            MeshCoreSessionFailureKind.canceled,
          );
          expect(harness.session.lastFailure, isNull);
        } else {
          expect(
            error.sessionFailure.kind,
            MeshCoreSessionFailureKind.transport,
          );
          expect(
            error.sessionFailure.cause,
            _transport(
              fault == 'generic socket error'
                  ? TcpTransportFailureKind.read
                  : TcpTransportFailureKind.write,
            ),
          );
          expect(error.toString(), isNot(contains('54321')));
          expect(
            error.sessionFailure.cause.toString(),
            isNot(contains('private')),
          );
        }
        expect(harness.tcp.calls, hasLength(1));
        expect(harness.commands, [0x16, 1, 0x3e]);
        expect(socket.closeCalls, 1);
        harness.stop();
      });
    });
  }

  test(
    'a failed release leaves the earlier inbound Session cause intact',
    () async {
      late FakeAsync clock;
      late Outcome<void> closed;
      fakeAsync((current) {
        clock = current;
        final harness = _Session(clock)..ready();
        final release = Completer<void>();
        harness.tcp.socket.onClose = () => release.future;
        final command = Outcome(sendData(harness.session));
        clock.flushMicrotasks();
        harness.tcp.socket.input([0x3e, 0, 0]);
        clock.flushMicrotasks();
        final error = command.error! as MeshCoreSessionCommandFailure;
        expect(
          error.sessionFailure.cause,
          _transport(TcpTransportFailureKind.framing),
        );
        closed = harness.stop();
        expect(closed.done, isFalse);
        release.completeError(StateError('private cleanup source'));
        clock.flushMicrotasks();
        expect(harness.session.lastFailure, same(error.sessionFailure));
        expect(harness.tcp.socket.cancelCalls, 1);
      });
      await _eventTurn(clock);
      final failure = closed.error! as MeshCoreSessionFailure;
      expect(failure.kind, MeshCoreSessionFailureKind.cleanup);
      expect(failure.cause, _transport(TcpTransportFailureKind.cleanup));
      expect(failure.cause.toString(), isNot(contains('private')));
    },
  );

  test('initialization timeout includes the pending connector and detaches logical failure from release', () async {
    late FakeAsync clock;
    late Outcome<void> close;
    fakeAsync((current) {
      clock = current;
      final harness = _Session(clock, initialization: _short);
      final connected = Outcome(harness.session.connect());
      clock.elapse(_short);
      final error = connected.error! as MeshCoreSessionFailure;
      expect(error.kind, MeshCoreSessionFailureKind.initializationTimeout);
      expect(error.stage, MeshCoreSessionState.opening);
      close = harness.stop();
      expect(close.done, isFalse);
      harness.tcp.provideTask();
      clock.flushMicrotasks();
      expect(harness.tcp.cancelCalls, 1);
      expect(close.done, isFalse);
      harness.tcp.provideSocket();
      clock.flushMicrotasks();
      expect(harness.tcp.socket.listenCalls, 0);
      expect(harness.tcp.socket.closeCalls, 1);
      expect(harness.tcp.calls, hasLength(1));
      expect(harness.commands, isEmpty);
    });
    await _eventTurn(clock);
    expect(close.done, isTrue);
    expect(close.error, isNull);
  });

  for (final inputFirst in [true, false]) {
    test(
      'competing command reply and timer follow callback order (input first: $inputFirst)',
      () {
        fakeAsync((clock) {
          final harness = _Session(clock, request: _short)..ready();
          void reply() => harness.frame([0]);
          if (inputFirst) Timer(_short, reply);
          final sent = Outcome(sendData(harness.session));
          clock.flushMicrotasks();
          if (!inputFirst) Timer(_short, reply);
          clock.elapse(_short);
          if (inputFirst) {
            expect(sent.value, isA<OkResponse>());
          } else {
            final failure = sent.error! as MeshCoreSessionCommandFailure;
            expect(
              failure.sessionFailure.kind,
              MeshCoreSessionFailureKind.requestTimeout,
            );
            expect(failure.localWriteCompleted, isTrue);
            expect(failure.matchingResponseObserved, isFalse);
          }
          expect(harness.commands, [0x16, 1, 0x3e]);
          harness.stop();
        });
      },
    );
  }

  test(
    'write progress and duplicate replies do not renew the request timer',
    () {
      fakeAsync((clock) {
        final harness = _Session(clock, request: _short)..ready();
        final socket = harness.tcp.socket..writeSizes.addAll([0, 2]);
        final command = Outcome(sendData(harness.session));
        clock.flushMicrotasks();
        clock.elapse(const Duration(milliseconds: 5));
        harness.frame([0]);
        harness.frame([0]);
        harness.frame([0x83]);
        socket.writable();
        clock.flushMicrotasks();
        expect(command.done, isFalse);
        clock.elapse(const Duration(milliseconds: 5));
        final failure = command.error! as MeshCoreSessionCommandFailure;
        expect(
          failure.sessionFailure.kind,
          MeshCoreSessionFailureKind.requestTimeout,
        );
        expect(failure.matchingResponseObserved, isTrue);
        expect(failure.localWriteCompleted, isFalse);
        final fact = harness.session.evidence!.commands.last;
        expect(fact.responseObserved, isTrue);
        expect(fact.succeeded, isFalse);
        expect(fact.localWriteCompleted, isFalse);
        expect(socket.writeOffsets, [0, 0, 0, 0]);
        expect(harness.tcp.calls, hasLength(1));
        harness.stop();
      });
    },
  );

  test('a whole-task budget expires during TCP open while cleanup awaits a late readerless socket', () async {
    late FakeAsync clock;
    late Outcome<DiagnosticCleanupResult> cleanup;
    fakeAsync((current) {
      clock = current;
      final harness = _Session(clock);
      final ping = MeshchanPingTask(
        session: harness.session,
        options: DiagnosticTaskOptions(
          sendChannelIndex: 2,
          receiveChannelIndex: 2,
          localTestId: 1,
          peerTestId: 2,
          routeDescriptor: 0xff,
          path: Uint8List(0),
          taskTimeout: _short,
        ),
        responseTimeout: const Duration(seconds: 1),
        content: Uint8List(0),
        elapsed: () => clock.elapsed,
        nonceFactory: () => Uint8List(16),
      );
      final start = Outcome(ping.start());
      final result = Outcome(ping.done);
      cleanup = Outcome(ping.cleanupDone);
      final closed = Completer<void>();
      harness.tcp.socket.onClose = () => closed.future;
      clock.elapse(_short);
      expect(start.error, isNull);
      expect(result.value!.reason, DiagnosticTaskReason.taskTimeout);
      expect(result.value!.stage, DiagnosticTaskStage.connecting);
      expect(result.value!.send.attempted, isFalse);
      expect(cleanup.done, isFalse);
      harness.tcp.provideTask();
      harness.tcp.provideSocket();
      clock.flushMicrotasks();
      expect(harness.tcp.cancelCalls, 1);
      expect(harness.tcp.socket.closeCalls, 1);
      expect(harness.tcp.socket.listenCalls, 0);
      expect(harness.tcp.calls, hasLength(1));
      expect(harness.commands, isEmpty);
      expect(cleanup.done, isFalse);
      closed.complete();
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
    await _eventTurn(clock);
    expect(cleanup.value!.state, DiagnosticCleanupState.succeeded);
  });
}

const _short = Duration(milliseconds: 10);

Matcher _transport(TcpTransportFailureKind kind) =>
    isA<TcpTransportFailure>().having((failure) => failure.kind, 'kind', kind);

// The SDK caches the no-op cancel Future outside fakeAsync. A real event turn
// lets it settle without advancing any of the virtual task budgets.
Future<void> _eventTurn(FakeAsync clock) async {
  await Future<void>.delayed(Duration.zero);
  clock.flushMicrotasks();
}

final class _Session {
  _Session(this.clock, {Duration? request, Duration? initialization}) {
    session = MeshCoreSession(
      transport: tcp.transport,
      evidence: LinkEvidence(exclusive: true),
      requestTimeout: request ?? const Duration(seconds: 5),
      initializationTimeout: initialization ?? const Duration(seconds: 15),
    );
  }

  final FakeAsync clock;
  final tcp = ControlledTcp();
  late final MeshCoreSession session;

  List<int> get commands => [for (final frame in tcp.socket.writes) frame[3]];

  Outcome<MeshCoreSessionInfo> connect() {
    final connecting = Outcome(session.connect());
    tcp.provideTask();
    tcp.provideSocket();
    clock.flushMicrotasks();
    return connecting;
  }

  void frame(List<int> content) => tcp.socket.input(peerFrame(content));

  void ready() {
    final connected = connect();
    frame(deviceInfo());
    clock.flushMicrotasks();
    frame(selfInfo());
    clock.flushMicrotasks();
    expect(connected.error, isNull);
    expect(session.state, MeshCoreSessionState.ready);
  }

  Outcome<void> stop() {
    final cleanup = Outcome(session.close());
    clock.flushMicrotasks();
    expect(tcp.calls, hasLength(1));
    expect(clock.pendingTimers, isEmpty);
    return cleanup;
  }
}
