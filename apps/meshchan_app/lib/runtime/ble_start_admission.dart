part of 'worker.dart';

/// Holds the single DeviceGate lease between Prepare and Commit.
/// A retired Prepare can settle locally even with a silent root.
extension _WorkerBleAdmission on WorkerDispatcher {
  void _prepareBle(int id, PrepareBleStart request) {
    try {
      final start = request.start;
      _validateStart(start, ble: true);
      final bridge = _ble;
      if (bridge == null) {
        throw const RuntimeFault(
          host: CoordinationFault.bleSelectionUnavailable,
        );
      }
      final lease = gate.acquire();
      final now = bleClock.now();
      final budget = now + const Duration(seconds: 5);
      final cutoff = request.originCutoff < budget
          ? request.originCutoff
          : budget;
      if (now >= cutoff) {
        gate.settle(lease, released: true);
        throw const RuntimeFault(host: CoordinationFault.bleAdmissionTimeout);
      }
      final work = _blePreparation = _BlePreparation(
        id,
        start,
        BleBridgeScope(
          runtime: bootstrap.generation,
          lease: lease,
          start: start.id,
          kind: start.kind,
          preflight: id,
        ),
        cutoff,
      );
      _deviceWork = work.completion.future;
      _emit();
      _schedulePrepareExpiry(work);
      unawaited(_preflight(bridge, work));
    } catch (e) {
      _reply(id, error: e);
    }
  }

  void _schedulePrepareExpiry(_BlePreparation work) {
    final remaining = work.cutoff - bleClock.now();
    work.timer = bleClock.schedule(remaining, () {
      if (!identical(_blePreparation, work)) return;
      if (bleClock.now() >= work.cutoff) {
        _retirePreparation(CoordinationFault.bleAdmissionTimeout);
      } else {
        _schedulePrepareExpiry(work);
      }
    });
  }

  Future<void> _preflight(BleWorkerBridge bridge, _BlePreparation work) async {
    try {
      final grant = await bridge.preflight(
        scope: work.scope,
        target: work.start.target as BleTarget,
        cutoff: work.cutoff,
      );
      if (!identical(_blePreparation, work)) return;
      if (bleClock.now() >= work.cutoff) {
        _retirePreparation(CoordinationFault.bleAdmissionTimeout);
      } else if (!_commandPaths.admitBle(grant)) {
        _retirePreparation(CoordinationFault.commandPathUnverified);
      } else {
        work.grant = grant;
        _reply(
          work.requestId,
          value: BleStartPrepared(work.scope, work.cutoff),
        );
      }
    } catch (_) {
      if (identical(_blePreparation, work)) {
        _retirePreparation(
          bleClock.now() >= work.cutoff
              ? CoordinationFault.bleAdmissionTimeout
              : CoordinationFault.bleSelectionUnavailable,
        );
      }
    }
  }

  void _commitBle(int requestId, BleStartPrepared prepared) {
    final work = _blePreparation;
    final grant = work?.grant;
    if (work == null ||
        grant == null ||
        work.scope != prepared.scope ||
        work.cutoff != prepared.cutoff ||
        work.scope.lease != gate.generation) {
      final retired = _lastRetiredPreparation;
      _reply(
        requestId,
        error: RuntimeFault(
          host:
              retired?.scope == prepared.scope &&
                  retired?.cutoff == prepared.cutoff
              ? retired!.retirement
              : CoordinationFault.staleRequest,
        ),
      );
      return;
    }
    try {
      _validateStart(work.start, ble: true);
      if (bleClock.now() >= work.cutoff) {
        throw const RuntimeFault(host: CoordinationFault.bleAdmissionTimeout);
      }
      if (!_commandPaths.admitBle(grant)) {
        throw const RuntimeFault(host: CoordinationFault.commandPathUnverified);
      }
      _ble!.commit(grant);
      work.timer.cancel();
      _blePreparation = null;
      _startDevice(work.start, work.scope.lease, prepared: work);
      _reply(requestId, value: const Accepted());
    } catch (error) {
      if (identical(_blePreparation, work)) {
        _retirePreparation(
          RuntimeFault.from(error).host ??
              CoordinationFault.bleSelectionUnavailable,
        );
      }
      _reply(requestId, error: error);
    }
  }

  bool _retireMatchingStart(
    BleBridgeStartKind kind,
    int start,
    CoordinationFault fault,
  ) {
    final work = _blePreparation;
    if (work?.scope.kind != kind || work?.scope.start != start) return false;
    _retirePreparation(fault);
    return true;
  }

  void _retirePreparation(CoordinationFault fault) {
    final work = _blePreparation;
    if (work == null) return;
    _blePreparation = null;
    _lastRetiredPreparation = work;
    work.retirement = fault;
    work.timer.cancel();
    _ble!.retirePreflight(work.scope);
    switch (work.scope.kind) {
      case BleBridgeStartKind.check:
        _retiredCheck = work.scope.start;
        _lastCheckId = work.scope.start;
      case BleBridgeStartKind.diagnostic:
        _retiredDiagnostic = work.scope.start;
        _lastAttemptId = work.scope.start;
    }
    gate.settle(work.scope.lease, released: true);
    _deviceWork = null;
    work.completion.complete();
    _emit();
    if (work.grant == null) {
      _reply(work.requestId, error: RuntimeFault(host: fault));
    }
  }
}

final class _BlePreparation {
  _BlePreparation(this.requestId, this.start, this.scope, this.cutoff);
  final int requestId;
  final DeviceStartRequest start;
  final BleBridgeScope scope;
  final Duration cutoff;
  final completion = Completer<void>();
  late final Timer timer;
  BleBridgeGrant? grant;
  CoordinationFault? retirement;
}
