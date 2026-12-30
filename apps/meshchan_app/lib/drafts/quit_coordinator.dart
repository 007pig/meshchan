import 'dart:async';

import '../runtime/controller.dart';
import '../runtime/protocol.dart';
import 'editor.dart';
import '../profiles/editor.dart';
import '../profiles/preview.dart';
import '../device/model.dart';
import '../diagnostics/model.dart';
import '../history/model.dart';
import '../export/coordinator.dart';

/// Both native and Flutter exit requests share this application-owned decision.
/// Cancel is never cached. Shutdown retains the runtime's late-release semantics.
final class DraftQuitCoordinator {
  DraftQuitCoordinator(
    this.runtime, {
    this.afterShutdownIntent,
    this.afterRelease,
    ExportCoordinator? output,
  }) : editor = DraftEditor(runtime),
       preview = ParameterPreview(runtime),
       device = DeviceModel(runtime),
       history = HistoryModel(runtime),
       output = output ?? ExportCoordinator(runtime) {
    diagnostics = DiagnosticsModel(runtime, device);
    profiles = ProfilesEditor(
      runtime,
      invalidatePreview: () {
        preview.storageChanged();
        diagnostics.storageChanged();
      },
    );
  }
  final AppRuntime runtime;
  final DraftEditor editor;
  final ParameterPreview preview;
  final DeviceModel device;
  final HistoryModel history;
  final ExportCoordinator output;
  late final DiagnosticsModel diagnostics;
  late final ProfilesEditor profiles;
  bool auxiliaryActive = false;
  Future<bool> leaveCurrent(
    LeavePrompt show, {
    bool draftVisible = true,
  }) async {
    if (history.composing ||
        history.confirming ||
        device.composing ||
        diagnostics.composing ||
        preview.composing) {
      return false;
    }
    final connection = device.connectionEditor;
    if (connection.needsDepartureDecision ||
        connection.confirming ||
        connection.deciding) {
      return _leaveConnection(show);
    }
    if (auxiliaryActive) return profiles.leave(show);
    // A recovered conflict can belong to a hidden draft. Let the user
    // navigate back to inspect it before requesting a departure decision.
    if (!draftVisible) return true;
    return editor.leave(show);
  }

  // Manual Device fields remain editable while a connection write settles.
  Future<bool> _leaveConnection(LeavePrompt show) async =>
      await device.connectionEditor.leave(show) && !device.composing;

  void disposeEditors() {
    editor.dispose();
    profiles.dispose();
    preview.dispose();
    diagnostics.dispose();
    device.dispose();
    history.dispose();
    output.dispose();
  }

  final void Function()? afterShutdownIntent;
  final Future<void> Function(ShutdownOutcome, RuntimePhase)? afterRelease;
  LeavePrompt? prompt;
  Future<bool>? _attempt;
  bool _closing = false, _released = false;
  bool get closing => _closing;
  // A failed candidate still owns the shutdown barrier for these documents.
  AppRuntime? exitRuntime;
  AppRuntime get _owner => exitRuntime ?? runtime;
  RuntimePhase? _quitPhase;

  Future<bool> requestQuit() {
    if (_released) return Future.value(true);
    if (_attempt case final attempt?) return attempt;
    // Publish the shared attempt before _quit notifies listeners.
    final completion = Completer<bool>();
    final attempt = _attempt = completion.future;
    completion.complete(_quit().whenComplete(() => _attempt = null));
    return attempt;
  }

  Future<DraftDecision?> _beginDecision(bool auxiliary) async {
    final state = runtime.snapshot;
    if (state.phase != RuntimePhase.ready &&
        !(state.scanQuarantined && !state.stopReceived)) {
      return null;
    }
    return auxiliary
        ? runtime.beginDraftDecision(
            profiles.session,
            target: profiles.target,
            targetId: profiles.target == EditorTarget.profile
                ? profiles.baseline?.id.value
                : null,
          )
        : runtime.beginDraftDecision(
            editor.documentGeneration,
            targetId: editor.baseline?.id,
          );
  }

  Future<bool> _quit() async {
    if (_closing) {
      final result = await _owner.shutdown();
      return _verifyExit(result);
    }
    final quitPhase = _owner.snapshot.phase;
    final connection = device.connectionEditor;
    if (connection.confirming ||
        connection.deciding ||
        history.confirming ||
        profiles.deciding ||
        profiles.deleting ||
        profiles.confirming ||
        profiles.restoring ||
        editor.deciding ||
        editor.deleting ||
        editor.confirming) {
      return false;
    }
    if (history.composing ||
        device.composing ||
        diagnostics.composing ||
        profiles.deferDepartureForComposition() ||
        preview.composing) {
      return false;
    }
    if (editor.deferDepartureForComposition()) return false;
    // Saving a connection may need ordinary admission before BeginDraftDecision.
    // Abandon further retries before the first prompt, even if Quit is canceled.
    final controller = runtime is RuntimeController
        ? runtime as RuntimeController
        : null;
    controller?.setDeviceQuitPending(true);
    // Composition/preflight veto has no export cancellation side effects.
    output.paused = true;
    device.beginQuit();
    history.setBlocked(true);
    output.cancel();
    editor.setQuitting(true);
    profiles.setQuitting(true);

    DraftDecision? decision;
    var allowed = false;
    try {
      // Connection writes use ordinary admission. Resolve this editor before
      // the draft decision pauses it, keeping the shared Quit attempt active.
      if (connection.needsDepartureDecision) {
        final show = prompt;
        // A native sheet must release the window before this first prompt.
        if (!output.settled && output.job?.writerAdmitted != true) {
          await output.drain();
        }
        if (show == null || !await _leaveConnection(show)) return false;
      }
      final active = auxiliaryActive;
      decision = await _beginDecision(active);
      // Close a pre-writer panel before any dirty-document modal. Accepted
      // summary/pre-IO remains owned until it actually settles.
      if (!output.settled && output.job?.writerAdmitted != true) {
        await output.drain();
      }
      // Recovery can leave another document awaiting review offscreen.
      // Keep admission paused for unknown results, which cannot be saved.
      for (final auxiliary in [active, !active]) {
        if (!(auxiliary ? profiles.needsDecision : editor.needsDecision)) {
          continue;
        }
        final show = prompt;
        if (show == null) return false;
        final unknown = auxiliary ? profiles.unknown : editor.unknown;
        if (!unknown && auxiliary != active && decision != null) {
          // A Save permit belongs to exactly one document.
          await runtime.endDraftDecision(decision);
          decision = null;
          decision = await _beginDecision(auxiliary);
        }
        final permit = unknown ? null : decision;
        final resolved = auxiliary
            ? await profiles.leave(show, decision: permit)
            : await editor.leave(show, decision: permit);
        if (!resolved) return false;
      }
      if (device.composing) return false;
      _closing = true;
      _quitPhase = quitPhase;
      output.stop();
      final closing = _owner.shutdown(); // Save irreversible intent first.
      afterShutdownIntent?.call();
      allowed = await _verifyExit(await closing);
      return allowed;
    } catch (_) {
      return false;
    } finally {
      if (!_closing && decision != null) {
        try {
          await runtime.endDraftDecision(decision);
        } catch (_) {
          // A terminal fault keeps admission frozen. Never reopen the owner.
        }
      }
      editor.setQuitting(_closing);
      profiles.setQuitting(_closing);
      if (!_closing) controller?.setDeviceQuitPending(false);
      connection.quitting = _closing;
      if (!_closing) output.paused = false;
      history.setBlocked(_closing);
      if (!_closing &&
          !allowed &&
          runtime.snapshot.phase == RuntimePhase.ready &&
          !runtime.snapshot.admissionPaused) {
        unawaited(editor.refresh());
      }
    }
  }

  Future<bool> _verifyExit(ShutdownOutcome result) async {
    try {
      await output.drain();
      if (!result.canExit || !output.settled) return false;
      await afterRelease?.call(result, _quitPhase!);
      _released = true;
      return true;
    } catch (_) {
      return false;
    }
  }
}
