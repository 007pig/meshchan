part of 'tcp_process.dart';

// Only expected values cross session boundaries. Device operations always
// read their target and source from the current confirmation.
TcpTarget _selected(
  RuntimeController runtime,
  SavedSource expected,
  TcpTarget endpoint,
) {
  final target = runtime.connections.target;
  requireTcpFact(
    target == endpoint &&
        expected.generation == runtime.generation &&
        runtime.connections.source == expected,
    'The current saved selection matches the owned endpoint and source',
  );
  return target as TcpTarget;
}

Future<({T value, Map<String, Object> release})> _session<T>(
  Directory directory,
  Future<T> Function(RuntimeController) body, {
  _PeerOwner? owner,
}) async {
  final runtime = RuntimeController(
    entry: owner?.entry ?? runtimeWorkerEntry,
    resolveDirectory: () async => directory.path,
    deadline: tcpWatchdog,
  );
  late final T value;
  late final ShutdownOutcome shutdown;
  try {
    await runtime.start().timeout(tcpWatchdog);
    requireTcpFact(
      runtime.snapshot.owner == OwnerFact.held,
      'Exclusive storage ownership',
    );
    value = await body(runtime);
  } finally {
    owner?.close();
    shutdown = await runtime.shutdown().timeout(tcpWatchdog);
    requireTcpFact(
      shutdown.canExit &&
          shutdown.resourcesReleased &&
          shutdown.workerExited &&
          runtime.snapshot.owner == OwnerFact.released &&
          runtime.pendingCount == 0 &&
          runtime.openPortCount == 0,
      'Normal shutdown, released ownership, worker exit and disposed ports',
    );
  }
  return (
    value: value,
    release: {
      'resourcesReleased': shutdown.resourcesReleased,
      'workerExited': shutdown.workerExited,
      'pendingRequests': runtime.pendingCount,
      'receivePorts': runtime.openPortCount,
    },
  );
}

Future<List<DiagnosticRun>> _history(RuntimeController runtime) async {
  final value =
      await runtime
              .historyRequest(const QueryHistory(HistorySelection()))
              .timeout(tcpWatchdog)
          as HistoryPageValue;
  requireTcpFact(value.page.nextCursor == null, 'Complete fixture History');
  return value.page.items;
}

void _verifyPing(DiagnosticRun run) {
  final result = run.result;
  requireTcpFact(
    run.recordState == DiagnosticRecordState.settled &&
        run.cleanup.aggregate == CleanupState.succeeded &&
        result is PingSummary &&
        result.reason == LogicalReason.completed &&
        result.matchingPongObserved == true &&
        result.exactContentValidated == true &&
        result.roundTripSucceeded == true &&
        result.send?.localOkObserved == true &&
        result.send?.deviceAcceptanceConfirmed == true,
    'Settled Ping with exact PONG, local OK, and successful cleanup',
  );
}

const _name = 'Owned saved loopback';

Future<void> _restore(
  RuntimeController runtime,
  LocalId id,
  TcpTarget endpoint,
) async {
  final session = runtime.connections;
  await session.restore();
  final content = session.candidate?.content;
  requireTcpFact(
    session.phase == ConnectionPhase.pending &&
        session.candidate?.id == id &&
        content is TcpConnectionContent &&
        content.name == _name &&
        content.host == endpoint.host &&
        content.port == endpoint.port &&
        session.target == null &&
        session.source == null &&
        (await session.lastUsed()).id == id,
    'The committed endpoint restores only as a pending candidate',
  );
}

Future<Map<String, Object>> _exerciseSaved(Directory directory) async {
  final listener = await OwnedTcpLoopback.bind().timeout(tcpWatchdog);
  try {
    final endpoint = listener.target;
    final setup = await _session(directory, (runtime) async {
      final session = runtime.connections;
      await session.restore();
      requireTcpFact(
        (await _history(runtime)).isEmpty &&
            (await session.list()).items.isEmpty,
        'Empty fixture',
      );
      final row = await session.save(
        TcpConnectionContent(
          name: _name,
          host: endpoint.host,
          port: endpoint.port,
        ),
      );
      await session.read(row.id);
      requireTcpFact(
        session.target == null &&
            session.source == null &&
            (await session.lastUsed()).id == null,
        'No selection from Save or Open',
      );
      await session.confirmTcp();
      requireTcpFact(
        session.target == endpoint &&
            session.source?.id == row.id &&
            (await session.lastUsed()).id == row.id,
        'Explicit first use',
      );
      return row.id;
    });
    final id = setup.value;
    requireTcpFact(listener.peers.isEmpty, 'Setup and Quit stayed offline');

    // Keep private comparison data inside the driver's disposable directory.
    final receipt = File('${directory.path}/saved-expected');
    await receipt.create(exclusive: true);
    await receipt.writeAsString(jsonEncode([id.value, endpoint.port]));

    final stages = <List<int>>[];
    final owner = _PeerOwner();
    final result = await _session(directory, (runtime) async {
      await _restore(runtime, id, endpoint);
      await runtime.connections.confirmTcp();
      final source = runtime.connections.source!;
      requireTcpFact(source.id == id, 'Restored source ID');

      Future<void> observe(int connections, String? runId) async {
        final rows = await _history(runtime);
        final operation = runtime.snapshot.operation;
        final registrations =
            operation?.saves
                .where(
                  (save) =>
                      save.phase == RecordingPhase.registration &&
                      save.state == RecordingSaveState.committed,
                )
                .length ??
            0;
        _selected(runtime, source, endpoint);
        requireTcpFact(
          (await runtime.connections.lastUsed()).id == id &&
              runtime.snapshot.gate == DeviceGateState.free &&
              listener.peers.length == connections &&
              (runId == null
                  ? operation == null && rows.isEmpty
                  : registrations == 1 && rows.single.runId.value == runId),
          'Connection count, saved pointer, registration and History agree',
        );
        if (runId != null) _verifyPing(rows.single);
        final closed = await Future.wait(
          listener.peers.map((peer) => peer.disconnected),
        ).timeout(tcpWatchdog);
        stages.add([
          listener.peers.length,
          closed.length,
          registrations,
          rows.length,
        ]);
      }

      await observe(0, null);
      final check = await _check(runtime, listener, saved: source);
      await observe(1, null);
      await owner.retired(listener);
      final ping = await _ping(runtime, listener, saved: source);
      await observe(2, ping.runId!);
      return {
        'runIds': [ping.runId!],
        'checkAttemptIds': [check.id],
        'diagnosticAttemptIds': [ping.attemptId!],
        'diagnosticReasons': [ping.logical!.name],
      };
    }, owner: owner);
    requireTcpFact(listener.peers.length == 2, 'No extra socket through Quit');
    return {
      ...result.value,
      ...result.release,
      'stages': stages,
      'accepted': listener.peers.length,
      'clientEof': stages.last[1],
    };
  } finally {
    await listener.close().timeout(tcpWatchdog);
  }
}

Future<Map<String, Object>> _inspectSaved(Directory directory) async {
  final expected = jsonDecode(
    await File('${directory.path}/saved-expected').readAsString(),
  ) as List;
  final id = LocalId(expected.first as String);
  final endpoint = TcpTarget(
    host: InternetAddress.loopbackIPv4.address,
    port: expected.last as int,
  );
  final result = await _inspect(directory, savedId: id);
  // Only after closing the independent Core handle can the App own it again.
  await _session(directory, (runtime) async {
    await _restore(runtime, id, endpoint);
    final run = (await _history(runtime)).single;
    _verifyPing(run);
    requireTcpFact(
      run.runId.value == (result['runIds'] as List).single,
      'App and independent History agree',
    );
  });
  return {...result, 'pendingRestore': true};
}
