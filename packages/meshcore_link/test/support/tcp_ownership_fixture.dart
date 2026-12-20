import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:test/test.dart';

import 'session_test_support.dart';
import 'tcp_loopback.dart';

const ownershipTeardownTimeout = Duration(seconds: 8);

enum Owner { a, b, otherInterface }

enum OwnershipPhase {
  accepted,
  dispatched,
  generated,
  enqueued,
  written,
  discarded,
  peerDisconnected,
  localRelease,
  inboxConsumed,
}

typedef OwnershipEvent = ({
  OwnershipPhase phase,
  Owner source,
  Owner? destination,
  int? opcode,
});

enum OwnershipVerdict { qualified, unconfirmed }

final class OwnershipAttempt {
  OwnershipAttempt(this.owner, this.session, this.peer, this.ready);

  final Owner owner;
  final MeshCoreSession session;
  final LoopbackPeer peer;
  final Future<MeshCoreSessionInfo> ready;
}

final class CompanionWork {
  CompanionWork._(this.owner, this.opcode);

  final Owner owner;
  final int opcode;
}

final class QueuedReply {
  QueuedReply._(this.work, this.content);

  final CompanionWork work;
  final List<int> content;
  Owner? _destination;
}

final class TcpOwnershipFixture {
  TcpOwnershipFixture._(this.endpoint);

  static Future<TcpOwnershipFixture> bind() async {
    final fixture = TcpOwnershipFixture._(await OwnedTcpLoopback.bind());
    addTearDown(fixture._close);
    return fixture;
  }

  final OwnedTcpLoopback endpoint;
  final _factory = createCompanionTransportFactory(appCompletionQueries: false);
  final _sessions = <MeshCoreSession>[];
  final _attempts = <Owner, OwnershipAttempt>{};
  final _released = <Owner>{};
  final _running = <CompanionWork>{};
  final _unwritten = <QueuedReply>{};
  final audit = <OwnershipEvent>[];
  final _inboxes = <Owner, Queue<List<int>>>{};
  Completer<void>? _quiescent;

  Owner? currentClient;
  bool get isQuiescent => _running.isEmpty && _unwritten.isEmpty;

  Future<OwnershipAttempt> open(Owner owner, {Duration? sendTimeout}) async {
    final session = MeshCoreSession(
      transport: _factory(endpoint.target),
      evidence: LinkEvidence(),
      sendTimeout: sendTimeout,
    );
    _sessions.add(session);
    final ready = session.connect();
    // Tests intentionally invalidate some attempts before awaiting readiness.
    unawaited(ready.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    final peer = await endpoint.accept();
    final attempt = OwnershipAttempt(owner, session, peer, ready);
    _attempts[owner] = attempt;
    currentClient = owner;
    _record(OwnershipPhase.accepted, owner);
    return attempt;
  }

  Future<OwnershipAttempt> openAfterQuiescence(Owner owner) async {
    if (!isQuiescent) await (_quiescent ??= Completer<void>()).future;
    return open(owner);
  }

  Future<CompanionWork> command(OwnershipAttempt attempt, int opcode) async {
    final frame = await attempt.peer.nextFrame();
    expect(frame.first, opcode);
    return beginWork(attempt.owner, opcode);
  }

  CompanionWork beginWork(Owner owner, int opcode) {
    final work = CompanionWork._(owner, opcode);
    _running.add(work);
    _record(OwnershipPhase.dispatched, owner, opcode: opcode);
    return work;
  }

  QueuedReply generate(CompanionWork work, List<int> content) {
    expect(
      _running.remove(work),
      isTrue,
      reason: 'Work must still be running.',
    );
    final reply = QueuedReply._(work, List.unmodifiable(content));
    _unwritten.add(reply);
    _record(OwnershipPhase.generated, work.owner, opcode: content.first);
    return reply;
  }

  void enqueue(QueuedReply reply, Owner destination) {
    expect(_unwritten.contains(reply), isTrue);
    expect(reply._destination, isNull);
    reply._destination = destination;
    _record(
      OwnershipPhase.enqueued,
      reply.work.owner,
      destination: destination,
      opcode: reply.content.first,
    );
  }

  Future<void> write(QueuedReply reply, {Owner? replaceDestination}) async {
    final queuedFor = reply._destination!;
    final destination = replaceDestination ?? queuedFor;
    final attempt = _attempts[destination];
    expect(_unwritten.contains(reply), isTrue);
    if (attempt != null && !_released.contains(destination)) {
      await attempt.peer.reply(reply.content);
      _record(
        OwnershipPhase.written,
        reply.work.owner,
        destination: destination,
        opcode: reply.content.first,
      );
    } else {
      _record(
        OwnershipPhase.discarded,
        reply.work.owner,
        destination: destination,
        opcode: reply.content.first,
      );
    }
    _unwritten.remove(reply);
    if (isQuiescent) {
      _quiescent?.complete();
      _quiescent = null;
    }
  }

  Future<void> respond(
    CompanionWork work,
    List<int> content, {
    Owner? destination,
  }) async {
    final reply = generate(work, content);
    enqueue(reply, destination ?? work.owner);
    await write(reply);
  }

  Future<void> initialize(OwnershipAttempt attempt) async {
    final query = await command(attempt, 0x16);
    await respond(query, deviceInfo());
    final start = await command(attempt, 0x01);
    await respond(start, selfInfo());
    await attempt.ready;
  }

  Future<void> settle(OwnershipAttempt attempt) async {
    await attempt.session.close();
    expect(attempt.session.cleanupFailures, isEmpty);
    _released.add(attempt.owner);
    _record(OwnershipPhase.localRelease, attempt.owner);
    await attempt.peer.disconnected;
    _record(OwnershipPhase.peerDisconnected, attempt.owner);
  }

  Future<void> fence(OwnershipAttempt attempt) async {
    // This ordinary unhandled response carries no origin or correlation data.
    // Its Session observation proves that earlier bytes sent to B were read.
    const opcode = 0xfa;
    final seen = observeUnassociated(attempt, opcode);
    await attempt.peer.reply([opcode]);
    await seen;
  }

  Future<MeshCoreSessionEvent> observeUnassociated(
    OwnershipAttempt attempt,
    int opcode,
  ) {
    final seen = attempt.session.events.firstWhere(
      (event) =>
          event is MeshCoreSessionUnassociatedResponse &&
          event.opcode == opcode,
    );
    seen.ignore();
    return seen;
  }

  void putInbox(Owner queue, List<int> entry) {
    (_inboxes[queue] ??= Queue<List<int>>()).add(List.unmodifiable(entry));
  }

  List<int> takeInbox(Owner owner, {Owner? sharedQueue}) {
    final queue = sharedQueue ?? owner;
    final entries = _inboxes[queue];
    if (entries == null || entries.isEmpty) return [0x0a];
    final entry = entries.removeFirst();
    _record(
      OwnershipPhase.inboxConsumed,
      owner,
      destination: queue,
      opcode: entry.first,
    );
    return entry;
  }

  OwnershipVerdict replyVerdict(Owner owner) {
    final hasForeignReply = audit.any(
      (event) =>
          event.phase == OwnershipPhase.written &&
          event.destination == owner &&
          event.source != owner,
    );
    return hasForeignReply
        ? OwnershipVerdict.unconfirmed
        : OwnershipVerdict.qualified;
  }

  OwnershipVerdict inboxVerdict(Owner owner) {
    final hasForeignConsumption = audit.any(
      (event) =>
          event.phase == OwnershipPhase.inboxConsumed &&
          event.destination == owner &&
          event.source != owner,
    );
    return hasForeignConsumption
        ? OwnershipVerdict.unconfirmed
        : OwnershipVerdict.qualified;
  }

  void _record(
    OwnershipPhase phase,
    Owner source, {
    Owner? destination,
    int? opcode,
  }) => audit.add((
    phase: phase,
    source: source,
    destination: destination,
    opcode: opcode,
  ));

  Future<void> _close() => closeOwnershipFixture(
    endpoint,
    _sessions.map((session) => session.close()),
  );
}

Future<void> closeOwnershipFixture(
  OwnedTcpLoopback endpoint,
  Iterable<Future<void>> sessionCloses, {
  Duration sessionTimeout = ownershipTeardownTimeout,
}) async {
  try {
    // Fail teardown if release stalls, but still dispose the owned endpoint.
    await Future.wait(sessionCloses).timeout(sessionTimeout);
  } finally {
    await endpoint.close().timeout(ownershipTeardownTimeout);
  }
}

final class HeldRequestTimer implements Timer {
  HeldRequestTimer(this._callback);

  final void Function() _callback;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  void release() {
    expect(isActive, isTrue);
    _active = false;
    _tick++;
    _callback();
  }

  /// Inject a stale callback to exercise Session's attempt-local token after
  /// cancellation. A canceled real Timer would suppress this callback.
  void replayCanceledCallback() {
    expect(isActive, isFalse);
    _callback();
  }

  @override
  void cancel() => _active = false;
}

const heldSendTimeout = Duration(hours: 1);

({Future<OkResponse> sending, Future<HeldRequestTimer> timer})
sendWithHeldDeadline(MeshCoreSession session) {
  final scheduled = Completer<HeldRequestTimer>();
  final sending = runZoned(
    () => sendData(session),
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) {
        if (duration != heldSendTimeout) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = HeldRequestTimer(zone.bindCallbackGuarded(callback));
        scheduled.complete(timer);
        return timer;
      },
    ),
  );
  sending.ignore();
  return (sending: sending, timer: scheduled.future);
}

Future<
  ({CompanionWork work, Future<OkResponse> sending, Outcome<OkResponse> result})
>
dispatchSend(
  TcpOwnershipFixture fixture,
  OwnershipAttempt attempt, {
  Uint8List? payload,
}) async {
  final sending = sendData(attempt.session, payload: payload);
  final result = Outcome(sending);
  final work = await fixture.command(attempt, 0x3e);
  return (work: work, sending: sending, result: result);
}
