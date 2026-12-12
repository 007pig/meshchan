part of 'ble_discovery.dart';

enum BleGattFailure {
  invalidUse,
  selectionLost,
  busy,
  deadline,
  evidenceExpired,
  incompatibleGatt,
  subscriptionLost,
  frameLength,
  receiveOverflow,
  stopped,
  disconnected,
  authorization,
  backend,
  cleanup,
}

/// A safe error projection with no target, handle, or packet details.
final class BleGattException implements Exception {
  const BleGattException(this.failure, [this.backendFailure]);

  final BleGattFailure failure;
  final BleFailure? backendFailure;

  @override
  String toString() =>
      'Bluetooth transport: ${failure.name}'
      '${backendFailure == null ? '' : ' (${backendFailure!.name})'}';
}

/// Explicit admission context for a host that exclusively owns discovery
/// and its Session. Product worker admission will supply its own lease.
final class BleOwnedConnectionScope {
  BleOwnedConnectionScope._(this.discovery);

  final BleDiscoveryBinding discovery;
  Future<void>? _retirement;

  BleGattTransport createTransport(
    BleTarget target, {
    Duration? initializationCutoff,
    int? qualifiedSendLimit,
    bool observeWithoutResponseMaximum = false,
  }) {
    if (qualifiedSendLimit != null &&
        (qualifiedSendLimit < 1 ||
            qualifiedSendLimit > BleGattTransport.maxFrameLength)) {
      throw const BleGattException(BleGattFailure.frameLength);
    }
    return BleGattTransport._(
      discovery,
      target,
      initializationCutoff,
      qualifiedSendLimit,
      observeWithoutResponseMaximum,
    );
  }

  /// The isolated host calls this on retirement or loss of its Session owner.
  /// A discovery observer settling cannot substitute for connection release.
  Future<void> retire() => _retirement ??= _retire();

  Future<void> _retire() async {
    final connection = discovery._connection;
    discovery.retire();
    await Future.wait([
      discovery.settled,
      if (connection != null) connection.close(),
    ], eagerError: true);
  }
}

/// One root-owned GATT attempt. Each value carries one inner Companion frame.
final class BleGattTransport implements CompanionTransport {
  BleGattTransport._(
    this._binding,
    this._target,
    this._initializationCutoff,
    this._qualifiedSendLimit,
    this._observeWithoutResponseMaximum, {
    this._workerSelection,
    this._evidenceCutoff,
    this._outstandingWorkerFrames,
  }) {
    _frames.onPause = _stop;
    _frames.onCancel = () => _stop();
    // An unsolicited fault can start cleanup before the owner calls close.
    unawaited(_closed.future.then<void>((_) {}, onError: (Object _) {}));
  }

  static const maxFrameLength = maxSerialFrameContentLength;
  static const receiveLimit = 16;
  static const initializationBudget = Duration(seconds: 15);
  static const sendBudget = Duration(seconds: 5);
  static const releaseBudget = Duration(seconds: 10);
  static const _rxUuid = '6E400002-B5A3-F393-E0A9-E50E24DCCA9E';
  static const _txUuid = '6E400003-B5A3-F393-E0A9-E50E24DCCA9E';

  final BleDiscoveryBinding _binding;
  final BleTarget _target;
  final Duration? _initializationCutoff;
  final int? _qualifiedSendLimit;
  final bool _observeWithoutResponseMaximum;
  final BleSelectionScope? _workerSelection;
  final Duration? _evidenceCutoff;
  final int Function()? _outstandingWorkerFrames;
  BleBackend get _backend => _binding._backend;

  final _frames = StreamController<Uint8List>(sync: true);
  final _received = Queue<Uint8List>();
  final _closed = Completer<void>();
  final _releaseObservation = Completer<BleRelease>();
  final _deliveryRetired = Completer<void>();
  StreamSubscription<BleEvent>? _events;

  BleSelectionScope? _selection;
  int _generation = 0;
  bool _used = false;
  bool _ready = false;
  bool _closing = false;
  bool _preparationFenced = false;
  bool _draining = false;
  bool _createIssued = false;
  bool _createRejected = false;
  bool _connectRequested = false;
  bool _connectedEvent = false;
  bool _notifyRequested = false;
  bool _retiringNative = false;
  bool _probeAfterRetire = false;
  bool _finishing = false;
  BleGattException? _streamFault;
  BleGattException? _stopReason;
  BleBridgeStage? _preparationStage, _failureStage;
  BleTerminalReason? _remoteTerminalReason;

  BleConnectionCleanup? _cleanup;
  BleConnection? _connection;
  BleGattCharacteristic? _rx;
  BleGattCharacteristic? _tx;
  Timer? _initializationTimer;
  Timer? _releaseTimer;
  Completer<void>? _opening;
  Future<void>? _openWork;
  void Function()? _interruptOpenStep;
  void Function()? _interruptCancel;
  _GattWrite? _write;
  int _lastWrite = 0;
  int? _withResponseMaximum;
  int? _withoutResponseMaximum;
  int? _sendLimit;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  int? get withResponseMaximum => _withResponseMaximum;
  int? get withoutResponseMaximum => _withoutResponseMaximum;
  int? get sendLimit => _sendLimit;
  int get lastWriteOperation => _lastWrite;
  int? get nativeGeneration => _generation == 0 ? null : _generation;
  BleGattFailure? get stopFailure => _stopReason?.failure;
  BleTerminalReason? get remoteTerminalReason => _remoteTerminalReason;
  BleWriteSubmission submission(int operation) =>
      _connection?.submission(operation) ?? BleWriteSubmission.unknown;

  /// A bounded observation of complete root release. On an unknown result,
  /// [close] continues to wait for proof and the root lease stays held.
  Future<BleRelease> get releaseObservation => _releaseObservation.future;

  // The broker has already consumed the grant for this worker transport.
  // Keep checking the physical mapping even after the form drops its token.
  BleSelectionScope? get _currentMapping => _workerSelection == null
      ? _binding.resolve(_target)
      : _binding._validMapping(_workerSelection);

  @override
  Future<void> open() {
    if (_used || _closing) {
      return Future.error(const BleGattException(BleGattFailure.invalidUse));
    }
    _used = true;
    if (!_frames.hasListener || _frames.isPaused) {
      return Future.error(const BleGattException(BleGattFailure.invalidUse));
    }
    final cutoff = _boundedCutoff(initializationBudget, _initializationCutoff);
    final scope = _currentMapping;
    if (scope == null) {
      return Future.error(const BleGattException(BleGattFailure.selectionLost));
    }
    if (!_binding.beforeCutoff(cutoff)) {
      return Future.error(const BleGattException(BleGattFailure.deadline));
    }
    final workerClaim = identical(_binding._workerConnectionHold, this);
    if (_workerSelection != null ? !workerClaim : !_binding.canMutate) {
      return Future.error(const BleGattException(BleGattFailure.busy));
    }

    // Selection, cutoff, and exclusive ownership are checked in the same
    // synchronous turn that registers both the attempt and its close path.
    _binding._connection = this;
    _selection = scope;
    _generation = ++_binding._owner._lastConnection;
    final opening = _opening = Completer<void>();
    try {
      _events = _backend.events.listen(
        _onEvent,
        onError: (Object _) => _stop(_backendError(BleFailure.protocol)),
        onDone: () => _stop(_backendError(BleFailure.unavailable)),
      );
      _watchInitialization(cutoff);
      _openWork = Future<void>.microtask(() => _prepare(scope, cutoff));
    } catch (error) {
      _stop(_safeError(error));
    }
    return opening.future;
  }

  void _watchInitialization(Duration cutoff) {
    _initializationTimer = _binding.scheduleCutoff(cutoff, () {
      if (_closing || _ready || _preparationFenced) return;
      if (_binding.beforeCutoff(cutoff)) {
        _watchInitialization(cutoff);
      } else {
        _stop(const BleGattException(BleGattFailure.deadline));
      }
    });
  }

  /// Stops GATT dispatch and defers root deadlines while the worker applies
  /// cancellation. Independent native failures and release remain observable.
  void _fencePreparation() {
    _preparationFenced = true;
    _initializationTimer?.cancel();
    _write?.timer?.cancel();
    _cleanup?.fenceDispatch();
  }

  Future<void> _prepare(BleSelectionScope scope, Duration cutoff) async {
    try {
      _preparationStage = BleBridgeStage.connect;
      final BleConnection connection;
      try {
        connection = await _openStep(() {
          _createIssued = true;
          try {
            return _backend.createConnection(
              generation: _generation,
              scanGeneration: scope.scanGeneration,
              peripheral: scope.peripheral,
              initializationCutoff: cutoff,
              evidenceCutoff: _evidenceCutoff,
            );
          } finally {
            // Darwin records the generation before sending create.
            _cleanup = _backend.cleanupForConnection(_generation);
          }
        }, cutoff);
      } on BleBackendException catch (error) {
        _createRejected = _backend.cleanupForConnection(_generation) == null;
        if (!_closing &&
            !_preparationFenced &&
            _binding.beforeCutoff(cutoff) &&
            error.failure == BleFailure.invalidHandle &&
            identical(_currentMapping, scope) &&
            _createRejected) {
          // Only an affirmative create rejection for the current scan can
          // prove mapping loss. Ordinary GATT errors do not revoke selection.
          _binding.invalidateMapping(scope.scanGeneration);
        }
        rethrow;
      }
      _requireCurrent(cutoff);
      if (connection.generation != _generation ||
          connection.peripheral != scope.peripheral ||
          (_cleanup != null && _cleanup!.generation != _generation)) {
        throw _backendError(BleFailure.protocol);
      }
      _cleanup ??= connection;
      _connection = connection;
      await _openStep(() {
        _connectRequested = true;
        return connection.connect();
      }, cutoff);
      // Service discovery returns here so Stop can fence characteristic
      // discovery before the root dispatches it.
      _preparationStage = BleBridgeStage.discover;
      await _openStep(connection.discoverServices, cutoff);
      final services = await _openStep(
        connection.discoverCharacteristics,
        cutoff,
      );
      _requireCurrent(cutoff);
      _bindGatt(services);

      final maximum = await _openStep(
        () => connection.maximumWriteLength(BleWriteType.withResponse),
        cutoff,
      );
      _withResponseMaximum = maximum;
      if (maximum < 1) {
        throw const BleGattException(BleGattFailure.incompatibleGatt);
      }
      _sendLimit = min(maximum, _qualifiedSendLimit ?? maxFrameLength);
      if (_observeWithoutResponseMaximum) {
        _withoutResponseMaximum = await _openStep(
          () => connection.maximumWriteLength(BleWriteType.withoutResponse),
          cutoff,
        );
      }
      _preparationStage = BleBridgeStage.subscribe;
      final notifying = await _openStep(() {
        _notifyRequested = true;
        return connection.setNotify(_tx!, true);
      }, cutoff);
      _requirePreparation(cutoff);
      if (!notifying) {
        throw _backendError(BleFailure.operationFailed);
      }

      _initializationTimer?.cancel();
      _preparationStage = null;
      _ready = true;
      final opening = _opening!;
      _opening = null;
      opening.complete();
      _scheduleDelivery();
    } catch (error) {
      if (_closing) return;
      _stopUnlessFenced(
        _preparationFenced || _binding.beforeCutoff(cutoff)
            ? _safeError(error)
            : const BleGattException(BleGattFailure.deadline),
      );
    }
  }

  Duration _boundedCutoff(Duration budget, Duration? originating) {
    if (_workerSelection != null && originating != null) return originating;
    final cutoff = _binding.cutoffAfter(budget);
    return originating != null && originating < cutoff ? originating : cutoff;
  }

  void _requireCurrent(Duration cutoff) {
    if (_closing || !identical(_binding._connection, this)) {
      throw const BleGattException(BleGattFailure.stopped);
    }
    if (!identical(_currentMapping, _selection)) {
      throw const BleGattException(BleGattFailure.selectionLost);
    }
    if (!_binding.beforeCutoff(cutoff)) {
      throw const BleGattException(BleGattFailure.deadline);
    }
  }

  Future<T> _openStep<T>(Future<T> Function() native, Duration cutoff) async {
    _requirePreparation(cutoff);
    final reply = _GattReply(Future.sync(native));
    _interruptOpenStep = reply.abort;
    try {
      if (_closing) reply.abort();
      final result = await reply.future;
      _requirePreparation(cutoff);
      return result;
    } finally {
      _interruptOpenStep = null;
    }
  }

  void _requirePreparation(Duration cutoff) {
    if (_preparationFenced) {
      throw const BleGattException(BleGattFailure.stopped);
    }
    _requireCurrent(cutoff);
    _requireEvidence();
  }

  void _requireEvidence() {
    if (_evidenceCutoff case final evidenceCutoff?
        when !_binding.beforeCutoff(evidenceCutoff)) {
      throw const BleGattException(BleGattFailure.evidenceExpired);
    }
  }

  void _bindGatt(List<BleGattService> services) {
    final serviceIds = <int>{};
    final characteristicIds = <int>{};
    for (final service in services) {
      if (service.instance <= 0 || !serviceIds.add(service.instance)) {
        throw _backendError(BleFailure.protocol);
      }
      for (final characteristic in service.characteristics) {
        if (characteristic.generation != _generation ||
            characteristic.service != service.instance ||
            characteristic.instance <= 0 ||
            !characteristicIds.add(characteristic.instance)) {
          throw _backendError(BleFailure.protocol);
        }
      }
    }
    final service = _unique(
      services.where(
        (item) => item.uuid.toUpperCase() == BleDiscoveryOwner.companionService,
      ),
    );
    BleGattCharacteristic characteristic(String uuid) => _unique(
      service.characteristics.where((item) => item.uuid.toUpperCase() == uuid),
    );
    final rx = characteristic(_rxUuid);
    final tx = characteristic(_txUuid);
    if (!rx.canWriteWithResponse || !tx.canNotify) {
      throw const BleGattException(BleGattFailure.incompatibleGatt);
    }
    _rx = rx;
    _tx = tx;
  }

  static T _unique<T>(Iterable<T> values) {
    final items = values.iterator;
    if (items.moveNext()) {
      final item = items.current;
      if (!items.moveNext()) return item;
    }
    throw const BleGattException(BleGattFailure.incompatibleGatt);
  }

  @override
  Future<void> sendFrame(Uint8List content) =>
      sendFrameBefore(content, cutoff: _binding.cutoffAfter(sendBudget));

  /// Uses a caller's originating cutoff in the root monotonic clock domain.
  Future<void> sendFrameBefore(Uint8List content, {required Duration cutoff}) {
    if (!_ready || _closing) {
      return Future.error(const BleGattException(BleGattFailure.invalidUse));
    }
    if (content.isEmpty || content.length > _sendLimit!) {
      return Future.error(const BleGattException(BleGattFailure.frameLength));
    }
    if (_write != null) {
      return Future.error(const BleGattException(BleGattFailure.busy));
    }
    final bytes = Uint8List.fromList(content);
    cutoff = _boundedCutoff(sendBudget, cutoff);
    try {
      _requireCurrent(cutoff);
    } on BleGattException catch (error) {
      _stop(error);
      return Future.error(error);
    }

    final write = _write = _GattWrite(_lastWrite + 1);
    _watchWrite(write, cutoff);
    final reply = _GattReply(
      Future.sync(() {
        _requireCurrent(cutoff);
        // The Ready message can precede evidence expiry while the first
        // command waits through startup or in the worker-to-root queue.
        final firstWrite = _lastWrite == 0;
        if (firstWrite) _requireEvidence();
        // The broker maps a native operation only once dispatch is attempted.
        _lastWrite = write.operation;
        return _connection!.write(
          write.operation,
          _rx!,
          bytes,
          writeCutoff: cutoff,
          evidenceCutoff: firstWrite ? _evidenceCutoff : null,
        );
      }),
    );
    write.abort = reply.abort;
    unawaited(
      reply.future.then<void>(
        (_) => _finishWrite(write, cutoff),
        onError: (Object error) =>
            _finishWrite(write, cutoff, _safeError(error)),
      ),
    );
    if (_closing) reply.abort();
    return write.completed.future;
  }

  void _watchWrite(_GattWrite write, Duration cutoff) {
    write.timer = _binding.scheduleCutoff(cutoff, () {
      if (_closing || _preparationFenced || !identical(_write, write)) return;
      if (_binding.beforeCutoff(cutoff)) {
        _watchWrite(write, cutoff);
      } else {
        _stop(const BleGattException(BleGattFailure.deadline));
      }
    });
  }

  void _finishWrite(
    _GattWrite write,
    Duration cutoff, [
    BleGattException? error,
  ]) {
    if (_closing || !identical(_write, write)) return;
    if (_preparationFenced && error != null) {
      _stopUnlessFenced(error, stage: BleBridgeStage.write);
      return;
    }
    try {
      _requireCurrent(cutoff);
    } on BleGattException catch (error) {
      _stopUnlessFenced(error);
      return;
    }
    if (error != null) {
      _stop(error, BleBridgeStage.write);
      return;
    }
    _write = null;
    write.timer?.cancel();
    write.completed.complete();
  }

  void _stopUnlessFenced(BleGattException error, {BleBridgeStage? stage}) {
    // Keep an unresolved operation available to Close when it is fenced or
    // expires after Stop. Independent failures still end the attempt.
    if (_preparationFenced &&
        (error.failure == BleGattFailure.stopped ||
            error.failure == BleGattFailure.deadline ||
            error.failure == BleGattFailure.evidenceExpired ||
            error.backendFailure == BleFailure.aborted)) {
      return;
    }
    _stop(error, stage);
  }

  void _onEvent(BleEvent event) {
    if (event case final BleConnectionEvent scoped) {
      if (scoped.generation != _generation) return;
      if (scoped.peripheral != _selection!.peripheral) {
        _stop(_backendError(BleFailure.protocol));
        return;
      }
      if (scoped is BleTerminal) {
        _onTerminal(scoped);
        return;
      }
      // The native state handles a late connect by reissuing cancel for
      // the original source. Submission evidence remains in the backend.
      if (_closing) return;
      switch (scoped) {
        case BleConnected():
          if (!_connectRequested || _connectedEvent) {
            _stop(_backendError(BleFailure.protocol));
          }
          _connectedEvent = true;
        case final BleCharacteristicEvent change:
          _onCharacteristic(change);
        case BleServicesInvalidated():
          // The Darwin backend invalidates all I/O for this attempt.
          _stop(_backendError(BleFailure.invalidHandle));
        case BleWriteSubmissionChanged(:final operation):
          if (operation <= 0 || operation > _lastWrite) {
            _stop(_backendError(BleFailure.protocol));
          }
        case BleTerminal():
          break;
      }
    } else if (event case BleBackendFault(:final failure)) {
      _stop(_backendError(failure));
    } else if (event case BleAdapterChanged(
      :final state,
      :final authorization,
    )) {
      _onAdapter(state, authorization);
    }
  }

  void _onAdapter(BleAdapterState state, BleAuthorization authorization) {
    if (_Adapter(state, authorization).ready) return;
    final blocked =
        authorization == BleAuthorization.denied ||
        authorization == BleAuthorization.restricted;
    _stop(
      blocked
          ? const BleGattException(BleGattFailure.authorization)
          : _backendError(BleFailure.unavailable),
    );
  }

  void _onTerminal(BleTerminal event) {
    if (!event.localRequested) _remoteTerminalReason ??= event.reason;
    if (!_closing) {
      if (event.localRequested) {
        _stop();
      } else if (event.reason == BleTerminalReason.disconnected) {
        _stop(BleGattException(BleGattFailure.disconnected, event.error));
      } else {
        _stop(
          _backendError(
            event.error ??
                (event.reason == BleTerminalReason.connectFailed
                    ? BleFailure.operationFailed
                    : BleFailure.unavailable),
          ),
        );
      }
    }
    if (_cleanup case final cleanup?
        when cleanup.generation == _generation &&
            event.release == BleRelease.released) {
      _probeRetirement(cleanup, afterProof: true);
    }
  }

  void _onCharacteristic(BleCharacteristicEvent event) {
    final tx = _tx;
    if (!_notifyRequested ||
        tx == null ||
        event.service != tx.service ||
        event.characteristic != tx.instance) {
      _stop(_backendError(BleFailure.protocol));
      return;
    }
    final error = event.error;
    if (error != null || !event.notifying) {
      final subscriptionLost = _ready && !event.notifying && error == null;
      _stop(
        subscriptionLost
            ? const BleGattException(BleGattFailure.subscriptionLost)
            : _backendError(error ?? BleFailure.invalidState),
        _ready ? BleBridgeStage.receive : BleBridgeStage.subscribe,
      );
      return;
    }
    if (event is! BleNotification) return;
    final bytes = event.bytes;
    if (bytes == null || bytes.isEmpty || bytes.length > maxFrameLength) {
      _stop(
        const BleGattException(BleGattFailure.frameLength),
        BleBridgeStage.receive,
      );
    } else if (_received.length + (_outstandingWorkerFrames?.call() ?? 0) >=
        receiveLimit) {
      _stop(const BleGattException(BleGattFailure.receiveOverflow));
    } else {
      _received.add(Uint8List.fromList(bytes).asUnmodifiableView());
      _scheduleDelivery();
    }
  }

  void _scheduleDelivery() {
    if (!_ready || _draining || _received.isEmpty) return;
    _draining = true;
    scheduleMicrotask(() {
      // Synchronous delivery and stopping on pause keep the only data
      // queue here. Keep the current value counted until add has returned.
      while (_ready && !_closing && _received.isNotEmpty) {
        if (_frames.isPaused || !_frames.hasListener) {
          _stop();
          break;
        }
        _frames.add(_received.first);
        if (!_closing) _received.removeFirst();
      }
      _draining = false;
    });
  }

  @override
  Future<void> close() {
    _stop();
    return _closed.future;
  }

  void _stop([BleGattException? error, BleBridgeStage? stage]) {
    if (_closing) return;
    _closing = true;
    _ready = false;
    _streamFault = error?.failure == BleGattFailure.disconnected ? null : error;
    _stopReason = error ?? const BleGattException(BleGattFailure.stopped);
    _failureStage = error == null ? null : stage ?? _preparationStage;
    _initializationTimer?.cancel();
    _write?.timer?.cancel();
    _received.clear();
    _interruptOpenStep?.call();
    // Closing can be requested reentrantly by a synchronous frame listener.
    scheduleMicrotask(_finishDelivery);

    if (!identical(_binding._connection, this)) {
      unawaited(_finishRelease());
      return;
    }
    _watchRelease(_binding.cutoffAfter(releaseBudget));
    final cleanup = _cleanup ??= _backend.cleanupForConnection(_generation);
    if (cleanup == null) {
      if (!_createIssued || _createRejected) unawaited(_finishRelease());
      return;
    }
    if (cleanup.generation != _generation) return;
    if (_connection case final connection?
        when _tx != null &&
            (_notifyRequested || _tx!.notifying) &&
            cleanup.release != BleRelease.released) {
      // Neither a stalled disable nor a missing cancel reply gates native
      // retirement once the terminal/no-owner fence is available.
      unawaited(
        Future.sync(() => connection.setNotify(_tx!, false))
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }
    unawaited(_requestCancel(cleanup));
    _probeRetirement(cleanup);
  }

  void _watchRelease(Duration cutoff) {
    _releaseTimer = _binding.scheduleCutoff(cutoff, () {
      if (_releaseObservation.isCompleted) return;
      if (_binding.beforeCutoff(cutoff)) {
        _watchRelease(cutoff);
      } else {
        _observeRelease(BleRelease.unknown);
      }
    });
  }

  void _finishDelivery() {
    final reason = _stopReason!;
    final write = _write;
    _write = null;
    if (_streamFault case final fault?
        when _frames.hasListener && !_frames.isPaused) {
      _frames.addError(fault);
    }
    // With a consuming listener, terminal is delivered before a derived
    // write abort. A paused or canceled listener never gates cleanup.
    unawaited(_frames.close());
    _opening?.completeError(reason);
    _opening = null;
    write?.abort?.call();
    write?.completed.completeError(reason);
    _deliveryRetired.complete();
  }

  Future<void> _requestCancel(BleConnectionCleanup cleanup) async {
    final reply = _GattReply(Future.sync(cleanup.cancel));
    _interruptCancel = reply.abort;
    try {
      if (await reply.future == BleRelease.released) {
        _probeRetirement(cleanup, afterProof: true);
      }
    } catch (_) {
      // A late terminal or the retirement fence can still prove release.
    } finally {
      _interruptCancel = null;
    }
  }

  void _probeRetirement(
    BleConnectionCleanup cleanup, {
    bool afterProof = false,
  }) {
    if (_finishing) return;
    if (_retiringNative) {
      _probeAfterRetire |= afterProof;
      return;
    }
    _retiringNative = true;
    unawaited(_retireNative(cleanup));
  }

  Future<void> _retireNative(BleConnectionCleanup cleanup) async {
    var released = false;
    try {
      // Native retire fences a terminal attempt or an identity that never
      // had a native owner. An active/uncertain owner cannot be retired.
      released = await cleanup.retire() == BleRelease.released;
    } catch (_) {
      // Keep observing the generation. The deadline reports uncertainty.
    } finally {
      _retiringNative = false;
    }
    if (released) {
      await _finishRelease();
    } else if (_probeAfterRetire) {
      _probeAfterRetire = false;
      _probeRetirement(cleanup);
    }
  }

  void _observeRelease(BleRelease fact) {
    if (!_releaseObservation.isCompleted) _releaseObservation.complete(fact);
  }

  Future<void> _finishRelease() async {
    if (_finishing) return;
    _finishing = true;
    _interruptCancel?.call();
    await _deliveryRetired.future;
    await _openWork;
    try {
      await _events?.cancel();
    } catch (_) {
      _releaseTimer?.cancel();
      _observeRelease(BleRelease.unknown);
      _closed.completeError(const BleGattException(BleGattFailure.cleanup));
      return;
    }
    _events = null;
    _releaseTimer?.cancel();
    if (identical(_binding._connection, this)) {
      _binding._connection = null;
      _binding._publish();
      _binding._maybeRetireObserver();
    }
    _observeRelease(BleRelease.released);
    _closed.complete();
  }

  static BleGattException _backendError(BleFailure failure) =>
      BleGattException(BleGattFailure.backend, failure);

  static BleGattException _safeError(Object error) => switch (error) {
    BleGattException() => error,
    BleBackendException(failure: BleFailure.dispatchFenced) =>
      const BleGattException(BleGattFailure.stopped),
    BleBackendException(failure: BleFailure.evidenceExpired) =>
      const BleGattException(BleGattFailure.evidenceExpired),
    BleBackendException(
      failure: BleFailure.initializationDeadlineExpired ||
          BleFailure.writeDeadlineExpired,
    ) =>
      const BleGattException(BleGattFailure.deadline),
    BleBackendException() => _backendError(error.failure),
    _ => _backendError(BleFailure.protocol),
  };
}

final class _GattWrite {
  _GattWrite(this.operation);

  final int operation;
  final completed = Completer<void>();
  Timer? timer;
  void Function()? abort;
}

/// Lets a terminal fence retire a Dart waiter even if a platform reply was
/// lost. The original Future holds only this bridge, not the root attempt.
final class _GattReply<T> {
  _GattReply(Future<T> native) {
    future = _reply!.future;
    unawaited(
      native.then<void>(
        (value) => _finish((reply) => reply.complete(value)),
        onError: (Object error, StackTrace stack) =>
            _finish((reply) => reply.completeError(error, stack)),
      ),
    );
  }

  Completer<T>? _reply = Completer<T>();
  late final Future<T> future;

  void abort() => _finish(
    (reply) =>
        reply.completeError(const BleGattException(BleGattFailure.stopped)),
  );

  void _finish(void Function(Completer<T>) settle) {
    final reply = _reply;
    _reply = null;
    if (reply != null) settle(reply);
  }
}
