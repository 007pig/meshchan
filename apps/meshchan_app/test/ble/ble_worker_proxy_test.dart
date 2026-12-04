import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_worker_proxy.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshcore_link/meshcore_link.dart';

void main() {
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
        throwsA(isA<BleBridgeTransportException>()),
      );
      final open = await fixture.nextOrdered<BleBridgeOpen>();
      fixture.attachment.controlReplies.send(
        BleBridgePeerRetired(runtime: open.runtime),
      );
      await opened;
      expect(fixture.retired, isTrue);
      expect(errors, hasLength(1));
      final close = await fixture.nextControl<BleBridgeClose>();
      fixture.replyRelease(close, BleBridgeReleaseFact.unknown, native: null);
      expect(await proxy.releaseObservation, BleBridgeReleaseFact.unknown);
      fixture.replyRelease(close, BleBridgeReleaseFact.released, native: null);
      await proxy.close();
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

  Future<BleWorkerProxy> proxy() async {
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

  @override
  Duration now() => current;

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
