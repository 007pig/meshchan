import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:meshchan_core/meshchan_core.dart' show StorageState;

import '../drafts/editor.dart';
import '../drafts/quit_coordinator.dart';
import '../profiles/editor.dart';
import 'controller.dart';
import 'protocol.dart';

/// The displayed documents can outlive their owner. During a failed reopen,
/// Quit still decides those documents but must close the newest controller.
final class RuntimeRecovery extends ChangeNotifier {
  RuntimeRecovery(
    this.owner,
    this.documents, {
    required this.create,
    required this.permitted,
  }) {
    _watch(owner);
  }

  RuntimeController owner;
  DraftQuitCoordinator documents;
  final RuntimeController Function(RuntimeController source) create;
  final bool Function() permitted;
  StreamSubscription<RuntimeSnapshot>? _listener;
  Future<bool>? _attempt, _quit;
  int? _source, _retiring;
  bool _closed = false, _exited = false, _started = false;

  /// Widget replacement never schedules another start or candidate restore.
  Future<void> startInitial() async {
    if (_started || quitting || busy) return;
    _started = true;
    final initial = owner;
    await initial.start();
    if (initial != owner ||
        quitting ||
        busy ||
        !initial.ordinaryAdmissionOpen) {
      return;
    }
    if (initial.connections.discoveryGeneration == 0) {
      unawaited(initial.connections.restore().onError<RuntimeFault>((_, _) {}));
    }
    await documents.editor.refresh();
  }

  int page = 0, auxiliaryPage = 0;
  String? failure;
  String stage = '';
  final pointerReviews = <(int, int), String>{};
  bool get busy => _attempt != null;
  bool get quitting => _quit != null || _closed;
  bool get composing =>
      documents.editor.composing ||
      documents.profiles.composing ||
      documents.device.composing ||
      documents.preview.composing ||
      documents.diagnostics.composing ||
      documents.history.composing;

  bool _eligible(RuntimeController source) {
    final facts = source.retirement;
    return identical(source, owner) &&
        facts.generation == source.generation &&
        facts.fault != null &&
        facts.canReplace &&
        permitted() &&
        !quitting;
  }

  bool get canRecover => !busy && _eligible(owner) && !composing;

  void _watch(RuntimeController runtime) {
    unawaited(_listener?.cancel());
    _listener = runtime.changes.listen((_) {
      if (!identical(owner, runtime) || _closed) return;
      // A failed candidate can finish closing after shutdown() timed out.
      // Its documents were never published, so retain the final report here.
      final retirement = runtime.retirement;
      if (retirement.canReplace && !identical(runtime, documents.runtime)) {
        documents.history.rememberWarning(
          runtime.generation,
          runtime.snapshot.maintenance,
        );
      }
      if (retirement.fault != null && _retiring != runtime.generation) {
        _retiring = runtime.generation;
        // Never reenter a synchronous snapshot broadcast.
        scheduleMicrotask(() => unawaited(runtime.shutdown()));
      }
      notifyListeners();
    });
  }

  Future<bool> requestQuit() {
    if (_exited) return Future.value(true);
    if (busy) return Future.value(false);
    if (_quit case final pending?) return pending;
    final result = Completer<bool>();
    _quit = result.future;
    // Install device and switch barriers before a listener can start work.
    final decision = documents.requestQuit();
    notifyListeners();
    result.complete(
      decision.then((allowed) => _exited = allowed).whenComplete(() {
        _closed = documents.closing;
        _quit = null;
        notifyListeners();
      }),
    );
    return result.future;
  }

  Future<bool> recover(int generation, {bool Function()? stillCurrent}) {
    if (_attempt case final pending?) {
      return _source == generation ? pending : Future.value(false);
    }
    if (generation != owner.generation || !canRecover) {
      return Future.value(false);
    }
    final result = Completer<bool>();
    _attempt = result.future;
    _source = generation;
    failure = null;
    result.complete(
      _replace(owner, stillCurrent ?? () => true).whenComplete(() {
        _attempt = null;
        _source = null;
        notifyListeners();
      }),
    );
    return result.future;
  }

  void _progress(String message) {
    stage = message;
    notifyListeners();
  }

  bool _ready(RuntimeController next) =>
      identical(owner, next) &&
      next.snapshot.generation == next.generation &&
      next.retirement.fault == null &&
      next.ordinaryAdmissionOpen &&
      next.snapshot.phase == RuntimePhase.ready &&
      next.snapshot.owner == OwnerFact.held &&
      next.snapshot.storage == StorageState.open;

  Future<bool> _replace(
    RuntimeController source,
    bool Function() current,
  ) async {
    final old = documents;
    DraftQuitCoordinator? candidate;
    var step = 'Finishing output';
    try {
      _progress(step);
      await old.output.drain();
      if (!old.output.settled ||
          !_eligible(source) ||
          !current() ||
          composing) {
        return false;
      }
      step = 'Starting the replacement Worker';
      _progress(step);
      final next = create(source);
      owner = next;
      old.exitRuntime = next;
      _watch(next);
      await next.start();
      if (!_ready(next)) {
        step = next.snapshot.phase == RuntimePhase.busy
            ? 'Directory in use'
            : 'Opening storage (${next.snapshot.error?.code ?? "unavailable"})';
        throw StateError(step);
      }
      step = 'Reading offline data';
      _progress(step);
      final fresh = candidate = DraftQuitCoordinator(
        next,
        afterShutdownIntent: old.afterShutdownIntent,
        afterRelease: old.afterRelease,
      )..auxiliaryActive = old.auxiliaryActive;
      await next.refresh();
      await fresh.editor.recoverFrom(old.editor);
      step = 'Checking presets and settings';
      _progress(step);
      await fresh.profiles.recoverFrom(old.profiles);
      step = 'Checking saved connections';
      _progress(step);
      await fresh.device.recoverFrom(old.device);
      step = 'Reading History and connection status';
      _progress(step);
      await fresh.history.recoverFrom(old.history);
      final pointer = await next.connections.lastUsed();
      await next.connections.restore();
      final previous = old.runtime as RuntimeController;
      final reviews = <(int, int), String>{};
      for (final write in previous.retirement.pendingWrites) {
        if (write.kind == WriteKind.lastUsed) {
          final observation = pointer.id == null
              ? 'no last-used reference was stored.'
              : pointer.id?.value == write.objectId
              ? 'the last-used reference matched the submitted choice.'
              : 'the last-used reference differed from the submitted choice.';
          reviews[(previous.generation, write.request)] =
              'At recovery for generation ${previous.generation}, request ${write.request}, $observation';
        }
      }
      step = 'Checking the current document';
      if (!_ready(next) ||
          !source.retirement.canReplace ||
          quitting ||
          !permitted() ||
          !current() ||
          composing ||
          !identical(old, documents)) {
        throw StateError(step);
      }
      fresh.editor.captureFrom(old.editor);
      fresh.profiles.captureFrom(old.profiles);
      fresh.device.captureFrom(old.device);
      fresh.history.captureFrom(old.history);
      fresh.preview.captureFrom(old.preview);
      fresh.diagnostics.captureFrom(old.diagnostics);
      fresh.output.inheritResult(old.output);
      pointerReviews.addAll(reviews);
      _started = true;
      documents = fresh;
      return true;
    } catch (_) {
      failure = '$step failed. Check release status before trying again.';
      if (!identical(owner, source)) {
        // Startup maintenance can finish before the first offline read.
        // Keep the observation with the documents that survived this attempt.
        old.history.rememberWarning(
          owner.generation,
          candidate?.history.maintenance ?? owner.snapshot.maintenance,
        );
        candidate?.disposeEditors();
        if (owner.retirement.fault == null) owner.reportHostFailure();
        await owner.shutdown();
      }
      return false;
    }
  }
}
