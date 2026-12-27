import 'package:meshcore_link/meshcore_link.dart';

import '../ble/ble_bridge_protocol.dart';

/// Session-only host policy, independent of diagnostic/profile parameters.
final class DeviceCheckOptions {
  const DeviceCheckOptions({
    this.requestSeconds = 5,
    this.retryTemporaryDns = false,
    this.initializationSeconds = 15,
    this.startupMilliseconds = 0,
  });
  final bool retryTemporaryDns;
  final int requestSeconds, initializationSeconds, startupMilliseconds;
  bool get valid =>
      requestSeconds >= 1 &&
      requestSeconds <= 86400 &&
      initializationSeconds >= 1 &&
      initializationSeconds <= 86400 &&
      startupMilliseconds >= 0 &&
      startupMilliseconds <= 86399999 &&
      startupMilliseconds < initializationSeconds * 1000;
}

enum DeviceCleanup { notRequired, pending, succeeded, failed }

/// The first reason the worker stopped the Check.
enum DeviceCheckCancellation { requested, stop, fault }

/// No cause, stack, device text, frames or key material crosses this boundary.
final class DeviceFailure {
  const DeviceFailure(
    this.kind, {
    this.stage,
    this.temporaryLookupFailure = false,
    this.commandOpcode,
    this.expectedResponseOpcode,
    this.deviceErrorCode,
    this.deviceErrorName,
    this.bleFailure,
    this.bleStage,
    this.bleAuthenticationFailed = false,
  });
  factory DeviceFailure.from(
    Object error, {
    bool ble = false,
    bool temporaryLookupFailure = false,
  }) {
    final session = error is MeshCoreSessionFailure ? error : null;
    final cause = session == null ? error : session.cause;
    final bridge = cause is BleBridgeTransportException ? cause : null;
    final disconnect = cause is BleBridgeDisconnected ? cause : null;
    return DeviceFailure(
      session?.kind.name ??
          (bridge == null ? 'observationFailed' : 'transport'),
      stage: session?.stage.name,
      temporaryLookupFailure: temporaryLookupFailure,
      commandOpcode: session?.commandOpcode,
      expectedResponseOpcode: session?.expectedResponseOpcode,
      deviceErrorCode: session?.deviceErrorCode,
      deviceErrorName: session?.deviceErrorName,
      bleFailure:
          bridge?.failure ??
          (ble && cause is CompanionTransportDisconnected
              ? BleBridgeFailure.disconnected
              : null),
      bleStage: disconnect?.stage ?? bridge?.stage,
      bleAuthenticationFailed: disconnect?.authenticationFailed ?? false,
    );
  }
  final String kind;
  final bool temporaryLookupFailure;
  final String? stage, deviceErrorName;
  final int? commandOpcode, expectedResponseOpcode, deviceErrorCode;
  final BleBridgeFailure? bleFailure;
  final BleBridgeStage? bleStage;
  final bool bleAuthenticationFailed;
}

/// Historical display data only. Deliberately excludes the public key.
final class DeviceInformation {
  DeviceInformation(MeshCoreSessionInfo info, this.target, this.observedAt)
    : nodeName = info.selfInfo.nodeName,
      hardwareModel = info.deviceInfo.hardwareModel,
      firmwareVersion = info.deviceInfo.firmwareVersion,
      firmwareBuildDate = info.deviceInfo.firmwareBuildDate,
      protocolVersion = info.deviceInfo.protocolVersion,
      appTargetVersion = info.appTargetVersion,
      maxContacts = info.deviceInfo.maxContacts,
      maxChannels = info.deviceInfo.maxChannels,
      repeatEnabled = info.deviceInfo.repeatEnabled,
      pathHashMode = info.deviceInfo.pathHashMode,
      advertType = info.selfInfo.advertType,
      txPowerDbm = info.selfInfo.txPowerDbm,
      maxTxPowerDbm = info.selfInfo.maxTxPowerDbm,
      radioFrequencyKhz = info.selfInfo.radioFrequencyKhz,
      radioBandwidthHz = info.selfInfo.radioBandwidthHz,
      radioSpreadingFactor = info.selfInfo.radioSpreadingFactor,
      radioCodingRate = info.selfInfo.radioCodingRate;
  final ConnectionTarget target;
  final String nodeName, hardwareModel, firmwareVersion, firmwareBuildDate;
  final DateTime observedAt;
  final int protocolVersion,
      appTargetVersion,
      maxContacts,
      maxChannels,
      advertType,
      txPowerDbm,
      maxTxPowerDbm,
      radioFrequencyKhz,
      radioBandwidthHz,
      radioSpreadingFactor,
      radioCodingRate;
  final bool? repeatEnabled;
  final int? pathHashMode;
}

final class DeviceCheckSnapshot {
  const DeviceCheckSnapshot({
    required this.id,
    required this.target,
    required this.options,
    this.lease,
    this.state = MeshCoreSessionState.idle,
    this.cancellation,
    this.sessionCleanup = DeviceCleanup.notRequired,
    this.observerCleanup = DeviceCleanup.notRequired,
    this.failure,
    this.cleanupFailure,
    this.observerFailure,
    this.info,
    this.resultObservedAt,
    this.bleRelease,
    this.gateReleased = false,
    this.submissions,
    this.settled = false,
  });
  final int id;

  /// The Worker gate lease distinguishes retry children of one parent.
  final int? lease;
  final ConnectionTarget target;
  final DeviceCheckOptions options;
  final MeshCoreSessionState state;
  final DeviceCheckCancellation? cancellation;
  bool get cancelApplied => cancellation != null;
  final bool settled;
  final DeviceCleanup sessionCleanup, observerCleanup;
  final DeviceFailure? failure, cleanupFailure, observerFailure;
  final DeviceInformation? info;
  final DateTime? resultObservedAt;

  /// The correlated bridge observation can move from unknown to final while
  /// the Session close and its observer continue to settle.
  final BleBridgeReleaseFact? bleRelease;

  /// Recorded after this attempt's matching worker lease has been released.
  final bool gateReleased;
  final int? submissions;
  bool get released =>
      settled && _released(sessionCleanup) && _released(observerCleanup);
  static bool _released(DeviceCleanup value) =>
      value == DeviceCleanup.notRequired || value == DeviceCleanup.succeeded;
}

typedef DeviceCheckKey = ({int generation, int id});

final class DeviceCheckHandle {
  const DeviceCheckHandle(this.generation, this.id, this.accepted);
  final int generation;
  DeviceCheckKey get key => (generation: generation, id: id);
  final int id;

  /// Admission only; initialization/cleanup are observed through snapshots.
  final Future<void> accepted;
}

enum RetryEnd {
  success,
  canceled,
  revoked,
  exhausted,
  budget,
  failed,
  cleanup,
  access,
}

typedef CheckRetryResult = ({
  int child,
  DateTime? observedAt,
  DeviceFailure? failure,
  bool released,
  bool succeeded,
});

/// Display only. The Worker retains the live authorization and deadline.
final class CheckRetryStatus {
  CheckRetryStatus(
    this.id,
    this.child,
    List<CheckRetryResult> results,
    this.waiting,
    this.end,
  ) : results = List.unmodifiable(results);
  final int id, child;
  final List<CheckRetryResult> results;
  final Duration? waiting;
  final RetryEnd? end;
  bool get active => end == null;
}
