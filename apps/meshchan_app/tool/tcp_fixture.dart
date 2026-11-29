import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';

import '../../../packages/meshcore_link/test/support/tcp_loopback.dart';

export '../../../packages/meshcore_link/test/support/tcp_loopback.dart'
    show LoopbackPeer, OwnedTcpLoopback;

const tcpWatchdog = Duration(seconds: 12);
const tcpFixtureNode = 'Loopback fixture node';
const tcpFixtureContent = [0, 0x3c, 0x3e, 0xff];

void requireTcpFact(bool observed, String description) {
  if (!observed) throw StateError(description);
}

bool _sameBytes(List<int> actual, List<int> expected) {
  if (actual.length != expected.length) return false;
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) return false;
  }
  return true;
}

/// Drives the App's normal framed TCP protocol from an independently owned
/// listener. These requests and replies are synthetic local fixture traffic.
final class AppTcpPeer {
  AppTcpPeer(this.peer);

  final LoopbackPeer peer;

  Future<void> _expect(List<int> content) async {
    final received = await peer.nextFrame().timeout(tcpWatchdog);
    requireTcpFact(
      _sameBytes(received, content),
      'Unexpected fixture command: ${received.first} instead of ${content.first}',
    );
  }

  Future<void> reply(List<int> frame) => peer.reply(frame).timeout(tcpWatchdog);

  Future<void> expectQuery() => _expect([0x16, 3]);

  Future<void> initialize({bool notifyInbox = false}) async {
    await expectQuery();
    final device = Uint8List(82)..setRange(0, 4, [0x0d, 14, 25, 8]);
    device.setRange(20, 33, utf8.encode('Fixture Model'));
    device.setRange(60, 66, utf8.encode('2B.4.0'));
    await reply(device);
    await _expect([1, ...List.filled(7, 0), ...utf8.encode('Meshchan')]);
    final self = [
      0x05,
      1,
      0xfc,
      22,
      ...List.filled(32, 0xab),
      ...List.filled(12, 0),
      0x95,
      0x44,
      0x0d,
      0,
      0x90,
      0xd0,
      3,
      0,
      11,
      7,
      ...utf8.encode(tcpFixtureNode),
    ];
    await peer
        .write([
          if (notifyInbox) ...deviceWire([0x83]),
          ...deviceWire(self),
        ])
        .timeout(tcpWatchdog);
  }

  Future<MeshchanDiagnosticMessage> readPing({List<int>? content}) async {
    await _expect([0x0a]);
    await reply([0x0a]); // Initial inbox read finds no entry.
    final frame = await peer.nextFrame().timeout(tcpWatchdog);
    requireTcpFact(frame.length > 5, 'Missing PING command payload');
    final ping = decodeDiagnosticPayload(Uint8List.sublistView(frame, 5))
        .message;
    requireTcpFact(
      ping != null &&
          ping.kind == DiagnosticKind.ping &&
          ping.senderTestId == 1 &&
          ping.targetTestId == 2 &&
          (content == null || _sameBytes(ping.content, content)) &&
          _sameBytes(frame, _send(Uint8List.sublistView(frame, 5))),
      'Unexpected synthetic PING command',
    );
    return ping!;
  }

  Future<void> sendPong(MeshchanDiagnosticMessage ping) =>
      reply(_entry(_pong(ping)));

  Future<void> expectResponse() async {
    final ping = MeshchanDiagnosticMessage(
      kind: DiagnosticKind.ping,
      runNonce: Uint8List.fromList(List.filled(16, 0xa5)),
      requestId: 3,
      senderTestId: 2,
      targetTestId: 1,
      content: Uint8List.fromList(tcpFixtureContent),
    );
    await _expect([0x0a]);
    await peer
        .write([
          ...deviceWire([0x0a]),
          ...deviceWire([0x83]),
        ])
        .timeout(tcpWatchdog);
    await _expect([0x0a]);
    await reply(_entry(encodeDiagnosticPayload(ping)));
    await _expect(_send(_pong(ping)));
  }

  Future<void> expectEof(
    List<int> opcodes, {
    Duration watchdog = tcpWatchdog,
  }) async {
    await peer.disconnected.timeout(watchdog);
    requireTcpFact(
      _sameBytes(
        peer.receivedFrames.map((frame) => frame.first).toList(),
        opcodes,
      ),
      'Unexpected extra command, missing command, or retry',
    );
  }

  static List<int> _entry(Uint8List payload) => [
    0x1b,
    0,
    0,
    0,
    2,
    0xff,
    diagnosticDataType & 0xff,
    diagnosticDataType >> 8,
    payload.length,
    ...payload,
  ];

  static Uint8List _send(Uint8List payload) => encodeSendChannelData(
    channelIndex: 3,
    dataType: diagnosticDataType,
    routeDescriptor: 0xff,
    path: Uint8List(0),
    payload: payload,
  );

  static Uint8List _pong(MeshchanDiagnosticMessage ping) =>
      encodeDiagnosticPayload(
        MeshchanDiagnosticMessage(
          kind: DiagnosticKind.pong,
          runNonce: ping.runNonce,
          requestId: ping.requestId,
          senderTestId: ping.targetTestId,
          targetTestId: ping.senderTestId,
          content: ping.content,
        ),
      );
}
