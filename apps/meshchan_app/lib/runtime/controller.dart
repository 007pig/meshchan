import 'dart:async';
import 'dart:isolate';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        CompanionDeadlineClock,
        ConnectionTarget,
        TcpTarget,
        UsbSerialTarget,
        ProcessCompanionDeadlineClock;

import '../ble/ble_bridge_protocol.dart';
import '../ble/ble_discovery.dart';
import 'protocol.dart';
import 'worker.dart';

part 'connection_session.dart';
part 'retirement.dart';

final class ShutdownOutcome {
  const ShutdownOutcome(
    this.resourcesReleased,
    this.workerExited, {
    this.workerWasSpawned = true,
  });
  final bool resourcesReleased, workerExited, workerWasSpawned;
  bool get canExit => resourcesReleased && (!workerWasSpawned || workerExited);
}

/// Application owner, independent of Widget lifetime. It never holds core or
/// native resources. Deadlines conclude uncertainty; they never kill/reopen.
abstract interface class AppRuntime {
  ConnectionSession get connections;
  RuntimeSnapshot get snapshot;
  Stream<RuntimeSnapshot> get changes;
  Stream<OfflineSnapshot> get offlineChanges;
  OfflineSnapshot? get offline;
  Future<void> start();
  Future<ReplyValue> historyRequest(HistoryRequest request);
  Future<DevicePortsValue> refreshDevicePorts(int generation);
  DeviceCheckHandle startDeviceCheck(
    ConnectionTarget target,
    DeviceCheckOptions options, {
    SavedSource? source,
  });
  Future<void> cancelDeviceCheck(DeviceCheckKey key);
  DiagnosticHandle startRecordedDiagnostic(
    ConnectionTarget target,
    EffectiveParameterRequest parameters, {
    SavedSource? source,
  });
  Future<void> cancelRecordedDiagnostic(DiagnosticHandle handle);
  Future<OfflineSnapshot> refresh({int pageSize = 20, DraftCursor? after});
  Future<DraftPage> listDrafts({int size = 20, DraftCursor? after});
  Future<DraftSnapshot> readDraft(String id);
  Future<DraftSnapshot> saveDraft({
    required String title,
    required String body,
    String? id,
    int? expectedRevision,
    int? session,
    DraftDecision? decision,
  });
  Future<String> deleteDraft(String id, {required int expectedRevision});
  Future<DraftDecision> beginDraftDecision(
    int documentGeneration, {
    EditorTarget target = EditorTarget.draft,
    String? targetId,
  });
  Future<ProfilePage> listProfiles({int size = 20, UpdatedCursor? after});
  Future<ConnectionProfile> readProfile(String id);
  Future<ConnectionProfile> saveProfile(
    ProfileContent content, {
    String? id,
    required int session,
    DraftDecision? decision,
  });
  Future<void> deleteProfile(String id);
  Future<AppSettings> readSettings();
  Future<AppSettings> saveSettings(
    AppSettings settings, {
    DraftDecision? decision,
  });
  Future<AppSettings> restoreSettings();
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest request,
  );
  Future<void> endDraftDecision(DraftDecision decision);
  Future<ShutdownOutcome> shutdown();
}

final class RuntimeController implements AppRuntime {
  RuntimeController({
    required this.resolveDirectory,
    this.prepareForResources,
    this.fixtureWrites = false,
    this.entry = runtimeWorkerEntry,
    this.inheritedCommands,
    this.expectedIdentity,
    this.expectedDirectoryIdentity,
    this.requireAbsent = false,
    this.spawn,
    this.deadline = const Duration(seconds: 30),
    BleDiscoveryOwner? bleDiscovery,
    this.bleClock = const ProcessCompanionDeadlineClock(),
  }) : generation = ++_nextGeneration {
    _ble = bleDiscovery?.bind(generation, onObservationLost: reportHostFailure);
    final binding = _ble;
    _bleBroker = binding == null
        ? null
        : BleRootBroker(binding, onIdle: _notifySession);
    if (binding != null) {
      _subscriptions.add(
        binding.changes.listen((_) => connections._checkBle()),
      );
    }
  }
  @override
  late final connections = ConnectionSession._(this);
  final String? expectedIdentity;
  final String? expectedDirectoryIdentity;
  final bool requireAbsent;
  // Startup can settle after the host deadline. Keep storage evidence
  // separate from the first error shown to the user.
  RuntimeFault? _openFailure;
  RuntimeFault? get openFailure => _openFailure;
  MaintenanceSnapshot? _latestMaintenance;
  String? _storeIdentity;
  String? get storeIdentity => _storeIdentity ?? expectedIdentity;
  final CommandHandoff? inheritedCommands;
  late CommandHandoff _commandsAtRisk = CommandHandoff(
    generation,
    inherited: inheritedCommands,
  );
  CommandHandoff get commandHandoff => _commandsAtRisk;
  // Alternate launch boundary for controlled tests. A rejected Future must
  // guarantee that no child was created, just like Isolate.spawn.
  final Future<Isolate> Function(WorkerBootstrap, SendPort, SendPort)? spawn;
  final _writes = <(int, WriteKind), WriteReview>{};
  CoordinationFault? _firstFault;
  bool _everHeld = false, _startupObserved = false;
  int _lastSequence = -1;
  OwnerFact _knownOwner = OwnerFact.unknown;
  bool _portsRetired = false,
      _releaseFailed = false,
      _bridgeFailed = false,
      _storageFailed = false;
  RuntimeRetirement get retirement => RuntimeRetirement._(this);
  static int _nextGeneration = 0;
  final int generation;
  final Future<String> Function() resolveDirectory;
  final Future<void> Function()? prepareForResources;
  final bool fixtureWrites;
  final void Function(WorkerBootstrap) entry;
  final Duration deadline;
  final CompanionDeadlineClock bleClock;
  final _changes = StreamController<RuntimeSnapshot>.broadcast(sync: true);
  final _offlineChanges = StreamController<OfflineSnapshot>.broadcast(
    sync: true,
  );
  final _pending = <int, _Pending>{};
  final _queued = <RequestEnvelope>[];
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _workerListeners = <StreamSubscription<Object?>>[];
  final _ports = <ReceivePort>[];
  late final _boot = Completer<void>();
  late final _exit = Completer<void>();
  Completer<bool>? _shutdownRelease;
  Future<void>? _starting;
  Future<ShutdownOutcome>? _shutdown;
  Future<void>? _disposing, _disconnecting;
  bool _shutdownSettled = false, _shutdownVerified = false;
  SendPort? _commands;
  late RuntimeSnapshot _snapshot = RuntimeSnapshot(generation: generation);
  @override
  RuntimeSnapshot get snapshot => _snapshot;
  @override
  Stream<RuntimeSnapshot> get changes => _changes.stream;
  @override
  Stream<OfflineSnapshot> get offlineChanges => _offlineChanges.stream;
  @override
  OfflineSnapshot? offline;
  bool _stopIntent = false,
      _terminalFault = false,
      _released = false,
      _workerExited = false,
      _disposed = false,
      _spawnPending = false;
  bool _workerSpawned = false;
  bool get _workerMayOwnResources => _spawnPending || _workerSpawned;
  int _nextId = 0, _offlineVersion = 0;
  int _nextCheck = 0, _nextDiagnostic = 0;
  // Includes local refusals that never reach a Worker envelope.
  int get deviceIntentCount => _nextCheck + _nextDiagnostic;
  DeviceIntent? _lastDeviceIntent;
  DeviceIntent? get lastDeviceIntent => _lastDeviceIntent;
  bool _diagnosticStarting = false;
  bool _checkStarting = false;
  bool _deviceRequestPending = false;
  int? _cancelingPrepare;
  // Root-isolate consent only. The Worker owns scheduling and admission.
  StartDeviceCheck? _retryConsent;
  // Confirmation can precede a fault while the new child's first snapshot
  // is still in flight. Keep cleanup identity separate from display status.
  (int, int)? _confirmedRetry;
  int? _lateRetryChild;
  // Unlike UI selection, this changes only when a Check can reach the Worker.
  StartDeviceCheck? _dispatchedCheck;
  int? _committedCheckLease;
  int? _dispatchedDiagnosticId;
  BleBridgeScope? _committedDiagnostic;
  int _acceptedCheckId = 0, _acceptedDiagnosticId = 0;

  void retireCheckRetry({DeviceCheckKey? key}) {
    final start = _retryConsent;
    if (start == null ||
        key != null && key != (generation: generation, id: start.id)) {
      return;
    }
    _retryConsent = null;
    _commands?.send(RetireCheckRetry(generation, start.id));
  }

  void _verifyCheckRetry(VerifyCheckRetry event) {
    final start = _retryConsent;
    final status = snapshot.retry;
    final allowed =
        start != null &&
        start.id == event.id &&
        status != null &&
        status.active &&
        status.waiting != null &&
        status.child + 1 == event.child &&
        status.id == event.id &&
        snapshot.deviceCheck?.id == start.id &&
        snapshot.deviceCheck?.target == start.target &&
        snapshot.gate == DeviceGateState.free &&
        ordinaryAdmissionOpen &&
        (start.source == null
            ? connections.phase == ConnectionPhase.manual
            : connections.source == start.source &&
                  connections.target == start.target);
    if (allowed) _confirmedRetry = (event.id, event.child);
    _commands?.send(
      ConfirmCheckRetry(
        generation,
        event.id,
        event.child,
        event.schedule,
        allowed,
      ),
    );
  }

  late final BleDiscoveryBinding? _ble;
  late final BleRootBroker? _bleBroker;
  bool _bleBridgeSettled = false;
  _PreparingStart? _preparingStart;
  _BleScanRequest? _bleRequest;
  int _lastBleGrant = 0;
  bool _bleRetired = false, _sessionNoticeQueued = false;
  int _decisionGeneration = 0;
  DraftDecision? _decision;
  bool _hostSaveUsed = false, _hostPaused = false;
  String? _decisionCreatedProfileId, _decisionCreatedDraftId;
  int? _shutdownId;
  bool _shutdownSent = false;
  int get pendingCount => _pending.length;
  int get openPortCount => _ports.length;
  bool get stopIntent => _stopIntent;

  bool get supportsBleDiscovery => _ble != null;
  Stream<BleDiscoverySnapshot>? get bleChanges => _ble?.changes;

  /// Samples the engine clock during passive build verification.
  Future<bool> verifyBleClock() async {
    final start = bleClock.now();
    final futureCutoff = start + deadline;
    final before =
        await request(SampleBleClock(futureCutoff)) as BleClockSample;
    final expiredCutoff = bleClock.now();
    final after =
        await request(SampleBleClock(expiredCutoff)) as BleClockSample;
    return start <= before.observed &&
        before.observed <= expiredCutoff &&
        before.beforeCutoff &&
        expiredCutoff <= after.observed &&
        after.observed <= bleClock.now() &&
        !after.beforeCutoff;
  }

  // Connection saves still use ordinary admission before the first document
  // permit. Keep device access closed across that window and permit changes.
  bool _deviceQuitPending = false;
  void setDeviceQuitPending(bool pending) {
    _deviceQuitPending = pending;
    if (pending) {
      retireCheckRetry();
      _cancelPendingBle(CoordinationFault.stopped);
      _retirePreparingStart(CoordinationFault.stopped);
    }
    _notifySession();
  }

  bool get deviceMutationOpen =>
      !_deviceQuitPending &&
      ordinaryAdmissionOpen &&
      _snapshot.retry?.active != true &&
      _snapshot.gate == DeviceGateState.free &&
      !_deviceRequestPending &&
      !_checkStarting &&
      !_diagnosticStarting &&
      _bleRequest == null &&
      (_ble?.canMutate ?? true);

  /// Only local settlement permits replacing a selection. Reply ownership
  /// remains a separate Worker decision for the next explicit Check or Start.
  bool get switchReleased {
    final check = snapshot.deviceCheck;
    return deviceMutationOpen &&
        _cancelingPrepare == null &&
        (_bleBroker?.idle ?? true) &&
        !snapshot.restrictions.contains(DeviceRestriction.busy) &&
        !snapshot.restrictions.contains(DeviceRestriction.quarantined) &&
        snapshot.checkCleanup == null &&
        snapshot.diagnosticCleanup == null &&
        (check == null || check.released && check.gateReleased) &&
        (snapshot.operation?.resourcesReleased ?? true);
  }

  BleDiscoverySnapshot? get bleSnapshot {
    final value = _ble?.snapshot;
    final request = _bleRequest;
    if (request == null || request.lease != null) return value;
    return request.done ? value?.stoppingReservation : value?.preparing;
  }

  BleTarget? get bleTarget => _ble?.currentTarget;

  BleTarget? selectBle(BleCandidateId candidate) =>
      deviceMutationOpen ? _ble?.select(candidate) : null;

  bool clearBleSelection() => deviceMutationOpen && (_ble?.clear() ?? false);

  /// Validates current root-local identity. A future connection must acquire
  /// its own device lease and revalidate this scope before opening resources.
  BleSelectionScope? resolveBleSelection(BleTarget target) =>
      _ble?.resolve(target);

  /// Retires a mapping when future transport work positively observes its loss.
  void invalidateBleMapping(BleSelectionScope scope) {
    if (scope.runtimeGeneration == generation) {
      _ble?.invalidateMapping(scope.scanGeneration);
    }
  }

  Future<void> startBleScan() {
    final binding = _ble;
    if (binding == null) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    if (!ordinaryAdmissionOpen) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    if (!deviceMutationOpen) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.deviceBusy),
      );
    }
    final scan = _bleRequest = _BleScanRequest(
      _nextId + 1,
      binding.newCutoff(),
      connections.discoveryGeneration,
    );
    scan.timer = binding.scheduleCutoff(scan.cutoff, () {
      if (identical(_bleRequest, scan) && scan.lease == null) {
        _cancelPendingBle(CoordinationFault.requestUnknown);
      }
    });
    unawaited(
      request(const ReserveBleScan()).then<void>(
        (_) {},
        onError: (Object error, StackTrace _) {
          if (!identical(_bleRequest, scan) || scan.lease != null) return;
          _bleRequest = null;
          scan.reject(RuntimeFault.from(error));
          _notifySession();
        },
      ),
    );
    _notifySession();
    return scan.admitted.future;
  }

  // The host reservation exists before the native scan number or lease.
  ({int generation, int id})? get bleScanKey => _bleRequest == null
      ? null
      : (generation: generation, id: _bleRequest!.requestId);

  void stopBleScan({({int generation, int id})? key}) {
    if (key != null && key != bleScanKey) return;
    if (_bleRequest case final scan?) {
      if (scan.stopRequested) return;
      scan.stopRequested = true;
    }
    _cancelPendingBle(CoordinationFault.stopped);
    _ble?.stop();
  }

  void _cancelPendingBle(CoordinationFault fault) {
    final scan = _bleRequest;
    if (scan == null || scan.lease != null || scan.done) return;
    scan.reject(RuntimeFault(host: fault));
    _notifySession();
  }

  int _reviewId = 0;
  (int, ConnectionTarget, SavedSource?, Object)? _reviewKey;
  RecoveryObservation? _review;
  Duration? _sentAt, _expiresAt;
  Timer? _expiry;

  /// Observe only an existing qualified provider. Production has none.
  /// Both kinds of new request share the same retained command risks.
  void observeRecovery(
    ConnectionTarget? target, {
    required SavedSource? source,
    required Object selection,
  }) {
    final key =
        target != null &&
            snapshot.reviewAvailable &&
            snapshot
                .restrictionsFor(target)
                .contains(DeviceRestriction.ownership) &&
            deviceMutationOpen
        ? (snapshot.sequence, target, source, selection)
        : null;
    if (key == _reviewKey) return;
    _reviewKey = key;
    _expiry?.cancel();
    _review = null;
    _expiresAt = null;
    if (key == null) return;
    _sentAt = bleClock.now();
    _commands?.send(
      ObserveRecovery(
        generation,
        snapshot.sequence,
        ++_reviewId,
        key.$2,
        source,
      ),
    );
  }

  void _acceptRecovery(RecoveryObservation event) {
    if (_reviewKey == null ||
        _review != null ||
        event.id != _reviewId ||
        event.sequence != snapshot.sequence ||
        event.sequence != _reviewKey!.$1 ||
        (event.restrictions.isEmpty && event.remaining == null) ||
        !deviceMutationOpen) {
      return;
    }
    _review = event;
    if (event.remaining case final remaining?) {
      // Charge the entire round trip to the remaining Worker budget. Never
      // compare absolute timestamps from unrelated clocks.
      _expiresAt = _sentAt! + remaining;
      _wakeAtExpiry();
    }
    _notifySession();
  }

  void _wakeAtExpiry() {
    final delay = _expiresAt! - bleClock.now();
    if (delay <= Duration.zero) {
      _notifySession();
    } else {
      _expiry = bleClock.schedule(delay, _wakeAtExpiry);
    }
  }

  Set<DeviceRestriction> recoveryFor(
    ConnectionTarget target, {
    required SavedSource? source,
    required Object selection,
  }) {
    final review = _review;
    if (review == null ||
        !deviceMutationOpen ||
        _reviewKey != (snapshot.sequence, target, source, selection)) {
      return snapshot.restrictionsFor(target);
    }
    return {
      ...snapshot.restrictions.where(
        (hold) => hold != DeviceRestriction.ownership,
      ),
      ...review.restrictions,
      if (_expiresAt != null && bleClock.now() >= _expiresAt!)
        DeviceRestriction.expired,
    };
  }

  void _notifySession() {
    if (_sessionNoticeQueued || _disposed) return;
    _sessionNoticeQueued = true;
    scheduleMicrotask(() {
      _sessionNoticeQueued = false;
      if (!_disposed) _changes.add(_snapshot);
    });
  }

  void _retireBle({required bool peerLost}) {
    stopBleScan();
    final binding = _ble;
    if (binding == null) return;
    if (_bleRetired) {
      if (peerLost) _bleBroker!.retire(peerLost: true).ignore();
      return;
    }
    _bleRetired = true;
    unawaited(
      _bleBroker!
          .retire(peerLost: peerLost)
          .then(
            (_) {
              _bleBridgeSettled = true;
              _notifySession();
              _completeShutdownObservation();
              _reconcileShutdown();
            },
            onError: (Object _, StackTrace _) {
              _bridgeFailed = true;
              // Reconciliation can close the snapshot stream immediately
              // when the observer is the last outstanding resource.
              if (binding.observerReleaseFailed && !_terminalFault) {
                _fail(CoordinationFault.releaseUnconfirmed);
                return;
              }
              _reconcileShutdown();
              _notifySession();
              _completeShutdownObservation(unconfirmed: true);
            },
          ),
    );
  }

  void _acceptBleGrant(BleScanGranted grant) {
    if (grant.requestId <= _lastBleGrant || grant.lease <= 0) return;
    _lastBleGrant = grant.requestId;
    final scan = _bleRequest;
    final binding = _ble;
    void release(BleScanReleaseFact fact) {
      _commands?.send(
        BleScanRelease(generation, grant.requestId, grant.lease, fact),
      );
      if (fact != BleScanReleaseFact.unconfirmed &&
          scan?.requestId == grant.requestId &&
          identical(_bleRequest, scan)) {
        _bleRequest = null;
        _notifySession();
      }
    }

    if (scan?.requestId == grant.requestId) {
      scan!.lease = grant.lease;
      scan.timer?.cancel();
      final current =
          scan.discoveryGeneration == connections.discoveryGeneration;
      if (!scan.done &&
          current &&
          binding != null &&
          ordinaryAdmissionOpen &&
          _snapshot.gate == DeviceGateState.occupied &&
          binding.beforeCutoff(scan.cutoff)) {
        // The root linearization point is inside admit(), synchronously after
        // these host checks and while the worker holds this grant's barrier.
        final nativeScan = binding.admit(
          cutoff: scan.cutoff,
          onRelease: (_, fact) {
            release(
              fact == BleDiscoveryRelease.released
                  ? BleScanReleaseFact.released
                  : BleScanReleaseFact.unconfirmed,
            );
          },
        );
        if (nativeScan != null) {
          connections._scan = nativeScan;
          scan.admitted.complete();
          _notifySession();
          return;
        }
      }
      scan.reject(
        RuntimeFault(
          host: !current
              ? CoordinationFault.staleRequest
              : !ordinaryAdmissionOpen
              ? CoordinationFault.stopped
              : binding?.beforeCutoff(scan.cutoff) == false
              ? CoordinationFault.requestUnknown
              : CoordinationFault.deviceBusy,
        ),
      );
    }
    if (binding?.resourcesReleased == false) {
      release(BleScanReleaseFact.unconfirmed);
      unawaited(
        binding!.settled.then(
          (_) {
            if (binding.resourcesReleased) release(BleScanReleaseFact.released);
          },
          onError: (Object _) {
            /* The lease stays unconfirmed. */
          },
        ),
      );
    } else {
      release(BleScanReleaseFact.unused);
    }
  }

  void reportHostFailure() {
    _fail(CoordinationFault.observationFailed);
  }

  @override
  Future<void> start() => _starting ??= _launch();

  Future<void> _launch() async {
    if (_disposed || _terminalFault) return;
    unawaited(_start());
    await _boot.future;
    if (_released && !_workerMayOwnResources) await _disconnectWorker();
  }

  Future<void> _start() async {
    // Listeners exist before directory resolution/spawn, including fast errors.
    final events = ReceivePort(), errors = ReceivePort(), exits = ReceivePort();
    _ports.addAll([events, errors, exits]);
    _workerListeners.addAll([
      events.listen(_event),
      errors.listen((_) => _fail(CoordinationFault.workerFailed)),
      exits.listen((_) {
        _workerExited = true;
        // A live holding observation expires on exit even if an earlier fault
        // already froze the business result. Keep _everHeld for late receipts.
        if (!_released) _knownOwner = OwnerFact.unknown;
        // Only the event channel can still supply an in-flight receipt.
        errors.close();
        exits.close();
        _ports.remove(errors);
        _ports.remove(exits);
        if (!_exit.isCompleted) _exit.complete();
        _bleBroker?.workerExited();
        _retireBle(peerLost: !_released);
        if (!_released) {
          _fail(CoordinationFault.workerExited);
        }
        // A prior timeout may already have made _fail a no-op. onExit is still
        // a new worker fact, independently of whether release is known yet.
        if (!_snapshot.workerExited) {
          _project(_snapshot);
        }
        _completeShutdownObservation();
        _reconcileShutdown();
      }),
    ]);
    Timer? startupTimer;
    try {
      startupTimer = Timer(
        deadline,
        () => _fail(CoordinationFault.requestUnknown),
      );
      await prepareForResources?.call().timeout(deadline);
      final directory = !_stopIntent && !_terminalFault
          ? await resolveDirectory().timeout(deadline)
          : null;
      // Exit during directory resolution needs no worker or storage at all.
      if (_stopIntent && !_terminalFault) {
        _released = true;
        _workerExited = false; // No worker existed; this is not an onExit fact.
        if (!_exit.isCompleted) _exit.complete();
        _snapshot = RuntimeSnapshot(
          generation: generation,
          phase: RuntimePhase.closed,
          owner: OwnerFact.none,
          stopReceived: true,
          stopApplied: true,
          workerExited: false,
          admissionPaused: true,
        );
        _changes.add(_snapshot);
        _boot.complete();
      } else if (!_terminalFault) {
        _spawnPending = true;
        try {
          final bootstrap = WorkerBootstrap(
            generation,
            directory!,
            events.sendPort,
            fixtureWrites: fixtureWrites,
            bleBridge: _bleBroker?.endpoint,
            inheritedCommands: inheritedCommands,
            expectedIdentity: expectedIdentity,
            expectedDirectoryIdentity: expectedDirectoryIdentity,
            requireAbsent: requireAbsent,
          );
          await (spawn?.call(bootstrap, errors.sendPort, exits.sendPort) ??
              Isolate.spawn(
                entry,
                bootstrap,
                onError: errors.sendPort,
                onExit: exits.sendPort,
                errorsAreFatal: true,
                debugName: 'meshchan-runtime-$generation',
              ));
          _workerSpawned = true;
        } catch (_) {
          // Rejected creation cannot have opened storage. This is distinct from
          // onError/onExit after successful creation, which proves no release.
          _spawnPending = false;
          _bleBroker?.workerSpawnRejected();
          _fail(CoordinationFault.spawnFailed, creationRejected: true);
          return;
        } finally {
          _spawnPending = false;
          _notifySession();
          _completeShutdownObservation();
          _reconcileShutdown();
        }
      }
      await _boot.future;
    } catch (_) {
      _fail(CoordinationFault.spawnFailed);
    } finally {
      startupTimer?.cancel();
    }
  }

  void _event(Object? event) {
    if (event is! WorkerEvent || event.generation != generation || _disposed) {
      return;
    }
    switch (event) {
      case VerifyCheckRetry():
        _verifyCheckRetry(event);
      case RecoveryObservation():
        if (!_terminalFault && !_stopIntent) _acceptRecovery(event);
      case WorkerHello():
        if (_workerExited || _released) return;
        if (_commands != null) {
          _fail(CoordinationFault.workerFailed);
          return;
        }
        _commands = event.commands;
        // These envelopes keep original order and ID. Stop intent never needs
        // the UI or directory resolver to rediscover it after the handshake.
        for (final request in _queued) {
          _dispatchRequest(event.commands, request);
        }
        _queued.clear();
        _sendShutdownIfPossible();
        _sendFaultStopIfPossible();
        if (_startupObserved && !_boot.isCompleted) _boot.complete();
      case SnapshotEvent():
        final value = event.snapshot;
        if (value.generation != generation ||
            _released ||
            value.sequence <= _lastSequence ||
            value.owner == OwnerFact.released ||
            value.phase == RuntimePhase.closed) {
          return;
        }
        _lastSequence = value.sequence;
        _observeStorage(value);
        if (value.owner == OwnerFact.held) {
          _storeIdentity ??= event.storeIdentity;
          _everHeld = true;
        }
        if (value.storage == StorageState.closeUnconfirmed ||
            value.owner == OwnerFact.unknown &&
                value.error?.cleanupUnconfirmed == true) {
          _storageFailed = true;
        }
        // Exit can overtake the event port. Retain the device identities
        // and cleanup holds needed to validate a later release receipt.
        if (_workerExited) {
          _mergeSettlement(value);
          if (_storageFailed) _reconcileShutdown();
          return;
        }
        if (value.owner == OwnerFact.held) _knownOwner = OwnerFact.held;
        if (value.owner == OwnerFact.unknown) _knownOwner = OwnerFact.unknown;
        if (!_terminalFault) {
          _observeRegistration(value.operation);
          _observeMaintenance(value.maintenanceAction);
          // Scan cleanup can still settle, and an unfinished diagnostic must
          // remain cancelable. Shutdown owns its own release report.
          if ((value.phase == RuntimePhase.fault ||
                  value.phase == RuntimePhase.busy) &&
              !value.scanQuarantined &&
              value.operation?.done != false &&
              !_stopIntent) {
            _fail(
              value.error?.host ?? CoordinationFault.workerFailed,
              workerFault: value,
            );
            return;
          }
          _project(value);
        } else {
          _mergeSettlement(value);
        }
        _startupObserved =
            value.phase != RuntimePhase.opening &&
            value.phase != RuntimePhase.starting;
        if (_startupObserved && _commands != null && !_boot.isCompleted) {
          _boot.complete();
        }
      case RequestReply():
        final pending = _pending.remove(event.id);
        if (pending == null) {
          return; // Duplicate/late reply cannot complete twice.
        }
        pending.timer.cancel();
        if (event.error?._writeOutcomeUnknown != true &&
            (event.error != null || event.value != null)) {
          _writes.removeWhere(
            (key, write) =>
                key.$1 == event.id &&
                (write.operation == null || event.error != null),
          );
        }
        if (event.error case final error?) {
          // A definitive rejection lets us undo the provisional host freeze.
          // A timeout or an unknown reply leaves decision ownership unresolved.
          if (pending.beginDecision case final decision?
              when identical(_decision, decision) &&
                  (error.host == CoordinationFault.invalidState ||
                      error.host == CoordinationFault.staleRequest)) {
            _decision = null;
            _notifySession();
          }
          pending.completer.completeError(error);
        } else if (event.value != null) {
          if (event.value is Accepted && pending.sent) {
            switch (pending.start) {
              case (BleBridgeStartKind.check, final id):
                _acceptedCheckId = id;
              case (BleBridgeStartKind.diagnostic, final id):
                _acceptedDiagnosticId = id;
              case null:
                break;
            }
          }
          pending.completer.complete(event.value!);
        } else {
          pending.completer.completeError(
            const RuntimeFault(host: CoordinationFault.requestUnknown),
          );
        }
      case BleScanGranted():
        _acceptBleGrant(event);
      case BleScanStopRequested():
        // The worker has validated the lease. A grant still in transit has
        // no local lease yet, so use the matching request ID to stop it.
        if (_bleRequest case final scan?
            when scan.requestId == event.requestId &&
                event.lease > 0 &&
                (scan.lease == null || scan.lease == event.lease)) {
          stopBleScan();
        }
      case ReleaseReport():
        final receipt = event.snapshot;
        if (!_shutdownSent ||
            event.requestId != _shutdownId ||
            _released ||
            receipt.generation != generation) {
          return;
        }
        if (!event.resourcesReleased) {
          _releaseFailed = true;
          if (receipt.storage == StorageState.closeUnconfirmed) {
            _storageFailed = true;
          }
          // A quarantined gate can prevent database close. Exit invalidates
          // current ownership, but cannot undo evidence of acquisition.
          final wasHeld =
              receipt.owner == OwnerFact.held &&
              receipt.storage == StorageState.open &&
              receipt.phase == RuntimePhase.fault &&
              receipt.gate != DeviceGateState.free;
          if (wasHeld) _everHeld = true;
          _fail(CoordinationFault.releaseUnconfirmed);
          if (wasHeld && !_workerExited) {
            _knownOwner = OwnerFact.held;
            _project(_snapshot, retainFault: true, ownerHeld: true);
          }
          _completeShutdownObservation(unconfirmed: true);
          // Exit may have recorded the first fault before this report
          // established that storage release can no longer be confirmed.
          _reconcileShutdown();
          return;
        }
        if (!_validRelease(receipt)) return;
        _observeStorage(receipt);
        _released = true;
        _knownOwner = receipt.owner;
        _retireBle(peerLost: false);
        _commands?.send(ReleaseAcknowledged(generation));
        _mergeSettlement(receipt, fromRelease: true);
        _completeShutdownObservation();
        _reconcileShutdown();
    }
  }

  // Checks and diagnostics have separate ID sequences but acquire leases
  // from one Worker gate. Both last observations survive the next start.
  bool _advancesDeviceLease(int? lease) =>
      lease != null &&
      lease > (_snapshot.deviceCheck?.lease ?? 0) &&
      lease > (_snapshot.operation?.generation ?? 0);

  bool _matchesDispatchedCheck(
    DeviceCheckSnapshot check,
    RuntimeSnapshot value,
  ) {
    final dispatched = _dispatchedCheck;
    final firstObservation = check.id != _snapshot.deviceCheck?.id;
    // A retry requires confirmation against an already observed child.
    // This also applies when the release report is our first observation.
    if (firstObservation && !_advancesDeviceLease(check.lease)) return false;
    return dispatched != null &&
        check.id == dispatched.id &&
        check.target == dispatched.target &&
        (dispatched.options.retryTemporaryDns
            ? value.retry?.id == dispatched.id &&
                  (!firstObservation || value.retry?.child == 1)
            : value.retry == null) &&
        (_committedCheckLease == null || _committedCheckLease == check.lease);
  }

  bool _matchesDiagnosticLease(OperationSnapshot op) {
    if ((op.attemptId ?? 0) > (_snapshot.operation?.attemptId ?? 0) &&
        !_advancesDeviceLease(op.generation)) {
      return false;
    }
    final scope = _committedDiagnostic;
    return scope == null ||
        scope.start != op.attemptId ||
        scope.lease == op.generation;
  }

  bool _matchesCheckSettlement(
    DeviceCheckSnapshot prior,
    DeviceCheckSnapshot check,
    RuntimeSnapshot value,
  ) {
    if (prior.id != check.id ||
        prior.target != check.target ||
        _snapshot.retry?.id != value.retry?.id) {
      return false;
    }
    final child = _lateRetryChild ?? _snapshot.retry?.child;
    final incoming = value.retry?.child;
    if (incoming == child) return prior.lease == check.lease;
    // Permission alone does not prove that the Worker admitted another
    // child. Require the next authorized child and a fresh gate lease.
    return child != null &&
        incoming == child + 1 &&
        _confirmedRetry == (check.id, incoming) &&
        prior.gateReleased &&
        prior.released &&
        _snapshot.checkCleanup == null &&
        _advancesDeviceLease(check.lease);
  }

  // Only sequence-checked snapshots and validated release receipts reach here.
  void _observeStorage(RuntimeSnapshot value) {
    final error = value.error;
    if (!_everHeld &&
        value.owner == OwnerFact.none &&
        error != null &&
        !error.cleanupUnconfirmed &&
        (error.databaseCreationNotStarted ||
            error.failedOpenIdentity != null)) {
      _openFailure ??= error;
    }
    final report = value.maintenance;
    if (report != null &&
        report.revision >= (_latestMaintenance?.revision ?? 0)) {
      _latestMaintenance = report;
    }
  }

  // A later sequence may settle cleanup but cannot change a displayed result.
  // Match the parent, destination and child before accepting Check cleanup.
  void _mergeSettlement(RuntimeSnapshot value, {bool fromRelease = false}) {
    final prior = _snapshot.deviceCheck, check = value.deviceCheck;
    final old = _snapshot.operation, op = value.operation;
    DeviceCheckSnapshot? lateCheck;
    OperationSnapshot? lateOperation;
    if (check != null &&
        _matchesDispatchedCheck(check, value) &&
        (prior == null || prior.id != check.id)) {
      // A Commit reply and its first snapshot can both be delayed. No
      // earlier business result exists for this dispatched Check.
      lateCheck = check;
    } else if (prior != null &&
        check != null &&
        _matchesCheckSettlement(prior, check, value) &&
        (!prior.gateReleased ||
            _snapshot.checkCleanup != null ||
            prior.lease != check.lease) &&
        (fromRelease ||
            _snapshot.retry?.child != value.retry?.child ||
            prior.resultObservedAt == null ||
            prior.resultObservedAt == check.resultObservedAt)) {
      if (prior.lease != check.lease) _lateRetryChild = value.retry?.child;
      lateCheck = DeviceCheckSnapshot(
        id: prior.id,
        lease: check.lease,
        target: prior.target,
        options: prior.options,
        state: prior.state,
        cancellation: prior.cancellation ?? check.cancellation,
        sessionCleanup: check.sessionCleanup,
        observerCleanup: check.observerCleanup,
        failure:
            prior.failure ??
            (_lateRetryChild == null &&
                    prior.resultObservedAt == null &&
                    prior.info == null
                ? check.failure
                : null),
        info: prior.info,
        resultObservedAt: prior.resultObservedAt,
        cleanupFailure: check.cleanupFailure,
        observerFailure: check.observerFailure,
        bleRelease: check.bleRelease,
        gateReleased: check.gateReleased,
        submissions: check.submissions,
        settled: check.settled,
      );
    }
    final attempt = op?.attemptId;
    if (op != null && attempt != null && _matchesDiagnosticLease(op)) {
      // The Worker retains the previous operation until the next start.
      if (old == null ||
          (old.resourcesReleased && attempt > (old.attemptId ?? 0))) {
        if (_writes.values.any(
          (w) => w.kind._recording && w.operation == attempt,
        )) {
          lateOperation = op;
        }
      } else if (old.attemptId == attempt &&
          old.generation == op.generation &&
          (old.runId == null || old.runId == op.runId) &&
          (!old.resourcesReleased ||
              _snapshot.diagnosticCleanup != null ||
              (_snapshot.gate != DeviceGateState.free &&
                  prior?.gateReleased != false))) {
        // The final save, observer cancellation and gate release can arrive
        // in separate snapshots. Only the first requires a pending write.
        lateOperation = old.withSettlement(op);
      }
    }
    // Only a matching attempt and lease can identify the pending writes.
    _observeRegistration(lateOperation, identityOnly: true);
    if (fromRelease || lateOperation != null || lateCheck != null) {
      _project(
        _snapshot,
        release: fromRelease ? value : null,
        retainFault: _terminalFault,
        lateOperation: lateOperation,
        lateCheck: lateCheck,
        settlement: value,
      );
    }
  }

  bool _validRelease(RuntimeSnapshot receipt) {
    final check = receipt.deviceCheck;
    final operation = receipt.operation;
    final previous = _snapshot.operation;
    final previousCheck = _snapshot.deviceCheck;
    // Accepted starts have increasing IDs. Until their first snapshot,
    // only the receipt can establish which operation finished cleanup.
    if ((_acceptedCheckId > (previousCheck?.id ?? 0) &&
            check?.id != _acceptedCheckId) ||
        (_acceptedDiagnosticId > (previous?.attemptId ?? 0) &&
            operation?.attemptId != _acceptedDiagnosticId)) {
      return false;
    }
    // A rejection can leave the prior result or no result. Before the
    // acceptance reply, only the dispatched start can introduce a new ID.
    if (check != null &&
        (check.id != previousCheck?.id || check.id == _dispatchedCheck?.id) &&
        !_matchesDispatchedCheck(check, receipt)) {
      return false;
    }
    if (operation != null &&
        (operation.attemptId == null ||
            (operation.attemptId != previous?.attemptId &&
                operation.attemptId != _dispatchedDiagnosticId) ||
            !_matchesDiagnosticLease(operation))) {
      return false;
    }
    // Local resources can outlive the session and gate. A clear receipt
    // must still identify the attempt whose cleanup was outstanding.
    if (previous != null &&
        (!previous.resourcesReleased || _snapshot.diagnosticCleanup != null) &&
        (operation == null ||
            previous.attemptId != operation.attemptId ||
            previous.generation != operation.generation ||
            previous.runId != null && previous.runId != operation.runId)) {
      return false;
    }
    if (previous != null &&
        operation != null &&
        previous.attemptId == operation.attemptId &&
        (previous.generation != operation.generation ||
            previous.runId != null &&
                operation.runId != null &&
                previous.runId != operation.runId)) {
      return false;
    }
    // Confirmation can race shutdown before the next child's first snapshot.
    // Require evidence of which child actually finished the parent Check.
    final retry = _snapshot.retry;
    final retryPending =
        retry != null &&
        retry.active &&
        _confirmedRetry == (retry.id, retry.child + 1);
    if (previousCheck != null &&
        (!previousCheck.gateReleased ||
            _snapshot.checkCleanup != null ||
            _lateRetryChild != null ||
            retryPending ||
            (retry != null && previousCheck.id == check?.id)) &&
        (check == null ||
            !_matchesCheckSettlement(previousCheck, check, receipt))) {
      return false;
    }
    // Session and observer cleanup cannot override a bridge quarantine.
    if (check?.bleRelease == BleBridgeReleaseFact.failed ||
        check?.bleRelease == BleBridgeReleaseFact.unknown) {
      return false;
    }
    return !_storageFailed &&
        receipt.phase == RuntimePhase.closed &&
        receipt.gate == DeviceGateState.free &&
        receipt.checkCleanup == null &&
        receipt.diagnosticCleanup == null &&
        !receipt.scanQuarantined &&
        receipt.retry?.active != true &&
        (check == null || check.released && check.gateReleased) &&
        (operation == null || operation.resourcesReleased) &&
        (receipt.owner == OwnerFact.released &&
                receipt.storage == StorageState.closed ||
            receipt.owner == OwnerFact.none &&
                receipt.storage == null &&
                !_everHeld);
  }

  void _project(
    RuntimeSnapshot value, {
    RuntimeSnapshot? release,
    OperationSnapshot? lateOperation,
    DeviceCheckSnapshot? lateCheck,
    RuntimeSnapshot? settlement,
    bool ownerHeld = false,
    bool retainFault = false,
  }) {
    if (value.sequence < _snapshot.sequence) return;
    final owner = ownerHeld ? OwnerFact.held : release?.owner ?? value.owner;
    final firstLateCheck =
        lateCheck != null && lateCheck.id != value.deviceCheck?.id;
    var gate = release?.gate ?? value.gate;
    if (settlement != null) {
      if (settlement.gate == DeviceGateState.free &&
          (lateCheck?.gateReleased == true && lateCheck?.released == true ||
              lateOperation?.resourcesReleased == true)) {
        gate = DeviceGateState.free;
      } else if (settlement.gate != DeviceGateState.free &&
          (firstLateCheck ||
              lateCheck != null &&
                  lateCheck.lease != value.deviceCheck?.lease ||
              lateOperation != null &&
                  lateOperation.attemptId != value.operation?.attemptId)) {
        // The first observation of a dispatched device request can arrive after
        // the fault, when the frozen snapshot still shows the previous gate.
        gate = settlement.gate;
      }
    }
    if (value.retry case final retry?
        when !retry.active && retry.id == _retryConsent?.id) {
      _retryConsent = null;
    }
    _snapshot = RuntimeSnapshot(
      generation: generation,
      sequence: value.sequence,
      phase: retainFault ? _snapshot.phase : release?.phase ?? value.phase,
      owner: _workerExited && !_released ? OwnerFact.unknown : owner,
      storage: ownerHeld
          ? StorageState.open
          : release?.storage ?? value.storage,
      gate: gate,
      restrictions: value.restrictions,
      reviewAvailable: value.reviewAvailable,
      wiredDestinationHold: value.wiredDestinationHold,
      checkCleanup:
          (release ?? (lateCheck == null ? value : settlement!)).checkCleanup,
      diagnosticCleanup:
          (release ?? (lateOperation == null ? value : settlement!))
              .diagnosticCleanup,
      scanQuarantined: !retainFault && value.scanQuarantined,
      stopReceived: value.stopReceived,
      stopApplied: value.stopApplied,
      admissionPaused: release != null || retainFault || value.admissionPaused,
      workerExited: _workerExited,
      error: _terminalFault ? _snapshot.error : value.error,
      maintenance: _latestMaintenance ?? value.maintenance,
      operation: lateOperation ?? value.operation,
      deviceCheck: lateCheck ?? value.deviceCheck,
      // Bind the first late Check to its child without changing a previously
      // displayed retry result or restoring the root's retry consent.
      retry: firstLateCheck ? settlement!.retry : value.retry,
      lastDeviceInfo: value.lastDeviceInfo,
      maintenanceAction: value.maintenanceAction,
    );
    _changes.add(_snapshot);
  }

  // The first fault and first handshake can arrive in either order. The
  // second of them sends Stop unless shutdown already owns cancellation.
  void _sendFaultStopIfPossible() {
    // A bound peer receives BleBridgePeerRetired, including on late attach.
    // Racing that fault notice with ordinary Stop would change its cause.
    if (_terminalFault &&
        _bleBroker == null &&
        _shutdown == null &&
        !_workerExited &&
        !_released) {
      _commands?.send(
        RequestEnvelope(generation, ++_nextId, const StopRuntime()),
      );
    }
  }

  void _fail(
    CoordinationFault fault, {
    bool creationRejected = false,
    RuntimeSnapshot? workerFault,
  }) {
    if (_disposed || (_terminalFault && !creationRejected)) return;
    assert(!creationRejected || !_workerMayOwnResources);
    _terminalFault = true;
    _firstFault ??= fault;
    _expiry?.cancel();
    _review = null;
    _reviewKey = null;
    // A Worker can report that open failed before acquiring storage.
    // That observation does not replace the required shutdown receipt.
    if (workerFault != null) _snapshot = workerFault;
    _knownOwner = workerFault?.owner ?? OwnerFact.unknown;
    connections._retire();
    _retireBle(peerLost: true);
    if (_bleRequest?.lease == null) _bleRequest = null;
    _sendFaultStopIfPossible();
    retireCheckRetry();
    stopBleScan();
    _retirePreparingStart(fault);
    if (!_workerMayOwnResources) {
      _released = true;
      if (!_exit.isCompleted) _exit.complete();
    }
    final binding = _ble;
    final error = RuntimeFault(
      host: _firstFault,
      // Quit separately waits for listener retirement. BLE fault reporting
      // uses outstanding native ownership and observed release failures.
      cleanupUnconfirmed:
          (_workerMayOwnResources && !_released) ||
          (binding != null &&
              (!binding.nativeResourcesReleased || binding.releaseUnconfirmed)),
    );
    _snapshot = RuntimeSnapshot(
      generation: generation,
      sequence: _snapshot.sequence,
      phase: workerFault?.phase ?? RuntimePhase.fault,
      owner: !_workerMayOwnResources
          ? OwnerFact.none
          : _released
          ? _snapshot.owner
          : _knownOwner,
      storage: _snapshot.storage,
      gate: _snapshot.gate,
      restrictions: {..._snapshot.restrictions, DeviceRestriction.stopped},
      checkCleanup: _snapshot.checkCleanup,
      diagnosticCleanup: _snapshot.diagnosticCleanup,
      stopReceived: _snapshot.stopReceived,
      stopApplied: _snapshot.stopApplied,
      admissionPaused: true,
      workerExited: _workerExited,
      // Preserve the reported cause without treating it as the outcome of
      // any in-flight request whose reply was lost.
      error: workerFault?.error ?? error,
      maintenance: _snapshot.maintenance,
      operation: _snapshot.operation,
      deviceCheck: _snapshot.deviceCheck,
      retry: _snapshot.retry,
      lastDeviceInfo: _snapshot.lastDeviceInfo,
      maintenanceAction: _snapshot.maintenanceAction,
    );
    for (final pending in _pending.values) {
      pending.failWithoutReply(error);
    }
    _pending.clear();
    _queued.clear();
    _notifySession();
    if (!_boot.isCompleted) _boot.complete();
    _completeShutdownObservation(unconfirmed: true);
    _reconcileShutdown();
  }

  Future<ReplyValue> request(RuntimeRequest request) {
    // Only the session can pair a confirmation with current discovery and
    // suspend the matching choice before sending a mutation.
    if (request is WriteConnection ||
        request is DeleteConnection ||
        request is ConfirmConnection ||
        request is WithdrawConnection) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    return _request(request);
  }

  Future<ReplyValue> _request(RuntimeRequest request) {
    if (request is ShutdownRuntime ||
        request is PrepareBleStart ||
        request is CommitBleStart) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    if (!acceptsControlRequests) {
      return Future.error(
        _snapshot.error ??
            const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    if (request is StartRecordedDiagnostic && !request.validInputs) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    if ((request is HistoryRequest || request is ConnectionRequest) &&
        !ordinaryAdmissionOpen) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    if (request is StopRuntime || request is ShutdownRuntime) {
      _beginStop();
    } else if (request is BeginDraftDecision || request is PauseAdmission) {
      _cancelPendingBle(CoordinationFault.stopped);
      _retirePreparingStart(CoordinationFault.stopped);
    }
    if (request is ResumeAdmission && _stopIntent) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    final deviceRequest =
        request is RefreshDevicePorts ||
        request is StartDeviceCheck ||
        request is StartRecordedDiagnostic;
    if (_deviceQuitPending && (deviceRequest || request is ReserveBleScan)) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    if (deviceRequest &&
        (_snapshot.gate != DeviceGateState.free ||
            _snapshot.retry?.active == true ||
            _bleRequest != null ||
            _ble?.resourcesReleased == false ||
            _deviceRequestPending ||
            _checkStarting ||
            _diagnosticStarting)) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.deviceBusy),
      );
    }
    final ordinary =
        request is HistoryRequest ||
        request is ReserveBleScan ||
        request is RefreshDevicePorts ||
        request is StartDeviceCheck ||
        request is StartRecordedDiagnostic ||
        request is ReadOffline ||
        request is ListDrafts ||
        request is ReadDraft ||
        request is DeleteDraft ||
        request is CreateFixtureDraft ||
        request is ListProfiles ||
        request is ReadProfile ||
        request is DeleteProfile ||
        request is ReadSettings ||
        request is RestoreSettings ||
        request is ResolveParameters ||
        (request is WriteDraft && request.decision == null) ||
        (request is WriteProfile && request.decision == null) ||
        (request is WriteSettings && request.decision == null);
    if (ordinary && (_stopIntent || _hostPaused || _snapshot.admissionPaused)) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    if (_decision != null &&
        (request is HistoryRequest ||
            request is StartRecordedDiagnostic ||
            request is StartDeviceCheck ||
            request is RefreshDevicePorts ||
            request is ListProfiles ||
            request is ReadProfile ||
            request is DeleteProfile ||
            request is ReadSettings ||
            request is RestoreSettings ||
            request is ResolveParameters ||
            (request is WriteProfile && request.decision != _decision) ||
            (request is WriteSettings && request.decision != _decision) ||
            request is ReadOffline ||
            request is ListDrafts ||
            request is ReadDraft ||
            request is DeleteDraft ||
            request is CreateFixtureDraft ||
            (request is WriteDraft && request.decision != _decision))) {
      return Future.error(const RuntimeFault(host: CoordinationFault.stopped));
    }
    if (request is StartDeviceCheck && !request.validInputs) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    final permit = switch (request) {
      WriteProfile() => request.decision,
      WriteSettings() => request.decision,
      WriteDraft() => request.decision,
      _ => null,
    };
    if (permit != null &&
        (permit != _decision ||
            _hostSaveUsed ||
            _stopIntent ||
            (request is WriteProfile &&
                (permit.target != EditorTarget.profile ||
                    permit.documentGeneration != request.session ||
                    (request.id == null && _decisionCreatedProfileId != null) ||
                    (permit.targetId != request.id &&
                        !(permit.targetId == null &&
                            request.id == _decisionCreatedProfileId)))) ||
            (request is WriteSettings &&
                permit.target != EditorTarget.settings) ||
            (request is WriteDraft &&
                (permit.target != EditorTarget.draft ||
                    permit.documentGeneration != request.session ||
                    (permit.targetId != request.id &&
                        !(permit.targetId == null &&
                            request.id == _decisionCreatedDraftId)))))) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.staleRequest),
      );
    }
    if (permit != null) _hostSaveUsed = true;
    if (request is ReserveBleScan && _bleRequest?.requestId != _nextId + 1) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.staleRequest),
      );
    }
    // The worker can finish a failed edit before its reply restores the
    // session's selection. Cached credentials cannot bridge that gap.
    if (request is DeviceStartRequest &&
        request.source != null &&
        (request.source != connections.source ||
            request.target != connections.target)) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.staleRequest),
      );
    }
    // The Worker retains the last admitted Check in its release report.
    // A stale request must not replace the identity used to validate it.
    if (request is StartDeviceCheck &&
        request.id <= (_snapshot.deviceCheck?.id ?? 0)) {
      return Future.error(
        const RuntimeFault(host: CoordinationFault.invalidState),
      );
    }
    if (deviceRequest) {
      if (request is StartDeviceCheck && request.options.retryTemporaryDns) {
        _retryConsent = request;
      }
      _deviceRequestPending = true;
      // Even a refusal with no child (and therefore no new snapshot)
      // consumes the observation that the controls showed at dispatch.
      _reviewKey = null;
      _review = null;
      _expiry?.cancel();
    }
    final reply = switch (request) {
      RefreshDevicePorts() => _refreshPorts(request),
      DeviceStartRequest(target: BleTarget()) => _prepareBleStart(request),
      _ => _sendRequest(request),
    };
    return deviceRequest
        ? reply.whenComplete(() {
            if (identical(_retryConsent, request) &&
                _snapshot.retry?.active != true) {
              _retryConsent = null;
            }
            _deviceRequestPending = false;
            _notifySession();
          })
        : reply;
  }

  Future<ReplyValue> _sendRequest(
    RuntimeRequest request, {
    Timer? prepareTimer,
  }) {
    final id = ++_nextId;
    final completion = Completer<ReplyValue>();
    final timer =
        prepareTimer ??
        Timer(deadline, () => _fail(CoordinationFault.requestUnknown));
    final tracksStartDispatch =
        request is StartDeviceCheck || request is CommitBleStart;
    _pending[id] = _Pending(
      completion,
      timer,
      beginDecision: request is BeginDraftDecision ? request.decision : null,
      start: switch (request) {
        DeviceStartRequest() => (request.kind, request.id),
        CommitBleStart(:final prepared) => (
          prepared.scope.kind,
          prepared.scope.start,
        ),
        _ => null,
      },
      startDispatch: tracksStartDispatch ? _StartDispatch.queued : null,
    );
    final message = RequestEnvelope(generation, id, request);
    if (_commands case final commands?) {
      _dispatchRequest(commands, message);
    } else {
      _queued.add(message);
    }
    return completion.future;
  }

  void _dispatchRequest(SendPort commands, RequestEnvelope envelope) {
    if (envelope.request case final StartDeviceCheck check) {
      _dispatchedCheck = check;
      _committedCheckLease = null;
    } else if (envelope.request case StartRecordedDiagnostic(:final id)) {
      _dispatchedDiagnosticId = id;
      _committedDiagnostic = null;
    } else if (envelope.request case CommitBleStart(:final prepared)
        when prepared.scope.kind == BleBridgeStartKind.diagnostic) {
      _dispatchedDiagnosticId = prepared.scope.start;
      _committedDiagnostic = prepared.scope;
    }
    _commandsAtRisk = _commandsAtRisk.beforeDispatch(envelope);
    _trackWrite(envelope);
    _pending[envelope.id]?.sent = true;
    commands.send(envelope);
    // A wired diagnostic can have started as soon as its envelope is sent.
    if (_pending[envelope.id] case final pending?
        when pending.startDispatch == _StartDispatch.queued ||
            envelope.request is StartRecordedDiagnostic) {
      pending.startDispatch = _StartDispatch.sent;
    }
  }

  Future<ReplyValue> _prepareBleStart(DeviceStartRequest start) async {
    if (_bleBroker == null || !ordinaryAdmissionOpen) {
      throw const RuntimeFault(host: CoordinationFault.bleSelectionUnavailable);
    }
    final cutoff = bleClock.now() + deadline;
    final prepare = _preparingStart = _PreparingStart(start, _nextId + 1);
    final timer = bleClock.schedule(deadline, () {
      if (identical(_preparingStart, prepare)) {
        _retirePreparingStart(CoordinationFault.bleAdmissionTimeout);
      }
    });
    final BleStartPrepared prepared;
    try {
      final reply = await _sendRequest(
        PrepareBleStart(start, cutoff),
        prepareTimer: timer,
      );
      if (!identical(_preparingStart, prepare) || !ordinaryAdmissionOpen) {
        throw RuntimeFault(host: prepare.fault ?? CoordinationFault.stopped);
      }
      if (reply is! BleStartPrepared ||
          reply.scope.runtime != generation ||
          reply.scope.start != start.id ||
          reply.scope.kind != start.kind ||
          reply.scope.lease <= 0 ||
          reply.scope.preflight != prepare.requestId ||
          reply.cutoff > cutoff) {
        _retirePreparingStart(CoordinationFault.staleRequest);
        throw const RuntimeFault(host: CoordinationFault.staleRequest);
      }
      if (bleClock.now() >= reply.cutoff) {
        _retirePreparingStart(CoordinationFault.bleAdmissionTimeout);
        throw const RuntimeFault(host: CoordinationFault.bleAdmissionTimeout);
      }
      prepared = reply;
    } on RuntimeFault catch (fault) {
      if (fault.host != CoordinationFault.requestUnknown) rethrow;
      throw RuntimeFault(
        host: CoordinationFault.bleAdmissionInterrupted,
        cleanupUnconfirmed: fault.cleanupUnconfirmed,
      );
    } finally {
      if (identical(_preparingStart, prepare)) _preparingStart = null;
    }
    // Commit can start the operation and uses its own acknowledgment timer.
    if (start is StartDeviceCheck) {
      _dispatchedCheck = start;
      _committedCheckLease = prepared.scope.lease;
    }
    return _sendRequest(CommitBleStart(prepared));
  }

  void _retirePreparingStart(CoordinationFault fault) {
    final prepare = _preparingStart;
    if (prepare == null) return;
    _preparingStart = null;
    prepare.fault = fault;
    final pending = _pending.remove(prepare.requestId);
    pending?.timer.cancel();
    pending?.completer.completeError(RuntimeFault(host: fault));
    _queued.removeWhere((message) => message.id == prepare.requestId);
    _commands?.send(
      RetireBleStart(generation, prepare.start.kind, prepare.start.id),
    );
  }

  @override
  Future<ReplyValue> historyRequest(HistoryRequest request) =>
      this.request(request);

  @override
  DiagnosticHandle startRecordedDiagnostic(
    ConnectionTarget target,
    EffectiveParameterRequest parameters, {
    SavedSource? source,
  }) {
    final id = ++_nextDiagnostic;
    final start = StartRecordedDiagnostic(
      id,
      target,
      parameters,
      source: source,
    );
    _lastDeviceIntent = start.intent(generation);
    if (_diagnosticStarting) {
      return _diagnosticHandle(
        id,
        Future.error(const RuntimeFault(host: CoordinationFault.deviceBusy)),
      );
    }
    if (!start.validInputs) {
      return _diagnosticHandle(
        id,
        Future.error(const RuntimeFault(host: CoordinationFault.invalidState)),
      );
    }
    // request checks the other in-flight starts before this latch is installed.
    final accepted = request(start).then<void>((_) {});
    _diagnosticStarting = true;
    final observed = accepted.whenComplete(() {
      _diagnosticStarting = false;
      if (_snapshot.reviewAvailable) _notifySession();
    });
    return _diagnosticHandle(id, observed);
  }

  DiagnosticHandle _diagnosticHandle(int id, Future<void> accepted) {
    // Keep fast failures observed even when a caller first sends scoped Cancel
    // or attaches to accepted later. Only the admitted Start owns its latch.
    unawaited(
      accepted.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    return DiagnosticHandle(generation, id, accepted);
  }

  @override
  Future<void> cancelRecordedDiagnostic(DiagnosticHandle handle) async {
    if (handle.generation != generation) {
      throw const RuntimeFault(host: CoordinationFault.staleRequest);
    }
    await _cancelDeviceWork(
      BleBridgeStartKind.diagnostic,
      handle.id,
      CancelRecordedDiagnostic(handle.generation, handle.id),
    );
  }

  @override
  Future<DevicePortsValue> refreshDevicePorts(int generation) async =>
      await request(RefreshDevicePorts(generation)) as DevicePortsValue;

  // Both entry points reach this only after the admission checks above.
  Future<DevicePortsValue> _refreshPorts(RefreshDevicePorts request) async {
    final row = connections._refreshing();
    final result = await _sendRequest(request) as DevicePortsValue;
    if (result.generation == request.generation) {
      connections._refreshed(row, result);
    }
    return result;
  }

  @override
  DeviceCheckHandle startDeviceCheck(
    ConnectionTarget target,
    DeviceCheckOptions options, {
    SavedSource? source,
  }) {
    final id = ++_nextCheck;
    final start = StartDeviceCheck(id, target, options, source: source);
    _lastDeviceIntent = start.intent(generation);
    if (_checkStarting) {
      final rejected = Future<void>.error(
        const RuntimeFault(host: CoordinationFault.deviceBusy),
      );
      unawaited(
        rejected.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
      return DeviceCheckHandle(generation, id, rejected);
    }
    final reply = request(start);
    _checkStarting = true;
    final accepted = reply.then<void>((_) {}).whenComplete(() {
      _checkStarting = false;
      if (_snapshot.reviewAvailable) _notifySession();
    });
    // Observe immediately even if the caller attaches after requesting cancel.
    unawaited(
      accepted.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    return DeviceCheckHandle(generation, id, accepted);
  }

  @override
  Future<void> cancelDeviceCheck(DeviceCheckKey key) async {
    if (key.generation != generation) {
      throw const RuntimeFault(host: CoordinationFault.staleRequest);
    }
    await _cancelDeviceWork(
      BleBridgeStartKind.check,
      key.id,
      CancelDeviceCheck(key.generation, key.id),
    );
  }

  // Retiring a local BLE Prepare completes its Future before the Worker
  // necessarily sees it. Keep the ordering barrier through the scoped reply.
  Future<void> _cancelDeviceWork(
    BleBridgeStartKind kind,
    int id,
    RuntimeRequest cancel,
  ) async {
    final prepare = _preparingStart;
    if (prepare == null ||
        prepare.start.kind != kind ||
        prepare.start.id != id) {
      await request(cancel);
      return;
    }
    _retirePreparingStart(CoordinationFault.startCanceled);
    if (_commands == null) return;
    _cancelingPrepare = prepare.requestId;
    try {
      await request(cancel);
    } finally {
      if (_cancelingPrepare == prepare.requestId) {
        _cancelingPrepare = null;
        _notifySession();
      }
    }
  }

  @override
  Future<OfflineSnapshot> refresh({
    int pageSize = 20,
    DraftCursor? after,
  }) async {
    final version = ++_offlineVersion;
    final result = await request(
      ReadOffline(pageSize: pageSize, after: after),
    ) as OfflineSnapshot;
    if (version == _offlineVersion && !_disposed && !_terminalFault) {
      offline = result;
      _offlineChanges.add(result);
    }
    return result;
  }

  @override
  Future<ProfilePage> listProfiles({
    int size = 20,
    UpdatedCursor? after,
  }) async =>
      await request(ListProfiles(size: size, after: after)) as ProfilePage;
  @override
  Future<ConnectionProfile> readProfile(String id) async =>
      (await request(ReadProfile(id)) as ProfileValue).profile;
  @override
  Future<ConnectionProfile> saveProfile(
    ProfileContent content, {
    String? id,
    required int session,
    DraftDecision? decision,
  }) async {
    final saved = (await request(
      WriteProfile(content, id: id, session: session, decision: decision),
    ) as ProfileValue).profile;
    if (id == null &&
        _decision?.target == EditorTarget.profile &&
        _decision?.documentGeneration == session &&
        _decision?.targetId == null) {
      _decisionCreatedProfileId = saved.id.value;
    }
    return saved;
  }

  @override
  Future<void> deleteProfile(String id) async {
    await request(DeleteProfile(id));
  }

  @override
  Future<AppSettings> readSettings() async =>
      (await request(const ReadSettings()) as SettingsValue).settings;
  @override
  Future<AppSettings> saveSettings(
    AppSettings settings, {
    DraftDecision? decision,
  }) async => (await request(
    WriteSettings(settings, decision: decision),
  ) as SettingsValue).settings;
  @override
  Future<AppSettings> restoreSettings() async =>
      (await request(const RestoreSettings()) as SettingsValue).settings;
  @override
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest value,
  ) async =>
      (await request(ResolveParameters(value)) as ParametersValue).parameters;

  void _beginStop() {
    _stopIntent = true;
    _expiry?.cancel();
    // StopRuntime owns cancellation. A separate revocation could win the
    // race and replace the explicit cancellation reason.
    _retryConsent = null;
    // Fence queued Opens synchronously. An already-active connection still
    // waits for the worker's attempt-scoped cancellation and Close.
    _retireBle(peerLost: false);
    _retirePreparingStart(CoordinationFault.stopped);
  }

  Future<void> stop() async {
    _beginStop();
    if (_workerExited || _terminalFault) return;
    await request(const StopRuntime());
  }

  @override
  Future<DraftPage> listDrafts({int size = 20, DraftCursor? after}) async =>
      await request(ListDrafts(size: size, after: after)) as DraftPage;
  @override
  Future<DraftSnapshot> readDraft(String id) async =>
      (await request(ReadDraft(id)) as DraftValue).draft;
  @override
  Future<DraftSnapshot> saveDraft({
    required String title,
    required String body,
    String? id,
    int? expectedRevision,
    int? session,
    DraftDecision? decision,
  }) async {
    final saved = (await request(
      WriteDraft(
        title: title,
        body: body,
        id: id,
        expectedRevision: expectedRevision,
        session: session,
        decision: decision,
      ),
    ) as DraftValue).draft;
    if (id == null &&
        _decision?.target == EditorTarget.draft &&
        _decision?.documentGeneration == session &&
        _decision?.targetId == null) {
      _decisionCreatedDraftId = saved.id;
    }
    return saved;
  }

  @override
  Future<String> deleteDraft(
    String id, {
    required int expectedRevision,
  }) async =>
      (await request(DeleteDraft(id, expectedRevision)) as DeletedDraft).id;
  @override
  Future<DraftDecision> beginDraftDecision(
    int documentGeneration, {
    EditorTarget target = EditorTarget.draft,
    String? targetId,
  }) async {
    if (_decision != null) {
      throw const RuntimeFault(host: CoordinationFault.invalidState);
    }
    final decision = DraftDecision(
      ++_decisionGeneration,
      documentGeneration,
      target: target,
      targetId: targetId,
    );
    _hostSaveUsed = false;
    _decisionCreatedProfileId = _decisionCreatedDraftId = null;
    _decision =
        decision; // Freeze ordinary host requests before the first await.
    await request(BeginDraftDecision(decision));
    return decision;
  }

  @override
  Future<void> endDraftDecision(DraftDecision decision) async {
    if (!identical(decision, _decision)) return;
    await request(EndDraftDecision(decision));
    // The worker confirmed abandonment. Resource gates still apply.
    _decision = null;
    _notifySession();
  }

  // An explicit pre-close decision boundary for 1D.9. Cancellation already sent
  // to an operation stays factual; resuming never undoes it.
  Future<ReplyValue> pauseAdmission() {
    _hostPaused = true;
    return request(const PauseAdmission());
  }

  Future<ReplyValue> resumeAdmission() async {
    final reply = await request(const ResumeAdmission());
    _hostPaused = false;
    _notifySession();
    return reply;
  }

  @override
  Future<ShutdownOutcome> shutdown() {
    _reconcileShutdown();
    return _shutdown ??= _close();
  }

  ShutdownOutcome get _shutdownFacts => ShutdownOutcome(
    !_spawnPending &&
        _released &&
        _bridgeFact.clear &&
        _nativeFact.clear &&
        _observerFact.clear,
    _workerExited,
    workerWasSpawned: _workerSpawned,
  );

  void _completeShutdownObservation({bool unconfirmed = false}) {
    final release = _shutdownRelease;
    if (release == null || release.isCompleted) return;
    final confirmed = _shutdownFacts.resourcesReleased;
    if (confirmed || unconfirmed || (_workerExited && !_released)) {
      release.complete(confirmed);
    }
  }

  void _sendShutdownIfPossible() {
    final id = _shutdownId, commands = _commands;
    if (id == null ||
        commands == null ||
        _shutdownSent ||
        _workerExited ||
        _disposed) {
      return;
    }
    _shutdownSent = true;
    commands.send(RequestEnvelope(generation, id, const ShutdownRuntime()));
  }

  void _reconcileShutdown() {
    // Without a shutdown envelope or after a storage close failure,
    // no later receipt can establish release.
    // Wait for root retirement before detaching its observer.
    if (!_spawnPending &&
        (_workerExited &&
                (!_shutdownSent ||
                    _storageFailed ||
                    _released && _bridgeFailed) ||
            _released && !_workerSpawned)) {
      unawaited(_disconnectWorker());
      if (_bridgeFact.clear || _bridgeFailed) unawaited(_disposePorts());
    }
    if (!_shutdownSettled || _shutdownVerified || !_shutdownFacts.canExit) {
      return;
    }
    // Keep earlier unknown outcomes immutable, but let subsequent quit requests
    // observe late authoritative facts. This only finishes client disposal; the
    // original stop/close request is never repeated and admission stays frozen.
    _shutdownVerified = true;
    _shutdown = _disposePorts().then((_) => _shutdownFacts);
  }

  Future<ShutdownOutcome> _close() async {
    _beginStop();
    // Attach observation immediately; it may be queued before the handshake.
    if (_starting != null && !_workerExited && !_terminalFault) {
      unawaited(
        stop().then<void>((_) {}, onError: (Object _, StackTrace s) {}),
      );
    }
    await start();
    // An earlier startup/business fault must not settle this later, first close
    // exchange. Ordinary admission stays faulted; shutdown still needs proof.
    final release = _shutdownRelease ??= Completer<bool>();
    if (_released || _workerExited || !_workerMayOwnResources) {
      _retireBle(peerLost: _workerExited && !_released);
      _completeShutdownObservation(unconfirmed: !_released);
    } else {
      _shutdownId = ++_nextId;
      // Keep the intent and ID even when a timed-out handshake has not supplied
      // its port yet. WorkerHello can send this one envelope after the deadline.
      _sendShutdownIfPossible();
    }
    final observation = Stopwatch()..start();
    final timer = Timer(deadline, () {
      _fail(CoordinationFault.requestUnknown);
      // _fail may already have recorded a prior fault. This observation must
      // still terminate without inferring release or canceling the intent.
      _completeShutdownObservation(unconfirmed: true);
    });
    await release.future;
    if (_released) {
      await _exit.future.timeout(
        deadline - observation.elapsed,
        onTimeout: () => _fail(CoordinationFault.requestUnknown),
      );
    }
    timer.cancel();
    final result = _shutdownFacts;
    if (result.canExit) {
      await _disposePorts();
      _shutdownVerified = true;
    }
    _shutdownSettled = true;
    return result;
  }

  Future<void> _disconnectWorker() =>
      _disconnecting ??= _cancelWorkerListeners();

  Future<void> _cancelWorkerListeners() async {
    for (final subscription in _workerListeners) {
      await subscription.cancel();
    }
    _workerListeners.clear();
    for (final port in _ports) {
      port.close();
    }
    _ports.clear();
    _commands = null;
    _dispatchedCheck = null;
    _committedCheckLease = null;
    _dispatchedDiagnosticId = null;
    _committedDiagnostic = null;
  }

  Future<void> _disposePorts() => _disposing ??= _disposeClientPorts();

  Future<void> _disposeClientPorts() async {
    _disposed = true;
    _expiry?.cancel();
    for (final p in _pending.values) {
      p.failWithoutReply(
        const RuntimeFault(host: CoordinationFault.workerExited),
      );
    }
    _pending.clear();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _disconnectWorker();
    _queued.clear();
    _portsRetired = true;
    _changes.add(_snapshot);
    await _changes.close();
    await _offlineChanges.close();
  }
}

enum _StartDispatch { queued, sent }

final class _Pending {
  _Pending(
    this.completer,
    this.timer, {
    this.beginDecision,
    this.start,
    this.startDispatch,
  });
  final Completer<ReplyValue> completer;
  final Timer timer;
  final DraftDecision? beginDecision;
  final (BleBridgeStartKind, int)? start;
  bool sent = false;
  _StartDispatch? startDispatch;

  void failWithoutReply(RuntimeFault fault) {
    timer.cancel();
    final host = switch (startDispatch) {
      _StartDispatch.sent => CoordinationFault.requestUnknown,
      _StartDispatch.queued
          when fault.host == CoordinationFault.requestUnknown =>
        CoordinationFault.checkDispatchTimeout,
      _ => null,
    };
    completer.completeError(
      RuntimeFault(
        host: host ?? fault.host,
        dispatched: sent,
        cleanupUnconfirmed: fault.cleanupUnconfirmed,
      ),
    );
  }
}

final class _PreparingStart {
  _PreparingStart(this.start, this.requestId);
  final DeviceStartRequest start;
  final int requestId;
  CoordinationFault? fault;
}

final class _BleScanRequest {
  _BleScanRequest(this.requestId, this.cutoff, this.discoveryGeneration);
  final int discoveryGeneration;
  final int requestId;
  final Duration cutoff;
  final admitted = Completer<void>();
  Timer? timer;
  int? lease;
  bool stopRequested = false;
  bool get done => admitted.isCompleted;

  void reject(RuntimeFault fault) {
    timer?.cancel();
    if (!done) admitted.completeError(fault);
  }
}

/// Main-isolate admission must include intent saved before any worker ACK or
/// snapshot arrives. Other public runtime implementations use their snapshots.
extension RuntimeAdmission on AppRuntime {
  /// Scoped control can remain available while ordinary work is blocked.
  bool get acceptsControlRequests {
    final runtime = this;
    return runtime is RuntimeController
        ? !runtime._disposed &&
              !runtime._terminalFault &&
              !runtime._workerExited
        : !snapshot.workerExited && snapshot.phase != RuntimePhase.closed;
  }

  bool get ordinaryAdmissionOpen {
    final runtime = this;
    if (runtime is RuntimeController &&
        (runtime._stopIntent ||
            runtime._hostPaused ||
            runtime._decision != null ||
            runtime._terminalFault ||
            runtime._disposed ||
            runtime._workerExited)) {
      return false;
    }
    return snapshot.phase == RuntimePhase.ready &&
        !snapshot.admissionPaused &&
        !snapshot.stopReceived &&
        snapshot.gate != DeviceGateState.quarantined;
  }
}
