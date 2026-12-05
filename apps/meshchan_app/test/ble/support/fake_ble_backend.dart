import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/darwin_ble_backend.dart';

/// Exercises the App contract with a scripted substitute for the native side.
/// Its private messenger permits independent fixtures in the same isolate.
final class FakeBleBackend implements BleBackend {
  FakeBleBackend() {
    _adapter = DarwinBleBackend(
      channel: MethodChannel(_channelName, _codec, _native),
    );
  }

  static const _channelName = 'meshchan/ble_backend';
  static const _codec = StandardMethodCodec();

  final _FakeNativeMessenger _native = _FakeNativeMessenger();
  late final DarwinBleBackend _adapter;

  Future<FakeBleRequest> nextRequest() => _native.nextRequest();

  bool get hasWaitingRequest => _native.requests.isNotEmpty;

  /// Include the generation and instance fields owned by the original event.
  /// A reply can be withheld while events or other requests are delivered.
  Future<void> emit(Map<String, Object?> fields) => _native.emit(fields);

  /// Consume a native sequence number without delivering its event.
  void skipEvent() => _native.skipEvent();

  Future<void> detach() => _adapter.detach();

  @override
  BleConnectionCleanup? cleanupForConnection(int generation) =>
      _adapter.cleanupForConnection(generation);

  @override
  Stream<BleEvent> get events => _adapter.events;

  @override
  bool get hasConnectionResources => _adapter.hasConnectionResources;

  @override
  Future<BleBackendSnapshot> snapshot() => _adapter.snapshot();

  @override
  Future<BleBackendSnapshot> activate() => _adapter.activate();

  @override
  Future<void> startScan(int generation, List<String> services) =>
      _adapter.startScan(generation, services);

  @override
  Future<BleScanStop> stopScan(int generation) => _adapter.stopScan(generation);

  @override
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  }) => _adapter.createConnection(
    generation: generation,
    scanGeneration: scanGeneration,
    peripheral: peripheral,
    initializationCutoff: initializationCutoff,
    evidenceCutoff: evidenceCutoff,
  );
}

final class FakeBleRequest {
  FakeBleRequest(this.call);

  final MethodCall call;
  final _result = Completer<ByteData?>();

  void reply([Object? value]) =>
      _result.complete(FakeBleBackend._codec.encodeSuccessEnvelope(value));

  void fail(String code, {String? message, Object? details}) =>
      _result.complete(
        FakeBleBackend._codec.encodeErrorEnvelope(
          code: code,
          message: message,
          details: details,
        ),
      );
}

final class _FakeNativeMessenger extends BinaryMessenger {
  final requests = Queue<FakeBleRequest>();
  Completer<FakeBleRequest>? _next;
  MessageHandler? _handler;
  int _lastSequence = 0;

  void skipEvent() => _lastSequence++;

  Future<FakeBleRequest> nextRequest() async {
    if (requests.isNotEmpty) return requests.removeFirst();
    if (_next != null) {
      throw StateError('A request observer is already waiting.');
    }
    final next = _next = Completer<FakeBleRequest>();
    return next.future;
  }

  @override
  Future<ByteData?> send(String channel, ByteData? message) {
    if (channel != FakeBleBackend._channelName || message == null) {
      return Future.value();
    }
    final request = FakeBleRequest(
      FakeBleBackend._codec.decodeMethodCall(message),
    );
    final observer = _next;
    if (observer != null) {
      _next = null;
      observer.complete(request);
    } else {
      requests.add(request);
    }
    return request._result.future;
  }

  Future<void> emit(Map<String, Object?> fields) async {
    final handler = _handler;
    if (handler == null) {
      throw StateError('No BLE event observer is registered.');
    }
    final message = FakeBleBackend._codec.encodeMethodCall(
      MethodCall('event', {
        'version': 1,
        if (!fields.containsKey('sequence')) 'sequence': ++_lastSequence,
        ...fields,
      }),
    );
    final reply = await handler(message);
    if (reply == null) throw StateError('No BLE event reply was returned.');
    FakeBleBackend._codec.decodeEnvelope(reply);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    if (channel != FakeBleBackend._channelName) {
      throw StateError('Unknown BLE channel.');
    }
    _handler = handler;
  }

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) async {
    if (channel != FakeBleBackend._channelName) {
      throw StateError('Unknown BLE channel.');
    }
    final reply = await _handler?.call(data);
    callback?.call(reply);
  }
}
