part of 'model.dart';

enum _Discovery { scan, refresh }

typedef _Destination = ({
  LocalId? id,
  int? revision,
  DeviceConnectionMode? manual,
  String label,
  String? summary,
});

/// Display-only facts captured by the same handle that owns Stop and switch.
typedef DiagnosticActivity = ({
  DiagnosticHandle handle,
  String action,
  ConnectionTarget target,
  SavedSource? source,
  Record selection,
  bool starting,
  RuntimeFault? failure,
  bool cancelRequested,
  RuntimeFault? cancelFailure,
});

/// One parent and one replaceable destination. Nothing here can start work.
final class _TargetSwitch {
  int version = 0;
  int? reading, retiredScan;
  Object? parent;
  DiagnosticActivity Function()? diagnostic;
  String operation = '';
  Future<void> Function()? stop;
  bool Function()? starting, composing;
  _Destination? next;
  String? notice;

  int? reviewGeneration;

  void clear({int? reviewGeneration}) {
    ++version;
    next = null;
    reading = null;
    notice = null;
    this.reviewGeneration = reviewGeneration;
  }
}

extension TargetSwitchActions on DeviceModel {
  void _trackDiscovery(_Discovery kind) {
    final scan = kind == _Discovery.scan;
    final key = scan ? _controller?.bleScanKey : null;
    _switch
      ..clear()
      ..parent = kind
      ..operation = scan ? 'BLE Scan' : 'USB Refresh'
      ..diagnostic = null
      ..starting = null
      ..composing = null
      ..stop = key == null
          ? null
          : () async => _controller?.stopBleScan(key: key);
  }

  void _trackOperation(
    Object parent,
    String action,
    ConnectionTarget target,
    Future<void> Function() stop,
  ) {
    final label = switch (target) {
      UsbSerialTarget(:final portPath) => 'USB · $portPath',
      TcpTarget(:final host, :final port) => 'TCP · $host · Port $port',
      BleTarget() => selectedBleLabel ?? 'BLE',
    };
    _switch
      ..clear()
      ..parent = parent
      ..operation = '$action · $label'
      ..stop = stop
      ..diagnostic = null
      ..starting = null
      ..composing = null;
  }

  void trackDiagnostic(
    DiagnosticHandle parent,
    String action,
    ConnectionTarget target,
    Future<void> Function() stop,
    bool Function() starting,
    bool Function() composing,
    DiagnosticActivity Function() activity,
  ) {
    _trackOperation(parent, action, target, stop);
    _switch.starting = starting;
    _switch.diagnostic = activity;
    _switch.composing = composing;
    _notify();
  }

  void diagnosticResolved(DiagnosticHandle? parent) {
    if (parent == _switch.parent) _notify();
  }

  DiagnosticActivity? get diagnosticActivity {
    final current = _switch.diagnostic?.call();
    return current?.handle.generation == snapshot.generation ? current : null;
  }

  // A preparing reservation may still display the previous frozen list.
  int? get scanRequestId => _controller?.bleScanKey?.id;

  String? get destinationSummary => _switch.next?.summary ?? switchDestination;
  bool get switchAfterRefresh => _switch.parent == _Discovery.refresh;
  int get switchVersion => _switch.version;
  String get switchOperation => _switch.operation;
  String? get switchDestination => _switch.next?.label;
  // Opening a row or choosing manual input advances the generation.
  // Browsing another page leaves the failed selection's warning in place.
  String? get switchNotice =>
      _switch.reviewGeneration != null &&
          _switch.reviewGeneration == connections?.discoveryGeneration
      ? _review
      : _switch.notice;

  bool get _liveParent => switch (_switch.parent) {
    DeviceCheckHandle h =>
      h.generation == snapshot.generation &&
          handle == h &&
          (starting ||
              snapshot.retry?.active == true && snapshot.retry?.id == h.id ||
              checkAttempt != null &&
                  (!checkAttempt!.released || !checkAttempt!.gateReleased)),
    DiagnosticHandle h =>
      h.generation == snapshot.generation &&
          (_switch.starting!() ||
              snapshot.operation?.attemptId == h.id &&
                  (!snapshot.operation!.done ||
                      !snapshot.operation!.resourcesReleased)),
    _Discovery.refresh => refreshing,
    _Discovery.scan => switch (bleSnapshot?.phase) {
      BleDiscoveryPhase.preparing ||
      BleDiscoveryPhase.waitingForAdapter ||
      BleDiscoveryPhase.scanning ||
      BleDiscoveryPhase.stopping => true,
      _ => false,
    },
    _ => false,
  };

  bool get _switchOpen =>
      !_disposed &&
      !connectionEditor.quitting &&
      !composing &&
      _switch.composing?.call() != true &&
      runtime.ordinaryAdmissionOpen;

  Record? get switchIdentity =>
      _switchOpen && (_switch.next != null || _liveParent)
      ? (snapshot.generation, _switch.parent, switchVersion)
      : null;

  // Preview must not move the management list cursor or call session.read.
  Future<ConnectionPage> switchPage({LocalId? after}) async {
    final controller = _controller;
    if (controller == null) return ConnectionPage([], null);
    return await controller.request(
      ListConnections(savedConnectionPageSize, after),
    ) as ConnectionPage;
  }

  void stopAndSwitch(
    Record identity, {
    SavedConnection? saved,
    String? savedLabel,
    String? position,
    DeviceConnectionMode? manual,
    int? revision,
  }) {
    if (identity != switchIdentity ||
        (saved == null) == (manual == null) ||
        saved != null && revision == null ||
        manual == DeviceConnectionMode.ble && !supportsBleDiscovery) {
      return;
    }
    final stop = _switch.stop;
    _switch
      ..clear()
      ..stop = null
      ..next = (
        id: saved?.id,
        revision: revision,
        manual: manual,
        summary: saved == null
            ? null
            : [saved.content.name, ?position].join(' · '),
        label: saved == null
            ? 'Manual ${manual!.name.toUpperCase()}'
            : savedLabel ?? saved.content.name,
      )
      ..notice = 'Waiting for cleanup before changing the target.';
    // Consume the scoped action before synchronous notifications can reenter.
    if (stop != null) unawaited(stop());
    _notify();
  }

  void cancelSwitch(int version) {
    if (version != switchVersion ||
        _switch.next == null ||
        (_disposed || connectionEditor.quitting || !allowAction())) {
      return;
    }
    _switch.clear();
    _notify();
  }

  bool get _released =>
      !refreshing &&
      !starting &&
      _switch.starting?.call() != true &&
      !_liveParent &&
      (_controller?.switchReleased ?? snapshot.gate == DeviceGateState.free) &&
      connections?.confirmationPending != true;

  void _updateSwitch() {
    final next = _switch.next;
    if (next == null) return;
    final parent = _switch.parent;
    if (connectionEditor.quitting ||
        snapshot.stopReceived ||
        snapshot.workerExited ||
        _controller?.stopIntent == true ||
        snapshot.phase != RuntimePhase.ready ||
        (parent is DeviceCheckHandle &&
            parent.generation != snapshot.generation) ||
        (parent is DiagnosticHandle &&
            parent.generation != snapshot.generation)) {
      _switch.clear();
      return;
    }
    if (next.id != null && connections!.changing(next.id!) ||
        connections?.phase == ConnectionPhase.unknown) {
      _requireReview();
      return;
    }
    if (snapshot.gate == DeviceGateState.quarantined) {
      _switch.notice =
          'Local cleanup is unconfirmed. Device access is blocked.';
    }
    if (!_switchOpen || !_released || _switch.reading != null) return;
    _switch.reading = switchVersion;
    _switch.notice = 'Reviewing the destination…';
    unawaited(_finishSwitch(switchVersion, next));
  }

  void _requireReview() =>
      _switch.clear(reviewGeneration: connections?.discoveryGeneration);

  static const _review =
      'The destination changed or could not be verified. Open it again on Device.';

  Future<void> _finishSwitch(int version, _Destination next) async {
    bool current() => version == switchVersion && _switchOpen && _released;
    // Leave the runtime notification stack before invalidating discovery.
    await Future<void>.value();
    if (version != switchVersion) return;
    if (!current()) {
      _switch.reading = null;
      _notify();
      return;
    }
    try {
      if (next.id case final id?) {
        await connections!.stageSwitch(
          id,
          next.revision!,
          current,
          _completeSwitch,
        );
        // A successful installation consumes the version synchronously.
        if (version == switchVersion) _requireReview();
      } else {
        connections?.useManual()?.ignore();
        _mode = next.manual!;
        _completeSwitch();
      }
    } catch (_) {
      if (version == switchVersion) _requireReview();
    } finally {
      _notify();
    }
  }

  void _completeSwitch() {
    _controller?.clearBleSelection();
    _switch.retiredScan = bleSnapshot?.scanNumber;
    _bleSelection = null;
    ++_bleChoice;
    ++_choice;
    selected = null;
    listed = false;
    ports = const [];
    actionFailure = null;
    _switch.clear();
  }
}
