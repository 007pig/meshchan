import 'dart:typed_data';

enum BleAdapterState {
  uninitialized,
  unknown,
  resetting,
  unsupported,
  unauthorized,
  poweredOff,
  poweredOn,
}

enum BleAuthorization {
  unknown,
  notDetermined,
  restricted,
  denied,
  allowedAlways,
}

enum BleFailure {
  operationFailed,
  authentication,
  peerAuthorization,
  unavailable,
  invalidState,
  aborted,
  invalidHandle,
  busy,
  dispatchFenced,
  evidenceExpired,
  initializationDeadlineExpired,
  writeDeadlineExpired,
  protocol,
}

final class BleBackendException implements Exception {
  const BleBackendException(this.failure);

  final BleFailure failure;

  @override
  String toString() => 'Bluetooth backend: ${failure.name}';
}

final class BleBackendSnapshot {
  const BleBackendSnapshot({
    required this.state,
    required this.authorization,
    required this.centralAllocations,
    required this.peripheralAllocations,
  });

  final BleAdapterState state;
  final BleAuthorization authorization;
  final int centralAllocations;
  final int peripheralAllocations;
}

enum BleWriteType { withResponse, withoutResponse }

enum BleWriteSubmission { unknown, notSubmitted, submitted }

enum BleRelease { pending, unknown, released }

enum BleOperation { connect, discover, notify, maximum, write, cancel, retire }

enum BleTerminalReason { connectFailed, disconnected, adapterLost }

final class BleScanStop {
  const BleScanStop({required this.stopped, required this.observerSettled});

  final bool stopped;
  final bool observerSettled;

  bool get released => stopped && observerSettled;
}

final class BleGattService {
  BleGattService({
    required this.instance,
    required this.uuid,
    required Iterable<BleGattCharacteristic> characteristics,
  }) : characteristics = List.unmodifiable(characteristics);

  final int instance;
  final String uuid;
  final List<BleGattCharacteristic> characteristics;
}

final class BleGattCharacteristic {
  const BleGattCharacteristic({
    required this.generation,
    required this.service,
    required this.instance,
    required this.uuid,
    required this.properties,
    required this.notifying,
  });

  final int generation;
  final int service;
  final int instance;
  final String uuid;
  final int properties;
  final bool notifying;

  bool get canRead => properties & 0x02 != 0;
  bool get canWriteWithoutResponse => properties & 0x04 != 0;
  bool get canWriteWithResponse => properties & 0x08 != 0;
  bool get canNotify => properties & 0x10 != 0;
  bool get canIndicate => properties & 0x20 != 0;
}

/// The App root owns this backend and listens before starting native work.
/// Generations are positive, increasing IDs in their respective domains.
abstract interface class BleBackend {
  Stream<BleEvent> get events;

  /// Passive connection ownership projection, including unconfirmed cleanup.
  bool get hasConnectionResources;

  /// Observe existing state without allocating a Bluetooth manager.
  Future<BleBackendSnapshot> snapshot();

  /// Explicitly acquire Bluetooth. State may settle in later adapter events.
  Future<BleBackendSnapshot> activate();

  Future<void> startScan(int generation, List<String> services);
  Future<BleScanStop> stopScan(int generation);

  /// Create an unopened attempt from a peripheral observed in this scan.
  /// The optional monotonic cutoffs apply through native GATT preparation.
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  });

  /// Locate cleanup for a generation while create is pending or unconfirmed.
  /// The handle retires only on native proof or affirmative create rejection.
  BleConnectionCleanup? cleanupForConnection(int generation);
}

/// Cleanup for one generation, independent of the create reply.
abstract interface class BleConnectionCleanup {
  int get generation;
  BleRelease get release;

  /// Stops native preparation and writes synchronously without starting cleanup.
  void fenceDispatch();

  /// Request cancel once. Observe events for a later terminal fact.
  Future<BleRelease> cancel();

  /// Retire native observation after the underlying owner confirms release.
  Future<BleRelease> retire();
}

/// One native attempt. Cancel remains available while an operation is pending.
abstract interface class BleConnection implements BleConnectionCleanup {
  int get peripheral;
  Set<BleOperation> get pendingOperations;
  Set<int> get pendingWrites;

  /// Observe retained native evidence, including after this attempt retires.
  BleWriteSubmission submission(int operation);

  Future<void> connect();

  /// Collect service bindings without starting characteristic discovery.
  Future<void> discoverServices();

  /// Resolve the characteristics of the discovered services.
  Future<List<BleGattService>> discoverCharacteristics();

  Future<bool> setNotify(BleGattCharacteristic characteristic, bool enabled);
  Future<int> maximumWriteLength(BleWriteType type);

  /// The operation deadline and optional first-write evidence cutoff use the
  /// process-monotonic clock and are checked at native submission.
  Future<void> write(
    int operation,
    BleGattCharacteristic characteristic,
    Uint8List bytes, {
    Duration? writeCutoff,
    Duration? evidenceCutoff,
  });
}

sealed class BleEvent {
  const BleEvent(this.sequence);

  /// Native enqueue sequence. A local wire fault has no native sequence.
  final int? sequence;
}

final class BleBackendFault extends BleEvent {
  const BleBackendFault(this.failure) : super(null);

  final BleFailure failure;
}

final class BleAdapterChanged extends BleEvent {
  const BleAdapterChanged(super.sequence, this.state, this.authorization);

  final BleAdapterState state;
  final BleAuthorization authorization;
}

final class BleDiscovery extends BleEvent {
  const BleDiscovery(
    super.sequence, {
    required this.generation,
    required this.peripheral,
    this.name,
    this.rssi,
    this.peerIdentity,
  });

  final int generation;
  final int peripheral;

  /// Display metadata. Keep it out of diagnostics and logs.
  final String? name;
  final int? rssi;

  /// A native host identity used only for root-local equality across scans.
  /// Absent identity confers no command-path independence.
  final String? peerIdentity;
}

final class BleScanStopped extends BleEvent {
  const BleScanStopped(super.sequence, this.generation, this.stop);

  final int generation;
  final BleScanStop stop;
}

sealed class BleConnectionEvent extends BleEvent {
  const BleConnectionEvent(
    super.sequence, {
    required this.generation,
    required this.peripheral,
  });

  final int generation;
  final int peripheral;
}

final class BleConnected extends BleConnectionEvent {
  const BleConnected(
    super.sequence, {
    required super.generation,
    required super.peripheral,
  });
}

final class BleTerminal extends BleConnectionEvent {
  const BleTerminal(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required this.reason,
    required this.localRequested,
    required this.release,
    this.error,
  });

  final BleTerminalReason reason;
  final bool localRequested;
  final BleRelease release;
  final BleFailure? error;
}

sealed class BleCharacteristicEvent extends BleConnectionEvent {
  const BleCharacteristicEvent(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required this.service,
    required this.characteristic,
    required this.notifying,
    this.error,
  });

  final int service;
  final int characteristic;
  final bool notifying;
  final BleFailure? error;
}

final class BleNotification extends BleCharacteristicEvent {
  BleNotification(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required super.service,
    required super.characteristic,
    required super.notifying,
    super.error,
    Uint8List? bytes,
  }) : bytes = bytes == null
           ? null
           : Uint8List.fromList(bytes).asUnmodifiableView();

  final Uint8List? bytes;
}

final class BleNotifyState extends BleCharacteristicEvent {
  const BleNotifyState(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required super.service,
    required super.characteristic,
    required super.notifying,
    super.error,
  });
}

final class BleServicesInvalidated extends BleConnectionEvent {
  BleServicesInvalidated(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required Iterable<int> services,
  }) : services = List.unmodifiable(services);

  final List<int> services;
}

final class BleWriteSubmissionChanged extends BleConnectionEvent {
  const BleWriteSubmissionChanged(
    super.sequence, {
    required super.generation,
    required super.peripheral,
    required this.operation,
    required this.submission,
  });

  final int operation;
  final BleWriteSubmission submission;
}
