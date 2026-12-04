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

  bool admitBle(BleBridgeGrant grant) {
    return clock.now() < grant.cutoff && bleStarting(grant);
  }

  /// Rechecks captured evidence after Commit without extending or reusing the
  /// Prepare budget. Registration and Session retain their independent timing.
  bool bleStarting(BleBridgeGrant grant) {
    if (grant.scope.runtime != runtime || _pending != null) {
      return false;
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
      return false;
    }
    for (final entry in _paths.entries) {
      if (!_checkHold(
        grant.target,
        entry.key,
        entry.value,
        canBeIndependent:
            entry.key != 0 && grant.path != 0 && entry.key != grant.path,
      )) {
        return false;
      }
    }
    _paths.putIfAbsent(
      grant.path,
      () => _PathHistory(verifyAfter: _unmappedUse),
    );
    return true;
  }

  bool admitOther(ConnectionTarget target) {
    if (target is BleTarget || _pending != null) return false;
    for (final entry in _paths.entries) {
      final path = entry.key;
      final history = entry.value;
      if (!_checkHold(target, path, history, canBeIndependent: true)) {
        return false;
      }
      final after = history.destinationAfter;
      if (after != null &&
          _evidence(
                target,
                path,
                BleEvidencePurpose.verifyDestination,
                after,
              ) ==
              null) {
        return false;
      }
    }
    return true;
  }

  /// Invalidate verification just before the existing USB/TCP factory runs.
  void otherStarting(ConnectionTarget target) {
    final now = clock.now();
    _unmappedUse = now;
    for (final entry in _paths.entries) {
      final history = entry.value;
      if (_evidence(
        target,
        entry.key,
        BleEvidencePurpose.verifyDestination,
        history.destinationAfter,
      ) is! BleIsolatedEndpoint) {
        history.verifyAfter = now;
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
        history.holdAfter = now;
      }
      for (final entry in _paths.entries) {
        if (entry.key != grant.path) entry.value.verifyAfter = now;
      }
    }
    _pending = null;
  }

  bool _checkHold(
    ConnectionTarget target,
    int path,
    _PathHistory history, {
    required bool canBeIndependent,
  }) {
    final after = history.holdAfter;
    if (after == null) return true;
    switch (_evidence(target, path, BleEvidencePurpose.clearHold, after)) {
      case BlePathQuiescence():
        history.holdAfter = null;
        return true;
      case BleIsolatedEndpoint():
        return canBeIndependent;
      case null:
        return false;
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

final class _PathHistory {
  _PathHistory({this.verifyAfter});
  Duration? verifyAfter, destinationAfter, holdAfter;
}

final class _PendingWrite {
  const _PendingWrite(this.grant, this.write);
  final BleBridgeGrant grant;
  final int write;
}
