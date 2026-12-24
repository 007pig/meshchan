import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show TcpTarget, ProcessCompanionDeadlineClock;

import 'tcp_fixture.dart';

part 'saved_tcp_process.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      !{'exercise', 'inspect', 'saved', 'inspect-saved'}.contains(args[0]) ||
      !args[1].startsWith('/')) {
    stderr.writeln(
      'Usage: tcp_process <exercise|inspect|saved|inspect-saved> <absolute-data-dir>',
    );
    exitCode = 64;
    return;
  }
  final directory = Directory(args[1]);
  final result = await switch (args[0]) {
    'exercise' => _exercise(directory),
    'saved' => _exerciseSaved(directory),
    'inspect-saved' => _inspectSaved(directory),
    _ => _inspect(directory),
  };
  stdout.writeln(jsonEncode({'passed': true, ...result}));
  await stdout.flush().timeout(tcpWatchdog);
}

// The driver is the only command handler for these listeners. Each scripted
// exchange ends with an exact transcript and client EOF. No other queue,
// inbox reader, writer or deferred response exists. Publish that observation
// explicitly after returning from the handler, never infer it from an address.
final class _PeerOwner {
  final _ready = ReceivePort();
  late final Future<SendPort> _commands = _ready.cast<SendPort>().first;

  void Function(WorkerBootstrap) get entry => _fixtureEntry(_ready.sendPort);

  Future<void> retired(OwnedTcpLoopback listener) async {
    await listener.peers.last.disconnected.timeout(tcpWatchdog);
    final ack = ReceivePort();
    try {
      final commands = await _commands.timeout(tcpWatchdog);
      commands.send((
        listener.target,
        const ProcessCompanionDeadlineClock().now(),
        ack.sendPort,
      ));
      await ack.first.timeout(tcpWatchdog);
    } finally {
      ack.close();
    }
  }

  void close() => _ready.close();
}

void Function(WorkerBootstrap) _fixtureEntry(SendPort ready) => (bootstrap) {
  final commands = ReceivePort();
  final retired = <TcpTarget, Duration>{};
  final dispatcher = WorkerDispatcher(
    bootstrap,
    send: bootstrap.events.send,
    finish: commands.close,
    wiredEvidence: (request) {
      final at = retired[request.source];
      if (at == null || request.target is! TcpTarget) return null;
      return WiredProof(
        runtime: bootstrap.generation,
        source: request.source,
        target: request.target,
        revision: request.revision,
        observedAt: at,
        validUntil: at + tcpWatchdog,
        isolated: false,
      );
    },
  );
  commands.listen((message) {
    if (message case (TcpTarget source, Duration at, SendPort ack)) {
      retired[source] = at;
      ack.send(true);
    } else {
      dispatcher.receive(message);
    }
  });
  ready.send(commands.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  dispatcher.start();
};

Future<Map<String, Object>> _exercise(Directory directory) async {
  // Run the unmodified product entry first, without a fixture provider.
  final control = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
  try {
    await _session(directory, (runtime) async {
      await _check(runtime, control);
      try {
        await _ping(runtime, control);
        throw StateError('Unexpected unqualified Ping');
      } on RuntimeFault catch (error) {
        requireTcpFact(
          error.host == CoordinationFault.commandPathUnverified &&
              control.peers.length == 1 &&
              runtime.snapshot.operation == null &&
              (await _history(runtime)).isEmpty,
          'The production worker requires evidence after a matched Check',
        );
      }
    });
  } finally {
    await control.close().timeout(tcpWatchdog);
  }

  final owner = _PeerOwner();
  final runtime = RuntimeController(
    entry: owner.entry,
    resolveDirectory: () async => directory.path,
    deadline: tcpWatchdog,
  );
  final listeners = <OwnedTcpLoopback>[];
  Object? failure;
  try {
    final primary = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
    listeners.add(primary);
    final alternate = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
    listeners.add(alternate);
    await runtime.start().timeout(tcpWatchdog);
    requireTcpFact(
      runtime.snapshot.owner == OwnerFact.held &&
          listeners.every((listener) => listener.peers.isEmpty),
      'Startup owns storage without connecting',
    );

    final checked = await _check(runtime, primary);
    await owner.retired(primary);
    final failed = await _check(runtime, alternate, rejectQuery: true);
    requireTcpFact(
      failed.id != checked.id &&
          runtime.snapshot.lastDeviceInfo?.target == primary.target,
      'A failed Check preserves the earlier information and its target',
    );

    await owner.retired(alternate);
    final successful = await _ping(runtime, primary);
    await owner.retired(primary);
    final timedOut = await _ping(runtime, alternate, timeout: true);
    // Withhold the last retirement receipt. A different listener alone
    // cannot authorize the next recording, even after EOF.
    try {
      await _respond(runtime, primary);
      throw StateError('Unexpected unqualified Responder');
    } on RuntimeFault catch (error) {
      requireTcpFact(
        error.host == CoordinationFault.commandPathUnverified &&
            primary.peers.length == 2 &&
            alternate.peers.length == 2 &&
            runtime.snapshot.operation?.runId == timedOut.runId,
        'No access or registration without a handler receipt',
      );
    }
    await owner.retired(alternate);
    final response = await _respond(runtime, primary);
    await owner.retired(primary);
    final runIds = [successful.runId!, timedOut.runId!, response.runId!];
    requireTcpFact(runIds.toSet().length == 3, 'Distinct recorded run IDs');
    requireTcpFact(
      primary.peers.length == 3 && alternate.peers.length == 2,
      'One fresh socket for each explicit attempt',
    );
    final interrupted = runtime.startDeviceCheck(
      alternate.target,
      const DeviceCheckOptions(requestSeconds: 7),
    );
    await interrupted.accepted.timeout(tcpWatchdog);
    final activePeer = await _accept(alternate);
    await activePeer.expectQuery();
    requireTcpFact(
      runtime.snapshot.gate == DeviceGateState.occupied,
      'The held initialization owns the gate before shutdown',
    );
    final closing = runtime.shutdown().timeout(tcpWatchdog);
    closing.ignore();
    await activePeer.expectEof([0x16]);
    final shutdown = await closing;
    requireTcpFact(
      shutdown.canExit &&
          shutdown.resourcesReleased &&
          shutdown.workerExited &&
          runtime.snapshot.owner == OwnerFact.released &&
          runtime.pendingCount == 0 &&
          runtime.openPortCount == 0,
      'Release report, observed worker exit, and disposed controller',
    );
    return {
      'resourcesReleased': shutdown.resourcesReleased,
      'workerExited': shutdown.workerExited,
      'pendingRequests': runtime.pendingCount,
      'receivePorts': runtime.openPortCount,
      'runIds': runIds,
      'checkAttemptIds': [checked.id, failed.id, interrupted.id],
      'quitWhileCheckInitializing': true,
      'blockedWithoutReceipt': true,
      'productionControlEof': control.peers.length,
      'diagnosticAttemptIds': [
        successful.attemptId,
        timedOut.attemptId,
        response.attemptId,
      ],
      'diagnosticReasons': [
        successful.logical!.name,
        timedOut.logical!.name,
        response.logical!.name,
      ],
      'clientEof': listeners.fold<int>(0, (count, l) => count + l.peers.length),
    };
  } catch (error) {
    failure = error;
    rethrow;
  } finally {
    owner.close();
    // When an assertion fails while a command is held, close the fixture to
    // unblock it. This path is never used to establish client EOF or release.
    final cleanup = await Future.wait([
      for (final listener in listeners) _cleanup(listener.close),
    ]);
    cleanup.add(await _cleanup(runtime.shutdown));
    for (final error in cleanup.nonNulls) {
      stderr.writeln('Test teardown: $error');
    }
    if (failure == null && cleanup.any((error) => error != null)) {
      throw StateError('The fixture did not settle during teardown');
    }
  }
}

Future<Object?> _cleanup(Future<Object?> Function() action) async {
  try {
    await action().timeout(tcpWatchdog);
    return null;
  } catch (error) {
    return error;
  }
}

Future<DeviceCheckSnapshot> _check(
  RuntimeController runtime,
  OwnedTcpLoopback listener, {
  bool rejectQuery = false,
  SavedSource? saved,
}) async {
  final target = saved == null
      ? listener.target
      : _selected(runtime, saved, listener.target);
  final attempt = runtime.startDeviceCheck(
    target,
    const DeviceCheckOptions(),
    source: runtime.connections.source,
  );
  await attempt.accepted.timeout(tcpWatchdog);
  final peer = await _accept(listener);
  if (rejectQuery) {
    await peer.expectQuery();
    await peer.reply([1, 4]);
    await peer.expectEof([0x16]);
  } else {
    await peer.initialize(notifyInbox: true);
    await peer.expectEof([0x16, 1]);
  }
  final snapshot = await _observe(
    runtime,
    (s) =>
        s.deviceCheck?.id == attempt.id &&
        s.deviceCheck!.released &&
        s.gate == DeviceGateState.free,
  );
  final check = snapshot.deviceCheck!;
  requireTcpFact(
    check.target == listener.target &&
        check.sessionCleanup == DeviceCleanup.succeeded &&
        check.observerCleanup == DeviceCleanup.succeeded,
    'Captured Check target and independent cleanup observations',
  );
  if (rejectQuery) {
    final error = check.failure;
    requireTcpFact(
      check.info == null &&
          error?.kind == 'deviceRejected' &&
          error?.stage == 'initializing' &&
          error?.commandOpcode == 0x16 &&
          error?.expectedResponseOpcode == 0x0d &&
          error?.deviceErrorCode == 4 &&
          error?.deviceErrorName == 'bad state',
      'Initialization rejection has only the safe failure facts and releases',
    );
  } else {
    final info = check.info;
    requireTcpFact(
      check.failure == null &&
          info?.target == listener.target &&
          info?.nodeName == tcpFixtureNode &&
          info?.appTargetVersion == 3 &&
          info?.protocolVersion == 14 &&
          info?.observedAt.isUtc == true,
      'Historical information from the successful finite Check',
    );
  }
  return check;
}

const _budgets = BudgetOverrides(
  requestTimeoutSeconds: 7,
  taskTimeoutSeconds: 15,
);
const _endpoints = EndpointOverrides(localTestId: 1, peerTestId: 2);

Future<OperationSnapshot> _ping(
  RuntimeController runtime,
  OwnedTcpLoopback listener, {
  bool timeout = false,
  SavedSource? saved,
}) async {
  final target = saved == null
      ? listener.target
      : _selected(runtime, saved, listener.target);
  final attempt = runtime.startRecordedDiagnostic(
    target,
    PingParameterRequest(
      content: tcpFixtureContent,
      overrides: PingOverrides(
        budgets: _budgets,
        sendChannelIndex: 3,
        receiveChannelIndex: 2,
        route: RouteOverrides(routeDescriptor: 0xff),
        endpoints: _endpoints,
        responseTimeoutSeconds: timeout ? 1 : 4,
      ),
    ),
    source: runtime.connections.source,
  );
  await attempt.accepted.timeout(tcpWatchdog);
  final peer = await _accept(listener);
  await peer.initialize();
  final ping = await peer.readPing(content: tcpFixtureContent);
  if (!timeout) {
    await peer.sendPong(ping);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await runtime.request(const GetStatus()).timeout(tcpWatchdog);
    requireTcpFact(
      runtime.snapshot.operation?.attemptId == attempt.id &&
          runtime.snapshot.operation?.registration?.state ==
              RecordingSaveState.committed &&
          runtime.snapshot.operation?.logical == null &&
          runtime.snapshot.gate == DeviceGateState.occupied,
      'The exact PONG cannot complete Ping while local OK is pending',
    );
    await peer.reply([0]);
  }
  // The short-budget case withholds the delayed OK until client EOF. The
  // listener stays live and the request and task budgets have time remaining.
  final operation = await _settle(runtime, attempt);
  await peer.expectEof([0x16, 1, 0x0a, 0x3e]);
  final summary = operation.summary! as PingSummary;
  final send = summary.send!;
  requireTcpFact(
    send.dispatched == true &&
        send.localWriteCompleted == true &&
        send.pendingAtTermination == timeout &&
        send.localOkObserved == !timeout &&
        send.deviceAcceptanceConfirmed == !timeout &&
        summary.matchingPongObserved == !timeout &&
        summary.roundTripSucceeded == !timeout &&
        operation.fullySuccessful == !timeout &&
        summary.reason ==
            (timeout
                ? LogicalReason.responseTimeout
                : LogicalReason.completed) &&
        (timeout
            ? summary.stage == DiagnosticStage.sending
            : summary.applicationRttUs != null),
    'Ping settlement distinguishes response deadline, local OK, and exact PONG',
  );
  return operation;
}

Future<OperationSnapshot> _respond(
  RuntimeController runtime,
  OwnedTcpLoopback listener,
) async {
  final attempt = runtime.startRecordedDiagnostic(
    listener.target,
    RespondParameterRequest(
      overrides: RespondOverrides(
        budgets: _budgets,
        sendChannelIndex: 3,
        receiveChannelIndex: 2,
        route: RouteOverrides(routeDescriptor: 0xff),
        endpoints: _endpoints,
        listenDurationSeconds: 5,
        maxResponses: 1,
      ),
    ),
  );
  await attempt.accepted.timeout(tcpWatchdog);
  final peer = await _accept(listener);
  await peer.initialize();
  await peer.expectResponse();
  await peer.reply([0]);
  final operation = await _settle(runtime, attempt);
  await peer.expectEof([0x16, 1, 0x0a, 0x0a, 0x3e]);
  final summary = operation.summary! as RespondSummary;
  requireTcpFact(
    summary.reason == LogicalReason.completed &&
        summary.listenStopReason == ListenStopReason.responseLimit &&
        summary.processedEntries == 1 &&
        summary.responseAttempts == 1 &&
        summary.localResponsesConfirmed == 1 &&
        summary.lastSend?.deviceAcceptanceConfirmed == true,
    'One synthetic inbox PING sends the corresponding locally accepted PONG',
  );
  return operation;
}

Future<AppTcpPeer> _accept(OwnedTcpLoopback listener) async =>
    AppTcpPeer(await listener.accept().timeout(tcpWatchdog));

Future<OperationSnapshot> _settle(
  RuntimeController runtime,
  DiagnosticHandle attempt,
) async {
  final snapshot = await _observe(
    runtime,
    (s) =>
        s.operation?.attemptId == attempt.id &&
        s.operation!.done &&
        s.gate == DeviceGateState.free,
  );
  final operation = snapshot.operation!;
  requireTcpFact(
    operation.resourcesReleased &&
        operation.coreDoneObserved &&
        operation.cleanupDoneObserved &&
        operation.observerCleanupComplete &&
        operation.registration?.state == RecordingSaveState.committed &&
        operation.logicalSave?.state == RecordingSaveState.committed &&
        operation.cleanupSave?.state == RecordingSaveState.committed,
    'Registration, logical and cleanup saves, Core, and App observer settlement',
  );
  return operation;
}

Future<RuntimeSnapshot> _observe(
  RuntimeController runtime,
  bool Function(RuntimeSnapshot) predicate,
) async {
  if (predicate(runtime.snapshot)) return runtime.snapshot;
  final result = Completer<RuntimeSnapshot>();
  final subscription = runtime.changes.listen((snapshot) {
    if (!result.isCompleted && predicate(snapshot)) result.complete(snapshot);
  });
  try {
    return await result.future.timeout(tcpWatchdog);
  } finally {
    await subscription.cancel().timeout(tcpWatchdog);
  }
}

Future<Map<String, Object>> _inspect(
  Directory directory, {
  LocalId? savedId,
}) async {
  final storage = await CoreStorage.open(dataDirectory: directory)
      .timeout(tcpWatchdog);
  try {
    final publicHistory = (await storage.history.query().timeout(tcpWatchdog))
        .items;
    final safeExport = await storage.history.exportSummary().timeout(
      tcpWatchdog,
    );
    requireTcpFact(
      !RegExp(r'"(?:target|connection|host|port|portPath|portHint)"\s*:')
              .hasMatch(safeExport.json) &&
          !safeExport.json.contains(InternetAddress.loopbackIPv4.address) &&
          !safeExport.json.contains(tcpFixtureNode),
      'Safe export excludes endpoints and Check-only history',
    );
    requireTcpFact(
      publicHistory.every(
        (run) =>
            run.recordState == DiagnosticRecordState.settled &&
            run.result != null &&
            run.cleanup.aggregate == CleanupState.succeeded,
      ),
      'Independent open reads settled logical results and actual cleanup',
    );
    if (savedId != null) {
      _verifyPing(publicHistory.single);
      requireTcpFact(
        !safeExport.json.contains(savedId.value) &&
            !safeExport.json.contains(_name),
        'Safe export excludes the saved connection ID and name',
      );
    }
    return {
      'runIds': publicHistory.map((run) => run.runId.value).toList(),
      'diagnosticReasons': publicHistory
          .map((run) => run.result!.reason!.name)
          .toList(),
      'safeExport': jsonDecode(safeExport.json) as Object,
    };
  } finally {
    await storage.close().timeout(tcpWatchdog);
  }
}
