import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import 'ble_bridge_process.dart';
import 'device_scenario.dart' show require;

const fixtureSendChannel = 17;
const fixtureReceiveChannel = 29;
const fixtureRoute = 0x42;
const fixturePath = [0xbe, 0x91, 0xdc, 0x4f];
const fixtureLocalTestId = 0x9b5938af;
const fixturePeerTestId = 0xd78f3b2e;
const fixturePingHex = '00f9e3a8b7c1fe';
const fixturePingBytes = [0x00, 0xf9, 0xe3, 0xa8, 0xb7, 0xc1, 0xfe];
const fixtureResponderBytes = [0x00, 0xff, 0x8c, 0xa7, 0xe1, 0xb3, 0x9d];
const fixtureNonce = [
  0xb6,
  0x4c,
  0xe1,
  0xa5,
  0x3a,
  0x9c,
  0xa4,
  0xf1,
  0x08,
  0x66,
  0x5f,
  0xc6,
  0x9f,
  0x3d,
  0xf2,
  0xc0,
];

ProfileContent recordedPreset(DiagnosticOperation operation) {
  final route = ProfileRoute(routeDescriptor: fixtureRoute, path: fixturePath);
  const budgets = ProfileBudgets(
    taskTimeoutSeconds: 8,
    requestTimeoutSeconds: 2,
    initializationTimeoutSeconds: 4,
  );
  const endpoints = ProfileTestEndpoints(
    localTestId: fixtureLocalTestId,
    peerTestId: fixturePeerTestId,
  );
  return switch (operation) {
    DiagnosticOperation.ping => ProfileContent(
      name: 'BLE fixture Ping',
      parameters: PingProfileParameters(
        budgets: budgets,
        sendChannelIndex: fixtureSendChannel,
        receiveChannelIndex: fixtureReceiveChannel,
        route: route,
        endpoints: endpoints,
        responseTimeoutSeconds: 1,
        maxEntries: 16,
      ),
    ),
    DiagnosticOperation.respond => ProfileContent(
      name: 'BLE fixture Responder',
      parameters: RespondProfileParameters(
        budgets: budgets,
        sendChannelIndex: fixtureSendChannel,
        receiveChannelIndex: fixtureReceiveChannel,
        route: route,
        endpoints: endpoints,
        listenDurationSeconds: 2,
        maxEntries: 16,
        maxResponses: 1,
      ),
    ),
    _ => throw ArgumentError('Fixture presets require Ping or Responder.'),
  };
}

enum RecordedPeerMode {
  check,
  ping,
  respond,
  wrongPong,
  noPong,
  earlyPong,
  truncatedPong,
  emptyResponder,
  truncatedPing,
  holdPingWrite,
  holdResponderInbox,
}

CompanionFixtureBackend recordedBackend(
  Directory directory,
  BleRecordedPeer peer,
) => CompanionFixtureBackend(directory, onTaskCommand: peer.command);

/// Independent synthetic endpoint behind the production GATT broker. The peer
/// can observe only outbound frames and sends only BLE notifications.
final class BleRecordedPeer {
  BleRecordedPeer(Iterable<RecordedPeerMode> modes, {this.report})
    : _modes = List.unmodifiable(modes);
  final void Function(Map<String, Object?>)? report;
  final List<RecordedPeerMode> _modes;
  final _attempts = <CompanionFixtureConnection, RecordedPeerAttempt>{};
  final receipts = <Map<String, Object?>>[];

  Iterable<RecordedPeerAttempt> get attempts => _attempts.values;
  Iterable<List<int>> get privateBytes => [
    fixturePath,
    fixturePingBytes,
    fixtureResponderBytes,
    fixtureNonce,
    for (final attempt in attempts) ...attempt._observedBytes,
  ];

  Future<void> command(
    CompanionFixtureConnection connection,
    Uint8List bytes,
  ) async {
    final ordinal = connection.backend.attempts.indexOf(connection);
    require(ordinal >= 0 && ordinal < _modes.length, 'Expected peer attempt');
    final attempt = _attempts.putIfAbsent(
      connection,
      () => RecordedPeerAttempt(connection, _modes[ordinal], (fact) {
        receipts.add(fact);
        report?.call(fact);
      }),
    );
    await attempt._command(bytes);
  }
}

final class RecordedPeerAttempt {
  RecordedPeerAttempt(this.connection, this.mode, this._report);
  final CompanionFixtureConnection connection;
  final RecordedPeerMode mode;
  final void Function(Map<String, Object?>) _report;
  final _inbox = Queue<Uint8List>();
  final _observedBytes = <List<int>>[];
  MeshchanDiagnosticMessage? _incomingPing;
  int reads = 0;
  int receivedPing = 0;
  int receivedPong = 0;
  int queuedReplies = 0;

  void _emit(Uint8List frame) {
    _observedBytes.add(frame);
    connection.notifyTaskFrame(frame);
  }

  Uint8List _frame(
    MeshchanDiagnosticMessage message, {
    int channel = fixtureReceiveChannel,
  }) {
    final payload = encodeDiagnosticPayload(message);
    _observedBytes.add(payload);
    return Uint8List.fromList([
      0x1b,
      0,
      0,
      0,
      channel,
      0xff,
      0xff,
      0xff,
      payload.length,
      ...payload,
    ]);
  }

  void _returnData(
    MeshchanDiagnosticMessage message, {
    int channel = fixtureReceiveChannel,
  }) {
    _inbox.add(_frame(message, channel: channel));
    queuedReplies++;
  }

  void _next() {
    reads++;
    if (reads == 1) {
      _report({'mode': mode.name, 'event': 'receiveReady'});
      if (mode == RecordedPeerMode.respond ||
          mode == RecordedPeerMode.truncatedPing) {
        final ping = _incomingPing = MeshchanDiagnosticMessage(
          kind: DiagnosticKind.ping,
          runNonce: Uint8List.fromList(fixtureNonce),
          requestId: 0xc837e752,
          senderTestId: fixturePeerTestId,
          targetTestId: fixtureLocalTestId,
          content: Uint8List.fromList(fixtureResponderBytes),
        );
        if (mode == RecordedPeerMode.respond) {
          // Deliver unrelated traffic first, then a targeted Ping and a duplicate.
          _returnData(ping, channel: fixtureReceiveChannel + 1);
          _returnData(ping);
          _returnData(ping);
        } else {
          final complete = _frame(ping);
          _inbox.add(Uint8List.sublistView(complete, 0, complete.length - 1));
        }
      }
    }
    _emit(_inbox.isEmpty ? Uint8List.fromList([0x0a]) : _inbox.removeFirst());
  }

  Future<void> _command(Uint8List bytes) async {
    if (bytes[0] == 0x0a) {
      require(bytes.length == 1, 'Expected one complete queue read command');
      if (mode == RecordedPeerMode.holdResponderInbox) {
        require(++reads == 1, 'Held Responder waits for one inbox reply');
        _report({'mode': mode.name, 'event': 'inboxHeld'});
        return;
      }
      _next();
      return;
    }
    require(bytes[0] == 0x3e, 'Expected channel-data send');
    _observedBytes.add(bytes);
    final route = bytes[2];
    final pathBytes = route == 0xff ? 0 : (route & 0x3f) * ((route >> 6) + 1);
    final typeOffset = 3 + pathBytes;
    require(
      bytes.length >= typeOffset + 2 &&
          bytes[1] == fixtureSendChannel &&
          route == fixtureRoute &&
          _equalBytes(bytes.sublist(3, typeOffset), fixturePath) &&
          ByteData.sublistView(bytes).getUint16(typeOffset, Endian.little) ==
              diagnosticDataType,
      'Peer independently confirmed send channel, descriptor, path and data type',
    );
    final message = decodeDiagnosticPayload(
      Uint8List.sublistView(bytes, typeOffset + 2),
    ).message;
    require(message != null, 'Peer independently decoded application bytes');
    _observedBytes.add(message!.runNonce);
    require(
      message.senderTestId == fixtureLocalTestId &&
          message.targetTestId == fixturePeerTestId,
      'Peer independently confirmed endpoint IDs',
    );

    if (message.kind == DiagnosticKind.pong) {
      final original = _incomingPing;
      require(
        mode == RecordedPeerMode.respond && original != null,
        'Peer expected a Pong after its own Ping',
      );
      require(
        message.requestId == original!.requestId &&
            message.senderTestId == original.targetTestId &&
            message.targetTestId == original.senderTestId &&
            _equalBytes(message.runNonce, original.runNonce) &&
            _equalBytes(message.content, original.content),
        'Peer independently confirmed reply correlation and every content byte',
      );
      require(
        ++receivedPong == 1,
        'Exactly one Pong reached the synthetic endpoint',
      );
      _report({
        'mode': mode.name,
        'event': 'pongDecoded',
        'channel': bytes[1],
        'routeDescriptor': route,
        'pathLength': pathBytes,
        'requestIdMatched': true,
        'nonceMatched': true,
        'endpointsMatched': true,
        'contentMatched': true,
        'contentLength': message.content.length,
      });
      _emit(Uint8List.fromList([0x00]));
      return;
    }

    require(
      const {
        RecordedPeerMode.ping,
        RecordedPeerMode.wrongPong,
        RecordedPeerMode.noPong,
        RecordedPeerMode.earlyPong,
        RecordedPeerMode.truncatedPong,
        RecordedPeerMode.holdPingWrite,
      }.contains(mode),
      'Peer expected a Ping',
    );
    require(
      ++receivedPing == 1 &&
          message.requestId == 1 &&
          _equalBytes(message.content, fixturePingBytes),
      'Peer independently confirmed exact Ping request and every content byte',
    );
    _report({
      'mode': mode.name,
      'event': 'pingDecoded',
      'channel': bytes[1],
      'routeDescriptor': route,
      'pathLength': pathBytes,
      'requestId': message.requestId,
      'nonceLength': message.runNonce.length,
      'endpointsMatched': true,
      'contentMatched': true,
      'contentLength': message.content.length,
    });

    MeshchanDiagnosticMessage pong({
      Uint8List? nonce,
      int? sender,
      Uint8List? content,
    }) => MeshchanDiagnosticMessage(
      kind: DiagnosticKind.pong,
      runNonce: nonce ?? message.runNonce,
      requestId: message.requestId,
      senderTestId: sender ?? message.targetTestId,
      targetTestId: message.senderTestId,
      content: content ?? message.content,
    );
    if (mode == RecordedPeerMode.holdPingWrite) {
      _returnData(pong());
      // Retain the actual reply at the peer and leave the native call pending.
      await connection.holdTaskWriteUntilRelease();
      return;
    }
    if (mode == RecordedPeerMode.earlyPong) {
      // Unsolicited channel delivery while the native write call is held.
      _emit(_frame(pong()));
      await connection.holdTaskWriteUntilRelease();
      return;
    }

    _emit(Uint8List.fromList([0x00]));
    switch (mode) {
      case RecordedPeerMode.ping:
        _returnData(pong());
      case RecordedPeerMode.wrongPong:
        _returnData(pong(), channel: fixtureReceiveChannel + 1);
        _returnData(
          pong(nonce: Uint8List.fromList(message.runNonce)..[15] ^= 0xff),
        );
        _returnData(pong(sender: fixturePeerTestId - 1));
        _returnData(
          pong(
            content: Uint8List.fromList(message.content)
              ..[message.content.length - 1] ^= 0xff,
          ),
        );
      case RecordedPeerMode.truncatedPong:
        final complete = _frame(pong());
        _inbox.add(Uint8List.sublistView(complete, 0, complete.length - 1));
      default:
        break;
    }
    if (_inbox.isNotEmpty) _emit(Uint8List.fromList([0x83]));
  }
}

bool _equalBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
