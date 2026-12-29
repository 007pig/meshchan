import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../ble/ble_bridge_protocol.dart';
import '../ble/ble_worker_proxy.dart';
import 'ble_command_path.dart';
import 'build_version.dart';
import 'protocol.dart';
import 'recording_adapter.dart';
import 'device_check.dart';

export 'protocol.dart' show DeviceRestriction;

part 'ble_start_admission.dart';
part 'connection_worker.dart';
part 'device_attempt.dart';
part 'device_admission.dart';
part 'check_retry.dart';

/// Production entry deliberately captures no host resources or closures.
void runtimeWorkerEntry(WorkerBootstrap bootstrap) {
  final commands = ReceivePort();
  final dispatcher = WorkerDispatcher(
    bootstrap,
    send: bootstrap.events.send,
    finish: commands.close,
  );
  commands.listen(dispatcher.receive);
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
}

/// Synchronous lease acquisition precedes resolution, repository I/O and factory
/// construction. Unknown release is retained rather than cleared in finally.
final class DeviceGate {
  DeviceGate({this.onLateRelease});

  final void Function(int lease)? onLateRelease;
  LinkEvidence? _evidence;
  DeviceGateState state = DeviceGateState.free;
  int generation = 0;
  int acquire() {
    if (state != DeviceGateState.free) {
      throw const RuntimeFault(host: CoordinationFault.deviceBusy);
    }
    state = DeviceGateState.occupied;
    return ++generation;
  }

  void settle(int lease, {required bool released, bool lateEvidence = false}) {
    if (lease != generation ||
        !(state == DeviceGateState.occupied ||
            state == DeviceGateState.quarantined && lateEvidence && released)) {
      return;
    }
    final corrected = state == DeviceGateState.quarantined;
    _evidence?.resources[LinkResource.lease] = released
        ? ReleaseState.released
        : ReleaseState.unknown;
    if (released) _evidence = null;
    state = released ? DeviceGateState.free : DeviceGateState.quarantined;
    if (corrected) onLateRelease?.call(lease);
  }
}

/// Shared by production and test-side workers. Injected dependencies are built
/// inside their worker entry; none travel in WorkerBootstrap or messages.
final class WorkerDispatcher {
  WorkerDispatcher(
    this.bootstrap, {
    required this.send,
    required this.finish,
    Future<CoreStorage> Function(Directory)? openStorage,
    List<SerialPortDescription> Function()? enumeratePorts,
    CompanionTransportFactory? createCheckTransport,
    CompanionTransportFactory? createDiagnosticTransport,
    BlePathEvidenceProvider? bleEvidence,
    this.wiredEvidence,
    this.cancelCheckObserver,
    this.bleClock = const ProcessCompanionDeadlineClock(),
  }) : _createDiagnosticTransport =
           createDiagnosticTransport ??
           createCompanionTransportFactory(appCompletionQueries: true),
       _enumeratePorts = enumeratePorts ?? SerialPorts().listPorts,
       _createCheckTransport =
           createCheckTransport ??
           createCompanionTransportFactory(appCompletionQueries: true),
       _openStorage =
           openStorage ??
           ((directory) => CoreStorage.open(
             dataDirectory: directory,
             expectedIdentity: bootstrap.expectedIdentity,
             expectedDirectoryIdentity: bootstrap.expectedDirectoryIdentity,
             requireAbsent: bootstrap.requireAbsent,
           )) {
    _commandPaths = BleCommandPathLedger(
      runtime: bootstrap.generation,
      provider: bleEvidence,
      clock: bleClock,
    );
    if (bootstrap.bleBridge case final endpoint?) {
      _ble = BleWorkerBridge(
        endpoint: endpoint,
        clock: bleClock,
        onPeerRetired: _blePeerRetired,
      );
    }
  }
  final WiredProof? Function(WiredRiskRequest)? wiredEvidence;
  final Future<void> Function(StreamSubscription<MeshCoreSessionEvent>)?
  cancelCheckObserver;
  DeviceAdmission? _lastAdmission;

  /// Latest Worker decision for diagnostics. Never authorizes another request.
  DeviceAdmission? get lastAdmission => _lastAdmission;
  final WorkerBootstrap bootstrap;
  final void Function(WorkerEvent) send;
  final void Function() finish;
  final Future<CoreStorage> Function(Directory) _openStorage;
  final List<SerialPortDescription> Function() _enumeratePorts;
  final CompanionTransportFactory _createCheckTransport;
  final CompanionTransportFactory _createDiagnosticTransport;
  final CompanionDeadlineClock bleClock;
  late final BleCommandPathLedger _commandPaths;
  BleWorkerBridge? _ble;
  _BlePreparation? _blePreparation;
  _BlePreparation? _lastRetiredPreparation;
  int? _retiredCheck, _retiredDiagnostic;
  bool _rootRetired = false;
  _RecordingAttempt? _attempt;
  int _lastAttemptId = 0;
  _CheckRetry? _retry;
  CheckRetryStatus? _retryStatus;
  FiniteDeviceCheck? _check;
  DeviceCheckSnapshot? _checkSnapshot;
  DeviceInformation? _lastDeviceInfo;
  int _lastCheckId = 0;
  bool _permanentStop = false;
  late final attempts = DeviceAttempts(bootstrap.generation);
  late final gate = DeviceGate(onLateRelease: _publishLateRelease);

  void _publishLateRelease(int lease) {
    final facts = attempts.latest;
    if (facts == null || facts.lease != lease) return;
    final check = _check;
    if (facts.key.kind == BleBridgeStartKind.check &&
        check != null &&
        check.id == facts.key.id &&
        check.snapshot.released) {
      check.confirmGateRelease();
    } else {
      _emit();
    }
  }

  CoreStorage? _storage;
  final _revisions = <LocalId, int>{};
  final _mutating = <LocalId>{};
  _Confirmation? _choice;
  final _pendingChoices = <SavedSource, _Confirmation>{};
  DiagnosticHistory? _history;
  RuntimePhase _phase = RuntimePhase.opening;
  OwnerFact _owner = OwnerFact.none;
  RuntimeFault? _error;
  MaintenanceSnapshot? _maintenance;
  MaintenanceActionSnapshot? _maintenanceAction;
  int _lastMaintenanceId = 0, _maintenanceRevision = 1;
  HistoryMaintenanceReport? _seenFailure;
  int _seenFailureCount = 0;
  final _maintenanceWork = <Future<void>>{};
  OperationSnapshot? _operation;
  bool _stop = false, _stopApplied = false, _paused = false, _closing = false;
  bool _shutdownSettled = false, _releaseReported = false;
  bool _bootstrapSettled = false;
  int _sequence = 0, _lastId = 0;
  DraftDecision? _decision;
  final _createdProfileIds = <int, String>{};
  final _createdDraftIds = <int, String>{};
  String? _decisionCreatedDraftId;
  int _lastDecision = 0;
  bool _decisionSaveUsed = false;
  Future<void>? _opening, _shutdown;
  int? _shutdownRequest;
  Future<void> _databaseQueue = Future.value();
  Future<void>? _deviceWork;
  _ScanReservation? _scan;
  RecordingAdapter? _adapter;
  bool get _scanQuarantined =>
      _scan?.lease == gate.generation &&
      gate.state == DeviceGateState.quarantined;

  RuntimeSnapshot get snapshot => RuntimeSnapshot(
    generation: bootstrap.generation,
    sequence: _sequence,
    phase: _scanQuarantined ? RuntimePhase.fault : _phase,
    owner: _owner,
    storage: _storage?.state,
    gate: gate.state,
    restrictions: _evaluate(
      null,
      pathValid: !_commandPaths.hasPendingHold,
    ).restrictions,
    wiredDestinationHold: _commandPaths.requiresDestinationProof,
    reviewAvailable: wiredEvidence != null || _commandPaths.provider != null,
    checkCleanup: attempts.latest?.key.kind == BleBridgeStartKind.check
        ? attempts.latest?._localHold
        : null,
    diagnosticCleanup:
        attempts.latest?.key.kind == BleBridgeStartKind.diagnostic
        ? attempts.latest?._localHold
        : null,
    scanQuarantined: _scanQuarantined,
    stopReceived: _stop,
    stopApplied: _stopApplied,
    admissionPaused: _paused,
    error: _scanQuarantined
        ? const RuntimeFault(
            host: CoordinationFault.releaseUnconfirmed,
            cleanupUnconfirmed: true,
          )
        : _error,
    maintenance: _maintenance,
    maintenanceAction: _maintenanceAction,
    operation: _operation,
    deviceCheck: _checkSnapshot,
    retry: _retryStatus,
    lastDeviceInfo: _lastDeviceInfo,
  );
  void _emit() {
    _sequence++;
    send(
      SnapshotEvent(
        bootstrap.generation,
        snapshot,
        storeIdentity: CoreStorage.identityOf(_storage),
      ),
    );
  }

  /// Trusted owners can invalidate pending observations after new evidence.
  /// This publishes a version change without granting or scheduling access.
  void recoveryEvidenceChanged() {
    if (!_stop && !_closing) _emit();
  }

  void start() {
    _opening ??= _open();
  }

  Future<void> _checkpoint() => Future<void>.delayed(Duration.zero);
  Future<void> _open() async {
    _emit();
    // A real event-loop turn permits early control messages to be received.
    await _checkpoint();
    if (_stop) {
      _bootstrapSettled = true;
      _stopApplied = true;
      _phase = RuntimePhase.stopping;
      _emit();
      return;
    }
    try {
      _storage = await _openStorage(Directory(bootstrap.directory));
      _owner = OwnerFact.held;
      _history = _storage!.history;
      _captureMaintenance();
      await _checkpoint();
      _stopApplied = _stop;
      _phase = _stop ? RuntimePhase.stopping : RuntimePhase.ready;
    } catch (e) {
      _error = RuntimeFault.from(e);
      _owner = _error!.cleanupUnconfirmed ? OwnerFact.unknown : OwnerFact.none;
      _phase = _error!.core == CoreErrorCode.dataDirectoryBusy
          ? RuntimePhase.busy
          : RuntimePhase.fault;
    }
    _bootstrapSettled = true;
    _emit();
  }

  void _reply(int id, {ReplyValue? value, Object? error}) => send(
    RequestReply(
      bootstrap.generation,
      id,
      value: value,
      error: error == null ? null : RuntimeFault.from(error),
    ),
  );
  bool get _canAdmit =>
      !_paused &&
      !_stop &&
      !_closing &&
      _phase == RuntimePhase.ready &&
      _offlineGateHealthy &&
      _owner == OwnerFact.held &&
      _storage?.state == StorageState.open &&
      gate.state != DeviceGateState.quarantined;

  void receive(Object? message) {
    if (message is ConfirmCheckRetry) {
      _retry?.confirm(message);
      return;
    }
    if (message is RetireCheckRetry) {
      if (message.generation == bootstrap.generation &&
          _retry?.start.id == message.id) {
        _retry?.retire(RetryEnd.revoked);
      }
      return;
    }
    if (message is ObserveRecovery) {
      _observeRecovery(message);
      return;
    }
    if (message is BleScanRelease) {
      _settleScan(message);
      return;
    }
    if (message is ReleaseAcknowledged) {
      if (message.generation == bootstrap.generation && _releaseReported) {
        finish();
      }
      return;
    }
    if (message is RetireBleStart) {
      if (message.generation == bootstrap.generation) {
        _retireMatchingStart(
          message.kind,
          message.startId,
          CoordinationFault.stopped,
        );
      }
      return;
    }
    if (message is! RequestEnvelope) return;
    final id = message.id;
    if (message.generation != bootstrap.generation || id <= _lastId) {
      _reply(
        id,
        error: const RuntimeFault(host: CoordinationFault.staleRequest),
      );
      return;
    }
    _lastId = id;
    final request = message.request;
    if (request is DeviceStartRequest) attempts._receive(request);
    if (request is PrepareBleStart) attempts._receive(request.start);
    switch (request) {
      case ConnectionRequest():
        _connectionRequest(id, request);
      case WithdrawConnection():
        _withdraw(id, request.source);
      case QueryHistory():
        _enqueue(
          id,
          () async => HistoryPageValue(
            await _history!.query(
              filter: request.selection.filter,
              size: PageSize(request.selection.size),
              after: request.selection.after,
            ),
          ),
        );
      case ReadHistory():
        _enqueue(
          id,
          () async =>
              HistoryRunValue(await _history!.read(LocalId(request.id))),
        );
      case DeleteHistory():
        _enqueue(id, () async {
          await _history!.delete(LocalId(request.id));
          _captureMaintenance();
          _observeMaintenance();
          _emit();
          return const Accepted();
        });
      case ExportHistoryPage():
        _enqueue(
          id,
          () async => HistoryExportValue(
            await _history!.exportSummary(
              filter: request.selection.filter,
              size: PageSize(request.selection.size),
              after: request.selection.after,
            ),
          ),
        );
      case ReadMaintenanceStatus():
        _enqueue(id, () async {
          _captureMaintenance();
          _emit();
          return MaintenanceValue(_maintenance!, _maintenanceAction);
        });
      case AcknowledgeMaintenance():
        _enqueue(id, () async {
          // No await between current-fact capture, revision check and ack.
          _captureMaintenance();
          if (request.generation != bootstrap.generation ||
              request.revision != _maintenanceRevision ||
              request.count != _seenFailureCount) {
            _emit();
            throw const RuntimeFault(host: CoordinationFault.staleRequest);
          }
          _history!.acknowledgeMaintenanceFailures();
          _captureMaintenance();
          _emit();
          return MaintenanceValue(_maintenance!, _maintenanceAction);
        });
      case StartMaintenance():
        _enqueue(id, () async {
          if (request.id <= _lastMaintenanceId ||
              _maintenanceAction?.done == false) {
            throw const RuntimeFault(host: CoordinationFault.staleRequest);
          }
          _lastMaintenanceId = request.id;
          _maintenanceAction = MaintenanceActionSnapshot(request.id);
          // Install the whole observation before returning the fast ACK. The
          // ordinary DB queue does not wait for the maintenance execution.
          final completion = Completer<void>();
          _trackMaintenance(completion.future);
          unawaited(
            _runMaintenance(request.id).whenComplete(completion.complete),
          );
          _emit();
          return const Accepted();
        });
      case DeviceStartRequest():
        try {
          _validateStart(request, ble: false);
          final path = _commandPaths.assessOther(request.target);
          final cutoff = _requireAdmission(
            _assess(request, pathValid: path.allowed, cutoff: path.cutoff),
          );
          final lease = gate.acquire();
          if (request is StartDeviceCheck &&
              request.options.retryTemporaryDns) {
            _retry = _CheckRetry(this, request, id, cutoff);
          }
          _startDevice(request, lease, envelope: id, cutoff: cutoff);
          _reply(id, value: const Accepted());
        } catch (e) {
          _reply(id, error: e);
        }
      case PrepareBleStart():
        _prepareBle(id, request);
      case CommitBleStart():
        _commitBle(id, request.prepared);
      case CancelRecordedDiagnostic():
        if (request.generation == bootstrap.generation &&
            (_retireMatchingStart(
                  BleBridgeStartKind.diagnostic,
                  request.id,
                  CoordinationFault.startCanceled,
                ) ||
                _retiredDiagnostic == request.id)) {
          _reply(id, value: const Accepted());
          return;
        }
        final attempt = _attempt;
        if (request.generation != bootstrap.generation ||
            attempt == null ||
            attempt.id != request.id ||
            attempt.lease != gate.generation) {
          // Idempotent completion of the most recently settled attempt.
          if (request.generation == bootstrap.generation &&
              _operation?.attemptId == request.id &&
              _operation?.done == true) {
            _reply(id, value: const Accepted());
          } else {
            _reply(
              id,
              error: const RuntimeFault(host: CoordinationFault.staleRequest),
            );
          }
        } else {
          attempt.canceled = true;
          if (attempt.prepared != null) _ble?.markCancellation(id);
          _adapter?.cancel();
          _operation = _adapter?.snapshot ?? _attemptSnapshot(attempt);
          _emit();
          _reply(id, value: const Accepted());
        }
      case ReserveBleScan():
        _reserveScan(id);
      case RefreshDevicePorts():
        if (!_canAdmit || _retry != null) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.stopped),
          );
          return;
        }
        int lease;
        try {
          lease = gate.acquire();
        } catch (e) {
          _reply(id, error: e);
          return;
        }
        _emit();
        DevicePortsValue result;
        try {
          result = DevicePortsValue(request.generation, _enumeratePorts());
        } catch (_) {
          result = DevicePortsValue(
            request.generation,
            [],
            failure: const DeviceFailure('enumerationFailed'),
          );
        }
        // Metadata APIs do not open ports. Ordinary metadata errors are not
        // evidence of an unknown device connection or an owner fault.
        gate.settle(lease, released: true);
        _emit();
        _reply(id, value: result);
      case CancelDeviceCheck():
        if (request.generation != bootstrap.generation) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
          return;
        }
        if (_retireMatchingStart(
              BleBridgeStartKind.check,
              request.id,
              CoordinationFault.startCanceled,
            ) ||
            _retiredCheck == request.id) {
          _reply(id, value: const Accepted());
          return;
        }
        if (_check?.id != request.id) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
        } else {
          final status = _check!.snapshot;
          if (!status.settled && !status.cancelApplied) {
            _ble?.markCancellation(id);
          }
          _retry?.retire(RetryEnd.canceled);
          _check!.cancel();
          _reply(id, value: const Accepted());
        }

      case BeginDraftDecision():
        if (_paused ||
            !_offlineDecisionReady ||
            request.decision.generation <= _lastDecision) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.invalidState),
          );
        } else {
          _lastDecision = request.decision.generation;
          _decisionCreatedDraftId =
              _createdDraftIds[request.decision.documentGeneration];
          _decision = request.decision;
          _decisionSaveUsed = false;
          _paused = true;
          _retry?.retire(RetryEnd.revoked);
          _retirePreparation(CoordinationFault.stopped);
          _emit();
          _reply(id, value: request.decision);
        }
      case EndDraftDecision():
        // Ending a decision abandons its save authority. The scan lease still
        // blocks admission until its own release evidence arrives.
        if (!_matchesDecision(request.decision) || !_offlineDecisionReady) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.invalidState),
          );
        } else {
          _decision = null;
          _paused = false;
          _emit();
          _reply(id, value: const Accepted());
        }
      case ListProfiles():
        _enqueue(id, () async {
          if (request.size < 1 || request.size > 50) {
            throw const CoreException(CoreErrorCode.invalidInput);
          }
          final page = await _storage!.profiles.list(
            size: PageSize(request.size),
            after: request.after,
          );
          return ProfilePage(page.items, page.nextCursor);
        });
      case ReadProfile():
        _enqueue(
          id,
          () async =>
              ProfileValue(await _storage!.profiles.read(LocalId(request.id))),
        );
      case WriteProfile():
        final permitted = _permit(
          request.decision,
          EditorTarget.profile,
          request.id,
          session: request.session,
        );
        if (request.decision != null && !permitted) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
          return;
        }
        if (permitted) _decisionSaveUsed = true;
        _enqueue(id, () async {
          final saved = await _storage!.profiles.save(
            request.content,
            id: request.id == null ? null : LocalId(request.id!),
          );
          if (request.id == null) {
            _createdProfileIds.clear();
            _createdProfileIds[request.session] = saved.id.value;
          }
          return ProfileValue(saved);
        }, decisionSave: permitted);
      case DeleteProfile():
        _enqueue(id, () async {
          await _storage!.profiles.delete(LocalId(request.id));
          return const Accepted();
        });
      case ReadSettings():
        _enqueue(
          id,
          () async => SettingsValue(await _storage!.settings.read()),
        );
      case WriteSettings():
        final permitted = _permit(
          request.decision,
          EditorTarget.settings,
          null,
        );
        if (request.decision != null && !permitted) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
          return;
        }
        if (permitted) _decisionSaveUsed = true;
        _enqueue(id, () async {
          final saved = await _storage!.settings.save(request.settings);
          _observeMaintenance();
          return SettingsValue(saved);
        }, decisionSave: permitted);
      case RestoreSettings():
        _enqueue(id, () async {
          final saved = await _storage!.settings.restoreDefaults();
          _observeMaintenance();
          return SettingsValue(saved);
        });
      case ResolveParameters():
        _enqueue(
          id,
          () async => ParametersValue(
            await _storage!.resolveParameters(request.request),
          ),
        );
      case ListDrafts():
        _enqueue(id, () => _listDrafts(request.size, request.after));
      case ReadDraft():
        _enqueue(
          id,
          () async => DraftValue(
            DraftSnapshot.from(
              await _storage!.drafts.read(LocalId(request.id)),
            ),
          ),
        );
      case WriteDraft():
        final permitted =
            request.decision != null &&
            _matchesDecision(request.decision!) &&
            request.decision!.target == EditorTarget.draft &&
            request.decision!.documentGeneration == request.session &&
            (request.decision!.targetId == request.id ||
                (request.decision!.targetId == null &&
                    request.id == _decisionCreatedDraftId)) &&
            !_decisionSaveUsed &&
            _paused &&
            _offlineDecisionReady;
        if (request.decision != null && !permitted) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
          return;
        }
        if (permitted) _decisionSaveUsed = true;
        _enqueue(id, () async {
          if ((request.id == null) != (request.expectedRevision == null)) {
            throw const CoreException(CoreErrorCode.invalidInput);
          }
          final content = DraftContent(
            title: request.title,
            body: request.body,
          );
          final draft = request.id == null
              ? await _storage!.drafts.create(content)
              : await _storage!.drafts.update(
                  LocalId(request.id!),
                  content,
                  expectedRevision: request.expectedRevision!,
                );
          if (request.id == null && request.session != null) {
            _createdDraftIds.clear();
            _createdDraftIds[request.session!] = draft.id.value;
            if (_decision?.target == EditorTarget.draft &&
                _decision?.documentGeneration == request.session &&
                _decision?.targetId == null) {
              _decisionCreatedDraftId = draft.id.value;
            }
          }
          return DraftValue(DraftSnapshot.from(draft));
        }, decisionSave: permitted);
      case DeleteDraft():
        _enqueue(id, () async {
          await _storage!.drafts.delete(
            LocalId(request.id),
            expectedRevision: request.expectedRevision,
          );
          return DeletedDraft(request.id);
        });
      case GetStatus():
        _reply(id, value: StatusValue(snapshot));
      case SampleBleClock():
        final observed = bleClock.now();
        _reply(
          id,
          value: BleClockSample(
            observed,
            beforeCutoff: observed < request.cutoff,
          ),
        );
      case StopRuntime():
        _ble?.markShutdown(id);
        _stopNow();
        _reply(id, value: const Accepted());
      case CancelOperation():
        if (request.operationGeneration != gate.generation ||
            _deviceWork == null) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
        } else {
          _stopNow(permanent: false);
          _reply(id, value: const Accepted());
        }
      case PauseAdmission():
        _paused = true;
        _retry?.retire(RetryEnd.revoked);
        _retirePreparation(CoordinationFault.stopped);
        _emit();
        _reply(id, value: const Accepted());
      case ResumeAdmission():
        if (_permanentStop ||
            _closing ||
            _decision != null ||
            _phase == RuntimePhase.fault ||
            _storage?.state != StorageState.open ||
            !(_offlineGateHealthy ||
                (gate.state == DeviceGateState.free &&
                    _owner == OwnerFact.held))) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.invalidState),
          );
        } else {
          _paused = false;
          _stop = false;
          _stopApplied = false;
          _phase = RuntimePhase.ready;
          _emit();
          _reply(id, value: const Accepted());
        }
      case ShutdownRuntime():
        _ble?.markShutdown(id);
        _stopNow();
        if (_shutdown != null) {
          if (_rootRetired && _shutdownRequest == null) {
            // Root retirement can start local cleanup before the controller
            // sends its formal shutdown request.
            _shutdownRequest = id;
            if (_shutdownSettled) _reportShutdown(id);
            return;
          }
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.invalidState),
          );
        } else {
          _shutdownRequest = id;
          _shutdown = _close();
        }
      case ReadOffline():
        _enqueue(id, () => _read(request));
      case CreateFixtureDraft():
        _enqueue(id, () async {
          if (!bootstrap.fixtureWrites) {
            throw const RuntimeFault(host: CoordinationFault.invalidState);
          }
          final d = await _storage!.drafts.create(
            DraftContent(title: runtimeFixtureTitle, body: runtimeFixtureBody),
          );
          return DraftValue(DraftSnapshot.from(d));
        });
    }
  }

  void _stopNow({
    bool permanent = true,
    DeviceCheckCancellation checkCancellation = DeviceCheckCancellation.stop,
  }) {
    if (permanent) _permanentStop = true;
    _stop = true;
    _paused = true;
    if (!_closing) _phase = RuntimePhase.stopping;
    _retirePreparation(CoordinationFault.stopped);
    _attempt?.canceled = true;
    _adapter?.cancel();
    _retry?.retire(RetryEnd.canceled);
    _check?.cancel(reason: checkCancellation);
    if (_scan case final scan?) {
      send(
        BleScanStopRequested(bootstrap.generation, scan.requestId, scan.lease),
      );
    }
    // Receipt is distinct from application at the next awaited checkpoint.
    _stopApplied =
        _adapter != null || (_bootstrapSettled && _deviceWork == null);
    _emit();
  }

  void _blePeerRetired() {
    _rootRetired = true;
    _stopNow(checkCancellation: DeviceCheckCancellation.fault);
    _shutdown ??= _close();
  }

  void _validateStart(DeviceStartRequest start, {required bool ble}) {
    try {
      _validateIntent(start, ble: ble);
    } on RuntimeFault catch (error) {
      _assess(
        start,
        invalid: error.host == CoordinationFault.stopped
            ? DeviceRestriction.stopped
            : DeviceRestriction.stale,
      );
      rethrow;
    }
  }

  bool _currentSource(ConnectionTarget target, SavedSource? source) {
    final choice = _choice;
    // Manual BLE choices mint distinct tokens, unlike wired inputs.
    if (source == null) return target is! BleTarget || choice?.target != target;
    return choice != null &&
        choice.source == source &&
        choice.authorized &&
        choice.target == target &&
        !_mutating.contains(source.id);
  }

  void _validateIntent(DeviceStartRequest start, {required bool ble}) {
    if (_retry != null) {
      throw const RuntimeFault(host: CoordinationFault.deviceBusy);
    }
    if (!_currentSource(start.target, start.source)) {
      throw const RuntimeFault(host: CoordinationFault.staleRequest);
    }
    final lastId = switch (start) {
      StartDeviceCheck() => _lastCheckId,
      StartRecordedDiagnostic() => _lastAttemptId,
    };
    final valid =
        start.id > lastId &&
        start.validInputs &&
        (start.target is BleTarget) == ble;
    if (!_canAdmit && (start is StartDeviceCheck || valid)) {
      throw const RuntimeFault(host: CoordinationFault.stopped);
    }
    if (!valid) {
      throw const RuntimeFault(host: CoordinationFault.invalidState);
    }
  }

  CompanionTransport _operationTransport(
    ConnectionTarget target,
    CompanionTransportFactory wired,
    _BlePreparation? prepared,
    DeviceAttempt facts, {
    void Function(BleBridgeReleaseFact)? onBleRelease,
  }) {
    if (prepared == null) {
      late final Duration? cutoff;
      _commandPaths.otherStarting(
        target,
        requireAdmission: (allowed, pathCutoff) {
          cutoff = _requireAdmission(
            _assess(
              facts.request,
              owner: facts,
              pathValid: allowed,
              cutoff: _earlier(facts._cutoff, pathCutoff),
            ),
          );
        },
      );
      facts._cutoff = cutoff;
      _retry?.beforeFactory(cutoff);
      facts._factoryCalls++;
      final transport = wired(target);
      bool active() =>
          !_stop &&
          gate.generation == facts.lease &&
          gate.state == DeviceGateState.occupied &&
          (facts.request is StartDeviceCheck
              ? _check?.snapshot.cancelApplied != true
              : _attempt?.canceled != true);
      return switch (transport) {
        DeadlineCompanionTransport() => _WiredEvidenceDeadlineTransport(
          transport,
          bleClock,
          cutoff,
          active,
          _retry,
        ),
        _ => _WiredEvidenceTransport(
          transport,
          bleClock,
          cutoff,
          active,
          _retry,
        ),
      };
    }
    final grant = prepared.grant!;
    final evidence = _verifyBlePath(grant, facts);
    late final BleWorkerProxy proxy;
    facts._factoryCalls++;
    proxy = _ble!.createTransport(
      grant,
      evidenceCutoff: facts._cutoff!,
      onOpened: () {
        facts._nativeGeneration = proxy.nativeGeneration;
        _commandPaths.bleOpened(evidence);
      },
      onWriteDispatched: (id) {
        if (facts.link.current case final command?) {
          facts._nativeWrites[id] = command;
        }
        _commandPaths.bleWriteDispatched(grant, id);
      },
      onWriteSettled: (id, disposition) {
        if (disposition == BlePathWriteDisposition.notSubmitted) {
          facts._nativeWrites[id]?.proveUnsubmitted();
        }
        if (facts._nativeWrites[id]?.summarized == true) {
          facts._nativeWrites.remove(id);
        }
        _commandPaths.bleWriteSettled(grant, id, disposition);
      },
      onRelease: (fact) {
        facts._nativeGeneration = proxy.nativeGeneration;
        facts._bleRelease = fact;
        if (gate.generation != prepared.scope.lease) return;
        if (fact == BleBridgeReleaseFact.unknown &&
            gate.state == DeviceGateState.occupied) {
          gate.settle(prepared.scope.lease, released: false);
          if (onBleRelease == null) _emit();
        }
        onBleRelease?.call(fact);
      },
    );
    facts._nativeAttempt = proxy.attempt;
    return proxy;
  }

  BleOpenEvidence _verifyBlePath(BleBridgeGrant grant, DeviceAttempt facts) {
    final evidence = _commandPaths.bleOpenEvidence(grant);
    facts._cutoff = _requireAdmission(
      _assess(
        facts.request,
        owner: facts,
        pathValid: evidence != null,
        cutoff: _earlier(facts._cutoff, evidence?.validUntil),
      ),
    );
    return evidence!;
  }

  void _startDevice(
    DeviceStartRequest request,
    int lease, {
    _BlePreparation? prepared,
    required int envelope,
    Duration? cutoff,
  }) {
    final facts = attempts.admit(
      request,
      lease: lease,
      envelope: envelope,
      child: _retry?.child ?? 1,
      grant: prepared?.grant,
    );
    facts._cutoff = cutoff ?? prepared?.evidenceUntil;
    gate._evidence = facts.link;
    switch (request) {
      case StartRecordedDiagnostic():
        _lastAttemptId = request.id;
        _beginRecording(
          request.id,
          (storage) => storage.resolveParameters(request.parameters),
          () => _operationTransport(
            request.target,
            _createDiagnosticTransport,
            prepared,
            facts,
          ),
          facts: facts,
          lease: lease,
          prepared: prepared,
          beforeRecording: () {
            if (prepared != null) {
              _verifyBlePath(prepared.grant!, facts);
              return;
            }
            final path = _commandPaths.assessOther(request.target);
            facts._cutoff = _requireAdmission(
              _assess(
                request,
                owner: facts,
                pathValid: path.allowed,
                cutoff: _earlier(facts._cutoff, path.cutoff),
              ),
            );
          },
        );
      case StartDeviceCheck():
        final parent = _retry;
        _retryStatus = parent?.status;
        _lastCheckId = request.id;
        late final FiniteDeviceCheck check;
        check = _check = FiniteDeviceCheck(
          request.id,
          request.target,
          request.options,
          evidence: facts.link,
          lease: lease,
          initializationLimit: parent?.limit,
          cancelObserver: cancelCheckObserver,
          createTransport: (target) => _operationTransport(
            target,
            _createCheckTransport,
            prepared,
            facts,
            onBleRelease: check.observeBleRelease,
          ),
          publish: (value) {
            facts._observeCheck(value);
            if (gate.generation != lease) return;
            _checkSnapshot = value;
            if (value.info != null) _lastDeviceInfo = value.info;
            _emit();
          },
        );
        _checkSnapshot = check.snapshot;
        facts._observeCheck(check.snapshot);
        final completion = prepared?.completion ?? Completer<void>();
        _trackDevice(
          lease,
          completion,
          () => _runCheck(check, lease, prepared),
          () {
            if (!identical(_check, check)) return;
            if (parent == null) {
              _deviceWork = null;
            } else {
              parent.settled(facts);
            }
          },
        );
    }
  }

  void _trackDevice(
    int lease,
    Completer<void> completion,
    Future<void> Function() run,
    void Function() clear,
  ) {
    final parent = _retry;
    _deviceWork = parent?.done.future ?? completion.future;
    _emit();
    unawaited(
      run().then<void>(
        (_) {
          if (gate.generation == lease) {
            clear();
          } else if (parent != null && identical(parent, _retry)) {
            parent.finish(RetryEnd.cleanup);
          }
          completion.complete();
        },
        onError: (Object _, StackTrace _) {
          _settleDeviceLease(lease, released: false);
          parent?.finish(RetryEnd.cleanup);
          _phase = RuntimePhase.fault;
          _error = const RuntimeFault(
            host: CoordinationFault.observationFailed,
            cleanupUnconfirmed: true,
          );
          _emit();
          completion.complete();
        },
      ),
    );
  }

  void _settleDeviceLease(
    int lease, {
    required bool released,
    bool lateEvidence = false,
  }) {
    if (lease == gate.generation) {
      _commandPaths.otherSettled();
      final facts = attempts.latest;
      if (facts != null && facts.lease == lease) {
        facts._settledAt ??= bleClock.now();
      }
    }
    gate.settle(lease, released: released, lateEvidence: lateEvidence);
  }

  bool get _offlineOwnerReady =>
      _phase == RuntimePhase.ready &&
      _owner == OwnerFact.held &&
      _storage?.state == StorageState.open &&
      !_stop &&
      !_closing;

  // Recoverable scan quarantine holds the device lease. A document decision
  // can still freeze admission and authorize one save on the healthy store.
  bool get _offlineDecisionReady =>
      _offlineGateHealthy || (_scanQuarantined && _offlineOwnerReady);

  bool get _offlineGateHealthy {
    if (!_offlineOwnerReady) return false;
    if (gate.state == DeviceGateState.free) return true;
    if (gate.state != DeviceGateState.occupied || _deviceWork == null) {
      return false;
    }
    if (_scan?.lease == gate.generation) return true;
    if (_blePreparation?.scope.lease == gate.generation) return true;
    final attempt = _attempt;
    if (attempt != null && attempt.lease == gate.generation) {
      return _operation?.attemptId == attempt.id &&
          !(_operation?.resourceUncertainty ?? false);
    }
    return _check != null &&
        _checkSnapshot?.settled == false &&
        _checkSnapshot?.observerFailure == null &&
        _checkSnapshot?.sessionCleanup != DeviceCleanup.failed;
  }

  void _reserveScan(int id) {
    if (!_canAdmit || _retry != null) {
      _reply(id, error: const RuntimeFault(host: CoordinationFault.stopped));
      return;
    }
    final int lease;
    try {
      lease = gate.acquire();
    } catch (error) {
      _reply(id, error: error);
      return;
    }
    final scan = _scan = _ScanReservation(id, lease);
    _deviceWork = scan.released.future;
    _emit();
    send(BleScanGranted(bootstrap.generation, id, lease));
    _reply(id, value: const Accepted());
  }

  void _settleScan(BleScanRelease release) {
    final scan = _scan;
    if (scan == null ||
        release.generation != bootstrap.generation ||
        release.requestId != scan.requestId ||
        release.lease != scan.lease) {
      return;
    }
    if (release.fact == BleScanReleaseFact.unconfirmed) {
      gate.settle(scan.lease, released: false);
      // The matching lease projects the scan fault independently of request
      // errors. Keep the work barrier and control port for late evidence.
      _emit();
      return;
    }
    if (_scanQuarantined && release.fact == BleScanReleaseFact.unused) {
      return;
    }
    gate.settle(
      scan.lease,
      released: true,
      lateEvidence: release.fact == BleScanReleaseFact.released,
    );
    _scan = null;
    _deviceWork = null;
    scan.released.complete();
    if (_stop) _stopApplied = true;
    _emit();
  }

  Future<void> _runCheck(
    FiniteDeviceCheck check,
    int lease,
    _BlePreparation? prepared,
  ) async {
    await check.run();
    if (prepared != null) _ble!.retirePreflight(prepared.scope);
    // Settling a quarantined lease publishes the release synchronously.
    if (_stop) _stopApplied = true;
    _settleDeviceLease(
      lease,
      released: check.snapshot.released,
      lateEvidence: prepared != null,
    );
    if (!check.snapshot.released) {
      _phase = RuntimePhase.fault;
      _error = const RuntimeFault(
        host: CoordinationFault.releaseUnconfirmed,
        cleanupUnconfirmed: true,
      );
    }
    if (gate.generation == lease && gate.state == DeviceGateState.free) {
      if (!check.snapshot.gateReleased) check.confirmGateRelease();
    } else {
      _emit();
    }
  }

  bool _matchesDecision(DraftDecision value) =>
      _decision?.generation == value.generation &&
      _decision?.documentGeneration == value.documentGeneration &&
      _decision?.target == value.target &&
      _decision?.targetId == value.targetId;

  bool _permit(
    DraftDecision? value,
    EditorTarget target,
    String? id, {
    int? session,
  }) =>
      value != null &&
      _matchesDecision(value) &&
      value.target == target &&
      (session == null || value.documentGeneration == session) &&
      (value.targetId == id &&
              !(target == EditorTarget.profile &&
                  id == null &&
                  _createdProfileIds.containsKey(value.documentGeneration)) ||
          (target == EditorTarget.profile &&
              value.targetId == null &&
              id != null &&
              _createdProfileIds[value.documentGeneration] == id)) &&
      !_decisionSaveUsed &&
      _paused &&
      _offlineDecisionReady;

  void _observeMaintenance() {
    _trackMaintenance(
      _history!.waitForMaintenance().then(
        (_) {
          _captureMaintenance();
          _emit();
        },
        onError: (Object _, StackTrace s) {
          _captureMaintenance();
          _emit();
        },
      ),
    );
  }

  void _trackMaintenance(Future<void> work) {
    _maintenanceWork.add(work);
    unawaited(work.then<void>((_) => _maintenanceWork.remove(work)));
  }

  Future<void> _runMaintenance(int id) async {
    try {
      final report = await _history!.maintain();
      _maintenanceAction = MaintenanceActionSnapshot(
        id,
        done: true,
        report: MaintenanceReportSnapshot(report),
      );
    } catch (e) {
      _maintenanceAction = MaintenanceActionSnapshot(
        id,
        done: true,
        error: RuntimeFault.from(e),
      );
    }
    _captureMaintenance();
    _emit();
  }

  void _enqueue(
    int id,
    Future<ReplyValue> Function() action, {
    bool decisionSave = false,
    bool reportFailure = true,
  }) {
    if (!_canAdmit && !decisionSave) {
      _reply(id, error: const RuntimeFault(host: CoordinationFault.stopped));
      return;
    }
    // Admission happens now. Already accepted work drains even after stop.
    _databaseQueue = _databaseQueue.then((_) async {
      try {
        _reply(id, value: await action());
      } catch (e) {
        if (reportFailure) {
          _error = RuntimeFault.from(e);
          _emit();
        }
        _reply(id, error: e);
      }
    });
  }

  Future<DraftPage> _listDrafts(int size, DraftCursor? after) async {
    if (size < 1 || size > 50) {
      throw const CoreException(CoreErrorCode.invalidInput);
    }
    final page = await _storage!.drafts.list(
      size: PageSize(size),
      after: after == null
          ? null
          : UpdatedCursor(updatedAt: after.updatedAt, id: LocalId(after.id)),
    );
    return DraftPage(
      page.items.map(DraftSnapshot.from),
      page.nextCursor == null
          ? null
          : DraftCursor(page.nextCursor!.updatedAt, page.nextCursor!.id.value),
    );
  }

  Future<OfflineSnapshot> _read(ReadOffline request) async {
    if (request.pageSize < 1 || request.pageSize > 50) {
      throw const CoreException(CoreErrorCode.invalidInput);
    }
    final settings = await _storage!.settings.read();
    final page = await _storage!.drafts.list(
      size: PageSize(request.pageSize),
      after: request.after == null
          ? null
          : UpdatedCursor(
              updatedAt: request.after!.updatedAt,
              id: LocalId(request.after!.id),
            ),
    );
    _captureMaintenance();
    _emit();
    return OfflineSnapshot(
      settings.defaultProfileId?.value,
      settings.diagnosticHistoryLimit,
      page.items.map(DraftSnapshot.from),
      page.nextCursor == null
          ? null
          : DraftCursor(page.nextCursor!.updatedAt, page.nextCursor!.id.value),
    );
  }

  /// Internal fixture seam shares the exact admission and settlement path.
  Future<void> startRecording({
    required Future<EffectiveParameters> Function(CoreStorage) resolve,
    required CompanionTransport Function() createTransport,
  }) => _beginRecording(++_lastAttemptId, resolve, createTransport);

  OperationSnapshot _attemptSnapshot(
    _RecordingAttempt attempt, {
    bool done = false,
    RuntimeFault? error,
  }) => OperationSnapshot(
    generation: attempt.lease,
    attemptId: attempt.id,
    observedAt: done ? DateTime.now().toUtc() : null,
    preparation: done
        ? DiagnosticPreparation.settled
        : DiagnosticPreparation.resolving,
    cancelRequested: attempt.canceled,
    error: error,
    noResourcesAcquired: done && !(error?.cleanupUnconfirmed ?? false),
    done: done,
  );

  Future<void> _beginRecording(
    int id,
    Future<EffectiveParameters> Function(CoreStorage) resolve,
    CompanionTransport Function() createTransport, {
    int? lease,
    DeviceAttempt? facts,
    _BlePreparation? prepared,
    void Function()? beforeRecording,
  }) {
    if (lease == null && (!_canAdmit || _retry != null)) {
      throw const RuntimeFault(host: CoordinationFault.stopped);
    }
    final operationLease = lease ?? gate.acquire();
    final attempt = _attempt = _RecordingAttempt(
      id,
      operationLease,
      prepared,
      facts,
    );
    _adapter = null;
    final completion = prepared?.completion ?? Completer<void>();
    _operation = _attemptSnapshot(attempt);
    facts?._observeRecording(_operation!);
    _trackDevice(
      operationLease,
      completion,
      () => _record(attempt, resolve, createTransport, beforeRecording),
      () {
        if (identical(_attempt, attempt)) {
          _attempt = null;
          _adapter = null;
          _deviceWork = null;
        }
      },
    );
    return completion.future;
  }

  Future<void> _record(
    _RecordingAttempt attempt,
    Future<EffectiveParameters> Function(CoreStorage) resolve,
    CompanionTransport Function() createTransport,
    void Function()? beforeRecording,
  ) async {
    final facts = attempt.facts;
    bool obtainedOperation = false;
    void settle(bool released) {
      if (attempt.prepared case final prepared?) {
        _ble!.retirePreflight(prepared.scope);
      }
      _settleDeviceLease(
        attempt.lease,
        released: released,
        lateEvidence: attempt.prepared != null,
      );
    }

    try {
      // Only resolution joins the DB queue. Previously accepted CRUD retains
      // order; the hardware lifecycle never blocks database control requests.
      final resolved = Completer<EffectiveParameters?>();
      _databaseQueue = _databaseQueue.then((_) async {
        try {
          await _checkpoint();
          if (attempt.canceled || _stop) {
            resolved.complete(null);
            return;
          }
          resolved.complete(await resolve(_storage!));
        } catch (e, stack) {
          resolved.completeError(e, stack);
        }
      });
      final parameters = await resolved.future;
      if (parameters == null) return;
      facts?._resolvedParameters = parameters.parameters;
      if (attempt.canceled || _stop) return;
      beforeRecording?.call();
      RuntimeFault? registrationError;
      void guardRegistration() {
        try {
          beforeRecording?.call();
        } on RuntimeFault catch (fault) {
          // Core reports a skipped insert. Keep the App reason on this run.
          registrationError = fault;
          rethrow;
        }
      }

      final operation = _storage!.record(
        parameters: parameters,
        appVersion: appVersion,
        evidence: facts?.recording,
        beforeRegistration: beforeRecording == null ? null : guardRegistration,
        createTransport: createTransport,
      );
      obtainedOperation = true;
      final adapter = _adapter = RecordingAdapter(
        operation,
        attempt.lease,
        (value) {
          facts?._observeRecording(value);
          if (!identical(_attempt, attempt) ||
              attempt.lease != gate.generation) {
            return;
          }
          _operation = value;
          if (value.observationFailure) {
            _phase = RuntimePhase.fault;
            _error = const RuntimeFault(
              host: CoordinationFault.observationFailed,
              cleanupUnconfirmed: true,
            );
          }
          _emit();
        },
        attemptId: attempt.id,
        evidence: facts?.link,
        recordingEvidence: facts?.recording,
        isCancelRequested: () => attempt.canceled,
        registrationError: () => registrationError,
      );
      _operation = adapter.snapshot;
      facts?._observeRecording(_operation!);
      _emit();
      if (attempt.canceled || _stop) adapter.cancel();
      final result = await adapter.settled;
      settle(result.resourcesReleased);
      if (!result.resourcesReleased) {
        _error = const RuntimeFault(
          host: CoordinationFault.releaseUnconfirmed,
          cleanupUnconfirmed: true,
        );
        _phase = RuntimePhase.fault;
      }
    } catch (e) {
      _error = RuntimeFault.from(e);
      if (!obtainedOperation) {
        _operation = _attemptSnapshot(attempt, done: true, error: _error);
      }
      settle(!obtainedOperation && !_error!.cleanupUnconfirmed);
      if (gate.state == DeviceGateState.quarantined) {
        _phase = RuntimePhase.fault;
      }
    } finally {
      if (!obtainedOperation &&
          gate.state == DeviceGateState.occupied &&
          identical(_attempt, attempt)) {
        _operation = _attemptSnapshot(attempt, done: true);
        settle(true);
      }
      if (identical(_attempt, attempt)) facts?._observeRecording(_operation!);
      if (_stop) _stopApplied = true;
      _captureMaintenance();
      _observeMaintenance();
      _emit();
    }
  }

  void _captureMaintenance() {
    final h = _history;
    if (h == null) return;
    final failure = h.unacknowledgedFailure;
    final count = h.unacknowledgedFailureCount;
    if (!identical(failure, _seenFailure) || count != _seenFailureCount) {
      _maintenanceRevision++;
      _seenFailure = failure;
      _seenFailureCount = count;
    }
    _maintenance = MaintenanceSnapshot(
      h.latestMaintenance?.state,
      h.unacknowledgedFailure?.error?.code,
      h.unacknowledgedFailureCount,
      revision: _maintenanceRevision,
      latestReport: h.latestMaintenance == null
          ? null
          : MaintenanceReportSnapshot(h.latestMaintenance!),
      unacknowledgedReport: h.unacknowledgedFailure == null
          ? null
          : MaintenanceReportSnapshot(h.unacknowledgedFailure!),
    );
  }

  void _reportShutdown(int id) =>
      send(ReleaseReport(bootstrap.generation, id, snapshot, _releaseReported));

  void _settleShutdown() {
    _shutdownSettled = true;
    if (_shutdownRequest case final id?) _reportShutdown(id);
  }

  Future<void> _close() async {
    _closing = true;
    await _opening;
    _stopApplied = true;
    await _databaseQueue;
    await _deviceWork;
    while (_maintenanceWork.isNotEmpty) {
      await Future.wait(_maintenanceWork.toList());
    }
    if (gate.state != DeviceGateState.free || _owner == OwnerFact.unknown) {
      _phase = RuntimePhase.fault;
      _error ??= const RuntimeFault(
        host: CoordinationFault.releaseUnconfirmed,
        cleanupUnconfirmed: true,
      );
      _emit();
      _settleShutdown();
      return; // Preserve owner and control port in quarantine.
    }
    _phase = RuntimePhase.closing;
    _emit();
    final storage = _storage;
    if (storage != null) {
      try {
        await _history!.waitForMaintenance();
      } catch (e) {
        _error = RuntimeFault.from(e);
      }
      try {
        await storage.close();
        if (storage.state != StorageState.closed) {
          throw const RuntimeFault(
            host: CoordinationFault.releaseUnconfirmed,
            cleanupUnconfirmed: true,
          );
        }
        _owner = OwnerFact.released;
      } catch (e) {
        _error = RuntimeFault.from(e);
        _owner = OwnerFact.unknown;
      }
      // These getters are retained in-memory reports, never repository queries.
      _captureMaintenance();
    }
    final released = _owner == OwnerFact.released || _owner == OwnerFact.none;
    _releaseReported =
        released &&
        gate.state == DeviceGateState.free &&
        attempts.latest?._localHold == null;
    if (_releaseReported) _ble?.dispose();
    _phase = _releaseReported ? RuntimePhase.closed : RuntimePhase.fault;
    _emit();
    _settleShutdown();
    // Only an explicit main acknowledgement closes the receive port. onExit on
    // another port can therefore never outrun the trusted release report.
  }
}

final class _ScanReservation {
  _ScanReservation(this.requestId, this.lease);
  final int requestId, lease;
  final released = Completer<void>();
}

final class _RecordingAttempt {
  _RecordingAttempt(this.id, this.lease, this.prepared, this.facts);
  final DeviceAttempt? facts;
  final int id, lease;
  final _BlePreparation? prepared;
  bool canceled = false;
}

/// Checks the frozen permission across Open, startup and every handoff.
/// USB checks again before issuing its own compatibility queries.
base class _WiredEvidenceTransport<T extends CompanionTransport>
    implements
        LayeredCompanionTransport,
        EvidenceTransport,
        GuardedCompanionTransport {
  void Function()? _guard;
  @override
  void guardAccess(void Function() guard) =>
      _guard = GuardedCompanionTransport.compose(_guard, guard);

  LinkEvidence? _evidence;

  @override
  void bindEvidence(LinkEvidence evidence) {
    _evidence = evidence;
    evidence.deferredDispatch = true;
    evidence.bind(_transport);
  }

  _WiredEvidenceTransport(
    this._transport,
    this._clock,
    this._cutoff,
    this._active,
    this._parent,
  );
  final _CheckRetry? _parent;

  final T _transport;
  final CompanionDeadlineClock _clock;
  final Duration? _cutoff;
  final bool Function() _active;

  @override
  late final List<CompanionAccessDeadline> innerAccessDeadlines =
      _parent?.preserveLimits(_transport) ??
      ExpiringCompanionTransport.deadlinesOf(_transport)
          .toList(growable: false);

  @override
  CompanionAccessDeadline? get accessDeadline {
    final cutoff = _cutoff;
    if (cutoff == null) return null;
    return (
      clock: _clock,
      cutoff: cutoff,
      error: const RuntimeFault(host: CoordinationFault.commandPathUnverified),
    );
  }

  @override
  Stream<Uint8List> get frames {
    final frames = _transport.frames;
    if (_cutoff == null && innerAccessDeadlines.isEmpty) return frames;
    // The last reply can arrive after permission expires, with no later
    // write to trigger another check. Fail before Session can associate it.
    return frames.map((frame) {
      _requireEvidence();
      return frame;
    });
  }

  @override
  Future<void> open() => _open(_transport.open);

  Future<void> _open(Future<void> Function() open) async {
    if (_transport case final GuardedCompanionTransport transport) {
      transport.guardAccess(_requireEvidence);
    }
    _requireEvidence();
    _evidence?.opens++;
    try {
      await open();
    } catch (_) {
      _evidence?.openSucceeded = false;
      rethrow;
    }
    _evidence?.openSucceeded = true;
    _requireEvidence(afterOpen: true);
  }

  @override
  Future<void> sendFrame(Uint8List content) {
    final command = _beforeSend();
    return _checkReceipt(command, _transport.sendFrame(content));
  }

  CommandEvidence? _beforeSend() {
    _requireEvidence();
    final evidence = _evidence;
    // USB records its own writes, including separate compatibility queries.
    if (evidence == null || evidence.usb) return null;
    return evidence.current?..dispatch();
  }

  Future<void> _checkReceipt(
    CommandEvidence? command,
    Future<void> receipt,
  ) async {
    await receipt;
    // Preserve the local write even if a cached reply can no longer settle it.
    command?.written();
    _requireEvidence();
  }

  void _requireEvidence({bool afterOpen = false}) {
    _guard?.call();
    final cutoff = _cutoff;
    final valid =
        _active() &&
        (cutoff == null || _clock.now() < cutoff) &&
        innerAccessDeadlines.every((limit) => limit.clock.now() < limit.cutoff);
    if (afterOpen) _evidence?.wiredEvidenceValidAfterOpen = valid;
    if (!valid) {
      throw const RuntimeFault(host: CoordinationFault.commandPathUnverified);
    }
  }

  @override
  Future<void> close() => _transport.close();
}

final class _WiredEvidenceDeadlineTransport
    extends _WiredEvidenceTransport<DeadlineCompanionTransport>
    implements DeadlineCompanionTransport {
  _WiredEvidenceDeadlineTransport(
    super.transport,
    super.clock,
    super.cutoff,
    super.active,
    super.parent,
  );

  int? _dispatchedCommand;

  @override
  CompanionDeadlineClock get deadlineClock => _transport.deadlineClock;

  @override
  Future<void> openBefore(CompanionDeadline deadline) =>
      _open(() => _transport.openBefore(deadline));

  @override
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  }) {
    final command = _beforeSend();
    _dispatchedCommand = commandId;
    return _checkReceipt(
      command,
      _transport.sendFrameBefore(
        content,
        deadline: deadline,
        commandId: commandId,
      ),
    );
  }

  @override
  void commandSettled(int commandId, CompanionCommandDisposition disposition) {
    if (_dispatchedCommand != commandId) return;
    _dispatchedCommand = null;
    _transport.commandSettled(commandId, disposition);
  }
}
