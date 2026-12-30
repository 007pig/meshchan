import 'package:material_ui/material_ui.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, ConnectionTarget, TcpTarget, UsbSerialTarget;

import '../ble/ble_discovery.dart';
import '../diagnostics/outcomes.dart';
import '../runtime/protocol.dart';
import 'model.dart';

/// Both snapshots can survive later work. Use the request's own handle and
/// release evidence. OperationSnapshot.generation is a lease, not an epoch.
final class DeviceActivity {
  DeviceActivity(this.model);
  final DeviceModel model;
  RuntimeSnapshot get state => model.snapshot;
  DiagnosticActivity? get request => model.diagnosticActivity;
  OperationSnapshot? get diagnostic {
    final observed = state.operation;
    final owner = request;
    return owner == null || owner.handle.id == observed?.attemptId
        ? observed
        : null;
  }

  bool get diagnosticActive {
    final a = diagnostic;
    final owner = request;
    if (owner != null && a == null) {
      return owner.starting ||
          owner.failure == null ||
          owner.failure?.host == CoordinationFault.requestUnknown;
    }
    if (owner == null &&
        state.diagnosticCleanup == null &&
        (a?.done == true || model.starting || state.retry?.active == true)) {
      return false;
    }
    return a != null &&
        (!a.done || !a.resourcesReleased || state.diagnosticCleanup != null);
  }

  bool get checkActive {
    if (diagnosticActive || model.refreshing || scanActive || request != null) {
      return false;
    }
    final check = model.checkAttempt;
    if (model.handle?.generation == state.generation && check == null) {
      return model.starting ||
          model.checkRequestFailure == null ||
          model.checkRequestFailure?.host == CoordinationFault.requestUnknown;
    }
    return check != null &&
        (!check.gateReleased &&
                (check.lease != null || state.gate != DeviceGateState.free) ||
            !check.released ||
            state.checkCleanup != null ||
            state.retry?.id == check.id && state.retry!.active);
  }

  bool get scanActive => switch (model.bleSnapshot?.phase) {
    BleDiscoveryPhase.preparing ||
    BleDiscoveryPhase.waitingForAdapter ||
    BleDiscoveryPhase.scanning ||
    BleDiscoveryPhase.stopping ||
    BleDiscoveryPhase.releaseUnconfirmed => true,
    _ => false,
  };
}

String _kind(ConnectionTarget? target) => switch (target) {
  TcpTarget() => 'TCP',
  BleTarget() => 'BLE',
  UsbSerialTarget() => 'USB',
  null => 'Unknown connection',
};

/// One passive view of the current task. Endpoint labels remain on Device.
class OperationStatus extends StatelessWidget {
  const OperationStatus({
    super.key,
    required this.activity,
    required this.onDevice,
  });
  final DeviceActivity activity;
  final bool onDevice;

  @override
  Widget build(BuildContext context) {
    final model = activity.model;
    final state = activity.state;
    final check = model.checkAttempt;
    final owner = activity.request;
    final a = activity.diagnostic;
    final fault = state.phase == RuntimePhase.fault;
    final workerExited = state.workerExited;
    final retry = state.retry;
    final showDiagnostic = activity.diagnosticActive;
    final showCheck = activity.checkActive;
    final showScan = activity.scanActive && !showDiagnostic && !showCheck;
    final selected = model.selectedTarget;
    final header = [
      'Runtime ${state.generation}',
      if (showDiagnostic) ...[
        '${owner?.action ?? "Diagnostic"} ${owner?.handle.id ?? a?.attemptId ?? "unknown"}',
        if (owner != null) ...[
          _kind(owner.target),
          owner.source == null ? 'Manual' : 'Saved',
          if (owner.selection != model.selectionIdentity) 'Previous selection',
        ],
        if (a != null) 'Lease ${a.generation}',
      ] else if (showCheck) ...[
        'Check ${check?.id ?? model.handle?.id}',
        _kind(check?.target ?? model.requestedTarget),
        if (model.requestedTarget != null) ...[
          model.requestedSource == null ? 'Manual' : 'Saved',
          if (model.requestSelectionChanged) 'Previous selection',
        ],
        if (check?.lease case final lease?) 'Lease $lease',
      ] else if (model.refreshing)
        'USB Refresh ${model.listGeneration}'
      else if (showScan)
        'BLE Scan request ${model.scanRequestId ?? "unknown"}',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (fault) const Text('The app encountered a runtime fault.'),
        if (header.length > 1) ...[
          Text(
            header.join(' · '),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (onDevice &&
              (showDiagnostic && owner != null ||
                  showCheck && model.requestedTarget != null))
            Text(model.switchOperation)
          else if (!onDevice && (showDiagnostic || showCheck))
            const Text('Review the captured target on Device.'),
        ] else if (!fault &&
            state.gate != DeviceGateState.free &&
            model.restrictionMessage == null)
          Text(
            state.gate == DeviceGateState.occupied
                ? 'Device busy. Wait for release before starting another operation.'
                : 'Device resource release is unconfirmed.',
          )
        else if (onDevice &&
            !fault &&
            state.gate == DeviceGateState.free &&
            state.checkCleanup == null &&
            !state.restrictions.contains(DeviceRestriction.quarantined) &&
            !state.restrictions.contains(DeviceRestriction.busy) &&
            state.diagnosticCleanup == null &&
            !state.scanQuarantined &&
            model.switchDestination == null &&
            model.mode != DeviceConnectionMode.ble &&
            state.deviceCheck?.target is! BleTarget)
          const Text('Not connected'),
        if (model.requestedOptions case final options?
            when showCheck && (check == null || !onDevice))
          Text(
            'Request ${options.requestSeconds} s · Initialization ${options.initializationSeconds} s · Startup ${options.startupMilliseconds} ms',
          ),
        if (showCheck)
          CheckProgress(model: model, onDevice: onDevice, active: true),
        if (!onDevice && showCheck && check != null && retry == null)
          Text(
            check.resultObservedAt == null
                ? workerExited
                      ? 'Check result unknown.'
                      : 'Check in progress · ${check.state.name}'
                : wiredCleanup(check, state),
          ),
        if (showDiagnostic) ...[
          if (a == null)
            Text(
              workerExited || owner?.failure != null
                  ? 'Start acknowledgment unknown. Review History before another request.'
                  : owner?.starting == true
                  ? 'Start request submitted. Waiting for admission.'
                  : 'Start acknowledged. Waiting for its operation.',
            )
          else if (!a.done && workerExited)
            const Text('Worker exited before settlement.')
          else if (!a.done && a.summary == null)
            Text(
              a.preparation == DiagnosticPreparation.resolving
                  ? 'Resolving captured parameters.'
                  : switch (a.registration?.state) {
                      RecordingSaveState.committed =>
                        'Record created. Waiting for the task result.',
                      RecordingSaveState.failed =>
                        'Registration failed. Waiting for cleanup.',
                      RecordingSaveState.notAttempted =>
                        'Registration was not attempted.',
                      null => 'Waiting for registration confirmation.',
                    },
            ),
          if (onDevice &&
              a != null &&
              (a.summary != null || a.done || workerExited)) ...[
            if (a.summary case final summary?) Text(diagnosticResult(summary)),
            Text(
              diagnosticSettlement(
                a,
                state.diagnosticCleanup,
                workerExited: workerExited,
              ),
            ),
          ],
          if (owner?.cancelFailure case final failure?)
            Text('Cancel acknowledgment failed (${failure.code}).')
          else if (owner?.cancelRequested == true || a?.cancelRequested == true)
            const Text(
              'Cancel requested. A submitted send cannot be recalled.',
            ),
        ],
        if (model.tcpReviewRequired &&
            model.mode == DeviceConnectionMode.tcp &&
            model.connections?.candidate == null &&
            selected == null)
          const Text('Review the TCP address on Device before use.'),
        if (model.restrictionMessage case final message?)
          Semantics(liveRegion: true, child: Text(message)),
      ],
    );
  }
}

bool _wiredCleanupConfirmed(
  DeviceCheckSnapshot attempt,
  RuntimeSnapshot snapshot,
) => attempt.gateReleased && attempt.released && snapshot.checkCleanup == null;

String wiredCleanup(DeviceCheckSnapshot attempt, RuntimeSnapshot snapshot) {
  if (snapshot.checkCleanup == DeviceRestriction.quarantined ||
      attempt.sessionCleanup == DeviceCleanup.failed ||
      attempt.observerCleanup == DeviceCleanup.failed ||
      !attempt.gateReleased && snapshot.phase == RuntimePhase.fault) {
    return 'Local cleanup is unconfirmed.';
  }
  if (_wiredCleanupConfirmed(attempt, snapshot)) {
    return 'Local cleanup finished.';
  }
  return attempt.resultObservedAt == null
      ? 'Local cleanup has not finished.'
      : 'Check finished. Waiting for cleanup.';
}

/// A refused request can be newer than the last Check that actually ran.
class CheckProgress extends StatelessWidget {
  const CheckProgress({
    super.key,
    required this.model,
    required this.onDevice,
    required this.active,
  });
  final DeviceModel model;
  final bool onDevice, active;

  @override
  Widget build(BuildContext context) {
    final check = model.checkAttempt;
    final retry = model.snapshot.retry;
    final showRequest =
        active ||
        model.checkRequestFailure != null ||
        model.cancelRequested != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!active && check == null && showRequest)
          Text(
            model.handle == null
                ? 'Previous Check request'
                : 'Previous Check request #${model.handle!.id}',
          ),
        if (showRequest) _CheckRequest(model: model, onDevice: onDevice),
        if (check != null &&
            retry != null &&
            retry.id == check.id &&
            (active || !retry.active))
          _RetryStatus(model: model, retry: retry, attempt: check),
      ],
    );
  }
}

class _RetryStatus extends StatelessWidget {
  const _RetryStatus({
    required this.model,
    required this.retry,
    required this.attempt,
  });
  final DeviceModel model;
  final CheckRetryStatus retry;
  final DeviceCheckSnapshot attempt;

  String get status {
    final label = 'Attempt ${retry.child} of 3';
    if (retry.active && model.snapshot.phase == RuntimePhase.fault) {
      return '$label. Retry status unknown. Device access is blocked.';
    }
    if (retry.active &&
        (model.connectionEditor.quitting ||
            model.requestSelectionChanged && model.handle?.id == retry.id)) {
      return '$label. Retry permission withdrawn.';
    }
    if (retry.active && model.cancelRequested == retry.id) {
      return '$label. Canceling the check…';
    }
    if (retry.waiting case final delay? when retry.active) {
      final wait = delay.inSeconds == 1
          ? '1 second'
          : '${delay.inSeconds} seconds';
      return '$label failed during host lookup. Retry delay: $wait. Waiting for permission to retry.';
    }
    return switch (retry.end) {
      RetryEnd.success => '$label succeeded.',
      RetryEnd.canceled => '$label. Check canceled.',
      RetryEnd.revoked => '$label. Retry permission withdrawn.',
      RetryEnd.exhausted => '$label failed. No retries left.',
      RetryEnd.budget => '$label. Not enough initialization time remaining.',
      RetryEnd.failed =>
        '$label failed. This failure cannot be retried automatically.',
      RetryEnd.cleanup when _wiredCleanupConfirmed(attempt, model.snapshot) =>
        '$label. Cleanup confirmed later. No retry.',
      RetryEnd.cleanup => '$label. Cleanup unconfirmed. No retry.',
      RetryEnd.access =>
        '$label. Device access could not be verified. No retry.',
      null when attempt.resultObservedAt == null => '$label in progress…',
      null when !attempt.gateReleased => '$label. Waiting for cleanup…',
      null => '$label. Checking retry eligibility…',
    };
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(liveRegion: true, child: Text(status)),
      for (final previous in retry.results)
        if (previous.child < retry.child)
          Text(
            'Attempt ${previous.child} of 3 failed during host lookup'
            '${previous.observedAt == null ? '' : ' at ${localObservation(previous.observedAt!)}'}. '
            '${previous.released ? 'Local cleanup finished.' : 'Cleanup unconfirmed.'}',
          ),
    ],
  );
}

class _CheckRequest extends StatelessWidget {
  const _CheckRequest({required this.model, required this.onDevice});
  final bool onDevice;
  final DeviceModel model;

  @override
  Widget build(BuildContext context) {
    final attempt = model.checkAttempt;
    final targetLabel = model.checkBleLabel;
    final failure = model.checkRequestFailure;
    final canceled = model.cancelRequested != null;
    final showRequestStatus =
        attempt == null || (attempt.target is! BleTarget && failure != null);
    final admission = model.snapshot.workerExited
        ? 'Check result unknown.'
        : model.starting
        ? 'Check requested. Waiting for admission…'
        : 'Check accepted. Waiting for device status…';
    final time = failure == null
        ? model.checkRequestedAt
        : model.checkRequestResolvedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (onDevice && attempt == null && targetLabel != null)
          Text('Check target: $targetLabel'),
        if (showRequestStatus && (failure != null || model.handle != null))
          Semantics(
            liveRegion: true,
            child: Text(
              failure == null
                  ? admission
                  : _checkAdmissionFailure(
                      failure,
                      workerExited: model.snapshot.workerExited,
                    ),
            ),
          ),
        if (showRequestStatus && time != null)
          Text(
            '${failure == null ? 'Requested' : 'Request status observed'}: ${localObservation(time)}',
          ),
        if (attempt == null &&
            (failure?.host == CoordinationFault.requestUnknown ||
                failure?.host == CoordinationFault.bleAdmissionInterrupted) &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Device resource release is unconfirmed.'),
        if (attempt == null &&
            (failure?.host == CoordinationFault.bleAdmissionTimeout ||
                failure?.host == CoordinationFault.startCanceled) &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Waiting for Check preparation to release its resources.'),
        if (attempt?.cancellation == DeviceCheckCancellation.requested &&
            attempt?.id == model.cancelRequested)
          const Text('The Check received the cancellation request.')
        else if (model.cancelFailure != null)
          const Text('Meshchan could not confirm that Cancel was received.')
        else if (canceled)
          Text(
            attempt?.settled == true ||
                    failure != null ||
                    model.snapshot.phase == RuntimePhase.fault
                ? 'Cancel was requested.'
                : 'Cancel requested. Waiting for the Check to respond…',
          ),
      ],
    );
  }
}

String _checkAdmissionFailure(
  RuntimeFault failure, {
  required bool workerExited,
}) => switch (failure.host) {
  CoordinationFault.bleSelectionUnavailable => 'Check could not start because the Bluetooth selection expired. Select a device again, or scan for it.',
  CoordinationFault.commandPathUnverified => 'Check could not start because Meshchan could not verify the Companion command path.',
  CoordinationFault.bleAdmissionTimeout => 'Check could not start because preparation timed out. Try again when Check device is available.',
  CoordinationFault.bleAdmissionInterrupted =>
    'Check could not start because Bluetooth preparation was interrupted.',
  CoordinationFault.checkDispatchTimeout => 'Check could not start because the request timed out before it could be sent.',
  CoordinationFault.startCanceled => 'Check was canceled before it started.',
  CoordinationFault.requestUnknown =>
    workerExited ? 'The Check start acknowledgment is unknown.' : 'The Check start acknowledgment is unknown. Meshchan will show device status as it becomes available.',
  CoordinationFault.deviceBusy =>
    'Check did not start. Device resources are unavailable.',
  _ => 'Check could not start (${failure.code}).',
};

String localObservation(DateTime time) {
  final local = time.toLocal();
  final date = local.toIso8601String().replaceFirst('T', ' ');
  return '$date ${local.timeZoneName} (local time)';
}
