import 'dart:isolate';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, CompanionTransportDisconnected;

import 'ble_backend.dart' show BleWriteSubmission;

/// The root retains the receiving endpoints. There are no platform objects
/// in this bootstrap value.
final class BleBridgeEndpoint {
  const BleBridgeEndpoint({
    required this.runtime,
    required this.ordered,
    required this.control,
  });

  final int runtime;
  final SendPort ordered;
  final SendPort control;
}

enum BleBridgeStartKind { check, diagnostic }

enum BleBridgeFailure {
  stale,
  unavailable,
  bridgeRetired,
  protocol,
  disconnected,
  capacity,
  receiveOverflow,
  io,
  closed,
  expired,
  evidenceExpired,
  incompatibleGatt,
  subscriptionLost,
  authentication,
  peerAuthorization,
  authorization,
}

enum BleBridgeStage { connect, discover, subscribe, write, receive }

final class BleBridgeDisconnected extends CompanionTransportDisconnected {
  const BleBridgeDisconnected(this.stage, {this.authenticationFailed = false});

  final BleBridgeStage? stage;
  final bool authenticationFailed;
}

final class BleBridgeTransportException implements Exception {
  const BleBridgeTransportException(this.failure, [this.stage]);

  final BleBridgeFailure failure;
  final BleBridgeStage? stage;

  @override
  String toString() => 'Bluetooth bridge: ${failure.name}';
}

enum BleBridgeTimeout { initialization, request }

enum BleBridgeReleaseFact { released, failed, unknown }

final class BleBridgeScope {
  const BleBridgeScope({
    required this.runtime,
    required this.lease,
    required this.start,
    required this.kind,
    required this.preflight,
  });

  final int runtime;
  final int lease;
  final int start;
  final BleBridgeStartKind kind;
  final int preflight;

  @override
  bool operator ==(Object other) =>
      other is BleBridgeScope &&
      other.runtime == runtime &&
      other.lease == lease &&
      other.start == start &&
      other.kind == kind &&
      other.preflight == preflight;

  @override
  int get hashCode => Object.hash(runtime, lease, start, kind, preflight);
}

final class BleBridgeGrant {
  const BleBridgeGrant({
    required this.scope,
    required this.target,
    required this.path,
    required this.cutoff,
  });

  final BleBridgeScope scope;
  final BleTarget target;

  /// Zero represents an ambiguous path. Positive values are opaque, local
  /// to this runtime, and disclose no native peripheral identifiers.
  final int path;
  final Duration cutoff;
}

final class BleBridgeAttach {
  const BleBridgeAttach({required this.runtime, required this.controlReplies});

  final int runtime;
  final SendPort controlReplies;
}

final class BleBridgePreflight {
  const BleBridgePreflight({
    required this.scope,
    required this.target,
    required this.cutoff,
    required this.reply,
  });

  final BleBridgeScope scope;
  final BleTarget target;
  final Duration cutoff;
  final SendPort reply;
}

final class BleBridgePreflightResult {
  const BleBridgePreflightResult({
    required this.scope,
    this.grant,
    this.failure,
  });

  final BleBridgeScope scope;
  final BleBridgeGrant? grant;
  final BleBridgeFailure? failure;
}

final class BleBridgeCommit {
  const BleBridgeCommit({required this.scope, required this.acceptedAt});

  final BleBridgeScope scope;

  /// Time the worker accepted Commit, from the shared monotonic clock.
  final Duration acceptedAt;
}

final class BleBridgeRetirePreflight {
  const BleBridgeRetirePreflight({required this.scope});

  final BleBridgeScope scope;
}

sealed class BleBridgeOperation {
  const BleBridgeOperation({
    required this.runtime,
    required this.attempt,
    required this.sequence,
    required this.nativeGeneration,
  });

  final int runtime;
  final int attempt;
  final int sequence;
  final int? nativeGeneration;
}

final class BleBridgeOpen extends BleBridgeOperation {
  BleBridgeOpen({
    required this.grant,
    required super.attempt,
    required this.request,
    required super.sequence,
    required this.cutoff,
    required this.evidenceCutoff,
    required this.replies,
  }) : super(runtime: grant.scope.runtime, nativeGeneration: null);

  final BleBridgeGrant grant;
  final int request;
  final Duration cutoff;
  final Duration evidenceCutoff;
  final SendPort replies;
}

final class BleBridgeWrite extends BleBridgeOperation {
  BleBridgeWrite({
    required super.runtime,
    required super.attempt,
    required super.nativeGeneration,
    required super.sequence,
    required this.write,
    required this.cutoff,
    required this.timeout,
    required Uint8List bytes,
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView();

  final int write;
  final Duration cutoff;
  final BleBridgeTimeout timeout;
  final Uint8List bytes;
}

final class BleBridgeFrameConsumed extends BleBridgeOperation {
  const BleBridgeFrameConsumed({
    required super.runtime,
    required super.attempt,
    required super.nativeGeneration,
    required super.sequence,
    required this.frame,
  });

  final int frame;
}

final class BleBridgeWriteSettled extends BleBridgeOperation {
  const BleBridgeWriteSettled({
    required super.runtime,
    required super.attempt,
    required super.nativeGeneration,
    required super.sequence,
    required this.write,
  });

  final int write;
}

sealed class BleBridgeData {
  const BleBridgeData({
    required this.runtime,
    required this.attempt,
    required this.sequence,
    required this.nativeGeneration,
  });

  final int runtime;
  final int attempt;
  final int sequence;
  final int? nativeGeneration;
}

final class BleBridgeReady extends BleBridgeData {
  const BleBridgeReady({
    required super.runtime,
    required super.attempt,
    required super.sequence,
    required super.nativeGeneration,
    required this.request,
    required this.sendLimit,
  });

  final int request;
  final int sendLimit;
}

final class BleBridgeOpenFailed extends BleBridgeData {
  const BleBridgeOpenFailed({
    required super.runtime,
    required super.attempt,
    required super.sequence,
    required super.nativeGeneration,
    required this.request,
    required this.failure,
    this.stage,
    this.authenticationFailed = false,
  });

  final int request;
  final BleBridgeFailure failure;
  final BleBridgeStage? stage;
  final bool authenticationFailed;
}

final class BleBridgeFrame extends BleBridgeData {
  BleBridgeFrame({
    required super.runtime,
    required super.attempt,
    required super.sequence,
    required super.nativeGeneration,
    required this.frame,
    required Uint8List bytes,
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView();

  final int frame;
  final Uint8List bytes;
}

final class BleBridgeWriteResult extends BleBridgeData {
  const BleBridgeWriteResult({
    required super.runtime,
    required super.attempt,
    required super.sequence,
    required super.nativeGeneration,
    required this.write,
    this.failure,
    this.stage,
    this.timeout,
  });

  final int write;
  final BleBridgeFailure? failure;
  final BleBridgeStage? stage;
  final BleBridgeTimeout? timeout;
}

final class BleBridgeTerminal extends BleBridgeData {
  const BleBridgeTerminal({
    required super.runtime,
    required super.attempt,
    required super.sequence,
    required super.nativeGeneration,
    required this.failure,
    this.stage,
    this.authenticationFailed = false,
    this.shutdown,
  });

  final BleBridgeFailure failure;
  final BleBridgeStage? stage;
  final bool authenticationFailed;
  final int? shutdown;
}

final class BleBridgeClose {
  const BleBridgeClose({
    required this.runtime,
    required this.attempt,
    required this.request,
    required this.reply,
    this.write,
    this.shutdown,
  });

  final int runtime;
  final int attempt;
  final int request;
  final int? write;
  final int? shutdown;
  final SendPort reply;
}

final class BleBridgeRelease {
  const BleBridgeRelease({
    required this.runtime,
    required this.attempt,
    required this.request,
    required this.nativeGeneration,
    required this.release,
    required this.submission,
    this.write,
  });

  final int runtime;
  final int attempt;
  final int request;
  final int? nativeGeneration;
  final int? write;
  final BleBridgeReleaseFact release;
  final BleWriteSubmission submission;
}

final class BleBridgePeerRetired {
  const BleBridgePeerRetired({required this.runtime});

  final int runtime;
}
