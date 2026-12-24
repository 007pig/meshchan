part of 'worker.dart';

typedef DeviceAttemptKey = ({
  int runtime,
  BleBridgeStartKind kind,
  int id,
  int child,
});

/// Worker-local only. The original request contains private target and
/// parameter data and must never be attached to a snapshot or event.
final class DeviceAttempt {
  DeviceAttempt._(
    this.key,
    DeviceStartRequest start,
    this.envelope,
    this.lease,
    this.grant,
  ) : request = _withoutPayload(start),
      link = LinkEvidence(exclusive: grant != null) {
    link.resources[LinkResource.lease] = ReleaseState.acquired;
    recording = request is StartRecordedDiagnostic
        ? RecordingEvidence(link: link)
        : null;
  }

  final DeviceAttemptKey key;
  final DeviceStartRequest request;
  static DeviceStartRequest _withoutPayload(DeviceStartRequest start) {
    if (start is! StartRecordedDiagnostic) return start;
    final parameters = switch (start.parameters) {
      PingParameterRequest(:final profileId, :final overrides) =>
        PingParameterRequest(profileId: profileId, overrides: overrides),
      SendParameterRequest(:final profileId, :final overrides) =>
        SendParameterRequest(profileId: profileId, overrides: overrides),
      final RespondParameterRequest p => p,
      final ListenParameterRequest p => p,
    };
    return StartRecordedDiagnostic(
      start.id,
      start.target,
      parameters,
      source: start.source,
    );
  }

  Duration? _settledAt, _cutoff;
  bool get _wiredRisk =>
      grant == null &&
      (link.unresolvedCount != 0 || link.observationIncomplete);
  DeviceRestriction? get _localHold {
    if (_bleRelease == BleBridgeReleaseFact.failed ||
        _bleRelease == BleBridgeReleaseFact.unknown) {
      return DeviceRestriction.quarantined;
    }
    DeviceRestriction? result;
    for (final state in [
      ...link.resources.values,
      ...?recording?.subscriptions,
    ]) {
      if (state == ReleaseState.failed || state == ReleaseState.unknown) {
        return DeviceRestriction.quarantined;
      }
      if (state != ReleaseState.unused && state != ReleaseState.released) {
        result = DeviceRestriction.busy;
      }
    }
    return result;
  }

  final int envelope, lease;
  final BleBridgeGrant? grant;
  final _nativeWrites = <int, CommandEvidence>{};
  Map<int, CommandEvidence> get nativeWrites => Map.unmodifiable(_nativeWrites);
  int? _nativeGeneration;
  int? get nativeGeneration => _nativeGeneration;
  int? _nativeAttempt;
  int? get nativeAttempt => _nativeAttempt;
  BleBridgeReleaseFact? _bleRelease;
  BleBridgeReleaseFact? get bleRelease => _bleRelease;
  // Immutable merged profile, excluding EffectiveParameters.content.
  ProfileParameters? _resolvedParameters;
  ProfileParameters? get resolvedParameters => _resolvedParameters;
  final LinkEvidence link;
  int _factoryCalls = 0;
  int get factoryCalls => _factoryCalls;
  late final RecordingEvidence? recording;
  DeviceCheckSnapshot? _check, _terminalCheck;
  DeviceCheckSnapshot? get check => _check;
  DeviceCheckSnapshot? get terminalCheck => _terminalCheck;
  OperationSnapshot? _operation, _terminalOperation;
  OperationSnapshot? get operation => _operation;
  OperationSnapshot? get terminalOperation => _terminalOperation;
  bool? _checkSucceeded;
  bool? get checkSucceeded => _checkSucceeded;
  DateTime? _observedAt;
  DateTime? get observedAt =>
      _terminalCheck?.resultObservedAt ?? recording?.observedAt ?? _observedAt;

  void _observeCheck(DeviceCheckSnapshot value) {
    _check = value;
    if (value.resultObservedAt != null && _terminalCheck == null) {
      _terminalCheck = value;
      _observedAt = value.resultObservedAt;
      _checkSucceeded = value.info != null;
    }
  }

  void _observeRecording(OperationSnapshot value) {
    _operation = value;
    if (_terminalOperation == null && (value.logical != null || value.done)) {
      _terminalOperation = value;
      _observedAt = value.observedAt ?? DateTime.now().toUtc();
    }
  }

  // Keep the captured destination, parameters and unresolved command evidence.
  void _compact() {
    if (grant == null &&
        link.resources[LinkResource.lease] == ReleaseState.released) {
      link.compactMatchedCommands();
    }
    if (_checkSucceeded == true && _check?.released == true) {
      _check = null;
    }
    if (_operation?.fullySuccessful == true &&
        _operation?.resourcesReleased == true &&
        recording?.done == true) {
      _operation = null;
    }
  }

  bool get outstanding => link.unresolvedCount != 0 || _otherHold;

  bool get _otherHold =>
      link.observationIncomplete ||
      _localHold != null ||
      recording?.logicalClockFailed == true ||
      (recording?.saves.any((s) => s.state != SaveOutcome.committed) ??
          false) ||
      (_operation?.observationFailure ?? false);
}

/// Conservative snapshot at retirement. A later receipt cannot clear a
/// summary because individual ownership can no longer be reconstructed.
typedef AttemptHoldSummary = ({
  int attempts,
  int submissions,
  int datagrams,
  int unresolvedCount,
  int otherHolds,
  bool localHold,
  _Risk? risk,
});

/// Each Start or Prepare envelope is one request reaching this Worker.
/// Commit consumes the reservation without adding another intent.
final class DeviceAttempts {
  DeviceAttempts(this.runtime);
  final int runtime;
  int _requests = 0, _children = 0;
  int get requests => _requests;
  int get children => _children;
  DeviceIntent? _lastRequest;
  DeviceIntent? get lastRequest => _lastRequest;
  // The current attempt keeps its own live command budget. Limit both
  // dimensions of history so many short Checks and long runs are bounded.
  static const historyAttemptLimit = 64;
  static const historyCommandLimit = 8192;
  static const historyTargetLimit = 32;
  final _summaries = <ConnectionTarget?, AttemptHoldSummary>{};
  bool get historyIncomplete => _summaries.isNotEmpty;

  /// Null covers all further targets. Exact target spelling is a grouping
  /// key only and does not establish independence of other command paths.
  Map<ConnectionTarget?, AttemptHoldSummary> get summarizedHolds =>
      Map.unmodifiable(_summaries);

  final _retained = <DeviceAttempt>[];
  Iterable<DeviceAttempt> get retained {
    // A late owner receipt can settle an older attempt after its successor
    // starts. Reap only entries with no remaining local or remote hold.
    final current = latest;
    _retained.removeWhere((a) => !identical(a, current) && !a.outstanding);
    return List.unmodifiable(_retained);
  }

  DeviceAttempt? get latest => _retained.lastOrNull;

  void _summarize(DeviceAttempt attempt) {
    final target = attempt.request.target;
    final key =
        _summaries.containsKey(target) || _summaries.length < historyTargetLimit
        ? target
        : null;
    final prior = _summaries[key];
    final link = attempt.link;
    final risk = prior?.risk;
    _summaries[key] = (
      localHold: prior?.localHold == true || attempt._localHold != null,
      risk:
          attempt._wiredRisk && (risk == null || attempt.lease > risk.revision)
          ? (
              revision: attempt.lease,
              after: attempt._settledAt ?? Duration.zero,
            )
          : risk,
      attempts: (prior?.attempts ?? 0) + 1,
      submissions: (prior?.submissions ?? 0) + link.submissions,
      datagrams: (prior?.datagrams ?? 0) + link.datagrams,
      unresolvedCount: (prior?.unresolvedCount ?? 0) + link.unresolvedCount,
      otherHolds: (prior?.otherHolds ?? 0) + (attempt._otherHold ? 1 : 0),
    );
  }

  void _trimHistory(DeviceAttempt previous) {
    // Called before inserting the new owner, never from a transport callback.
    // Prefer retiring ordinary wired matches over failures or pending work.
    int details(DeviceAttempt a) =>
        a.link.commands.length + a.link.compactedMatches.length;
    _retained.removeWhere((a) => !a.outstanding);
    if (identical(latest, previous)) {
      // An oversized run cannot fit even on its own. Avoid copying all its
      // commands and displacing unrelated attempts before summarizing it.
      if (details(previous) > historyCommandLimit) {
        _summarize(_retained.removeLast());
      } else {
        previous._compact();
      }
    }
    var commands = _retained.fold<int>(0, (n, a) => n + details(a));
    while (_retained.length > historyAttemptLimit ||
        commands > historyCommandLimit) {
      final index = _retained.indexWhere(
        (a) => a.grant == null && a.link.commands.isEmpty && !a._otherHold,
      );
      final retired = _retained.removeAt(index < 0 ? 0 : index);
      commands -= details(retired);
      _summarize(retired);
    }
  }

  void _receive(DeviceStartRequest start) {
    _requests++;
    _lastRequest = start.intent(runtime);
  }

  // At most one live admission under the device gate. Each kind advances
  // independently. Keep the latest settled result until its successor.
  final _last = <BleBridgeStartKind, DeviceAttemptKey>{};
  DeviceAttempt admit(
    DeviceStartRequest start, {
    required int envelope,
    required int lease,
    int child = 1,
    BleBridgeGrant? grant,
  }) {
    final prior = _last[start.kind];
    if (child <= 0 ||
        (prior != null &&
            (start.id < prior.id ||
                (start.id == prior.id && child <= prior.child)))) {
      throw const RuntimeFault(host: CoordinationFault.staleRequest);
    }
    final key = (
      runtime: runtime,
      kind: start.kind,
      id: start.id,
      child: child,
    );
    final attempt = DeviceAttempt._(key, start, envelope, lease, grant);
    _last[start.kind] = key;
    _children++;
    if (latest case final previous?) _trimHistory(previous);
    _retained.add(attempt);
    return attempt;
  }
}
