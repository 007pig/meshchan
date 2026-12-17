// Standalone guest loopback peer for the ordinary signed desktop App.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tcp_fixture.dart';

Future<void> main() async {
  final listener = await OwnedTcpLoopback.bind();
  var eof = 0;
  void report(String stage) => stdout.writeln(
    jsonEncode({'stage': stage, 'accepted': listener.peers.length, 'eof': eof}),
  );

  try {
    // Keep the endpoint separate from the generic event stream.
    File('endpoint').createSync(exclusive: true);
    File('endpoint').writeAsStringSync(listener.target.port.toString());
    report('ready');
    for (final operation in ['check', 'ping']) {
      final peer = AppTcpPeer(
        await listener.accept().timeout(const Duration(minutes: 25)),
      );
      report(operation);
      requireTcpFact(
        File('allow-$operation').existsSync() &&
            listener.peers.length == eof + 1,
        'Unexpected connection',
      );
      await peer.initialize(notifyInbox: operation == 'check');
      if (operation == 'ping') {
        final ping = await peer.readPing(content: tcpFixtureContent);
        await peer.sendPong(ping);
        report('matched');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await peer.reply([0]);
      }
      await peer.expectEof([
        0x16,
        1,
        if (operation == 'ping') ...[10, 62],
      ]);
      eof++;
      report('closed');
    }
    await listener.close();
    requireTcpFact(listener.peers.length == 2, 'Extra connection');
    report('complete');
  } on Object {
    report('failed');
    exitCode = 1;
  } finally {
    await listener.close();
  }
}
