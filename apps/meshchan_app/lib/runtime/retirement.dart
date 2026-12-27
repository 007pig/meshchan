part of 'controller.dart';

enum RetirementBlocker {
  admission,
  pendingRequests,
  creation,
  workerExit,
  workerResources,
  writers,
  directory,
  nativeResources,
  observer,
  bridge,
  clientPorts,
}

enum RetirementFact { unused, pending, released, failed, unknown }

/// A point-in-time handoff. Neither command safety nor durable write outcomes
/// follow from successful retirement of local resources.
final class RuntimeRetirement {
  RuntimeRetirement._(RuntimeController c)
    : generation = c.generation,
      fault = c._firstFault,
      spawnPending = c._spawnPending,
      workerWasSpawned = c._workerSpawned,
      workerExited = c._workerExited,
      owner = c._workerMayOwnResources && !c._released
          ? c._knownOwner
          : c.snapshot.owner,
      commands = c.commandHandoff,
      pendingWrites = List.unmodifiable(c._writes.values),
      bridgePortCount = c._bleBroker?.openPortCount ?? 0,
      clientPortCount = c.openPortCount,
      workerResources = c._workerFact,
      directory = c._directoryFact,
      native = c._nativeFact,
      observer = c._observerFact,
      bridge = c._bridgeFact,
      blockers = Set.unmodifiable({
        if (!c._terminalFault && !c._stopIntent) RetirementBlocker.admission,
        if (c._pending.isNotEmpty || c._queued.isNotEmpty)
          RetirementBlocker.pendingRequests,
        if (c._spawnPending) RetirementBlocker.creation,
        if (c._workerSpawned && !c._workerExited) RetirementBlocker.workerExit,
        if (!c._workerFact.clear) RetirementBlocker.workerResources,
        if (!c._directoryFact.clear) RetirementBlocker.directory,
        if (!c._directoryFact.clear) RetirementBlocker.writers,
        if (!c._nativeFact.clear) RetirementBlocker.nativeResources,
        if (!c._observerFact.clear) RetirementBlocker.observer,
        if (!c._bridgeFact.clear) RetirementBlocker.bridge,
        if (!c._portsRetired) RetirementBlocker.clientPorts,
      });

  final int generation, clientPortCount, bridgePortCount;
  final CoordinationFault? fault;
  final bool spawnPending, workerWasSpawned, workerExited;
  final OwnerFact owner;
  final RetirementFact workerResources, directory, native, observer, bridge;
  final Set<RetirementBlocker> blockers;
  final CommandHandoff commands;
  final List<WriteReview> pendingWrites;
  bool get canReplace => blockers.isEmpty;
  bool get writersSettled => directory.clear;
  bool get nativeReleased => native.clear;
}

extension on RetirementFact {
  bool get clear =>
      this == RetirementFact.unused || this == RetirementFact.released;
}

enum WriteKind {
  draft,
  profile,
  settings,
  connection,
  lastUsed,
  history,
  maintenance,
  registration,
  logicalSave,
  cleanupSave;

  bool get _recording =>
      this == registration || this == logicalSave || this == cleanupSave;
}

/// Only object and operation identities. No content, targets or credentials.
typedef WriteReview = ({
  WriteKind kind,
  int request,
  String? objectId,
  int? revision,
  int? operation,
});

extension _Retirement on RuntimeController {
  RetirementFact get _workerFact {
    if (!_workerMayOwnResources) return RetirementFact.unused;
    if (_released) return RetirementFact.released;
    if (_releaseFailed) return RetirementFact.failed;
    if (_workerExited || _terminalFault) return RetirementFact.unknown;
    return RetirementFact.pending;
  }

  RetirementFact get _directoryFact {
    if (_released && snapshot.owner == OwnerFact.none) {
      return RetirementFact.unused;
    }
    if (_storageFailed) return RetirementFact.failed;
    if (_releaseFailed && _knownOwner == OwnerFact.held) {
      return RetirementFact.pending;
    }
    return _workerFact;
  }

  RetirementFact get _nativeFact {
    final binding = _ble;
    if (binding == null) return RetirementFact.unused;
    if (_bleRetired && binding.nativeResourcesReleased) {
      return RetirementFact.released;
    }
    if (binding.releaseUnconfirmed) return RetirementFact.unknown;
    return RetirementFact.pending;
  }

  RetirementFact get _observerFact {
    final binding = _ble;
    if (binding == null) return RetirementFact.unused;
    if (binding.observerReleaseFailed) return RetirementFact.failed;
    return binding.observerRetired
        ? RetirementFact.released
        : RetirementFact.pending;
  }

  RetirementFact get _bridgeFact {
    final broker = _bleBroker;
    if (broker == null) return RetirementFact.unused;
    if (_bridgeFailed) return RetirementFact.failed;
    return _bleBridgeSettled && broker.openPortCount == 0
        ? RetirementFact.released
        : RetirementFact.pending;
  }
}

extension on RuntimeFault {
  // An unexpected failure while observing an admitted mutation can follow
  // its commit. Keep the identity even when local cleanup is confirmed.
  bool get _writeOutcomeUnknown =>
      cleanupUnconfirmed ||
      host == CoordinationFault.requestUnknown ||
      host == CoordinationFault.observationFailed;
}

extension _WriteTracking on RuntimeController {
  void _trackWrite(RequestEnvelope envelope) {
    final request = envelope.id;
    void add(WriteKind kind, {String? id, int? revision, int? operation}) {
      _writes[(request, kind)] = (
        kind: kind,
        request: request,
        objectId: id,
        revision: revision,
        operation: operation,
      );
    }

    void recording(int operation) {
      for (final kind in const [
        WriteKind.registration,
        WriteKind.logicalSave,
        WriteKind.cleanupSave,
      ]) {
        add(kind, operation: operation);
      }
    }

    switch (envelope.request) {
      case WriteDraft(:final id, :final expectedRevision) ||
          DeleteDraft(:final String? id, :final int? expectedRevision):
        add(WriteKind.draft, id: id, revision: expectedRevision);
      case WriteProfile(:final id) || DeleteProfile(:final String? id):
        add(WriteKind.profile, id: id);
      case WriteSettings() || RestoreSettings():
        add(WriteKind.settings);
      case WriteConnection(:final id) || DeleteConnection(:final LocalId? id):
        add(WriteKind.connection, id: id?.value);
      case ConfirmConnection(:final record, :final revision):
        add(WriteKind.lastUsed, id: record.id.value, revision: revision);
      case DeleteHistory(:final id):
        add(WriteKind.history, id: id);
      case StartMaintenance(:final id):
        add(WriteKind.maintenance, operation: id);
      case AcknowledgeMaintenance():
        add(WriteKind.maintenance);
      case StartRecordedDiagnostic(:final id):
        recording(id);
      case CommitBleStart(:final prepared)
          when prepared.scope.kind == BleBridgeStartKind.diagnostic:
        recording(prepared.scope.start);
      default:
        break;
    }
  }

  void _observeMaintenance(MaintenanceActionSnapshot? action) {
    if (action == null ||
        !action.done ||
        action.error?._writeOutcomeUnknown == true) {
      return;
    }
    _writes.removeWhere(
      (_, write) =>
          write.kind == WriteKind.maintenance && write.operation == action.id,
    );
  }

  void _observeRegistration(
    OperationSnapshot? op, {
    bool identityOnly = false,
  }) {
    if (op == null || _writes.isEmpty) return;
    final prior = _snapshot.operation;
    if (prior != null &&
        prior.attemptId == op.attemptId &&
        prior.generation != op.generation) {
      return;
    }
    for (final entry in _writes.entries.toList()) {
      final write = entry.value;
      if (!write.kind._recording ||
          write.operation != op.attemptId ||
          write.objectId != null &&
              op.runId != null &&
              write.objectId != op.runId) {
        continue;
      }
      final save = switch (write.kind) {
        WriteKind.registration => op.registration,
        WriteKind.logicalSave => op.logicalSave,
        WriteKind.cleanupSave => op.cleanupSave,
        _ => null,
      };
      // Core can persist intermediate cleanup while transport close is pending.
      final settled =
          save != null &&
          !save.cleanupUnconfirmed &&
          (write.kind != WriteKind.cleanupSave ||
              save.finalCleanup ||
              save.state == RecordingSaveState.notAttempted);
      if (!identityOnly &&
          (settled ||
              op.done &&
                  op.noResourcesAcquired &&
                  op.runId == null &&
                  !op.observationFailure)) {
        _writes.remove(entry.key);
      } else if (write.objectId == null && op.runId != null) {
        _writes[entry.key] = (
          kind: write.kind,
          request: write.request,
          operation: write.operation,
          revision: null,
          objectId: op.runId,
        );
      }
    }
  }
}

extension on OperationSnapshot {
  // The initial logical and save observations stay frozen. A matching
  // registration can supply the identity needed to check missing receipts.
  OperationSnapshot withSettlement(OperationSnapshot next) => OperationSnapshot(
    generation: generation,
    attemptId: attemptId,
    runId: runId ?? next.runId,
    observedAt: observedAt,
    preparation: preparation,
    cancelRequested: cancelRequested,
    error: error,
    summary: summary,
    cleanup: cleanup ?? next.cleanup,
    saves: saves,
    coordination: coordination,
    coreDoneObserved: coreDoneObserved || next.coreDoneObserved,
    cleanupDoneObserved: cleanupDoneObserved || next.cleanupDoneObserved,
    observerCleanupComplete:
        observerCleanupComplete || next.observerCleanupComplete,
    observerCleanup: next.observerCleanup ?? observerCleanup,
    observerCleanupFailureCount: next.observerCleanupFailureCount,
    fullySuccessful: fullySuccessful,
    // Resolution can be canceled before registration after the host faults.
    noResourcesAcquired:
        noResourcesAcquired ||
        (next.done &&
            next.noResourcesAcquired &&
            runId == null &&
            next.runId == null),
    logical: logical,
    registration: registration,
    logicalSave: logicalSave,
    cleanupSave: cleanupSave,
    coreCleanup: next.coreCleanup ?? coreCleanup,
    hostCleanup: next.hostCleanup ?? hostCleanup,
    aggregate: next.aggregate ?? aggregate,
    coordinationFailure: coordinationFailure,
    coordinationKind: coordinationKind,
    observationFailure: observationFailure || next.observationFailure,
    done: done || next.done,
  );
}
