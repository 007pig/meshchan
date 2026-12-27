part of 'ble_discovery.dart';

/// Owns the root ends of one worker generation. It forwards complete GATT
/// frames and never holds a Companion Session or acquires Bluetooth itself.
final class BleRootBroker {
  BleRootBroker(this._binding, {this.onIdle}) {
    _ordered.listen(_receiveOrdered, onDone: _orderedDone.complete);
    _control.listen(_receiveControl, onDone: _controlDone.complete);
    unawaited(_settled.future.then<void>((_) {}, onError: (Object _) {}));
  }

  final BleDiscoveryBinding _binding;
  final void Function()? onIdle;
  // The ordered preflight lane can trail the Worker gate snapshot.
  bool get idle => _active == null && _preflight == null;
  final _ordered = ReceivePort('BLE operations');
  final _control = ReceivePort('BLE control');
  final _orderedDone = Completer<void>();
  final _controlDone = Completer<void>();
  final _settled = Completer<void>();
  late final _endpoint = BleBridgeEndpoint(
    runtime: _binding.runtimeGeneration,
    ordered: _ordered.sendPort,
    control: _control.sendPort,
  );

  BleBridgeEndpoint get endpoint {
    _endpointHandedOut = true;
    return _endpoint;
  }

  SendPort? _workerControl;
  _RootPreflight? _preflight;
  _RootAttempt? _active;
  _RootAttempt? _lastReleased;
  BleBridgeClose? _cancelTombstone;
  int _highestPreflight = 0;
  int _highestAttempt = 0;
  bool _retiring = false;
  bool _forceClose = false;
  bool _endpointHandedOut = false;
  bool _workerGone = false;
  bool _disposing = false;

  /// Waits for attempt, scan, and observer release, and endpoint retirement.
  Future<void> get settled => _settled.future;

  int get openPortCount =>
      (_orderedDone.isCompleted ? 0 : 1) + (_controlDone.isCompleted ? 0 : 1);

  /// The worker may have committed before its notification reaches this
  /// port. Only the matching preflight may carry the mapping across a
  /// selection change. Open still needs its ordered Commit and a live scan.
  void retireSelection(BleTarget target) {
    final selection = _binding.resolve(target);
    if (selection == null) return;
    final pending = _preflight;
    if (pending != null && pending.grant.target == target) {
      pending.retained = selection;
    }
    _binding._clearSelection();
    _binding._publish();
  }

  /// Normal retirement fences new work but waits for worker cancellation
  /// (the attempt-scoped Close) before starting active GATT teardown.
  Future<void> retire({required bool peerLost}) {
    _retiring = true;
    _preflight = null;
    _active?._transport?._fencePreparation();
    _binding.stop();
    if (peerLost && !_forceClose) {
      _forceClose = true;
      _binding._resetMapping();
      _binding._publish();
      if (!_workerGone) _notifyRetired();
      _active?.peerLost();
    }
    _maybeFinishRetirement();
    return settled;
  }

  /// Call only after observing actual worker isolate exit. A closed port,
  /// failed request, or unavailable worker reply is not exit evidence.
  void workerExited() => _retireEndpoint();

  /// An affirmative spawn rejection proves no worker can use the endpoint.
  void workerSpawnRejected() => _retireEndpoint();

  void _retireEndpoint() {
    if (_workerGone) return;
    _workerGone = true;
    unawaited(
      retire(peerLost: true).then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _notifyRetired() =>
      _workerControl?.send(BleBridgePeerRetired(runtime: _endpoint.runtime));

  void _receiveOrdered(Object? message) {
    switch (message) {
      case BleBridgeAttach(:final runtime, :final controlReplies):
        if (runtime != _endpoint.runtime) return;
        if (_workerControl != null && _workerControl != controlReplies) {
          _active?.fault(BleBridgeFailure.protocol);
          return;
        }
        _workerControl = controlReplies;
        if (_forceClose) _notifyRetired();
      case final BleBridgePreflight preflight:
        _prepare(preflight);
      case BleBridgeCommit(:final scope, :final acceptedAt):
        final current = _preflight;
        if (_retiring || current == null || scope != current.grant.scope) {
          return;
        }
        if (acceptedAt < current.issuedAt ||
            acceptedAt > _binding.now ||
            acceptedAt >= current.grant.cutoff) {
          _preflight = null;
          onIdle?.call();
          return;
        }
        current.committed = true;
      case BleBridgeRetirePreflight(:final scope):
        if (_preflight?.grant.scope == scope) {
          _preflight = null;
          onIdle?.call();
        }
      case final BleBridgeOpen open:
        _open(open);
      case final BleBridgeOperation operation:
        if (operation.runtime != _endpoint.runtime) return;
        final active = _active;
        if (active == null || operation.attempt < active.attempt) return;
        if (operation.attempt != active.attempt) {
          active.fault(BleBridgeFailure.protocol);
          return;
        }
        active.receive(operation);
      default:
        _active?.fault(BleBridgeFailure.protocol);
    }
  }

  void _prepare(BleBridgePreflight request) {
    final scope = request.scope;
    if (scope.runtime != _endpoint.runtime) return;
    BleBridgeFailure? failure;
    BleBridgeGrant? grant;
    if (scope.lease <= 0 ||
        scope.start <= 0 ||
        scope.preflight <= _highestPreflight) {
      failure = BleBridgeFailure.stale;
    } else {
      _highestPreflight = scope.preflight;
      if (_retiring || _active != null || _preflight?.committed == true) {
        failure = BleBridgeFailure.unavailable;
      } else if (!_binding.beforeCutoff(request.cutoff)) {
        failure = BleBridgeFailure.expired;
      } else {
        final path = _binding._workerPathFor(request.target);
        if (path == null) {
          failure = BleBridgeFailure.stale;
        } else {
          grant = BleBridgeGrant(
            scope: scope,
            target: request.target,
            path: path,
            cutoff: request.cutoff,
          );
          _preflight = _RootPreflight(grant, _binding.now);
        }
      }
    }
    request.reply.send(
      BleBridgePreflightResult(scope: scope, grant: grant, failure: failure),
    );
  }

  void _open(BleBridgeOpen open) {
    if (open.runtime != _endpoint.runtime) return;
    // On normal Stop or Quit, Close owns the outcome for queued Opens.
    // Leaving the attempt unclaimed lets Close prove no native submission.
    if (_retiring && !_forceClose) return;
    final active = _active;
    if (open.attempt <= _highestAttempt) {
      if (active?.attempt == open.attempt) {
        active!.fault(BleBridgeFailure.protocol);
      }
      return;
    }
    // A worker can own only one admitted gate lease. Reject a newer Open
    // while the prior attempt still has a native or bridge hold.
    if (active != null) {
      active.fault(BleBridgeFailure.protocol);
      return;
    }

    _highestAttempt = open.attempt;
    _cancelTombstone = null;
    final attempt = _active = _RootAttempt(this, open);
    final approved = _preflight;
    final grant = open.grant;
    if (approved?.grant.scope == grant.scope) _preflight = null;
    if (open.sequence != 1 || open.request <= 0) {
      attempt.fault(BleBridgeFailure.protocol);
    } else if (_retiring) {
      attempt.fault(BleBridgeFailure.bridgeRetired);
    } else if (approved == null ||
        !approved.committed ||
        approved.grant.scope != grant.scope ||
        approved.grant.target != grant.target ||
        approved.grant.path != grant.path ||
        approved.grant.cutoff != grant.cutoff) {
      attempt.fault(BleBridgeFailure.stale);
    } else if (!_binding.beforeCutoff(open.cutoff)) {
      attempt.fault(BleBridgeFailure.expired);
    } else if (!_binding.beforeCutoff(open.evidenceCutoff)) {
      attempt.fault(BleBridgeFailure.evidenceExpired);
    } else {
      final transport = _binding._claimWorkerConnection(
        grant.target,
        retained: approved.retained,
        path: grant.path,
        cutoff: open.cutoff,
        evidenceCutoff: open.evidenceCutoff,
        outstandingWorkerFrames: () => attempt.outstandingFrames,
      );
      if (transport == null) {
        attempt.fault(BleBridgeFailure.stale);
        return;
      }
      attempt.start(transport);
    }
  }

  void _receiveControl(Object? message) {
    if (message is! BleBridgeClose ||
        message.runtime != _endpoint.runtime ||
        message.attempt <= 0 ||
        message.request <= 0 ||
        (message.write != null && message.write! <= 0)) {
      return;
    }
    if (_active case final active? when message.attempt == active.attempt) {
      active.close(message);
    } else if (_lastReleased case final released?
        when message.attempt == released.attempt) {
      released.close(message);
      _maybeFinishRetirement();
    } else if (_cancelTombstone case final tombstone?
        when message.attempt == tombstone.attempt) {
      if (_sameClose(tombstone, message)) _replyTombstone(message);
    } else if (_active == null && message.attempt > _highestAttempt) {
      // Install a fence before answering. Open can be waiting on the other
      // lane even though this attempt has no current root or native owner.
      _highestAttempt = message.attempt;
      _cancelTombstone = message;
      _preflight = null;
      onIdle?.call();
      _replyTombstone(message);
    }
  }

  void _replyTombstone(BleBridgeClose close) => close.reply.send(
    BleBridgeRelease(
      runtime: close.runtime,
      attempt: close.attempt,
      request: close.request,
      nativeGeneration: null,
      write: close.write,
      release: BleBridgeReleaseFact.released,
      submission: close.write == null
          ? BleWriteSubmission.unknown
          : BleWriteSubmission.notSubmitted,
    ),
  );

  void _attemptReleased(_RootAttempt released) {
    if (!identical(_active, released)) return;
    _active = null;
    if (!_workerGone) _lastReleased = released;
    onIdle?.call();
    _maybeFinishRetirement();
  }

  void _attemptReleaseFailed() {
    if (_retiring && !_settled.isCompleted) {
      _settled.completeError(const BleGattException(BleGattFailure.cleanup));
    }
  }

  void _maybeFinishRetirement() {
    if (!_retiring || _disposing) return;
    if (_active?.release == BleBridgeReleaseFact.failed) {
      _attemptReleaseFailed();
    }
    if (_endpointHandedOut && !_workerGone) return;
    _disposing = true;
    // With no peer, only the binding can supply late native evidence.
    // Its settlement still requires the worker connection hold to clear.
    _ordered.close();
    _control.close();
    _lastReleased = null;
    _cancelTombstone = null;
    _workerControl = null;
    _binding.retire();
    unawaited(_finishRetirement());
  }

  Future<void> _finishRetirement() async {
    try {
      await Future.wait([
        _binding.settled,
        _orderedDone.future,
        _controlDone.future,
      ]);
    } catch (_) {
      _attemptReleaseFailed();
      return;
    }
    if (!_settled.isCompleted) _settled.complete();
  }
}

final class _RootPreflight {
  _RootPreflight(this.grant, this.issuedAt);

  final BleBridgeGrant grant;
  final Duration issuedAt;
  BleSelectionScope? retained;
  bool committed = false;
}

final class _RootAttempt {
  _RootAttempt(this._owner, this._open);

  final BleRootBroker _owner;
  final BleBridgeOpen _open;
  int get runtime => _open.runtime;
  int get attempt => _open.attempt;
  int get outstandingFrames => _frameSequence - _lastConsumedFrame;
  int? get nativeGeneration => _transport?.nativeGeneration;
  BleBridgeReleaseFact? get release => _release;

  BleGattTransport? _transport;
  StreamSubscription<Uint8List>? _frames;
  BleBridgeClose? _close;
  BleBridgeReleaseFact? _release;
  _RootWrite? _write;
  int _highestWrite = 0;
  int _lastOperationSequence = 1;
  int _dataSequence = 0;
  int _frameSequence = 0;
  int _lastConsumedFrame = 0;
  int? _shutdown;
  bool _closing = false;
  bool _openReported = false;
  bool _ready = false;

  void start(BleGattTransport transport) {
    _transport = transport;
    _frames = transport.frames.listen(
      _sendFrame,
      onError: (Object error) =>
          fault(_project(error), transport._failureStage),
      onDone: () => fault(_projectStop(transport), transport._failureStage),
    );
    unawaited(_openNative(transport));
  }

  Future<void> _openNative(BleGattTransport transport) async {
    try {
      await transport.open();
      if (_closing || _owner._retiring) return;
      if (!_owner._binding.beforeCutoff(_open.cutoff)) {
        fault(BleBridgeFailure.expired);
        return;
      }
      if (!_owner._binding.beforeCutoff(_open.evidenceCutoff)) {
        fault(BleBridgeFailure.evidenceExpired);
        return;
      }
      _ready = true;
      _openReported = true;
      _open.replies.send(
        BleBridgeReady(
          runtime: runtime,
          attempt: attempt,
          sequence: ++_dataSequence,
          nativeGeneration: nativeGeneration,
          request: _open.request,
          sendLimit: transport.sendLimit!,
        ),
      );
    } catch (error) {
      fault(_project(error), transport._failureStage);
    }
  }

  void _sendFrame(Uint8List frame) {
    if (_closing || (_owner._retiring && !_ready)) return;
    if (!_ready || outstandingFrames >= BleGattTransport.receiveLimit) {
      fault(BleBridgeFailure.protocol);
      return;
    }
    final sequence = ++_frameSequence;
    _open.replies.send(
      BleBridgeFrame(
        runtime: runtime,
        attempt: attempt,
        sequence: ++_dataSequence,
        nativeGeneration: nativeGeneration,
        frame: sequence,
        bytes: frame,
      ),
    );
  }

  void receive(BleBridgeOperation operation) {
    if (_closing) return;
    if (!_ready ||
        operation.nativeGeneration != nativeGeneration ||
        operation.sequence != ++_lastOperationSequence) {
      fault(BleBridgeFailure.protocol);
      return;
    }
    switch (operation) {
      case final BleBridgeWrite write:
        _acceptWrite(write);
      case BleBridgeFrameConsumed(:final frame):
        if (frame != _lastConsumedFrame + 1 || frame > _frameSequence) {
          fault(BleBridgeFailure.protocol);
        } else {
          _lastConsumedFrame = frame;
        }
      case BleBridgeWriteSettled(:final write):
        final record = _write;
        if (record == null || record.id != write || record.settled) {
          fault(BleBridgeFailure.protocol);
          return;
        }
        record.settled = true;
        if (record.reported) _write = null;
      case BleBridgeOpen():
        fault(BleBridgeFailure.protocol);
    }
  }

  void _acceptWrite(BleBridgeWrite request) {
    if (_write != null || request.write <= _highestWrite) {
      fault(BleBridgeFailure.protocol);
      return;
    }
    final record = _write = _RootWrite(request.write, request.timeout);
    _highestWrite = request.write;
    // Keep the write and its sequence correlated, with no native operation.
    // During retirement the worker's Close determines the cancellation outcome.
    if (_owner._retiring) return;
    if (!_owner._binding.beforeCutoff(request.cutoff)) {
      fault(BleBridgeFailure.expired);
      return;
    }
    final transport = _transport!;
    if (request.bytes.isEmpty || request.bytes.length > transport.sendLimit!) {
      fault(BleBridgeFailure.capacity);
      return;
    }

    final previous = transport.lastWriteOperation;
    final sending = transport.sendFrameBefore(
      request.bytes,
      cutoff: request.cutoff,
    );
    final operation = transport.lastWriteOperation;
    if (operation != previous) record.nativeOperation = operation;
    unawaited(_observeWrite(sending, request, record));
  }

  Future<void> _observeWrite(
    Future<void> sending,
    BleBridgeWrite request,
    _RootWrite record,
  ) async {
    try {
      await sending;
      if (_closing) return;
      if (!_owner._binding.beforeCutoff(request.cutoff)) {
        if (!_owner._retiring) fault(BleBridgeFailure.expired);
        return;
      }
      _reportWrite(record);
      if (record.settled) _write = null;
    } catch (error) {
      fault(_project(error), _transport?._failureStage);
    }
  }

  void _reportWrite(
    _RootWrite record, [
    BleBridgeFailure? failure,
    BleBridgeStage? stage,
  ]) {
    if (record.reported) return;
    record.reported = true;
    _open.replies.send(
      BleBridgeWriteResult(
        runtime: runtime,
        attempt: attempt,
        sequence: ++_dataSequence,
        nativeGeneration: nativeGeneration,
        write: record.id,
        failure: failure,
        stage: stage,
        timeout: failure == BleBridgeFailure.expired ? record.timeout : null,
      ),
    );
  }

  void fault(BleBridgeFailure failure, [BleBridgeStage? stage]) =>
      _beginClose(failure, stage);

  void peerLost() {
    final link = _transport;
    final priorStop = link?.stopFailure;
    _beginClose(
      priorStop == null ? BleBridgeFailure.bridgeRetired : _projectStop(link!),
      link?._failureStage,
    );
  }

  void close(BleBridgeClose request) {
    final previous = _close;
    if (previous != null && !_sameClose(previous, request)) return;
    _close = request;
    if (!_closing) {
      final stopped = _transport?.stopFailure;
      if (stopped == null || stopped == BleGattFailure.stopped) {
        _shutdown = request.shutdown;
      }
      _beginClose(
        stopped == null ? BleBridgeFailure.closed : _projectStop(_transport!),
        _transport?._failureStage,
      );
    }
    _sendRelease();
  }

  void _beginClose(BleBridgeFailure failure, [BleBridgeStage? stage]) {
    if (_closing) return;
    _closing = true;
    _lastConsumedFrame = _frameSequence;
    final pending = _write;
    final authenticationFailed =
        failure == BleBridgeFailure.disconnected &&
        _transport?._stopReason?.backendFailure == BleFailure.authentication;
    if (!_openReported) {
      _openReported = true;
      _open.replies.send(
        BleBridgeOpenFailed(
          runtime: runtime,
          attempt: attempt,
          sequence: ++_dataSequence,
          nativeGeneration: nativeGeneration,
          request: _open.request,
          failure: failure,
          stage: stage,
          authenticationFailed: authenticationFailed,
        ),
      );
    }
    // Deliver a matching typed expiry before its derived terminal. For an
    // independent remote failure the terminal precedes the write abort.
    if (pending != null && failure == BleBridgeFailure.expired) {
      _reportWrite(pending, failure, stage);
    }
    _open.replies.send(
      BleBridgeTerminal(
        runtime: runtime,
        attempt: attempt,
        sequence: ++_dataSequence,
        nativeGeneration: nativeGeneration,
        failure: failure,
        stage: stage,
        authenticationFailed: authenticationFailed,
        shutdown: _shutdown,
      ),
    );
    if (pending != null) _reportWrite(pending, failure, stage);
    unawaited(_finishClose());
  }

  Future<void> _finishClose() async {
    final transport = _transport;
    if (transport != null) {
      unawaited(
        transport.releaseObservation.then<void>((fact) {
          if (fact == BleRelease.unknown && _release == null) {
            _release = BleBridgeReleaseFact.unknown;
            _sendRelease();
          }
        }),
      );
      try {
        await transport.close();
        await _frames?.cancel();
      } catch (_) {
        _release = BleBridgeReleaseFact.failed;
        _sendRelease();
        _owner._attemptReleaseFailed();
        return;
      }
      _frames = null;
      _owner._binding._releaseWorkerConnection(transport);
    }
    _release = BleBridgeReleaseFact.released;
    _sendRelease();
    _owner._attemptReleased(this);
  }

  void _sendRelease() {
    final close = _close;
    final release = _release;
    if (close == null || release == null) return;
    close.reply.send(
      BleBridgeRelease(
        runtime: runtime,
        attempt: attempt,
        request: close.request,
        nativeGeneration: nativeGeneration,
        write: close.write,
        release: release,
        submission: _submission(close.write),
      ),
    );
  }

  BleWriteSubmission _submission(int? write) {
    if (write == null) return BleWriteSubmission.unknown;
    final record = _write;
    if (record != null && record.id == write) {
      final operation = record.nativeOperation;
      if (operation == null) return BleWriteSubmission.notSubmitted;
      return _transport!.submission(operation);
    }
    // Close fenced the ordered stream before this specific ID was seen.
    if (write > _highestWrite) return BleWriteSubmission.notSubmitted;
    return BleWriteSubmission.unknown;
  }

  static BleBridgeFailure _projectStop(BleGattTransport transport) => _project(
    transport._stopReason ?? const BleGattException(BleGattFailure.stopped),
  );

  static BleBridgeFailure _project(Object error) => switch (error) {
    BleGattException(failure: BleGattFailure.deadline) =>
      BleBridgeFailure.expired,
    BleGattException(failure: BleGattFailure.evidenceExpired) =>
      BleBridgeFailure.evidenceExpired,
    BleGattException(failure: BleGattFailure.disconnected) =>
      BleBridgeFailure.disconnected,
    BleGattException(failure: BleGattFailure.incompatibleGatt) =>
      BleBridgeFailure.incompatibleGatt,
    BleGattException(failure: BleGattFailure.subscriptionLost) =>
      BleBridgeFailure.subscriptionLost,
    BleGattException(failure: BleGattFailure.authorization) =>
      BleBridgeFailure.authorization,
    BleGattException(failure: BleGattFailure.frameLength) =>
      BleBridgeFailure.capacity,
    BleGattException(failure: BleGattFailure.receiveOverflow) =>
      BleBridgeFailure.receiveOverflow,
    BleGattException(failure: BleGattFailure.selectionLost) =>
      BleBridgeFailure.stale,
    BleGattException(failure: BleGattFailure.stopped) =>
      BleBridgeFailure.closed,
    BleGattException(backendFailure: BleFailure.protocol) =>
      BleBridgeFailure.protocol,
    BleGattException(backendFailure: BleFailure.authentication) =>
      BleBridgeFailure.authentication,
    BleGattException(backendFailure: BleFailure.peerAuthorization) =>
      BleBridgeFailure.peerAuthorization,
    BleGattException(backendFailure: BleFailure.unavailable) =>
      BleBridgeFailure.unavailable,
    _ => BleBridgeFailure.io,
  };
}

final class _RootWrite {
  _RootWrite(this.id, this.timeout);

  final int id;
  final BleBridgeTimeout timeout;
  int? nativeOperation;
  bool reported = false;
  bool settled = false;
}

bool _sameClose(BleBridgeClose a, BleBridgeClose b) =>
    a.request == b.request &&
    a.write == b.write &&
    a.shutdown == b.shutdown &&
    a.reply == b.reply;
