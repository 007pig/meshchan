import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';
import 'package:test/test.dart';

import 'support/controlled_tcp.dart';
import 'support/fake_companion_transport.dart';
import 'support/session_test_support.dart';

const second = Duration(seconds: 1);
const epoch = Duration(days: 3);

CompanionAccessDeadline _limit(_ManualClock clock) => (
  clock: clock,
  cutoff: epoch + second * 5,
  error: const CompanionDeadlineExpired(CompanionDeadlineKind.initialization),
);

void main() {
  test('a parent deadline preserves permission revoked during DNS', () {
    fakeAsync((async) {
      final clock = _ManualClock();
      final dns = Completer<InternetAddress>();
      var allowed = true;
      var dials = 0;
      final transport =
          TcpTransport(
            TcpTarget(host: 'owned.invalid', port: 4321),
            resolver: (_) => dns.future,
            connector: (_, _) {
              dials++;
              throw StateError('Unexpected dial.');
            },
          )..guardAccess(() {
            if (!allowed) throw StateError('Permission revoked.');
          });
      final session = MeshCoreSession(
        transport: transport,
        initializationLimit: _limit(clock),
      );
      final result = Outcome(session.connect());
      allowed = false;
      dns.complete(InternetAddress.loopbackIPv4);
      async.flushMicrotasks();
      expect(dials, 0);
      expect(result.error, same(session.lastFailure));
      expect(session.lastFailure?.kind, MeshCoreSessionFailureKind.transport);
      expect(clock.timers.where((t) => t.isActive), isEmpty);
    });
  });

  test('a different clock receives only the remaining two seconds', () {
    fakeAsync((async) {
      final parent = _ManualClock()..nowAt += second * 3;
      final native = _ManualClock()..nowAt = const Duration(days: 50);
      final transport = _DeadlineTransport(native);
      final session = MeshCoreSession(
        transport: transport,
        initializationLimit: _limit(parent),
      );
      final result = Outcome(session.connect());
      expect(transport.openDeadline?.cutoff, native.now() + second * 2);
      parent.nowAt += second * 2;
      transport.opened.complete();
      async.flushMicrotasks();
      expect(transport.writes, isEmpty);
      expect(result.error, same(session.lastFailure));
      expect(
        session.lastFailure?.kind,
        MeshCoreSessionFailureKind.initializationTimeout,
      );
      expect(transport.closeCalls, 1);
      transport.closed.complete();
      async.flushMicrotasks();
      expect(parent.timers.single.isActive, isFalse);
      expect(native.timers.where((t) => t.isActive), isEmpty);
    });
  });

  test('an early startup timer cannot shorten the delay', () {
    fakeAsync((async) {
      final parent = _ManualClock();
      final transport = FakeCompanionTransport();
      final session = MeshCoreSession(
        transport: transport,
        initializationLimit: _limit(parent),
        startupDelay: second,
      );
      final result = Outcome(session.connect());
      async.flushMicrotasks();
      parent.nowAt += second - const Duration(microseconds: 1);
      parent.timers.last.fire();
      async.flushMicrotasks();
      expect(transport.sent, isEmpty);
      parent.nowAt += const Duration(microseconds: 1);
      parent.timers.last.fire();
      async.flushMicrotasks();
      expect(transport.sent, hasLength(1));
      transport.receive(deviceInfo());
      // The response was timely. The next command's microtask is late.
      parent.nowAt = _limit(parent).cutoff;
      async.flushMicrotasks();
      expect(transport.sent, hasLength(1));
      expect(result.error, same(session.lastFailure));
      expect(
        session.lastFailure?.kind,
        MeshCoreSessionFailureKind.initializationTimeout,
      );
      expect(parent.timers.where((t) => t.isActive), isEmpty);
    });
  });

  test('late DNS completion cannot dial before the parent timer fires', () {
    fakeAsync((async) {
      final clock = _ManualClock()..nowAt += second * 3;
      final dns = Completer<InternetAddress>();
      var dials = 0;
      var permissionChecks = 0;
      final evidence = LinkEvidence();
      final session = MeshCoreSession(
        initializationLimit: _limit(clock),
        evidence: evidence,
        transport: TcpTransport(
          TcpTarget(host: 'owned.invalid', port: 4321),
          resolver: (_) => dns.future,
          connector: (_, _) {
            dials++;
            throw StateError('Unexpected dial.');
          },
        )..guardAccess(() => permissionChecks++),
      );
      final result = Outcome(session.connect());
      expect(evidence.dnsCalls, 1);
      clock.nowAt += second * 2;
      dns.complete(InternetAddress.loopbackIPv4);
      async.flushMicrotasks();
      expect(evidence.dnsSettled, 1);
      expect(permissionChecks, 1);
      expect(dials, 0);
      expect(result.error, same(session.lastFailure));
      expect(
        session.lastFailure?.kind,
        MeshCoreSessionFailureKind.initializationTimeout,
      );
      expect(clock.timers.single.isActive, isFalse);
    });
  });

  for (final (step, writes) in [
    ('delivery', 0),
    ('startup', 0),
    ('partial write', 1),
    ('between commands', 1),
    ('last reply', 2),
  ]) {
    test('plain TCP stops at the original parent cutoff during $step', () {
      fakeAsync((async) {
        final clock = _ManualClock()..nowAt += second * 3;
        final tcp = ControlledTcp();
        final evidence = LinkEvidence();
        final session = MeshCoreSession(
          initializationLimit: _limit(clock),
          startupDelay: step == 'startup' ? second : Duration.zero,
          transport: tcp.transport,
          evidence: evidence,
        );
        final result = Outcome(session.connect());
        tcp.provideTask();
        async.flushMicrotasks();
        if (step == 'delivery') clock.nowAt += second * 2;
        if (step == 'partial write') tcp.socket.writeSizes.add(1);
        tcp.provideSocket();
        async.flushMicrotasks();
        if (step == 'last reply' || step == 'between commands') {
          tcp.socket.input(peerFrame(deviceInfo()));
          if (step == 'last reply') async.flushMicrotasks();
        }
        clock.nowAt = _limit(clock).cutoff;
        switch (step) {
          case 'startup':
            clock.timers.last.fire();
          case 'partial write':
            tcp.socket.writable();
          case 'last reply':
            tcp.socket.input(peerFrame(selfInfo()));
        }
        async.flushMicrotasks();
        expect(result.error, same(session.lastFailure));
        expect(
          session.lastFailure?.kind,
          MeshCoreSessionFailureKind.initializationTimeout,
        );
        expect(evidence.deliveries, 1);
        expect(tcp.socket.writes, hasLength(writes));
        expect(tcp.socket.closeCalls, 1);
        expect(clock.timers.where((t) => t.isActive), isEmpty);
      });
    });
  }

  test('remaining microseconds never renew or round up at Open', () {
    fakeAsync((async) {
      final clock = _ManualClock();
      final limit = _limit(clock);
      clock.nowAt = limit.cutoff - const Duration(microseconds: 1);
      final transport = FakeCompanionTransport();
      final session = MeshCoreSession(
        transport: transport,
        initializationLimit: limit,
      );
      final result = Outcome(session.connect());
      expect(transport.openCount, 1);
      clock.nowAt = limit.cutoff;
      async.flushMicrotasks();
      expect(transport.sent, isEmpty);
      expect(result.error, same(session.lastFailure));
      expect(
        session.lastFailure?.kind,
        MeshCoreSessionFailureKind.initializationTimeout,
      );
    });
  });
  for (final failClose in [false, true]) {
    test('USB exposes inner expiry before open failClose=$failClose', () async {
      final transport = _ExpiringTransport();
      transport.clock.nowAt += second;
      final failure = StateError('Close failed');
      if (failClose) transport.inner.closing = () => Future.error(failure);
      final evidence = LinkEvidence();
      final session = MeshCoreSession(
        transport: UsbInitializationTransport(transport),
        evidence: evidence,
      );
      await expectLater(
        session.connect(),
        throwsA(isA<MeshCoreSessionFailure>()),
      );
      expect(transport.inner.openCount, 0);
      expect(session.lastFailure?.cause, same(transport.expiry));
      expect(transport.inner.closeCount, 1);
      if (failClose) {
        await expectLater(
          session.close(),
          throwsA(
            isA<MeshCoreSessionFailure>()
                .having(
                  (error) => error.kind,
                  'kind',
                  MeshCoreSessionFailureKind.cleanup,
                )
                .having((error) => error.cause, 'cause', same(failure)),
          ),
        );
      } else {
        await session.close();
      }
      expect(transport.inner.closeCount, 1);
      expect(
        evidence.resources[LinkResource.transport],
        failClose ? ReleaseState.failed : ReleaseState.released,
      );
    });
  }

  for (final appStart in [false, true]) {
    test('USB skips extra query at inner cutoff appStart=$appStart', () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final receipt = Completer<void>();
        final writes = appStart ? 3 : 1;
        transport.inner.sending = (_, index) =>
            index == writes - 1 ? receipt.future : Future.value();
        final evidence = LinkEvidence();
        final session = MeshCoreSession(
          transport: UsbInitializationTransport(transport),
          evidence: evidence,
        );
        final connecting = Outcome(session.connect());
        async.flushMicrotasks();
        if (appStart) {
          transport.inner.receive(deviceInfo());
          transport.inner.receive(deviceInfo());
          async.flushMicrotasks();
        }
        expect(transport.inner.sent, hasLength(writes));
        // The receipt runs before the access timer gets a turn.
        transport.clock.nowAt += second;
        receipt.complete();
        async.flushMicrotasks();
        expect(transport.inner.sent, hasLength(writes));
        expect(evidence.commands, hasLength(writes));
        expect(evidence.commands.last.localWriteCompleted, isTrue);
        expect(connecting.error, isA<MeshCoreSessionFailure>());
        expect(session.lastFailure?.cause, same(transport.expiry));
        expect(transport.inner.closeCount, 1);
        expect(transport.clock.timers.single.isActive, isFalse);
      });
    });
  }

  test('USB keeps the inner access timer active while idle', () {
    fakeAsync((async) {
      final transport = _ExpiringTransport();
      final session = MeshCoreSession(
        transport: UsbInitializationTransport(transport),
      );
      final connected = Outcome(session.connect());
      async.flushMicrotasks();
      transport.inner.receive(deviceInfo());
      transport.inner.receive(deviceInfo());
      async.flushMicrotasks();
      transport.inner.receive(selfInfo());
      transport.inner.receive(deviceInfo());
      async.flushMicrotasks();
      expect(connected.value, isNotNull);
      transport.clock.nowAt += second;
      transport.clock.timers.single.fire();
      async.flushMicrotasks();
      expect(session.lastFailure?.cause, same(transport.expiry));
      expect(transport.inner.closeCount, 1);
    });
  });

  test('access expiry during timer setup prevents open', () {
    fakeAsync((async) {
      final transport = _ExpiringTransport();
      transport.clock.advanceOnSchedule = second;
      final session = MeshCoreSession(transport: transport);
      final connecting = Outcome(session.connect());
      async.flushMicrotasks();
      expect(transport.inner.openCount, 0);
      expect(transport.inner.sent, isEmpty);
      expect(connecting.error, isA<MeshCoreSessionFailure>());
      expect(session.lastFailure?.cause, same(transport.expiry));
    });
  });

  test(
    'access expiry during open prevents DEVICE_QUERY without a timer wake',
    () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final opened = Completer<void>();
        transport.inner.opening = () => opened.future;
        final evidence = LinkEvidence();
        final session = MeshCoreSession(
          transport: transport,
          evidence: evidence,
        );
        final connecting = Outcome(session.connect());
        expect(transport.inner.openCount, 1);
        transport.clock.nowAt += second;
        opened.complete();
        async.flushMicrotasks();
        expect(transport.inner.sent, isEmpty);
        expect(evidence.submissions, 0);
        expect(evidence.unresolvedCount, 0);
        expect(connecting.error, isA<MeshCoreSessionFailure>());
        expect(session.lastFailure?.cause, same(transport.expiry));
        expect(transport.inner.closeCount, 1);
        expect(transport.clock.timers.single.isActive, isFalse);
      });
    },
  );

  for (final expired in [false, true]) {
    test('paused inbox checks access at duration end expired=$expired', () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final evidence = LinkEvidence();
        final session = transport.connectReady(async, evidence);
        final receiver = session.createReception(duration: second);
        final subscription = receiver.entries.listen((_) {})..pause();
        final done = Outcome(receiver.done);
        final started = Outcome(receiver.start());
        async.flushMicrotasks();
        expect(started.error, isNull);
        expect(evidence.resources[LinkResource.inbox], ReleaseState.acquired);

        // Fire only the reception timer, leaving the access timer dormant.
        transport.clock.nowAt = transport.accessDeadline.cutoff;
        if (!expired) transport.clock.nowAt -= const Duration(microseconds: 1);
        async.elapse(second);
        final result = done.value!;
        expect(
          result.reason,
          expired
              ? MeshCoreReceptionStopReason.sessionFailed
              : MeshCoreReceptionStopReason.durationElapsed,
        );
        if (expired) {
          expect(result.sessionFailure?.cause, same(transport.expiry));
        } else {
          expect(result.sessionFailure, isNull);
          expect(session.state, MeshCoreSessionState.ready);
        }
        expect(result.dispatchedReads, 0);
        expect(evidence.resources[LinkResource.inbox], ReleaseState.released);
        Outcome(subscription.cancel());
        Outcome(session.close());
        async.flushMicrotasks();
        expect(transport.inner.closeCount, 1);
        expect(transport.clock.timers.single.isActive, isFalse);
      });
    });

    test('paused inbox checks access before acquisition expired=$expired', () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final evidence = LinkEvidence();
        final session = transport.connectReady(async, evidence);
        final receiver = session.createReception(duration: second);
        final subscription = receiver.entries.listen((_) {})..pause();
        final done = Outcome(receiver.done);
        // Neither the access timer nor a first read can enforce this check.
        transport.clock.nowAt = transport.accessDeadline.cutoff;
        if (!expired) transport.clock.nowAt -= const Duration(microseconds: 1);
        final started = Outcome(receiver.start());
        async.flushMicrotasks();
        expect(started.done, isTrue);
        expect(
          evidence.resources[LinkResource.inbox],
          expired ? ReleaseState.unused : ReleaseState.acquired,
        );
        if (expired) {
          expect(started.error, isA<StateError>());
          expect(done.value!.reason, MeshCoreReceptionStopReason.startRejected);
          expect(session.lastFailure?.cause, same(transport.expiry));
        } else {
          expect(started.error, isNull);
          expect(done.done, isFalse);
        }
        Outcome(subscription.cancel());
        Outcome(session.close());
        async.flushMicrotasks();
        expect(done.value!.dispatchedReads, 0);
        expect(transport.inner.sent, hasLength(2));
        expect(transport.inner.closeCount, 1);
        expect(transport.clock.timers.single.isActive, isFalse);
      });
    });
  }

  for (final pending in [false, true]) {
    for (final expired in [false, true]) {
      test(
        'inbox delivery checks access pending=$pending expired=$expired',
        () {
          fakeAsync((async) {
            final transport = _ExpiringTransport();
            final evidence = LinkEvidence(exclusive: true);
            final session = transport.connectReady(async, evidence);
            final events = <MeshCoreSessionEvent>[];
            session.events.listen(events.add);
            final receiver = session.createReception(
              duration: second * 5,
              maxEntries: 1,
            );
            final entries = <CompanionResponse>[];
            receiver.entries.listen(entries.add);
            final done = Outcome(receiver.done);
            Outcome(receiver.start());
            async.flushMicrotasks();
            final read = evidence.commands.last;
            expect(read.opcode, 0x0a);
            if (!pending) {
              transport.inner.receive([0x0a]);
              async.flushMicrotasks();
              expect(read.succeeded, isTrue);
            }
            // Leave the access timer dormant until after the synchronous frame.
            transport.clock.nowAt =
                epoch +
                second -
                (expired ? Duration.zero : const Duration(microseconds: 1));
            transport.inner.receive(datagram([1]));
            async.flushMicrotasks();
            expect(entries, hasLength(expired ? 0 : 1));
            expect(done.value!.publishedEntries, entries.length);
            expect(
              events.whereType<MeshCoreSessionUnassociatedResponse>(),
              hasLength(!pending && !expired ? 1 : 0),
            );
            expect(transport.inner.sent, hasLength(3));
            expect(read.responseObserved, isTrue);
            expect(
              read.disposition,
              pending && expired
                  ? CommandDisposition.unresolved
                  : CommandDisposition.response,
            );
            if (expired) {
              expect(session.lastFailure?.cause, same(transport.expiry));
              expect(session.state, MeshCoreSessionState.failed);
            } else {
              expect(session.state, MeshCoreSessionState.ready);
            }
            final closed = Outcome(session.close());
            async.flushMicrotasks();
            expect(closed.done, isTrue);
            expect(transport.inner.closeCount, 1);
            expect(transport.clock.timers.single.isActive, isFalse);
          });
        },
      );
    }
  }

  for (final expired in [false, true]) {
    test('early reply requires timely access receipt expired=$expired', () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final evidence = LinkEvidence(exclusive: true);
        final session = transport.connectReady(async, evidence);
        final receipt = Completer<void>();
        transport.inner.sending = (_, _) => receipt.future;
        final read = Outcome(session.readNextMessage());
        async.flushMicrotasks();
        transport.inner.receive([0x0a]);
        final command = evidence.commands.last;
        expect(command.responseObserved, isTrue);
        expect(read.done, isFalse);
        transport.clock.nowAt = transport.accessDeadline.cutoff;
        if (!expired) transport.clock.nowAt -= const Duration(microseconds: 1);
        receipt.complete();
        async.flushMicrotasks();
        expect(read.done, isTrue);
        expect(command.localWriteCompleted, isTrue);
        expect(command.succeeded, !expired);
        expect(
          command.disposition,
          expired ? CommandDisposition.unresolved : CommandDisposition.response,
        );
        expect(evidence.unresolvedCount, expired ? 1 : 0);
        if (expired) expect(session.lastFailure?.cause, same(transport.expiry));
        Outcome(session.close());
        async.flushMicrotasks();
      });
    });

    test('queued read checks access at dispatch expired=$expired', () {
      fakeAsync((async) {
        final transport = _ExpiringTransport();
        final evidence = LinkEvidence(exclusive: true);
        final session = transport.connectReady(async, evidence);
        final first = Outcome(session.readNextMessage());
        final secondRead = Outcome(session.readNextMessage());
        async.flushMicrotasks();
        expect(transport.inner.sent, hasLength(3));
        transport.inner.receive([0x0a]);
        // The first reply schedules the queued read in a separate microtask.
        transport.clock.nowAt =
            epoch +
            second -
            (expired ? Duration.zero : const Duration(microseconds: 1));
        async.flushMicrotasks();
        expect(first.value, isNotNull);
        expect(transport.inner.sent, hasLength(expired ? 3 : 4));
        if (expired) {
          expect(
            (secondRead.error as MeshCoreSessionCommandFailure).dispatched,
            isFalse,
          );
          expect(session.lastFailure?.cause, same(transport.expiry));
          expect(
            evidence.commands.last.disposition,
            CommandDisposition.unsubmitted,
          );
        } else {
          transport.inner.receive([0x0a]);
          async.flushMicrotasks();
          expect(secondRead.value, isNotNull);
        }
        expect(evidence.unresolvedCount, 0);
        final closed = Outcome(session.close());
        async.flushMicrotasks();
        expect(closed.done, isTrue);
        expect(transport.inner.closeCount, 1);
        expect(transport.clock.timers.single.isActive, isFalse);
      });
    });
  }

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

  test(
    'early OK and a write at the cutoff preserve both facts without success',
    () {
      fakeAsync((microtasks) {
        final h = _Harness(microtasks)..ready();
        final result = Outcome(sendData(h.session));
        microtasks.flushMicrotasks();
        final send = h.transport.writes.last;
        h.clock.nowAt = send.deadline.cutoff - const Duration(microseconds: 1);
        h.transport.input.add(Uint8List.fromList([0x00]));
        microtasks.flushMicrotasks();
        expect(result.done, isFalse);
        h.clock.nowAt = send.deadline.cutoff;
        h.completeWrite();
        final failure = result.error! as MeshCoreSessionCommandFailure;
        expect(failure.matchingResponseObserved, isTrue);
        expect(failure.localWriteCompleted, isTrue);
        expect(
          failure.sessionFailure.kind,
          MeshCoreSessionFailureKind.requestTimeout,
        );
        expect(h.transport.dispositions.last, (send.id, _unresolved));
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

// No transport-level guard or per-command deadline support.
final class _ExpiringTransport implements ExpiringCompanionTransport {
  final inner = FakeCompanionTransport();
  final clock = _ManualClock();
  final expiry = StateError('Access expired');

  MeshCoreSession connectReady(FakeAsync async, LinkEvidence evidence) {
    final session = MeshCoreSession(transport: this, evidence: evidence);
    final connected = Outcome(session.connect());
    async.flushMicrotasks();
    inner.receive(deviceInfo());
    async.flushMicrotasks();
    inner.receive(selfInfo());
    async.flushMicrotasks();
    expect(connected.value, isNotNull);
    return session;
  }

  @override
  CompanionAccessDeadline get accessDeadline =>
      (clock: clock, cutoff: epoch + second, error: expiry);
  @override
  Stream<Uint8List> get frames => inner.frames;
  @override
  Future<void> open() => inner.open();
  @override
  Future<void> sendFrame(Uint8List content) => inner.sendFrame(content);
  @override
  Future<void> close() => inner.close();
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
