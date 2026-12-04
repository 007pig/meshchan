import 'dart:async';

import 'package:material_ui/material_ui.dart';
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

enum DeviceConnectionMode { usb, tcp, ble }

/// Application-session selection and raw inputs. Widgets own no check lifetime.
final class DeviceModel extends ChangeNotifier {
  DeviceModel(this.runtime) {
    for (final c in inputs) {
      c.addListener(_changed);
    }
    _states = runtime.changes.listen((_) => _notify());
    _bleStates = _controller?.bleChanges?.listen((_) => _notify());
  }
  final AppRuntime runtime;
  bool _disposed = false;
  void _notify() {
    if (!_disposed) notifyListeners();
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
  DeviceConnectionMode get mode => _mode;
  DeviceFailure? refreshFailure;
  RuntimeFault? actionFailure;
  bool refreshing = false, listed = false, stale = false, starting = false;
  int listGeneration = 0;
  DeviceCheckHandle? handle;
  int? cancelRequested;
  RuntimeSnapshot get snapshot => runtime.snapshot;
  RuntimeController? get _controller => switch (runtime) {
    RuntimeController controller => controller,
    _ => null,
  };
  BleDiscoverySnapshot? get bleSnapshot => _controller?.bleSnapshot;
  BleTarget? get bleTarget =>
      mode == DeviceConnectionMode.ble ? _controller?.bleTarget : null;
  bool get composing => inputs.any(
    (c) => c.value.composing.isValid && !c.value.composing.isCollapsed,
  );
  bool get available =>
      selected != null && ports.any((p) => p.path == selected);
  bool get usbReady => listed && available && !stale;
  ConnectionTarget? get selectedTarget {
    if (mode == DeviceConnectionMode.tcp) return tcpInput.target;
    if (mode == DeviceConnectionMode.ble) return null;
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
      (_controller?.deviceMutationOpen ?? runtime.ordinaryAdmissionOpen) &&
      snapshot.gate == DeviceGateState.free &&
      !refreshing &&
      !starting;
  static final _nonDecimal = RegExp(r'[^0-9]');
  static int? _decimal(String value) =>
      value.isEmpty || _nonDecimal.hasMatch(value) ? null : int.tryParse(value);
  DeviceCheckOptions? get options {
    final r = _decimal(request.text),
        i = _decimal(initialization.text),
        s = _decimal(startup.text);
    if (r == null || i == null || s == null) return null;
    final value = DeviceCheckOptions(
      requestSeconds: r,
      initializationSeconds: i,
      startupMilliseconds: s,
    );
    return value.valid ? value : null;
  }

  String? get inputError => options == null
      ? 'Use decimal integers: request and initialization 1–86400 seconds; startup 0–86399999 ms and less than initialization × 1000.'
      : null;
  void _changed() => _notify();
  bool allowAction() => !composing;
  void selectMode(DeviceConnectionMode value) {
    if (!canAccess || !allowAction() || value == mode) return;
    if (value == DeviceConnectionMode.ble &&
        _controller?.supportsBleDiscovery != true) {
      return;
    }
    if (mode == DeviceConnectionMode.ble) _controller?.clearBleSelection();
    _mode = value;
    _notify();
  }

  void select(String path) {
    if (!canAccess || !allowAction() || !ports.any((p) => p.path == path)) {
      return;
    }
    selected = path;
    _notify();
  }

  Future<void> scanBle() async {
    final controller = _controller;
    if (mode != DeviceConnectionMode.ble ||
        controller == null ||
        !canAccess ||
        !allowAction()) {
      return;
    }
    actionFailure = null;
    try {
      await controller.startBleScan();
    } catch (error) {
      actionFailure = RuntimeFault.from(error);
    }
    _notify();
  }

  void stopBleScan() {
    if (mode == DeviceConnectionMode.ble) _controller?.stopBleScan();
  }

  BleTarget? selectBle(BleCandidateId candidate) =>
      mode == DeviceConnectionMode.ble && canAccess && allowAction()
      ? _controller?.selectBle(candidate)
      : null;

  bool clearBleSelection() =>
      mode == DeviceConnectionMode.ble &&
      canAccess &&
      allowAction() &&
      (_controller?.clearBleSelection() ?? false);

  Future<void> refresh() async {
    if (!canAccess || !allowAction()) return;
    final generation = ++listGeneration;
    refreshing = true;
    actionFailure = null;
    _notify();
    try {
      final result = await runtime.refreshDevicePorts(generation);
      if (result.generation != listGeneration) return;
      refreshFailure = result.failure;
      stale = result.failure != null && listed;
      if (result.failure == null) {
        ports = result.ports;
        listed = true;
        if (!available) selected = null;
      }
    } catch (e) {
      actionFailure = RuntimeFault.from(e);
      stale = listed;
    } finally {
      refreshing = false;
      _notify();
    }
  }

  Future<void> check() async {
    if (!canAccess || !allowAction()) return;
    final checkOptions = options;
    if (checkOptions == null) return;
    final target = selectedTarget;
    if (target == null) {
      if (mode == DeviceConnectionMode.usb && usbReady) {
        actionFailure = const RuntimeFault(
          host: CoordinationFault.invalidState,
        );
        _notify();
      }
      return;
    }
    starting = true;
    actionFailure = null;
    cancelRequested = null;
    try {
      final next = handle = runtime.startDeviceCheck(target, checkOptions);
      _notify();
      await next.accepted;
    } catch (e) {
      actionFailure = RuntimeFault.from(e);
    } finally {
      starting = false;
      _notify();
    }
  }

  Future<void> cancel() async {
    final id = starting ? handle?.id : snapshot.deviceCheck?.id;
    if (id == null || !allowAction() || cancelRequested == id) return;
    cancelRequested = id;
    _notify();
    try {
      await runtime.cancelDeviceCheck(id);
    } catch (e) {
      if (cancelRequested != id) return;
      actionFailure = RuntimeFault.from(e);
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_states.cancel());
    unawaited(_bleStates?.cancel());
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }
}
