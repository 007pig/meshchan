import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../tool/ble_recorded_peer.dart';
import '../../tool/ble_recorded_storage.dart';
import '../../tool/device_scenario.dart' show deviceState;
import '../support/connection_barrier.dart';

const _name = 'SAVED_BLE_NAME_ONLY';
const _hint = 'LOCAL_HINT_ONLY';

enum _Hold { prepareReply, workerCommit, rootCommitAndOpen, rootOpen }

void main() {
  for (final hold in _Hold.values) {
    for (final saved in [true, false]) {
      for (final record in [false, true]) {
        test(
          'Switch from BLE at ${hold.name}, saved=$saved, Responder=$record',
          () async {
            final directory = await _directory();
            final profiles = await seedRecordedPresets(directory);
            final backend = recordedBackend(directory, BleRecordedPeer([]));
            final events = ReceivePort();
            final messages = StreamIterator(events);
            final runtime = RuntimeController(
              resolveDirectory: () async => directory.path,
              bleDiscovery: BleDiscoveryOwner(backend),
              entry: _relay(events.sendPort, hold),
            );
            final device = DeviceModel(runtime);
            final diagnostics = DiagnosticsModel(runtime, device);
            SendPort? control;
            LocalId? pointer;
            String? run;
            final admitted =
                hold == _Hold.rootCommitAndOpen || hold == _Hold.rootOpen;
            try {
              await runtime.start();
              expect(await messages.moveNext(), isTrue);
              control = messages.current as SendPort;
              if (saved) {
                pointer = (await runtime.connections.save(
                  BleConnectionContent(name: _name, hint: _hint),
                )).id;
                await runtime.connections.read(pointer);
                await _select(runtime);
              } else {
                device.selectMode(DeviceConnectionMode.ble);
                await _scan(runtime);
                device.selectBle(runtime.bleSnapshot!.candidates.single.id);
              }
              final original = device.selectedTarget! as BleTarget;
              final calls = backend.nativeCalls;
              if (record) {
                diagnostics.changeOperation(DiagnosticOperation.respond);
                await diagnostics.select(profiles[DiagnosticOperation.respond]);
                expect(diagnostics.canStart, isTrue);
              } else {
                expect(device.canCheck, isTrue);
              }
              final start = record
                  ? diagnostics.startDiagnostic()
                  : device.check();
              expect(await messages.moveNext(), isTrue);
              expect(messages.current, isA<Duration>());
              if (admitted) await start;
              expect(runtime.switchReleased, isFalse);
              device.stopAndSwitch(
                device.switchIdentity!,
                manual: DeviceConnectionMode.tcp,
              );
              expect(device.canAccess, isFalse);
              // Let scoped Cancel win over the delayed Commit or install
              // the Close tombstone before the ordered Open reaches root.
              await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
              if (hold == _Hold.prepareReply) {
                await start;
                await runtime.request(const GetStatus());
                // The Worker has retired the reservation, but delivery of
                // RetirePreflight on the separate ordered lane is still held.
                expect(runtime.pendingCount, 0);
                expect(runtime.switchReleased, isFalse);
                expect(device.mode, DeviceConnectionMode.ble);
                expect(device.switchDestination, isNotNull);
              }
              control.send(_Release.resume);
              await start;
              await runtime.request(const GetStatus());
              await deviceState(runtime, (_) => runtime.switchReleased);
              expect(device.mode, DeviceConnectionMode.tcp);
              expect(device.switchDestination, isNull);
              expect(runtime.resolveBleSelection(original), isNull);
              expect(device.selectedTarget, isNull);
              expect(runtime.deviceIntentCount, 1);
              control.send(_Release.counts);
              expect(await messages.moveNext(), isTrue);
              expect(messages.current, (
                opens: admitted ? 1 : 0,
                attempt: admitted ? 1 : 0,
                records: record && admitted ? 1 : 0,
              ));
              expect(backend.nativeCalls, calls);
              expect(backend.attempts, isEmpty);
              if (!admitted) {
                expect(runtime.snapshot.operation, isNull);
                expect(runtime.snapshot.deviceCheck, isNull);
              } else if (record) {
                final result = diagnostics.matchingAttempt!;
                expect(result.resourcesReleased, isTrue);
                expect(result.logical, LogicalReason.canceled);
                expect(diagnostics.frozenTarget, original);
                run = result.runId!;
              } else {
                expect(device.checkAttempt!.target, original);
                expect(device.checkAttempt!.gateReleased, isTrue);
                expect(device.checkAttempt!.cancelApplied, isTrue);
              }
            } finally {
              control?.send(_Release.resume);
              diagnostics.dispose();
              device.dispose();
              expect((await runtime.shutdown()).canExit, isTrue);
              await messages.cancel();
              events.close();
              await backend.dispose();
            }
            final storage = await CoreStorage.open(dataDirectory: directory);
            try {
              expect((await storage.connections.lastUsed()).id, pointer);
              final rows = (await storage.history.query()).items;
              expect(rows.map((r) => r.runId.value), [?run]);
            } finally {
              await storage.close();
            }
          },
        );
      }
    }
  }

  test(
    'BLE-08 saved selection supplies no evidence after a scan or restart',
    () async {
      final directory = await _directory();
      LocalId? id;
      for (final restart in [false, true]) {
        final backend = recordedBackend(directory, BleRecordedPeer([]));
        final runtime = RuntimeController(
          resolveDirectory: () async => directory.path,
          bleDiscovery: BleDiscoveryOwner(backend),
        );
        try {
          await runtime.start();
          final connections = runtime.connections;
          if (!restart) {
            id = (await connections.save(
              BleConnectionContent(name: _name, hint: _hint),
            )).id;
          }
          await connections.read(id!);
          expect(connections.target, isNull);
          expect(backend.nativeCalls, 0);
          for (var scan = 0; scan < 2; scan++) {
            await _select(runtime);
            final count = backend.nativeCalls;
            final target = connections.target! as BleTarget;
            final denied = throwsA(
              isA<RuntimeFault>().having(
                (error) => error.host,
                'reason',
                CoordinationFault.commandPathUnverified,
              ),
            );
            await expectLater(
              runtime
                  .startDeviceCheck(
                    target,
                    const DeviceCheckOptions(),
                    source: connections.source,
                  )
                  .accepted,
              denied,
            );
            await expectLater(
              runtime
                  .startRecordedDiagnostic(
                    target,
                    PingParameterRequest(content: fixturePingBytes),
                    source: connections.source,
                  )
                  .accepted,
              denied,
            );
            expect(connections.target, target);
            expect(runtime.snapshot.operation, isNull);
            expect(runtime.snapshot.deviceCheck, isNull);
            expect(backend.attempts, isEmpty);
            expect(backend.nativeCalls, count);
          }
        } finally {
          expect((await runtime.shutdown()).canExit, isTrue);
          await backend.dispose();
        }
        await _verify(directory, id, []);
      }
    },
  );

  for (final record in [false, true]) {
    for (final restore in [false, true]) {
      for (final hold in [_Hold.prepareReply, _Hold.rootCommitAndOpen]) {
        test(
          'Manual BLE replacement at ${hold.name}, recording=$record, restore=$restore',
          () async {
            final directory = await _directory();
            final profiles = await seedRecordedPresets(directory);
            final profile = LocalId(profiles[DiagnosticOperation.ping]!);
            final beforeCommit = hold == _Hold.prepareReply;
            final backend = recordedBackend(
              directory,
              BleRecordedPeer([
                record && !beforeCommit
                    ? RecordedPeerMode.ping
                    : RecordedPeerMode.check,
              ]),
            );
            final events = ReceivePort();
            final messages = StreamIterator(events);
            final runtime = RuntimeController(
              resolveDirectory: () async => directory.path,
              bleDiscovery: BleDiscoveryOwner(backend),
              entry: _relay(events.sendPort, hold),
            );
            SendPort? control;
            late final LocalId id;
            late final BleTarget target;
            try {
              await runtime.start();
              expect(await messages.moveNext(), isTrue);
              control = messages.current as SendPort;
              final connections = runtime.connections;
              id = (await connections.save(
                TcpConnectionContent(
                  name: _name,
                  host: 'saved.invalid',
                  port: 1234,
                ),
              )).id;
              await connections.read(id);
              await connections.confirmTcp();
              await connections.useManual();
              await _scan(runtime);
              final row = runtime.bleSnapshot!.candidates.single.id;
              target = runtime.selectBle(row)!;
              final count = backend.nativeCalls;
              final accepted = record
                  ? runtime
                        .startRecordedDiagnostic(
                          target,
                          PingParameterRequest(
                            profileId: profile,
                            content: fixturePingBytes,
                          ),
                        )
                        .accepted
                  : runtime
                        .startDeviceCheck(target, const DeviceCheckOptions())
                        .accepted;
              final outcome = accepted.then<RuntimeFault?>(
                (_) => null,
                onError: (Object error) => RuntimeFault.from(error),
              );
              expect(await messages.moveNext(), isTrue);
              final cutoff = messages.current as Duration;
              if (!beforeCommit) expect(await outcome, isNull);
              expect(runtime.snapshot.gate, DeviceGateState.occupied);
              if (restore) {
                await connections.restore();
              } else {
                await connections.read(id);
              }
              expect(connections.candidate?.id, id);
              expect(connections.target, isNull);
              expect(runtime.resolveBleSelection(target), isNull);
              final gateAtReplacement = runtime.snapshot.gate;
              control.send(_Release.resume);
              if (beforeCommit) {
                expect((await outcome)?.host, CoordinationFault.staleRequest);
                expect(gateAtReplacement, DeviceGateState.free);
                // The delayed Prepared reply precedes this round trip.
                await runtime.request(const GetStatus());
                expect(runtime.bleClock.now(), lessThan(cutoff));
                expect(backend.nativeCalls, count);
                expect(backend.attempts, isEmpty);
                expect(runtime.snapshot.operation, isNull);
                expect(runtime.snapshot.deviceCheck, isNull);
                expect(_runs(directory), isEmpty);
                await connections.useManual();
                final fresh = runtime.selectBle(row)!;
                expect(fresh, isNot(target));
                await runtime
                    .startDeviceCheck(fresh, const DeviceCheckOptions())
                    .accepted;
              } else {
                expect(gateAtReplacement, DeviceGateState.occupied);
              }
              await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
              expect(backend.attempts.single.retired, isTrue);
              if (record && !beforeCommit) {
                expect(runtime.snapshot.operation!.resourcesReleased, isTrue);
                expect(backend.attempts.single.registeredRunsAtCreate, 1);
              } else {
                expect(runtime.snapshot.deviceCheck!.failure, isNull);
                expect(runtime.snapshot.deviceCheck!.released, isTrue);
              }
            } finally {
              control?.send(_Release.resume);
              expect((await runtime.shutdown()).canExit, isTrue);
              await messages.cancel();
              events.close();
              await backend.dispose();
            }
            await _verify(directory, id, [
              id.value,
              target.selectionId,
            ], profile: record && !beforeCommit ? profile : null);
          },
        );
      }
    }
  }

  for (final hold in [
    _Hold.workerCommit,
    _Hold.rootCommitAndOpen,
    _Hold.rootOpen,
  ]) {
    for (final record in [false, true]) {
      for (final delete in [false, true]) {
        test(
          'Saved BLE ${hold.name} across mutation, recording=$record, delete=$delete',
          () async {
            final directory = await _directory();
            final profiles = await seedRecordedPresets(directory);
            final profile = LocalId(profiles[DiagnosticOperation.ping]!);
            final peer = BleRecordedPeer([
              record ? RecordedPeerMode.ping : RecordedPeerMode.check,
            ]);
            final backend = recordedBackend(directory, peer);
            final events = ReceivePort();
            final messages = StreamIterator(events);
            Future<T> next<T>() async {
              expect(await messages.moveNext(), isTrue);
              return messages.current as T;
            }

            final runtime = RuntimeController(
              resolveDirectory: () async => directory.path,
              bleDiscovery: BleDiscoveryOwner(backend),
              entry: _relay(events.sendPort, hold),
            );
            SendPort? control;
            late final LocalId id;
            late final BleTarget target;
            try {
              await runtime.start();
              control = await next<SendPort>();
              final connections = runtime.connections;
              id = (await connections.save(
                BleConnectionContent(name: _name, hint: _hint),
              )).id;
              await connections.read(id);
              expect(backend.nativeCalls, 0);
              await _select(runtime);
              target = connections.target! as BleTarget;
              final source = connections.source!;
              expect(source.generation, runtime.generation);
              expect(source.id, id);
              expect(runtime.resolveBleSelection(target), isNotNull);
              final count = backend.nativeCalls;
              Future<void> start() => record
                  ? runtime
                        .startRecordedDiagnostic(
                          target,
                          PingParameterRequest(
                            profileId: profile,
                            content: fixturePingBytes,
                          ),
                          source: source,
                        )
                        .accepted
                  : runtime
                        .startDeviceCheck(
                          target,
                          const DeviceCheckOptions(),
                          source: source,
                        )
                        .accepted;

              final accepted = start();
              final cutoff = await next<Duration>();
              final preparedOnly = hold == _Hold.workerCommit;
              if (!preparedOnly) await accepted;
              expect(runtime.snapshot.gate, DeviceGateState.occupied);
              final change = delete
                  ? connections.delete(id)
                  : connections.save(
                      BleConnectionContent(name: 'Renamed'),
                      id: id,
                    );
              expect(connections.phase, ConnectionPhase.changing);
              expect(connections.target, isNull);
              expect(connections.source, isNull);
              await change;
              if (delete) {
                expect(connections.candidate, isNull);
              } else {
                expect(connections.phase, ConnectionPhase.pending);
                expect(connections.candidate!.id, id);
                expect(connections.candidate!.content.name, 'Renamed');
              }
              expect((await connections.lastUsed()).id, delete ? null : id);
              expect(connections.target, isNull);
              expect(connections.source, isNull);
              expect(runtime.resolveBleSelection(target), isNull);
              expect(backend.nativeCalls, count);
              expect(backend.attempts, isEmpty);
              expect(runtime.bleClock.now(), lessThan(cutoff));
              final rows = _runs(directory);
              expect(rows, hasLength(record && !preparedOnly ? 1 : 0));
              final stale = throwsA(
                isA<RuntimeFault>().having(
                  (error) => error.host,
                  'retired source',
                  CoordinationFault.staleRequest,
                ),
              );
              if (preparedOnly) {
                expect(runtime.snapshot.gate, DeviceGateState.free);
                control.send(_Release.resume);
                await expectLater(accepted, stale);
                await expectLater(start(), stale);
                control.send(_Release.counts);
                expect(await next<_Counts>(), (
                  opens: 0,
                  attempt: 0,
                  records: 0,
                ));
                expect(runtime.bleClock.now(), lessThan(cutoff));
                expect(backend.nativeCalls, count);
                expect(_runs(directory), isEmpty);
                expect(runtime.snapshot.operation, isNull);
                expect(runtime.snapshot.deviceCheck, isNull);
                // Prove the lease is reusable with fresh, explicit manual selection.
                final fresh = runtime.selectBle(
                  runtime.bleSnapshot!.candidates.single.id,
                )!;
                expect(fresh, isNot(target));
                await runtime
                    .startDeviceCheck(fresh, const DeviceCheckOptions())
                    .accepted;
              } else {
                expect(runtime.snapshot.gate, DeviceGateState.occupied);
                // The gate rejects concurrent requests before source validation.
                await expectLater(
                  start(),
                  throwsA(
                    isA<RuntimeFault>().having(
                      (error) => error.host,
                      'active lease',
                      CoordinationFault.deviceBusy,
                    ),
                  ),
                );
                expect(runtime.bleClock.now(), lessThan(cutoff));
                control.send(_Release.resume);
              }
              await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
              final attempt = backend.attempts.single;
              expect(attempt.retired, isTrue);
              if (record && !preparedOnly) {
                final operation = runtime.snapshot.operation!;
                expect(operation.resourcesReleased, isTrue);
                expect(operation.cleanupSave?.finalCleanup, isTrue);
                expect(operation.logical, LogicalReason.completed);
                expect(attempt.registeredRunsAtCreate, 1);
                expect(peer.attempts.single.receivedPing, 1);
              } else {
                expect(runtime.snapshot.deviceCheck!.failure, isNull);
                expect(runtime.snapshot.deviceCheck!.released, isTrue);
                expect(attempt.writeCount, 2);
                expect(attempt.registeredRunsAtCreate, 0);
              }
              expect(runtime.resolveBleSelection(target), isNull);
              await expectLater(start(), stale);
              control.send(_Release.counts);
              // The proxy increments the attempt number at transport creation.
              // Even after a retired Prepare, the first valid Open must be #1.
              expect(await next<_Counts>(), (
                opens: 1,
                attempt: 1,
                records: record && !preparedOnly ? 1 : 0,
              ));
              expect(backend.attempts, hasLength(1));
            } finally {
              control?.send(_Release.resume);
              expect((await runtime.shutdown()).canExit, isTrue);
              await messages.cancel();
              events.close();
              await backend.dispose();
            }
            await _verify(directory, delete ? null : id, [
              id.value,
              target.selectionId,
            ], profile: record && hold != _Hold.workerCommit ? profile : null);
          },
        );
      }
    }
  }
}

Future<Directory> _directory() async {
  final directory = await Directory.systemTemp.createTemp('saved-ble-');
  addTearDown(() => directory.delete(recursive: true));
  return directory;
}

Future<void> _scan(RuntimeController runtime) async {
  final previous = runtime.bleSnapshot!.scanNumber;
  final next = runtime.bleChanges!.firstWhere(
    (s) => s.scanNumber != previous && s.candidates.isNotEmpty,
  );
  await runtime.startBleScan();
  await next;
  runtime.stopBleScan();
  await deviceState(runtime, (s) => s.gate == DeviceGateState.free);
}

Future<void> _select(RuntimeController runtime) async {
  await _scan(runtime);
  await runtime.connections.confirmBle(
    runtime.bleSnapshot!.candidates.single.id,
  );
  expect(runtime.connections.source, isNotNull);
}

List<String> _runs(Directory directory) {
  final db = sqlite3.open(
    '${directory.path}/meshchan.sqlite',
    mode: OpenMode.readOnly,
  );
  try {
    return [
      for (final row in db.select('SELECT * FROM stored_runs'))
        row.values.join(' '),
    ];
  } finally {
    db.close();
  }
}

Future<void> _verify(
  Directory directory,
  LocalId? pointer,
  List<String> secrets, {
  LocalId? profile,
}) async {
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    expect((await storage.connections.lastUsed()).id, pointer);
    final runs = (await storage.history.query(size: PageSize(2))).items;
    expect(runs, hasLength(profile == null ? 0 : 1));
    if (profile != null) {
      final run = await storage.history.read(runs.single.runId);
      expect(run.profileId, profile);
      checkSuccessfulRun(run);
      final export = await storage.history.exportSummary(size: PageSize(2));
      checkPrivateProjection(
        '${_runs(directory).single} ${export.json}',
        secrets: [
          ...secrets,
          _name,
          _hint,
          'DISCOVERY_ONLY_FIXTURE',
          '79EAA38B-0CD2-4F81-A478-DF9789FD378D',
        ],
        privateBytes: [],
      );
    }
  } finally {
    await storage.close();
  }
}

enum _Release { resume, counts }

typedef _Counts = ({int opens, int attempt, int records});

void Function(WorkerBootstrap) _relay(SendPort observer, _Hold hold) =>
    (bootstrap) {
      final holdReply = hold == _Hold.prepareReply;
      final commands = ReceivePort(), ordered = ReceivePort();
      final root = bootstrap.bleBridge!;
      final resume = Completer<void>();
      RequestEnvelope? held;
      RequestReply? prepared;
      BleBridgeCommit? pending;
      int opens = 0, attempt = 0, records = 0;
      ordered
          .asyncMap((message) async {
            if (message is BleBridgeRetirePreflight && holdReply) {
              await resume.future;
            }
            if (message is BleBridgeOpen) {
              opens++;
              attempt = message.attempt;
            }
            if (message is BleBridgeCommit && hold == _Hold.rootCommitAndOpen) {
              pending = message;
              return;
            }
            if (message is BleBridgeOpen && pending != null) {
              observer.send(message.grant.cutoff);
              await resume.future;
              root.ordered.send(pending);
              pending = null;
            } else if (message is BleBridgeOpen && hold == _Hold.rootOpen) {
              // A repeated preflight on the same ordered port must be rejected.
              // Its reply proves the earlier Commit has reached the root.
              final barrier = ReceivePort();
              root.ordered.send(
                BleBridgePreflight(
                  scope: message.grant.scope,
                  target: message.grant.target,
                  cutoff: message.grant.cutoff,
                  reply: barrier.sendPort,
                ),
              );
              final result = await barrier.first as BleBridgePreflightResult;
              barrier.close();
              if (result.failure != BleBridgeFailure.stale) {
                throw StateError('Expected duplicate');
              }
              observer.send(message.grant.cutoff);
              await resume.future;
            }
            root.ordered.send(message);
          })
          .listen((_) {});
      final dispatcher = WorkerDispatcher(
        WorkerBootstrap(
          bootstrap.generation,
          bootstrap.directory,
          bootstrap.events,
          bleBridge: BleBridgeEndpoint(
            runtime: root.runtime,
            ordered: ordered.sendPort,
            control: root.control,
          ),
        ),
        send: (event) {
          if (holdReply &&
              !resume.isCompleted &&
              event is RequestReply &&
              event.value is BleStartPrepared) {
            prepared = event;
            observer.send((event.value as BleStartPrepared).cutoff);
          } else {
            bootstrap.events.send(event);
          }
        },
        bleEvidence: const _Evidence(),
        openStorage: (directory) async => BarrierStorage(
          await CoreStorage.open(dataDirectory: directory),
          onRecord: () => records++,
        ),
        finish: () {
          ordered.close();
          commands.close();
        },
      );
      commands.listen((message) {
        if (message == _Release.counts) {
          observer.send((opens: opens, attempt: attempt, records: records));
        } else if (message == _Release.resume) {
          if (!resume.isCompleted) resume.complete();
          if (prepared != null) bootstrap.events.send(prepared);
          prepared = null;
          if (held != null) dispatcher.receive(held);
          held = null;
        } else if (hold == _Hold.workerCommit &&
            !resume.isCompleted &&
            message is RequestEnvelope &&
            message.request is CommitBleStart) {
          held = message;
          observer.send((message.request as CommitBleStart).prepared.cutoff);
        } else {
          dispatcher.receive(message);
        }
      });
      observer.send(commands.sendPort);
      bootstrap.events.send(
        WorkerHello(bootstrap.generation, commands.sendPort),
      );
      dispatcher.start();
    };

final class _Evidence implements BlePathEvidenceProvider {
  const _Evidence();

  @override
  BlePathEvidence evidenceFor(BlePathEvidenceRequest request) =>
      BlePathQuiescence(
        runtime: request.runtime,
        target: request.target,
        path: request.path,
        observedAt: request.now,
        validUntil: request.now + const Duration(seconds: 30),
      );
}
