import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';
import 'package:test/test.dart';

import 'support/session_test_support.dart';
import 'support/tcp_loopback.dart';

const _watchdog = Duration(seconds: 8);
const _pingRequestBudget = Duration(seconds: 7);

void main() {
  for (final held in [null, 0x16, 1]) {
    test(
      'controlled lookup and independent peer agree on initialization (held: $held)',
      () async {
        final server = await _bind();
        final evidence = LinkEvidence(exclusive: true);
        var resolutions = 0;
        final session = MeshCoreSession(
          transport: TcpTransport(
            TcpTarget(host: 'owned.test', port: server.target.port),
            resolver: (_) async {
              resolutions++;
              return InternetAddress.loopbackIPv4;
            },
          ),
          evidence: evidence,
        );
        addTearDown(session.close);
        final opening = session.connect()..ignore();
        final peer = await server.accept();
        expect(await peer.nextFrame(), [0x16, 3]);
        if (held != 0x16) {
          await peer.reply(deviceInfo());
          expect(await peer.nextFrame(), encodeAppStart());
          if (held == null) {
            await peer.reply(selfInfo());
            await opening;
          }
        }
        await session.close();
        await peer.disconnected;
        await server.close();
        expect(server.peers, [peer]);
        expect(resolutions, 1);
        expect(
          [
            evidence.dnsCalls,
            evidence.dnsSettled,
            evidence.opens,
            evidence.deliveries,
          ],
          [1, 1, 1, 1],
        );
        expect(evidence.submissions, held == 0x16 ? 1 : 2);
        expect(evidence.datagrams, 0);
        expect(
          evidence.commands.map((command) => command.opcode),
          peer.receivedFrames.map((frame) => frame.first),
        );
        expect(evidence.unresolved.map((command) => command.opcode), [?held]);
        for (final resource in [
          LinkResource.connector,
          LinkResource.socket,
          LinkResource.socketReader,
        ]) {
          expect(evidence.resources[resource], ReleaseState.released);
        }
      },
    );
  }

  test(
    'a TCP dial to an owned non-listening port fails safely at open',
    () async {
      final server = await _bind();
      final factory = createCompanionTransportFactory(
        appCompletionQueries: false,
      );
      final held = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.target.port,
        sourceAddress: InternetAddress.loopbackIPv4,
        timeout: _watchdog,
      );
      held.done.ignore();
      addTearDown(held.destroy);
      final peer = await server.accept();

      // The SDK binds the fixture client's source before connecting. Keep
      // that non-listening port held through the refused dial.
      final refused = MeshCoreSession(
        transport: factory(
          TcpTarget(host: server.target.host, port: peer.clientPort),
        ),
      );
      addTearDown(() => refused.close().timeout(_watchdog));
      final failure = await refused
          .connect()
          .timeout(_watchdog)
          .then<Object>(
            (_) => fail('A TCP dial to a non-listening port cannot succeed.'),
            onError: (Object error) => error,
          );
      expect(
        failure,
        isA<MeshCoreSessionFailure>()
            .having(
              (error) => error.kind,
              'kind',
              MeshCoreSessionFailureKind.transport,
            )
            .having(
              (error) => error.stage,
              'stage',
              MeshCoreSessionState.opening,
            ),
      );
      expect(failure.toString(), isNot(contains(server.target.host)));
      expect(failure.toString(), isNot(contains('${peer.clientPort}')));
      await refused.close().timeout(_watchdog);
      await held.close().timeout(_watchdog);
      await peer.disconnected.timeout(_watchdog);
      expect(server.peers, [peer]);
      expect(peer.receivedFrames, isEmpty);
    },
  );

  test(
    'default TCP factory transfers one and 176 content bytes over real TCP',
    () async {
      final server = await _bind();
      final transport = createCompanionTransportFactory(
        appCompletionQueries: false,
      )(server.target);
      addTearDown(() => transport.close().timeout(_watchdog));
      final incoming = transport.frames.toList();
      incoming.ignore();
      await transport.open().timeout(_watchdog);
      final peer = await server.accept();

      final smallest = Uint8List.fromList([0x3e]);
      final largest = Uint8List.fromList(List.generate(176, (index) => index));
      await transport.sendFrame(smallest);
      await transport.sendFrame(largest);
      expect(await peer.nextFrame(), smallest);
      expect(await peer.nextFrame(), largest);
      expect(deviceWire(largest), hasLength(179));
      await peer.write([...deviceWire(smallest), ...deviceWire(largest)]);
      await peer.finishOutput();

      final frames = await incoming.timeout(_watchdog);
      expect(frames, [smallest, largest]);
      expect(frames.first.buffer, isNot(same(frames.last.buffer)));
      await transport.close().timeout(_watchdog);
      await peer.disconnected.timeout(_watchdog);
      expect(server.peers, [peer]);
      expect(peer.receivedFrames, hasLength(2));
    },
  );

  test(
    'TCP Session initializes, bounds the send FIFO, and owns a receive lease',
    () async {
      final server = await _bind();
      // The App USB completion policy must leave the TCP initialization pair alone.
      final session = _session(server, appPolicy: true, queue: 1);
      final connected = session.connect();
      connected.ignore();
      final peer = await server.accept();

      expect(await peer.nextFrame(), [0x16, 3]);
      final reply = deviceWire(deviceInfo());
      final observedPrefix = _observeOpcode(session, 0x7e);
      await peer.write([
        ...deviceWire([0x7e]),
        ...reply.take(2),
      ]);
      await observedPrefix;
      expect(session.state, MeshCoreSessionState.initializing);
      await peer.write([
        ...reply.skip(2),
        ...deviceWire([0x7f]),
      ]);
      expect(await peer.nextFrame(), encodeAppStart());
      await peer.reply(selfInfo());
      expect((await connected).appTargetVersion, 3);

      final payload = Uint8List.fromList([0, 0x3c, 0x3e, 0xff]);
      final first = Outcome(sendData(session, payload: payload));
      expect(await peer.nextFrame(), _channelSend(payload));
      final second = Outcome(sendData(session));
      await expectLater(
        sendData(session),
        throwsA(isA<MeshCoreSessionQueueFull>()),
      );
      expect(peer.receivedFrames.map((frame) => frame.first), [0x16, 1, 0x3e]);

      final push = _observeOpcode(session, 0x83);
      await peer.reply([0x83]);
      await push;
      expect(first.done, isFalse);
      expect(second.done, isFalse);
      expect(peer.receivedFrames, hasLength(3));
      await peer.reply([0]);
      expect(await peer.nextFrame(), _channelSend(Uint8List.fromList([1, 2])));
      expect(first.value, isA<OkResponse>());
      expect(second.done, isFalse);
      final secondFence = _observeOpcode(session, 0x7e);
      await peer.write([
        ...deviceWire([0]),
        ...deviceWire([0x7e]),
      ]);
      await secondFence;
      expect(second.value, isA<OkResponse>());

      final receive = session.createReception(
        duration: const Duration(seconds: 5),
        maxEntries: 2,
        maxReadsPerBatch: 1,
      );
      final entry = Completer<ChannelDataResponse>();
      final subscription = receive.entries.listen(
        (response) => entry.complete(response as ChannelDataResponse),
      );
      addTearDown(subscription.cancel);
      await receive.start();
      expect(await peer.nextFrame(), [0x0a]);
      await expectLater(session.readNextMessage(), throwsStateError);
      final contender = session.createReception(
        duration: const Duration(seconds: 1),
      );
      final contenderEntries = contender.entries.drain<void>();
      await expectLater(contender.start(), throwsStateError);
      expect(
        (await contender.done).reason,
        MeshCoreReceptionStopReason.startRejected,
      );
      await contenderEntries;

      final maximum = List<int>.generate(165, (index) => (index + 100) & 0xff);
      final binary = datagram(maximum);
      expect(binary, hasLength(174));
      await peer.write([
        ...deviceWire([0x83]),
        ...deviceWire(binary),
      ]);
      final observed = await entry.future;
      expect(observed.payload, maximum);
      expect(observed.dataType, 0x1234);
      expect(observed.snrQuarterDb, -4);
      expect(await peer.nextFrame(), [0x0a]);

      final stopping = receive.stop();
      final stopOutcome = Outcome(stopping);
      await expectLater(session.readNextMessage(), throwsStateError);
      expect(stopOutcome.done, isFalse);
      await peer.reply([0x0a]);
      final stopped = await stopping;
      expect(stopped.reason, MeshCoreReceptionStopReason.stopped);
      expect(stopped.publishedEntries, 1);
      expect(stopped.dispatchedReads, 2);
      expect(stopped.completedReads, 2);

      final manual = session.readNextMessage();
      manual.ignore();
      expect(await peer.nextFrame(), [0x0a]);
      await peer.reply([0x0a]);
      expect(await manual, isA<NoMoreMessagesResponse>());
      await session.close();
      await peer.disconnected.timeout(_watchdog);
      expect(peer.receivedFrames.map((frame) => frame.first), [
        0x16,
        1,
        0x3e,
        0x3e,
        0x0a,
        0x0a,
        0x0a,
      ]);
      expect(server.peers, [peer]);
    },
  );

  for (final (name, reply, kind)
      in <(String, List<int>?, MeshCoreSessionFailureKind)>[
        ('associated ERR', [1, 4], MeshCoreSessionFailureKind.deviceRejected),
        (
          'malformed inner response',
          [0, 0xae],
          MeshCoreSessionFailureKind.protocol,
        ),
        ('clean peer EOF', null, MeshCoreSessionFailureKind.disconnected),
      ]) {
    test(
      'TCP Session classifies $name at the ready command boundary',
      () async {
        final server = await _bind();
        final session = _session(server);
        final connected = session.connect();
        connected.ignore();
        final peer = await server.accept();
        await _initialize(peer);
        await connected;

        final send = sendData(session);
        final commandError = expectLater(
          send,
          throwsA(
            isA<MeshCoreSessionCommandFailure>()
                .having((failure) => failure.dispatched, 'dispatched', isTrue)
                .having(
                  (failure) => failure.localWriteCompleted,
                  'local write',
                  isTrue,
                )
                .having(
                  (failure) => failure.matchingResponseObserved,
                  'matching OK',
                  isFalse,
                )
                .having((failure) => failure.sessionFailure.kind, 'kind', kind),
          ),
        );
        expect(
          await peer.nextFrame(),
          _channelSend(Uint8List.fromList([1, 2])),
        );
        if (reply == null) {
          await peer.finishOutput();
        } else {
          await peer.reply(reply);
        }
        await commandError;
        final failure = session.lastFailure!;
        expect(failure.stage, MeshCoreSessionState.ready);
        expect(failure.commandOpcode, 0x3e);
        expect(failure.expectedResponseOpcode, 0);
        if (kind == MeshCoreSessionFailureKind.deviceRejected) {
          expect(failure.deviceErrorCode, 4);
          expect(failure.deviceErrorName, 'bad state');
        }
        expect('$failure', isNot(contains(server.target.host)));
        expect('$failure', isNot(contains('${server.target.port}')));
        expect('$failure', isNot(contains('[0, 174]')));
        await session.close();
        await peer.disconnected.timeout(_watchdog);
        expect(peer.receivedFrames, hasLength(3));
        expect(server.peers, [peer]);
      },
    );
  }

  test(
    'finite TCP Ping requires delayed OK as well as the exact early PONG',
    () async {
      final server = await _bind();
      final session = _session(server, requestTimeout: _pingRequestBudget);
      final ping = _diagnostic(DiagnosticKind.ping);
      var elapsed = Duration.zero;
      final task = _ping(session, ping, () => elapsed);
      expect(task.responseTimeoutFromAcceptance, isFalse);
      expect(task.responseTimeout, lessThan(session.requestTimeout));
      expect(session.requestTimeout, lessThan(task.options.taskTimeout));
      final done = Outcome(task.done);
      await _startTask(task.start, task.cancel, task.cleanupDone);
      final peer = await server.accept();
      await _initialize(peer);
      await _awaitPing(peer, ping);

      elapsed = const Duration(seconds: 1);
      final earlyPong = _observeOpcode(session, 0x7e);
      final pong = _diagnostic(DiagnosticKind.pong);
      final mismatch = _diagnostic(DiagnosticKind.pong, content: [0xff]);
      await peer.write([
        ...deviceWire(_diagnosticReceive(mismatch)),
        ...deviceWire(_diagnosticReceive(pong)),
        ...deviceWire([0x7e]),
      ]);
      await earlyPong;
      expect(done.done, isFalse);
      elapsed = const Duration(seconds: 2);
      await peer.reply([0]);

      final result = await task.done;
      expect(result.roundTripSucceeded, isTrue);
      expect(result.processedEntries, 2);
      expect(result.applicationRtt, const Duration(seconds: 1));
      expect(result.send.localWriteCompleted, isTrue);
      expect(result.send.localOkObserved, isTrue);
      expect(result.send.deviceAcceptanceConfirmed, isTrue);
      await _expectTaskCleanup(task.cleanupDone, server, peer);
      expect(peer.receivedFrames.map((frame) => frame.first), [
        0x16,
        1,
        0x0a,
        0x3e,
      ]);
    },
  );

  for (final cancel in [false, true]) {
    test(
      'finite TCP Ping ${cancel ? 'cancels' : 'times out'} before delayed OK without retry',
      () async {
        final server = await _bind();
        final session = _session(server, requestTimeout: _pingRequestBudget);
        final ping = _diagnostic(DiagnosticKind.ping);
        var elapsed = Duration.zero;
        final task = _ping(session, ping, () => elapsed);
        await _startTask(task.start, task.cancel, task.cleanupDone);
        final peer = await server.accept();
        await _initialize(peer);
        await _awaitPing(peer, ping);

        if (cancel) {
          unawaited(task.cancel());
        } else {
          // Exercise the monotonic boundary on a real input callback without
          // waiting for a wall-clock timer or releasing the pending OK.
          elapsed = task.responseTimeout;
          await peer.reply(
            _diagnosticReceive(_diagnostic(DiagnosticKind.pong)),
          );
        }
        final result = await task.done;
        expect(
          result.reason,
          cancel
              ? DiagnosticTaskReason.canceled
              : DiagnosticTaskReason.responseTimeout,
        );
        expect(result.stage, DiagnosticTaskStage.sending);
        expect(result.send.pendingAtTermination, isTrue);
        expect(result.send.localWriteCompleted, isTrue);
        expect(result.send.localOkObserved, isFalse);
        expect(result.matchingPongObserved, isFalse);
        expect(result.send.deviceAcceptanceConfirmed, isFalse);
        await _expectTaskCleanup(task.cleanupDone, server, peer);
        expect(peer.receivedFrames.map((frame) => frame.first), [
          0x16,
          1,
          0x0a,
          0x3e,
        ]);
      },
    );
  }

  test(
    'whole-task elapsed budget can end TCP Ping as initialization settles',
    () async {
      final server = await _bind();
      final session = _session(server);
      final ping = _diagnostic(DiagnosticKind.ping);
      var elapsed = Duration.zero;
      final task = _ping(session, ping, () => elapsed);
      await _startTask(task.start, task.cancel, task.cleanupDone);
      final peer = await server.accept();
      expect(await peer.nextFrame(), [0x16, 3]);
      await peer.reply(deviceInfo());
      expect(await peer.nextFrame(), encodeAppStart());
      elapsed = task.options.taskTimeout;
      await peer.reply(selfInfo());

      final result = await task.done;
      expect(result.reason, DiagnosticTaskReason.taskTimeout);
      expect(result.stage, DiagnosticTaskStage.connecting);
      expect(result.sessionInfo, isNotNull);
      expect(result.send.attempted, isFalse);
      await _expectTaskCleanup(task.cleanupDone, server, peer);
      expect(peer.receivedFrames.map((frame) => frame.first), [0x16, 1]);
    },
  );

  test(
    'finite TCP Responder sends one exact binary PONG and awaits local OK',
    () async {
      final server = await _bind();
      final session = _session(server);
      final task = MeshchanResponderTask(
        session: session,
        options: _options(local: 2, peer: 1),
        listenDuration: const Duration(seconds: 10),
      );
      final done = Outcome(task.done);
      await _startTask(task.start, task.cancel, task.cleanupDone);
      final peer = await server.accept();
      await _initialize(peer);
      expect(await peer.nextFrame(), [0x0a]);
      final initialReadFence = _observeOpcode(session, 0x7e);
      await peer.write([
        ...deviceWire([0x0a]),
        ...deviceWire([0x7e]),
      ]);
      await initialReadFence;

      final ping = _diagnosticReceive(_diagnostic(DiagnosticKind.ping));
      await peer.write([...deviceWire(ping), ...deviceWire(ping)]);
      final expectedPong = encodeDiagnosticPayload(
        _diagnostic(DiagnosticKind.pong),
      );
      expect(
        await peer.nextFrame(),
        _channelSend(expectedPong, type: diagnosticDataType),
      );
      expect(done.done, isFalse);
      await peer.reply([0]);

      final result = await task.done;
      expect(result.reason, DiagnosticTaskReason.completed);
      expect(result.listenStopReason, DiagnosticListenStopReason.responseLimit);
      expect(result.responseAttempts, 1);
      expect(result.localResponsesConfirmed, 1);
      expect(result.send.localWriteCompleted, isTrue);
      expect(result.send.localOkObserved, isTrue);
      await _expectTaskCleanup(task.cleanupDone, server, peer);
      expect(peer.receivedFrames.map((frame) => frame.first), [
        0x16,
        1,
        0x0a,
        0x3e,
      ]);
    },
  );
}

Future<OwnedTcpLoopback> _bind() async {
  final server = await OwnedTcpLoopback.bind();
  addTearDown(() => server.close().timeout(_watchdog));
  return server;
}

MeshCoreSession _session(
  OwnedTcpLoopback server, {
  bool appPolicy = false,
  int queue = 8,
  Duration requestTimeout = const Duration(seconds: 5),
}) {
  final factory = createCompanionTransportFactory(
    appCompletionQueries: appPolicy,
  );
  final session = MeshCoreSession(
    transport: factory(server.target),
    maxQueuedCommands: queue,
    requestTimeout: requestTimeout,
  );
  addTearDown(() => session.close().timeout(_watchdog));
  return session;
}

Future<MeshCoreSessionEvent> _observeOpcode(
  MeshCoreSession session,
  int opcode,
) {
  final observed = session.events.firstWhere(
    (event) =>
        event is MeshCoreSessionUnassociatedResponse && event.opcode == opcode,
  );
  observed.ignore();
  return observed;
}

Future<void> _initialize(LoopbackPeer peer) async {
  expect(await peer.nextFrame(), [0x16, 3]);
  await peer.reply(deviceInfo());
  expect(await peer.nextFrame(), encodeAppStart());
  await peer.reply(selfInfo());
}

Uint8List _channelSend(Uint8List payload, {int type = 0x1234}) =>
    encodeSendChannelData(
      channelIndex: 2,
      dataType: type,
      routeDescriptor: 0xff,
      path: Uint8List(0),
      payload: payload,
    );

DiagnosticTaskOptions _options({int local = 1, int peer = 2}) =>
    DiagnosticTaskOptions(
      sendChannelIndex: 2,
      receiveChannelIndex: 2,
      localTestId: local,
      peerTestId: peer,
      routeDescriptor: 0xff,
      path: Uint8List(0),
      taskTimeout: const Duration(seconds: 15),
    );

MeshchanDiagnosticMessage _diagnostic(
  DiagnosticKind kind, {
  List<int> content = const [0, 0x3c, 0x3e, 0xff],
}) => MeshchanDiagnosticMessage(
  kind: kind,
  runNonce: Uint8List(16),
  requestId: 1,
  senderTestId: kind == DiagnosticKind.ping ? 1 : 2,
  targetTestId: kind == DiagnosticKind.ping ? 2 : 1,
  content: Uint8List.fromList(content),
);

List<int> _diagnosticReceive(MeshchanDiagnosticMessage message) {
  final payload = encodeDiagnosticPayload(message);
  return [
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
}

MeshchanPingTask _ping(
  MeshCoreSession session,
  MeshchanDiagnosticMessage ping,
  Duration Function() elapsed,
) => MeshchanPingTask(
  session: session,
  options: _options(),
  responseTimeout: const Duration(seconds: 3),
  content: ping.content,
  nonceFactory: () => ping.runNonce,
  elapsed: elapsed,
);

Future<void> _awaitPing(
  LoopbackPeer peer,
  MeshchanDiagnosticMessage ping,
) async {
  expect(await peer.nextFrame(), [0x0a]);
  await peer.reply([0x0a]);
  expect(
    await peer.nextFrame(),
    _channelSend(encodeDiagnosticPayload(ping), type: diagnosticDataType),
  );
}

Future<void> _expectTaskCleanup(
  Future<DiagnosticCleanupResult> cleanup,
  OwnedTcpLoopback server,
  LoopbackPeer peer,
) async {
  final result = await cleanup.timeout(_watchdog);
  expect(result.state, DiagnosticCleanupState.succeeded);
  expect(result.failures, isEmpty);
  await peer.disconnected.timeout(_watchdog);
  expect(server.peers, [peer]);
}

Future<void> _startTask(
  Future<void> Function() start,
  Future<DiagnosticTaskResult> Function() cancel,
  Future<DiagnosticCleanupResult> cleanup,
) async {
  addTearDown(() async {
    await cancel().timeout(_watchdog);
    await cleanup.timeout(_watchdog);
  });
  await start();
}
