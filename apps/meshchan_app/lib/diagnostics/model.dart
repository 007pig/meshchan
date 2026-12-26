import 'dart:async';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show CompanionTransportKind, ConnectionTarget;

import '../device/model.dart';
import '../profiles/preview.dart';
import '../runtime/controller.dart';
import '../runtime/protocol.dart';

/// Session-owned invocation inputs. Preview is never the execution authority.
final class DiagnosticsModel extends ParameterPreview {
  DiagnosticsModel(AppRuntime runtime, this.device)
    : super(runtime, operation: DiagnosticOperation.ping) {
    _states = runtime.changes.listen((_) => notify());
    device.addListener(notify);
  }
  final DeviceModel device;
  late final StreamSubscription<RuntimeSnapshot> _states;
  DiagnosticHandle? _handle;
  DiagnosticHandle? get handle =>
      _handle?.generation == runtime.snapshot.generation ? _handle : null;
  bool starting = false;
  RuntimeFault? actionFailure, cancelFailure;
  // Explicit local input context, separate from safe result snapshots.
  ConnectionTarget? frozenTarget;
  EffectiveParameterRequest? frozenRequest;
  Record? _selection;
  ({int generation, int id, ConnectionTarget? target, Record? selection})?
  _previousResultTarget;
  ({int generation, OperationSnapshot result})? _lastRun;
  int _revision = 0;
  ({
    DateTime at,
    DiagnosticOperation operation,
    CompanionTransportKind transport,
  })?
  failedRequest;
  int? cancelRequested;

  OperationSnapshot? get matchingAttempt {
    final id = handle?.id;
    final observed = runtime.snapshot.operation;
    return id != null && id == observed?.attemptId ? observed : null;
  }

  OperationSnapshot? get attempt {
    return starting ? matchingAttempt : runtime.snapshot.operation;
  }

  // Keep the previous record reachable if resolution or registration fails
  // before the new request obtains a run ID.
  OperationSnapshot? get previousRun {
    final last = _lastRun;
    if (last == null ||
        last.generation != runtime.snapshot.generation ||
        attempt?.done != true ||
        attempt?.runId != null) {
      return null;
    }
    return last.result;
  }

  bool get selectionChanged {
    final captured = matchingAttempt != null
        ? _selection
        : _previousResultTarget?.selection;
    return attemptTarget != null && captured != device.selectionIdentity;
  }

  ConnectionTarget? get attemptTarget {
    final id = runtime.snapshot.operation?.attemptId;
    if (id == null) return null;
    if (id == handle?.id) return frozenTarget;
    final previous = _previousResultTarget;
    return previous?.generation == runtime.snapshot.generation &&
            previous?.id == id
        ? previous?.target
        : null;
  }

  bool get locked =>
      starting ||
      (attempt != null &&
          !attempt!.done &&
          runtime.snapshot.phase != RuntimePhase.fault);
  bool get _canAdmit =>
      !locked &&
      device.canAccess &&
      device.allowAction() &&
      device.restrictions.isEmpty;
  bool get canStart => _canAdmit && !composing && device.selectedTarget != null;

  // Comparing values alone misses edits back to the same spelling.
  Record get startIdentity => (
    runtime.snapshot.generation,
    runtime.snapshot.sequence,
    device.selectionIdentity,
    _revision,
    form.operation,
    mode,
    profileId,
  );

  @override
  void invalidate() {
    _revision++;
    super.invalidate();
  }

  bool get canCancel {
    final current = handle;
    final observed = matchingAttempt;
    return current != null &&
        cancelRequested != current.id &&
        runtime.acceptsControlRequests &&
        (observed == null ? starting : !observed.done);
  }

  bool allowChange() => !locked && !deferChangeForComposition();

  void changeOperation(DiagnosticOperation operation) {
    if (!allowChange() ||
        ![
          DiagnosticOperation.ping,
          DiagnosticOperation.respond,
        ].contains(operation)) {
      return;
    }
    form.changeType(operation);
    fieldGeneration++;
    invalidate();
  }

  Future<void> startDiagnostic() async {
    if (!_canAdmit || deferChangeForComposition()) {
      return;
    }
    final target = device.selectedTarget;
    final source = device.selectedSource;
    if (target == null) {
      if (device.mode == DeviceConnectionMode.usb && device.usbReady) {
        actionFailure = const RuntimeFault(
          host: CoordinationFault.invalidState,
        );
        notify();
      }
      return;
    }
    final generation = runtime.snapshot.generation;
    _revision++;
    final operation = form.operation;
    failedRequest = null;
    try {
      final request = form.request(
        profileId: profileId,
        content: form.operation == DiagnosticOperation.ping ? bytes : null,
      );
      if (matchingAttempt case final previous?) {
        _previousResultTarget = (
          generation: generation,
          id: previous.attemptId!,
          target: frozenTarget,
          selection: _selection,
        );
        if (previous.runId != null) {
          _lastRun = (generation: generation, result: previous);
        }
      }
      starting = true;
      actionFailure = null;
      cancelFailure = null;
      cancelRequested = null;
      _selection = device.selectionIdentity;
      final current = _handle = runtime.startRecordedDiagnostic(
        target,
        request,
        source: source,
      );
      frozenTarget = target;
      frozenRequest = request;
      device.trackDiagnostic(
        current,
        operation == DiagnosticOperation.ping ? 'Ping' : 'Responder',
        target,
        cancelDiagnostic,
        () => starting,
        () => composing,
      );
      notify();
      await current.accepted;
    } catch (e) {
      if (runtime.snapshot.generation == generation) {
        failedRequest = (
          at: DateTime.now().toUtc(),
          operation: operation,
          transport: target.kind,
        );
        actionFailure = e is FormatException
            ? const RuntimeFault(core: CoreErrorCode.invalidInput)
            : RuntimeFault.from(e);
      }
    } finally {
      starting = false;
      device.diagnosticResolved(handle);
      notify();
    }
  }

  Future<void> cancelDiagnostic() async {
    final current = handle;
    if (current == null || !canCancel || deferChangeForComposition()) {
      return;
    }
    cancelRequested = current.id;
    notify();
    try {
      await runtime.cancelRecordedDiagnostic(current);
    } catch (e) {
      if (!identical(handle, current) || cancelRequested != current.id) return;
      cancelFailure = RuntimeFault.from(e);
      notify();
    }
  }

  @override
  void dispose() {
    device.removeListener(notify);
    unawaited(_states.cancel());
    super.dispose();
  }
}
