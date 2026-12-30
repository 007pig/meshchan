import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_worker_proxy.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/device_fixture.dart' show fixtureDeviceInfo, fixtureSelfInfo;

void main() {
  test(
    'Proxy frame cancellation finishes before the matching bridge release',
    () async {
      final fixture = _Fixture();
      var created = 0, requested = 0, completed = 0, peak = 0;
      for (final attempt in [1, 2]) {
        final proxy = await fixture.proxy();
        final subscription = proxy.frames.listen(
          (_) => fail('Unexpected frame'),
        );
        created++;
        if (created - completed > peak) peak = created - completed;
        final open = await fixture.open(proxy);
        expect(open.attempt, attempt);
        requested++;
        await subscription.cancel();
        completed++;

        // The public subscription has settled. Its onCancel sends Close, but
        // only a matching root receipt can retire this transport.
        final close = await fixture.nextControl<BleBridgeClose>();
        expect(close.attempt, attempt);
        expect(fixture.bridge.activeAttempt, attempt);
        final closing = proxy.close();
        fixture.control.sendPort.send('barrier');
        expect(await fixture.nextControl<String>(), 'barrier');
        expect(fixture.bridge.activeAttempt, attempt);
        fixture.replyRelease(close, BleBridgeReleaseFact.released);
        await closing;
        expect(await proxy.releaseObservation, BleBridgeReleaseFact.released);
        expect(fixture.bridge.activeAttempt, isNull);
      }
      expect(
        (created, peak, requested, completed, created - completed),
        (2, 1, 2, 2, 0),
      );
    },
  );

  test('construction and close before Open send no attempt messages', () async {
    final fixture = _Fixture();
    final proxy = await fixture.proxy();
    fixture.ordered.sendPort.send('barrier');
    expect(await fixture.nextOrdered<String>(), 'barrier');
    final close = proxy.close();
    expect(proxy.close(), same(close));
    await close;
    expect(await proxy.releaseObservation, BleBridgeReleaseFact.released);
    fixture.control.sendPort.send('barrier');
    expect(await fixture.nextControl<String>(), 'barrier');
    await expectLater(
      proxy.open(),
      throwsA(isA<BleBridgeTransportException>()),
    );
    final next = await fixture.proxy();
    expect(next, isNot(same(proxy)));
    await next.close();
  });

  test('expired evidence blocks worker Open with its own failure', () async {
    final fixture = _Fixture();
    final evidenceCutoff = fixture.clock.now() + const Duration(seconds: 1);
    final proxy = await fixture.proxy(evidenceCutoff: evidenceCutoff);
    proxy.frames.listen((_) {});
    fixture.clock.current = evidenceCutoff;
    await expectLater(
      proxy.open(),
      throwsA(
        isA<BleBridgeTransportException>().having(
          (error) => error.failure,
          'failure',
          BleBridgeFailure.evidenceExpired,
        ),
      ),
    );
    fixture.ordered.sendPort.send('barrier');
    expect(await fixture.nextOrdered<String>(), 'barrier');
    expect(await proxy.releaseObservation, BleBridgeReleaseFact.released);
    await proxy.close();
  });

  test(
    'early and identical frames retain separate credit and wire bytes',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final frames = <Uint8List>[];
      proxy.frames.listen(frames.add);
      final open = await fixture.open(proxy, sendLimit: 174);
      await expectLater(
        proxy.sendFrame(Uint8List(176)),
        throwsA(isA<BleBridgeTransportException>()),
      );
      for (final length in [0, 177]) {
        await expectLater(
          proxy.sendFrame(Uint8List(length)),
          throwsA(isA<BleBridgeTransportException>()),
        );
      }
      final content = Uint8List(174)..last = 55;
      final sending = proxy.sendFrameBefore(
        content,
        deadline: fixture.deadline(CompanionDeadlineKind.request),
        commandId: 7,
      );
      content.last = 0;
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      expect(write.bytes.last, 55);
      final sizes = [1, 173, 174, 176, 176];
      for (final (index, size) in sizes.indexed) {
        final original = Uint8List(size)..last = 71;
        final frame = BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          sequence: index + 2,
          nativeGeneration: _native,
          frame: index + 1,
          bytes: original,
        );
        original.last = 0;
        open.replies.send(frame);
        final credit = await fixture.nextOrdered<BleBridgeFrameConsumed>();
        expect(credit.frame, index + 1);
        expect(frames.last, hasLength(size));
        expect(frames.last.last, 71);
      }
      expect(frames[3], orderedEquals(frames[4]));
      expect(fixture.settlements, isEmpty);
      open.replies.send(fixture.writeResult(open, write, sequence: 7));
      await sending;
      expect(fixture.settlements, isEmpty);
      proxy.commandSettled(7, CompanionCommandDisposition.response);
      final settled = await fixture.nextOrdered<BleBridgeWriteSettled>();
      expect(settled.write, write.write);
      expect(fixture.settlements, [
        (write.write, BlePathWriteDisposition.response),
      ]);
      await fixture.release(proxy);
    },
  );

  test(
    'pausing inside delivery closes independently without returning credit',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      late StreamSubscription<Uint8List> listener;
      final seen = <Uint8List>[];
      listener = proxy.frames.listen((bytes) {
        seen.add(bytes);
        listener.pause();
      });
      final open = await fixture.open(proxy);
      open.replies.send(
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          nativeGeneration: _native,
          sequence: 2,
          frame: 1,
          bytes: Uint8List.fromList([22]),
        ),
      );
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(seen.single, [22]);
      fixture.ordered.sendPort.send('barrier');
      expect(await fixture.nextOrdered<String>(), 'barrier');
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await proxy.close();
      await listener.cancel();
    },
  );

  test(
    'same-scope data fault independently closes and leaves unknown pending',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final terminal = Completer<Object>();
      proxy.frames.listen((_) {}, onError: terminal.complete);
      final open = await fixture.open(proxy);
      // A retired scope cannot affect the live attempt.
      open.replies.send(
        BleBridgeReady(
          runtime: open.runtime - 1,
          attempt: open.attempt,
          sequence: 2,
          nativeGeneration: _native,
          request: open.request,
          sendLimit: 176,
        ),
      );
      open.replies.send(
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          sequence: 3,
          nativeGeneration: _native,
          frame: 1,
          bytes: Uint8List(1),
        ),
      );
      expect(await terminal.future, isA<BleBridgeTransportException>());
      final close = await fixture.nextControl<BleBridgeClose>();
      final closing = proxy.close();
      var settled = false;
      unawaited(closing.then((_) => settled = true));
      fixture.replyRelease(close, BleBridgeReleaseFact.unknown);
      expect(await proxy.releaseObservation, BleBridgeReleaseFact.unknown);
      expect(settled, isFalse);
      fixture.replyRelease(
        close,
        BleBridgeReleaseFact.released,
        native: _native + 1,
      );
      fixture.attachment.controlReplies.send(
        BleBridgePeerRetired(runtime: open.runtime),
      );
      await fixture.retiredEvent.future;
      expect(settled, isFalse);
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await closing;
      expect(settled, isTrue);
      expect(await proxy.releaseObservation, BleBridgeReleaseFact.unknown);
    },
  );

  test(
    'retired attempt data and release cannot settle the next attempt',
    () async {
      final fixture = _Fixture();
      final first = await fixture.proxy();
      first.frames.listen((_) {});
      final oldOpen = await fixture.open(first);
      final firstClosing = first.close();
      final oldClose = await fixture.nextControl<BleBridgeClose>();
      fixture.replyRelease(oldClose, BleBridgeReleaseFact.released);
      await firstClosing;

      final second = await fixture.proxy();
      final frames = <Uint8List>[];
      final faults = <Object>[];
      second.frames.listen(frames.add, onError: faults.add);
      final open = await fixture.open(second);
      expect(open.attempt, oldOpen.attempt + 1);
      final sending = second.sendFrameBefore(
        Uint8List.fromList([7]),
        deadline: fixture.deadline(CompanionDeadlineKind.request),
        commandId: 1,
      );
      final write = await fixture.nextOrdered<BleBridgeWrite>();

      // Challenge every data variant at the current port. The old attempt ID
      // must lose even with the current runtime, generation, and next sequence.
      for (final message in [
        BleBridgeReady(
          runtime: open.runtime,
          attempt: oldOpen.attempt,
          sequence: 2,
          nativeGeneration: _native,
          request: open.request,
          sendLimit: 176,
        ),
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: oldOpen.attempt,
          sequence: 2,
          nativeGeneration: _native,
          frame: 1,
          bytes: Uint8List.fromList([88]),
        ),
        BleBridgeWriteResult(
          runtime: open.runtime,
          attempt: oldOpen.attempt,
          sequence: 2,
          nativeGeneration: _native,
          write: write.write,
        ),
        BleBridgeTerminal(
          runtime: open.runtime,
          attempt: oldOpen.attempt,
          sequence: 2,
          nativeGeneration: _native,
          failure: BleBridgeFailure.disconnected,
        ),
      ]) {
        open.replies.send(message);
      }
      for (final index in [1, 2]) {
        open.replies.send(
          BleBridgeFrame(
            runtime: open.runtime,
            attempt: open.attempt,
            sequence: index + 1,
            nativeGeneration: _native,
            frame: index,
            bytes: Uint8List.fromList([22]),
          ),
        );
        expect(
          (await fixture.nextOrdered<BleBridgeFrameConsumed>()).frame,
          index,
        );
      }
      expect(frames, [
        [22],
        [22],
      ]);
      expect(faults, isEmpty);
      expect(fixture.settlements, isEmpty);
      open.replies.send(fixture.writeResult(open, write, sequence: 4));
      await sending;
      expect(fixture.settlements, isEmpty);

      final closing = second.close();
      var closed = false;
      unawaited(closing.then((_) => closed = true));
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(close.write, write.write);
      close.reply.send(
        BleBridgeRelease(
          runtime: open.runtime,
          attempt: oldClose.attempt,
          request: close.request,
          nativeGeneration: _native,
          release: BleBridgeReleaseFact.released,
          submission: BleWriteSubmission.notSubmitted,
          write: close.write,
        ),
      );
      fixture.replyRelease(close, BleBridgeReleaseFact.unknown);
      expect(await second.releaseObservation, BleBridgeReleaseFact.unknown);
      expect(closed, isFalse);
      expect(fixture.bridge.activeAttempt, open.attempt);
      expect(fixture.settlements, isEmpty);
      fixture.replyRelease(
        close,
        BleBridgeReleaseFact.released,
        submission: BleWriteSubmission.submitted,
      );
      await closing;
      expect(fixture.settlements, [
        (write.write, BlePathWriteDisposition.uncertain),
      ]);
      expect(fixture.bridge.activeAttempt, isNull);
    },
  );

  for (final (label, sequence, frame) in [
    ('duplicate data sequence', 2, 2),
    ('skipped frame number', 3, 3),
  ]) {
    test('$label closes before a second frame or credit', () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final frames = <Uint8List>[];
      final terminal = Completer<Object>();
      proxy.frames.listen(frames.add, onError: terminal.complete);
      final open = await fixture.open(proxy);
      BleBridgeFrame data(int sequence, int frame) => BleBridgeFrame(
        runtime: open.runtime,
        attempt: open.attempt,
        nativeGeneration: _native,
        sequence: sequence,
        frame: frame,
        bytes: Uint8List.fromList([22]),
      );
      open.replies.send(data(2, 1));
      expect((await fixture.nextOrdered<BleBridgeFrameConsumed>()).frame, 1);
      open.replies.send(data(sequence, frame));
      expect(await terminal.future, _bridgeProtocolFault);
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(frames, [
        [22],
      ]);
      fixture.ordered.sendPort.send('barrier');
      expect(await fixture.nextOrdered<String>(), 'barrier');
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await proxy.close();
    });
  }

  test('wrong WriteResult ID cannot finish the current write', () async {
    final fixture = _Fixture();
    final proxy = await fixture.proxy();
    final terminal = Completer<Object>();
    proxy.frames.listen((_) {}, onError: terminal.complete);
    final open = await fixture.open(proxy);
    final failure = expectLater(
      proxy.sendFrame(Uint8List(1)),
      throwsA(_bridgeProtocolFault),
    );
    final write = await fixture.nextOrdered<BleBridgeWrite>();
    open.replies.send(
      BleBridgeWriteResult(
        runtime: write.runtime,
        attempt: write.attempt,
        nativeGeneration: _native,
        sequence: 2,
        write: write.write + 1,
      ),
    );
    await failure;
    expect(await terminal.future, _bridgeProtocolFault);
    final close = await fixture.nextControl<BleBridgeClose>();
    expect(close.attempt, open.attempt);
    expect(close.write, write.write);
    expect(fixture.settlements, isEmpty);
    fixture.replyRelease(
      close,
      BleBridgeReleaseFact.released,
      submission: BleWriteSubmission.submitted,
    );
    await proxy.close();
    expect(fixture.settlements, [
      (write.write, BlePathWriteDisposition.uncertain),
    ]);
  });

  test('worker refuses Ready delivered at the exact absolute cutoff', () async {
    final fixture = _Fixture();
    final proxy = await fixture.proxy();
    proxy.frames.listen((_) {});
    final cutoff = fixture.deadline(CompanionDeadlineKind.initialization);
    final failed = expectLater(
      proxy.openBefore(cutoff),
      throwsA(
        isA<CompanionDeadlineExpired>().having(
          (error) => error.kind,
          'kind',
          CompanionDeadlineKind.initialization,
        ),
      ),
    );
    final open = await fixture.nextOrdered<BleBridgeOpen>();
    expect(open.cutoff, cutoff.cutoff);
    fixture.clock.current = cutoff.cutoff;
    fixture.ready(open);
    await failed;
    final close = await fixture.nextControl<BleBridgeClose>();
    fixture.replyRelease(close, BleBridgeReleaseFact.released);
    await proxy.close();
  });

  test(
    'a capacity refusal before the first bridge write has no submission',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final evidence = LinkEvidence(exclusive: true);
      final session = MeshCoreSession(transport: proxy, evidence: evidence);
      final failed = expectLater(
        session.connect(),
        throwsA(
          isA<MeshCoreSessionFailure>().having(
            (e) => e.cause,
            'cause',
            isA<BleBridgeTransportException>().having(
              (e) => e.failure,
              'failure',
              BleBridgeFailure.capacity,
            ),
          ),
        ),
      );
      final open = await fixture.nextOrdered<BleBridgeOpen>();
      fixture.ready(open, sendLimit: 1);
      await failed;
      fixture.ordered.sendPort.send('barrier');
      expect(await fixture.nextOrdered<Object>(), 'barrier');
      expect(fixture.dispatches, isEmpty);
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(close.write, isNull);
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await session.close();
      expect(evidence.opens, 1);
      expect(evidence.submissions, 0);
      expect(evidence.unresolved, isEmpty);
      expect(
        evidence.commands.single.disposition,
        CommandDisposition.unsubmitted,
      );
      expect(evidence.commands.single.localWriteFailed, isFalse);
    },
  );

  test('Ready delivered at evidence expiry cannot start DEVICE_QUERY', () async {
    final fixture = _Fixture();
    final evidenceCutoff = fixture.clock.now() + const Duration(seconds: 1);
    final proxy = await fixture.proxy(evidenceCutoff: evidenceCutoff);
    final session = MeshCoreSession(transport: proxy, appName: 'Fixture');
    final connecting = session.connect().then<Object>(
      (info) => info,
      onError: (Object error) => error,
    );
    unawaited(connecting.then((_) => fixture.ordered.sendPort.send('settled')));
    final open = await fixture.nextOrdered<BleBridgeOpen>();
    expect(open.evidenceCutoff, evidenceCutoff);
    fixture.clock.current = evidenceCutoff;
    fixture.ready(open);
    // An incorrectly accepted Ready sends DEVICE_QUERY before Session settles.
    expect(await fixture.nextOrdered<Object>(), 'settled');
    expect(fixture.dispatches, isEmpty);
    expect(fixture.opens, 0);
    expect(
      await connecting,
      isA<MeshCoreSessionFailure>().having(
        (error) => error.cause,
        'cause',
        isA<BleBridgeTransportException>().having(
          (error) => error.failure,
          'failure',
          BleBridgeFailure.evidenceExpired,
        ),
      ),
    );
    final close = await fixture.nextControl<BleBridgeClose>();
    expect(close.write, isNull);
    fixture.replyRelease(close, BleBridgeReleaseFact.released);
    await session.close();
  });

  test(
    'a BLE reply at evidence expiry leaves the dispatched write uncertain',
    () async {
      final fixture = _Fixture();
      final cutoff = fixture.clock.now() + const Duration(seconds: 1);
      final proxy = await fixture.proxy(evidenceCutoff: cutoff);
      final received = Completer<Object>();
      proxy.frames.listen(received.complete, onError: received.complete);
      final open = await fixture.open(proxy);
      final sending = proxy.sendFrameBefore(
        Uint8List.fromList([0x16, 3]),
        deadline: fixture.deadline(CompanionDeadlineKind.request),
        commandId: 1,
      );
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      open.replies.send(fixture.writeResult(open, write));
      await sending;
      fixture.clock.current = cutoff;
      open.replies.send(
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          nativeGeneration: _native,
          sequence: 3,
          frame: 1,
          bytes: Uint8List.fromList([0]),
        ),
      );
      expect(
        await received.future,
        isA<BleBridgeTransportException>().having(
          (e) => e.failure,
          'failure',
          BleBridgeFailure.evidenceExpired,
        ),
      );
      await fixture.release(proxy);
      expect(fixture.settlements, [
        (write.write, BlePathWriteDisposition.uncertain),
      ]);
    },
  );

  for (final (expired, afterReceipt) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'SelfInfo precedes APP_START receipt expired=$expired afterReceipt=$afterReceipt',
      () async {
        final fixture = _Fixture();
        final cutoff = fixture.clock.now() + const Duration(seconds: 1);
        final proxy = await fixture.proxy(evidenceCutoff: cutoff);
        final evidence = LinkEvidence(exclusive: true);
        final session = MeshCoreSession(transport: proxy, evidence: evidence);
        final connecting = session.connect().then<Object>(
          (info) => info,
          onError: (Object error) => error,
        );
        final open = await fixture.nextOrdered<BleBridgeOpen>();
        fixture.ready(open);
        Future<void> reply(int frame, Uint8List bytes) async {
          open.replies.send(
            BleBridgeFrame(
              runtime: open.runtime,
              attempt: open.attempt,
              nativeGeneration: _native,
              sequence: frame * 2,
              frame: frame,
              bytes: bytes,
            ),
          );
          await fixture.nextOrdered<BleBridgeFrameConsumed>();
        }

        final query = await fixture.nextOrdered<BleBridgeWrite>();
        await reply(1, fixtureDeviceInfo());
        open.replies.send(fixture.writeResult(open, query, sequence: 3));
        await fixture.nextOrdered<BleBridgeWriteSettled>();
        final start = await fixture.nextOrdered<BleBridgeWrite>();
        await reply(2, fixtureSelfInfo());
        final command = evidence.commands.last;
        expect(command.responseObserved, isTrue);
        expect(command.localWriteCompleted, isFalse);
        fixture.clock.current = expired && !afterReceipt
            ? cutoff
            : cutoff - const Duration(microseconds: 1);
        // Let the proxy accept success, then expire before Session handles it.
        if (afterReceipt) fixture.clock.advanceAfterRead = cutoff;
        open.replies.send(fixture.writeResult(open, start, sequence: 5));
        final result = await connecting;
        final closing = session.close();
        final close = await fixture.nextControl<BleBridgeClose>();
        fixture.replyRelease(close, BleBridgeReleaseFact.released);
        await closing;
        expect(command.localWriteCompleted, isTrue);
        expect(command.localWriteFailed, isFalse);
        if (expired) {
          expect(
            result,
            isA<MeshCoreSessionFailure>().having(
              (e) => e.cause,
              'cause',
              isA<BleBridgeTransportException>().having(
                (e) => e.failure,
                'failure',
                BleBridgeFailure.evidenceExpired,
              ),
            ),
          );
          expect(command.disposition, CommandDisposition.unresolved);
          expect(fixture.settlements.last, (
            start.write,
            BlePathWriteDisposition.uncertain,
          ));
        } else {
          expect(result, isA<MeshCoreSessionInfo>());
          expect(command.disposition, CommandDisposition.response);
          expect(fixture.settlements.last, (
            start.write,
            BlePathWriteDisposition.response,
          ));
        }
      },
    );
  }

  for (final expired in [false, true]) {
    test('BLE ERR attribution after proxy delivery expired=$expired', () async {
      final fixture = _Fixture();
      final cutoff = fixture.clock.now() + const Duration(seconds: 1);
      final proxy = await fixture.proxy(evidenceCutoff: cutoff);
      final evidence = LinkEvidence(exclusive: true);
      final session = MeshCoreSession(transport: proxy, evidence: evidence);
      final connecting = session.connect().then<Object>(
        (info) => info,
        onError: (Object error) => error,
      );
      final open = await fixture.nextOrdered<BleBridgeOpen>();
      fixture.ready(open);
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      // The proxy accepts the frame just before expiry. Session receives it
      // synchronously, before a timer or microtask can run.
      fixture.clock.current = cutoff - const Duration(microseconds: 1);
      if (expired) fixture.clock.advanceOnRead = cutoff;
      open.replies.send(
        BleBridgeFrame(
          runtime: open.runtime,
          attempt: open.attempt,
          nativeGeneration: _native,
          sequence: 2,
          frame: 1,
          bytes: Uint8List.fromList([0x01, 4]),
        ),
      );
      final failure = await connecting as MeshCoreSessionFailure;
      final close = await fixture.nextControl<BleBridgeClose>();
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await session.close();
      final command = evidence.commands.single;
      expect(command.rejectionObserved, isTrue);
      if (expired) {
        expect(command.disposition, CommandDisposition.unresolved);
        expect(
          failure.cause,
          isA<BleBridgeTransportException>().having(
            (e) => e.failure,
            'failure',
            BleBridgeFailure.evidenceExpired,
          ),
        );
        expect(fixture.settlements.single, (
          write.write,
          BlePathWriteDisposition.uncertain,
        ));
      } else {
        expect(command.disposition, CommandDisposition.rejected);
        expect(failure.kind, MeshCoreSessionFailureKind.deviceRejected);
        expect(fixture.settlements.single, (
          write.write,
          BlePathWriteDisposition.response,
        ));
      }
    });
  }

  test('expired evidence fences the first worker Write after Ready', () async {
    final fixture = _Fixture();
    final evidenceCutoff = fixture.clock.now() + const Duration(seconds: 1);
    final proxy = await fixture.proxy(evidenceCutoff: evidenceCutoff);
    proxy.frames.listen((_) {});
    await fixture.open(proxy);
    fixture.clock.current = evidenceCutoff;

    final sending = proxy
        .sendFrame(
          encodeDeviceQuery(appTargetVersion: meshCoreSessionAppTargetVersion),
        )
        .then<Object?>((_) => null, onError: (Object error) => error);
    fixture.ordered.sendPort.send('barrier');
    expect(await fixture.nextOrdered<Object>(), 'barrier');
    expect(fixture.dispatches, isEmpty);
    expect(
      await sending,
      isA<BleBridgeTransportException>().having(
        (error) => error.failure,
        'failure',
        BleBridgeFailure.evidenceExpired,
      ),
    );
    final close = await fixture.nextControl<BleBridgeClose>();
    expect(close.write, isNull);
    fixture.replyRelease(close, BleBridgeReleaseFact.released);
    await proxy.close();
  });

  for (final expired in [false, true]) {
    test(
      'worker classifies OpenFailed ${expired ? 'at' : 'before'} the cutoff',
      () async {
        final fixture = _Fixture();
        final proxy = await fixture.proxy();
        proxy.frames.listen((_) {});
        final deadline = fixture.deadline(CompanionDeadlineKind.initialization);
        final opening = expectLater(
          proxy.openBefore(deadline),
          throwsA(
            expired
                ? isA<CompanionDeadlineExpired>().having(
                    (error) => error.kind,
                    'kind',
                    CompanionDeadlineKind.initialization,
                  )
                : isA<BleBridgeTransportException>().having(
                    (error) => error.failure,
                    'failure',
                    BleBridgeFailure.io,
                  ),
          ),
        );
        final open = await fixture.nextOrdered<BleBridgeOpen>();
        fixture.clock.current = expired
            ? deadline.cutoff
            : deadline.cutoff - const Duration(microseconds: 1);
        open.replies.send(
          BleBridgeOpenFailed(
            runtime: open.runtime,
            attempt: open.attempt,
            sequence: 1,
            nativeGeneration: _native,
            request: open.request,
            failure: BleBridgeFailure.io,
          ),
        );
        await opening;
        fixture.replyRelease(
          await fixture.nextControl<BleBridgeClose>(),
          BleBridgeReleaseFact.released,
        );
        await proxy.close();
      },
    );
  }

  for (final expired in [false, true]) {
    for (final terminal in [false, true]) {
      test(
        'a ${terminal ? 'terminal' : 'failed write result'} ${expired ? 'at' : 'before'} the write cutoff',
        () async {
          final fixture = _Fixture();
          final proxy = await fixture.proxy();
          proxy.frames.listen((_) {}, onError: (Object _) {});
          final open = await fixture.open(proxy);
          final deadline = fixture.deadline(CompanionDeadlineKind.request);
          final writing = expectLater(
            proxy.sendFrameBefore(
              Uint8List(1),
              deadline: deadline,
              commandId: 2,
            ),
            throwsA(
              expired
                  ? isA<CompanionDeadlineExpired>().having(
                      (error) => error.kind,
                      'kind',
                      CompanionDeadlineKind.request,
                    )
                  : terminal
                  ? isA<CompanionTransportDisconnected>()
                  : isA<BleBridgeTransportException>().having(
                      (error) => error.failure,
                      'failure',
                      BleBridgeFailure.io,
                    ),
            ),
          );
          final write = await fixture.nextOrdered<BleBridgeWrite>();
          fixture.clock.current = expired
              ? deadline.cutoff
              : deadline.cutoff - const Duration(microseconds: 1);
          open.replies.send(
            terminal
                ? BleBridgeTerminal(
                    runtime: open.runtime,
                    attempt: open.attempt,
                    sequence: 2,
                    nativeGeneration: _native,
                    failure: BleBridgeFailure.disconnected,
                  )
                : BleBridgeWriteResult(
                    runtime: open.runtime,
                    attempt: open.attempt,
                    sequence: 2,
                    nativeGeneration: _native,
                    write: write.write,
                    failure: BleBridgeFailure.io,
                  ),
          );
          await writing;
          final close = await fixture.nextControl<BleBridgeClose>();
          expect(close.write, write.write);
          fixture.replyRelease(
            close,
            BleBridgeReleaseFact.released,
            submission: BleWriteSubmission.submitted,
          );
          await proxy.close();
          expect(fixture.settlements, [
            (write.write, BlePathWriteDisposition.uncertain),
          ]);
        },
      );
    }
  }

  test(
    'late disconnect reports a response timeout after native write success',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final streamError = Completer<Object>();
      proxy.frames.listen((_) {}, onError: streamError.complete);
      final open = await fixture.open(proxy);
      final deadline = fixture.deadline(CompanionDeadlineKind.initialization);
      final writing = proxy.sendFrameBefore(
        Uint8List(1),
        deadline: deadline,
        commandId: 2,
      );
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      open.replies.send(fixture.writeResult(open, write));
      await writing;
      fixture.clock.current = deadline.cutoff;
      open.replies.send(
        BleBridgeTerminal(
          runtime: open.runtime,
          attempt: open.attempt,
          sequence: 3,
          nativeGeneration: _native,
          failure: BleBridgeFailure.disconnected,
        ),
      );
      expect(
        await streamError.future,
        isA<CompanionDeadlineExpired>().having(
          (error) => error.kind,
          'kind',
          CompanionDeadlineKind.initialization,
        ),
      );
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(close.write, write.write);
      fixture.replyRelease(
        close,
        BleBridgeReleaseFact.released,
        submission: BleWriteSubmission.submitted,
      );
      await proxy.close();
    },
  );

  test(
    'late WriteResult keeps the submitted command until close facts',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      proxy.frames.listen((_) {});
      final open = await fixture.open(proxy);
      final cutoff = fixture.deadline(CompanionDeadlineKind.request);
      final failed = expectLater(
        proxy.sendFrameBefore(Uint8List(1), deadline: cutoff, commandId: 2),
        throwsA(
          isA<CompanionDeadlineExpired>().having(
            (error) => error.kind,
            'kind',
            CompanionDeadlineKind.request,
          ),
        ),
      );
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      fixture.clock.current = cutoff.cutoff;
      open.replies.send(fixture.writeResult(open, write));
      await failed;
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(close.write, write.write);
      expect(fixture.settlements, isEmpty);
      fixture.replyRelease(
        close,
        BleBridgeReleaseFact.released,
        submission: BleWriteSubmission.submitted,
      );
      await proxy.close();
      expect(fixture.settlements, [
        (write.write, BlePathWriteDisposition.uncertain),
      ]);
    },
  );

  test(
    'an early matched rejection settles semantics before local write result',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      proxy.frames.listen((_) {});
      await fixture.open(proxy);
      final failed = expectLater(
        proxy.sendFrameBefore(
          Uint8List(1),
          deadline: fixture.deadline(CompanionDeadlineKind.request),
          commandId: 2,
        ),
        throwsA(isA<BleBridgeTransportException>()),
      );
      final write = await fixture.nextOrdered<BleBridgeWrite>();
      proxy.commandSettled(2, CompanionCommandDisposition.rejected);
      expect(
        (await fixture.nextOrdered<BleBridgeWriteSettled>()).write,
        write.write,
      );
      final closing = proxy.close();
      final close = await fixture.nextControl<BleBridgeClose>();
      expect(close.write, isNull);
      fixture.replyRelease(close, BleBridgeReleaseFact.released);
      await failed;
      await closing;
      expect(fixture.settlements, [
        (write.write, BlePathWriteDisposition.response),
      ]);
    },
  );

  test(
    'independent retirement ends waiters but still requires actual release',
    () async {
      final fixture = _Fixture();
      final proxy = await fixture.proxy();
      final errors = <Object>[];
      proxy.frames.listen((_) {}, onError: errors.add);
      final opened = expectLater(
        proxy.open(),
        throwsA(
          isA<BleBridgeTransportException>().having(
            (error) => error.failure,
            'failure',
            BleBridgeFailure.bridgeRetired,
          ),
        ),
      );
      final open = await fixture.nextOrdered<BleBridgeOpen>();
      fixture.attachment.controlReplies.send(
        BleBridgePeerRetired(runtime: open.runtime),
      );
      await opened;
      expect(fixture.retired, isTrue);
      expect(errors, hasLength(1));
      final close = await fixture.nextControl<BleBridgeClose>();
      // Earlier-generation success and duplicate retirement precede the
      // matching unknown receipt on this same control lane.
      close.reply.send(
        BleBridgeRelease(
          runtime: close.runtime - 1,
          attempt: close.attempt,
          request: close.request,
          nativeGeneration: null,
          write: close.write,
          release: BleBridgeReleaseFact.released,
          submission: BleWriteSubmission.unknown,
        ),
      );
      close.reply.send(BleBridgePeerRetired(runtime: close.runtime));
      fixture.replyRelease(close, BleBridgeReleaseFact.unknown, native: null);
      expect(await proxy.releaseObservation, BleBridgeReleaseFact.unknown);
      expect(fixture.bridge.activeAttempt, close.attempt);
      expect(errors, hasLength(1));
      fixture.replyRelease(close, BleBridgeReleaseFact.released, native: null);
      await proxy.close();
      expect(fixture.bridge.activeAttempt, isNull);
    },
  );

  test('intentional Close sends the first shutdown identity', () async {
    final fixture = _Fixture();
    final proxy = await fixture.proxy();
    proxy.frames.listen((_) {});
    await fixture.open(proxy);
    fixture.bridge.markShutdown(17);
    fixture.bridge.markShutdown(18);
    final closing = proxy.close();
    final close = await fixture.nextControl<BleBridgeClose>();
    expect(close.shutdown, 17);
    fixture.replyRelease(close, BleBridgeReleaseFact.released);
    await closing;
  });

  test(
    'ordinary Cancel only marks its attempt and does not fence another',
    () async {
      final fixture = _Fixture();
      final first = await fixture.proxy();
      first.frames.listen((_) {});
      await fixture.open(first);
      fixture.bridge.markCancellation(29);
      final closing = first.close();
      final canceled = await fixture.nextControl<BleBridgeClose>();
      expect(canceled.shutdown, 29);
      fixture.replyRelease(canceled, BleBridgeReleaseFact.released);
      await closing;

      final second = await fixture.proxy();
      second.frames.listen((_) {});
      await fixture.open(second);
      final secondClosing = second.close();
      final ordinary = await fixture.nextControl<BleBridgeClose>();
      expect(ordinary.attempt, isNot(canceled.attempt));
      expect(ordinary.shutdown, isNull);
      fixture.replyRelease(ordinary, BleBridgeReleaseFact.released);
      await secondClosing;
    },
  );
}

const _runtime = 8;
const _native = 43;
final _bridgeProtocolFault = isA<BleBridgeTransportException>().having(
  (error) => error.failure,
  'failure',
  BleBridgeFailure.protocol,
);

final class _Fixture {
  _Fixture() {
    bridge = BleWorkerBridge(
      endpoint: BleBridgeEndpoint(
        runtime: _runtime,
        ordered: ordered.sendPort,
        control: control.sendPort,
      ),
      clock: clock,
      onPeerRetired: () {
        retired = true;
        retiredEvent.complete();
      },
    );
    addTearDown(() {
      bridge.dispose();
      ordered.close();
      control.close();
    });
  }

  final ordered = ReceivePort(), control = ReceivePort();
  late final _ordered = StreamIterator<Object?>(ordered);
  late final _control = StreamIterator<Object?>(control);
  final clock = _Clock();
  late final BleWorkerBridge bridge;
  late BleBridgeAttach attachment;
  final dispatches = <int>[];
  int opens = 0;
  final settlements = <(int, BlePathWriteDisposition)>[];
  final retiredEvent = Completer<void>();
  bool retired = false;
  int _lease = 0;

  Future<T> nextOrdered<T>() async {
    expect(await _ordered.moveNext(), isTrue);
    expect(_ordered.current, isA<T>());
    return _ordered.current as T;
  }

  Future<T> nextControl<T>() async {
    expect(await _control.moveNext(), isTrue);
    expect(_control.current, isA<T>());
    return _control.current as T;
  }

  Future<BleWorkerProxy> proxy({Duration? evidenceCutoff}) async {
    if (_lease == 0) attachment = await nextOrdered<BleBridgeAttach>();
    final lease = ++_lease;
    final target = BleTarget(selectionId: 'private-test-selection');
    final scope = BleBridgeScope(
      runtime: _runtime,
      lease: lease,
      start: lease,
      kind: BleBridgeStartKind.check,
      preflight: lease,
    );
    final cutoff = clock.now() + const Duration(seconds: 5);
    final prepared = bridge.preflight(
      scope: scope,
      target: target,
      cutoff: cutoff,
    );
    final preflight = await nextOrdered<BleBridgePreflight>();
    preflight.reply.send(
      BleBridgePreflightResult(
        scope: scope,
        grant: BleBridgeGrant(
          scope: scope,
          target: target,
          path: 19,
          cutoff: cutoff,
        ),
      ),
    );
    final grant = await prepared;
    bridge.commit(grant);
    expect((await nextOrdered<BleBridgeCommit>()).scope, scope);
    return bridge.createTransport(
      grant,
      evidenceCutoff:
          evidenceCutoff ?? clock.now() + const Duration(minutes: 1),
      onOpened: () => opens++,
      onWriteDispatched: dispatches.add,
      onWriteSettled: (write, fact) => settlements.add((write, fact)),
    );
  }

  CompanionDeadline deadline(CompanionDeadlineKind kind) =>
      CompanionDeadline(clock.now() + const Duration(seconds: 27), kind);

  Future<BleBridgeOpen> open(
    BleWorkerProxy proxy, {
    int sendLimit = 176,
  }) async {
    final cutoff = deadline(CompanionDeadlineKind.initialization);
    final opening = proxy.openBefore(cutoff);
    final open = await nextOrdered<BleBridgeOpen>();
    expect(open.cutoff, cutoff.cutoff);
    ready(open, sendLimit: sendLimit);
    await opening;
    return open;
  }

  void ready(BleBridgeOpen open, {int sendLimit = 176}) {
    open.replies.send(
      BleBridgeReady(
        runtime: open.runtime,
        attempt: open.attempt,
        sequence: 1,
        nativeGeneration: _native,
        request: open.request,
        sendLimit: sendLimit,
      ),
    );
  }

  BleBridgeWriteResult writeResult(
    BleBridgeOpen open,
    BleBridgeWrite write, {
    int sequence = 2,
  }) => BleBridgeWriteResult(
    runtime: open.runtime,
    attempt: open.attempt,
    sequence: sequence,
    nativeGeneration: _native,
    write: write.write,
  );

  void replyRelease(
    BleBridgeClose close,
    BleBridgeReleaseFact fact, {
    int? native = _native,
    BleWriteSubmission submission = BleWriteSubmission.unknown,
  }) {
    close.reply.send(
      BleBridgeRelease(
        runtime: close.runtime,
        attempt: close.attempt,
        request: close.request,
        nativeGeneration: native,
        release: fact,
        submission: submission,
        write: close.write,
      ),
    );
  }

  Future<void> release(BleWorkerProxy proxy) async {
    final closing = proxy.close();
    final close = await nextControl<BleBridgeClose>();
    replyRelease(close, BleBridgeReleaseFact.released);
    await closing;
  }
}

// Port delivery and advancement of now are independent of Timer callbacks.
final class _Clock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 100);
  Duration? advanceAfterRead;
  Duration? advanceOnRead;

  @override
  Duration now() {
    final reading = current;
    if (advanceOnRead case final cutoff?) {
      advanceOnRead = null;
      current = cutoff;
    }
    if (advanceAfterRead case final cutoff?) {
      advanceAfterRead = null;
      scheduleMicrotask(() => current = cutoff);
    }
    return reading;
  }

  @override
  Timer schedule(Duration delay, void Function() callback) => _DormantTimer();
}

final class _DormantTimer implements Timer {
  @override
  bool isActive = true;
  @override
  int get tick => 0;
  @override
  void cancel() => isActive = false;
}
