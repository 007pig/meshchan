import 'dart:async';

import 'package:meshcore_link/meshcore_link.dart';

import '../ble/ble_bridge_protocol.dart';
import 'device_protocol.dart';
import 'protocol.dart' show CoordinationFault, RuntimeFault;

/// Worker-owned single attempt. The dispatcher registers its full settlement
/// barrier before run() can construct anything. No native objects leave here.
final class FiniteDeviceCheck {
  FiniteDeviceCheck(
    this.id,
    this.target,
    this.options, {
    required this.createTransport,
    required this.publish,
    this.lease,
    this.evidence,
    this.initializationLimit,
    MeshCoreSession Function(CompanionTransport, DeviceCheckOptions)?
    createSession,
    Future<void> Function(StreamSubscription<MeshCoreSessionEvent>)?
    cancelObserver,
  }) : createSession =
           createSession ??
           ((t, o) => _session(t, o, evidence, initializationLimit)),
       cancelObserver = cancelObserver ?? _cancelObserver;
  static MeshCoreSession _session(
    CompanionTransport transport,
    DeviceCheckOptions o,
    LinkEvidence? evidence,
    CompanionAccessDeadline? initializationLimit,
  ) => MeshCoreSession(
    transport: transport,
    evidence: evidence,
    appName: 'Meshchan',
    requestTimeout: Duration(seconds: o.requestSeconds),
    initializationTimeout: Duration(seconds: o.initializationSeconds),
    initializationLimit: initializationLimit,
    startupDelay: Duration(milliseconds: o.startupMilliseconds),
  );
  static Future<void> _cancelObserver(
    StreamSubscription<MeshCoreSessionEvent> subscription,
  ) => subscription.cancel();
  final int id;
  final int? lease;
  final LinkEvidence? evidence;
  final CompanionAccessDeadline? initializationLimit;
  final ConnectionTarget target;
  final DeviceCheckOptions options;
  final CompanionTransportFactory createTransport;
  final MeshCoreSession Function(CompanionTransport, DeviceCheckOptions)
  createSession;
  final Future<void> Function(StreamSubscription<MeshCoreSessionEvent>)
  cancelObserver;
  final void Function(DeviceCheckSnapshot) publish;
  MeshCoreSession? _sessionValue;
  Future<void>? _closing;
  DeviceCheckCancellation? _cancellation;
  bool _settled = false, _gateReleased = false;
  MeshCoreSessionState _state = MeshCoreSessionState.idle;
  DeviceCleanup _cleanup = DeviceCleanup.notRequired,
      _observer = DeviceCleanup.notRequired;
  DeviceFailure? _failure, _cleanupFailure, _observerFailure;
  DeviceInformation? _info;
  DateTime? _resultObservedAt;
  BleBridgeReleaseFact? _bleRelease;
  DeviceCheckSnapshot get snapshot => DeviceCheckSnapshot(
    id: id,
    lease: lease,
    target: target,
    options: options,
    state: _state,
    cancellation: _cancellation,
    sessionCleanup: _cleanup,
    observerCleanup: _observer,
    failure: _failure,
    cleanupFailure: _cleanupFailure,
    observerFailure: _observerFailure,
    info: _info,
    resultObservedAt: _resultObservedAt,
    bleRelease: _bleRelease,
    gateReleased: _gateReleased,
    submissions: evidence?.observationIncomplete == false
        ? evidence?.submissions
        : null,
    settled: _settled,
  );
  void _emit() => publish(snapshot);
  void cancel({
    DeviceCheckCancellation reason = DeviceCheckCancellation.requested,
  }) {
    if (_settled || _cancellation != null) return;
    _cancellation = reason;
    if (_sessionValue == null && reason != DeviceCheckCancellation.fault) {
      _resultObservedAt ??= DateTime.now().toUtc();
    }
    _emit();
    if (_sessionValue != null) _close();
  }

  void observeBleRelease(BleBridgeReleaseFact fact) {
    _bleRelease = fact;
    _emit();
  }

  void confirmGateRelease() {
    _gateReleased = true;
    _emit();
  }

  DeviceFailure _describe(Object error) => switch (error) {
    CompanionDeadlineExpired(kind: CompanionDeadlineKind.initialization) =>
      const DeviceFailure('initializationTimeout'),
    MeshCoreSessionFailure(
      kind: MeshCoreSessionFailureKind.transport,
      stage: MeshCoreSessionState.opening,
      cause: final TcpTransportFailure cause,
    )
        when evidence?.temporaryLookupFailure == true &&
            cause.isTemporaryLookupFor(evidence!) =>
      DeviceFailure.from(error, temporaryLookupFailure: true),
    RuntimeFault(host: CoordinationFault.commandPathUnverified) =>
      const DeviceFailure('commandPathUnverified'),
    _ => DeviceFailure.from(error, ble: target is BleTarget),
  };

  void _observeFailure(Object error) {
    _failure ??= _describe(error);
    _resultObservedAt ??= DateTime.now().toUtc();
  }

  Future<void> _close() => _closing ??= _observeClose();
  Future<void> _observeClose() async {
    _cleanup = DeviceCleanup.pending;
    _state = MeshCoreSessionState.closing;
    _emit();
    try {
      await _sessionValue!.close();
      _cleanup = DeviceCleanup.succeeded;
    } catch (e) {
      _cleanup = DeviceCleanup.failed;
      _cleanupFailure = _describe(e);
    }
    _state = _sessionValue!.state;
    _emit();
  }

  Future<void>? _runResult;
  Future<void> run() => _runResult ??= _run();

  void _requireTime() {
    if (initializationLimit case final limit?) {
      final startup = Duration(milliseconds: options.startupMilliseconds);
      if (limit.cutoff - limit.clock.now() <= startup) throw limit.error;
    }
  }

  Future<void> _run() async {
    CompanionTransport? unowned;
    StreamSubscription<MeshCoreSessionEvent>? observer;
    try {
      // A processable stop/cancel checkpoint precedes construction/open.
      await Future<void>.delayed(Duration.zero);
      if (_cancellation != null) return;
      _requireTime();
      unowned = createTransport(target);
      _cleanup = DeviceCleanup.pending;
      _requireTime();
      final session = _sessionValue = createSession(unowned, options);
      unowned = null; // Session exclusively owns transport, including close.
      observer = session.events.listen(
        (event) {
          if (_settled) return;
          if (event is MeshCoreSessionStateChanged) _state = event.state;
          if (event is MeshCoreSessionFailed &&
              event.failure.kind != MeshCoreSessionFailureKind.cleanup) {
            _observeFailure(event.failure);
          }
          _emit();
        },
        onError: (Object _) {
          _observerFailure = const DeviceFailure('observationFailed');
          cancel(reason: DeviceCheckCancellation.fault);
        },
      );
      _observer = DeviceCleanup.pending;
      evidence?.resources[LinkResource.checkObserver] = ReleaseState.acquired;
      if (_cancellation != null) return;
      try {
        final info = await session.connect();
        final observedAt = DateTime.now().toUtc();
        _info = DeviceInformation(info, target, observedAt);
        _resultObservedAt ??= observedAt;
        _state = session.state;
        _emit(); // Information is visible even if close never settles.
      } catch (e) {
        _observeFailure(e);
        _emit();
      }
    } catch (e) {
      _observeFailure(e);
      _emit();
    } finally {
      if (_sessionValue != null) {
        await _close(); // Same actual close result on every path.
      } else if (unowned != null) {
        // A rejected claim may belong to another live session. Report this
        // transport's cleanup only on the Check that created it.
        try {
          await unowned.close();
          _cleanup = DeviceCleanup.succeeded;
        } catch (e) {
          _cleanup = DeviceCleanup.failed;
          _cleanupFailure = _describe(e);
        }
      }
      final primary = _sessionValue?.lastFailure;
      if (primary != null &&
          primary.kind != MeshCoreSessionFailureKind.cleanup) {
        _observeFailure(primary);
      }
      if (observer != null) {
        try {
          evidence?.resources[LinkResource.checkObserver] =
              ReleaseState.releasing;
          await cancelObserver(observer);
          evidence?.resources[LinkResource.checkObserver] =
              ReleaseState.released;
          _observer = _observerFailure == null
              ? DeviceCleanup.succeeded
              : DeviceCleanup.failed;
        } catch (_) {
          evidence?.resources[LinkResource.checkObserver] = ReleaseState.failed;
          _observer = DeviceCleanup.failed;
          _observerFailure = const DeviceFailure('observerCleanup');
        }
      }
      _settled = true;
      _emit();
    }
  }
}
