import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:meshchan_core/meshchan_core.dart'
    show
        LocalId,
        SavedConnection,
        UsbConnectionContent,
        TcpConnectionContent,
        BleConnectionContent;
import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        ConnectionTarget,
        SerialPortDescription,
        TcpTarget,
        UsbSerialTarget;

import '../ble/ble_discovery.dart';
import '../runtime/controller.dart';
import '../runtime/protocol.dart';
import 'connection_editor.dart';

part 'target_switch.dart';

enum DeviceConnectionMode { usb, tcp, ble }

// Discovery keeps insertion order for the lifetime of the scan.
String bleCandidateLabel(BleCandidate candidate, int index) =>
    '${candidate.name} (device ${index + 1})';

/// Application-session selection and raw inputs. Widgets own no check lifetime.
final class DeviceModel extends ChangeNotifier {
  DeviceModel(this.runtime) {
    for (final c in inputs) {
      c.addListener(_changed);
    }
    connectionEditor.addListener(_notify);
    _states = runtime.changes.listen(_observeRuntimeState);
    _bleStates = _controller?.bleChanges?.listen((_) => _notify());
  }
  final AppRuntime runtime;
  final _switch = _TargetSwitch();
  late final connectionEditor = ConnectionEditor(runtime);
  bool _disposed = false;

  void beginQuit() {
    _switch.clear();
    connectionEditor.quitting = true;
  }

  ConnectionTarget? _requestedTarget;
  SavedSource? _requestedSource;
  DeviceCheckOptions? _requestedOptions;
  ConnectionTarget? get requestedTarget => _requestedTarget;
  SavedSource? get requestedSource => _requestedSource;
  DeviceCheckOptions? get requestedOptions => _requestedOptions;
  bool get requestSelectionChanged => _requestedSelection != selectionIdentity;

  void _notify() {
    if (_disposed) return;
    _updateSwitch();
    final selection = selectionIdentity;
    if (_retrySelection != selection) _retrySelection = null;
    if (handle case final current? when _requestedSelection != selection) {
      _controller?.retireCheckRetry(key: current.key);
    }
    _controller?.observeRecovery(
      selectedTarget,
      source: selectedSource,
      selection: selection,
    );
    notifyListeners();
  }

  Future<void> recoverFrom(DeviceModel old) async {
    await connectionEditor.recoverFrom(old.connectionEditor);
    captureFrom(old);
  }

  bool tcpReviewRequired = false;
  void captureFrom(DeviceModel old) {
    _mode = old._mode;
    tcpReviewRequired = old.host.text.isNotEmpty || old.port.text.isNotEmpty;
    connectionEditor.captureFrom(old.connectionEditor);
    for (final (index, field) in inputs.indexed) {
      field.value = old.inputs[index].value;
    }
  }

  void confirmManualTcp() {
    if (!canChooseTarget ||
        composing ||
        mode != DeviceConnectionMode.tcp ||
        connections?.phase != ConnectionPhase.manual ||
        tcpInput.target == null) {
      return;
    }
    tcpReviewRequired = false;
    ++_choice;
    _notify();
  }

  final request = TextEditingController(text: '5');
  final initialization = TextEditingController(text: '15');
  final startup = TextEditingController(text: '0');
  final host = TextEditingController();
  final port = TextEditingController();
  List<TextEditingController> get inputs => [
    request,
    initialization,
    startup,
    host,
    port,
  ];
  late final StreamSubscription<RuntimeSnapshot> _states;
  late final StreamSubscription<BleDiscoverySnapshot>? _bleStates;
  List<SerialPortDescription> ports = const [];
  String? selected;
  DeviceConnectionMode _mode = DeviceConnectionMode.usb;
  ConnectionSession? get connections => _controller?.connections;
  DeviceConnectionMode get mode => switch (connections?.candidate?.content) {
    UsbConnectionContent() => DeviceConnectionMode.usb,
    TcpConnectionContent() => DeviceConnectionMode.tcp,
    BleConnectionContent() => DeviceConnectionMode.ble,
    null => _mode,
  };
  DeviceFailure? _refreshFailure;
  int? _refreshDiscovery, _failureRefresh;
  DeviceFailure? get refreshFailure =>
      _failureRefresh == _currentRefresh &&
          _refreshDiscovery == connections?.discoveryGeneration
      ? _refreshFailure
      : null;
  RuntimeFault? _actionFailure;
  int? _actionDiscovery, _actionRefresh;
  RuntimeFault? get actionFailure =>
      _actionRefresh == _currentRefresh &&
          _actionDiscovery == connections?.discoveryGeneration
      ? _actionFailure
      : null;
  set actionFailure(RuntimeFault? value) {
    _actionRefresh = _currentRefresh;
    _actionDiscovery = connections?.discoveryGeneration;
    _actionFailure = value;
  }

  bool refreshing = false, listed = false, starting = false;
  int listGeneration = 0;
  int? _listedRefresh = 0;
  int get _currentRefresh =>
      connections?.usbRefreshGeneration ?? listGeneration;
  int? _listedDiscovery;
  bool get stale =>
      listed &&
      (_listedRefresh != _currentRefresh ||
          _listedDiscovery != connections?.discoveryGeneration);
  DeviceCheckHandle? handle;
  int? cancelRequested;
  RuntimeFault? checkRequestFailure, cancelFailure;
  DateTime? checkRequestedAt, checkRequestResolvedAt;
  ({BleCandidateId candidate, BleTarget target})? _bleSelection;

  // Display labels are captured locally and follow the request and observation.
  String? _checkBleLabel;
  String? get checkBleLabel => _checkBleLabel;
  ({ConnectionTarget target, DateTime observedAt, String label})?
  _lastBleInfoSource;

  void _observeRuntimeState(RuntimeSnapshot state) {
    final attempt = state.deviceCheck;
    if (attempt != null &&
        handle?.key == (generation: state.generation, id: attempt.id)) {
      _observed = handle!.key;
      _attemptSelection = _requestedSelection;
      _attemptBleLabel = _checkBleLabel;
    }
    final info = attempt?.info;
    final label = _checkBleLabel;
    if (label != null &&
        info != null &&
        (attempt?.id == handle?.id && state.generation == handle?.generation)) {
      _lastBleInfoSource = (
        target: info.target,
        observedAt: info.observedAt,
        label: label,
      );
    }
    _notify();
  }

  String? get lastBleInfoLabel {
    final source = _lastBleInfoSource;
    final info = snapshot.lastDeviceInfo;
    if (source != null &&
        info?.target == source.target &&
        info?.observedAt == source.observedAt) {
      return source.label;
    }
    return null;
  }

  RuntimeSnapshot get snapshot => runtime.snapshot;
  DeviceCheckSnapshot? get checkAttempt {
    final attempt = snapshot.deviceCheck;
    return checkRequestedAt == null ||
            (attempt?.id == handle?.id &&
                snapshot.generation == handle?.generation)
        ? attempt
        : null;
  }

  RuntimeController? get _controller => switch (runtime) {
    RuntimeController controller => controller,
    _ => null,
  };
  bool get supportsBleDiscovery => _controller?.supportsBleDiscovery ?? false;
  BleDiscoverySnapshot? get bleSnapshot => _controller?.bleSnapshot;
  BleTarget? get bleTarget =>
      mode == DeviceConnectionMode.ble ? _controller?.bleTarget : null;
  BleCandidateId? get selectedBleCandidate {
    if (connections?.candidate != null) return connections?.selectedBleRow;
    final selection = _bleSelection;
    return selection?.target == bleTarget ? selection?.candidate : null;
  }

  String? get selectedBleLabel {
    final scan = bleSnapshot;
    final id = selectedBleCandidate;
    final scanNumber = scan?.scanNumber;
    if (scan == null || scanNumber == null || id == null) return null;
    final index = scan.candidates.indexWhere((row) => identical(row.id, id));
    if (index < 0) return null;
    final label = bleCandidateLabel(scan.candidates[index], index);
    return '$label · Scan $scanNumber';
  }

  bool get composing =>
      connectionEditor.composing ||
      inputs.any(
        (c) => c.value.composing.isValid && !c.value.composing.isCollapsed,
      );
  bool get available =>
      selected != null && ports.any((p) => p.path == selected);
  bool get usbReady =>
      listed && available && !stale && connections?.candidate == null;

  /// Current typed target shared by Device Check and recorded diagnostics.
  SavedSource? get selectedSource => connections?.source;

  ConnectionTarget? get selectedTarget {
    final session = connections;
    if (session != null && session.phase != ConnectionPhase.manual) {
      return session.target;
    }
    if (mode == DeviceConnectionMode.tcp) {
      return tcpReviewRequired ? null : tcpInput.target;
    }
    if (mode == DeviceConnectionMode.ble) return bleTarget;
    if (!usbReady) return null;
    try {
      return UsbSerialTarget(portPath: selected!);
    } on ArgumentError {
      return null;
    }
  }

  ({TcpTarget? target, String? hostError, String? portError}) get tcpInput {
    final number = _decimal(port.text);
    final validPort = number != null && number >= 1 && number <= 65535;
    TcpTarget? parsed;
    String? hostError;
    try {
      // Check the host even while the port field is incomplete.
      parsed = TcpTarget(host: host.text, port: validPort ? number : 1);
    } on ArgumentError {
      hostError = 'Enter an ASCII DNS name, IPv4, or bare IPv6 address.';
    }
    return (
      target: validPort ? parsed : null,
      hostError: hostError,
      portError: validPort ? null : 'Enter a decimal port from 1 to 65535.',
    );
  }

  bool get canAccess =>
      !_disposed &&
      _switch.next == null &&
      !connectionEditor.quitting &&
      snapshot.retry?.active != true &&
      (_controller?.deviceMutationOpen ?? runtime.ordinaryAdmissionOpen) &&
      snapshot.gate == DeviceGateState.free &&
      !refreshing &&
      !starting;

  // During backoff a new selection can revoke consent without taking a lease.
  bool get canChooseTarget =>
      canAccess ||
      (_switch.next == null &&
          snapshot.retry?.waiting != null &&
          snapshot.retry!.active &&
          snapshot.gate == DeviceGateState.free &&
          runtime.ordinaryAdmissionOpen &&
          !connectionEditor.quitting &&
          !starting &&
          !refreshing);
  bool get canDiscover =>
      canAccess &&
      allowAction() &&
      switch (connections?.phase) {
        ConnectionPhase.changing ||
        ConnectionPhase.unknown ||
        ConnectionPhase.loading => false,
        _ => true,
      };
  bool get canScanBle =>
      mode == DeviceConnectionMode.ble && supportsBleDiscovery && canDiscover;
  bool get canStopBleScan =>
      mode == DeviceConnectionMode.ble &&
      allowAction() &&
      switch (bleSnapshot?.phase) {
        BleDiscoveryPhase.preparing ||
        BleDiscoveryPhase.waitingForAdapter ||
        BleDiscoveryPhase.scanning => true,
        _ => false,
      };

  // A row ID can remain valid through multiple selections in one frozen
  // scan. Only callbacks from the current choice may replace or clear it.
  int _bleChoice = 0;
  (int?, int, int?) get bleChoiceVersion =>
      (connections?.discoveryGeneration, _bleChoice, bleSnapshot?.scanNumber);

  bool get hasCurrentBleList =>
      (_switch.retiredScan == null ||
          _switch.retiredScan != bleSnapshot?.scanNumber) &&
      bleSnapshot?.phase == BleDiscoveryPhase.frozen &&
      (connections?.phase == ConnectionPhase.manual ||
          connections?.currentScan == true);

  bool get canSelectBle => canScanBle && hasCurrentBleList;
  int _choice = 0, _checkVersion = 0;
  Record get selectionIdentity => (
    snapshot.generation,
    _choice,
    mode,
    selectedTarget,
    selectedSource,
    connections?.discoveryGeneration,
    _currentRefresh,
    bleChoiceVersion,
  );

  Record get checkIdentity =>
      (selectionIdentity, snapshot.sequence, _checkVersion);

  Record? _retrySelection;
  bool get retryTemporaryDns =>
      mode == DeviceConnectionMode.tcp && _retrySelection == selectionIdentity;

  void setRetryTemporaryDns(bool enabled, {Record? expected}) {
    if (_disposed ||
        expected != null && expected != selectionIdentity ||
        !canAccess ||
        !allowAction() ||
        selectedTarget is! TcpTarget) {
      return;
    }
    _retrySelection = enabled ? selectionIdentity : null;
    ++_checkVersion;
    _notify();
  }

  Set<DeviceRestriction> get restrictions {
    final target = selectedTarget;
    if (target == null) return snapshot.restrictions;
    return _controller?.recoveryFor(
          target,
          source: selectedSource,
          selection: selectionIdentity,
        ) ??
        snapshot.restrictionsFor(target);
  }

  String? get restrictionMessage {
    final holds = restrictions;
    if (holds.isEmpty) return null;
    return [
      if (holds.contains(DeviceRestriction.stopped))
        'Device access is stopped.',
      if (holds.contains(DeviceRestriction.stale))
        'The selection or authorization is no longer current.',
      if (holds.contains(DeviceRestriction.busy) && !snapshot.workerExited)
        'Waiting for device resources to be released.',
      if (holds.contains(DeviceRestriction.quarantined) ||
          (snapshot.workerExited && holds.contains(DeviceRestriction.busy)))
        'Local cleanup is unconfirmed. Device access is blocked.',
      if (holds.contains(DeviceRestriction.expired))
        'Command authorization expired.',
      if (holds.contains(DeviceRestriction.ownership))
        'A reply from a previous operation may still arrive. '
            'Meshchan cannot verify exclusive reply ownership. '
            'Related checks and diagnostics are blocked, even after a successful check.',
    ].join(' ');
  }

  Record? _requestedSelection, _attemptSelection;
  DeviceCheckKey? _observed;
  String? _attemptBleLabel;
  String? get attemptBleLabel =>
      _observed == _displayKey ? _attemptBleLabel : null;
  DeviceCheckKey? get _displayKey => snapshot.deviceCheck == null
      ? null
      : (generation: snapshot.generation, id: snapshot.deviceCheck!.id);

  bool get selectionChanged =>
      _observed != null &&
      _observed == _displayKey &&
      _attemptSelection != selectionIdentity;

  bool get canCheckAgain {
    final attempt = checkAttempt;
    return attempt != null &&
        attempt.failure != null &&
        attempt.target is! BleTarget &&
        !attempt.cancelApplied &&
        attempt.resultObservedAt != null &&
        attempt.released &&
        attempt.gateReleased &&
        snapshot.checkCleanup == null &&
        snapshot.checkSubmissions == 0 &&
        _observed == _displayKey &&
        _attemptSelection == selectionIdentity &&
        canCheck;
  }

  bool get canCheck =>
      canAccess &&
      allowAction() &&
      selectedTarget != null &&
      options != null &&
      restrictions.isEmpty;

  int? get _cancelableCheck {
    final attempt = checkAttempt;
    if (_disposed || snapshot.phase == RuntimePhase.fault || !allowAction()) {
      return null;
    }
    final id = starting && attempt == null
        ? handle?.id
        : attempt != null &&
              (!attempt.settled ||
                  snapshot.retry?.active == true &&
                      snapshot.retry?.id == attempt.id)
        ? attempt.id
        : null;
    return id == cancelRequested ? null : id;
  }

  bool get canCancelCheck => _cancelableCheck != null;

  static final _nonDecimal = RegExp(r'[^0-9]');
  static int? _decimal(String value) =>
      value.isEmpty || _nonDecimal.hasMatch(value) ? null : int.tryParse(value);
  DeviceCheckOptions? get options {
    final r = _decimal(request.text),
        i = _decimal(initialization.text),
        s = _decimal(startup.text);
    if (r == null || i == null || s == null) return null;
    final value = DeviceCheckOptions(
      retryTemporaryDns: retryTemporaryDns,
      requestSeconds: r,
      initializationSeconds: i,
      startupMilliseconds: s,
    );
    return value.valid ? value : null;
  }

  String? get inputError => options == null
      ? 'Use decimal integers: request and initialization 1–86400 seconds; startup 0–86399999 ms and less than initialization × 1000.'
      : null;
  bool get _canResumeManualTcp =>
      mode == DeviceConnectionMode.tcp &&
      connections?.phase == ConnectionPhase.invalidated &&
      connections?.candidate == null;

  // Controller notifications also include cursor moves and IME updates.
  // Only a committed endpoint edit can reactivate the manual form.
  var _lastEndpoint = ('', '');
  void _changed() {
    ++_checkVersion;
    if (!composing) {
      final endpoint = (host.text, port.text);
      if (endpoint != _lastEndpoint) {
        _lastEndpoint = endpoint;
        ++_choice;
        if (_canResumeManualTcp) connections?.useManual()?.ignore();
      }
    }
    _notify();
  }

  bool allowAction() => !composing;
  void selectMode(DeviceConnectionMode value) {
    if (!canChooseTarget || !allowAction()) return;
    if (value == mode && !_canResumeManualTcp) return;
    useManual(value);
  }

  void useManual(DeviceConnectionMode value) => _useManual(value);

  void _useManual(DeviceConnectionMode value, {SerialPortDescription? port}) {
    if (!canChooseTarget || !allowAction()) return;
    if (value == DeviceConnectionMode.ble &&
        !supportsBleDiscovery &&
        value != mode) {
      return;
    }
    if (mode == DeviceConnectionMode.ble && connections?.candidate == null) {
      clearBleSelection();
    }
    // Withdrawal takes effect immediately. Its optional ordering receipt
    // describes the durable pointer only and must never reset a newer choice.
    connections?.useManual()?.ignore();
    selected = null;
    actionFailure = null;
    ++_choice;
    _mode = value;
    if (port != null) {
      // Only the clicked row survives the switch to manual discovery.
      ++listGeneration;
      ports = [port];
      _listedDiscovery = connections!.discoveryGeneration;
      selected = port.path;
    }
    _notify();
  }

  bool get canConfirm =>
      canAccess &&
      allowAction() &&
      connections?.candidate != null &&
      switch (connections?.phase) {
        ConnectionPhase.pending ||
        ConnectionPhase.invalidated ||
        ConnectionPhase.confirmed => true,
        _ => false,
      };

  Future<void> confirm(
    SavedConnection row, {
    BleCandidateId? bleRow,
    int? usbList,
  }) async {
    final session = connections;
    if (session == null ||
        !identical(session.candidate, row) ||
        bleRow != null && row.content is! BleConnectionContent ||
        !canConfirm) {
      return;
    }
    try {
      switch (row.content) {
        case TcpConnectionContent():
          if (selectedTarget == null) await session.confirmTcp();
        case UsbConnectionContent(:final portPath):
          if (usbList == listGeneration &&
              selectedTarget == null &&
              listed &&
              !stale &&
              ports.any((p) => p.path == portPath)) {
            await session.confirmUsb(portPath);
          }
        case BleConnectionContent():
          if (bleRow != null &&
              canSelectBle &&
              bleSnapshot!.candidates.any((c) => identical(c.id, bleRow))) {
            ++_bleChoice;
            await session.confirmBle(bleRow);
          }
      }
    } catch (_) {
      // The session publishes a scoped failure only for a current request.
      // A superseded reply must never produce a second, unscoped alert.
    }
  }

  bool validPortPath(String path) {
    try {
      UsbSerialTarget(portPath: path);
      return true;
    } on ArgumentError {
      return false;
    }
  }

  void useTemporaryPort(SavedConnection row, String path, int generation) {
    final content = row.content;
    if (!identical(connections?.candidate, row) ||
        !canConfirm ||
        !listed ||
        stale ||
        generation != listGeneration ||
        content is! UsbConnectionContent ||
        ports.any((p) => p.path == content.portPath) ||
        !validPortPath(path)) {
      return;
    }
    final port = ports.where((p) => p.path == path).firstOrNull;
    if (port == null) return;

    _useManual(DeviceConnectionMode.usb, port: port);
  }

  void select(String path, {int? generation}) {
    if (generation != null && generation != listGeneration ||
        mode != DeviceConnectionMode.usb ||
        connections?.candidate != null ||
        stale ||
        !canAccess ||
        !allowAction() ||
        !ports.any((p) => p.path == path)) {
      return;
    }
    _mode = DeviceConnectionMode.usb;
    ++_choice;
    selected = path;
    _notify();
  }

  Object? _scanRequest;
  Future<void> scanBle() async {
    final controller = _controller;
    if (controller == null || !canScanBle) return;
    if (controller.connections.candidate == null &&
        controller.connections.phase == ConnectionPhase.invalidated) {
      useManual(DeviceConnectionMode.ble);
    }
    actionFailure = null;
    final generation = controller.connections.discoveryGeneration;
    final request = _scanRequest = Object();
    try {
      final admission = controller.startBleScan();
      _trackDiscovery(_Discovery.scan);
      await admission;
    } catch (error) {
      if (_disposed ||
          request != _scanRequest ||
          generation != controller.connections.discoveryGeneration) {
        return;
      }
      final failure = RuntimeFault.from(error);
      if (failure.host != CoordinationFault.stopped) actionFailure = failure;
    }
    _notify();
  }

  VoidCallback? get stopScanAction {
    final key = _controller?.bleScanKey;
    if (key == null || !canStopBleScan) return null;
    return () {
      if (!_disposed && canStopBleScan) _controller?.stopBleScan(key: key);
    };
  }

  void stopBleScan() {
    stopScanAction?.call();
  }

  BleTarget? selectBle(BleCandidateId candidate) {
    if (!canSelectBle || connections?.candidate != null) return null;
    final target = _controller?.selectBle(candidate);
    if (target != null) {
      _mode = DeviceConnectionMode.ble;
      ++_bleChoice;
      _bleSelection = (candidate: candidate, target: target);
      _notify();
    }
    return target;
  }

  bool clearBleSelection() {
    if (mode != DeviceConnectionMode.ble ||
        !canAccess ||
        !allowAction() ||
        _controller?.clearBleSelection() != true) {
      return false;
    }
    ++_bleChoice;
    _bleSelection = null;
    _notify();
    return true;
  }

  Future<void> refresh() async {
    if (!canDiscover) return;
    if (connections?.candidate == null &&
        connections?.phase == ConnectionPhase.invalidated) {
      useManual(DeviceConnectionMode.usb);
    }
    final discovery = connections?.discoveryGeneration;
    selected = null;
    final generation = ++listGeneration;
    refreshing = true;
    _trackDiscovery(_Discovery.refresh);
    _refreshFailure = null;
    // Keep old metadata for display, but only a current successful Refresh
    // can authorize it again, including after a switch back to manual USB.
    _listedRefresh = null;
    actionFailure = null;
    var refresh = _currentRefresh;
    try {
      final pending = runtime.refreshDevicePorts(generation);
      // Admission advances the shared counter synchronously. A later direct
      // request must never confer its authority on this model's older list.
      refresh = _currentRefresh;
      _notify();
      final result = await pending;
      if (refresh != _currentRefresh ||
          discovery != connections?.discoveryGeneration ||
          generation != listGeneration ||
          result.generation != generation) {
        return;
      }
      _failureRefresh = refresh;
      _refreshDiscovery = discovery;
      _refreshFailure = result.failure;
      if (result.failure == null) {
        _listedDiscovery = discovery;
        _listedRefresh = refresh;
        ports = result.ports;
        listed = true;
      }
    } catch (e) {
      if (generation != listGeneration ||
          refresh != _currentRefresh ||
          discovery != connections?.discoveryGeneration) {
        return;
      }
      actionFailure = RuntimeFault.from(e);
    } finally {
      if (generation == listGeneration) {
        refreshing = false;
        _notify();
      }
    }
  }

  Future<void> check({Record? expected}) async {
    if (_disposed ||
        expected != null && expected != checkIdentity ||
        !canAccess ||
        !allowAction() ||
        restrictions.isNotEmpty) {
      return;
    }
    final checkOptions = options;
    if (checkOptions == null) return;
    final target = selectedTarget;
    final source = selectedSource;
    if (target == null) {
      if (mode == DeviceConnectionMode.usb && usbReady) {
        actionFailure = const RuntimeFault(
          host: CoordinationFault.invalidState,
        );
        _notify();
      }
      return;
    }
    ++_checkVersion;
    _retrySelection = null;
    _requestedTarget = target;
    _requestedSource = source;
    _requestedOptions = checkOptions;
    _requestedSelection = selectionIdentity;
    starting = true;
    actionFailure = null;
    checkRequestFailure = null;
    cancelFailure = null;
    cancelRequested = null;
    handle = null;
    _checkBleLabel = target is BleTarget ? selectedBleLabel : null;
    checkRequestedAt = DateTime.now();
    checkRequestResolvedAt = null;
    try {
      final next = handle = runtime.startDeviceCheck(
        target,
        checkOptions,
        source: source,
      );
      _trackOperation(next, 'Check', target, () => _cancel(next, next.key));
      _observeRuntimeState(snapshot);
      await next.accepted;
    } catch (e) {
      checkRequestFailure = RuntimeFault.from(e);
    } finally {
      checkRequestResolvedAt = DateTime.now();
      starting = false;
      _notify();
    }
  }

  Future<void> Function()? get cancelCheckAction {
    final owner = handle;
    final id = _cancelableCheck;
    if (id == null) return null;
    final key = (generation: snapshot.generation, id: id);
    return () => _cancel(owner, key);
  }

  Future<void> cancel() async => cancelCheckAction?.call();

  Future<void> _cancel(DeviceCheckHandle? owner, DeviceCheckKey key) async {
    final id = _cancelableCheck;
    if (id == null ||
        id != key.id ||
        snapshot.generation != key.generation ||
        !identical(handle, owner) ||
        owner != null && owner.key != key) {
      return;
    }
    cancelRequested = id;
    _notify();
    try {
      await runtime.cancelDeviceCheck(key);
    } catch (e) {
      if (_disposed ||
          !identical(handle, owner) ||
          snapshot.generation != key.generation ||
          cancelRequested != id) {
        return;
      }
      cancelFailure = RuntimeFault.from(e);
      _notify();
    }
  }

  @override
  void dispose() {
    if (handle case final current?) {
      _controller?.retireCheckRetry(key: current.key);
    }
    _switch.clear();
    _disposed = true;
    connectionEditor.dispose();
    unawaited(_states.cancel());
    unawaited(_bleStates?.cancel());
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }
}
