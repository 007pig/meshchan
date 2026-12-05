import 'dart:async';
import 'dart:ffi';

import 'package:flutter/services.dart';

import 'ble_backend.dart';

part 'darwin_ble_wire.dart';

/// App-root owner of the production Darwin channel.
final class DarwinBleBackend implements BleBackend {
  DarwinBleBackend({MethodChannel? channel})
    : _requiresDispatchFence = channel == null,
      _channel = channel ?? const MethodChannel('meshchan/ble_backend') {
    _channel.setMethodCallHandler(_handleEvent);
  }

  final MethodChannel _channel;
  final bool _requiresDispatchFence;
  final _events = StreamController<BleEvent>.broadcast(sync: true);
  final _connections = <int, _DarwinBleConnection>{};
  _DarwinBleConnection? _lastRetired;
  int _lastGeneration = 0;
  int _lastScanGeneration = 0;
  int? _activeScanGeneration;
  int _lastSequence = 0;
  bool _detached = false;

  @override
  Stream<BleEvent> get events => _events.stream;

  @override
  bool get hasConnectionResources => _connections.isNotEmpty;

  /// Unregister the Dart observer after the root has finished native cleanup.
  Future<void> detach() async {
    if (_detached) return;
    if (hasConnectionResources || _activeScanGeneration != null) {
      throw const BleBackendException(BleFailure.invalidState);
    }
    _detached = true;
    _lastRetired = null;
    _channel.setMethodCallHandler(null);
    await _events.close();
  }

  Future<void> _handleEvent(MethodCall call) async {
    if (_detached) return;
    try {
      if (call.method != 'event') throw _protocolFailure;
      final fields = _fields(call.arguments);
      _checkVersion(fields);
      final sequence = _positive(fields['sequence']);
      if (sequence <= _lastSequence) throw _protocolFailure;
      final hasGap = sequence - _lastSequence > 1;
      _lastSequence = sequence;

      final event = _decodeEvent(fields, sequence);
      var publish = true;
      if (event case final BleScanStopped scoped) {
        _observeScanStop(scoped.generation, scoped.stop);
      }
      if (event case final BleConnectionEvent scoped) {
        final retired = _lastRetired;
        final connection = _connections[scoped.generation];
        if (event is BleNotification) {
          publish = !hasGap && connection?._notificationSequenceFaulted != true;
        }
        if (connection != null) {
          if (connection.peripheral != scoped.peripheral) {
            throw _protocolFailure;
          }
          if (scoped is BleTerminal) {
            connection._observeRelease(scoped.release);
          } else if (scoped is BleWriteSubmissionChanged) {
            connection._observeSubmission(scoped.operation, scoped.submission);
          }
        } else if (scoped is BleWriteSubmissionChanged &&
            retired != null &&
            retired.generation == scoped.generation &&
            retired.peripheral == scoped.peripheral &&
            retired._submissions.containsKey(scoped.operation)) {
          retired._observeRetiredSubmission(
            scoped.operation,
            scoped.submission,
          );
        }
      }
      if (hasGap) _reportEventFault(BleFailure.protocol);
      if (publish) _events.add(event);
    } on BleBackendException catch (error) {
      _reportEventFault(error.failure);
    }
  }

  void _reportEventFault(BleFailure failure) {
    // A missing or invalid event makes the current notification stream unsafe.
    // Control and release evidence remain available for those connections.
    for (final connection in _connections.values) {
      connection._notificationSequenceFaulted = true;
    }
    _events.add(BleBackendFault(failure));
  }

  Future<Object?> _call(String method, [Map<String, Object?>? args]) async {
    if (_detached) throw const BleBackendException(BleFailure.invalidState);
    try {
      return await _channel.invokeMethod<Object?>(method, {
        'version': _wireVersion,
        ...?args,
      });
    } on PlatformException catch (error) {
      // No native messages, details, or raw exceptions leave this boundary.
      throw BleBackendException(_safeMethodFailure(error.code));
    } on MissingPluginException {
      throw const BleBackendException(BleFailure.unavailable);
    } catch (_) {
      throw _protocolFailure;
    }
  }

  @override
  Future<BleBackendSnapshot> snapshot() async =>
      _decodeSnapshot(await _call('snapshot'));

  @override
  Future<BleBackendSnapshot> activate() async =>
      _decodeSnapshot(await _call('activate'));

  @override
  Future<void> startScan(int generation, List<String> services) async {
    if (_detached || generation <= _lastScanGeneration) {
      throw const BleBackendException(BleFailure.invalidState);
    }
    if (hasConnectionResources || _activeScanGeneration != null) {
      throw const BleBackendException(BleFailure.busy);
    }
    // A missing or malformed start reply cannot erase ownership of the
    // submitted generation. The matching stop result or event clears it.
    _lastScanGeneration = generation;
    _activeScanGeneration = generation;
    _decodeVoid(
      await _call('scanStart', {
        'generation': generation,
        'services': List<String>.of(services),
      }),
    );
  }

  @override
  Future<BleScanStop> stopScan(int generation) async {
    if (generation <= 0 || generation != _lastScanGeneration) {
      throw const BleBackendException(BleFailure.invalidHandle);
    }
    final fact = _decodeScanStop(
      _fields(await _call('scanStop', {'generation': generation})),
    );
    _observeScanStop(generation, fact);
    return fact;
  }

  void _observeScanStop(int generation, BleScanStop fact) {
    if (generation == _activeScanGeneration && fact.released) {
      _activeScanGeneration = null;
    }
  }

  @override
  BleConnectionCleanup? cleanupForConnection(int generation) =>
      _connections[generation];

  @override
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  }) async {
    if (_detached || generation <= _lastGeneration) {
      throw const BleBackendException(BleFailure.invalidState);
    }
    if (hasConnectionResources || _activeScanGeneration != null) {
      throw const BleBackendException(BleFailure.busy);
    }
    _lastGeneration = generation;
    final connection = _DarwinBleConnection(this, generation, peripheral);
    // Register the projection before native events can arrive for this attempt.
    _connections[generation] = connection;
    final BleFailure? rejected;
    try {
      final fence = _requiresDispatchFence
          ? await _reserveDispatchFence(generation)
          : null;
      if (connection._retired || connection._cleanupRequested) {
        throw const BleBackendException(BleFailure.aborted);
      }
      connection._installDispatchFence(fence);
      if (connection._dispatchFenced) {
        throw const BleBackendException(BleFailure.dispatchFenced);
      }

      final receipt = _decodeConnectionReceipt(
        await _call('createConnection', {
          'generation': generation,
          'scanGeneration': scanGeneration,
          'peripheral': peripheral,
          if (fence != null) 'dispatchToken': fence.$1,
          if (initializationCutoff != null)
            'initializationCutoffMicros': initializationCutoff.inMicroseconds,
          if (evidenceCutoff != null)
            'evidenceCutoffMicros': evidenceCutoff.inMicroseconds,
        }),
        generation,
        requireFence: _requiresDispatchFence,
      );
      rejected = receipt.rejected;
      if (rejected == null) {
        if (fence == null) {
          connection._installDispatchFence(receipt.fence);
        } else if (receipt.fence != fence) {
          throw _protocolFailure;
        }
      }
    } catch (_) {
      connection._observeRelease(BleRelease.unknown);
      rethrow;
    }
    if (rejected != null) {
      connection._observeRelease(BleRelease.released);
      connection._retired = true;
      _connections.remove(generation);
      throw BleBackendException(rejected);
    }
    if (connection._cleanupRequested ||
        connection.release == BleRelease.released) {
      throw const BleBackendException(BleFailure.aborted);
    }
    return connection;
  }

  Future<(int, int)> _reserveDispatchFence(int generation) async {
    final receipt = _decodeConnectionReceipt(
      await _call('reserveDispatchFence', {'generation': generation}),
      generation,
      requireFence: true,
    );
    return receipt.fence ?? (throw _protocolFailure);
  }
}

final class _DarwinBleConnection implements BleConnection {
  _DarwinBleConnection(this._owner, this.generation, this.peripheral);

  final DarwinBleBackend _owner;
  @override
  final int generation;
  @override
  final int peripheral;

  final _pending = <BleOperation, int>{};
  final _pendingWrites = <int>{};
  final _submissions = <int, BleWriteSubmission>{};
  int _lastWrite = 0;
  BleRelease _release = BleRelease.pending;
  Future<void>? _cancelRequest;
  Future<BleRelease>? _retireRequest;
  bool _cleanupRequested = false;
  bool _notificationSequenceFaulted = false;
  bool _retired = false;
  bool _dispatchFenced = false;
  void Function()? _fenceNativeDispatch;

  void _installDispatchFence((int, int)? fence) {
    if (fence case (final token, final address)) {
      final stop = Pointer<NativeFunction<Void Function(Int64)>>.fromAddress(
        address,
      ).asFunction<void Function(int)>();
      _fenceNativeDispatch = () => stop(token);
      if (_dispatchFenced) _fenceNativeDispatch!();
    }
  }

  @override
  void fenceDispatch() {
    if (_dispatchFenced) return;
    _dispatchFenced = true;
    _fenceNativeDispatch?.call();
  }

  @override
  BleRelease get release => _release;
  @override
  Set<BleOperation> get pendingOperations => Set.unmodifiable(_pending.keys);
  @override
  Set<int> get pendingWrites => Set.unmodifiable(_pendingWrites);

  @override
  BleWriteSubmission submission(int operation) =>
      _submissions[operation] ?? BleWriteSubmission.unknown;

  void _observeRelease(BleRelease release) {
    if (release == BleRelease.released || _release == BleRelease.pending) {
      _release = release;
    }
  }

  void _observeSubmission(int operation, BleWriteSubmission fact) {
    if (!_submissions.containsKey(operation)) throw _protocolFailure;
    final previous = submission(operation);
    if (previous != BleWriteSubmission.unknown) {
      if (fact != previous && fact != BleWriteSubmission.unknown) {
        throw _protocolFailure;
      }
    } else {
      _submissions[operation] = fact;
    }
  }

  void _observeRetiredSubmission(int operation, BleWriteSubmission fact) {
    if (submission(operation) == BleWriteSubmission.unknown) {
      _submissions[operation] = fact;
    }
  }

  Future<T> _run<T>(
    BleOperation operation,
    String method,
    T Function(Object?) decode, [
    Map<String, Object?>? fields,
  ]) async {
    if (_retired) throw const BleBackendException(BleFailure.invalidState);
    _pending.update(operation, (count) => count + 1, ifAbsent: () => 1);
    try {
      return decode(
        await _owner._call(method, {'generation': generation, ...?fields}),
      );
    } finally {
      if (!_retired) {
        final count = _pending[operation]!;
        if (count == 1) {
          _pending.remove(operation);
        } else {
          _pending[operation] = count - 1;
        }
      }
    }
  }

  @override
  Future<void> connect() => _run(BleOperation.connect, 'connect', _decodeVoid);

  @override
  Future<void> discoverServices() =>
      _run(BleOperation.discover, 'discoverServices', _decodeVoid);

  @override
  Future<List<BleGattService>> discoverCharacteristics() => _run(
    BleOperation.discover,
    'discoverCharacteristics',
    (value) => _decodeServices(value, generation),
  );

  Map<String, Object?> _characteristicFields(
    BleGattCharacteristic characteristic,
  ) {
    if (characteristic.generation != generation) {
      throw const BleBackendException(BleFailure.invalidHandle);
    }
    return {
      'service': characteristic.service,
      'characteristic': characteristic.instance,
    };
  }

  @override
  Future<bool> setNotify(
    BleGattCharacteristic characteristic,
    bool enabled,
  ) async => _run(BleOperation.notify, 'notify', _boolean, {
    ..._characteristicFields(characteristic),
    'enabled': enabled,
  });

  @override
  Future<int> maximumWriteLength(BleWriteType type) => _run(
    BleOperation.maximum,
    'maximum',
    _nonnegative,
    {'writeType': type.name},
  );

  @override
  Future<void> write(
    int operation,
    BleGattCharacteristic characteristic,
    Uint8List bytes, {
    Duration? writeCutoff,
    Duration? evidenceCutoff,
  }) async {
    final fields = _characteristicFields(characteristic);
    if (operation <= _lastWrite) {
      throw const BleBackendException(BleFailure.invalidState);
    }
    _lastWrite = operation;
    _submissions[operation] = BleWriteSubmission.unknown;
    _pendingWrites.add(operation);
    try {
      await _run(BleOperation.write, 'write', _decodeVoid, {
        ...fields,
        'operation': operation,
        'bytes': Uint8List.fromList(bytes),
        if (writeCutoff != null)
          'writeCutoffMicros': writeCutoff.inMicroseconds,
        if (evidenceCutoff != null)
          'evidenceCutoffMicros': evidenceCutoff.inMicroseconds,
      });
    } on BleBackendException catch (error) {
      // The scoped method rejection is affirmative even if its corresponding
      // submission event has not arrived yet.
      if ((writeCutoff != null &&
              error.failure == BleFailure.writeDeadlineExpired) ||
          (evidenceCutoff != null &&
              error.failure == BleFailure.evidenceExpired) ||
          (_dispatchFenced && error.failure == BleFailure.dispatchFenced)) {
        _observeSubmission(operation, BleWriteSubmission.notSubmitted);
      }
      rethrow;
    } finally {
      _pendingWrites.remove(operation);
    }
  }

  @override
  Future<BleRelease> cancel() async {
    _cleanupRequested = true;
    if (release == BleRelease.released) return release;
    await (_cancelRequest ??= _requestCancel());
    return release;
  }

  Future<void> _requestCancel() async {
    try {
      _observeRelease(
        await _run(BleOperation.cancel, 'cancel', _decodeRelease),
      );
    } catch (_) {
      _observeRelease(BleRelease.unknown);
      rethrow;
    }
  }

  @override
  Future<BleRelease> retire() async {
    _cleanupRequested = true;
    if (_retired) return release;
    final request = _retireRequest ??= _run(
      BleOperation.retire,
      'retire',
      _decodeRelease,
    );
    try {
      final retired = await request;
      _observeRelease(retired);
      if (retired == BleRelease.released && !_retired) {
        _retired = true;
        _pending.clear();
        _pendingWrites.clear();
        _cancelRequest = null;
        _owner._connections.remove(generation);
        // Keep the latest retired ledger available for scoped write evidence
        // while the backend still recognizes that generation.
        _owner._lastRetired = this;
      }
      return retired;
    } finally {
      if (identical(_retireRequest, request)) _retireRequest = null;
    }
  }
}
