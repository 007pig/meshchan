import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:test/test.dart';

import 'support/session_test_support.dart';

const second = Duration(seconds: 1);
const epoch = Duration(days: 3);

void main() {
  test('open uses the explicit absolute cutoff and rejects late Ready', () {
    fakeAsync((microtasks) {
      final h = _Harness(microtasks, initialization: second * 31);
      expect(h.transport.openDeadline?.cutoff, epoch + second * 31);
      expect(
        h.transport.openDeadline?.kind,
        CompanionDeadlineKind.initialization,
      );
      h.clock.nowAt += second * 30;
      h.transport.opened.complete();
      h.clock.nowAt += second;
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.initializationTimeout);
      expect(h.transport.writes, isEmpty);
      expect(h.transport.closed.isCompleted, isFalse);
      h.release();
    });
  });

  test('open checks expiry at actual dispatch, after timer setup', () {
    fakeAsync((microtasks) {
      final clock = _ManualClock()..advanceOnSchedule = second;
      final h = _Harness(microtasks, clock: clock, initialization: second);
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.initializationTimeout);
      expect(h.transport.openDeadline, isNull);
      expect(h.transport.writes, isEmpty);
      h.release();
    });
  });

  test('configured delay cannot renew the open-to-ready budget', () {
    fakeAsync((microtasks) {
      final h = _Harness(
        microtasks,
        initialization: second * 4,
        startup: second * 3,
      );
      h.clock.nowAt += second;
      h.open();
      expect(h.transport.writes, isEmpty);
      h.clock.nowAt += second * 3;
      h.clock.timers.last.fire();
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.initializationTimeout);
      expect(h.transport.writes, isEmpty);
      h.release();
    });
  });

  for (final streamDone in [false, true]) {
    for (final expired in [false, true]) {
      test(
        'startup delay terminal with streamDone=$streamDone, expired=$expired',
        () {
          fakeAsync((microtasks) {
            final h = _Harness(
              microtasks,
              initialization: second * 4,
              startup: second * 3,
            );
            h.clock.nowAt += second;
            h.open();
            h.clock.nowAt =
                h.transport.openDeadline!.cutoff -
                (expired ? Duration.zero : const Duration(microseconds: 1));
            if (streamDone) {
              h.transport.input.close().ignore();
            } else {
              h.transport.input.addError(
                const CompanionTransportDisconnected(),
              );
            }
            microtasks.flushMicrotasks();
            h.expectConnectFailure(
              expired
                  ? MeshCoreSessionFailureKind.initializationTimeout
                  : MeshCoreSessionFailureKind.disconnected,
            );
            expect(h.transport.writes, isEmpty);
            h.release();
          });
        },
      );
    }
  }

  test('a maximum explicit budget cannot wrap into a past cutoff', () {
    fakeAsync((microtasks) {
      const maximum = Duration(microseconds: 0x7fffffffffffffff);
      final h = _Harness(microtasks, initialization: maximum, request: maximum)
        ..open();
      expect(h.transport.openDeadline?.cutoff, maximum);
      expect(h.transport.writes.single.deadline.cutoff, maximum);
      h.session.close().ignore();
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.canceled);
      h.release();
    });
  });

  for (final (request, initialization, deadlineKind, sessionKind) in [
    (
      4,
      9,
      CompanionDeadlineKind.request,
      MeshCoreSessionFailureKind.requestTimeout,
    ),
    (
      9,
      4,
      CompanionDeadlineKind.initialization,
      MeshCoreSessionFailureKind.initializationTimeout,
    ),
    (
      4,
      4,
      CompanionDeadlineKind.initialization,
      MeshCoreSessionFailureKind.initializationTimeout,
    ),
  ]) {
    test(
      'initialization handoff with request $request and total $initialization',
      () {
        fakeAsync((microtasks) {
          final h = _Harness(
            microtasks,
            request: second * request,
            initialization: second * initialization,
          )..open();
          final write = h.transport.writes.single;
          final cutoff =
              epoch +
              second * (request < initialization ? request : initialization);
          expect(write.deadline.cutoff, cutoff);
          expect(write.deadline.kind, deadlineKind);
          // Advance time without running wall-clock callbacks. A busy isolate
          // can observe either callback first after both cutoffs have passed.
          h.clock.nowAt = epoch + second * initialization;
          h.clock.timers.first.fire();
          microtasks.flushMicrotasks();
          h.expectConnectFailure(sessionKind);
          expect(h.session.lastFailure?.commandOpcode, 0x16);
          expect(h.transport.dispositions, [(write.id, _unresolved)]);
          h.release();
        });
      },
    );
  }

  for (final response in [
    deviceInfo(),
    Uint8List.fromList([0x01, 4]),
  ]) {
    for (final lateness in [Duration.zero, const Duration(microseconds: 1)]) {
      test('response ${response[0]} at cutoff + $lateness is a timeout', () {
        fakeAsync((microtasks) {
          final h = _Harness(microtasks)..open();
          final write = h.transport.writes.single;
          h.completeWrite();
          h.clock.nowAt = write.deadline.cutoff + lateness;
          h.transport.input.add(response);
          microtasks.flushMicrotasks();
          h.expectConnectFailure(MeshCoreSessionFailureKind.requestTimeout);
          final fact = h.session.evidence!.commands.single;
          expect(fact.responseObserved || fact.rejectionObserved, isTrue);
          expect(fact.disposition, CommandDisposition.unresolved);
          expect(fact.succeeded, isFalse);
          expect(h.transport.dispositions, [(write.id, _unresolved)]);
          h.release();
        });
      });
    }
  }

  for (final (offset, timerFirst, expected) in [
    (-1, false, MeshCoreSessionFailureKind.protocol),
    (0, false, MeshCoreSessionFailureKind.requestTimeout),
    (0, true, MeshCoreSessionFailureKind.requestTimeout),
    (1, false, MeshCoreSessionFailureKind.requestTimeout),
  ]) {
    test(
      'malformed DEVICE_INFO $offset µs from cutoff with timerFirst=$timerFirst',
      () {
        fakeAsync((microtasks) {
          final h = _Harness(microtasks)..open();
          final write = h.transport.writes.single;
          h.completeWrite();
          final timer = h.clock.timers.last;
          h.clock.nowAt =
              write.deadline.cutoff + Duration(microseconds: offset);
          if (timerFirst) timer.fire();
          h.transport.input.add(Uint8List.fromList([0x0d]));
          microtasks.flushMicrotasks();
          h.expectConnectFailure(expected);
          if (!timerFirst) timer.fire();
          microtasks.flushMicrotasks();
          expect(h.failures, hasLength(1));
          expect(h.transport.dispositions, [(write.id, _unresolved)]);
          h.release();
        });
      },
    );
  }

  test('malformed frame at the startup delay deadline reports expiry', () {
    fakeAsync((microtasks) {
      final h = _Harness(
        microtasks,
        initialization: second * 4,
        startup: second * 3,
      );
      h.clock.nowAt += second;
      h.open();
      h.clock.nowAt = h.transport.openDeadline!.cutoff;
      h.transport.input.add(Uint8List.fromList([0x0d]));
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.initializationTimeout);
      expect(h.transport.writes, isEmpty);
      h.release();
    });
  });

  test('an early response cannot commit after a late WriteResult', () {
    fakeAsync((microtasks) {
      final h = _Harness(microtasks)..open();
      final query = h.transport.writes.single;
      h.transport.input.add(deviceInfo());
      expect(h.transport.dispositions, isEmpty);
      final fact = h.session.evidence!.commands.single;
      expect(fact.responseObserved, isTrue);
      expect(fact.disposition, CommandDisposition.unresolved);
      query.done.complete();
      h.clock.nowAt = query.deadline.cutoff;
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.requestTimeout);
      expect(h.transport.dispositions, [(query.id, _unresolved)]);
      expect(fact.responseOrder, lessThan(fact.writeOrder!));
      expect(fact.succeeded, isFalse);
      expect(fact.attributable, isFalse);
      expect(h.session.evidence!.unresolvedCount, 1);
      expect(h.transport.writes, hasLength(1));
      h.release();
    });
  });

  test('an early response stays unresolved when the write fails', () {
    fakeAsync((microtasks) {
      final h = _Harness(microtasks)..open();
      final query = h.transport.writes.single;
      h.transport.input.add(deviceInfo());
      query.done.completeError(StateError('Write failed'));
      microtasks.flushMicrotasks();
      h.expectConnectFailure(MeshCoreSessionFailureKind.transport);
      expect(h.transport.dispositions, [(query.id, _unresolved)]);
      final fact = h.session.evidence!.commands.single;
      expect(fact.responseObserved, isTrue);
      expect(fact.localWriteFailed, isTrue);
      expect(fact.disposition, CommandDisposition.unresolved);
      h.release();
    });
  });

  for (final command in [0x16, 0x01]) {
    test(
      'timely response for $command survives expiry in its continuation',
      () {
        fakeAsync((microtasks) {
          final h = _Harness(microtasks, initialization: second * 4)..open();
          if (command == 0x01) h.query();
          final write = h.transport.writes.last;
          expect(write.opcode, command);
          h.completeWrite();
          h.clock.nowAt =
              write.deadline.cutoff - const Duration(microseconds: 1);
          h.transport.input.add(command == 0x16 ? deviceInfo() : selfInfo());
          expect(h.transport.dispositions.last, (write.id, _response));
          h.clock.nowAt = write.deadline.cutoff;
          microtasks.flushMicrotasks();
          h.expectConnectFailure(
            MeshCoreSessionFailureKind.initializationTimeout,
          );
          expect(h.transport.writes.last, same(write));
          expect(h.transport.dispositions.last, (write.id, _response));
          expect(h.session.lastFailure?.commandOpcode, isNull);
          expect(h.session.info, isNull);
          h.release();
        });
      },
    );
  }

  for (final timerFirst in [false, true]) {
    for (final opening in [false, true]) {
      test(
        'typed expiry and timer agree with timerFirst=$timerFirst, opening=$opening',
        () {
          fakeAsync((microtasks) {
            final h = _Harness(microtasks);
            if (!opening) h.open();
            final deadline = opening
                ? h.transport.openDeadline!
                : h.transport.writes.single.deadline;
            final operation = opening
                ? h.transport.opened
                : h.transport.writes.single.done;
            final timer = h.clock.timers.last;
            h.clock.nowAt = deadline.cutoff;
            if (timerFirst) timer.fire();
            operation.completeError(CompanionDeadlineExpired(deadline.kind));
            microtasks.flushMicrotasks();
            if (!timerFirst) timer.fire();
            h.expectConnectFailure(
              opening
                  ? MeshCoreSessionFailureKind.initializationTimeout
                  : MeshCoreSessionFailureKind.requestTimeout,
            );
            h.transport.input.addError(StateError('Derived local abort.'));
            microtasks.flushMicrotasks();
            expect(h.failures, hasLength(1));
            expect(h.transport.closeCalls, 1);
            h.release();
          });
        },
      );
    }
  }

  for (final cancel in [false, true]) {
    test(
      'independent ${cancel ? 'cancel' : 'remote disconnect'} wins before expiry',
      () {
        fakeAsync((microtasks) {
          final h = _Harness(microtasks)..open();
          final write = h.transport.writes.single;
          if (cancel) {
            h.session.close().ignore();
          } else {
            h.transport.input.addError(const CompanionTransportDisconnected());
          }
          h.clock.nowAt = write.deadline.cutoff;
          write.done.completeError(
            CompanionDeadlineExpired(write.deadline.kind),
          );
          microtasks.flushMicrotasks();
          h.expectConnectFailure(
            cancel
                ? MeshCoreSessionFailureKind.canceled
                : MeshCoreSessionFailureKind.disconnected,
          );
          expect(h.transport.dispositions, [(write.id, _unresolved)]);
          expect(h.transport.closeCalls, 1);
          h.release();
        });
      },
    );
  }

  test(
    'timely rejection and malformed response have distinct dispositions',
    () {
      for (final malformed in [false, true]) {
        fakeAsync((microtasks) {
          final h = _Harness(microtasks)..open();
          final write = h.transport.writes.single;
          h.transport.input.add(
            Uint8List.fromList(malformed ? [0x0d] : [0x01, 4]),
          );
          microtasks.flushMicrotasks();
          h.expectConnectFailure(
            malformed
                ? MeshCoreSessionFailureKind.protocol
                : MeshCoreSessionFailureKind.deviceRejected,
          );
          expect(h.transport.dispositions, [
            (
              write.id,
              malformed ? _unresolved : CompanionCommandDisposition.rejected,
            ),
          ]);
          expect(
            h.session.evidence!.commands.single.disposition,
            malformed
                ? CommandDisposition.unresolved
                : CommandDisposition.rejected,
          );
          write.done.complete();
          h.release();
        });
      }
    },
  );

  test(
    'early response, push and ready FIFO retain their ordinary ownership',
    () {
      fakeAsync((microtasks) {
        final h = _Harness(microtasks, send: second * 23)..ready();
        expect(h.connected.value, isNotNull);
        expect(h.session.state, MeshCoreSessionState.ready);
        final sending = Outcome(sendData(h.session));
        final reading = Outcome(h.session.readNextMessage());
        microtasks.flushMicrotasks();
        final send = h.transport.writes.last;
        expect(send.opcode, 0x3e);
        expect(send.deadline.cutoff, epoch + const Duration(seconds: 23));
        h.clock.nowAt += const Duration(seconds: 22);
        h.transport.input.add(Uint8List.fromList([0x83]));
        h.transport.input.add(Uint8List.fromList([0x00]));
        final fact = h.session.evidence!.commands.singleWhere(
          (command) => command.commandId == send.id,
        );
        expect(fact.disposition, CommandDisposition.unresolved);
        h.completeWrite();
        expect(fact.disposition, CommandDisposition.response);
        expect(sending.value, isA<OkResponse>());
        final read = h.transport.writes.last;
        expect(read.opcode, 0x0a);
        expect(
          read.deadline.cutoff,
          h.clock.nowAt + const Duration(seconds: 5),
        );
        h.transport.input.add(Uint8List.fromList([0x0a]));
        h.completeWrite();
        expect(reading.value, isA<NoMoreMessagesResponse>());
        expect(h.transport.dispositions, [
          for (final write in h.transport.writes) (write.id, _response),
        ]);
        expect(h.failures, isEmpty);
        h.session.close().ignore();
        h.release();
      });
    },
  );

  test('late ready-state OK leaves the dispatched command unresolved', () {
    fakeAsync((microtasks) {
      final h = _Harness(microtasks)..ready();
      final result = Outcome(sendData(h.session));
      microtasks.flushMicrotasks();
      final send = h.transport.writes.last;
      h.completeWrite();
      h.clock.nowAt = send.deadline.cutoff;
      h.transport.input.add(Uint8List.fromList([0x00]));
      microtasks.flushMicrotasks();
      expect(result.error, isA<MeshCoreSessionCommandFailure>());
      final failure = result.error! as MeshCoreSessionCommandFailure;
      expect(failure.localWriteCompleted, isTrue);
      expect(failure.matchingResponseObserved, isFalse);
      expect(
        failure.sessionFailure.kind,
        MeshCoreSessionFailureKind.requestTimeout,
      );
      expect(h.transport.dispositions.last, (send.id, _unresolved));
      h.release();
    });
  });
}

const _unresolved = CompanionCommandDisposition.unresolved;
const _response = CompanionCommandDisposition.response;

final class _Harness {
  _Harness(
    this.microtasks, {
    _ManualClock? clock,
    Duration request = const Duration(seconds: 5),
    Duration initialization = const Duration(seconds: 15),
    Duration startup = Duration.zero,
    Duration? send,
  }) : clock = clock ?? _ManualClock() {
    transport = _DeadlineTransport(this.clock);
    session = MeshCoreSession(
      transport: transport,
      evidence: LinkEvidence(exclusive: true),
      requestTimeout: request,
      initializationTimeout: initialization,
      startupDelay: startup,
      sendTimeout: send,
    );
    session.events
        .where((event) => event is MeshCoreSessionFailed)
        .listen(
          (event) => failures.add((event as MeshCoreSessionFailed).failure),
        );
    expect(transport.openDeadline, isNull);
    connected = Outcome(session.connect());
  }

  final FakeAsync microtasks;
  final _ManualClock clock;
  final failures = <MeshCoreSessionFailure>[];
  late final _DeadlineTransport transport;
  late final MeshCoreSession session;
  late final Outcome<MeshCoreSessionInfo> connected;

  void open() {
    transport.opened.complete();
    microtasks.flushMicrotasks();
  }

  void completeWrite() {
    transport.writes.last.done.complete();
    microtasks.flushMicrotasks();
  }

  void query() {
    completeWrite();
    transport.input.add(deviceInfo());
    microtasks.flushMicrotasks();
  }

  void ready() {
    open();
    transport.input.add(deviceInfo());
    completeWrite();
    expect(transport.writes.last.opcode, 0x01);
    completeWrite();
    transport.input.add(selfInfo());
    microtasks.flushMicrotasks();
  }

  void expectConnectFailure(MeshCoreSessionFailureKind kind) {
    expect(connected.completionCount, 1);
    expect(
      connected.error,
      isA<MeshCoreSessionFailure>().having((e) => e.kind, 'kind', kind),
    );
  }

  void release() {
    final closing = Outcome(session.close());
    microtasks.flushMicrotasks();
    expect(closing.done, isFalse);
    transport.closed.complete();
    microtasks.flushMicrotasks();
    expect(closing.done, isTrue);
    expect(closing.error, isNull);
    expect(clock.timers.where((timer) => timer.isActive), isEmpty);
  }
}

final class _DeadlineTransport implements DeadlineCompanionTransport {
  _DeadlineTransport(this.deadlineClock);

  @override
  final CompanionDeadlineClock deadlineClock;
  final input = StreamController<Uint8List>(
    sync: true,
    // Keep cancellation completion in the fixture's fakeAsync zone.
    onCancel: () => Future<void>.value(),
  );
  final opened = Completer<void>();
  final closed = Completer<void>();
  final writes = <_Write>[];
  final dispositions = <(int, CompanionCommandDisposition)>[];
  CompanionDeadline? openDeadline;
  int closeCalls = 0;

  @override
  Stream<Uint8List> get frames => input.stream;

  @override
  Future<void> open() => throw StateError('Expected deadline handoff.');

  @override
  Future<void> openBefore(CompanionDeadline deadline) {
    expect(input.hasListener, isTrue);
    openDeadline = deadline;
    return opened.future;
  }

  @override
  Future<void> sendFrame(Uint8List content) =>
      throw StateError('Expected deadline handoff.');

  @override
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  }) {
    final write = _Write(content.first, commandId, deadline);
    writes.add(write);
    return write.done.future;
  }

  @override
  void commandSettled(int commandId, CompanionCommandDisposition disposition) {
    expect(closeCalls, 0, reason: 'Disposition must precede cleanup.');
    dispositions.add((commandId, disposition));
  }

  @override
  Future<void> close() {
    closeCalls++;
    return closed.future;
  }
}

final class _Write {
  _Write(this.opcode, this.id, this.deadline);

  final int opcode;
  final int id;
  final CompanionDeadline deadline;
  final done = Completer<void>();
}

final class _ManualClock implements CompanionDeadlineClock {
  Duration nowAt = epoch;
  Duration advanceOnSchedule = Duration.zero;
  final timers = <_ManualTimer>[];

  @override
  Duration now() => nowAt;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    nowAt += advanceOnSchedule;
    final timer = _ManualTimer(callback);
    timers.add(timer);
    return timer;
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.callback);

  final void Function() callback;

  @override
  bool isActive = true;

  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    callback();
  }
}
