part of 'worker.dart';

/// The resolver records the typed failure before the only connector call.
/// A generic connect failure with zero deliveries is insufficient.
bool retryableLookup(DeviceAttempt attempt) {
  final link = attempt.link;
  final first = attempt.terminalCheck;
  final last = attempt.check;
  final request = attempt.request;
  return request is StartDeviceCheck &&
      request.target is TcpTarget &&
      request.options.retryTemporaryDns &&
      first?.failure?.stage == MeshCoreSessionState.opening.name &&
      first?.failure?.kind == MeshCoreSessionFailureKind.transport.name &&
      first?.failure?.temporaryLookupFailure == true &&
      first?.cancelApplied == false &&
      last?.cancelApplied == false &&
      last?.info == null &&
      last?.submissions == 0 &&
      last?.sessionCleanup == DeviceCleanup.succeeded &&
      last?.observerCleanup == DeviceCleanup.succeeded &&
      last?.released == true &&
      last?.gateReleased == true &&
      last?.observerFailure == null &&
      last?.cleanupFailure == null &&
      attempt.factoryCalls == 1 &&
      attempt._localHold == null &&
      link.temporaryLookupFailure &&
      link.dnsCalls == 1 &&
      link.dnsSettled == 1 &&
      link.opens == 1 &&
      link.closeRequests == 1 &&
      link.openSucceeded == false &&
      link.deliveries == 0 &&
      link.submissions == 0 &&
      link.reservations == 0 &&
      !link.observationIncomplete &&
      [
        LinkResource.connector,
        LinkResource.frames,
        LinkResource.transport,
        LinkResource.session,
        LinkResource.checkObserver,
        LinkResource.lease,
      ].every((r) => link.resources[r] == ReleaseState.released) &&
      link.resources[LinkResource.socket] == ReleaseState.unused &&
      link.resources[LinkResource.socketReader] == ReleaseState.unused;
}

/// The parent owns a completion barrier across children, never a gate lease.
/// All transitions run on the Worker command loop or a fenced one-shot wake.
final class _CheckRetry {
  _CheckRetry(this.worker, this.start, this.envelope, this.access)
    : limit = (
        clock: worker.bleClock,
        cutoff:
            worker.bleClock.now() +
            Duration(seconds: start.options.initializationSeconds),
        error: const CompanionDeadlineExpired(
          CompanionDeadlineKind.initialization,
        ),
      );

  final WorkerDispatcher worker;
  final StartDeviceCheck start;
  final int envelope;
  final CompanionAccessDeadline limit;
  final done = Completer<void>();
  final results = <CheckRetryResult>[];
  Duration? access, waiting;
  Timer? _timer;
  int child = 1, _schedule = 0;
  bool _verifying = false;
  RetryEnd? _retired;

  // A new transport may add restrictions but cannot renew an old grant.
  final _limits = <CompanionAccessDeadline>[];
  List<CompanionAccessDeadline> preserveLimits(CompanionTransport transport) {
    _limits.addAll(ExpiringCompanionTransport.deadlinesOf(transport));
    return List.unmodifiable(_limits);
  }

  bool _accessFits(Duration required) =>
      (access == null || limit.clock.now() + required < access!) &&
      _limits.every((l) => l.clock.now() + required < l.cutoff);

  CheckRetryStatus get status =>
      CheckRetryStatus(start.id, child, results, waiting, null);
  bool get _current => identical(worker._retry, this);
  Duration get _startup =>
      Duration(milliseconds: start.options.startupMilliseconds);

  void beforeFactory(Duration? cutoff) {
    access = _earlier(access, cutoff);
    if (limit.clock.now() + _startup >= limit.cutoff) throw limit.error;
    if (!_accessFits(_startup)) {
      throw const RuntimeFault(host: CoordinationFault.commandPathUnverified);
    }
  }

  void retire(RetryEnd reason) {
    _retired ??= reason;
    // An admitted child still owns its frozen destination and cleanup.
    if (waiting != null) finish(_retired!);
  }

  void finish(RetryEnd end) {
    if (!_current) return;
    _timer?.cancel();
    worker._retryStatus = CheckRetryStatus(start.id, child, results, null, end);
    worker._retry = null;
    worker._deviceWork = null;
    done.complete();
    worker._emit();
  }

  void settled(DeviceAttempt facts) {
    if (!_current) return;
    final snapshot = facts.check!;
    final released =
        snapshot.released && snapshot.gateReleased && facts._localHold == null;
    results.add((
      child: child,
      observedAt: facts.observedAt,
      failure: facts.terminalCheck?.failure,
      released: released,
      succeeded: facts.checkSucceeded == true,
    ));
    access = _earlier(access, facts._cutoff);
    if (!released) return finish(RetryEnd.cleanup);
    // Cancel can arrive during cleanup, after success was already published.
    if (facts.checkSucceeded == true) return finish(RetryEnd.success);
    if (snapshot.cancelApplied) return finish(RetryEnd.canceled);
    if (_retired != null) return finish(_retired!);
    if (snapshot.failure?.kind == 'initializationTimeout' ||
        limit.clock.now() >= limit.cutoff) {
      return finish(RetryEnd.budget);
    }
    if (snapshot.failure?.kind == 'commandPathUnverified' ||
        !_accessFits(Duration.zero)) {
      return finish(RetryEnd.access);
    }
    if (!retryableLookup(facts)) return finish(RetryEnd.failed);
    if (child >= 3) return finish(RetryEnd.exhausted);
    final delay = Duration(seconds: child);
    if (!_eligible(delay)) return;
    waiting = delay;
    _arm(limit.clock.now() + delay);
    worker._retryStatus = status;
    worker._emit();
  }

  bool _eligible(Duration delay) {
    final prior = worker.attempts.latest;
    if (!_current) return false;
    if (_retired != null ||
        !worker._canAdmit ||
        !worker._currentSource(start.target, start.source) ||
        prior == null ||
        !identical(prior.request, start) ||
        prior.key.child != child ||
        prior.lease != worker.gate.generation ||
        !retryableLookup(prior)) {
      finish(RetryEnd.revoked);
      return false;
    }
    try {
      final path = worker._commandPaths.assessOther(start.target);
      access = worker._requireAdmission(
        worker._assess(
          start,
          pathValid: path.allowed,
          cutoff: _earlier(access, path.cutoff),
        ),
      );
    } catch (_) {
      finish(RetryEnd.access);
      return false;
    }
    if (!_accessFits(delay + _startup)) {
      finish(RetryEnd.access);
      return false;
    }
    if (limit.clock.now() + delay + _startup >= limit.cutoff) {
      finish(RetryEnd.budget);
      return false;
    }
    return true;
  }

  void _arm(Duration due) {
    final token = ++_schedule;
    final previous = child;
    _timer = limit.clock.schedule(due - limit.clock.now(), () {
      if (!_current || token != _schedule || previous != child) return;
      if (limit.clock.now() < due) return _arm(due);
      if (!_eligible(Duration.zero)) return;
      _verifying = true;
      // Bound the selection round trip even if the root stops responding.
      final verification = ++_schedule;
      _expireVerification(verification);
      worker.send(
        VerifyCheckRetry(
          worker.bootstrap.generation,
          start.id,
          child + 1,
          verification,
        ),
      );
    });
  }

  void _expireVerification(int token) {
    final cutoff = _earlier(limit.cutoff, access)!;
    late final Timer timer;
    _timer = timer = limit.clock.schedule(cutoff - limit.clock.now(), () {
      if (!_current || token != _schedule || !identical(timer, _timer)) return;
      if (limit.clock.now() < cutoff) return _expireVerification(token);
      finish(cutoff < limit.cutoff ? RetryEnd.access : RetryEnd.budget);
    });
  }

  void confirm(ConfirmCheckRetry reply) {
    if (!_current ||
        !_verifying ||
        reply.generation != worker.bootstrap.generation ||
        reply.id != start.id ||
        reply.child != child + 1 ||
        reply.schedule != _schedule) {
      return;
    }
    _verifying = false;
    _schedule++;
    _timer?.cancel();
    if (!reply.allowed) return finish(RetryEnd.revoked);
    if (!_eligible(Duration.zero)) return;
    waiting = null;
    child++;
    worker._startDevice(
      start,
      worker.gate.acquire(),
      envelope: envelope,
      cutoff: access,
    );
  }
}
