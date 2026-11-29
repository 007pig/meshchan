import 'dart:async';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show ConnectionTarget;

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
  DiagnosticHandle? handle;
  bool starting = false;
  RuntimeFault? actionFailure;
  // Explicit local input context, separate from safe result snapshots.
  ConnectionTarget? frozenTarget;
  EffectiveParameterRequest? frozenRequest;
  ({int id, ConnectionTarget? target})? _previousResultTarget;
  int? cancelRequested;
  OperationSnapshot? get attempt {
    final observed = runtime.snapshot.operation;
    // A pending Start has its own local inputs. Do not label the previous
    // attempt's outcomes with those inputs while its admission is unknown.
    return starting && observed?.attemptId != handle?.id ? null : observed;
  }

  ConnectionTarget? get attemptTarget {
    final id = runtime.snapshot.operation?.attemptId;
    if (id == null) return null;
    if (id == handle?.id) return frozenTarget;
    return id == _previousResultTarget?.id
        ? _previousResultTarget?.target
        : null;
  }

  bool get locked =>
      starting ||
      (attempt != null &&
          !attempt!.done &&
          runtime.snapshot.phase != RuntimePhase.fault);
  bool get _canAdmit =>
      !locked && device.canAccess && !runtime.snapshot.stopReceived;
  bool get canStart => _canAdmit && device.selectedTarget != null;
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
    if (!_canAdmit || !device.allowAction() || deferChangeForComposition()) {
      return;
    }
    final target = device.selectedTarget;
    if (target == null) {
      if (device.mode == DeviceConnectionMode.usb && device.usbReady) {
        actionFailure = const RuntimeFault(
          host: CoordinationFault.invalidState,
        );
        notify();
      }
      return;
    }
    final observedId = runtime.snapshot.operation?.attemptId;
    if (observedId != null && observedId == handle?.id) {
      _previousResultTarget = (id: observedId, target: frozenTarget);
    }
    try {
      final request = form.request(
        profileId: profileId,
        content: form.operation == DiagnosticOperation.ping ? bytes : null,
      );
      starting = true;
      actionFailure = null;
      cancelRequested = null;
      final current = handle = runtime.startRecordedDiagnostic(target, request);
      frozenTarget = target;
      frozenRequest = request;
      notify();
      await current.accepted;
    } catch (e) {
      // A lost ACK does not prove rejection. Keep the latest Start identity and
      // captured input; any retained older result keeps its own target.
      actionFailure = e is FormatException
          ? const RuntimeFault(core: CoreErrorCode.invalidInput)
          : RuntimeFault.from(e);
    } finally {
      starting = false;
      notify();
    }
  }

  Future<void> cancelDiagnostic() async {
    final current = handle;
    if (current == null ||
        deferChangeForComposition() ||
        cancelRequested == current.id) {
      return;
    }
    cancelRequested = current.id;
    notify();
    try {
      await runtime.cancelRecordedDiagnostic(current);
    } catch (e) {
      if (handle != current || cancelRequested != current.id) return;
      actionFailure = RuntimeFault.from(e);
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
