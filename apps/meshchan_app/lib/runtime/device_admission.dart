part of 'worker.dart';

/// Worker-local only. A source names a group of observations, never a device.
/// A null source represents overflow and requires proof covering all sources.
typedef WiredRiskRequest = ({
  int runtime,
  ConnectionTarget? source,
  ConnectionTarget target,
  int revision,
  Duration after,
  Duration now,
});

/// Supplied only by a trusted, read-only owner. Isolation must hold throughout
/// use for execution, routing, queues and consumers. Quiescence covers all
/// source work through the indicated lease, including mirrored replies.
final class WiredProof {
  const WiredProof({
    required this.runtime,
    required this.source,
    required this.target,
    required this.revision,
    required this.observedAt,
    required this.validUntil,
    required this.isolated,
  });
  final int runtime, revision;
  final ConnectionTarget? source;
  final ConnectionTarget target;
  final Duration observedAt, validUntil;
  final bool isolated;
}

typedef DeviceAdmission = ({
  Set<DeviceRestriction> restrictions,
  Duration? cutoff,
});

Duration? _earlier(Duration? a, Duration? b) =>
    a == null || b != null && b < a ? b : a;

typedef _Risk = ({int revision, Duration after});

extension _Admission on WorkerDispatcher {
  // The gate serializes owners. Only the exact live lease can continue.
  DeviceAdmission _assess(
    DeviceStartRequest start, {
    DeviceAttempt? owner,
    int? reservation,
    bool pathValid = true,
    Duration? cutoff,
    DeviceRestriction? invalid,
  }) {
    return _lastAdmission = _evaluate(
      start.target,
      owner: owner,
      reservation: reservation,
      pathValid: pathValid,
      cutoff: cutoff,
      invalid: invalid,
    );
  }

  // With no destination, publish only unconditional restrictions. Neither
  // snapshot creation nor an observation reaps attempts or records a decision.
  DeviceAdmission _evaluate(
    ConnectionTarget? target, {
    DeviceAttempt? owner,
    int? reservation,
    bool pathValid = true,
    Duration? cutoff,
    DeviceRestriction? invalid,
  }) {
    final holds = <DeviceRestriction>{?invalid};
    // Local proofs cover this Worker's own ledger only. No destination,
    // request ID or fresh gate can discharge an earlier generation's hold.
    if (bootstrap.inheritedCommands?.restricted == true) {
      holds.add(DeviceRestriction.ownership);
    }
    if (_stop || _closing || _permanentStop || (owner == null && _paused)) {
      holds.add(DeviceRestriction.stopped);
    }
    final lease = owner?.lease ?? reservation;
    if (gate.state == DeviceGateState.quarantined) {
      holds.add(DeviceRestriction.quarantined);
    } else if (lease == null
        ? gate.state != DeviceGateState.free
        : gate.state != DeviceGateState.occupied || gate.generation != lease) {
      holds.add(DeviceRestriction.busy);
    }
    if (owner != null) {
      if (!identical(owner, attempts.latest) ||
          owner.key.runtime != bootstrap.generation ||
          (owner.request is StartRecordedDiagnostic
              ? _attempt?.canceled == true
              : _check?.snapshot.cancelApplied == true)) {
        holds.add(DeviceRestriction.stopped);
      }
    }
    if (!pathValid) holds.add(DeviceRestriction.ownership);
    final risks = <ConnectionTarget?, _Risk>{};
    void include(ConnectionTarget? source, _Risk risk) {
      if ((risks[source]?.revision ?? -1) < risk.revision) risks[source] = risk;
    }

    for (final prior in attempts._retained) {
      if (identical(owner, prior)) continue;
      if (prior._localHold case final reason?) holds.add(reason);
      // The native ledger owns BLE holds, including pending handoffs and
      // mirrored replies after an attributable response.
      if (prior._wiredRisk) {
        if (target == null) {
          holds.add(DeviceRestriction.ownership);
          continue;
        }
        include(prior.request.target, (
          revision: prior.lease,
          after: prior._settledAt ?? bleClock.now(),
        ));
      }
    }
    if (attempts.historyIncomplete) {
      for (final entry in attempts.summarizedHolds.entries) {
        if (entry.value.localHold) holds.add(DeviceRestriction.quarantined);
        if (entry.value.risk case final risk?) include(entry.key, risk);
      }
    }
    for (final entry in risks.entries) {
      if (target == null) {
        holds.add(DeviceRestriction.ownership);
        break;
      }
      final now = bleClock.now();
      final risk = entry.value;
      WiredProof? proof;
      try {
        proof = wiredEvidence?.call((
          runtime: bootstrap.generation,
          source: entry.key,
          target: target,
          revision: risk.revision,
          after: risk.after,
          now: now,
        ));
      } catch (_) {
        // Missing and failed observations carry the same authority.
      }
      if (proof == null ||
          proof.runtime != bootstrap.generation ||
          proof.revision != risk.revision ||
          proof.source != entry.key ||
          proof.target != target ||
          proof.observedAt > now ||
          proof.observedAt < Duration.zero ||
          (proof.isolated
              ? entry.key == null || entry.key == target
              : proof.observedAt <= risk.after)) {
        holds.add(DeviceRestriction.ownership);
      } else {
        cutoff = _earlier(cutoff, proof.validUntil);
      }
    }
    if (cutoff != null && bleClock.now() >= cutoff) {
      holds.add(DeviceRestriction.expired);
    }
    return (restrictions: Set.unmodifiable(holds), cutoff: cutoff);
  }

  void _observeRecovery(ObserveRecovery message) {
    if (message.generation != bootstrap.generation ||
        message.sequence != _sequence) {
      return;
    }
    final target = message.target;
    final path = target is BleTarget
        ? _commandPaths.assessBleHolds(target)
        : _commandPaths.assessOther(target);
    final decision = _evaluate(
      target,
      pathValid: path.allowed,
      cutoff: path.cutoff,
      invalid: _currentSource(target, message.source)
          ? null
          : DeviceRestriction.stale,
    );
    final cutoff = decision.cutoff;
    send(
      RecoveryObservation(
        bootstrap.generation,
        message.sequence,
        message.id,
        decision.restrictions,
        cutoff == null ? null : cutoff - bleClock.now(),
      ),
    );
  }

  Duration? _requireAdmission(DeviceAdmission decision) {
    final holds = decision.restrictions;
    if (holds.isEmpty) return decision.cutoff;
    throw RuntimeFault(
      host: holds.contains(DeviceRestriction.stopped)
          ? CoordinationFault.stopped
          : holds.contains(DeviceRestriction.busy) ||
                holds.contains(DeviceRestriction.quarantined)
          ? CoordinationFault.deviceBusy
          : CoordinationFault.commandPathUnverified,
    );
  }
}
