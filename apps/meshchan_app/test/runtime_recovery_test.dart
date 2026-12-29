import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart' show SizedBox, Size;
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/export/coordinator.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/host_bootstrap.dart';
import 'package:meshchan_app/runtime/recovery_factory.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/recovery.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/ownership.dart'
    show DirectoryOwnership;
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;

import '../tool/tcp_fixture.dart';
import 'support/connection_ui.dart';
import 'export_test.dart' show Panel, Files;
import 'history_worker_test.dart' show StorageControl;

final class _PassiveBackend implements BleBackend {
  int starts = 0, cancellations = 0, peak = 0, nativeCalls = 0;
  int get active => starts - cancellations;
  @override
  Stream<BleEvent> get events => StreamController<BleEvent>.broadcast(
    onListen: () {
      starts++;
      if (active > peak) peak = active;
    },
    onCancel: () {
      cancellations++;
    },
  ).stream;
  @override
  bool get hasConnectionResources => false;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    nativeCalls++;
    return super.noSuchMethod(invocation);
  }
}

void Function(WorkerBootstrap) _observe(SendPort seen, bool failRead) =>
    (boot) {
      final port = ReceivePort();
      final worker = WorkerDispatcher(
        boot,
        send: boot.events.send,
        finish: port.close,
        openStorage: failRead
            ? (dir) async {
                final storage = StorageControl(
                  await CoreStorage.open(
                    dataDirectory: dir,
                    expectedIdentity: boot.expectedIdentity,
                  ),
                );
                storage.history
                  ..count = 1
                  ..failure = const HistoryMaintenanceReport(
                    state: HistoryMaintenanceState.failed,
                    deletedCount: 2,
                    historyLimit: null,
                    error: CoreException(CoreErrorCode.storageReadFailed),
                  );
                return storage;
              }
            : null,
        enumeratePorts: () {
          seen.send('enumeration');
          return [];
        },
      );
      port.listen((event) {
        if (event is RequestEnvelope) {
          final request = event.request;
          seen.send(switch (request) {
            ReadOffline() => 'offline',
            ListDrafts() => 'drafts',
            ListProfiles() => 'profiles',
            ReadSettings() => 'settings',
            ListConnections() => 'connections',
            ReadLastUsed() => 'pointer',
            RestoreConnection() => 'restore',
            QueryHistory() => 'history',
            ReadMaintenanceStatus() => 'maintenance',
            _ => 'other',
          });
          if (failRead && request is ReadOffline) {
            boot.events.send(
              RequestReply(
                boot.generation,
                event.id,
                error: const RuntimeFault(
                  host: CoordinationFault.observationFailed,
                ),
              ),
            );
            return;
          }
        }
        worker.receive(event);
      });
      boot.events.send(WorkerHello(boot.generation, port.sendPort));
      worker.start();
    };

// Simulate failure after a first file appears but before the host receives
// an open handle. Core tests inject failure in the actual CREATE transaction.
void Function(WorkerBootstrap) _interruptedOpen(bool reportIdentity) => (boot) {
  final port = ReceivePort();
  final worker = WorkerDispatcher(
    boot,
    send: boot.events.send,
    finish: port.close,
    openStorage: (dir) async {
      final storage = await CoreStorage.open(dataDirectory: dir);
      final identity = CoreStorage.identityOf(storage);
      await storage.close();
      throw CoreException(
        CoreErrorCode.storageOpenFailed,
        failedOpenIdentity: reportIdentity ? identity : null,
      );
    },
  );
  port.listen(worker.receive);
  boot.events.send(WorkerHello(boot.generation, port.sendPort));
  worker.start();
};

// The last maintenance result is available only in the release report.
final class _WarningAtClose extends StorageControl {
  _WarningAtClose(super.inner);

  @override
  Future<void> close() async {
    await super.close();
    history
      ..count = 1
      ..failure = const HistoryMaintenanceReport(
        state: HistoryMaintenanceState.failed,
        deletedCount: 3,
        historyLimit: null,
        error: CoreException(CoreErrorCode.storageWriteFailed),
      );
  }
}

enum _LateOpen { preflight, interrupted, maintenance }

void Function(WorkerBootstrap) _delayedOpen(
  SendPort observer,
  _LateOpen mode,
) => (boot) {
  final port = ReceivePort();
  final worker = WorkerDispatcher(
    boot,
    send: boot.events.send,
    finish: port.close,
    openStorage: (dir) async {
      final gate = ReceivePort();
      observer.send(gate.sendPort);
      await gate.first;
      final storage = await CoreStorage.open(dataDirectory: dir);
      if (mode == _LateOpen.maintenance) return _WarningAtClose(storage);
      final identity = CoreStorage.identityOf(storage);
      await storage.close();
      throw CoreException(
        CoreErrorCode.storageOpenFailed,
        failedOpenIdentity: identity,
      );
    },
  );
  port.listen(worker.receive);
  boot.events.send(WorkerHello(boot.generation, port.sendPort));
  worker.start();
};

void main() {
  for (final mode in _LateOpen.values) {
    test('Recovery retains late startup evidence: $mode', () async {
      final dir = Directory.systemTemp.createTempSync('meshchan-late-');
      final blocker = Directory('${dir.path}/meshchan.sqlite-journal');
      if (mode == _LateOpen.preflight) blocker.createSync();
      final observer = ReceivePort();
      final gate = observer.first.then((p) => p as SendPort);
      final bootstrap = HostResourceBootstrap(
        firstFrame: () async {},
        authorize: () async => true,
      );
      final discovery = BleDiscoveryOwner(_PassiveBackend());
      final factory = RuntimeRecoveryFactory(
        resolve: () async => dir.path,
        bootstrap: bootstrap,
        discovery: discovery,
      );
      RuntimeController delayed() => RuntimeController(
        resolveDirectory: factory.initialDirectory,
        prepareForResources: bootstrap.prepare,
        bleDiscovery: discovery,
        deadline: const Duration(seconds: 2),
        entry: _delayedOpen(observer.sendPort, mode),
      );
      final candidate = mode == _LateOpen.maintenance;
      if (candidate) {
        final seed = await CoreStorage.open(dataDirectory: dir);
        await seed.close();
      }
      final first = candidate
          ? RuntimeController(
              resolveDirectory: () async => dir.path,
              spawn: (_, _, _) async => throw StateError('Rejected'),
            )
          : delayed();
      final original = DraftQuitCoordinator(first);
      final session = RuntimeRecovery(
        first,
        original,
        permitted: () => true,
        create: (source) => candidate && identical(source, first)
            ? delayed()
            : factory.create(source),
      );
      addTearDown(() async {
        observer.close();
        await session.owner.shutdown();
        for (final docs in {original, session.documents}) {
          docs.disposeEditors();
        }
        if (session.owner.retirement.canReplace) {
          dir.deleteSync(recursive: true);
        }
      });
      await session.startInitial();
      if (candidate) {
        await first.shutdown();
        // Keep the open pending beyond both deadlines.
        expect(await session.recover(first.generation), isFalse);
      }
      final late = session.owner;
      final retired = late.changes.drain<void>();
      final release = await gate.timeout(const Duration(seconds: 5));
      release.send(null);
      await retired.timeout(const Duration(seconds: 10));
      expect(late.snapshot.error?.host, CoordinationFault.requestUnknown);
      expect(session.canRecover, isTrue);
      if (blocker.existsSync()) blocker.deleteSync();
      if (candidate) {
        expect(late.snapshot.maintenance?.failureCount, 1);
        expect(
          original.history.priorWarnings[late.generation]?.failureCount,
          1,
        );
      }
      final identity = mode == _LateOpen.preflight
          ? null
          : CoreStorage.inspectIdentity(dir);
      expect(
        await session.recover(late.generation),
        isTrue,
        reason: session.failure,
      );
      if (identity != null) expect(session.owner.storeIdentity, identity);
      if (candidate) {
        final history = session.documents.history;
        expect(
          history
              .priorWarnings[late.generation]
              ?.unacknowledgedReport
              ?.deletedCount,
          3,
        );
        expect(history.maintenance?.failureCount, 0);
      }
    });
  }

  for (final (empty, known) in [
    (true, true),
    (true, false),
    (false, true),
    (false, false),
  ]) {
    test(
      'Interrupted first open rejects a substitute, empty=$empty, known=$known',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'meshchan-interrupted-',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final bootstrap = HostResourceBootstrap(
          firstFrame: () async {},
          authorize: () async => true,
        );
        final discovery = BleDiscoveryOwner(_PassiveBackend());
        final factory = RuntimeRecoveryFactory(
          resolve: () async => dir.path,
          bootstrap: bootstrap,
          discovery: discovery,
        );
        final first = RuntimeController(
          resolveDirectory: factory.initialDirectory,
          prepareForResources: bootstrap.prepare,
          bleDiscovery: discovery,
          entry: _interruptedOpen(known),
        );
        final original = DraftQuitCoordinator(first);
        final session = RuntimeRecovery(
          first,
          original,
          permitted: factory.permitted,
          create: factory.create,
        );
        addTearDown(() async {
          await session.owner.shutdown();
          for (final docs in {original, session.documents}) {
            docs.disposeEditors();
          }
        });
        await session.startInitial();
        expect((await first.shutdown()).canExit, isTrue);
        expect(first.snapshot.error?.core, CoreErrorCode.storageOpenFailed);
        expect(first.storeIdentity, isNull);
        final db = File('${dir.path}/meshchan.sqlite');
        final originalIdentity = CoreStorage.inspectIdentity(dir);
        expect(
          first.snapshot.error?.failedOpenIdentity,
          known ? originalIdentity : null,
        );
        final saved = db.renameSync('${db.path}.original');
        if (empty) {
          db.createSync();
        } else {
          final other = await CoreStorage.open(dataDirectory: dir);
          await other.settings.save(AppSettings(diagnosticHistoryLimit: 481));
          await other.close();
        }
        final bytes = db.readAsBytesSync();
        expect(await session.recover(first.generation), isFalse);
        expect(await session.recover(session.owner.generation), isFalse);
        expect(db.readAsBytesSync(), bytes);
        db.renameSync('${db.path}.substitute');
        saved.renameSync(db.path);
        expect(await session.recover(session.owner.generation), known);
        if (known) {
          expect(session.owner.storeIdentity, originalIdentity);
        } else {
          expect(session.owner.retirement.workerWasSpawned, isFalse);
        }
      },
    );
  }

  for (final (initialBusy, seeded) in [
    (true, true),
    (true, false),
    (false, false),
  ]) {
    testWidgets(
      'Directory contention, initialBusy=$initialBusy, seeded=$seeded',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('meshchan-busy-');
        final db = File('${dir.path}/meshchan.sqlite');
        final bootstrap = HostResourceBootstrap(
          firstFrame: () async {},
          authorize: () async => true,
        );
        final discovery = BleDiscoveryOwner(_PassiveBackend());
        final factory = RuntimeRecoveryFactory(
          resolve: () async => dir.path,
          bootstrap: bootstrap,
          discovery: discovery,
        );
        final first = RuntimeController(
          resolveDirectory: factory.initialDirectory,
          prepareForResources: bootstrap.prepare,
          bleDiscovery: discovery,
          spawn: initialBusy
              ? null
              : (_, _, _) async => throw StateError('Rejected'),
        );
        final ui = ConnectionUi(tester, first);
        final session = RuntimeRecovery(
          first,
          ui.quit,
          permitted: factory.permitted,
          create: factory.create,
        );
        final identity = !seeded
            ? null
            : await tester.runAsync(() async {
                final store = await CoreStorage.open(dataDirectory: dir);
                try {
                  return CoreStorage.identityOf(store);
                } finally {
                  await store.close();
                }
              });
        final lock = DirectoryOwnership.acquire(dir);
        try {
          await tester.pumpWidget(
            MeshchanApp(
              recovery: session,
              desktopCommands: ui.commands,
              probe: (_) => throw StateError('Unexpected probe'),
            ),
          );
          if (initialBusy) {
            await ui.until(() => first.snapshot.phase == RuntimePhase.busy);
            expect(first.retirement.fault, CoordinationFault.workerFailed);
          }
          await ui.until(() => session.canRecover);
          if (initialBusy) {
            expect(first.retirement.workerExited, isTrue);
            expect(find.text('Directory in use'), findsOneWidget);
          }
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !session.busy && session.owner != first);
          expect(session.failure, contains('Directory in use'));
          expect(session.owner.retirement.workerExited, isTrue);
          expect(session.canRecover, isTrue);
          expect(db.existsSync(), seeded);
          lock.release();
          final busy = session.owner;
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !session.busy && session.owner != busy);
          expect(session.failure, isNull);
          expect(db.existsSync(), isTrue);
          if (seeded) expect(session.owner.storeIdentity, identity);
          expect(find.text('Storage ready'), findsOneWidget);
        } finally {
          lock.release();
          final closing = session.owner.shutdown();
          await ui.until(() => session.owner.openPortCount == 0);
          await closing;
          await tester.pumpWidget(const SizedBox.shrink());
          session.documents.disposeEditors();
          ui.commands.dispose();
          if (session.owner.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        }
      },
    );
  }

  for (final (seeded, obstruction) in [
    (true, 'meshchan.sqlite-journal'),
    (false, 'meshchan.sqlite-journal'),
    (false, '.meshchan.owner.lock'),
    (false, null),
  ]) {
    testWidgets(
      'Initial Worker open failure retires before explicit recovery, seeded=$seeded, cause=${obstruction ?? "read-only directory"}',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('meshchan-open-');
        final identity = !seeded
            ? null
            : await tester.runAsync(() async {
                final seed = await CoreStorage.open(dataDirectory: dir);
                try {
                  return CoreStorage.identityOf(seed);
                } finally {
                  await seed.close();
                }
              });
        // Exercise both ownership acquisition and the later SQLite preflight.
        void chmod(String mode) {
          expect(Process.runSync('chmod', [mode, dir.path]).exitCode, 0);
        }

        final blocker = obstruction == null
            ? null
            : Directory('${dir.path}/$obstruction');
        final bootstrap = HostResourceBootstrap(
          firstFrame: () async {},
          authorize: () async => true,
        );
        final discovery = BleDiscoveryOwner(_PassiveBackend());
        final factory = RuntimeRecoveryFactory(
          resolve: () async => dir.path,
          bootstrap: bootstrap,
          discovery: discovery,
        );
        final first = RuntimeController(
          resolveDirectory: factory.initialDirectory,
          prepareForResources: bootstrap.prepare,
          bleDiscovery: discovery,
        );
        final ui = ConnectionUi(tester, first);
        final session = RuntimeRecovery(
          first,
          ui.quit,
          permitted: factory.permitted,
          create: factory.create,
        );
        bool? eligibleAtFault;
        void observeFault() {
          if (first.snapshot.phase == RuntimePhase.fault) {
            eligibleAtFault ??= session.canRecover;
          }
        }

        session.addListener(observeFault);
        try {
          if (blocker != null) {
            blocker.createSync();
          } else {
            chmod('500');
          }
          await tester.pumpWidget(
            MeshchanApp(
              recovery: session,
              desktopCommands: ui.commands,
              probe: (_) => throw StateError('Unexpected probe'),
            ),
          );
          await ui.until(() => first.snapshot.phase == RuntimePhase.fault);
          expect(first.snapshot.error?.core, CoreErrorCode.storageOpenFailed);
          expect(first.snapshot.error?.databaseCreationNotStarted, !seeded);
          expect(first.retirement.fault, CoordinationFault.workerFailed);
          expect(first.snapshot.owner, OwnerFact.none);
          expect(eligibleAtFault, isFalse);
          await ui.until(() => session.canRecover);
          expect(first.retirement.workerExited, isTrue);
          expect(first.openPortCount, 0);
          final database = File('${dir.path}/meshchan.sqlite');
          expect(database.existsSync(), seeded);
          expect(session.owner, same(first));
          expect(
            find.text('Runtime fault: storage_open_failed'),
            findsOneWidget,
          );
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !session.busy && session.owner != first);
          final failed = session.owner;
          expect(failed.snapshot.error?.core, CoreErrorCode.storageOpenFailed);
          expect(failed.snapshot.error?.databaseCreationNotStarted, !seeded);
          expect(failed.retirement.workerWasSpawned, isTrue);
          expect(session.canRecover, isTrue);
          expect(database.existsSync(), seeded);
          if (blocker == null) {
            chmod('700');
          } else {
            blocker.deleteSync();
          }
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !session.busy && session.owner != failed);
          expect(session.failure, isNull);
          expect(session.owner.ordinaryAdmissionOpen, isTrue);
          expect(database.existsSync(), isTrue);
          expect(session.owner.storeIdentity, isNotNull);
          if (seeded) expect(session.owner.storeIdentity, identity);
          expect(find.text('Storage ready'), findsOneWidget);
        } finally {
          if (blocker == null) chmod('700');
          session.removeListener(observeFault);
          final closing = session.owner.shutdown();
          await ui.until(() => session.owner.openPortCount == 0);
          await closing;
          await tester.pumpWidget(const SizedBox.shrink());
          session.documents.disposeEditors();
          ui.commands.dispose();
          if (session.owner.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        }
      },
      skip:
          obstruction == null &&
          Process.runSync('id', ['-u']).stdout.toString().trim() == '0',
    );
  }

  for (final rejectSpawn in [false, true]) {
    test(
      'First creation rejects a replaced directory, rejectSpawn=$rejectSpawn',
      () async {
        final root = Directory.systemTemp.createTempSync('meshchan-dir-');
        addTearDown(() => root.deleteSync(recursive: true));
        final dir = Directory('${root.path}/data')..createSync();
        final blocker = Directory('${dir.path}/meshchan.sqlite-journal')
          ..createSync();
        final bootstrap = HostResourceBootstrap(
          firstFrame: () async {},
          authorize: () async => true,
        );
        final discovery = BleDiscoveryOwner(_PassiveBackend());
        final factory = RuntimeRecoveryFactory(
          resolve: () async => dir.path,
          bootstrap: bootstrap,
          discovery: discovery,
        );
        final first = RuntimeController(
          resolveDirectory: factory.initialDirectory,
          prepareForResources: bootstrap.prepare,
          bleDiscovery: discovery,
          spawn: rejectSpawn
              ? (_, _, _) async => throw StateError('Rejected')
              : null,
        );
        final original = DraftQuitCoordinator(first);
        final session = RuntimeRecovery(
          first,
          original,
          permitted: factory.permitted,
          create: factory.create,
        );
        addTearDown(() async {
          await session.owner.shutdown();
          for (final docs in {original, session.documents}) {
            docs.disposeEditors();
          }
        });
        await session.startInitial();
        expect((await first.shutdown()).workerWasSpawned, !rejectSpawn);
        expect(session.canRecover, isTrue);
        blocker.deleteSync();
        final saved = dir.renameSync('${dir.path}.saved');
        dir.createSync();
        expect(await session.recover(first.generation), isFalse);
        expect(dir.listSync(), isEmpty);
        dir.deleteSync();
        expect(await session.recover(session.owner.generation), isFalse);
        expect(dir.existsSync(), isFalse);
        saved.renameSync(dir.path);
        expect(
          await session.recover(session.owner.generation),
          isTrue,
          reason: session.failure,
        );
        expect(File('${dir.path}/meshchan.sqlite').existsSync(), isTrue);
      },
    );
  }

  for (final existing in [false, true]) {
    test(
      'Production recovery after rejected spawn, existing=$existing',
      () async {
        final dir = Directory.systemTemp.createTempSync('meshchan-first-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/data';
        final db = File('$path/meshchan.sqlite');
        if (existing) {
          final seed = await CoreStorage.open(dataDirectory: Directory(path));
          await seed.close();
        }
        final bootstrap = HostResourceBootstrap(
          firstFrame: () async {},
          authorize: () async => true,
        );
        final discovery = BleDiscoveryOwner(_PassiveBackend());
        final factory = RuntimeRecoveryFactory(
          resolve: () async => path,
          bootstrap: bootstrap,
          discovery: discovery,
        );
        final first = RuntimeController(
          resolveDirectory: factory.initialDirectory,
          prepareForResources: bootstrap.prepare,
          bleDiscovery: discovery,
          spawn: (_, _, _) async => throw StateError('Rejected'),
        );
        final original = DraftQuitCoordinator(first);
        final session = RuntimeRecovery(
          first,
          original,
          permitted: factory.permitted,
          create: factory.create,
        );
        addTearDown(() async {
          await session.owner.shutdown();
          for (final docs in {original, session.documents}) {
            docs.disposeEditors();
          }
        });
        await session.startInitial();
        expect((await first.shutdown()).workerWasSpawned, isFalse);
        expect(first.retirement.fault, CoordinationFault.spawnFailed);
        expect(session.canRecover, isTrue);
        expect(db.existsSync(), existing);
        if (existing) db.renameSync('${db.path}.saved');
        expect(
          await session.recover(first.generation),
          !existing,
          reason: session.failure,
        );
        if (existing) {
          expect(session.owner.retirement.workerWasSpawned, isFalse);
          expect(await session.recover(session.owner.generation), isFalse);
          expect(db.existsSync(), isFalse);

          // Neither an identical copy nor an empty substitute is the original.
          final saved = File('${db.path}.saved');
          saved.copySync(db.path);
          expect(await session.recover(session.owner.generation), isFalse);
          expect(db.readAsBytesSync(), saved.readAsBytesSync());
          db.renameSync('${db.path}.copy');
          db.createSync();
          expect(await session.recover(session.owner.generation), isFalse);
          expect(db.lengthSync(), 0);
          db.renameSync('${db.path}.empty');

          // Changing the directory alone also breaks the original identity.
          final moved = Directory(path).renameSync('$path.moved');
          Directory(path).createSync();
          final originalFile = File('${moved.path}/meshchan.sqlite.saved');
          originalFile.renameSync(db.path);
          expect(await session.recover(session.owner.generation), isFalse);
          db.renameSync('${moved.path}/meshchan.sqlite');
          Directory(path).renameSync('$path.other');
          moved.renameSync(path);
          expect(
            await session.recover(session.owner.generation),
            isTrue,
            reason: session.failure,
          );
        } else {
          expect(db.existsSync(), isTrue);
          expect(session.owner.storeIdentity, isNotNull);
          expect(session.owner.ordinaryAdmissionOpen, isTrue);

          // Once initialized, losing that same database must block recovery.
          final active = session.owner;
          final retired = active.changes.drain<void>();
          active.reportHostFailure();
          await retired;
          expect(session.canRecover, isTrue);
          db.renameSync('${db.path}.saved');
          expect(await session.recover(active.generation), isFalse);
          expect(db.existsSync(), isFalse);
        }
      },
    );
  }

  for (final commit in [false, true]) {
    test(
      'recovery drains the accepted export and preserves BLE exposure, commit=$commit',
      () async {
        final dir = Directory.systemTemp.createTempSync();
        const cutoff = Duration(seconds: 5);
        final start = StartDeviceCheck(
          4,
          BleTarget(selectionId: 'temporary'),
          const DeviceCheckOptions(),
        );
        var risk = CommandHandoff(
          7,
        ).beforeDispatch(RequestEnvelope(7, 1, PrepareBleStart(start, cutoff)));
        if (commit) {
          const prepared = BleStartPrepared(
            BleBridgeScope(
              runtime: 7,
              lease: 1,
              start: 4,
              kind: BleBridgeStartKind.check,
              preflight: 1,
            ),
            cutoff,
          );
          risk = risk.beforeDispatch(
            const RequestEnvelope(7, 2, CommitBleStart(prepared)),
          );
        }
        final first = RuntimeController(
          resolveDirectory: () async => dir.path,
          inheritedCommands: risk,
        );
        final panel = Panel()..failure = commit ? ExportFailure.publish : null;
        final gate = Completer<void>();
        final files = Files()
          ..writing = gate.future
          ..cleanupFails = !commit;
        final output = ExportCoordinator(first, platform: panel, files: files);
        final old = DraftQuitCoordinator(first, output: output);
        var creations = 0;
        final session = RuntimeRecovery(
          first,
          old,
          permitted: () => true,
          create: (source) {
            creations++;
            expect(output.settled, isTrue);
            return RuntimeController(
              resolveDirectory: () async => dir.path,
              inheritedCommands: source.retirement.commands,
              expectedIdentity: source.storeIdentity!,
            );
          },
        );
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          await output.drain();
          await session.owner.shutdown();
          for (final docs in {old, session.documents}) {
            docs.disposeEditors();
          }
          if (session.owner.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        });
        await first.start();
        final writing = Completer<void>();
        output.addListener(() {
          if (output.job?.writerAdmitted == true && !writing.isCompleted) {
            writing.complete();
          }
        });
        final work = output.start(const HistorySelection());
        await Future.any([writing.future, work]);
        expect(files.writes, 1);
        final retired = first.changes.drain<void>();
        first.reportHostFailure();
        await retired;
        final attempt = session.recover(first.generation);
        expect(session.busy, isTrue);
        expect(await session.requestQuit(), isFalse);
        expect(creations, 0);
        gate.complete();
        await work;
        expect(await attempt, isTrue);
        expect(
          (creations, files.writes, panel.publishes, files.cleanups),
          (1, 1, 1, 1),
        );
        final fresh = session.documents.output;
        expect(fresh.job, isNull);
        expect(fresh.busy, isFalse);
        expect(fresh.displayedJob?.id, output.job!.id);
        expect(fresh.displayedJob?.settled, isTrue);
        expect(
          fresh.displayedJob?.failure,
          commit ? ExportFailure.publish : null,
        );
        expect(fresh.displayedJob?.published, !commit);
        expect(fresh.displayedJob?.cleanupWarning, !commit);
        expect(session.owner.commandHandoff.bleCommit, commit);
        expect(
          session.owner.snapshot.restrictions.contains(
            DeviceRestriction.ownership,
          ),
          commit,
        );
        expect(session.documents.history.page!.items, isEmpty);
        expect(await session.requestQuit(), isTrue);
      },
    );
  }

  test(
    'exclusive retries preserve the owner barrier and sticky command risk',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      final backend = _PassiveBackend();
      final discovery = BleDiscoveryOwner(backend);
      final listener = await OwnedTcpLoopback.bind();
      addTearDown(listener.close);
      final observations = ReceivePort();
      final requests = <Object?>[];
      final restored = Completer<void>();
      observations.listen((event) {
        requests.add(event);
        if (event == 'restore' && !restored.isCompleted) restored.complete();
      });
      addTearDown(observations.close);
      final first = RuntimeController(
        resolveDirectory: () async => dir.path,
        bleDiscovery: discovery,
      );
      final created = [first];
      final editors = <DraftQuitCoordinator>[];
      var reject = false, failRead = false, reports = 0;
      final original = DraftQuitCoordinator(
        first,
        afterRelease: (result, phase) async {
          reports++;
          expect(result.canExit, isTrue);
        },
      );
      final session = RuntimeRecovery(
        first,
        original,
        permitted: () => true,
        create: (source) {
          expect(source.retirement.canReplace, isTrue);
          expect(source.openPortCount, 0);
          final next = RuntimeController(
            resolveDirectory: () async => dir.path,
            expectedIdentity: source.storeIdentity!,
            bleDiscovery: discovery,
            entry: _observe(observations.sendPort, failRead),
            spawn: reject
                ? (_, _, _) async => throw StateError('Rejected')
                : null,
            inheritedCommands: source.retirement.commands,
          );
          created.add(next);
          return next;
        },
      );
      addTearDown(() async {
        if (session.owner.openPortCount != 0) await session.owner.shutdown();
        for (final editor in {...editors, session.documents}) {
          editor.disposeEditors();
        }
        expect(backend.active, 0);
        if (session.owner.retirement.canReplace) {
          dir.deleteSync(recursive: true);
        }
      });
      Future<void> retire() async {
        final source = session.owner;
        final done = source.changes.drain<void>();
        source.reportHostFailure();
        await done;
        expect(session.canRecover, isTrue);
        expect(source.retirement.bridgePortCount, 0);
      }

      Future<bool> retry() async {
        final source = session.owner;
        final prior = session.documents;
        final result = await session.recover(source.generation);
        if (result) {
          editors.add(prior);
        } else {
          expect(session.documents, same(prior));
          expect(session.owner.retirement.canReplace, isTrue);
        }
        return result;
      }

      await first.start();
      final record = await first.connections.save(
        TcpConnectionContent(
          name: 'Loopback',
          host: listener.target.host,
          port: listener.target.port,
        ),
      );
      await first.connections.read(record.id);
      await first.connections.confirmTcp();
      await retire();
      expect(await retry(), isTrue, reason: session.failure);
      final active = session.owner;
      expect(active.connections.candidate?.id, record.id);
      expect(active.connections.phase, ConnectionPhase.pending);
      expect(active.connections.target, isNull);
      expect(listener.peers, isEmpty);
      await restored.future;
      expect(
        requests,
        unorderedEquals([
          'offline',
          'drafts',
          'profiles',
          'settings',
          'connections',
          'history',
          'maintenance',
          'pointer',
          'restore',
        ]),
      );
      expect((backend.active, backend.nativeCalls), (1, 0));
      await active.connections.confirmTcp();
      expect(listener.peers, isEmpty);
      final check = active.startDeviceCheck(
        active.connections.target!,
        const DeviceCheckOptions(),
        source: active.connections.source,
      );
      await check.accepted;
      final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
      await peer.initialize();
      await peer.expectEof([0x16, 1]);
      if (active.snapshot.deviceCheck?.released != true) {
        await active.changes.firstWhere((s) => s.deviceCheck?.released == true);
      }
      await retire();
      expect(active.commandHandoff.wired, isTrue);
      final contender = await CoreStorage.open(dataDirectory: dir);
      try {
        expect(await retry(), isFalse);
        expect(session.failure, contains('Directory in use'));
        expect((await contender.history.query()).items, isEmpty);
      } finally {
        await contender.close();
      }
      expect(created, hasLength(3));
      reject = true;
      expect(await retry(), isFalse);
      expect(session.owner.retirement.workerWasSpawned, isFalse);
      reject = false;
      final file = File('${dir.path}/meshchan.sqlite');
      final moved = file.renameSync('${dir.path}/held');
      try {
        expect(await retry(), isFalse);
        expect(file.existsSync(), isFalse);
      } finally {
        moved.renameSync(file.path);
      }
      failRead = true;
      expect(await retry(), isFalse);
      expect(session.failure, contains('Reading offline data'));
      final failedGeneration = session.owner.generation;
      expect(session.owner.snapshot.maintenance?.failureCount, 1);
      failRead = false;
      for (var i = 0; i < 2; i++) {
        expect(await retry(), isTrue, reason: session.failure);
        expect(session.owner.inheritedCommands?.wired, isTrue);
        expect(
          session.owner.snapshot.restrictions,
          contains(DeviceRestriction.ownership),
        );
        final history = session.documents.history;
        expect(history.page!.items, isEmpty);
        expect(history.maintenance?.failureCount, 0);
        expect(history.priorWarnings.keys, [failedGeneration]);
        final prior = history.priorWarnings[failedGeneration]!;
        expect(prior.failureCount, 1);
        expect(prior.unacknowledgedReport?.deletedCount, 2);
        expect(prior.failure, CoreErrorCode.storageReadFailed);
        expect(session.owner.connections.phase, ConnectionPhase.pending);
        expect(session.owner.openPortCount, 3);
        if (i == 0) await retire();
      }
      expect(listener.peers, hasLength(1));
      expect((backend.active, backend.peak, backend.nativeCalls), (1, 1, 0));
      expect(reports, 0);
      await session.owner.saveDraft(title: 'Offline', body: '');
      expect(await session.requestQuit(), isTrue);
      expect(await session.requestQuit(), isTrue);
      expect(reports, 1);
      expect(backend.starts, created.length);
      expect(backend.cancellations, created.length);
      expect(
        created.every((c) => c.openPortCount == 0 && c.retirement.canReplace),
        isTrue,
      );
      expect(session.canRecover, isFalse);
      final reader = await CoreStorage.open(dataDirectory: dir);
      try {
        expect((await reader.history.query()).items, isEmpty);
      } finally {
        await reader.close();
      }
    },
  );
}
