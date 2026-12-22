import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:test/test.dart';

import 'support/controlled_tcp.dart';
import 'support/session_test_support.dart';
import 'support/tcp_loopback.dart';
import 'support/tcp_ownership_fixture.dart';

const _ok = [0x00];
const _err = [0x01, 0x04];

TypeMatcher<MeshCoreSessionCommandFailure> _commandFailure(
  MeshCoreSessionFailureKind kind,
) => isA<MeshCoreSessionCommandFailure>()
    .having((error) => error.dispatched, 'dispatched', isTrue)
    .having((error) => error.localWriteCompleted, 'write accepted', isTrue)
    .having((error) => error.sessionFailure.kind, 'kind', kind);

Matcher _event(
  OwnershipPhase phase,
  Owner owner, {
  Owner? destination,
  int? opcode,
}) => predicate<OwnershipEvent>(
  (event) =>
      event.phase == phase &&
      event.source == owner &&
      (destination == null || event.destination == destination) &&
      (opcode == null || event.opcode == opcode),
  '${phase.name} from ${owner.name} to ${destination?.name} for opcode $opcode',
);

void main() {
  test(
    'fixture teardown closes the loopback while Session release is pending',
    () async {
      const watchdog = Duration(seconds: 8);
      final endpoint = await OwnedTcpLoopback.bind();
      addTearDown(() => endpoint.close().timeout(watchdog));
      final target = endpoint.target;
      final client = await Socket.connect(
        target.host,
        target.port,
        timeout: watchdog,
      );
      addTearDown(client.destroy);
      final clientEof = client.drain<void>();
      clientEof.ignore();
      final peer = await endpoint.accept().timeout(watchdog);
      final nextAccept = endpoint.accept();
      nextAccept.ignore();
      final sessionReleased = Completer<void>();
      addTearDown(sessionReleased.complete);

      await expectLater(
        closeOwnershipFixture(endpoint, [
          sessionReleased.future,
        ], sessionTimeout: Duration.zero).timeout(watchdog),
        throwsA(
          isA<TimeoutException>().having(
            (error) => error.duration,
            'Session teardown timeout',
            Duration.zero,
          ),
        ),
      );

      expect(sessionReleased.isCompleted, isFalse);
      await clientEof.timeout(watchdog);
      await expectLater(nextAccept.timeout(watchdog), throwsStateError);
      await expectLater(peer.disconnected, throwsStateError);
    },
  );

  group('1. A reply generated after B replaces A', () {
    for (final reject in [false, true]) {
      for (final isolated in [true, false]) {
        test(
          '${reject ? 'ERR' : 'OK'} with a ${isolated ? 'bound' : 'current'} reply destination',
          () async {
            final fixture = await TcpOwnershipFixture.bind();
            final a = await fixture.open(Owner.a);
            await fixture.initialize(a);
            final old = await dispatchSend(fixture, a);
            expect(old.result.done, isFalse);
            expect(fixture.isQuiescent, isFalse);

            // Replacement while A is still connected does not finish A's
            // remote command. Model the old writer being retired after B's
            // connection is accepted and before the old reply is produced.
            final b = await fixture.open(Owner.b);
            await fixture.settle(a);
            await expectLater(
              old.sending,
              throwsA(_commandFailure(MeshCoreSessionFailureKind.canceled)),
            );
            await fixture.initialize(b);
            final fresh = await dispatchSend(fixture, b);
            expect(fresh.result.done, isFalse);
            await fixture.respond(
              old.work,
              reject ? _err : _ok,
              destination: isolated ? Owner.a : fixture.currentClient,
            );

            expect(
              fixture.audit,
              containsAllInOrder([
                _event(OwnershipPhase.dispatched, Owner.a, opcode: 0x3e),
                _event(OwnershipPhase.accepted, Owner.b),
                _event(OwnershipPhase.peerDisconnected, Owner.a),
                _event(OwnershipPhase.dispatched, Owner.b, opcode: 0x3e),
                _event(
                  OwnershipPhase.generated,
                  Owner.a,
                  opcode: reject ? 0x01 : 0x00,
                ),
                _event(
                  OwnershipPhase.enqueued,
                  Owner.a,
                  destination: isolated ? Owner.a : Owner.b,
                ),
                _event(
                  isolated ? OwnershipPhase.discarded : OwnershipPhase.written,
                  Owner.a,
                  destination: isolated ? Owner.a : Owner.b,
                ),
              ]),
            );
            expect(
              fixture.replyVerdict(Owner.b),
              isolated
                  ? OwnershipVerdict.qualified
                  : OwnershipVerdict.unconfirmed,
            );

            if (isolated) {
              await fixture.fence(b);
              expect(fresh.result.done, isFalse);
              await fixture.respond(fresh.work, _ok);
              expect(await fresh.sending, isA<OkResponse>());
            } else if (reject) {
              await expectLater(
                fresh.sending,
                throwsA(
                  _commandFailure(MeshCoreSessionFailureKind.deviceRejected)
                      .having(
                        (error) => error.sessionFailure.deviceErrorCode,
                        'ERR code',
                        4,
                      ),
                ),
              );
              await fixture.settle(b);
              // B's genuine reply had not been produced at rejection.
              await fixture.respond(fresh.work, _ok);
            } else {
              expect(await fresh.sending, isA<OkResponse>());
              // The genuine reply is now merely an observation. The result
              // that completed with A's OK remains unconfirmed.
              final genuine = fixture.observeUnassociated(b, 0x00);
              await fixture.respond(fresh.work, _ok);
              await genuine;
            }
            if (!reject || isolated) await fixture.settle(b);
            expect(fixture.isQuiescent, isTrue);
            final prior = a.session.evidence!.commands.last;
            final next = b.session.evidence!.commands.last;
            expect(prior.disposition, CommandDisposition.unresolved);
            expect(prior.responseObserved || prior.rejectionObserved, isFalse);
            expect(next.responseObserved || next.rejectionObserved, isTrue);
            expect(next.attributable, isFalse);
            expect(next.disposition, CommandDisposition.unresolved);
            expect(a.peer.receivedFrames, hasLength(3));
            expect(b.peer.receivedFrames, hasLength(3));
          },
        );
      }
    }

    for (final pendingOpcode in [0x16, 0x01]) {
      for (final isolated in [true, false]) {
        test(
          'old ERR while B waits for ${pendingOpcode == 0x16 ? 'DEVICE_INFO' : 'SELF_INFO'} with ${isolated ? 'bound' : 'current'} routing',
          () async {
            final fixture = await TcpOwnershipFixture.bind();
            final a = await fixture.open(Owner.a);
            await fixture.initialize(a);
            final old = await dispatchSend(fixture, a);
            await fixture.settle(a);

            final b = await fixture.open(Owner.b);
            final query = await fixture.command(b, 0x16);
            if (pendingOpcode == 0x01) {
              await fixture.respond(query, deviceInfo());
            }
            final pending = pendingOpcode == 0x16
                ? query
                : await fixture.command(b, 0x01);
            final initialized = Outcome(b.ready);
            await fixture.respond(
              old.work,
              _err,
              destination: isolated ? Owner.a : fixture.currentClient,
            );
            final response = pendingOpcode == 0x16 ? deviceInfo() : selfInfo();

            if (isolated) {
              await fixture.fence(b);
              expect(initialized.done, isFalse);
              expect(b.session.state, MeshCoreSessionState.initializing);
              await fixture.respond(pending, response);
              if (pendingOpcode == 0x16) {
                await fixture.respond(
                  await fixture.command(b, 0x01),
                  selfInfo(),
                );
              }
              expect(await b.ready, isA<MeshCoreSessionInfo>());
              await fixture.settle(b);
            } else {
              await expectLater(
                b.ready,
                throwsA(
                  isA<MeshCoreSessionFailure>()
                      .having(
                        (error) => error.kind,
                        'kind',
                        MeshCoreSessionFailureKind.deviceRejected,
                      )
                      .having(
                        (error) => error.stage,
                        'stage',
                        MeshCoreSessionState.initializing,
                      )
                      .having(
                        (error) => error.commandOpcode,
                        'pending command',
                        pendingOpcode,
                      )
                      .having(
                        (error) => error.expectedResponseOpcode,
                        'expected response',
                        pendingOpcode == 0x16 ? 0x0d : 0x05,
                      )
                      .having((error) => error.deviceErrorCode, 'ERR code', 4),
                ),
              );
              await fixture.settle(b);
              await fixture.respond(pending, response);
            }
            expect(
              fixture.replyVerdict(Owner.b),
              isolated
                  ? OwnershipVerdict.qualified
                  : OwnershipVerdict.unconfirmed,
            );
            expect(
              fixture.audit,
              containsAllInOrder([
                _event(
                  OwnershipPhase.dispatched,
                  Owner.b,
                  opcode: pendingOpcode,
                ),
                _event(OwnershipPhase.generated, Owner.a, opcode: 0x01),
                _event(
                  OwnershipPhase.generated,
                  Owner.b,
                  opcode: response.first,
                ),
              ]),
            );
          },
        );
      }
    }
  });

  group('2. A reply already queued when B replaces A', () {
    for (final initialInput in [false, true]) {
      for (final isolated in [true, false]) {
        test(
          '${isolated ? 'retired' : 'carried'} queue before B ${initialInput ? 'first response' : 'send result'}',
          () async {
            final fixture = await TcpOwnershipFixture.bind();
            final a = await fixture.open(Owner.a);
            await fixture.initialize(a);
            final old = await dispatchSend(fixture, a);
            final queued = fixture.generate(old.work, _ok);
            fixture.enqueue(queued, Owner.a);
            expect(old.result.done, isFalse);
            expect(fixture.isQuiescent, isFalse);

            final b = await fixture.open(Owner.b);
            await fixture.settle(a);
            final destination = isolated ? null : fixture.currentClient;
            if (initialInput) {
              final query = await fixture.command(b, 0x16);
              final initialized = Outcome(b.ready);
              final seen = isolated
                  ? null
                  : fixture.observeUnassociated(b, 0x00);
              await fixture.write(queued, replaceDestination: destination);
              if (seen != null) await seen;
              await fixture.fence(b);
              expect(initialized.done, isFalse);
              await fixture.respond(query, deviceInfo());
              await fixture.respond(await fixture.command(b, 0x01), selfInfo());
              await b.ready;
            } else {
              await fixture.initialize(b);
              final fresh = await dispatchSend(fixture, b);
              await fixture.write(queued, replaceDestination: destination);
              if (isolated) {
                await fixture.fence(b);
                expect(fresh.result.done, isFalse);
                await fixture.respond(fresh.work, _ok);
                await fresh.sending;
              } else {
                expect(await fresh.sending, isA<OkResponse>());
                // Only the server trace reveals that the matched OK was queued
                // before B even connected.
                final genuine = fixture.observeUnassociated(b, 0x00);
                await fixture.respond(fresh.work, _ok);
                await genuine;
              }
            }
            expect(
              fixture.replyVerdict(Owner.b),
              isolated
                  ? OwnershipVerdict.qualified
                  : OwnershipVerdict.unconfirmed,
            );
            expect(
              fixture.audit,
              containsAllInOrder([
                _event(OwnershipPhase.generated, Owner.a, opcode: 0x00),
                _event(
                  OwnershipPhase.enqueued,
                  Owner.a,
                  destination: Owner.a,
                  opcode: 0x00,
                ),
                _event(OwnershipPhase.accepted, Owner.b),
                _event(
                  isolated ? OwnershipPhase.discarded : OwnershipPhase.written,
                  Owner.a,
                  destination: isolated ? Owner.a : Owner.b,
                  opcode: 0x00,
                ),
              ]),
            );
            await fixture.settle(b);
          },
        );
      }
    }
  });

  group('3. Check followed by a new diagnostic attempt', () {
    for (final quiet in [true, false]) {
      test(
        quiet
            ? 'independently quiescent handoff'
            : 'local close with deferred Check output',
        () async {
          final fixture = await TcpOwnershipFixture.bind();
          final a = await fixture.open(Owner.a);
          await fixture.initialize(a);
          // An unsafe fixture still has a delayed duplicate of Check's
          // SELF_INFO, even though Check itself completed successfully.
          final deferred = quiet ? null : fixture.beginWork(Owner.a, 0x01);
          await fixture.settle(a);
          expect(fixture.isQuiescent, quiet);

          final b = await fixture.open(Owner.b);
          await fixture.respond(await fixture.command(b, 0x16), deviceInfo());
          final start = await fixture.command(b, 0x01);
          if (deferred != null) {
            await fixture.respond(
              deferred,
              selfInfo(name: 'check-fixture'),
              destination: fixture.currentClient,
            );
            expect((await b.ready).selfInfo.nodeName, 'check-fixture');
            final ownInfo = fixture.observeUnassociated(b, 0x05);
            await fixture.respond(start, selfInfo(name: 'diagnostic-fixture'));
            await ownInfo;
          } else {
            await fixture.respond(start, selfInfo(name: 'diagnostic-fixture'));
            expect((await b.ready).selfInfo.nodeName, 'diagnostic-fixture');
          }

          final binary = Uint8List.fromList([0, 0x80, 0xff]);
          final outgoing = await dispatchSend(fixture, b, payload: binary);
          await fixture.respond(outgoing.work, _ok);
          expect(await outgoing.sending, isA<OkResponse>());
          final read = b.session.readNextMessage();
          read.ignore();
          await fixture.respond(
            await fixture.command(b, 0x0a),
            datagram(binary),
          );
          expect((await read as ChannelDataResponse).payload, binary);
          await fixture.settle(b);
          expect(a.peer.receivedFrames.map((frame) => frame.first), [
            0x16,
            0x01,
          ]);
          expect(b.peer.receivedFrames.map((frame) => frame.first), [
            0x16,
            0x01,
            0x3e,
            0x0a,
          ]);
          expect(
            fixture.audit,
            containsAllInOrder([
              _event(
                OwnershipPhase.written,
                Owner.a,
                destination: Owner.a,
                opcode: 0x05,
              ),
              _event(OwnershipPhase.localRelease, Owner.a),
              _event(OwnershipPhase.peerDisconnected, Owner.a),
              _event(OwnershipPhase.accepted, Owner.b),
            ]),
          );
          expect(
            fixture.replyVerdict(Owner.b),
            quiet ? OwnershipVerdict.qualified : OwnershipVerdict.unconfirmed,
          );
          expect(fixture.isQuiescent, isTrue);
        },
      );
    }
  });

  group('4. Manual retry after a stopped attempt', () {
    for (final timeout in [false, true]) {
      for (final isolated in [true, false]) {
        test(
          '${timeout ? 'timeout' : 'cancel'} with ${isolated ? 'enforced ownership' : 'only local cleanup'}',
          () async {
            final fixture = await TcpOwnershipFixture.bind();
            final a = await fixture.open(Owner.a, sendTimeout: heldSendTimeout);
            await fixture.initialize(a);
            final old = sendWithHeldDeadline(a.session);
            final oldWork = await fixture.command(a, 0x3e);
            final timer = await old.timer;
            expect(timer.isActive, isTrue);
            if (timeout) timer.release();
            await fixture.settle(a);
            await expectLater(
              old.sending,
              throwsA(
                _commandFailure(
                  timeout
                      ? MeshCoreSessionFailureKind.requestTimeout
                      : MeshCoreSessionFailureKind.canceled,
                ),
              ),
            );
            expect(timer.isActive, isFalse);
            expect(fixture.isQuiescent, isFalse);
            expect(fixture.endpoint.peers, hasLength(1));

            final waitForRemote = isolated && timeout;
            final retry = waitForRemote
                ? fixture.openAfterQuiescence(Owner.b)
                : fixture.open(Owner.b);
            retry.ignore();
            if (waitForRemote) {
              expect(fixture.currentClient, Owner.a);
              expect(fixture.endpoint.peers, hasLength(1));
              await fixture.respond(oldWork, _ok);
            }
            final b = await retry;
            await fixture.initialize(b);
            final fresh = await dispatchSend(fixture, b);

            if (!waitForRemote) {
              await fixture.respond(
                oldWork,
                _ok,
                destination: isolated ? Owner.a : fixture.currentClient,
              );
            }
            if (isolated) {
              await fixture.fence(b);
              expect(fresh.result.done, isFalse);
              await fixture.respond(fresh.work, _ok);
              expect(await fresh.sending, isA<OkResponse>());
            } else {
              expect(await fresh.sending, isA<OkResponse>());
              final genuine = fixture.observeUnassociated(b, 0x00);
              await fixture.respond(fresh.work, _ok);
              await genuine;
            }
            await fixture.settle(b);
            expect(
              fixture.replyVerdict(Owner.b),
              isolated
                  ? OwnershipVerdict.qualified
                  : OwnershipVerdict.unconfirmed,
            );
            expect(a.peer.receivedFrames, hasLength(3));
            expect(b.peer.receivedFrames, hasLength(3));
            expect(fixture.endpoint.peers, hasLength(2));
            expect(
              fixture.audit,
              containsAllInOrder([
                _event(OwnershipPhase.peerDisconnected, Owner.a),
                if (waitForRemote) _event(OwnershipPhase.discarded, Owner.a),
                _event(OwnershipPhase.accepted, Owner.b),
                if (!waitForRemote)
                  _event(OwnershipPhase.generated, Owner.a, opcode: 0x00),
              ]),
            );
          },
        );
      }
    }
  });

  group('5. Another interface with a local reception lease', () {
    for (final isolated in [true, false]) {
      test(isolated ? 'partitioned inbox' : 'other interface consumes shared inbox', () async {
        final fixture = await TcpOwnershipFixture.bind();
        final b = await fixture.open(Owner.b);
        await fixture.initialize(b);
        final reception = b.session.createReception(
          duration: const Duration(seconds: 5),
          maxEntries: 1,
        );
        final entries = <CompanionResponse>[];
        final listener = reception.entries.listen(entries.add);
        addTearDown(() => listener.cancel().timeout(ownershipTeardownTimeout));
        await reception.start();
        final read = await fixture.command(b, 0x0a);
        await expectLater(b.session.readNextMessage(), throwsStateError);

        // Source labels live in fixture instrumentation. Both interfaces
        // consume ordinary Companion entries and use separate queue ownership.
        final ours = datagram([0, 0x80, 0xff]);
        final other = datagram([1, 2, 3]);
        fixture.putInbox(Owner.b, ours);
        fixture.putInbox(Owner.otherInterface, other);
        final externallyConsumed = fixture.takeInbox(
          Owner.otherInterface,
          sharedQueue: isolated ? null : Owner.b,
        );
        expect(externallyConsumed, isolated ? other : ours);
        await fixture.respond(read, fixture.takeInbox(Owner.b));
        await fixture.fence(b);
        final received = await reception.stop();
        expect(received.dispatchedReads, 1);
        expect(received.completedReads, 1);
        expect(received.publishedEntries, isolated ? 1 : 0);
        if (isolated) {
          expect((entries.single as ChannelDataResponse).payload, [
            0,
            0x80,
            0xff,
          ]);
        } else {
          expect(entries, isEmpty);
        }
        await listener.cancel();
        await fixture.settle(b);
        expect(
          fixture.inboxVerdict(Owner.b),
          isolated ? OwnershipVerdict.qualified : OwnershipVerdict.unconfirmed,
        );
        expect(
          fixture.audit,
          contains(
            _event(
              OwnershipPhase.inboxConsumed,
              Owner.otherInterface,
              destination: isolated ? Owner.otherInterface : Owner.b,
              opcode: 0x1b,
            ),
          ),
        );
        expect(b.peer.receivedFrames.map((frame) => frame.first), [
          0x16,
          0x01,
          0x0a,
        ]);
      });
    }
  });

  group('6. Old local events remain with their own attempt', () {
    for (final safeAdmission in [true, false]) {
      test(
        safeAdmission
            ? 'fixture admission waits through a late socket close'
            : 'early admission leaves the old release unconfirmed',
        () async {
          final fixture = await TcpOwnershipFixture.bind();
          final old = ControlledTcp(target: fixture.endpoint.target);
          final a = MeshCoreSession(transport: old.transport);
          final lateClose = Completer<void>();
          final cancelRequested = Completer<void>();
          final closeStarted = Completer<void>();
          old.onCancel = cancelRequested.complete;
          old.socket.onClose = () {
            closeStarted.complete();
            return lateClose.future;
          };
          addTearDown(() async {
            if (!old.task.isCompleted) old.provideTask();
            if (!old.socketResult.isCompleted) old.provideSocket();
            if (!lateClose.isCompleted) lateClose.complete();
            try {
              await a.close().timeout(ownershipTeardownTimeout);
            } finally {
              old.socket.finish();
            }
          });

          final oldOpen = a.connect();
          oldOpen.ignore();
          final closing = a.close();
          final released = Outcome(closing);
          await expectLater(
            oldOpen,
            throwsA(
              isA<MeshCoreSessionFailure>().having(
                (failure) => failure.kind,
                'kind',
                MeshCoreSessionFailureKind.canceled,
              ),
            ),
          );
          expect(released.done, isFalse);

          final next = safeAdmission
              ? closing.then((_) => fixture.open(Owner.b))
              : fixture.open(Owner.b);
          final admission = next.then(
            (attempt) => (attempt: attempt, oldReleased: released.done),
          );
          admission.ignore();
          OwnershipAttempt? earlyAttempt;
          CompanionWork? earlyQuery;
          if (!safeAdmission) {
            earlyAttempt = (await admission).attempt;
            earlyQuery = await fixture.command(earlyAttempt, 0x16);
            expect(released.done, isFalse);
          }

          old.provideTask();
          await cancelRequested.future;
          expect(released.done, isFalse);
          old.provideSocket();
          await closeStarted.future;
          expect(released.done, isFalse);
          expect(old.socket.listenCalls, 0);
          old.socket.event(RawSocketEvent.write);
          old.socket.input(peerFrame(deviceInfo(model: 'old-local-socket')));
          if (earlyAttempt != null) {
            final ready = Outcome(earlyAttempt.ready);
            await fixture.fence(earlyAttempt);
            expect(ready.done, isFalse);
          } else {
            expect(fixture.endpoint.peers, isEmpty);
          }

          lateClose.complete();
          await closing;
          expect(old.cancelCalls, 1);
          expect(old.socket.closeCalls, 1);
          expect(old.socket.writes, isEmpty);
          expect(old.socket.reads, isEmpty);
          expect(old.calls, hasLength(1));

          final admitted = await admission;
          final b = admitted.attempt;
          final query = earlyQuery ?? await fixture.command(b, 0x16);
          await fixture.respond(query, deviceInfo(model: 'own-B'));
          await fixture.respond(await fixture.command(b, 0x01), selfInfo());
          expect((await b.ready).deviceInfo.hardwareModel, 'own-B');
          await fixture.settle(b);

          // An early B has correct local state, but cannot be used as proof of
          // closed A. Only the fixture's release-aware admission can assert it.
          final verdict = admitted.oldReleased
              ? OwnershipVerdict.qualified
              : OwnershipVerdict.unconfirmed;
          expect(
            verdict,
            safeAdmission
                ? OwnershipVerdict.qualified
                : OwnershipVerdict.unconfirmed,
          );
        },
      );
    }

    test(
      'stale write, timer, and subscription settlement cannot affect B',
      () async {
        final fixture = await TcpOwnershipFixture.bind();
        final old = ControlledTcp(target: fixture.endpoint.target);
        final a = MeshCoreSession(
          transport: old.transport,
          sendTimeout: heldSendTimeout,
        );
        final cancelStarted = Completer<void>();
        final cancelReader = Completer<void>();
        old.socket.onCancel = () {
          cancelStarted.complete();
          return cancelReader.future;
        };
        addTearDown(() async {
          if (!cancelReader.isCompleted) cancelReader.complete();
          try {
            await a.close().timeout(ownershipTeardownTimeout);
          } finally {
            old.socket.finish();
          }
        });

        final initializing = a.events.firstWhere(
          (event) =>
              event is MeshCoreSessionStateChanged &&
              event.state == MeshCoreSessionState.initializing,
        );
        initializing.ignore();
        final connected = a.connect();
        connected.ignore();
        old.provideTask();
        old.provideSocket();
        await initializing;
        expect(old.socket.writes.single[3], 0x16);

        final appStartWaiting = Completer<void>();
        old.socket.onWriteInterest = (armed) {
          if (armed) appStartWaiting.complete();
        };
        old.socket.writeSizes.add(0);
        old.socket.input(peerFrame(deviceInfo()));
        await appStartWaiting.future;
        expect(old.socket.writes.last[3], 0x01);
        old.socket.writable();
        old.socket.input(peerFrame(selfInfo()));
        await connected;

        final pendingWrite = Completer<void>();
        old.socket.onWriteInterest = (armed) {
          if (armed) pendingWrite.complete();
        };
        old.socket.writeSizes.add(1);
        final pending = sendWithHeldDeadline(a);
        final timer = await pending.timer;
        await pendingWrite.future;
        final oldWrites = old.socket.writes.length;
        final closing = a.close();
        final released = Outcome(closing);
        await cancelStarted.future;
        expect(released.done, isFalse);
        expect(timer.isActive, isFalse);
        await expectLater(
          pending.sending,
          throwsA(
            isA<MeshCoreSessionCommandFailure>()
                .having(
                  (error) => error.localWriteCompleted,
                  'A write complete',
                  isFalse,
                )
                .having(
                  (error) => error.sessionFailure.kind,
                  'kind',
                  MeshCoreSessionFailureKind.canceled,
                ),
          ),
        );

        // B has independent socket and Session ownership. A real App gate's
        // decision to wait is exercised by the preceding fixtures instead.
        final b = await fixture.open(Owner.b);
        await fixture.initialize(b);
        final fresh = await dispatchSend(fixture, b);
        old.socket.event(RawSocketEvent.write);
        old.socket.input(peerFrame(_err));
        timer.replayCanceledCallback();
        await fixture.fence(b);
        expect(fresh.result.done, isFalse);
        expect(old.socket.writes, hasLength(oldWrites));
        expect(released.done, isFalse);

        cancelReader.complete();
        await closing;
        expect(old.socket.closeCalls, 1);
        expect(old.socket.cancelCalls, 1);
        await fixture.respond(fresh.work, _ok);
        expect(await fresh.sending, isA<OkResponse>());
        await fixture.settle(b);
      },
    );
  });
}
