import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';

import '../runtime/ble_command_path.dart';
import 'ble_backend.dart' show BleWriteSubmission;
import 'ble_bridge_protocol.dart';

/// The worker's passive bridge attachment and control observer. A transport
/// itself gets an ordered receiving port only when Open is dispatched.
final class BleWorkerBridge {
  BleWorkerBridge({
    required this.endpoint,
    required this.onPeerRetired,
    this.clock = const ProcessCompanionDeadlineClock(),
  }) {
    _control.listen(_receiveControl);
    endpoint.ordered.send(
      BleBridgeAttach(
        runtime: endpoint.runtime,
        controlReplies: _control.sendPort,
      ),
    );
  }

  final BleBridgeEndpoint endpoint;
  final void Function() onPeerRetired;
  final CompanionDeadlineClock clock;
  final _control = ReceivePort('BLE worker control');
  _WorkerPreflight? _preflight;
  BleBridgeGrant? _approved, _committed;
  BleWorkerProxy? _opened;
  int _lastAttempt = 0;
  int? _shutdown;
  bool _peerRetired = false, _disposed = false, _quarantined = false;

  int? get activeAttempt => _opened?._attempt;

  Future<BleBridgeGrant> preflight({
    required BleBridgeScope scope,
    required BleTarget target,
    required Duration cutoff,
  }) {
    if (_peerRetired ||
        _disposed ||
        _quarantined ||
        _shutdown != null ||
        scope.runtime != endpoint.runtime) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.unavailable),
      );
    }
    if (clock.now() >= cutoff) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.expired),
      );
    }
    if (_opened != null ||
        _preflight != null ||
        _approved != null ||
        _committed != null) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.protocol),
      );
    }
    final pending = _preflight = _WorkerPreflight(scope, target, cutoff);
    endpoint.ordered.send(
      BleBridgePreflight(
        scope: scope,
        target: target,
        cutoff: cutoff,
        reply: _control.sendPort,
      ),
    );
    return pending.result.future;
  }

  void retirePreflight(BleBridgeScope scope) {
    final pending = _preflight;
    if (pending?.scope == scope) {
      _preflight = null;
      pending!.result.completeError(
        const BleBridgeTransportException(BleBridgeFailure.closed),
      );
    }
    if (_approved?.scope == scope) _approved = null;
    if (_committed?.scope == scope) _committed = null;
    if (!_disposed && scope.runtime == endpoint.runtime) {
      endpoint.ordered.send(BleBridgeRetirePreflight(scope: scope));
    }
  }

  void commit(BleBridgeGrant grant) {
    final now = clock.now();
    if (now >= grant.cutoff) {
      throw const BleBridgeTransportException(BleBridgeFailure.expired);
    }
    if (_peerRetired ||
        _disposed ||
        _quarantined ||
        _shutdown != null ||
        !identical(grant, _approved)) {
      throw const BleBridgeTransportException(BleBridgeFailure.stale);
    }
    _approved = null;
    _committed = grant;
    endpoint.ordered.send(BleBridgeCommit(scope: grant.scope, acceptedAt: now));
  }

  BleWorkerProxy createTransport(
    BleBridgeGrant grant, {
    required Duration evidenceCutoff,
    required void Function() onOpened,
    required void Function(int write) onWriteDispatched,
    required void Function(int write, BlePathWriteDisposition disposition)
    onWriteSettled,
    void Function(BleBridgeReleaseFact)? onRelease,
  }) {
    if (_peerRetired ||
        _disposed ||
        _quarantined ||
        _shutdown != null ||
        !identical(grant, _committed) ||
        _opened != null) {
      throw const BleBridgeTransportException(BleBridgeFailure.stale);
    }
    _committed = null;
    return BleWorkerProxy._(
      this,
      grant,
      ++_lastAttempt,
      evidenceCutoff,
      onOpened,
      onWriteDispatched,
      onWriteSettled,
      onRelease,
    );
  }

  /// Record the identity before cancellation can synchronously initiate Close.
  void markShutdown(int identity) => _shutdown ??= identity;

  /// Records a user Cancel on the currently owned attempt only. The caller
  /// first validates its business handle under the current DeviceGate lease.
  void markCancellation(int identity) {
    _opened?._cancellation ??= identity;
  }

  void _receiveControl(Object? message) {
    switch (message) {
      case BleBridgePeerRetired(runtime: final runtime)
          when runtime == endpoint.runtime && !_peerRetired:
        const retirement = BleBridgeTransportException(
          BleBridgeFailure.bridgeRetired,
        );
        _peerRetired = true;
        final pending = _preflight;
        _preflight = null;
        pending?.result.completeError(retirement);
        _approved = _committed = null;
        _opened?._fail(retirement);
        onPeerRetired();
      case BleBridgePreflightResult():
        _receivePreflight(message);
      case BleBridgeRelease(runtime: final runtime)
          when runtime == endpoint.runtime:
        _opened?._receiveRelease(message);
      default:
        break;
    }
  }

  void _receivePreflight(BleBridgePreflightResult message) {
    final pending = _preflight;
    if (pending == null || pending.scope != message.scope) return;
    _preflight = null;
    final grant = message.grant;
    final failure = message.failure;
    if (clock.now() >= pending.cutoff) {
      pending.result.completeError(
        const BleBridgeTransportException(BleBridgeFailure.expired),
      );
    } else if (grant == null && failure != null) {
      pending.result.completeError(BleBridgeTransportException(failure));
    } else if (grant == null ||
        failure != null ||
        grant.scope != pending.scope ||
        grant.target != pending.target ||
        grant.cutoff != pending.cutoff ||
        grant.path < 0) {
      pending.result.completeError(
        const BleBridgeTransportException(BleBridgeFailure.protocol),
      );
    } else {
      _approved = grant;
      pending.result.complete(grant);
    }
  }

  /// Called after the worker's device and storage barriers have settled.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final pending = _preflight;
    _preflight = null;
    pending?.result.completeError(
      const BleBridgeTransportException(BleBridgeFailure.closed),
    );
    _approved = _committed = null;
    _control.close();
  }
}

final class _WorkerPreflight {
  _WorkerPreflight(this.scope, this.target, this.cutoff);

  final BleBridgeScope scope;
  final BleTarget target;
  final Duration cutoff;
  final result = Completer<BleBridgeGrant>();
}

/// A single-use Companion transport attached to one authorized worker lease.
final class BleWorkerProxy
    implements
        DeadlineCompanionTransport,
        ExpiringCompanionTransport,
        EvidenceTransport {
  LinkEvidence? _evidence;

  @override
  void bindEvidence(LinkEvidence evidence) {
    _evidence = evidence;
    // The proxy can still refuse a Session request before bridge handoff.
    evidence.deferredDispatch = true;
  }

  BleWorkerProxy._(
    this._peer,
    this._grant,
    this._attempt,
    this._evidenceCutoff,
    this._onOpened,
    this._onWriteDispatched,
    this._onWriteSettled,
    this._onRelease,
  ) {
    _frames = StreamController<Uint8List>(
      sync: true,
      onListen: () => _listening = true,
      onPause: () => _fail(
        const BleBridgeTransportException(BleBridgeFailure.protocol),
        notifySubscriber: false,
      ),
      onCancel: () {
        _listening = false;
        close().ignore();
      },
    );
  }

  static const _frameLimit = 176;
  static const _openRequest = 1;
  static const _closeRequest = 2;
  final BleWorkerBridge _peer;
  final BleBridgeGrant _grant;
  final int _attempt;
  int get attempt => _attempt;
  int? get nativeGeneration => _nativeGeneration;
  final Duration _evidenceCutoff;
  final void Function() _onOpened;
  final void Function(int write) _onWriteDispatched;
  final void Function(int write, BlePathWriteDisposition disposition)
  _onWriteSettled;
  final void Function(BleBridgeReleaseFact)? _onRelease;
  late final StreamController<Uint8List> _frames;
  final _streamRetired = Completer<void>();
  final _releaseObservation = Completer<BleBridgeReleaseFact>();
  BleBridgeReleaseFact? _lastReleaseFact;
  Completer<void>? _closeResult;
  ReceivePort? _dataReplies;
  _OpenWaiter? _opening;
  _ProxyWrite? _command;
  int? _nativeGeneration, _sendLimit, _queriedWrite, _cancellation;
  int _lastOutgoing = 0, _lastIncoming = 0, _lastFrame = 0, _lastWrite = 0;
  int _lastCommand = 0;
  bool _listening = false, _finalReleaseAccepted = false;
  Timer? _releaseTimer;

  int get _runtime => _grant.scope.runtime;
  bool get _closing => _closeResult != null;
  int? get _closeIdentity => _cancellation ?? _peer._shutdown;

  @override
  CompanionDeadlineClock get deadlineClock => _peer.clock;

  @override
  CompanionAccessDeadline get accessDeadline => (
    clock: deadlineClock,
    cutoff: _evidenceCutoff,
    error: const BleBridgeTransportException(BleBridgeFailure.evidenceExpired),
  );

  @override
  Stream<Uint8List> get frames => _frames.stream;

  Future<BleBridgeReleaseFact> get releaseObservation =>
      _releaseObservation.future;

  @override
  Future<void> open() => openBefore(
    CompanionDeadline(
      deadlineClock.now() + const Duration(seconds: 15),
      CompanionDeadlineKind.initialization,
    ),
  );

  @override
  Future<void> openBefore(CompanionDeadline deadline) {
    if (_closing ||
        !_listening ||
        _dataReplies != null ||
        _peer._opened != null ||
        _peer._peerRetired ||
        _peer._disposed ||
        _peer._quarantined ||
        _peer._shutdown != null ||
        deadline.kind != CompanionDeadlineKind.initialization) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.protocol),
      );
    }
    final now = deadlineClock.now();
    if (now >= deadline.cutoff) {
      close().ignore();
      return Future.error(CompanionDeadlineExpired(deadline.kind));
    }
    if (now >= _evidenceCutoff) {
      close().ignore();
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.evidenceExpired),
      );
    }
    final pending = _opening = _OpenWaiter(deadline);
    final replies = _dataReplies = ReceivePort('BLE attempt data');
    _peer._opened = this;
    replies.listen(_receiveData);
    _evidence?.opens++;
    _peer.endpoint.ordered.send(
      BleBridgeOpen(
        grant: _grant,
        attempt: _attempt,
        request: _openRequest,
        sequence: ++_lastOutgoing,
        cutoff: deadline.cutoff,
        evidenceCutoff: _evidenceCutoff,
        replies: replies.sendPort,
      ),
    );
    _scheduleExpiry(pending);
    return pending.result.future;
  }

  @override
  Future<void> sendFrame(Uint8List content) => sendFrameBefore(
    content,
    deadline: CompanionDeadline(
      deadlineClock.now() + const Duration(seconds: 5),
      CompanionDeadlineKind.request,
    ),
    commandId: _lastCommand + 1,
  );

  @override
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  }) {
    final sendLimit = _sendLimit;
    if (_closing ||
        sendLimit == null ||
        _peer._shutdown != null ||
        _command != null ||
        commandId <= _lastCommand) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.protocol),
      );
    }
    if (content.isEmpty ||
        content.length > _frameLimit ||
        content.length > sendLimit) {
      return Future.error(
        const BleBridgeTransportException(BleBridgeFailure.capacity),
      );
    }
    final now = deadlineClock.now();
    if (now >= deadline.cutoff) {
      close().ignore();
      return Future.error(CompanionDeadlineExpired(deadline.kind));
    }
    if (now >= _evidenceCutoff) {
      close().ignore();
      return Future.error(_transportError(BleBridgeFailure.evidenceExpired));
    }
    _lastCommand = commandId;
    final pending = _command = _ProxyWrite(
      deadline,
      commandId,
      ++_lastWrite,
      _evidence?.current,
    );
    final message = BleBridgeWrite(
      runtime: _runtime,
      attempt: _attempt,
      nativeGeneration: _nativeGeneration!,
      sequence: ++_lastOutgoing,
      write: pending.write,
      cutoff: deadline.cutoff,
      timeout: _wireTimeout(deadline.kind),
      bytes: content,
    );
    // The DeviceGate can only become available after this command has either
    // semantically settled or been reconciled with the actual Release.
    pending.fact?.dispatch();
    _onWriteDispatched(pending.write);
    _peer.endpoint.ordered.send(message);
    _scheduleExpiry(pending);
    return pending.result.future;
  }

  @override
  void commandSettled(int commandId, CompanionCommandDisposition disposition) {
    final command = _command;
    if (command == null ||
        command.commandId != commandId ||
        command.semanticResponse) {
      return;
    }
    if (disposition == CompanionCommandDisposition.unresolved) return;
    if (_closing) return;
    command.semanticResponse = true;
    if (command.result.isCompleted) _command = null;
    _onWriteSettled(command.write, BlePathWriteDisposition.response);
    _peer.endpoint.ordered.send(
      BleBridgeWriteSettled(
        runtime: _runtime,
        attempt: _attempt,
        nativeGeneration: _nativeGeneration!,
        sequence: ++_lastOutgoing,
        write: command.write,
      ),
    );
  }

  void _scheduleExpiry(_DeadlineWaiter pending) {
    final cutoff = pending.deadline.cutoff;
    pending.timer = deadlineClock.schedule(cutoff - deadlineClock.now(), () {
      if (_closing || pending.result.isCompleted) return;
      if (deadlineClock.now() < cutoff) {
        _scheduleExpiry(pending);
      } else {
        _expire(pending);
      }
    });
  }

  void _receiveData(Object? message) {
    if (_closing) return;
    if (message is! BleBridgeData) {
      _protocolFailure();
      return;
    }
    if (message.runtime != _runtime || message.attempt != _attempt) return;
    final generation = message.nativeGeneration;
    if (message.sequence != _lastIncoming + 1 ||
        (_nativeGeneration != null &&
            message.nativeGeneration != _nativeGeneration) ||
        (generation != null && generation <= 0)) {
      _protocolFailure();
      return;
    }
    _lastIncoming = message.sequence;
    switch (message) {
      case BleBridgeReady():
        _receiveReady(message);
      case BleBridgeOpenFailed():
        _receiveOpenFailed(message);
      case BleBridgeFrame():
        _receiveFrame(message);
      case BleBridgeWriteResult():
        _receiveWriteResult(message);
      case BleBridgeTerminal():
        _nativeGeneration ??= message.nativeGeneration;
        final shutdown = message.shutdown;
        if (shutdown != null && shutdown != _closeIdentity) {
          _protocolFailure();
        } else if (_command case final pending?
            when shutdown == null &&
                !pending.semanticResponse &&
                deadlineClock.now() >= pending.deadline.cutoff) {
          _expire(pending);
        } else {
          _fail(
            _transportError(
              message.failure,
              stage: message.stage,
              authenticationFailed: message.authenticationFailed,
            ),
            notifySubscriber: shutdown == null,
          );
        }
    }
  }

  void _receiveReady(BleBridgeReady message) {
    final pending = _opening;
    if (pending == null ||
        message.request != _openRequest ||
        message.nativeGeneration == null ||
        message.sendLimit < 1 ||
        message.sendLimit > _frameLimit) {
      _protocolFailure();
      return;
    }
    _nativeGeneration = message.nativeGeneration;
    final now = deadlineClock.now();
    if (now >= pending.deadline.cutoff) {
      _expire(pending);
      return;
    }
    if (now >= _evidenceCutoff) {
      _fail(
        _transportError(BleBridgeFailure.evidenceExpired),
        notifySubscriber: false,
      );
      return;
    }
    _opening = null;
    _sendLimit = message.sendLimit;
    pending.timer?.cancel();
    _onOpened();
    pending.result.complete();
  }

  void _receiveOpenFailed(BleBridgeOpenFailed message) {
    final pending = _opening;
    if (pending == null || message.request != _openRequest) {
      _protocolFailure();
      return;
    }
    _nativeGeneration = message.nativeGeneration;
    if (message.failure == BleBridgeFailure.expired ||
        deadlineClock.now() >= pending.deadline.cutoff) {
      _expire(pending);
    } else {
      _fail(
        _transportError(
          message.failure,
          stage: message.stage,
          authenticationFailed: message.authenticationFailed,
        ),
        notifySubscriber: false,
      );
    }
  }

  void _receiveFrame(BleBridgeFrame message) {
    if (!_listening ||
        _sendLimit == null ||
        message.frame != _lastFrame + 1 ||
        message.bytes.isEmpty ||
        message.bytes.length > _frameLimit) {
      _protocolFailure();
      return;
    }
    // Check at delivery, after any delay in the root-to-worker queue.
    if (deadlineClock.now() >= _evidenceCutoff) {
      _fail(_transportError(BleBridgeFailure.evidenceExpired));
      return;
    }
    _lastFrame = message.frame;
    // A synchronous stream with an active subscriber delivers in this call.
    // If the subscriber pauses or cancels in its callback, Close fences all
    // future delivery and retires the root's credit without waiting for it.
    _frames.add(message.bytes);
    if (_closing) return;
    _peer.endpoint.ordered.send(
      BleBridgeFrameConsumed(
        runtime: _runtime,
        attempt: _attempt,
        nativeGeneration: _nativeGeneration!,
        sequence: ++_lastOutgoing,
        frame: message.frame,
      ),
    );
  }

  void _receiveWriteResult(BleBridgeWriteResult message) {
    final pending = _command;
    if (_sendLimit == null ||
        pending == null ||
        pending.write != message.write ||
        pending.result.isCompleted) {
      _protocolFailure();
      return;
    }
    final timeout = message.timeout;
    if (timeout != null) {
      if (message.failure != BleBridgeFailure.expired ||
          timeout != _wireTimeout(pending.deadline.kind)) {
        _protocolFailure();
      } else {
        _expire(pending);
      }
      return;
    }
    if (message.failure == BleBridgeFailure.expired) {
      _protocolFailure();
      return;
    }
    // A successful local write remains a fact even when its receipt is too
    // late to settle the command.
    if (message.failure == null) pending.fact?.written();
    final now = deadlineClock.now();
    if (now >= pending.deadline.cutoff) {
      _expire(pending);
    } else if (message.failure case final failure?) {
      _fail(
        _transportError(failure, stage: message.stage),
        notifySubscriber: false,
      );
    } else if (now >= _evidenceCutoff) {
      // A cached reply can settle the command as soon as this receipt succeeds.
      _fail(
        _transportError(BleBridgeFailure.evidenceExpired),
        notifySubscriber: false,
      );
    } else {
      pending.timer?.cancel();
      pending.result.complete();
      if (pending.semanticResponse) _command = null;
    }
  }

  void _expire(_DeadlineWaiter pending) => _fail(
    CompanionDeadlineExpired(pending.deadline.kind),
    // A native write may have succeeded while the Session still awaits its
    // response. Deliver the timeout on the stream if the waiter is settled.
    notifySubscriber: pending.result.isCompleted,
  );

  Object _transportError(
    BleBridgeFailure reason, {
    BleBridgeStage? stage,
    bool authenticationFailed = false,
  }) => reason == BleBridgeFailure.disconnected
      ? BleBridgeDisconnected(stage, authenticationFailed: authenticationFailed)
      : BleBridgeTransportException(reason, stage);

  void _protocolFailure() =>
      _fail(const BleBridgeTransportException(BleBridgeFailure.protocol));

  void _fail(Object error, {bool notifySubscriber = true}) {
    _beginClose(error, notifySubscriber: notifySubscriber).ignore();
  }

  @override
  Future<void> close() => _beginClose(
    const BleBridgeTransportException(BleBridgeFailure.closed),
    notifySubscriber: false,
  );

  Future<void> _beginClose(Object error, {required bool notifySubscriber}) {
    if (_closeResult case final result?) return result.future;
    final closing = _closeResult = Completer<void>();
    final open = _opening;
    _opening = null;
    final command = _command;
    _sendLimit = null;
    open?.timer?.cancel();
    command?.timer?.cancel();
    if (notifySubscriber && _listening) _frames.addError(error);
    if (open != null && !open.result.isCompleted) {
      open.result.completeError(error);
    }
    if (command != null && !command.result.isCompleted) {
      command.result.completeError(error);
    }
    // A Session disposition may close from inside a synchronous onData
    // callback. Retire the stream outside that callback and after waiter
    // continuations have observed a typed expiry or transport result.
    Timer.run(() {
      _frames.close().ignore();
      _streamRetired.complete();
    });
    if (_dataReplies == null) {
      _completeClose(BleBridgeReleaseFact.released);
    } else {
      _queriedWrite = command?.semanticResponse == false
          ? command!.write
          : null;
      final cutoff = deadlineClock.now() + const Duration(seconds: 10);
      _releaseTimer = deadlineClock.schedule(
        cutoff - deadlineClock.now(),
        () => _setReleaseObservation(BleBridgeReleaseFact.unknown),
      );
      _peer.endpoint.control.send(
        BleBridgeClose(
          runtime: _runtime,
          attempt: _attempt,
          request: _closeRequest,
          write: _queriedWrite,
          shutdown: _closeIdentity,
          reply: _peer._control.sendPort,
        ),
      );
    }
    return closing.future;
  }

  void _setReleaseObservation(BleBridgeReleaseFact fact) {
    _releaseTimer?.cancel();
    if (!_releaseObservation.isCompleted) _releaseObservation.complete(fact);
    if (_lastReleaseFact != fact) {
      _lastReleaseFact = fact;
      _onRelease?.call(fact);
    }
  }

  void _receiveRelease(BleBridgeRelease message) {
    final closing = _closeResult;
    if (closing == null ||
        _finalReleaseAccepted ||
        message.attempt != _attempt ||
        message.request != _closeRequest ||
        message.write != _queriedWrite ||
        (_nativeGeneration != null &&
            message.nativeGeneration != _nativeGeneration)) {
      return;
    }
    final generation = message.nativeGeneration;
    if (generation != null && generation <= 0) return;
    _nativeGeneration ??= generation;
    if (message.release == BleBridgeReleaseFact.unknown) {
      _setReleaseObservation(message.release);
      return;
    }
    if (_command case final command?) {
      _command = null;
      if (!command.semanticResponse) {
        _onWriteSettled(
          command.write,
          message.submission == BleWriteSubmission.notSubmitted
              ? BlePathWriteDisposition.notSubmitted
              : BlePathWriteDisposition.uncertain,
        );
      }
    }
    _completeClose(message.release);
  }

  void _completeClose(BleBridgeReleaseFact fact) {
    _finalReleaseAccepted = true;
    _releaseTimer?.cancel();
    _dataReplies?.close();
    unawaited(
      _streamRetired.future.then((_) {
        if (identical(_peer._opened, this)) _peer._opened = null;
        _setReleaseObservation(fact);
        if (fact == BleBridgeReleaseFact.released) {
          _closeResult!.complete();
        } else {
          _peer._quarantined = true;
          _closeResult!.completeError(
            const BleBridgeTransportException(BleBridgeFailure.io),
          );
        }
      }),
    );
  }
}

BleBridgeTimeout _wireTimeout(CompanionDeadlineKind kind) => switch (kind) {
  CompanionDeadlineKind.initialization => BleBridgeTimeout.initialization,
  CompanionDeadlineKind.request => BleBridgeTimeout.request,
};

base class _DeadlineWaiter {
  _DeadlineWaiter(this.deadline);

  final CompanionDeadline deadline;
  final result = Completer<void>();
  Timer? timer;
}

final class _OpenWaiter extends _DeadlineWaiter {
  _OpenWaiter(super.deadline);
}

final class _ProxyWrite extends _DeadlineWaiter {
  _ProxyWrite(super.deadline, this.commandId, this.write, this.fact);

  final int commandId, write;
  final CommandEvidence? fact;
  bool semanticResponse = false;
}
