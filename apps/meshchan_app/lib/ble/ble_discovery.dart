import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        CompanionTransport,
        ProcessCompanionDeadlineClock,
        maxSerialFrameContentLength;

import 'ble_backend.dart';
import 'ble_bridge_protocol.dart';

part 'ble_gatt_transport.dart';
part 'ble_root_broker.dart';

enum BleDiscoveryPhase {
  inactive,
  preparing,
  waitingForAdapter,
  scanning,
  stopping,
  frozen,
  failed,
  releaseUnconfirmed,
}

enum BleDiscoveryFailure {
  bluetoothOff,
  authorizationDenied,
  authorizationRestricted,
  unsupported,
  adapterReset,
  mappingLost,
  backendUnavailable,
  backendFault,
  releaseUnconfirmed,
}

enum BleDiscoveryRelease { unconfirmed, released }

/// Stable row identity for one scan. This does not grant a selection.
final class BleCandidateId {
  BleCandidateId._(this._peripheral);

  final int _peripheral;
}

final class BleCandidate {
  const BleCandidate._(this.id, this.name, this.rssi, this._path);

  final BleCandidateId id;
  final String name;
  final int? rssi;
  final int _path;
}

final class BleDiscoverySnapshot {
  const BleDiscoverySnapshot._(
    this.phase,
    this.candidates,
    this.failure, {
    this.scanNumber,
  });

  static const inactive = BleDiscoverySnapshot._(
    BleDiscoveryPhase.inactive,
    [],
    null,
  );

  final BleDiscoveryPhase phase;
  final List<BleCandidate> candidates;
  final BleDiscoveryFailure? failure;

  /// Process-local scan number for display alongside candidate ordinals.
  final int? scanNumber;

  bool get full => candidates.length == BleDiscoveryOwner.candidateLimit;

  /// A pending worker reservation leaves the previous list intact.
  BleDiscoverySnapshot get preparing => BleDiscoverySnapshot._(
    BleDiscoveryPhase.preparing,
    candidates,
    null,
    scanNumber: scanNumber,
  );

  BleDiscoverySnapshot get stoppingReservation => BleDiscoverySnapshot._(
    BleDiscoveryPhase.stopping,
    candidates,
    null,
    scanNumber: scanNumber,
  );
}

/// Root-local result of validating the current in-memory selection token.
/// A future connection must revalidate this scope with its own device lease.
final class BleSelectionScope {
  const BleSelectionScope._(
    this.runtimeGeneration,
    this.scanGeneration,
    this.peripheral,
  );

  final int runtimeGeneration;
  final int scanGeneration;
  final int peripheral;
}

abstract interface class BleDiscoveryClock {
  Duration get now;
  Timer schedule(Duration delay, void Function() wake);
}

/// Uses the same process clock as the worker's Companion Session.
final class ProcessBleClock implements BleDiscoveryClock {
  const ProcessBleClock();

  static const _clock = ProcessCompanionDeadlineClock();

  @override
  Duration get now => _clock.now();

  @override
  Timer schedule(Duration delay, void Function() wake) =>
      _clock.schedule(delay, wake);
}

/// Owns scan generations for the lifetime of the App's BLE backend.
final class BleDiscoveryOwner {
  BleDiscoveryOwner(this._backend, {BleDiscoveryClock? clock})
    : _clock = clock ?? const ProcessBleClock();

  static const scanBudget = Duration(seconds: 10);
  static const releaseBudget = Duration(seconds: 10);
  static const candidateLimit = 64;
  static const companionService = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E';

  final BleBackend _backend;
  final BleDiscoveryClock _clock;
  final _random = Random.secure();
  int _lastScan = 0;
  int _lastConnection = 0;
  int _lastSelection = 0;
  BleDiscoveryBinding? _binding;

  /// Subscribes to passive adapter changes without calling any native method.
  BleDiscoveryBinding bind(
    int runtimeGeneration, {
    void Function()? onObservationLost,
  }) {
    final previous = _binding;
    if (runtimeGeneration <= (previous?.runtimeGeneration ?? 0) ||
        (previous != null &&
            (!previous._retired || !previous.resourcesReleased))) {
      throw StateError('The Bluetooth runtime binding is still owned.');
    }
    return _binding = BleDiscoveryBinding._(
      this,
      runtimeGeneration,
      onObservationLost,
    );
  }

  /// Owns an isolated host's discovery and connection on the same backend.
  /// The normal App uses [bind] with worker-owned admission.
  BleOwnedConnectionScope bindOwnedHarness(int runtimeGeneration) =>
      BleOwnedConnectionScope._(bind(runtimeGeneration));

  BleTarget _mintTarget() {
    final random = base64Url.encode(
      List.generate(18, (_) => _random.nextInt(256)),
    );
    return BleTarget(
      selectionId: '$random.${(++_lastSelection).toRadixString(36)}',
    );
  }
}

/// Root-side control and selection for a single root/worker runtime binding.
/// The controller checks host admission and the worker lease before [admit].
final class BleDiscoveryBinding {
  BleDiscoveryBinding._(
    this._owner,
    this.runtimeGeneration,
    void Function()? onObservationLost,
  ) {
    // A caller can initiate retirement before attaching its observer.
    _retirement.future.ignore();
    _events = _backend.events.listen(
      _onEvent,
      onError: (Object _) => _backendFault(),
      onDone: () {
        _observing = false;
        // A recoverable adapter error does not end this stream. Losing the
        // observer itself invalidates the bridge across all future attempts.
        if (!_retired) onObservationLost?.call();
        _backendFault();
      },
    );
  }

  final BleDiscoveryOwner _owner;
  final int runtimeGeneration;
  BleBackend get _backend => _owner._backend;
  BleDiscoveryClock get _clock => _owner._clock;
  late final StreamSubscription<BleEvent> _events;
  final _listeners = <MultiStreamController<BleDiscoverySnapshot>>{};
  final _retirement = Completer<void>();
  final _candidates = <int, BleCandidate>{};
  final _commandPaths = <String, int>{};
  static const _commandPathLimit = 1024;
  static const _ambiguousPath = 0;
  bool _publishing = false;
  bool _observing = true;
  bool _retired = false;
  bool _observerRetiring = false;
  bool _observerRetired = false;
  bool _observerReleaseUnconfirmed = false;
  BleDiscoveryPhase _phase = BleDiscoveryPhase.inactive;
  BleDiscoveryFailure? _failure;
  _Scan? _scan;
  BleGattTransport? _connection;
  BleGattTransport? _workerConnectionHold;
  int? _candidateGeneration;
  BleTarget? _target;
  BleSelectionScope? _selection;
  _Adapter? _adapter;
  int _adapterSequence = 0;
  int _adapterRevision = 0;
  int _nextRead = 0;
  int _appliedRead = 0;

  BleDiscoverySnapshot get snapshot => BleDiscoverySnapshot._(
    _phase,
    List.unmodifiable(_candidates.values),
    releaseUnconfirmed ? BleDiscoveryFailure.releaseUnconfirmed : _failure,
    scanNumber: _candidateGeneration,
  );
  late final changes = Stream<BleDiscoverySnapshot>.multi((listener) {
    if (_observerRetired) {
      listener.closeSync();
      return;
    }
    _listeners.add(listener);
    listener.onCancel = () {
      _listeners.remove(listener);
    };
    listener.onResume = _publish;
  }, isBroadcast: true);

  bool get canScan => canMutate;
  bool get canMutate =>
      !_retired &&
      _observing &&
      _scan == null &&
      _connection == null &&
      _workerConnectionHold == null &&
      !_backend.hasConnectionResources;

  /// Radio ownership is independent of the binding's passive event observer.
  bool get nativeResourcesReleased =>
      _scan == null &&
      _connection == null &&
      _workerConnectionHold == null &&
      !_backend.hasConnectionResources;

  bool get resourcesReleased =>
      nativeResourcesReleased && (!_retired || _observerRetired);
  bool get observerRetired => _observerRetired;
  bool get observerReleaseFailed => _observerReleaseUnconfirmed;
  bool get releaseUnconfirmed =>
      _observerReleaseUnconfirmed || _scan?.unconfirmed == true;

  /// After retirement, waits for connection, scan, and observer cleanup.
  Future<void> get settled => _retired
      ? _retirement.future
      : (_scan?.settlement.future ?? Future<void>.value());

  Duration newCutoff() => cutoffAfter(BleDiscoveryOwner.scanBudget);
  Duration get now => _clock.now;
  Duration cutoffAfter(Duration budget) => _clock.now + budget;
  bool beforeCutoff(Duration cutoff) => _clock.now < cutoff;
  Timer scheduleCutoff(Duration cutoff, void Function() wake) {
    final remaining = cutoff - _clock.now;
    return _clock.schedule(
      remaining.isNegative ? Duration.zero : remaining,
      wake,
    );
  }

  /// The passive reader is fenced against newer adapter events and replies.
  Future<void> refreshAdapter() async {
    if (_retired || !_observing) return;
    final revision = _adapterRevision;
    final read = ++_nextRead;
    try {
      final value = await _backend.snapshot();
      _applyReply(value, revision, read);
    } catch (_) {
      if (!_retired && revision == _adapterRevision && read > _appliedRead) {
        _backendFault();
        _connection?._stop(BleGattTransport._backendError(BleFailure.protocol));
      }
    }
  }

  /// Root's admission linearization point. The caller has already checked the
  /// current request, worker lease and host freeze in this synchronous turn.
  int? admit({
    required Duration cutoff,
    required void Function(int scan, BleDiscoveryRelease release) onRelease,
  }) {
    if (!canScan || !beforeCutoff(cutoff)) return null;
    final generation = ++_owner._lastScan;
    final scan = _scan = _Scan(generation, cutoff, onRelease);
    _resetMapping();
    _candidateGeneration = generation;
    _failure = null;
    _phase = BleDiscoveryPhase.preparing;
    scan.workTimer = scheduleCutoff(cutoff, () => _workWake(generation));
    _publish();
    // The controller records acceptance before the first active native call.
    scheduleMicrotask(() => unawaited(_activate(generation)));
    return generation;
  }

  BleTarget? get currentTarget {
    final target = _target;
    return target != null && resolve(target) != null ? target : null;
  }

  BleTarget? select(BleCandidateId candidate) {
    final scan = _candidateGeneration;
    if (!canMutate ||
        scan == null ||
        _adapter?.ready != true ||
        !identical(_candidates[candidate._peripheral]?.id, candidate)) {
      return null;
    }
    final target = _owner._mintTarget();
    _selection = BleSelectionScope._(
      runtimeGeneration,
      scan,
      candidate._peripheral,
    );
    _target = target;
    _publish();
    return target;
  }

  bool clear() {
    if (!canMutate) return false;
    if (_target != null) {
      _clearSelection();
      _publish();
    }
    return true;
  }

  BleSelectionScope? resolve(BleTarget target) =>
      target == _target ? _validMapping(_selection) : null;

  BleSelectionScope? _validMapping(BleSelectionScope? selection) {
    if (_retired ||
        _scan != null ||
        _adapter?.ready != true ||
        selection == null ||
        selection.runtimeGeneration != runtimeGeneration ||
        selection.scanGeneration != _candidateGeneration ||
        !_candidates.containsKey(selection.peripheral)) {
      return null;
    }
    return selection;
  }

  /// Read-only product preflight. This never consults the native backend.
  int? _workerPathFor(BleTarget target) {
    final selection = resolve(target);
    if (selection == null || !canMutate) return null;
    return _candidates[selection.peripheral]!._path;
  }

  /// The root broker calls this in the synchronous turn that consumes a
  /// committed worker grant. The bridge hold outlives native retirement.
  BleGattTransport? _claimWorkerConnection(
    BleTarget target, {
    required BleSelectionScope? retained,
    required int path,
    required Duration cutoff,
    required Duration evidenceCutoff,
    required int Function() outstandingWorkerFrames,
  }) {
    final selection = retained == null
        ? resolve(target)
        : _validMapping(retained);
    if (selection == null ||
        !canMutate ||
        _candidates[selection.peripheral]!._path != path ||
        !beforeCutoff(cutoff)) {
      return null;
    }
    return _workerConnectionHold = BleGattTransport._(
      this,
      target,
      cutoff,
      null,
      false,
      workerSelection: selection,
      evidenceCutoff: evidenceCutoff,
      outstandingWorkerFrames: outstandingWorkerFrames,
    );
  }

  /// The broker retires its delivery and control work before clearing its
  /// own hold. A native release alone leaves this hold intact.
  void _releaseWorkerConnection(BleGattTransport transport) {
    if (identical(_workerConnectionHold, transport) && _connection == null) {
      _workerConnectionHold = null;
      _publish();
      _maybeRetireObserver();
    }
  }

  /// Accepts binding/scan-scoped evidence from the connection owner.
  void invalidateMapping(int scanGeneration) {
    if (_retired || scanGeneration != _candidateGeneration) return;
    _invalidate(BleDiscoveryFailure.mappingLost);
    _connection?._stop(const BleGattException(BleGattFailure.selectionLost));
  }

  /// Closes discovery admission now. Stop is independent of pending replies.
  void stop() {
    final scan = _scan;
    if (scan != null) _stop(scan);
  }

  void retire() {
    if (_retired) return;
    _retired = true;
    _connection?._stop();
    _resetMapping();
    _commandPaths.clear();
    stop();
    _publish();
    _maybeRetireObserver();
  }

  void _workWake(int generation) {
    final scan = _active(generation);
    if (scan == null) return;
    if (!beforeCutoff(scan.cutoff)) {
      _stop(scan);
    } else {
      scan.workTimer = scheduleCutoff(scan.cutoff, () => _workWake(generation));
    }
  }

  _Scan? _active(int generation) {
    final scan = _scan;
    return scan != null && scan.generation == generation ? scan : null;
  }

  _Scan? _beforeWork(int generation) {
    final scan = _active(generation);
    if (_retired || scan == null || scan.stopping) return null;
    if (!beforeCutoff(scan.cutoff)) {
      _stop(scan);
      return null;
    }
    return scan;
  }

  Future<void> _activate(int generation) async {
    if (_beforeWork(generation) == null) return;
    final revision = _adapterRevision;
    final read = ++_nextRead;
    _phase = BleDiscoveryPhase.waitingForAdapter;
    _publish();
    try {
      final value = await _backend.activate();
      final scan = _beforeWork(generation);
      if (scan == null) return;
      scan.activated = true;
      _applyReply(value, revision, read);
      _maybeStart(generation);
    } catch (error) {
      if (_beforeWork(generation) != null) _failMethod(error);
    }
  }

  void _maybeStart(int generation) {
    final scan = _beforeWork(generation);
    if (scan == null ||
        !scan.activated ||
        scan.submitted ||
        _adapter?.ready != true) {
      return;
    }
    // Set before invoking the backend. A malformed or lost reply does not
    // establish whether native received this invocation.
    scan.submitted = true;
    unawaited(_startNative(generation));
  }

  Future<void> _startNative(int generation) async {
    try {
      await _backend.startScan(generation, const [
        BleDiscoveryOwner.companionService,
      ]);
      final scan = _beforeWork(generation);
      if (scan == null) return;
      scan.started = true;
      if (_adapter?.ready == true) _markScanning();
    } catch (error) {
      if (_beforeWork(generation) != null) _failMethod(error);
    }
  }

  void _failMethod(Object error) {
    final failure = switch (error) {
      BleBackendException(failure: BleFailure.unavailable) =>
        BleDiscoveryFailure.backendUnavailable,
      BleBackendException(failure: BleFailure.invalidHandle) =>
        BleDiscoveryFailure.mappingLost,
      _ => BleDiscoveryFailure.backendFault,
    };
    _invalidate(failure);
  }

  void _applyReply(BleBackendSnapshot reply, int revision, int read) {
    if (_retired ||
        !_observing ||
        revision != _adapterRevision ||
        read <= _appliedRead) {
      return;
    }
    _appliedRead = read;
    _adapterChanged(_Adapter(reply.state, reply.authorization));
    _connection?._onAdapter(reply.state, reply.authorization);
  }

  void _onEvent(BleEvent event) {
    switch (event) {
      case BleAdapterChanged(
        :final sequence,
        :final state,
        :final authorization,
      ):
        if (_retired || (sequence != null && sequence <= _adapterSequence)) {
          return;
        }
        if (sequence != null) _adapterSequence = sequence;
        _adapterRevision++;
        _adapterChanged(_Adapter(state, authorization));
      case BleDiscovery():
        _discover(event);
      case BleScanStopped(:final generation, :final stop):
        _observeStop(generation, stop);
      case BleBackendFault():
        _backendFault();
      case BleConnectionEvent():
        // Normal attempt close leaves a still-valid scan mapping alone.
        break;
    }
  }

  void _adapterChanged(_Adapter adapter) {
    _adapter = adapter;
    final scan = _scan;
    final failure = adapter.failure;
    if (failure != null) {
      _invalidate(failure);
    } else if (!adapter.ready &&
        (_target != null ||
            _candidates.isNotEmpty ||
            (scan?.started == true && _phase == BleDiscoveryPhase.scanning))) {
      _invalidate(BleDiscoveryFailure.mappingLost);
    } else if (scan != null) {
      _maybeStart(scan.generation);
      if (adapter.ready && _beforeWork(scan.generation)?.started == true) {
        _markScanning();
      }
    }
  }

  void _backendFault() {
    if (_retired) return;
    _adapterRevision++;
    _adapter = null;
    _invalidate(BleDiscoveryFailure.backendFault);
  }

  void _invalidate(BleDiscoveryFailure failure) {
    _resetMapping();
    _failure ??= failure;
    final scan = _scan;
    if (scan != null) {
      _stop(scan);
    } else {
      _phase = BleDiscoveryPhase.failed;
    }
    _publish();
  }

  void _discover(BleDiscovery event) {
    final scan = _beforeWork(event.generation);
    if (scan == null || !scan.submitted || _adapter?.ready != true) return;
    final previous = _candidates[event.peripheral];
    if (previous == null &&
        _candidates.length == BleDiscoveryOwner.candidateLimit) {
      return;
    }
    final name = _displayName(event.name);
    final path = _commandPath(event.peerIdentity);
    final combinedPath = previous == null || previous._path == path
        ? path
        : _ambiguousPath;
    if (previous?.name == name &&
        previous?.rssi == event.rssi &&
        previous?._path == combinedPath) {
      return;
    }
    final id = previous?.id ?? BleCandidateId._(event.peripheral);
    _candidates[event.peripheral] = BleCandidate._(
      id,
      name,
      event.rssi,
      combinedPath,
    );
    scan.started = true;
    _markScanning();
  }

  int _commandPath(String? identity) {
    if (identity == null) return _ambiguousPath;
    final previous = _commandPaths[identity];
    if (previous != null) return previous;
    if (_commandPaths.length == _commandPathLimit) return _ambiguousPath;
    return _commandPaths[identity] = _commandPaths.length + 1;
  }

  void _markScanning() {
    _phase = BleDiscoveryPhase.scanning;
    _publish();
  }

  void _stop(_Scan scan) {
    if (scan.stopping) return;
    scan.stopping = true;
    scan.workTimer?.cancel();
    scan.workTimer = null;
    _phase = BleDiscoveryPhase.stopping;
    if (!scan.submitted || scan.nativeReleased) {
      _finish(scan);
      return;
    }
    final cutoff = scan.releaseCutoff =
        _clock.now + BleDiscoveryOwner.releaseBudget;
    final generation = scan.generation;
    scan.releaseTimer = scheduleCutoff(cutoff, () => _releaseWake(generation));
    _publish();
    unawaited(_stopNative(generation));
  }

  Future<void> _stopNative(int generation) async {
    try {
      final result = await _backend.stopScan(generation);
      _observeStop(generation, result);
    } catch (_) {
      // A call failure is not a terminal fact. Keep the matching event
      // observer alive and let the independent release cutoff report unknown.
      final scan = _active(generation);
      if (scan != null) _checkReleaseCutoff(scan);
    }
  }

  void _observeStop(int generation, BleScanStop result) {
    final scan = _active(generation);
    if (scan == null || !scan.submitted) return;
    _checkReleaseCutoff(scan);
    // A prior stopped fact without an observer fence does not establish that
    // a later running callback is impossible. Require the paired native proof.
    scan.nativeReleased = result.released;
    if (!scan.stopping && (result.stopped || result.observerSettled)) {
      if (beforeCutoff(scan.cutoff)) {
        _resetMapping();
        _failure ??= BleDiscoveryFailure.backendUnavailable;
      }
      _stop(scan);
    }
    if (identical(_scan, scan) && scan.nativeReleased) _finish(scan);
  }

  void _releaseWake(int generation) {
    final scan = _active(generation);
    if (scan == null || scan.unconfirmed) return;
    _checkReleaseCutoff(scan);
    if (!scan.unconfirmed) {
      scan.releaseTimer = scheduleCutoff(
        scan.releaseCutoff!,
        () => _releaseWake(generation),
      );
    }
  }

  void _checkReleaseCutoff(_Scan scan) {
    final cutoff = scan.releaseCutoff;
    if (cutoff == null || beforeCutoff(cutoff) || scan.unconfirmed) return;
    scan.unconfirmed = true;
    scan.releaseTimer?.cancel();
    scan.releaseTimer = null;
    _phase = BleDiscoveryPhase.releaseUnconfirmed;
    _publish();
    _reportRelease(scan, BleDiscoveryRelease.unconfirmed);
  }

  void _finish(_Scan scan) {
    scan.workTimer?.cancel();
    scan.releaseTimer?.cancel();
    _scan = null;
    _phase = _failure == null
        ? BleDiscoveryPhase.frozen
        : BleDiscoveryPhase.failed;
    scan.settlement.complete();
    _publish();
    _reportRelease(scan, BleDiscoveryRelease.released);
    _maybeRetireObserver();
  }

  void _reportRelease(_Scan scan, BleDiscoveryRelease release) {
    scheduleMicrotask(() => scan.onRelease(scan.generation, release));
  }

  void _maybeRetireObserver() {
    if (!_retired ||
        _scan != null ||
        _connection != null ||
        _workerConnectionHold != null ||
        _observerRetiring) {
      return;
    }
    _observerRetiring = true;
    unawaited(_finishRetirement());
  }

  Future<void> _finishRetirement() async {
    try {
      await _events.cancel();
    } catch (_) {
      _observerReleaseUnconfirmed = true;
      _phase = BleDiscoveryPhase.releaseUnconfirmed;
      _publish();
      _retirement.completeError(const BleGattException(BleGattFailure.cleanup));
      return;
    }
    _observerRetired = true;
    _retirement.complete();
    for (final listener in _listeners.toList()) {
      listener.closeSync();
    }
  }

  void _clearSelection() {
    _target = null;
    _selection = null;
  }

  void _resetMapping() {
    _clearSelection();
    _candidates.clear();
    _candidateGeneration = null;
  }

  void _publish() {
    if (_publishing || _observerRetired || _listeners.isEmpty) return;
    _publishing = true;
    scheduleMicrotask(() {
      _publishing = false;
      BleDiscoverySnapshot? value;
      for (final listener in _listeners.toList()) {
        // A paused view only receives the latest snapshot on resume.
        if (!listener.isPaused && !listener.isClosed) {
          listener.addSync(value ??= snapshot);
        }
      }
    });
  }
}

final class _Scan {
  _Scan(this.generation, this.cutoff, this.onRelease);

  final int generation;
  final Duration cutoff;
  final void Function(int, BleDiscoveryRelease) onRelease;
  final settlement = Completer<void>();
  Timer? workTimer;
  Timer? releaseTimer;
  Duration? releaseCutoff;
  bool activated = false;
  bool submitted = false;
  bool started = false;
  bool stopping = false;
  bool nativeReleased = false;
  bool unconfirmed = false;
}

final class _Adapter {
  const _Adapter(this.state, this.authorization);

  final BleAdapterState state;
  final BleAuthorization authorization;

  bool get ready =>
      state == BleAdapterState.poweredOn &&
      authorization == BleAuthorization.allowedAlways;

  BleDiscoveryFailure? get failure => switch (authorization) {
    BleAuthorization.denied => BleDiscoveryFailure.authorizationDenied,
    BleAuthorization.restricted => BleDiscoveryFailure.authorizationRestricted,
    _ => switch (state) {
      BleAdapterState.poweredOff => BleDiscoveryFailure.bluetoothOff,
      BleAdapterState.unsupported => BleDiscoveryFailure.unsupported,
      BleAdapterState.resetting => BleDiscoveryFailure.adapterReset,
      BleAdapterState.unauthorized
          when authorization == BleAuthorization.allowedAlways =>
        BleDiscoveryFailure.backendUnavailable,
      _ => null,
    },
  };
}

final _displayControls = RegExp(
  r'[\x00-\x1F\x7F-\x9F\u061C\u200E\u200F\u2028-\u202E\u2066-\u2069]',
);

String _displayName(String? advertised) {
  if (advertised == null) return 'Unnamed Bluetooth device';
  final name = String.fromCharCodes(advertised.runes.take(80))
      .replaceAll(_displayControls, ' ')
      .trim();
  return name.isEmpty ? 'Unnamed Bluetooth device' : name;
}
