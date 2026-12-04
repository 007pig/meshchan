import 'dart:convert';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';

const capacityBundleId = 'org.meshchan.ble.capacity';
const capacityEntrypoint = 'tool/ble_capacity/main.dart';
const capacityDataType = 0xffff;
const scanSeconds = 10;
const selectionSeconds = 15;
const initializationSeconds = 15;
const requestSeconds = 5;
const peerSeconds = 12;
const workSeconds = 60;
const releaseSeconds = 10;

const capacityCases = [
  CapacityCase('tx-173', appStartLength: 173),
  CapacityCase('tx-174', appStartLength: 174),
  CapacityCase('tx-176', appStartLength: 176),
  CapacityCase('rx-short', payloadLength: 24),
  CapacityCase('rx-173', payloadLength: 164),
  CapacityCase('rx-174', payloadLength: 165),
];

final class CapacityCase {
  const CapacityCase(this.id, {this.appStartLength, this.payloadLength});

  final String id;
  final int? appStartLength;
  final int? payloadLength;
  bool get inbound => payloadLength != null;
  String get direction => inbound ? 'rx' : 'tx';
  int get commandCount => inbound ? 3 : 2;

  String appName(String runId) {
    final prefix = 'MC2C4/$runId/$id/';
    final suffix = '/tail-/$id/π✓';
    final length = (appStartLength ?? 61) - 8;
    final fill = length - utf8.encode(prefix + suffix).length;
    return '$prefix${_pattern(fill)}$suffix';
  }

  Uint8List payload(String runId) {
    final prefix = ascii.encode('$runId/$id/');
    final suffix = [0x00, 0xff, 0x40 + capacityCases.indexOf(this)];
    final fill = payloadLength! - prefix.length - suffix.length;
    return Uint8List.fromList([
      ...prefix,
      ...ascii.encode(_pattern(fill)),
      ...suffix,
    ]);
  }

  Uint8List peerCommand(String runId, int peerChannelIndex) =>
      encodeSendChannelData(
        channelIndex: peerChannelIndex,
        dataType: capacityDataType,
        routeDescriptor: 0xff,
        path: Uint8List(0),
        payload: payload(runId),
      );

  List<Uint8List> commands(String runId) => [
    encodeDeviceQuery(appTargetVersion: meshCoreSessionAppTargetVersion),
    encodeAppStart(appName: appName(runId)),
    if (inbound) encodeSyncNextMessage(),
  ];

  ChannelDataResponse validateChannel(
    Uint8List frame,
    String runId,
    int targetChannelIndex,
  ) {
    final response = decodeCompanionResponse(frame);
    if (response is! ChannelDataResponse ||
        response.channelIndex != targetChannelIndex ||
        response.dataType != capacityDataType ||
        response.isDirect ||
        !sameBytes(response.payload, payload(runId))) {
      throw const FormatException(
        'Channel result disagrees with the owned Flood fixture.',
      );
    }
    return response;
  }
}

String _pattern(int length) {
  const alphabet = 'f7t2d9w3gns6h0xk5mqr8abcjv4puz';
  return List.generate(length, (i) => alphabet[i % alphabet.length]).join();
}

bool sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String hexBytes(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Uint8List unhex(Object? value) {
  if (value is! String ||
      !RegExp(r'^(?:[0-9a-f]{2}){1,176}$').hasMatch(value)) {
    throw const FormatException('Invalid bounded lowercase hex.');
  }
  return Uint8List.fromList([
    for (var i = 0; i < value.length; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ]);
}
