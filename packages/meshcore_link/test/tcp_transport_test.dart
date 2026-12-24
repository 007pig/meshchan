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
  for (final cancel in [false, true]) {
    test('lookup ownership survives cancellation: $cancel', () async {
      late FakeAsync virtual;
      late Outcome<void> release;
      fakeAsync((clock) {
        virtual = clock;
        final resolution = Completer<InternetAddress>();
        var lookups = 0, dials = 0;
        final evidence = LinkEvidence();
        final session = MeshCoreSession(
          evidence: evidence,
          transport: TcpTransport(
            TcpTarget(host: 'owned.test', port: 4321),
            resolver: (_) {
              lookups++;
              return resolution.future;
            },
            connector: (_, _) {
              dials++;
              throw StateError('unexpected connection');
            },
          ),
        );
        final opened = Outcome(session.connect());
        clock.flushMicrotasks();
        expect(
          evidence.resources[LinkResource.connector],
          ReleaseState.acquired,
        );
        final closed = cancel ? Outcome(session.close()) : null;
        clock.flushMicrotasks();
        if (closed != null) {
          expect(closed.done, isFalse);
          expect(
            evidence.resources[LinkResource.connector],
            ReleaseState.releasing,
          );
          resolution.complete(InternetAddress.loopbackIPv4);
        } else {
          resolution.completeError(const TemporaryLookupFailure());
        }
        clock.elapse(const Duration(minutes: 1));
        expect(opened.error, isA<MeshCoreSessionFailure>());
        release = closed ?? Outcome(session.close());
        expect([lookups, dials], [1, 0]);
        expect(evidence.temporaryLookupFailure, !cancel);
        expect(
          [
            evidence.dnsCalls,
            evidence.dnsSettled,
            evidence.opens,
            evidence.deliveries,
            evidence.submissions,
          ],
          [1, 1, 1, 0, 0],
        );
        expect(
          evidence.resources[LinkResource.connector],
          ReleaseState.released,
        );
        expect(evidence.resources[LinkResource.socket], ReleaseState.unused);
      });
      // Allow the SDK's cached cancellation future to complete outside fakeAsync.
      await Future<void>.delayed(Duration.zero);
      virtual.flushMicrotasks();
      expect(release.done, isTrue);
      expect(release.error, isNull);
    });
  }

  test('construction and rejected or closed opens acquire nothing', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      expect(tcp.calls, isEmpty);
      expect(tcp.socket.listenCalls, 0);
      final noListener = Outcome(tcp.transport.open());
      final notOpen = Outcome(tcp.transport.sendFrame(Uint8List(1)));
      final close = tcp.transport.close();
      final rejected = Outcome(tcp.transport.open());
      final closed = Outcome(close);
      clock.flushMicrotasks();
      expect(noListener.error, isStateError);
      expect(notOpen.error, isStateError);
      expect(rejected.error, isStateError);
      expect(closed.done, isTrue);
      expect(closed.error, isNull);
      expect(tcp.transport.close(), same(close));
      expect(tcp.calls, isEmpty);
      expect(tcp.socket.closeCalls, 0);
    });
  });

  test(
    'one open forwards exact host and port and installs the reader first',
    () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final capture = _Capture(tcp.transport);
        final opening = Outcome(tcp.transport.open());
        final repeat = Outcome(tcp.transport.open());
        expect(tcp.calls, [('Fixture-Host.test.', 54321)]);
        tcp.provideTask();
        clock.flushMicrotasks();
        expect(opening.done, isFalse);
        expect(repeat.error, isStateError);
        tcp.provideSocket();
        clock.flushMicrotasks();
        expect(opening.done, isTrue);
        expect(opening.error, isNull);
        expect(tcp.socket.listenCalls, 1);
        expect(tcp.socket.readiness, [false]);
        expect(tcp.socket.pauseCalls, 0);
        StreamSubscription<Uint8List> secondListener() =>
            tcp.transport.frames.listen((_) {});
        expect(secondListener, throwsStateError);
        _close(clock, tcp);
        expect(capture.dones, 1);
      });
    },
  );

  for (final taskAlreadyExists in [false, true]) {
    test('cancel and own a late socket (task exists: $taskAlreadyExists)', () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final capture = _Capture(tcp.transport);
        final evidence = LinkEvidence()..bind(tcp.transport);
        final socketClosed = Completer<void>();
        tcp.socket.onClose = () => socketClosed.future;
        final opened = Outcome(tcp.transport.open());
        if (taskAlreadyExists) tcp.provideTask();
        clock.flushMicrotasks();
        final close = tcp.transport.close();
        final closed = Outcome(close);
        clock.flushMicrotasks();
        expect(opened.error, _failure(TcpTransportFailureKind.stopped));
        expect(capture.dones, 1);
        expect(closed.done, isFalse);
        expect(tcp.cancelCalls, taskAlreadyExists ? 1 : 0);

        if (!taskAlreadyExists) tcp.provideTask();
        clock.flushMicrotasks();
        expect(tcp.cancelCalls, 1);
        expect(tcp.socket.closeCalls, 0);
        expect(closed.done, isFalse);
        tcp.provideSocket();
        clock.flushMicrotasks();
        expect(tcp.socket.closeCalls, 1);
        expect(tcp.socket.listenCalls, 0);
        expect(tcp.socket.readiness, isEmpty);
        expect(closed.done, isFalse);
        expect(evidence.deliveries, 1);
        expect(evidence.dnsCalls, isNull);
        expect(evidence.resources[LinkResource.socket], ReleaseState.releasing);
        expect(
          evidence.resources[LinkResource.socketReader],
          ReleaseState.unused,
        );
        socketClosed.complete();
        clock.flushMicrotasks();
        expect(closed.done, isTrue);
        expect(closed.error, isNull);
        expect(tcp.transport.close(), same(close));
        expect(evidence.resources[LinkResource.socket], ReleaseState.released);
        expect(tcp.calls, hasLength(1));
      });
    });
  }

  for (final stage in ['connector', 'socket', 'setup']) {
    test('an active $stage failure settles open safely without a redial', () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final capture = _Capture(tcp.transport);
        final opened = Outcome(tcp.transport.open());
        const native = SocketException('Connection refused: private endpoint');
        switch (stage) {
          case 'connector':
            tcp.task.completeError(native);
          case 'socket':
            tcp.provideTask();
            clock.flushMicrotasks();
            tcp.socketResult.completeError(native);
          case 'setup':
            tcp.socket.onWriteInterest = (_) => throw native;
            tcp.provideTask();
            tcp.provideSocket();
        }
        clock.flushMicrotasks();
        expect(opened.error, _failure(TcpTransportFailureKind.connect));
        expect(opened.error.toString(), isNot(contains('private')));
        expect(capture.errors, isEmpty);
        expect(capture.dones, 1);
        _close(clock, tcp);
        expect(tcp.socket.closeCalls, stage == 'setup' ? 1 : 0);
        expect(tcp.socket.listenCalls, 0);
        expect(tcp.calls, hasLength(1));
      });
    });
  }

  test('a late startConnect failure is observed and proves no transfer', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      _Capture(tcp.transport);
      final opened = Outcome(tcp.transport.open());
      final closed = Outcome(tcp.transport.close());
      clock.flushMicrotasks();
      expect(opened.error, _failure(TcpTransportFailureKind.stopped));
      expect(closed.done, isFalse);
      tcp.task.completeError(StateError('late DNS error'));
      clock.flushMicrotasks();
      expect(closed.done, isTrue);
      expect(closed.error, isNull);
      expect(tcp.cancelCalls, 0);
    });
  });

  test('observes a socket rejection triggered by late task cancellation', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      _Capture(tcp.transport);
      final opened = Outcome(tcp.transport.open());
      final closed = Outcome(tcp.transport.close());
      tcp.onCancel = () => tcp.socketResult.completeError(StateError('cancel'));
      tcp.provideTask();
      clock.flushMicrotasks();
      expect(opened.error, _failure(TcpTransportFailureKind.stopped));
      expect(closed.done, isTrue);
      expect(closed.error, isNull);
      expect(tcp.cancelCalls, 1);
      expect(tcp.socket.closeCalls, 0);
    });
  });

  test('failed connector cancel keeps the separate cleanup result', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      _Capture(tcp.transport);
      final opened = Outcome(tcp.transport.open());
      tcp.provideTask();
      clock.flushMicrotasks();
      tcp.onCancel = () => throw StateError('private endpoint');
      final closing = tcp.transport.close();
      final closed = Outcome(closing);
      clock.flushMicrotasks();
      expect(opened.error, _failure(TcpTransportFailureKind.stopped));
      expect(closed.done, isFalse);
      tcp.provideSocket();
      clock.flushMicrotasks();
      expect(tcp.socket.closeCalls, 1);
      expect(closed.error, _cleanup(TcpCleanupStep.cancelConnect));
      expect(closed.error.toString(), isNot(contains('private')));
      expect(tcp.transport.close(), same(closing));
    });
  });

  test(
    'partial and zero writes resume at the accepted offset and copy input',
    () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final checks = <int>[];
        tcp.transport.guardAccess(
          () => checks.add(tcp.socket.writeOffsets.length),
        );
        _Capture(tcp.transport);
        _open(clock, tcp);
        expect(checks, [0, 0]); // Before dialing and after socket transfer.
        checks.clear();
        final socket = tcp.socket;
        final content = Uint8List.fromList(List.generate(176, (i) => i));
        final wire = encodeSerialFrame(content);
        for (final length in [0, 177]) {
          final invalid = Outcome(tcp.transport.sendFrame(Uint8List(length)));
          clock.flushMicrotasks();
          expect(invalid.error, isRangeError);
        }
        expect(socket.writeOffsets, isEmpty);
        socket.writeSizes.addAll([2, 0, 11]);
        final sent = Outcome(tcp.transport.sendFrame(content));
        content.fillRange(0, content.length, 0xff);
        final overlap = Outcome(tcp.transport.sendFrame(Uint8List(1)));
        clock.flushMicrotasks();
        expect(sent.done, isFalse);
        expect(overlap.error, isStateError);
        expect(socket.writeOffsets, [0]);
        expect(socket.accepted, wire.take(2));
        socket.writable();
        clock.flushMicrotasks();
        expect(sent.done, isFalse);
        expect(socket.writeOffsets, [0, 2]);
        expect(socket.accepted, wire.take(2));
        socket.writable();
        clock.flushMicrotasks();
        expect(sent.done, isFalse);
        expect(socket.writeOffsets, [0, 2, 2]);
        socket.writable();
        clock.flushMicrotasks();
        expect(sent.done, isTrue);
        expect(sent.error, isNull);
        expect(socket.writeOffsets, [0, 2, 2, 13]);
        expect(socket.accepted, wire);
        expect(socket.accepted, hasLength(179));
        expect(socket.readiness, [false, true, true, true]);
        expect(socket.writeArmed, isFalse);
        final full = Outcome(
          tcp.transport.sendFrame(Uint8List.fromList([0x83])),
        );
        clock.flushMicrotasks();
        expect(full.done, isTrue);
        expect(full.error, isNull);
        expect(socket.accepted.skip(179), [0x3c, 1, 0, 0x83]);
        expect(socket.readiness, [false, true, true, true]);
        expect(checks, [0, 1, 2, 3, 4]);
        _close(clock, tcp);
      });
    },
  );

  test('split and coalesced input owns each received buffer', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      final capture = _Capture(tcp.transport);
      _open(clock, tcp);
      final max = Uint8List.fromList(List.generate(176, (i) => i));
      final wire = peerFrame(max);
      for (final (start, end) in [(0, 1), (1, 2), (2, 5), (5, 65)]) {
        tcp.socket.queue(Uint8List.sublistView(wire, start, end));
        tcp.socket.event(RawSocketEvent.read);
        clock.flushMicrotasks();
        expect(capture.frames, isEmpty);
      }
      final tail = Uint8List.fromList([
        ...wire.skip(65),
        ...peerFrame([7]),
      ]);
      tcp.socket.queue(tail);
      tcp.socket.queue(peerFrame([9]));
      tcp.socket.event(RawSocketEvent.read);
      // Delivery is asynchronous and independent of the source chunk.
      expect(capture.frames, isEmpty);
      wire.fillRange(0, wire.length, 0xff);
      tail.fillRange(0, tail.length, 0xff);
      clock.flushMicrotasks();
      expect(capture.frames, [
        max,
        [7],
        [9],
      ]);
      capture.frames[1][0] = 0x11;
      expect(capture.frames[2], [9]);
      _close(clock, tcp);
    });
  });

  for (final (label, bytes, error)
      in <(String, List<int>, SerialFrameDecodeErrorKind?)>[
        ('allowed noise', List.filled(1024, 1), null),
        (
          'noise overflow',
          List.filled(1025, 1),
          SerialFrameDecodeErrorKind.noiseLimitExceeded,
        ),
        ('partial marker', [0x3e], SerialFrameDecodeErrorKind.truncatedFrame),
        (
          'partial header',
          [0x3e, 1],
          SerialFrameDecodeErrorKind.truncatedFrame,
        ),
        (
          'partial body',
          [0x3e, 2, 0, 7],
          SerialFrameDecodeErrorKind.truncatedFrame,
        ),
        ('zero length', [0x3e, 0, 0], SerialFrameDecodeErrorKind.invalidLength),
        (
          'oversized length',
          [0x3e, 177, 0],
          SerialFrameDecodeErrorKind.invalidLength,
        ),
      ]) {
    test('EOF drains input and terminates once after $label', () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final capture = _Capture(tcp.transport);
        _open(clock, tcp);
        tcp.socket.queue(
          Uint8List.fromList([
            ...peerFrame([7]),
            ...bytes,
          ]),
        );
        tcp.socket.event(RawSocketEvent.readClosed);
        tcp.socket.event(RawSocketEvent.closed);
        tcp.socket.finish();
        clock.flushMicrotasks();
        expect(capture.frames, [
          [7],
        ]);
        expect(capture.dones, 1);
        if (error == null) {
          expect(capture.errors, isEmpty);
        } else {
          expect(capture.errors, [
            _failure(
              TcpTransportFailureKind.framing,
            ).having((failure) => failure.decoderKind, 'decoder kind', error),
          ]);
        }
        _close(clock, tcp);
        expect(tcp.socket.closeCalls, 1);
        expect(tcp.socket.pauseCalls, 0);
        expect(tcp.socket.cancelCalls, 1);
      });
    });
  }

  for (final finalEvent in ['closed', 'done']) {
    test('the native $finalEvent fallback drains and finishes input', () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final capture = _Capture(tcp.transport);
        _open(clock, tcp);
        tcp.socket.queue(peerFrame([7]));
        if (finalEvent == 'closed') {
          tcp.socket.event(RawSocketEvent.closed);
        } else {
          tcp.socket.finish();
        }
        clock.flushMicrotasks();
        expect(capture.frames, [
          [7],
        ]);
        expect(capture.errors, isEmpty);
        expect(capture.dones, 1);
        _close(clock, tcp);
      });
    });
  }

  for (final viaEvent in [false, true]) {
    test(
      'a native read fault is sanitized and never looks like EOF ($viaEvent)',
      () {
        fakeAsync((clock) {
          final tcp = ControlledTcp();
          final capture = _Capture(tcp.transport);
          _open(clock, tcp);
          tcp.socket.input([0x3e, 3]);
          const native = SocketException('private endpoint / input bytes');
          if (viaEvent) {
            tcp.socket.fault(native);
          } else {
            tcp.socket.readFault = native;
            tcp.socket.input([0, 9]);
          }
          tcp.socket.event(RawSocketEvent.readClosed);
          clock.flushMicrotasks();
          expect(capture.errors, [_failure(TcpTransportFailureKind.read)]);
          expect(capture.errors.single.toString(), isNot(contains('private')));
          expect(capture.dones, 1);
          _close(clock, tcp);
        });
      },
    );
  }

  test('local stop interrupts the write without finishing a half frame', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      final capture = _Capture(tcp.transport);
      _open(clock, tcp);
      final socket = tcp.socket;
      socket.input([0x3e, 2, 0]);
      socket.writeSizes.add(0);
      final sent = Outcome(tcp.transport.sendFrame(Uint8List(1)));
      final nativeClose = Completer<void>();
      socket.onClose = () => nativeClose.future;
      final closing = tcp.transport.close();
      final closed = Outcome(closing);
      socket.event(RawSocketEvent.write);
      socket.event(RawSocketEvent.readClosed);
      socket.fault(StateError('late native fault'));
      clock.flushMicrotasks();
      expect(sent.error, _failure(TcpTransportFailureKind.stopped));
      expect(socket.writeOffsets, [0]);
      expect(socket.readiness, [false, true, false]);
      expect(capture.frames, isEmpty);
      expect(capture.errors, isEmpty);
      expect(capture.dones, 1);
      expect(socket.closeCalls, 1);
      expect(socket.cancelCalls, 1);
      expect(closed.done, isFalse);
      nativeClose.complete();
      clock.flushMicrotasks();
      expect(closed.done, isTrue);
      expect(closed.error, isNull);
      expect(tcp.transport.close(), same(closing));
    });
  });

  for (final failingStep in [
    TcpCleanupStep.disableWrites,
    TcpCleanupStep.closeSocket,
    TcpCleanupStep.cancelReader,
  ]) {
    test(
      'cleanup still waits for both release operations after ${failingStep.name} failure',
      () {
        fakeAsync((clock) {
          final tcp = ControlledTcp();
          final evidence = LinkEvidence()..bind(tcp.transport);
          _Capture(tcp.transport);
          _open(clock, tcp);
          final socket = tcp.socket;
          final nativeClose = Completer<void>();
          final cancel = Completer<void>();
          final failure = StateError('cleanup source is private');
          socket.onClose = () => nativeClose.future;
          socket.onCancel = () => cancel.future;
          socket.writeSizes.add(0);
          final send = Outcome(tcp.transport.sendFrame(Uint8List(1)));
          if (failingStep == TcpCleanupStep.disableWrites) {
            socket.onWriteInterest = (_) => throw failure;
          }
          final closing = tcp.transport.close();
          final closed = Outcome(closing);
          clock.flushMicrotasks();
          expect(send.error, _failure(TcpTransportFailureKind.stopped));
          expect(socket.closeCalls, 1);
          expect(socket.cancelCalls, 1);
          expect(closed.done, isFalse);
          if (failingStep == TcpCleanupStep.closeSocket) {
            nativeClose.completeError(failure);
          } else {
            nativeClose.complete();
          }
          clock.flushMicrotasks();
          expect(closed.done, isFalse);
          expect(
            evidence.resources[LinkResource.socket],
            failingStep == TcpCleanupStep.closeSocket
                ? ReleaseState.failed
                : ReleaseState.released,
          );
          expect(
            evidence.resources[LinkResource.socketReader],
            ReleaseState.releasing,
          );
          if (failingStep == TcpCleanupStep.cancelReader) {
            cancel.completeError(failure);
          } else {
            cancel.complete();
          }
          clock.flushMicrotasks();
          expect(
            evidence.resources[LinkResource.socketReader],
            failingStep == TcpCleanupStep.cancelReader
                ? ReleaseState.failed
                : ReleaseState.released,
          );
          expect(closed.error, _cleanup(failingStep));
          expect(closed.error.toString(), isNot(contains('private')));
          expect(tcp.transport.close(), same(closing));
        });
      },
    );
  }

  test(
    'queued terminal sends fail only after both frames, error, and done',
    () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final events = <String>[];
        tcp.transport.frames.listen(
          (bytes) => events.add('frame ${bytes.single}'),
          onError: (Object error, StackTrace _) => events.add('error'),
          onDone: () => events.add('done'),
        );
        _open(clock, tcp);
        tcp.socket.writeSizes.add(2);
        final pending = _trackSend(tcp, events, 'pending');
        tcp.socket.input([
          ...peerFrame([1]),
          ...peerFrame([2]),
          0x3e,
          0,
          0,
          ...peerFrame([3]),
        ]);
        final racing = _trackSend(tcp, events, 'racing');
        expect(events, isEmpty);
        expect(tcp.socket.closeCalls, 1);
        expect(tcp.socket.cancelCalls, 1);
        expect(tcp.socket.writeOffsets, [0]);
        clock.flushMicrotasks();
        expect(events.take(4), ['frame 1', 'frame 2', 'error', 'done']);
        expect(events.skip(4), unorderedEquals(['pending', 'racing']));
        expect(pending.error, _failure(TcpTransportFailureKind.framing));
        expect(racing.error, same(pending.error));
        _close(clock, tcp);
      });
    },
  );

  test('the SDK write fault fails send before done without a stream error', () {
    fakeAsync((clock) {
      final tcp = ControlledTcp();
      final events = <String>[];
      tcp.transport.frames.listen(
        (_) => events.add('frame'),
        onError: (Object error, StackTrace _) => events.add('error'),
        onDone: () => events.add('done'),
      );
      _open(clock, tcp);
      tcp.socket.writeSizes.add(0);
      final pending = _trackSend(tcp, events, 'write failure');
      scheduleMicrotask(
        () => tcp.socket.fault(const SocketException('Write failed')),
      );
      clock.flushMicrotasks();
      expect(events, ['write failure', 'done']);
      expect(pending.error, _failure(TcpTransportFailureKind.write));
      expect(tcp.socket.writeOffsets, [0]);
      expect(tcp.socket.readiness, [false, true, false]);
      _close(clock, tcp);
    });
  });

  for (final stop in ['pause', 'cancel', 'reentrant close']) {
    test('$stop during terminal delivery cannot hold actual release', () {
      fakeAsync((clock) {
        final tcp = ControlledTcp();
        final nativeClose = Completer<void>();
        final cancelReader = Completer<void>();
        tcp.socket.onClose = () => nativeClose.future;
        tcp.socket.onCancel = () => cancelReader.future;
        late StreamSubscription<Uint8List> subscription;
        Outcome<void>? closed;
        final events = <String>[];
        subscription = tcp.transport.frames.listen(
          (frame) {
            events.add('frame ${frame.single}');
            if (frame.single != 1) return;
            switch (stop) {
              case 'pause':
                subscription.pause();
              case 'cancel':
                unawaited(subscription.cancel());
              case 'reentrant close':
                closed = Outcome(tcp.transport.close());
            }
          },
          onError: (Object error, StackTrace _) => events.add('error'),
          onDone: () => events.add('done'),
        );
        _open(clock, tcp);
        tcp.socket.writeSizes.add(0);
        final pending = _trackSend(tcp, events, 'pending');
        tcp.socket.input([
          ...peerFrame([1]),
          ...peerFrame([2]),
          0x3e,
          0,
          0,
        ]);
        final racing = _trackSend(tcp, events, 'racing');
        expect(tcp.socket.closeCalls, 1);
        expect(tcp.socket.cancelCalls, 1);
        clock.flushMicrotasks();
        expect(events.first, 'frame 1');
        expect(pending.error, _failure(TcpTransportFailureKind.framing));
        expect(racing.error, same(pending.error));
        expect(tcp.socket.writeOffsets, [0]);
        expect(tcp.socket.pauseCalls, 0);
        if (stop != 'reentrant close') expect(events, isNot(contains('done')));
        final release = closed ??= Outcome(tcp.transport.close());
        expect(release.done, isFalse);
        nativeClose.complete();
        clock.flushMicrotasks();
        expect(release.done, isFalse);
        cancelReader.complete();
        clock.flushMicrotasks();
        expect(release.done, isTrue);
        expect(release.error, isNull);
        if (stop == 'pause') {
          expect(events, isNot(contains('done')));
          subscription.resume();
          clock.flushMicrotasks();
          expect(
            events,
            containsAllInOrder(['frame 1', 'frame 2', 'error', 'done']),
          );
        }
      });
    });
  }
}

TypeMatcher<TcpTransportFailure> _failure(TcpTransportFailureKind kind) =>
    isA<TcpTransportFailure>().having((failure) => failure.kind, 'kind', kind);

Matcher _cleanup(TcpCleanupStep step) =>
    _failure(TcpTransportFailureKind.cleanup)
        .having((failure) => failure.cleanupStep, 'cleanup step', step);

void _open(FakeAsync clock, ControlledTcp tcp) {
  final opened = Outcome(tcp.transport.open());
  tcp.provideTask();
  tcp.provideSocket();
  clock.flushMicrotasks();
  expect(opened.done, isTrue);
  expect(opened.error, isNull);
}

void _close(FakeAsync clock, ControlledTcp tcp) {
  final closed = Outcome(tcp.transport.close());
  clock.flushMicrotasks();
  expect(closed.done, isTrue);
  expect(closed.error, isNull);
}

Outcome<void> _trackSend(
  ControlledTcp tcp,
  List<String> events,
  String label,
) => Outcome(
  tcp.transport
      .sendFrame(Uint8List(1))
      .then<void>(
        (_) {
          fail('A stopped write cannot succeed');
        },
        onError: (Object error, StackTrace stack) {
          events.add(label);
          Error.throwWithStackTrace(error, stack);
        },
      ),
);

final class _Capture {
  _Capture(TcpTransport transport) {
    transport.frames.listen(
      frames.add,
      onError: (Object error, StackTrace _) => errors.add(error),
      onDone: () => dones++,
    );
  }

  final frames = <Uint8List>[];
  final errors = <Object>[];
  int dones = 0;
}
