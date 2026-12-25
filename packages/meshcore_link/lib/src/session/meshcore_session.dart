import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../link_evidence.dart';
import '../protocol/companion_messages.dart';
import '../timer_delay.dart';
import '../transport/companion_deadline.dart';
import '../transport/companion_transport.dart';

part 'meshcore_reception.dart';

/// Meshchan's minimal initialization policy, not full protocol-version support.
const meshCoreSessionAppTargetVersion = 3;

enum MeshCoreSessionState {
  idle,
  opening,
  initializing,
  ready,
  closing,
  closed,
  failed,
}

enum MeshCoreSessionFailureKind {
  transport,
  protocol,
  deviceRejected,
  requestTimeout,
  initializationTimeout,
  disconnected,
  canceled,
  cleanup,
}

/// Complete initialization data. After termination this is historical data;
/// only [MeshCoreSessionState.ready] means the session is currently usable.
final class MeshCoreSessionInfo {
  const MeshCoreSessionInfo._(this.deviceInfo, this.selfInfo);

  final DeviceInfoResponse deviceInfo;
  final SelfInfoResponse selfInfo;
  int get appTargetVersion => meshCoreSessionAppTargetVersion;

  @override
  String toString() =>
      'MeshCoreSessionInfo(appTargetVersion: $appTargetVersion, '
      'protocolVersion: ${deviceInfo.protocolVersion})';
}

/// Structural diagnostic. Explicit debugging can inspect [cause] and
/// [stackTrace]; the default summary never formats the original cause.
final class MeshCoreSessionFailure implements Exception {
  const MeshCoreSessionFailure._(
    this.kind, {
    required this.stage,
    this.commandOpcode,
    this.expectedResponseOpcode,
    this.deviceErrorCode,
    this.deviceErrorName,
    this.cause,
    required this.stackTrace,
  });

  final MeshCoreSessionFailureKind kind;
  final MeshCoreSessionState stage;
  final int? commandOpcode;
  final int? expectedResponseOpcode;
  final int? deviceErrorCode;
  final String? deviceErrorName;
  final Object? cause;
  final StackTrace stackTrace;

  @override
  String toString() =>
      'MeshCoreSessionFailure(${kind.name}, stage: ${stage.name}, '
      'commandOpcode: $commandOpcode, '
      'expectedResponseOpcode: $expectedResponseOpcode, '
      'deviceErrorCode: $deviceErrorCode)';
}

/// Local admission failure. Existing commands and the session remain usable.
final class MeshCoreSessionQueueFull implements Exception {
  const MeshCoreSessionQueueFull._(this.maxQueuedCommands);

  final int maxQueuedCommands;

  @override
  String toString() =>
      'MeshCoreSessionQueueFull(maxQueuedCommands: $maxQueuedCommands)';
}

/// Frozen facts about this command when the session terminated it.
/// A false [localWriteCompleted] does not prove that no bytes reached the device.
/// [sessionFailure] can describe a different command that failed ahead of this one.
final class MeshCoreSessionCommandFailure implements Exception {
  MeshCoreSessionCommandFailure._(_ReadyCommand command, this.sessionFailure)
    : commandOpcode = command.kind.commandOpcode,
      dispatched = command.dispatched,
      // A transport can confirm the write before rejecting an expired receipt.
      localWriteCompleted =
          command.localWriteCompleted ||
          command.fact?.localWriteCompleted == true,
      matchingResponseObserved = command.matchingResponseObserved;

  final int commandOpcode;
  final bool dispatched;
  final bool localWriteCompleted;
  final bool matchingResponseObserved;
  final MeshCoreSessionFailure sessionFailure;

  @override
  String toString() =>
      'MeshCoreSessionCommandFailure(commandOpcode: $commandOpcode, '
      'dispatched: $dispatched, localWriteCompleted: $localWriteCompleted, '
      'matchingResponseObserved: $matchingResponseObserved, '
      'sessionFailure: $sessionFailure)';
}

sealed class MeshCoreSessionEvent {
  const MeshCoreSessionEvent._();
}

final class MeshCoreSessionStateChanged extends MeshCoreSessionEvent {
  const MeshCoreSessionStateChanged._(this.previous, this.state) : super._();

  final MeshCoreSessionState previous;
  final MeshCoreSessionState state;

  @override
  String toString() => 'MeshCoreSessionStateChanged(${state.name})';
}

/// An unhandled, wrong-type, duplicate, or unassociated device-error summary.
/// No payload or device display text is retained.
final class MeshCoreSessionUnassociatedResponse extends MeshCoreSessionEvent {
  MeshCoreSessionUnassociatedResponse._(CompanionResponse response, this.stage)
    : opcode = response.opcode,
      contentLength = response.contentLength,
      deviceErrorCode = response is DeviceErrorResponse
          ? response.errorCode
          : null,
      deviceErrorName = response is DeviceErrorResponse
          ? response.knownName
          : null,
      super._();

  final int opcode;
  final int contentLength;
  final MeshCoreSessionState stage;
  final int? deviceErrorCode;
  final String? deviceErrorName;

  @override
  String toString() =>
      'MeshCoreSessionUnassociatedResponse(opcode: $opcode, '
      'contentLength: $contentLength, stage: ${stage.name}, '
      'deviceErrorCode: $deviceErrorCode)';
}

final class MeshCoreSessionFailed extends MeshCoreSessionEvent {
  const MeshCoreSessionFailed._(this.failure) : super._();

  final MeshCoreSessionFailure failure;

  @override
  String toString() => 'MeshCoreSessionFailed($failure)';
}

/// One initialization attempt, exclusively owning an unused [CompanionTransport].
/// Construction and event observation perform no I/O. Retry with a new transport
/// and session. Each session requires fresh [evidence] when supplied, even
/// after a previous session closes. Ready commands share one bounded FIFO
/// without retries.
final class MeshCoreSession {
  MeshCoreSession({
    required this._transport,
    this.evidence,
    String appName = 'Meshchan',
    this.requestTimeout = const Duration(seconds: 5),
    Duration? sendTimeout,
    this.initializationTimeout = const Duration(seconds: 15),
    this.initializationLimit,
    this.startupDelay = Duration.zero,
    this.maxQueuedCommands = 8,
  }) : sendTimeout = sendTimeout ?? requestTimeout,
       _appStart = encodeAppStart(appName: appName),
       _deviceQuery = encodeDeviceQuery(
         appTargetVersion: meshCoreSessionAppTargetVersion,
       ) {
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError('requestTimeout must be positive.');
    }
    if (this.sendTimeout <= Duration.zero) {
      throw ArgumentError('sendTimeout must be positive.');
    }
    if (initializationTimeout <= Duration.zero) {
      throw ArgumentError('initializationTimeout must be positive.');
    }
    if (startupDelay < Duration.zero) {
      throw ArgumentError('startupDelay must not be negative.');
    }
    if (maxQueuedCommands < 0) {
      throw ArgumentError('maxQueuedCommands must not be negative.');
    }
    evidence?.claimSession(_transport);
  }

  final LinkEvidence? evidence;
  final CompanionTransport _transport;
  late final DeadlineCompanionTransport? _deadlineTransport =
      switch (_transport) {
        final DeadlineCompanionTransport transport => transport,
        _ => null,
      };
  late final CompanionDeadlineClock? _clock =
      _deadlineTransport?.deadlineClock ?? initializationLimit?.clock;
  final Uint8List _appStart;
  final Uint8List _deviceQuery;
  final Duration requestTimeout;

  /// Per-dispatch budget for SEND_CHANNEL_DATA write plus OK.
  /// Defaults to [requestTimeout]. Initialization and reads retain their own
  /// request budget. Input and duplicate OKs never renew either timer.
  final Duration sendTimeout;
  final Duration initializationTimeout;

  /// Optional absolute upper bound from an enclosing operation. A plain
  /// transport can use this clock without implementing deadline handoff.
  final CompanionAccessDeadline? initializationLimit;
  final Duration startupDelay;

  /// Waiting commands only, excluding the one active or reserved command.
  /// Zero permits an idle command but rejects waiting behind an active command.
  /// This is a local resource policy, not the firmware inbox capacity.
  final int maxQueuedCommands;
  final _events = StreamController<MeshCoreSessionEvent>.broadcast();
  MeshCoreSessionState _state = MeshCoreSessionState.idle;
  MeshCoreSessionInfo? _info;
  MeshCoreSessionFailure? _lastFailure;
  final List<MeshCoreSessionFailure> _cleanupFailures = [];
  StreamSubscription<Uint8List>? _subscription;
  Completer<MeshCoreSessionInfo>? _connecting;
  Future<void>? _closing;
  CompanionDeadline? _initializationDeadline;
  _AccessWatch? _outerInitializationWatch;
  Timer? _initializationTimer;
  final _accessWatches = <_AccessWatch>[];
  Timer? _startupTimer;
  _PendingRequest? _pending;
  final _queuedCommands = Queue<_ReadyCommand>();
  _ReadyCommand? _activeCommand;
  MeshCoreReception? _reception;
  int _requestId = 0;
  DeviceInfoResponse? _deviceInfo;

  MeshCoreSessionState get state => _state;
  MeshCoreSessionInfo? get info => _info;
  MeshCoreSessionFailure? get lastFailure => _lastFailure;
  List<MeshCoreSessionFailure> get cleanupFailures =>
      List.unmodifiable(_cleanupFailures);

  /// Asynchronous broadcast data events; observers do not own the transport.
  /// No history is cached without listeners. Paused observers buffer their own
  /// events and should cancel when no longer needed.
  Stream<MeshCoreSessionEvent> get events => _events.stream;

  bool get _active =>
      _state == MeshCoreSessionState.opening ||
      _state == MeshCoreSessionState.initializing ||
      _state == MeshCoreSessionState.ready;

  /// Sends owned inner content using the existing codec. Success requires both
  /// local write completion and the first OK; it proves no wireless delivery.
  /// Parameters are validated and copied before any asynchronous waiting.
  ///
  /// Returned Future errors are [StateError] outside ready, codec [ArgumentError]
  /// or [RangeError] for invalid input, [MeshCoreSessionQueueFull] on admission,
  /// and [MeshCoreSessionCommandFailure] after an accepted command terminates.
  Future<OkResponse> sendChannelData({
    required int channelIndex,
    required int dataType,
    required int routeDescriptor,
    required Uint8List path,
    required Uint8List payload,
  }) {
    try {
      _requireReady();
      final content = encodeSendChannelData(
        channelIndex: channelIndex,
        dataType: dataType,
        routeDescriptor: routeDescriptor,
        path: path,
        payload: payload,
      );
      return _enqueue(
        _RequestKind.sendChannelData,
        content,
      ).completed.future.then((response) => response as OkResponse);
    } catch (error, stack) {
      return Future.error(error, stack);
    }
  }

  /// Consumes one shared device-queue entry with exactly one command.
  /// Success returns [ChannelDataResponse], [QueuedMessageResponse] (structure
  /// only, discarding ordinary chat text), or [NoMoreMessagesResponse]. This is
  /// not a peek and never automatically reads again, including after 0x83.
  /// Requires both local write completion and the first permitted result.
  ///
  /// Returned Future errors are [StateError] outside ready or while a reception
  /// owns the queue (including stopping),
  /// [MeshCoreSessionQueueFull] on admission, or [MeshCoreSessionCommandFailure]
  /// when an accepted command is terminated. [close] cancels all accepted work.
  Future<CompanionResponse> readNextMessage() {
    try {
      _requireReady();
      if (_reception != null) {
        throw StateError('A reception owns the shared queue.');
      }
      return _enqueue(
        _RequestKind.readNextMessage,
        encodeSyncNextMessage(),
      ).completed.future;
    } catch (error, stack) {
      return Future.error(error, stack);
    }
  }

  /// Creates an inert, single-use receiver. Listen to its entries before start.
  /// Budgets are client resource policies, not firmware queue capacities.
  MeshCoreReception createReception({
    required Duration duration,
    int maxEntries = 128,
    int maxReadsPerBatch = 8,
  }) => MeshCoreReception._(this, duration, maxEntries, maxReadsPerBatch);

  void _requireReady() {
    if (_state != MeshCoreSessionState.ready) {
      throw StateError('Commands require a ready session.');
    }
  }

  _ReadyCommand _enqueue(_RequestKind kind, Uint8List content) {
    if (_activeCommand != null && _queuedCommands.length >= maxQueuedCommands) {
      throw MeshCoreSessionQueueFull._(maxQueuedCommands);
    }
    final command = _ReadyCommand(
      kind,
      content,
      evidence?.reserve(kind.commandOpcode),
    );
    if (_activeCommand == null) {
      // Reserve immediately, including before the first dispatch microtask.
      _scheduleCommand(command);
    } else {
      _queuedCommands.addLast(command);
    }
    return command;
  }

  bool get _commandIdle => _activeCommand == null && _queuedCommands.isEmpty;

  void _advanceCommands() {
    if (_queuedCommands.isNotEmpty) {
      _scheduleCommand(_queuedCommands.removeFirst());
    } else {
      _reception?._wake();
    }
  }

  // Only the lease holder can withdraw its own undispatched reservation.
  // The private signal is observed by the receiver, never a fake wire result.
  void _withdrawReceptionRead(MeshCoreReception owner) {
    final command = owner._read;
    if (!identical(_reception, owner) ||
        command == null ||
        !identical(_activeCommand, command) ||
        command.dispatched ||
        command.completed.isCompleted) {
      return;
    }
    _activeCommand = null;
    command.fact?.finish(success: false);
    command.completed.completeError(const _ReceptionReadWithdrawn());
    _advanceCommands();
  }

  void _scheduleCommand(_ReadyCommand command) {
    _activeCommand = command;
    final token = _requestId;
    scheduleMicrotask(() {
      if (_state != MeshCoreSessionState.ready ||
          token != _requestId ||
          !identical(_activeCommand, command)) {
        return;
      }
      // Reservation alone cannot match input. Register and send synchronously.
      _send(command.content, command.kind, command: command);
    });
  }

  Future<MeshCoreSessionInfo> connect() {
    if (_state != MeshCoreSessionState.idle || _connecting != null) {
      return Future.error(
        StateError('This session permits one connect attempt.'),
      );
    }
    final connecting = _connecting = Completer<MeshCoreSessionInfo>();
    _setState(MeshCoreSessionState.opening);
    try {
      if (_clock case final clock?) {
        final now = clock.now();
        var cutoff = _cutoffAfter(now, initializationTimeout);
        if (initializationLimit case final limit?) {
          if (identical(limit.clock, clock)) {
            if (limit.cutoff < cutoff) cutoff = limit.cutoff;
          } else {
            // Transfer only the remaining duration. Keep watching the
            // original clock as the two clocks can advance independently.
            final remaining = limit.cutoff - limit.clock.now();
            if (remaining > Duration.zero &&
                remaining < initializationTimeout) {
              cutoff = _cutoffAfter(now, remaining);
            }
            _accessWatches.add(_outerInitializationWatch = _AccessWatch(limit));
          }
          if (_transport case final GuardedCompanionTransport guarded) {
            guarded.guardAccess(_guardHandoff);
          }
        }
        _initializationDeadline = CompanionDeadline(
          cutoff,
          CompanionDeadlineKind.initialization,
        );
      }
      evidence?.resources[LinkResource.frames] = ReleaseState.unknown;
      _subscription = _transport.frames.listen(
        _receive,
        onError: _transportError,
        onDone: () => _transportError(null, StackTrace.current),
      );
      evidence?.resources[LinkResource.frames] = ReleaseState.acquired;
      if (_transport is ExpiringCompanionTransport) {
        _accessWatches.addAll(
          ExpiringCompanionTransport.deadlinesOf(_transport)
              .map(_AccessWatch.new),
        );
      }
      checkAccessDeadline();
      if (!_active) return connecting.future;
      if (_initializationDeadline case final deadline?) {
        if (_state == MeshCoreSessionState.opening) {
          _armInitializationDeadline(deadline);
          _openTransport(
            () => _expire(deadline)
                ? Future.value()
                : _openIfAllowed(
                    () =>
                        _deadlineTransport?.openBefore(deadline) ??
                        _transport.open(),
                  ),
          );
        }
      } else {
        _initializationTimer = Timer(timerDelay(initializationTimeout), () {
          _fail(_failure(MeshCoreSessionFailureKind.initializationTimeout));
        });
        _openTransport(() => _openIfAllowed(_transport.open));
      }
    } catch (error, stack) {
      _transportError(error, stack);
    }
    return connecting.future;
  }

  // Synchronous native boundaries can run before a due timer, including
  // after DNS, at socket delivery and on a partial write continuation.
  void _guardHandoff() {
    if (!_active) throw StateError('Session ended.');
    if (_activeDeadline case final deadline?) {
      if (_clock!.now() >= deadline.cutoff) {
        throw CompanionDeadlineExpired(deadline.kind);
      }
    }
    for (final watch in _accessWatches) {
      final limit = watch.deadline;
      if (limit.clock.now() >= limit.cutoff) throw limit.error;
    }
  }

  Future<void> _openIfAllowed(Future<void> Function() open) {
    checkAccessDeadline();
    if (_state != MeshCoreSessionState.opening) return Future.value();
    if (initializationLimit case final limit?) {
      if (limit.cutoff - limit.clock.now() <= startupDelay) {
        _fail(_failure(MeshCoreSessionFailureKind.initializationTimeout));
        return Future.value();
      }
    }
    if (evidence?.deferredDispatch == false) evidence?.opens++;
    return open();
  }

  void _openTransport(Future<void> Function() open) {
    // Future.sync observes both synchronous throws and eventual async errors.
    unawaited(
      Future.sync(open).then<void>(
        (_) {
          if (evidence?.opens == 1) evidence?.openSucceeded ??= true;
          _opened();
        },
        onError: (Object error, StackTrace stack) {
          if (evidence?.opens == 1) evidence?.openSucceeded ??= false;
          _transportError(error, stack);
        },
      ),
    );
  }

  /// Fail an expired session synchronously, including when a result is ready
  /// to commit before the access timer has had a chance to run.
  void checkAccessDeadline() {
    if (!_active) return;
    for (final watch in _accessWatches) {
      final access = watch.deadline;
      final remaining = access.cutoff - access.clock.now();
      if (remaining <= Duration.zero) {
        _transportError(access.error, StackTrace.current);
        return;
      }
      // Clocks can advance independently, including while the inbox is idle.
      watch.timer ??= access.clock.schedule(remaining, () {
        watch.timer = null;
        checkAccessDeadline();
      });
    }
  }

  void _armInitializationDeadline(CompanionDeadline deadline) {
    _initializationTimer = _scheduleAt(deadline, () {
      if (_state != MeshCoreSessionState.opening &&
          _state != MeshCoreSessionState.initializing) {
        return;
      }
      // A late initialization timer cannot replace an earlier request expiry
      // if both callbacks became runnable while the event loop was stalled.
      if (!_expire(_pending?.deadline ?? deadline)) {
        _armInitializationDeadline(deadline);
      }
    });
  }

  void _opened() {
    if (_state != MeshCoreSessionState.opening ||
        _expire(_initializationDeadline)) {
      return;
    }
    _setState(MeshCoreSessionState.initializing);
    if (startupDelay == Duration.zero) {
      _send(_deviceQuery, _RequestKind.deviceQuery);
    } else {
      final parent = initializationLimit;
      final due = parent == null ? null : parent.clock.now() + startupDelay;
      if (parent != null && due! >= parent.cutoff) {
        _fail(_failure(MeshCoreSessionFailureKind.initializationTimeout));
        return;
      }
      void startAfterDelay() {
        if (_state != MeshCoreSessionState.initializing) return;
        if (parent != null) {
          final remaining = due! - parent.clock.now();
          if (remaining > Duration.zero) {
            _startupTimer = parent.clock.schedule(remaining, startAfterDelay);
            return;
          }
        }
        _send(_deviceQuery, _RequestKind.deviceQuery);
      }

      _startupTimer =
          (parent?.clock ?? _clock)?.schedule(startupDelay, startAfterDelay) ??
          Timer(timerDelay(startupDelay), startAfterDelay);
    }
  }

  void _send(Uint8List content, _RequestKind kind, {_ReadyCommand? command}) {
    if (_state != kind.stage) return;
    assert(_pending == null);
    final timeout = kind == _RequestKind.sendChannelData
        ? sendTimeout
        : requestTimeout;
    CompanionDeadline? deadline;
    if (_clock case final clock?) {
      final now = clock.now();
      final initialization = _state == MeshCoreSessionState.initializing
          ? _initializationDeadline
          : null;
      if (_expire(initialization, now: now)) return;
      final requestCutoff = _cutoffAfter(now, timeout);
      deadline =
          initialization != null && initialization.cutoff <= requestCutoff
          ? initialization
          : CompanionDeadline(requestCutoff, CompanionDeadlineKind.request);
    }
    final pending = _pending = _PendingRequest(
      ++_requestId,
      kind,
      command,
      deadline,
      command?.fact ?? evidence?.reserve(kind.commandOpcode),
    );
    if (deadline != null) {
      _armRequestDeadline(pending, deadline);
    } else {
      pending.timer = Timer(timerDelay(timeout), () {
        if (_isCurrent(pending)) {
          _fail(_failure(MeshCoreSessionFailureKind.requestTimeout));
        }
      });
    }
    unawaited(
      Future<void>.sync(() {
        if (!_isCurrent(pending) || _expire(deadline)) return Future.value();
        // Opening or waiting in the FIFO can outlive access before its timer runs.
        checkAccessDeadline();
        if (!_isCurrent(pending)) return Future.value();
        final trace = evidence;
        if (trace != null) {
          trace.current = pending.fact;
          pending.fact?.commandId = pending.id;
          if (!trace.usb && !trace.deferredDispatch) pending.fact?.dispatch();
        }
        command?.dispatched = true;
        if (command != null) _reception?._readDispatched(command);
        if (deadline != null && _deadlineTransport != null) {
          pending.handedOff = true;
          return _deadlineTransport.sendFrameBefore(
            content,
            deadline: deadline,
            commandId: pending.id,
          );
        }
        return _transport.sendFrame(content);
      }).then<void>(
        (_) {
          // A late local receipt belongs to this command even after invalidation.
          if (evidence?.usb == false && pending.fact?.dispatched == true) {
            pending.fact?.written();
          }
          if (!_isCurrent(pending) || _expire(deadline)) return;
          pending.sent = true;
          command?.localWriteCompleted = true;
          _completeRequest(pending);
        },
        onError: (Object error, StackTrace stack) {
          // A wrapper can reject a late receipt after recording local success.
          final fact = pending.fact;
          if (evidence?.usb == false &&
              fact != null &&
              fact.dispatched &&
              !fact.localWriteCompleted) {
            fact.writeFailed();
          }
          if (_isCurrent(pending)) _transportError(error, stack);
        },
      ),
    );
  }

  void _armRequestDeadline(
    _PendingRequest pending,
    CompanionDeadline deadline,
  ) {
    pending.timer = _scheduleAt(deadline, () {
      if (_isCurrent(pending) && !_expire(deadline)) {
        _armRequestDeadline(pending, deadline);
      }
    });
  }

  Timer _scheduleAt(CompanionDeadline deadline, void Function() callback) {
    final clock = _clock!;
    return clock.schedule(deadline.cutoff - clock.now(), callback);
  }

  Duration _cutoffAfter(Duration now, Duration budget) {
    final cutoff = now + budget;
    // Duration stores signed microseconds. A large positive explicit budget
    // must not wrap into an already expired cutoff.
    return cutoff < now
        ? const Duration(microseconds: 0x7fffffffffffffff)
        : cutoff;
  }

  bool _expire(CompanionDeadline? deadline, {Duration? now}) {
    if (deadline == null || (now ?? _clock!.now()) < deadline.cutoff) {
      return false;
    }
    _fail(_failure(_timeoutKind(deadline.kind)));
    return true;
  }

  CompanionDeadline? get _activeDeadline =>
      _pending?.deadline ??
      switch (_state) {
        MeshCoreSessionState.opening ||
        MeshCoreSessionState.initializing => _initializationDeadline,
        _ => null,
      };

  void _transportError(Object? error, StackTrace stack) {
    if (error is! CompanionDeadlineExpired && _expire(_activeDeadline)) return;
    if (_outerInitializationWatch case final watch?) {
      if (watch.deadline.clock.now() >= watch.deadline.cutoff) {
        _fail(_failure(MeshCoreSessionFailureKind.initializationTimeout));
        return;
      }
    }
    final kind = switch (error) {
      CompanionDeadlineExpired(:final kind) when _clock != null => _timeoutKind(
        kind,
      ),
      null || CompanionTransportDisconnected() =>
        MeshCoreSessionFailureKind.disconnected,
      _ => MeshCoreSessionFailureKind.transport,
    };
    _fail(_failure(kind, error, stack));
  }

  MeshCoreSessionFailureKind _timeoutKind(CompanionDeadlineKind kind) =>
      switch (kind) {
        CompanionDeadlineKind.initialization =>
          MeshCoreSessionFailureKind.initializationTimeout,
        CompanionDeadlineKind.request =>
          MeshCoreSessionFailureKind.requestTimeout,
      };

  void _settleDisposition(
    _PendingRequest pending,
    CompanionCommandDisposition disposition,
  ) {
    pending.fact?.finish(
      success: disposition == CompanionCommandDisposition.response,
      emptyRead: pending.response is NoMoreMessagesResponse,
    );
    if (!pending.handedOff) return;
    pending.handedOff = false;
    _deadlineTransport!.commandSettled(pending.id, disposition);
  }

  bool _isCurrent(_PendingRequest pending) =>
      _state == pending.kind.stage && identical(_pending, pending);

  void _receive(Uint8List content) {
    if (!_active) return;
    final CompanionResponse response;
    try {
      response = decodeCompanionResponse(content);
    } on CompanionProtocolException catch (error, stack) {
      if (!_expire(_activeDeadline)) {
        _fail(_failure(MeshCoreSessionFailureKind.protocol, error, stack));
      }
      return;
    }
    // Expiry detaches the pending request. Keep its slot for evidence, but
    // never publish expired content, including unsolicited inbox entries.
    final pending = _pending;
    checkAccessDeadline();
    if (_active) _reception?._observe(response);
    if (response is DeviceErrorResponse && pending != null) {
      if (!_observeReply(pending, rejected: true)) return;
      _settleDisposition(pending, CompanionCommandDisposition.rejected);
      _fail(_failure(MeshCoreSessionFailureKind.deviceRejected, response));
    } else if (pending != null &&
        pending.accepts(response) &&
        pending.response == null) {
      if (!_observeReply(pending, rejected: false)) return;
      pending.response = response;
      pending.command?.matchingResponseObserved = true;
      _completeRequest(pending);
    } else if (_active) {
      _emit(MeshCoreSessionUnassociatedResponse._(response, _state));
    }
  }

  bool _observeReply(_PendingRequest pending, {required bool rejected}) {
    // At the cutoff retain the observation on the old slot, even though
    // expiration has already settled the command and detached that slot.
    // ERR can settle without a write receipt, so check access here too.
    if (_isCurrent(pending) && !_expire(pending.deadline)) {
      checkAccessDeadline();
    }
    final current = _isCurrent(pending);
    final trace = evidence;
    pending.fact?.reply(
      rejected: rejected,
      requiresSettlement: pending.deadline != null || _accessWatches.isNotEmpty,
      attributable: current && trace?.canAttributeReplies == true,
    );
    return current;
  }

  void _completeRequest(_PendingRequest pending) {
    if (!_isCurrent(pending) || !pending.sent || pending.response == null) {
      return;
    }
    if (_expire(pending.deadline)) return;
    // The transport can accept a receipt before this continuation runs.
    checkAccessDeadline();
    if (!_isCurrent(pending)) return;
    pending.timer?.cancel();
    _settleDisposition(pending, CompanionCommandDisposition.response);
    if (pending.command case final command?) {
      // Commit success before releasing the record: close cannot strand its
      // Future or change an already committed result in the pump window.
      command.completed.complete(pending.response!);
      _pending = null;
      _activeCommand = null;
      _advanceCommands();
      return;
    }
    _pending = null;
    // Advance outside a receive callback, including a synchronous fake stream.
    // The local token isolates continuations; it is not a wire request ID.
    scheduleMicrotask(() {
      if (_state != MeshCoreSessionState.initializing ||
          pending.id != _requestId ||
          _expire(_initializationDeadline)) {
        return;
      }
      // The command has settled, but the next initialization step still
      // requires access when this microtask runs.
      checkAccessDeadline();
      if (_state != MeshCoreSessionState.initializing) return;
      final response = pending.response!;
      if (response is DeviceInfoResponse) {
        _deviceInfo = response;
        _send(_appStart, _RequestKind.appStart);
      } else {
        _info = MeshCoreSessionInfo._(
          _deviceInfo!,
          response as SelfInfoResponse,
        );
        _initializationTimer?.cancel();
        if (_outerInitializationWatch case final watch?) {
          watch.timer?.cancel();
          _accessWatches.remove(watch);
          _outerInitializationWatch = null;
        }
        _setState(MeshCoreSessionState.ready);
        _connecting!.complete(_info!);
      }
    });
  }

  MeshCoreSessionFailure _failure(
    MeshCoreSessionFailureKind kind, [
    Object? cause,
    StackTrace? stack,
  ]) => MeshCoreSessionFailure._(
    kind,
    stage: _state,
    commandOpcode: _pending?.kind.commandOpcode,
    expectedResponseOpcode: _pending?.kind.expectedOpcode,
    deviceErrorCode: cause is DeviceErrorResponse ? cause.errorCode : null,
    deviceErrorName: cause is DeviceErrorResponse ? cause.knownName : null,
    cause: cause,
    stackTrace: stack ?? StackTrace.current,
  );

  void _fail(MeshCoreSessionFailure failure) {
    if (!_active) return;
    _lastFailure = failure;
    _setState(MeshCoreSessionState.failed);
    _invalidate(failure);
    _finishConnectWithError(failure);
    _emit(MeshCoreSessionFailed._(failure));
    _beginCleanup();
  }

  void _invalidate(MeshCoreSessionFailure failure) {
    for (final watch in _accessWatches) {
      watch.timer?.cancel();
    }
    _initializationTimer?.cancel();
    _startupTimer?.cancel();
    if (_pending case final pending?) {
      pending.timer?.cancel();
      _settleDisposition(pending, CompanionCommandDisposition.unresolved);
    }
    if (_activeCommand case final command?) {
      _terminateCommand(command, failure);
    }
    for (final command in _queuedCommands) {
      _terminateCommand(command, failure);
    }
    _activeCommand = null;
    _queuedCommands.clear();
    _pending?.response = null;
    _pending = null;
    _deviceInfo = null;
    _requestId++;
    _reception?._sessionTerminated(failure);
  }

  void _terminateCommand(
    _ReadyCommand command,
    MeshCoreSessionFailure failure,
  ) {
    command.fact?.finish(success: false);
    command.completed.completeError(
      MeshCoreSessionCommandFailure._(command, failure),
      failure.stackTrace,
    );
  }

  void _finishConnectWithError(MeshCoreSessionFailure failure) {
    final connecting = _connecting;
    if (connecting != null && !connecting.isCompleted) {
      connecting.completeError(failure, failure.stackTrace);
    }
  }

  /// Shared cleanup result. This can remain pending while the transport waits
  /// for native exit confirmation. Logical connect/command failure does not
  /// await it. Accepted commands fail promptly with frozen cancellation facts.
  Future<void> close() {
    evidence?.closeRequests++;
    if (_closing case final closing?) return closing;
    final canceled = _failure(MeshCoreSessionFailureKind.canceled);
    _setState(MeshCoreSessionState.closing);
    _invalidate(canceled);
    _finishConnectWithError(canceled);
    return _beginCleanup();
  }

  Future<void> _beginCleanup() {
    if (_closing case final closing?) return closing;
    evidence?.resources[LinkResource.session] = ReleaseState.releasing;
    final completed = Completer<void>();
    final closing = _closing = completed.future;
    // Observe automatic cleanup without hiding the same result from close().
    unawaited(closing.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    unawaited(
      _cleanup().then<void>(
        (_) => completed.complete(),
        onError: (Object error, StackTrace stack) =>
            completed.completeError(error, stack),
      ),
    );
    return closing;
  }

  Future<void> _cleanup() async {
    // Keep reception alive and unpaused until transport cleanup settles.
    try {
      evidence?.resources[LinkResource.transport] = ReleaseState.releasing;
      await _transport.close();
      evidence?.resources[LinkResource.transport] = ReleaseState.released;
    } catch (error, stack) {
      evidence?.resources[LinkResource.transport] = ReleaseState.failed;
      _recordCleanupFailure(error, stack);
    }
    try {
      if (_subscription != null) {
        evidence?.resources[LinkResource.frames] = ReleaseState.releasing;
      }
      await _subscription?.cancel();
      if (_subscription != null) {
        evidence?.resources[LinkResource.frames] = ReleaseState.released;
      }
    } catch (error, stack) {
      evidence?.resources[LinkResource.frames] = ReleaseState.failed;
      _recordCleanupFailure(error, stack);
    }
    if (_state == MeshCoreSessionState.closing) {
      _setState(MeshCoreSessionState.closed);
    }
    // A paused observer must not hold transport cleanup or close() hostage.
    unawaited(
      _events.close().then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) =>
            _recordCleanupFailure(error, stack),
      ),
    );
    evidence?.resources[LinkResource.session] = _cleanupFailures.isEmpty
        ? ReleaseState.released
        : ReleaseState.failed;
    if (_cleanupFailures.isNotEmpty) {
      final failure = _cleanupFailures.first;
      Error.throwWithStackTrace(failure, failure.stackTrace);
    }
  }

  void _recordCleanupFailure(Object error, StackTrace stack) {
    final failure = _failure(MeshCoreSessionFailureKind.cleanup, error, stack);
    _cleanupFailures.add(failure);
    if (_lastFailure == null) {
      _lastFailure = failure;
      _setState(MeshCoreSessionState.failed);
    }
    _emit(MeshCoreSessionFailed._(failure));
  }

  void _setState(MeshCoreSessionState state) {
    final previous = _state;
    _state = state;
    _emit(MeshCoreSessionStateChanged._(previous, state));
  }

  void _emit(MeshCoreSessionEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}

enum _RequestKind {
  deviceQuery(0x16, 0x0d, MeshCoreSessionState.initializing),
  appStart(0x01, 0x05, MeshCoreSessionState.initializing),
  sendChannelData(0x3e, 0x00, MeshCoreSessionState.ready),
  readNextMessage(0x0a, null, MeshCoreSessionState.ready);

  const _RequestKind(this.commandOpcode, this.expectedOpcode, this.stage);

  final int commandOpcode;
  final int? expectedOpcode;
  final MeshCoreSessionState stage;
}

final class _ReadyCommand {
  _ReadyCommand(this.kind, this.content, this.fact);
  final CommandEvidence? fact;

  final _RequestKind kind;
  final Uint8List content;
  final completed = Completer<CompanionResponse>();
  bool dispatched = false;
  bool localWriteCompleted = false;
  bool matchingResponseObserved = false;
}

final class _AccessWatch {
  _AccessWatch(this.deadline);
  final CompanionAccessDeadline deadline;
  Timer? timer;
}

final class _PendingRequest {
  _PendingRequest(this.id, this.kind, this.command, this.deadline, this.fact);
  final CommandEvidence? fact;

  final int id;
  final _RequestKind kind;
  final _ReadyCommand? command;
  final CompanionDeadline? deadline;
  Timer? timer;
  bool handedOff = false;
  bool sent = false;
  CompanionResponse? response;

  bool accepts(CompanionResponse response) => switch (kind) {
    _RequestKind.deviceQuery => response is DeviceInfoResponse,
    _RequestKind.appStart => response is SelfInfoResponse,
    _RequestKind.sendChannelData => response is OkResponse,
    _RequestKind.readNextMessage =>
      response is ChannelDataResponse ||
          response is QueuedMessageResponse ||
          response is NoMoreMessagesResponse,
  };
}
