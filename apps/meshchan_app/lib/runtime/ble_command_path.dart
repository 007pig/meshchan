import 'package:meshcore_link/meshcore_link.dart';

import '../ble/ble_bridge_protocol.dart';

enum BleEvidencePurpose { verifyBle, clearHold, verifyDestination }

enum BlePathWriteDisposition { response, notSubmitted, uncertain }

/// Worker-local input for a qualified procedure or exclusive endpoint provider.
final class BlePathEvidenceRequest {
  const BlePathEvidenceRequest({
    required this.runtime,
    required this.target,
    required this.path,
    required this.now,
    required this.after,
    required this.purpose,
  });

  final int runtime, path;
  final ConnectionTarget target;
  final Duration now;
  final Duration? after;
  final BleEvidencePurpose purpose;
}

/// Returns evidence already observed for this exact request while the
/// procedure's exclusivity conditions still hold. Implementations must not
/// prompt, acquire an endpoint, or treat the request timestamp as an observation.
abstract interface class BlePathEvidenceProvider {
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request);
}

sealed class BlePathEvidence {
  const BlePathEvidence({
    required this.runtime,
    required this.target,
    required this.path,
    required this.observedAt,
    required this.validUntil,
  });

  final int runtime, path;
  final ConnectionTarget target;
  final Duration observedAt, validUntil;
}

/// Independent observation that no old work or reply can cross this path.
final class BlePathQuiescence extends BlePathEvidence {
  const BlePathQuiescence({
    required super.runtime,
    required super.target,
    required super.path,
    required super.observedAt,
    required super.validUntil,
  });
}

/// Qualified isolation of the captured destination from the named source path.
/// It cannot clear a hold on that source path.
final class BleIsolatedEndpoint extends BlePathEvidence {
  const BleIsolatedEndpoint({
    required super.runtime,
    required super.target,
    required super.path,
    required super.observedAt,
    required super.validUntil,
  });
}

/// Evidence captured for this Open, including proofs of previously held paths.
final class BleOpenEvidence {
  const BleOpenEvidence._(this.validUntil, this._clearances);

  final Duration validUntil;
  final _HoldClearances _clearances;
}

/// Runtime-owned admission history. Calls are synchronous under DeviceGate.
/// Path equality can identify the same BLE selection across scans. Different
/// keys never establish isolation on their own.
final class BleCommandPathLedger {
  BleCommandPathLedger({
    required this.runtime,
    this.provider,
    this.clock = const ProcessCompanionDeadlineClock(),
  });

  final int runtime;
  final BlePathEvidenceProvider? provider;
  final CompanionDeadlineClock clock;
  final _paths = <int, _PathHistory>{};
  Duration? _unmappedUse;
  _PendingWrite? _pending;
  _WiredUse? _wiredUse;

  // A matched BLE reply still crosses the destination boundary on a
  // switch to wired. Uncertain writes affect both kinds of destination.
  bool get requiresDestinationProof =>
      _paths.values.any((path) => path.destinationAfter != null);
  bool get hasPendingHold =>
      _pending != null || _paths.values.any((path) => path.hold != null);

  /// Target-specific isolation permits explicit preflight only. The grant
  /// must still identify a distinct known path in [bleOpenEvidence].
  ({bool allowed, Duration? cutoff}) assessBleHolds(BleTarget target) {
    if (_pending != null) return (allowed: false, cutoff: null);
    Duration? cutoff;
    for (final entry in _paths.entries) {
      final hold = entry.value.hold;
      if (hold == null) continue;
      final evidence = _checkHold(
        target,
        entry.key,
        hold.after,
        canBeIndependent: entry.key != 0 && target != hold.target,
      );
      if (evidence == null) return (allowed: false, cutoff: null);
      if (cutoff == null || evidence.validUntil < cutoff) {
        cutoff = evidence.validUntil;
      }
    }
    return (allowed: true, cutoff: cutoff);
  }

  bool admitBle(BleBridgeGrant grant) {
    return clock.now() < grant.cutoff && bleOpenEvidence(grant) != null;
  }

  /// Collects evidence without clearing a hold on a prospective Open.
  BleOpenEvidence? bleOpenEvidence(BleBridgeGrant grant) {
    if (grant.scope.runtime != runtime ||
        _pending != null ||
        _wiredUse != null) {
      return null;
    }
    final history = _paths[grant.path];
    final verification = _evidence(
      grant.target,
      grant.path,
      BleEvidencePurpose.verifyBle,
      history == null ? _unmappedUse : history.verifyAfter,
    );
    if (verification is! BlePathQuiescence &&
        (verification is! BleIsolatedEndpoint || grant.path == 0)) {
      return null;
    }
    var cutoff = verification!.validUntil;
    final clearances = _HoldClearances();
    for (final entry in _paths.entries) {
      final heldAfter = entry.value.hold?.after;
      if (heldAfter == null) continue;
      final evidence = _checkHold(
        grant.target,
        entry.key,
        heldAfter,
        canBeIndependent:
            entry.key != 0 && grant.path != 0 && entry.key != grant.path,
      );
      if (evidence == null) return null;
      if (evidence.validUntil < cutoff) cutoff = evidence.validUntil;
      if (evidence is BlePathQuiescence) {
        clearances[entry.value] = (heldAfter, evidence.validUntil);
      }
    }
    if (clock.now() >= cutoff) return null;
    _paths.putIfAbsent(
      grant.path,
      () => _PathHistory(verifyAfter: _unmappedUse),
    );
    return BleOpenEvidence._(cutoff, clearances);
  }

  /// A matching Ready proves the root used this evidence to open the link.
  void bleOpened(BleOpenEvidence evidence) {
    final now = clock.now();
    if (now < evidence.validUntil) _clearHolds(evidence._clearances, now);
  }

  bool admitOther(ConnectionTarget target) => assessOther(target).allowed;

  ({bool allowed, Duration? cutoff}) assessOther(ConnectionTarget target) {
    final path = _admitOther(target, starting: false);
    return (allowed: path != null, cutoff: path?.cutoff);
  }

  /// Complete the owner's remaining admission checks under the same gate.
  /// If they throw, leave BLE usage and pending clearances untouched.
  bool otherStarting(
    ConnectionTarget target, {
    void Function(bool allowed, Duration? cutoff)? requireAdmission,
  }) {
    final use = _admitOther(target, starting: true);
    requireAdmission?.call(use != null, use?.cutoff);
    if (use == null) return false;
    _wiredUse = use;
    _markWiredUse(clock.now(), use.isolatedUntil);
    return true;
  }

  /// Earliest required evidence cutoff for the current wired attempt, if any.
  Duration? get wiredEvidenceCutoff => _wiredUse?.cutoff;

  _WiredUse? _admitOther(ConnectionTarget target, {required bool starting}) {
    if (target is BleTarget ||
        _pending != null ||
        (starting && _wiredUse != null)) {
      return null;
    }
    Duration? cutoff;
    final isolatedUntil = <_PathHistory, Duration>{};
    final clearances = _HoldClearances();
    void requireEvidence(BlePathEvidence evidence) {
      if (cutoff == null || evidence.validUntil < cutoff!) {
        cutoff = evidence.validUntil;
      }
    }

    for (final entry in _paths.entries) {
      final path = entry.key;
      final history = entry.value;
      if (history.hold?.after case final heldAfter?) {
        final hold = _checkHold(
          target,
          path,
          heldAfter,
          canBeIndependent: true,
        );
        if (hold == null) return null;
        requireEvidence(hold);
        if (starting && hold is BlePathQuiescence) {
          clearances[history] = (heldAfter, hold.validUntil);
        }
      }
      final after = history.destinationAfter;
      if (after == null && !starting) continue;
      final destination = _evidence(
        target,
        path,
        BleEvidencePurpose.verifyDestination,
        after,
      );
      if (after != null) {
        if (destination == null) return null;
        requireEvidence(destination);
      }
      if (starting && destination is BleIsolatedEndpoint) {
        isolatedUntil[history] = destination.validUntil;
      }
    }
    final now = clock.now();
    if (cutoff case final deadline? when now >= deadline) return null;
    return _WiredUse(cutoff, isolatedUntil, clearances);
  }

  /// Advances the evidence boundary before the worker releases its device gate.
  void otherSettled() {
    final use = _wiredUse;
    if (use == null) return;
    final now = clock.now();
    _markWiredUse(now, use.isolatedUntil);
    _clearHolds(use.clearances, now);
    _wiredUse = null;
  }

  void _markWiredUse(Duration now, Map<_PathHistory, Duration> isolatedUntil) {
    _unmappedUse = now;
    for (final history in _paths.values) {
      final isolated = isolatedUntil[history];
      if (isolated == null || now >= isolated) history.verifyAfter = now;
    }
  }

  void _clearHolds(_HoldClearances clearances, Duration now) {
    for (final entry in clearances.entries) {
      final (heldAfter, validUntil) = entry.value;
      if (now < validUntil && entry.key.hold?.after == heldAfter) {
        entry.key.hold = null;
      }
    }
  }

  /// Installs a provisional hold before any message can reach native write.
  void bleWriteDispatched(BleBridgeGrant grant, int write) {
    assert(grant.scope.runtime == runtime && _pending == null);
    _pending = _PendingWrite(grant, write);
  }

  void bleWriteSettled(
    BleBridgeGrant grant,
    int write,
    BlePathWriteDisposition disposition,
  ) {
    final pending = _pending;
    if (pending == null ||
        !identical(pending.grant, grant) ||
        pending.write != write) {
      return;
    }
    if (disposition != BlePathWriteDisposition.notSubmitted) {
      final now = clock.now();
      _unmappedUse = now;
      final history = _paths.putIfAbsent(grant.path, _PathHistory.new);
      history.destinationAfter = now;
      if (disposition == BlePathWriteDisposition.uncertain) {
        // Keep retry verification anchored to this write after the hold clears.
        history.verifyAfter = now;
        history.hold = (after: now, target: grant.target);
      }
      for (final entry in _paths.entries) {
        if (entry.key != grant.path) entry.value.verifyAfter = now;
      }
    }
    _pending = null;
  }

  BlePathEvidence? _checkHold(
    ConnectionTarget target,
    int path,
    Duration heldAfter, {
    required bool canBeIndependent,
  }) {
    switch (_evidence(target, path, BleEvidencePurpose.clearHold, heldAfter)) {
      case final BlePathQuiescence evidence:
        return evidence;
      case final BleIsolatedEndpoint evidence:
        return canBeIndependent ? evidence : null;
      case null:
        return null;
    }
  }

  BlePathEvidence? _evidence(
    ConnectionTarget target,
    int path,
    BleEvidencePurpose purpose,
    Duration? after,
  ) {
    final now = clock.now();
    BlePathEvidence? evidence;
    try {
      evidence = provider?.evidenceFor(
        BlePathEvidenceRequest(
          runtime: runtime,
          target: target,
          path: path,
          now: now,
          after: after,
          purpose: purpose,
        ),
      );
    } catch (_) {
      return null;
    }
    if (evidence == null ||
        evidence.runtime != runtime ||
        evidence.target != target ||
        evidence.path != path ||
        evidence.observedAt > now ||
        clock.now() >= evidence.validUntil) {
      return null;
    }
    // A qualified independent endpoint excludes these source effects. A
    // quiescence observation must postdate the most recent relevant effect.
    if (evidence is BlePathQuiescence &&
        after != null &&
        evidence.observedAt <= after) {
      return null;
    }
    return evidence;
  }
}

typedef _HoldClearances = Map<_PathHistory, (Duration, Duration)>;

final class _WiredUse {
  const _WiredUse(this.cutoff, this.isolatedUntil, this.clearances);

  final Duration? cutoff;
  final Map<_PathHistory, Duration> isolatedUntil;
  final _HoldClearances clearances;
}

final class _PathHistory {
  _PathHistory({this.verifyAfter});
  Duration? verifyAfter, destinationAfter;
  ({Duration after, BleTarget target})? hold;
}

final class _PendingWrite {
  const _PendingWrite(this.grant, this.write);
  final BleBridgeGrant grant;
  final int write;
}
