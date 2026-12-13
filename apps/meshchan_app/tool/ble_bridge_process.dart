import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, TcpTarget, UsbSerialTarget;
import 'package:sqlite3/sqlite3.dart';

import 'device_scenario.dart' show deviceState, require;
import 'diagnostic_fixture.dart' show diagnosticRequest;

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      !const {
        'normal',
        'denied',
        'worker-loss',
        'root-retired',
      }.contains(args[0]) ||
      !args[1].startsWith('/')) {
    exitCode = 64;
    return;
  }
  final mode = args[0], directory = Directory(args[1]);
  require(
    directory.existsSync() && directory.listSync().isEmpty,
    'owned directory',
  );

  final backend = CompanionFixtureBackend(directory);
  final control = ReceivePort();
  final workerControl = Completer<SendPort>();
  control.listen((message) {
    if (message is SendPort) workerControl.complete(message);
  });
  final observer = control.sendPort;
  final runtime = RuntimeController(
    resolveDirectory: () async => directory.path,
    bleDiscovery: BleDiscoveryOwner(backend),
    entry: mode == 'denied'
        ? runtimeWorkerEntry
        : companionFixtureWorker(observer),
  );
  await runtime.start();
  require(runtime.snapshot.phase == RuntimePhase.ready, 'runtime ready');
  require(backend.nativeCalls == 0, 'passive startup');

  final scan = runtime.startBleScan();
  await backend.scanning.future;
  await scan;
  runtime.stopBleScan();
  await deviceState(
    runtime,
    (snapshot) => snapshot.gate == DeviceGateState.free,
  );
  final selection = runtime.selectBle(
    runtime.bleSnapshot!.candidates.single.id,
  )!;

  if (mode == 'denied') {
    final denied = runtime.startDeviceCheck(
      selection,
      const DeviceCheckOptions(),
    );
    await _refusedUnverified(denied.accepted);
    await deviceState(
      runtime,
      (snapshot) => snapshot.gate == DeviceGateState.free,
    );
    require(
      backend.attempts.isEmpty && runtime.snapshot.deviceCheck == null,
      'no Session or Open',
    );
    await _finish(runtime, backend, control);
    _report({'unverifiedRefused': true, 'exited': true});
    return;
  }

  final worker = await workerControl.future;
  if (mode != 'normal') {
    backend.holdQuery = true;
    final check = runtime.startDeviceCheck(
      selection,
      const DeviceCheckOptions(),
    );
    await check.accepted;
    final attempt = await backend.awaitAttempt(1);
    await attempt.query.future;
    if (mode == 'worker-loss') {
      worker.send(CompanionFixtureControl.exit);
      await deviceState(runtime, (snapshot) => snapshot.workerExited);
      await attempt.canceled.future;
      await backend.observersRetired.future;
      final outcome = await runtime.shutdown();
      require(
        !outcome.canExit && outcome.workerExited && !outcome.resourcesReleased,
        'worker loss is not a storage release report',
      );
      require(
        attempt.retired && attempt.writeCount == 1,
        'root retired held write',
      );
      // Client observation remains quarantined. The harness has received all
      // independent native facts and ends its own process after writing them.
      control.close();
      await backend.dispose();
      _report({
        'workerExitObserved': outcome.workerExited,
        'nativeRetired': attempt.retired,
        'storageReleaseReported': outcome.resourcesReleased,
        'canExit': outcome.canExit,
        'writes': attempt.writeCount,
      });
      await stdout.flush();
      exit(0);
    }
    runtime.reportHostFailure();
    await attempt.canceled.future;
    final outcome = await runtime.shutdown();
    require(
      outcome.canExit && !backend.eventsObserved,
      'worker and root retired',
    );
    final checkResult = runtime.snapshot.deviceCheck!;
    require(
      checkResult.id == check.id &&
          checkResult.settled &&
          checkResult.info == null &&
          checkResult.released &&
          attempt.retired &&
          attempt.writeCount == 1,
      'root retirement settles the held Check and prevents further writes',
    );
    control.close();
    await backend.dispose();
    _report({
      'rootRetired': attempt.retired,
      'exited': outcome.workerExited,
      'released': outcome.resourcesReleased,
      'canExit': outcome.canExit,
      'checkSettled': checkResult.settled,
      'writes': attempt.writeCount,
    });
    return;
  }

  final draft = await runtime.saveDraft(
    title: 'BLE process fixture',
    body: 'Owned recording',
    session: 1,
  );
  final check = runtime.startDeviceCheck(selection, const DeviceCheckOptions());
  await check.accepted;
  await deviceState(
    runtime,
    (snapshot) =>
        snapshot.deviceCheck?.id == check.id &&
        snapshot.gate == DeviceGateState.free,
  );
  require(
    runtime.snapshot.deviceCheck!.info != null,
    'real Session initialized',
  );
  require(runtime.snapshot.deviceCheck!.released, 'check release');
  require(
    backend.attempts.single.writeCount == 2,
    'two initialization commands',
  );

  // A settled BLE exchange can still leave replies on another interface.
  for (final target in [
    UsbSerialTarget(portPath: '/fixture/never-opened'),
    TcpTarget(host: '127.0.0.1', port: 1),
  ]) {
    await _refusedUnverified(
      runtime.startDeviceCheck(target, const DeviceCheckOptions()).accepted,
    );
    await _refusedUnverified(
      runtime.startRecordedDiagnostic(target, diagnosticRequest()).accepted,
    );
  }
  require(
    runtime.snapshot.operation == null,
    'wired refusal precedes registration',
  );
  await runtime.refreshDevicePorts(1);
  final followOn = runtime.startDeviceCheck(
    selection,
    const DeviceCheckOptions(),
  );
  await followOn.accepted;
  await deviceState(
    runtime,
    (snapshot) =>
        snapshot.deviceCheck?.id == followOn.id &&
        snapshot.gate == DeviceGateState.free,
  );
  require(
    runtime.snapshot.deviceCheck!.info != null &&
        runtime.snapshot.deviceCheck!.released,
    'follow-on uses a fresh successful GATT attempt',
  );

  // The pending notify-enable holds all 16 pre-ready credits. The additional
  // complete notification must retire the real attempt without a single write.
  backend.overflowOnEnable = true;
  final overflow = runtime.startDeviceCheck(
    selection,
    const DeviceCheckOptions(),
  );
  await overflow.accepted;
  await deviceState(
    runtime,
    (snapshot) =>
        snapshot.deviceCheck?.id == overflow.id &&
        snapshot.gate == DeviceGateState.free,
  );
  require(
    runtime.snapshot.deviceCheck!.failure?.bleFailure ==
        BleBridgeFailure.receiveOverflow,
    '17th complete frame reported receive-queue overflow',
  );
  require(runtime.snapshot.deviceCheck!.released, 'overflow native release');
  require(backend.attempts.last.writeCount == 0, 'no post-overflow write');
  backend.overflowOnEnable = false;

  backend.holdDisconnect = true;
  backend.holdQuery = true;
  final recording = runtime.startRecordedDiagnostic(
    selection,
    diagnosticRequest(respond: true),
  );
  await recording.accepted;
  final attempt = await backend.awaitAttempt(4);
  await attempt.query.future;
  require(
    attempt.registeredRunsAtCreate == 1,
    'registration committed before native create',
  );
  await deviceState(runtime, (snapshot) => snapshot.operation?.runId != null);
  final shutdown = runtime.shutdown();
  await attempt.canceled.future;
  await deviceState(
    runtime,
    (snapshot) => snapshot.operation?.cancelRequested == true,
  );
  require(
    runtime.snapshot.owner == OwnerFact.held && !runtime.snapshot.workerExited,
    'native release barrier',
  );
  attempt.proveRelease();
  final outcome = await shutdown;
  require(outcome.canExit, 'normal Quit waited for actual exit');
  require(
    runtime.snapshot.operation?.logical == LogicalReason.canceled,
    'intentional cancel preserved',
  );
  require(
    !backend.eventsObserved &&
        runtime.openPortCount == 0 &&
        runtime.pendingCount == 0,
    'observers and ports retired',
  );
  control.close();
  await backend.dispose();
  _report({
    'check': true,
    'followOn': true,
    'mixedRefused': true,
    'creditLimit': 16,
    'registrationBeforeOpen': true,
    'canceled': true,
    'released': outcome.resourcesReleased,
    'exited': outcome.workerExited,
    'draftId': draft.id,
  });
}

Future<void> _refusedUnverified(Future<void> accepted) async {
  try {
    await accepted;
    throw StateError('Start was admitted without qualified evidence');
  } on RuntimeFault catch (error) {
    require(
      error.host == CoordinationFault.commandPathUnverified,
      'unverified refusal',
    );
  }
}

Future<void> _finish(
  RuntimeController runtime,
  CompanionFixtureBackend backend,
  ReceivePort control,
) async {
  final outcome = await runtime.shutdown();
  require(outcome.canExit && !backend.eventsObserved, 'normal Quit');
  control.close();
  await backend.dispose();
}

void _report(Map<String, Object?> value) => stdout.writeln(jsonEncode(value));

enum CompanionFixtureControl { exit, sendHeldReply, sendHeldCheckSnapshot }

enum CompanionFixtureHold { prepare, commit, commitAndCheckSnapshot }

void Function(WorkerBootstrap) companionFixtureWorker(
  SendPort observer, {
  CompanionFixtureHold? holdFirstReply,
  void Function(WorkerBootstrap, RequestEnvelope, SendPort)? beforeShutdown,
}) => (bootstrap) {
  final commands = ReceivePort();
  RequestReply? heldReply;
  SnapshotEvent? heldCheckSnapshot;
  var holdCheckSnapshot =
      holdFirstReply == CompanionFixtureHold.commitAndCheckSnapshot;
  int? commitId;
  var intercepted = false;
  var shutdownObserved = false;
  final dispatcher = WorkerDispatcher(
    bootstrap,
    send: (event) {
      if (!intercepted &&
          event is RequestReply &&
          switch (holdFirstReply) {
            CompanionFixtureHold.prepare => event.value is BleStartPrepared,
            CompanionFixtureHold.commit ||
            CompanionFixtureHold.commitAndCheckSnapshot => event.id == commitId,
            null => false,
          }) {
        intercepted = true;
        heldReply = event;
        observer.send(holdFirstReply);
        return;
      }
      if (holdCheckSnapshot &&
          event is SnapshotEvent &&
          event.snapshot.deviceCheck != null) {
        heldCheckSnapshot = event;
        return;
      }
      bootstrap.events.send(event);
    },
    finish: commands.close,
    bleEvidence: const _ExclusiveFixtureEvidence(),
    enumeratePorts: () => [],
  );
  commands.listen((message) {
    if (message == CompanionFixtureControl.exit) Isolate.exit();
    if (message == CompanionFixtureControl.sendHeldReply) {
      if (heldReply case final reply?) bootstrap.events.send(reply);
      heldReply = null;
      return;
    }
    if (message == CompanionFixtureControl.sendHeldCheckSnapshot) {
      holdCheckSnapshot = false;
      if (heldCheckSnapshot case final snapshot?) {
        bootstrap.events.send(snapshot);
      }
      heldCheckSnapshot = null;
      return;
    }
    if (message case RequestEnvelope(:final id, request: CommitBleStart())) {
      commitId = id;
    }
    if (message case RequestEnvelope(:final generation, :final request)
        when beforeShutdown != null &&
            !shutdownObserved &&
            generation == bootstrap.generation &&
            (request is StopRuntime || request is ShutdownRuntime)) {
      shutdownObserved = true;
      beforeShutdown(bootstrap, message, observer);
    }
    dispatcher.receive(message);
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, commands.sendPort));
  observer.send(commands.sendPort);
  dispatcher.start();
};

final class _ExclusiveFixtureEvidence implements BlePathEvidenceProvider {
  const _ExclusiveFixtureEvidence();

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    if (request.target is! BleTarget) return null;
    return BlePathQuiescence(
      runtime: request.runtime,
      target: request.target,
      path: request.path,
      observedAt: request.now,
      validUntil: request.now + const Duration(minutes: 1),
    );
  }
}

enum CompanionFixtureFailure {
  connect,
  incompatible,
  authentication,
  peerAuthorizationOnSubscribe,
  peerAuthorizationOnWrite,
  authenticationDisconnect,
  authenticationDisconnectDuringSubscription,
  disconnect,
  disconnectDuringSubscription,
  subscriptionLost,
  subscriptionLostFromValue,
  write,
}

final class CompanionFixtureBackend implements BleBackend {
  CompanionFixtureBackend(
    this.directory, {
    this.sameNamePeers = false,
    this.onTaskCommand,
  }) {
    _events.onCancel = () => observersRetired.complete();
  }

  final Directory directory;
  final bool sameNamePeers;
  final Future<void> Function(CompanionFixtureConnection, Uint8List)?
  onTaskCommand;
  final _events = StreamController<BleEvent>.broadcast(sync: true);
  final scanning = Completer<void>();
  final observersRetired = Completer<void>();
  final attempts = <CompanionFixtureConnection>[];
  final _waiters = <int, Completer<CompanionFixtureConnection>>{};
  bool overflowOnEnable = false,
      suppressResults = false,
      holdQuery = false,
      holdDisconnect = false,
      holdResponses = false,
      holdSubscription = false,
      holdConnect = false;
  CompanionFixtureFailure? failure;
  int _sequence = 0, nativeCalls = 0;
  bool get eventsObserved => _events.hasListener;
  int nextSequence() => ++_sequence;
  void publish(BleEvent event) => _events.add(event);
  Future<void> dispose() => _events.close();

  Future<CompanionFixtureConnection> awaitAttempt(int ordinal) {
    if (ordinal <= attempts.length) return Future.value(attempts[ordinal - 1]);
    return (_waiters[ordinal] ??= Completer()).future;
  }

  static const _ready = BleBackendSnapshot(
    state: BleAdapterState.poweredOn,
    authorization: BleAuthorization.allowedAlways,
    centralAllocations: 1,
    peripheralAllocations: 0,
  );

  @override
  Stream<BleEvent> get events => _events.stream;

  @override
  bool get hasConnectionResources =>
      attempts.any((attempt) => !attempt.retired);

  @override
  Future<BleBackendSnapshot> snapshot() async {
    nativeCalls++;
    return _ready;
  }

  @override
  Future<BleBackendSnapshot> activate() async {
    nativeCalls++;
    return _ready;
  }

  @override
  Future<void> startScan(int generation, List<String> services) async {
    nativeCalls++;
    if (suppressResults) {
      if (!scanning.isCompleted) scanning.complete();
      return;
    }
    publish(
      BleDiscovery(
        nextSequence(),
        generation: generation,
        peripheral: 1,
        peerIdentity: '79EAA38B-0CD2-4F81-A478-DF9789FD378D',
        name: 'DISCOVERY_ONLY_FIXTURE',
        rssi: sameNamePeers ? -45 : null,
      ),
    );
    if (sameNamePeers) {
      publish(
        BleDiscovery(
          nextSequence(),
          generation: generation,
          peripheral: 2,
          peerIdentity: '79EAA38B-0CD2-4F81-A478-DF9789FD378E',
          name: 'DISCOVERY_ONLY_FIXTURE',
          rssi: -45,
        ),
      );
    }
    if (!scanning.isCompleted) scanning.complete();
  }

  @override
  Future<BleScanStop> stopScan(int generation) async =>
      const BleScanStop(stopped: true, observerSettled: true);

  @override
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  }) async {
    require(
      initializationCutoff != null && evidenceCutoff != null,
      'bridged Open supplies native initialization and evidence cutoffs',
    );
    nativeCalls++;
    final database = sqlite3.open(
      '${directory.path}/meshchan.sqlite',
      mode: OpenMode.readOnly,
    );
    final int registeredRuns;
    try {
      registeredRuns =
          database
                  .select('SELECT COUNT(*) AS total FROM stored_runs')
                  .single['total']
              as int;
    } finally {
      database.close();
    }
    final attempt = CompanionFixtureConnection(
      this,
      generation,
      peripheral,
      registeredRuns,
      failure,
    );
    attempts.add(attempt);
    _waiters.remove(attempts.length)?.complete(attempt);
    return attempt;
  }

  @override
  BleConnectionCleanup? cleanupForConnection(int generation) =>
      attempts.where((attempt) => attempt.generation == generation).firstOrNull;
}

final class CompanionFixtureConnection implements BleConnection {
  @override
  void fenceDispatch() {}

  CompanionFixtureConnection(
    this.backend,
    this.generation,
    this.peripheral,
    this.registeredRunsAtCreate,
    this.failure,
  );

  final CompanionFixtureBackend backend;
  @override
  final int generation, peripheral;
  final int registeredRunsAtCreate;
  final CompanionFixtureFailure? failure;
  final query = Completer<void>();
  final appStart = Completer<void>();
  final connecting = Completer<void>();
  final subscribing = Completer<void>();
  final canceled = Completer<void>();
  final _heldConnect = Completer<void>();
  final _heldWrite = Completer<void>();
  final _heldEnable = Completer<bool>();
  final _submitted = <int>{};
  bool _subscribed = false;
  bool retired = false;
  @override
  BleRelease release = BleRelease.pending;
  int get writeCount => _submitted.length;

  @override
  Set<BleOperation> get pendingOperations => const {};
  @override
  Set<int> get pendingWrites => const {};

  @override
  BleWriteSubmission submission(int operation) => _submitted.contains(operation)
      ? BleWriteSubmission.submitted
      : BleWriteSubmission.notSubmitted;

  @override
  Future<void> connect() async {
    connecting.complete();
    if (failure == CompanionFixtureFailure.connect) {
      throw const BleBackendException(BleFailure.operationFailed);
    }
    if (backend.holdConnect) return _heldConnect.future;
    backend.publish(
      BleConnected(
        backend.nextSequence(),
        generation: generation,
        peripheral: peripheral,
      ),
    );
  }

  @override
  Future<void> discoverServices() async {}

  @override
  Future<List<BleGattService>> discoverCharacteristics() async =>
      failure == CompanionFixtureFailure.incompatible
      ? []
      : [
          BleGattService(
            instance: 1,
            uuid: BleDiscoveryOwner.companionService,
            characteristics: [
              _characteristic(2, '6E400002-B5A3-F393-E0A9-E50E24DCCA9E', 0x08),
              _characteristic(3, '6E400003-B5A3-F393-E0A9-E50E24DCCA9E', 0x10),
            ],
          ),
        ];

  BleGattCharacteristic _characteristic(
    int instance,
    String uuid,
    int properties,
  ) => BleGattCharacteristic(
    generation: generation,
    service: 1,
    instance: instance,
    uuid: uuid,
    properties: properties,
    notifying: false,
  );

  @override
  Future<int> maximumWriteLength(BleWriteType type) async => 176;

  @override
  Future<bool> setNotify(
    BleGattCharacteristic characteristic,
    bool enabled,
  ) async {
    if (!enabled) return false;
    subscribing.complete();
    if (failure == CompanionFixtureFailure.authentication) {
      throw const BleBackendException(BleFailure.authentication);
    }
    if (failure == CompanionFixtureFailure.peerAuthorizationOnSubscribe) {
      throw const BleBackendException(BleFailure.peerAuthorization);
    }
    if (failure == CompanionFixtureFailure.disconnectDuringSubscription) {
      _disconnect();
      return _heldEnable.future;
    }
    if (failure ==
        CompanionFixtureFailure.authenticationDisconnectDuringSubscription) {
      _disconnect(error: BleFailure.authentication);
      return _heldEnable.future;
    }
    if (enabled && backend.overflowOnEnable) {
      // The reply remains pending even after all synthetic notifications.
      scheduleMicrotask(() {
        for (var index = 0; index < 17; index++) {
          _notification(Uint8List.fromList([0x83]));
        }
      });
      return _heldEnable.future;
    }
    _subscribed = backend.holdSubscription ? await _heldEnable.future : true;
    return _subscribed;
  }

  void confirmSubscription() => _heldEnable.complete(true);

  void notifyTaskFrame(Uint8List bytes) => _notification(bytes);

  Future<void> holdTaskWriteUntilRelease() => _heldWrite.future;

  void _notification(Uint8List bytes, {bool notifying = true}) =>
      backend.publish(
        BleNotification(
          backend.nextSequence(),
          generation: generation,
          peripheral: peripheral,
          service: 1,
          characteristic: 3,
          notifying: notifying,
          bytes: bytes,
        ),
      );

  @override
  Future<void> write(
    int operation,
    BleGattCharacteristic characteristic,
    Uint8List bytes, {
    Duration? writeCutoff,
    Duration? evidenceCutoff,
  }) async {
    require(
      writeCutoff != null,
      'every bridged write carries its Session cutoff',
    );
    _submitted.add(operation);
    require(bytes.length <= 176, 'one complete inner frame');
    require(_subscribed, 'notification confirmed before initialization write');
    switch (bytes.first) {
      case 0x16:
        query.complete();
        if (backend.holdQuery) return _heldWrite.future;
        if (failure == CompanionFixtureFailure.write) {
          throw const BleBackendException(BleFailure.operationFailed);
        }
        switch (failure) {
          case CompanionFixtureFailure.disconnect:
            _disconnect();
          case CompanionFixtureFailure.authenticationDisconnect:
            _disconnect(error: BleFailure.authentication);
          case CompanionFixtureFailure.peerAuthorizationOnWrite:
            throw const BleBackendException(BleFailure.peerAuthorization);
          case CompanionFixtureFailure.subscriptionLost:
            backend.publish(
              BleNotifyState(
                backend.nextSequence(),
                generation: generation,
                peripheral: peripheral,
                service: 1,
                characteristic: 3,
                notifying: false,
              ),
            );
          case CompanionFixtureFailure.subscriptionLostFromValue:
            replyToQuery(notifying: false);
          default:
            if (!backend.holdResponses) replyToQuery();
        }
      case 0x01:
        appStart.complete();
        if (!backend.holdResponses) replyToAppStart();
      case 0x0a || 0x3e:
        if (backend.onTaskCommand case final command?) {
          await command(this, bytes);
          return;
        }
        throw StateError('Unexpected synthetic task command');
      default:
        throw StateError('Unexpected synthetic command');
    }
  }

  void _disconnect({BleFailure? error}) => backend.publish(
    BleTerminal(
      backend.nextSequence(),
      generation: generation,
      peripheral: peripheral,
      reason: BleTerminalReason.disconnected,
      localRequested: false,
      release: BleRelease.pending,
      error: error,
    ),
  );

  void replyToQuery({bool notifying = true}) => _notification(
    Uint8List(82)..setRange(0, 8, [0x0d, 14, 25, 8, 0x78, 0x56, 0x34, 0x12]),
    notifying: notifying,
  );

  void replyToAppStart() => _notification(
    Uint8List.fromList([
      0x05,
      1,
      20,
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
      ...ascii.encode('PROTOCOL_ONLY_FIXTURE'),
    ]),
  );

  @override
  Future<BleRelease> cancel() async {
    require(!canceled.isCompleted, 'native cancel once');
    canceled.complete();
    if (!backend.holdDisconnect) scheduleMicrotask(proveRelease);
    return release;
  }

  void proveRelease() {
    release = BleRelease.released;
    backend.publish(
      BleTerminal(
        backend.nextSequence(),
        generation: generation,
        peripheral: peripheral,
        reason: BleTerminalReason.disconnected,
        localRequested: true,
        release: release,
      ),
    );
    if (!_heldConnect.isCompleted) _heldConnect.complete();
    if (!_heldWrite.isCompleted) _heldWrite.complete();
    if (!_heldEnable.isCompleted) _heldEnable.complete(false);
  }

  @override
  Future<BleRelease> retire() async {
    if (release == BleRelease.released) retired = true;
    return release;
  }
}
