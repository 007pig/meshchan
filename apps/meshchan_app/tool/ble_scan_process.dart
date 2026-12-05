import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';

import 'device_scenario.dart' show deviceState, require;

/// No platform access. The production root and worker own this fixture's
/// discovery and SQLite lifetimes respectively.
Future<void> main(List<String> args) async {
  if (args.length != 1 || !args.single.startsWith('/')) {
    exitCode = 64;
    return;
  }
  final directory = Directory(args.single);
  if (!directory.existsSync() || directory.listSync().isNotEmpty) {
    exitCode = 64;
    return;
  }
  final backend = _ControlledScan();
  final runtime = RuntimeController(
    resolveDirectory: () async => directory.path,
    bleDiscovery: BleDiscoveryOwner(backend),
  );
  await runtime.start();
  require(runtime.snapshot.phase == RuntimePhase.ready, 'worker ready');
  final scan = runtime.startBleScan();
  final generation = await backend.started.future;
  await scan;
  require(runtime.snapshot.gate == DeviceGateState.occupied, 'scan owns gate');
  final draft = await runtime.saveDraft(
    title: 'Offline during discovery',
    body: 'First\r\n第二行 🙂\nLast\rEnd',
    session: 1,
  );
  final history = await runtime.historyRequest(
    const QueryHistory(HistorySelection()),
  );
  require((history as HistoryPageValue).page.items.isEmpty, 'no scan history');

  var done = false;
  final closing = runtime.shutdown().then((outcome) {
    done = true;
    return outcome;
  });
  require(await backend.stopping.future == generation, 'matching stop');
  await deviceState(runtime, (snapshot) => snapshot.stopReceived);
  require(!done && !runtime.snapshot.workerExited, 'shutdown still pending');
  require(runtime.snapshot.owner == OwnerFact.held, 'SQLite still held');
  require(
    runtime.snapshot.gate == DeviceGateState.occupied,
    'scan gate still held',
  );
  stdout.writeln(jsonEncode({'held': true, 'draftId': draft.id}));
  await stdout.flush();

  final command = await stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first;
  require(command == 'release', 'test release');
  backend.release.complete(
    const BleScanStop(stopped: true, observerSettled: true),
  );
  final outcome = await closing;
  require(outcome.canExit, 'normal quit');
  require(
    runtime.openPortCount == 0 && runtime.pendingCount == 0,
    'client drained',
  );
  require(
    runtime.snapshot.gate == DeviceGateState.free,
    'worker gate released',
  );
  require(runtime.snapshot.owner == OwnerFact.released, 'SQLite released');
  require(!backend.eventsObserved, 'retired root event subscription');
  await backend.close();
  stdout.writeln(
    jsonEncode({
      'released': outcome.resourcesReleased,
      'exited': outcome.workerExited,
      'ports': runtime.openPortCount,
      'pending': runtime.pendingCount,
    }),
  );
}

final class _ControlledScan implements BleBackend {
  static const _ready = BleBackendSnapshot(
    state: BleAdapterState.poweredOn,
    authorization: BleAuthorization.allowedAlways,
    centralAllocations: 1,
    peripheralAllocations: 0,
  );
  final _events = StreamController<BleEvent>.broadcast();
  final started = Completer<int>();
  final stopping = Completer<int>();
  final release = Completer<BleScanStop>();

  bool get eventsObserved => _events.hasListener;
  Future<void> close() => _events.close();

  @override
  Stream<BleEvent> get events => _events.stream;

  @override
  Future<BleBackendSnapshot> snapshot() async => const BleBackendSnapshot(
    state: BleAdapterState.uninitialized,
    authorization: BleAuthorization.unknown,
    centralAllocations: 0,
    peripheralAllocations: 0,
  );

  @override
  Future<BleBackendSnapshot> activate() async {
    require(eventsObserved, 'observe before activate');
    return _ready;
  }

  @override
  Future<void> startScan(int generation, List<String> services) async {
    require(
      generation > 0 &&
          services.length == 1 &&
          services.single == '6E400001-B5A3-F393-E0A9-E50E24DCCA9E',
      'filtered scan',
    );
    started.complete(generation);
  }

  @override
  Future<BleScanStop> stopScan(int generation) {
    if (!stopping.isCompleted) stopping.complete(generation);
    return release.future;
  }

  @override
  bool get hasConnectionResources => false;

  @override
  BleConnectionCleanup? cleanupForConnection(int generation) => null;

  @override
  Future<BleConnection> createConnection({
    required int generation,
    required int scanGeneration,
    required int peripheral,
    Duration? initializationCutoff,
    Duration? evidenceCutoff,
  }) async => throw StateError('Discovery must not create a connection');
}
