part of 'darwin_ble_backend.dart';

// Counterpart: MeshchanBleChannel.swift in the controlled Darwin derivative.
// The channel carries versioned maps and only allow-listed errors.
const _wireVersion = 1;
const _protocolFailure = BleBackendException(BleFailure.protocol);

Map<Object?, Object?> _fields(Object? value) {
  if (value is! Map<Object?, Object?> ||
      value.keys.any((key) => key is! String)) {
    throw _protocolFailure;
  }
  return value;
}

List<Object?> _list(Object? value) {
  if (value is List<Object?>) return value;
  throw _protocolFailure;
}

String _string(Object? value) {
  if (value is String) return value;
  throw _protocolFailure;
}

final _peerUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

String _decodePeerIdentity(Object? value) {
  final uuid = _string(value).toLowerCase();
  if (uuid.length != 36 || !_peerUuid.hasMatch(uuid)) throw _protocolFailure;
  return uuid;
}

bool _boolean(Object? value) {
  if (value is bool) return value;
  throw _protocolFailure;
}

int _integer(Object? value) {
  if (value is int) return value;
  throw _protocolFailure;
}

int _positive(Object? value) {
  final integer = _integer(value);
  if (integer > 0) return integer;
  throw _protocolFailure;
}

int _nonnegative(Object? value) {
  final integer = _integer(value);
  if (integer >= 0) return integer;
  throw _protocolFailure;
}

Uint8List _bytes(Object? value) {
  if (value is Uint8List) return value;
  throw _protocolFailure;
}

T? _optional<T>(Object? value, T Function(Object?) decode) =>
    value == null ? null : decode(value);

T _decodeEnum<T extends Enum>(List<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw _protocolFailure;
}

BleFailure _safeMethodFailure(String code) {
  for (final failure in BleFailure.values) {
    if (failure.name == code) return failure;
  }
  return BleFailure.operationFailed;
}

void _decodeVoid(Object? value) {
  if (value != null) throw _protocolFailure;
}

({BleFailure? rejected, (int, int)? fence}) _decodeConnectionReceipt(
  Object? value,
  int generation, {
  required bool requireFence,
}) {
  if (value == null && !requireFence) return (rejected: null, fence: null);
  final fields = _fields(value);
  _checkVersion(fields);
  if (_positive(fields['generation']) != generation) throw _protocolFailure;
  if (fields.containsKey('rejected')) {
    return (
      rejected: _decodeEnum(BleFailure.values, fields['rejected']),
      fence: null,
    );
  }
  return (
    rejected: null,
    fence: (
      _positive(fields['dispatchToken']),
      _positive(fields['fenceDispatchAddress']),
    ),
  );
}

void _checkVersion(Map<Object?, Object?> fields) {
  if (_integer(fields['version']) != _wireVersion) throw _protocolFailure;
}

BleAdapterState _decodeState(Object? value) =>
    _decodeEnum(BleAdapterState.values, value);

BleAuthorization _decodeAuthorization(Object? value) =>
    _decodeEnum(BleAuthorization.values, value);

BleRelease _decodeRelease(Object? value) =>
    _decodeEnum(BleRelease.values, value);

BleFailure? _decodeEventError(Object? value) =>
    _optional(value, (name) => _decodeEnum(BleFailure.values, name));

BleBackendSnapshot _decodeSnapshot(Object? value) {
  final fields = _fields(value);
  _checkVersion(fields);
  return BleBackendSnapshot(
    state: _decodeState(fields['state']),
    authorization: _decodeAuthorization(fields['authorization']),
    centralAllocations: _nonnegative(fields['centralAllocations']),
    peripheralAllocations: _nonnegative(fields['peripheralAllocations']),
  );
}

BleScanStop _decodeScanStop(Map<Object?, Object?> fields) => BleScanStop(
  stopped: _boolean(fields['stopped']),
  observerSettled: _boolean(fields['observerSettled']),
);

List<BleGattService> _decodeServices(Object? value, int generation) =>
    List.unmodifiable(
      _list(value).map((value) {
        final service = _fields(value);
        final id = _positive(service['instance']);
        return BleGattService(
          instance: id,
          uuid: _string(service['uuid']),
          characteristics: _list(service['characteristics']).map((value) {
            final characteristic = _fields(value);
            return BleGattCharacteristic(
              generation: generation,
              service: id,
              instance: _positive(characteristic['instance']),
              uuid: _string(characteristic['uuid']),
              properties: _nonnegative(characteristic['properties']),
              notifying: _boolean(characteristic['notifying']),
            );
          }),
        );
      }),
    );

BleEvent _decodeEvent(Map<Object?, Object?> fields, int sequence) {
  switch (fields['type']) {
    case 'adapter':
      return BleAdapterChanged(
        sequence,
        _decodeState(fields['state']),
        _decodeAuthorization(fields['authorization']),
      );
    case 'discovery':
      return BleDiscovery(
        sequence,
        generation: _positive(fields['generation']),
        peripheral: _positive(fields['peripheral']),
        name: _optional(fields['name'], _string),
        rssi: _optional(fields['rssi'], _integer),
        peerIdentity: _optional(fields['peerIdentity'], _decodePeerIdentity),
      );
    case 'scanStopped':
      return BleScanStopped(
        sequence,
        _positive(fields['generation']),
        _decodeScanStop(fields),
      );
  }
  final generation = _positive(fields['generation']);
  final peripheral = _positive(fields['peripheral']);
  switch (fields['type']) {
    case 'connected':
      return BleConnected(
        sequence,
        generation: generation,
        peripheral: peripheral,
      );
    case 'terminal':
      return BleTerminal(
        sequence,
        generation: generation,
        peripheral: peripheral,
        reason: _decodeEnum(BleTerminalReason.values, fields['reason']),
        localRequested: _boolean(fields['localRequested']),
        release: _decodeRelease(fields['release']),
        error: _decodeEventError(fields['error']),
      );
    case 'notification':
      final notifying = _boolean(fields['notifying']);
      final bytes = _optional(fields['bytes'], _bytes);
      final error = _decodeEventError(fields['error']);
      if (notifying && bytes == null && error == null) throw _protocolFailure;
      return BleNotification(
        sequence,
        generation: generation,
        peripheral: peripheral,
        service: _positive(fields['service']),
        characteristic: _positive(fields['characteristic']),
        notifying: notifying,
        bytes: bytes,
        error: error,
      );
    case 'notifyState':
      return BleNotifyState(
        sequence,
        generation: generation,
        peripheral: peripheral,
        service: _positive(fields['service']),
        characteristic: _positive(fields['characteristic']),
        notifying: _boolean(fields['notifying']),
        error: _decodeEventError(fields['error']),
      );
    case 'servicesInvalidated':
      return BleServicesInvalidated(
        sequence,
        generation: generation,
        peripheral: peripheral,
        services: _list(fields['services']).map(_positive),
      );
    case 'writeSubmission':
      return BleWriteSubmissionChanged(
        sequence,
        generation: generation,
        peripheral: peripheral,
        operation: _positive(fields['operation']),
        submission: _decodeEnum(
          BleWriteSubmission.values,
          fields['submission'],
        ),
      );
    default:
      throw _protocolFailure;
  }
}
