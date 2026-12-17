import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show TcpTarget;

import 'tcp_fixture.dart';

const _name = 'Interop endpoint A';
const _deadline = Duration(minutes: 2);

// Private replies go only to the fixture coordinator, never a product log.
Future<void> _emit(Map<String, Object?> value) async {
  stdout.writeln(jsonEncode(value));
  await stdout.flush().timeout(tcpWatchdog);
}

Future<({int ping, int eof})> _servePing(OwnedTcpLoopback listener) async {
  final peer = AppTcpPeer(await listener.accept());
  await peer.initialize();
  final ping = await peer.readPing(content: tcpFixtureContent);
  requireTcpFact(
    ping.runNonce.length == 16 && ping.requestId == 1,
    'Expected the initial request with a full nonce',
  );
  // Echo the received nonce, request ID and content, swapping test IDs.
  await peer.sendPong(ping);
  await peer.reply([0]);
  await peer.expectEof([0x16, 1, 0x0a, 0x3e]);
  return (ping: 1, eof: 1);
}

Future<void> _listen() async {
  final a = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
  OwnedTcpLoopback? b;
  try {
    b = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
    requireTcpFact(a.target != b.target, 'Distinct listening endpoints');
    final response = _servePing(b);
    response.ignore(); // Rejoin after the CLI has closed, or dispose on abort.
    await _emit({'event': 'ready', 'a': a.target.port, 'b': b.target.port});
    await for (final line
        in stdin
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(_deadline)) {
      requireTcpFact(
        line == 'counts' || line == 'stop',
        'Invalid listener request',
      );
      final observed = b.peers.isEmpty
          ? (ping: 0, eof: 0)
          : await response.timeout(tcpWatchdog);
      requireTcpFact(
        a.peers.isEmpty && b.peers.length <= 1,
        'Unexpected TCP connection',
      );
      await _emit({
        'event': 'counts',
        'a': a.peers.length,
        'b': b.peers.length,
        'ping': observed.ping,
        'eof': observed.eof,
      });
      if (line == 'stop') return;
    }
  } finally {
    await Future.wait([a.close(), if (b != null) b.close()])
        .timeout(tcpWatchdog);
  }
}

Future<List<DiagnosticRun>> readInteropHistory(
  RuntimeController runtime,
) async {
  final page = (await runtime.historyRequest(
    const QueryHistory(HistorySelection()),
  ) as HistoryPageValue).page;
  requireTcpFact(page.nextCursor == null, 'Incomplete History fixture');
  final runs = <DiagnosticRun>[];
  for (final row in page.items) {
    final detail = (await runtime.historyRequest(
      ReadHistory(row.runId.value),
    ) as HistoryRunValue).run;
    requireTcpFact(
      detail.runId == row.runId &&
          detail.profileId == row.profileId &&
          detail.recordState == DiagnosticRecordState.settled,
      'App History page and detail disagree',
    );
    runs.add(detail);
  }
  return runs;
}

void _offline(ConnectionSession session) {
  requireTcpFact(
    session.target == null && session.source == null,
    'Unexpected active selection',
  );
}

Future<void> _read(RuntimeController runtime, List<String> args) async {
  final mode = args.first;
  final session = runtime.connections;
  await session.restore();
  final page = await session.list();
  final last = (await session.lastUsed()).id;
  _offline(session);
  requireTcpFact(page.nextCursor == null, 'Incomplete Device list');
  if (mode == 'pending' || mode == 'inspect') {
    final candidate = session.candidate;
    requireTcpFact(
      candidate != null &&
          session.phase == ConnectionPhase.pending &&
          candidate.id == last &&
          page.items.single.id == last,
      'Only the last-used candidate may be restored',
    );
    if (mode == 'pending') {
      for (final row in [candidate!, page.items.single]) {
        final content = row.content;
        requireTcpFact(
          row.id.value == args[3] &&
              content is TcpConnectionContent &&
              content.name == _name &&
              content.host == InternetAddress.loopbackIPv4.address &&
              content.port == int.parse(args[2]),
          'Restored and listed endpoint must match the saved record',
        );
      }
    }
  } else {
    requireTcpFact(
      last == null &&
          page.items.isEmpty &&
          session.candidate == null &&
          session.phase == ConnectionPhase.manual,
      'Migration created a selection',
    );
  }
  if (mode == 'save') {
    final endpoint = TcpTarget(
      host: InternetAddress.loopbackIPv4.address,
      port: int.parse(args[2]),
    );
    final row = await session.save(
      TcpConnectionContent(
        name: _name,
        host: endpoint.host,
        port: endpoint.port,
      ),
    );
    _offline(session);
    requireTcpFact(
      (await session.lastUsed()).id == null,
      'Save changed the pointer',
    );
    await session.read(row.id);
    _offline(session);
    requireTcpFact(
      (await session.lastUsed()).id == null &&
          session.phase == ConnectionPhase.pending,
      'Open selected a target',
    );
    await session.confirmTcp();
    requireTcpFact(
      session.phase == ConnectionPhase.confirmed &&
          session.target == endpoint &&
          session.source?.id == row.id &&
          (await session.lastUsed()).id == row.id &&
          (await session.list()).items.single.id == row.id,
      'Explicit confirmation did not publish the saved endpoint',
    );
  }

  final target = session.target,
      source = session.source,
      candidate = session.candidate;
  final phase = session.phase;
  final offline = await runtime.refresh();
  final profiles = await runtime.listProfiles();
  final history = await readInteropHistory(runtime);
  requireTcpFact(
    offline.nextCursor == null &&
        profiles.nextCursor == null &&
        session.target == target &&
        session.source == source &&
        session.candidate == candidate &&
        session.phase == phase &&
        (await session.lastUsed()).id == candidate?.id &&
        runtime.snapshot.operation == null &&
        runtime.snapshot.deviceCheck == null &&
        runtime.snapshot.gate == DeviceGateState.free &&
        runtime.snapshot.owner == OwnerFact.held,
    'Incomplete read or unexpected change to the session',
  );
  await _emit({
    'event': 'ready',
    'drafts': [
      for (final d in offline.drafts)
        {'id': d.id, 'title': d.title, 'body': d.body, 'revision': d.revision},
    ],
    'profiles': [
      for (final p in profiles.items)
        {'id': p.id.value, 'name': p.name, 'portHint': p.portHint},
    ],
    'defaultProfileId': offline.defaultProfileId,
    'historyLimit': offline.historyLimit,
    'history': [
      for (final run in history)
        {'runId': run.runId.value, 'profileId': run.profileId?.value},
    ],
    'savedId': candidate?.id.value,
    'phase': phase.name,
  });
}

Future<void> main(List<String> args) async {
  if (args.length == 1 && args.first == 'listen') return _listen();
  const lengths = {
    'hold': 2,
    'busy': 2,
    'read': 2,
    'save': 3,
    'pending': 4,
    'inspect': 2,
  };
  if (args.length < 2 ||
      args.length != lengths[args.first] ||
      !args[1].startsWith('/') ||
      Directory(args[1]).resolveSymbolicLinksSync() != args[1] ||
      FileSystemEntity.typeSync(
            '${args[1]}/meshchan.sqlite',
            followLinks: false,
          ) !=
          FileSystemEntityType.file) {
    throw StateError('Expected an existing interop database');
  }
  final runtime = RuntimeController(
    resolveDirectory: () async => args[1],
    deadline: tcpWatchdog,
  );
  final busy = args.first == 'busy';
  late final RuntimeSnapshot opened;
  late final ShutdownOutcome close;
  try {
    await runtime.start().timeout(tcpWatchdog);
    opened = runtime.snapshot;
    if (busy) {
      requireTcpFact(
        opened.error?.core == CoreErrorCode.dataDirectoryBusy &&
            opened.owner == OwnerFact.none &&
            !runtime.ordinaryAdmissionOpen &&
            runtime.connections.candidate == null,
        'Expected busy startup without ownership or admission',
      );
      _offline(runtime.connections);
    } else {
      requireTcpFact(
        opened.owner == OwnerFact.held && runtime.ordinaryAdmissionOpen,
        'App failed to acquire storage',
      );
      await _read(runtime, args).timeout(tcpWatchdog);
      if (args.first == 'hold') await stdin.first.timeout(_deadline);
    }
  } finally {
    close = await runtime.shutdown().timeout(tcpWatchdog);
  }
  requireTcpFact(
    close.canExit &&
        close.resourcesReleased &&
        close.workerExited &&
        runtime.snapshot.owner ==
            (busy ? OwnerFact.none : OwnerFact.released) &&
        runtime.pendingCount == 0 &&
        runtime.openPortCount == 0,
    'Incomplete App shutdown',
  );
  await _emit(
    busy
        ? {
            'event': 'busy',
            'code': opened.error!.code,
            'owner': opened.owner.name,
          }
        : {
            'event': 'release',
            'canExit': close.canExit,
            'resourcesReleased': close.resourcesReleased,
            'workerExited': close.workerExited,
            'owner': runtime.snapshot.owner.name,
            'pendingCount': runtime.pendingCount,
            'openPortCount': runtime.openPortCount,
          },
  );
}
