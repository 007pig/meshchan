import 'dart:convert';
import 'dart:io';

import 'tcp_fixture.dart';

/// Test-only loopback server for the signed App's ordinary Device form.
Future<void> main(List<String> plan) async {
  if (plan.isEmpty ||
      plan.any(
        (step) => !{'check', 'ping', 'respond', 'hold'}.contains(step),
      )) {
    stderr.writeln('Usage: tcp_fixture_server <check|ping|respond|hold>...');
    exitCode = 64;
    return;
  }
  const interactionWatchdog = Duration(minutes: 5);
  final listener = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
  try {
    await _emit({
      'ready': true,
      'host': listener.target.host,
      'port': listener.target.port,
    });
    for (final step in plan) {
      final socket = await listener.accept().timeout(interactionWatchdog);
      final peer = AppTcpPeer(socket);
      await _emit({'accepted': step, 'connection': listener.peers.length});
      switch (step) {
        case 'check':
          await peer.initialize(notifyInbox: true);
          await peer.expectEof([0x16, 1]);
        case 'ping':
          await peer.initialize();
          final ping = await peer.readPing();
          await peer.sendPong(ping);
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await peer.reply([0]);
          await peer.expectEof([0x16, 1, 0x0a, 0x3e]);
        case 'respond':
          await peer.initialize();
          await peer.expectResponse();
          await peer.reply([0]);
          await peer.expectEof([0x16, 1, 0x0a, 0x0a, 0x3e]);
        case 'hold':
          await peer.expectQuery();
          await _emit({'held': true, 'connection': listener.peers.length});
          await peer.expectEof([0x16], watchdog: interactionWatchdog);
      }
      await _emit({
        'clientEof': true,
        'connection': listener.peers.length,
        'operation': step,
        'opcodes': socket.receivedFrames.map((frame) => frame.first).toList(),
      });
      await socket.close().timeout(tcpWatchdog);
    }
  } finally {
    await listener.close().timeout(tcpWatchdog);
  }
}

Future<void> _emit(Map<String, Object> fact) async {
  stdout.writeln(jsonEncode(fact));
  await stdout.flush().timeout(tcpWatchdog);
}
