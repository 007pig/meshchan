import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshctl/meshctl.dart';
import 'package:test/test.dart';

import '../../../packages/meshcore_link/test/support/tcp_loopback.dart';
import 'session_cli_test.dart' show ControlledSink, deviceInfo, selfInfo;

const _watchdog = Duration(seconds: 12);
const _content = [0, 0x3c, 0x3e, 0xff];
const _rawType = 0x1234;

void main() {
  test('TCP Info uses the default factory and closes after initialization', () {
    return _runOverTcp(['info'], (run, peer) async {
      await _initialize(peer);
      expect(await run.exitCode, 0);
      final info = run.records.single;
      expect(info['command'], 'info');
      expect(info['schemaVersion'], 1);
      _expectSnapshot(info, run.target, closed: true);
      expect(run.error.toString(), isEmpty);
      await _expectOpcodes(peer, [0x16, 1]);
    });
  });

  test('TCP Watch starts its duration at ready and leaves the inbox alone', () {
    final sink = ControlledSink();
    final clock = Stopwatch()..start();
    final ready = Completer<Duration>();
    Duration? ended;
    sink.flushing = () async {
      switch (_records(sink.buffer).last['event']) {
        case 'ready':
          ready.complete(clock.elapsed);
        case 'end':
          ended = clock.elapsed;
      }
    };
    return _runOverTcp(
      ['watch', '--startup-delay=150', '--duration=1', '--verbose'],
      (run, peer) async {
        await _initialize(peer);
        final readyAt = await ready.future.timeout(_watchdog);
        await _reply(peer, [0x83]);
        expect(await run.exitCode, 0);
        expect(
          ended! - readyAt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        final snapshot = run.records.singleWhere((e) => e['event'] == 'ready');
        _expectSnapshot(snapshot, run.target, closed: false);
        expect(
          run.records.singleWhere((e) => e['event'] == 'unassociated_response'),
          containsPair('opcode', 0x83),
        );
        expect(run.records.last, containsPair('event', 'end'));
        expect(run.records.last, containsPair('reason', 'duration'));
        expect(run.records.last, containsPair('cleanup', 'succeeded'));
        for (final event in run.records.where((e) => e['event'] != 'ready')) {
          _expectNoConnection(event);
        }
        expect(run.error.toString(), isNot(contains(run.target.host)));
        await _expectOpcodes(peer, [0x16, 1]);
      },
      output: sink,
    );
  });

  test(
    'TCP initialization ERR stays in the safe verbose failure projection',
    () {
      return _runOverTcp(['info', '--verbose'], (run, peer) async {
        expect(await _next(peer), [0x16, 3]);
        await _reply(peer, [1, 4]);
        expect(await run.exitCode, 69);
        expect(run.records, isEmpty);
        final errors = const LineSplitter().convert(run.error.toString());
        const prefix = 'Error: Session failure: ';
        expect(
          jsonDecode(
            errors
                .singleWhere((line) => line.startsWith(prefix))
                .substring(prefix.length),
          ),
          {
            'kind': 'deviceRejected',
            'stage': 'initializing',
            'commandOpcode': 0x16,
            'expectedResponseOpcode': 0x0d,
            'deviceErrorCode': 4,
            'deviceErrorName': 'bad state',
          },
        );
        expect(run.error.toString(), isNot(contains(run.target.host)));
        expect(run.error.toString(), isNot(contains('${run.target.port}')));
        expect(run.error.toString(), isNot(contains('SocketException')));
        await _expectOpcodes(peer, [0x16]);
      });
    },
  );

  test('TCP Watch reports a peer EOF without publishing a ready snapshot', () {
    return _runOverTcp(['watch', '--verbose'], (run, peer) async {
      expect(await _next(peer), [0x16, 3]);
      await peer.finishOutput().timeout(_watchdog);
      expect(await run.exitCode, 69);
      expect(run.records.where((e) => e['event'] == 'ready'), isEmpty);
      final failure = run.records.singleWhere((e) => e['event'] == 'failure');
      expect(failure['kind'], 'disconnected');
      expect(failure['stage'], 'initializing');
      expect(run.records.last, containsPair('event', 'end'));
      expect(run.records.last, containsPair('reason', 'failure'));
      expect(run.records.last, containsPair('cleanup', 'succeeded'));
      for (final event in run.records) {
        _expectNoConnection(event);
      }
      expect('${run.output}${run.error}', isNot(contains(run.target.host)));
      await _expectOpcodes(peer, [0x16]);
    });
  });

  for (final record in [false, true]) {
    test('TCP Send confirms local acceptance with record=$record', () {
      return _runOverTcp([..._datagram('send'), if (record) '--record'], (
        run,
        peer,
      ) async {
        await _initialize(peer);
        expect(await _next(peer), _send(_content, _rawType));
        expect(run.records, isEmpty);
        await _reply(peer, [0]);
        final finalRecord = await _datagramResult(run, 'send');
        final result = finalRecord['result'] as Map<String, dynamic>;
        expect(result['send'], containsPair('deviceAcceptanceConfirmed', true));
        expect(finalRecord.containsKey('recording'), record);
        if (record) {
          expect(
            finalRecord['recording'],
            containsPair('fullySuccessful', true),
          );
        }
        await _expectOpcodes(peer, [0x16, 1, 0x3e]);
      });
    });

    test('TCP Listen drains a notified inbox with record=$record', () {
      return _runOverTcp(
        [..._datagram('listen'), '--max-entries=1', if (record) '--record'],
        (run, peer) async {
          await _initialize(peer);
          await _notifyEntry(peer, _receive(_content, _rawType));
          await _datagramResult(run, 'listen', expectedRecords: record ? 1 : 2);
          expect(run.records.map((event) => event['event']), [
            if (!record) 'datagram',
            'end',
          ]);
          if (!record) {
            expect(run.records.first, containsPair('dataType', _rawType));
            expect(
              run.records.first,
              containsPair('payloadLength', _content.length),
            );
          }
          expect(
            run.records.last['result'],
            containsPair('matchingDatagrams', 1),
          );
          await _expectOpcodes(peer, [0x16, 1, 0x0a, 0x0a]);
        },
      );
    });
  }

  test('TCP Ping waits for delayed OK after observing the exact PONG', () {
    final clock = _DiagnosticClock();
    return _runOverTcp(_datagram('ping'), (run, peer) async {
      await _initialize(peer);
      final ping = await _readPing(peer);
      final mismatch = _pongFor(ping, content: [0xff]);
      final matching = _pongFor(ping);

      // The task samples elapsed time while processing each incoming entry.
      // Wait for that callback before advancing the clock or releasing OK.
      await clock.deliverAt(const Duration(milliseconds: 200), peer, mismatch);
      await clock.deliverAt(const Duration(milliseconds: 400), peer, matching);
      expect(run.records, isEmpty);
      clock.elapsed = const Duration(milliseconds: 800);
      await _reply(peer, [0]);

      final finalRecord = await _datagramResult(run, 'ping');
      final result = finalRecord['result'] as Map<String, dynamic>;
      expect(result['processedEntries'], 2);
      expect(result['firstMatchingPongElapsedUs'], 400000);
      expect(result['applicationRttUs'], 400000);
      expect(result['roundTripSucceeded'], true);
      expect(result['send'], containsPair('localWriteCompleted', true));
      expect(result['send'], containsPair('localOkObserved', true));
      expect(result['send'], containsPair('deviceAcceptanceConfirmed', true));
      await _expectOpcodes(peer, [0x16, 1, 0x0a, 0x3e]);
    }, elapsed: clock.read);
  });

  for (final dispatch in [false, true]) {
    test('TCP Ping response budget expires during '
        '${dispatch ? 'pending acceptance' : 'the command FIFO wait'}', () {
      return _runOverTcp(_datagram('ping'), (run, peer) async {
        await _initialize(peer);
        if (dispatch) {
          // Keep the connection live and withhold OK after observing PING.
          await _readPing(peer);
        } else {
          // Hold the preceding read open so the high-level send queues.
          expect(await _next(peer), [0x0a]);
        }
        // The 7-second request and 15-second task limits exceed the
        // 1-second response budget. There is no peer-side timeout or EOF.
        final finalRecord = await _datagramResult(run, 'ping', code: 69);
        final result = finalRecord['result'] as Map<String, dynamic>;
        expect(result['reason'], 'responseTimeout');
        expect(result['stage'], 'sending');
        expect(result['matchingPongObserved'], false);
        expect(result['roundTripSucceeded'], false);
        expect(result['send'], {
          'attempted': true,
          'pendingAtTermination': true,
          'dispatched': dispatch,
          'localWriteCompleted': dispatch,
          'localOkObserved': false,
          'deviceAcceptanceConfirmed': false,
        });
        await _expectOpcodes(peer, [0x16, 1, 0x0a, if (dispatch) 0x3e]);
      });
    });
  }

  test('TCP Respond sends the exact PONG and awaits its local OK', () {
    return _runOverTcp([..._datagram('respond'), '--max-entries=1'], (
      run,
      peer,
    ) async {
      await _initialize(peer);
      final ping = MeshchanDiagnosticMessage(
        kind: DiagnosticKind.ping,
        runNonce: Uint8List.fromList(List.filled(16, 0xa5)),
        requestId: 3,
        senderTestId: 2,
        targetTestId: 1,
        content: Uint8List.fromList(_content),
      );
      await _notifyEntry(
        peer,
        _receive(encodeDiagnosticPayload(ping), diagnosticDataType),
      );
      expect(await _next(peer), _send(_pongFor(ping), diagnosticDataType));
      expect(run.records, isEmpty);
      await _reply(peer, [0]);

      final finalRecord = await _datagramResult(run, 'respond');
      final result = finalRecord['result'] as Map<String, dynamic>;
      expect(result['responseAttempts'], 1);
      expect(result['localResponsesConfirmed'], 1);
      expect(
        result['lastSend'],
        containsPair('deviceAcceptanceConfirmed', true),
      );
      await _expectOpcodes(peer, [0x16, 1, 0x0a, 0x0a, 0x3e]);
    });
  });
}

final class _CliRun {
  _CliRun(this.target, this._settled, this.output, this.error);

  final TcpTarget target;
  final Future<int> _settled;
  final StringBuffer output;
  final StringBuffer error;

  Future<int> get exitCode => _settled.timeout(_watchdog);
  List<Map<String, dynamic>> get records => _records(output);
}

Future<void> _runOverTcp(
  List<String> arguments,
  Future<void> Function(_CliRun run, LoopbackPeer peer) exercise, {
  ControlledSink? output,
  Duration Function()? elapsed,
}) async {
  final server = await OwnedTcpLoopback.bind();
  Directory? directory;
  Future<int>? exitCode;
  try {
    if (arguments.first == 'datagram') {
      directory = await Directory.systemTemp.createTemp(
        'meshctl-tcp-loopback-',
      );
    }
    final target = server.target;
    final out = output?.buffer ?? StringBuffer();
    final err = StringBuffer();
    exitCode = runCli(
      [
        if (directory != null) '--data-dir=${directory.path}',
        ...arguments,
        '--tcp-host=${target.host}',
        '--tcp-port=${target.port}',
        '--json',
      ],
      output: output ?? out,
      error: err,
      diagnosticElapsed: elapsed,
    );
    exitCode.ignore();
    final peer = await server.accept().timeout(_watchdog);
    await exercise(_CliRun(target, exitCode, out, err), peer);
    await peer.disconnected.timeout(_watchdog);
    expect(server.peers, [peer]);
  } finally {
    try {
      await server.close().timeout(_watchdog);
    } finally {
      try {
        await exitCode?.timeout(_watchdog);
      } finally {
        await directory?.delete(recursive: true);
      }
    }
  }
}

List<Map<String, dynamic>> _records(StringBuffer output) => const LineSplitter()
    .convert(output.toString())
    .map((line) => jsonDecode(line) as Map<String, dynamic>)
    .toList();

void _expectSnapshot(
  Map<String, dynamic> snapshot,
  TcpTarget target, {
  required bool closed,
}) {
  expect(snapshot.containsKey('port'), false);
  expect(snapshot['connection'], {
    'kind': 'tcp',
    'host': target.host,
    'port': target.port,
  });
  expect(snapshot['initializationCompleted'], true);
  expect(snapshot['sessionClosed'], closed);
  expect(snapshot['appTargetVersion'], 3);
  expect(snapshot['device'], containsPair('protocolVersion', 14));
  expect(snapshot['self'], containsPair('nodeName', 'synthetic-node'));
}

void _expectNoConnection(Map<String, dynamic> record) {
  expect(
    jsonEncode(record),
    isNot(contains(RegExp(r'"(?:connection|host|port|target)":'))),
  );
}

Future<Map<String, dynamic>> _datagramResult(
  _CliRun run,
  String operation, {
  int code = 0,
  int expectedRecords = 1,
}) async {
  expect(await run.exitCode, code);
  expect(run.records, hasLength(expectedRecords));
  for (final record in run.records) {
    _expectNoConnection(record);
    expect(record['schemaVersion'], 1);
    expect(record['command'], 'datagram');
    expect(record['operation'], operation);
  }
  final result = run.records.last;
  expect(result['exitCode'], code);
  final cleanupKey = result.containsKey('recording') ? 'aggregate' : 'state';
  expect(result['cleanup'], containsPair(cleanupKey, 'succeeded'));
  expect('${run.output}${run.error}', isNot(contains(run.target.host)));
  if (code == 0) {
    if (result.containsKey('recording')) {
      final diagnostic = const LineSplitter()
          .convert(run.error.toString())
          .single;
      expect(diagnostic, startsWith('Recorded logical result: '));
    } else {
      expect(run.error.toString(), isEmpty);
    }
  }
  return result;
}

List<String> _datagram(String operation) => [
  'datagram',
  operation,
  '--task-timeout=15',
  '--timeout=7',
  if (operation != 'listen') ...['--send-channel=3', '--route-descriptor=0xff'],
  if (operation != 'send') '--receive-channel=2',
  if (operation == 'send') ...['--data-type=0x1234', '--payload-hex=003c3eff'],
  if (operation == 'listen' || operation == 'respond') '--duration=6',
  if (operation == 'ping' || operation == 'respond') ...[
    '--local-id=1',
    '--peer-id=2',
  ],
  if (operation == 'ping') ...[
    '--content-hex=003c3eff',
    '--response-timeout=1',
  ],
];

Future<Uint8List> _next(LoopbackPeer peer) =>
    peer.nextFrame().timeout(_watchdog);

Future<void> _reply(LoopbackPeer peer, List<int> frame) =>
    peer.reply(frame).timeout(_watchdog);

Future<void> _initialize(LoopbackPeer peer) async {
  expect(await _next(peer), [0x16, 3]);
  await _reply(peer, deviceInfo());
  expect(await _next(peer), encodeAppStart());
  await _reply(peer, selfInfo());
}

Future<void> _notifyEntry(LoopbackPeer peer, List<int> entry) async {
  expect(await _next(peer), [0x0a]);
  await peer
      .write([
        ...deviceWire([0x0a]),
        ...deviceWire([0x83]),
      ])
      .timeout(_watchdog);
  expect(await _next(peer), [0x0a]);
  await _reply(peer, entry);
}

Future<void> _expectOpcodes(LoopbackPeer peer, List<int> opcodes) async {
  await peer.disconnected.timeout(_watchdog);
  expect(peer.receivedFrames.map((frame) => frame.first), opcodes);
}

List<int> _receive(List<int> payload, int dataType) => [
  0x1b,
  0,
  0,
  0,
  2,
  0xff,
  dataType & 0xff,
  dataType >> 8,
  payload.length,
  ...payload,
];

Uint8List _send(List<int> payload, int dataType) => encodeSendChannelData(
  channelIndex: 3,
  dataType: dataType,
  routeDescriptor: 0xff,
  path: Uint8List(0),
  payload: Uint8List.fromList(payload),
);

Future<MeshchanDiagnosticMessage> _readPing(LoopbackPeer peer) async {
  expect(await _next(peer), [0x0a]);
  await _reply(peer, [0x0a]);
  final frame = await _next(peer);
  final payload = Uint8List.sublistView(frame, 5);
  final ping = decodeDiagnosticPayload(payload).message!;
  expect(frame, _send(payload, diagnosticDataType));
  expect(ping.kind, DiagnosticKind.ping);
  expect(ping.senderTestId, 1);
  expect(ping.targetTestId, 2);
  expect(ping.content, _content);
  return ping;
}

Uint8List _pongFor(MeshchanDiagnosticMessage ping, {List<int>? content}) =>
    encodeDiagnosticPayload(
      MeshchanDiagnosticMessage(
        kind: DiagnosticKind.pong,
        runNonce: ping.runNonce,
        requestId: ping.requestId,
        senderTestId: ping.targetTestId,
        targetTestId: ping.senderTestId,
        content: content == null ? ping.content : Uint8List.fromList(content),
      ),
    );

final class _DiagnosticClock {
  Duration elapsed = Duration.zero;
  Completer<void>? _observation;

  Duration read() {
    final observation = _observation;
    _observation = null;
    observation?.complete();
    return elapsed;
  }

  Future<void> deliverAt(
    Duration value,
    LoopbackPeer peer,
    List<int> pong,
  ) async {
    elapsed = value;
    final observation = _observation = Completer<void>();
    await _reply(peer, _receive(pong, diagnosticDataType));
    await observation.future.timeout(_watchdog);
  }
}
