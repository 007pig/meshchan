import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/diagnostics/outcomes.dart';
import 'package:meshchan_app/export/coordinator.dart';
import 'package:meshchan_app/history/model.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;
import 'package:sqlite3/sqlite3.dart';

import '../../tool/ble_bridge_process.dart';
import '../../tool/ble_recorded_peer.dart';
import '../../tool/ble_recorded_storage.dart';
import '../../tool/ble_recorded_storage.dart' as recorded_storage show main;
import '../../tool/device_scenario.dart' show deviceState, require;

part 'ble_recorded_lifecycle_cases.dart';

const _projectionSecrets = [
  'SAVED_PROCESS_NAME',
  'SAVED_PROCESS_HINT',
  '79EAA38B-0CD2-4F81-A478-DF9789FD378D',
  'DISCOVERY_ONLY_FIXTURE',
  'PROTOCOL_ONLY_FIXTURE',
  'BLE fixture Ping',
  'BLE fixture Responder',
  'selectionId',
  'peerIdentity',
  'pathKey',
  'localTestId',
  'peerTestId',
  'runNonce',
  'rawFrame',
  '"pin"',
];

void main() {
  _lifecycleCases();
  test('first-start-reopen rejects a missing or replaced database', () async {
    final root = await Directory.systemTemp.createTemp('ble-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final seed = await root.createTemp('original-');
    final ids = await seedRecordedPresets(seed);
    final directory = await root.createTemp('reopen-');
    final database = File('${directory.path}/meshchan.sqlite');
    File('${directory.path}/recorded-receipt.json').writeAsStringSync(
      jsonEncode({
        'released': true,
        'exited': true,
        'runs': <String, String>{},
        'presetIds': {
          for (final entry in ids.entries) entry.key.name: entry.value,
        },
      }),
    );
    final arguments = ['reopen', directory.path];

    await expectLater(
      recorded_storage.main(arguments),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Existing recorded fixture database',
        ),
      ),
    );
    expect(database.existsSync(), isFalse);

    final replacement = await seedRecordedPresets(directory);
    expect(replacement, isNot(ids));
    await expectLater(
      recorded_storage.main(arguments),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Seeded ping preset survived normal Quit',
        ),
      ),
    );
  });

  test('first-start-reopen rejects a replaced saved identity even with original presets', () async {
    final directory = await Directory.systemTemp.createTemp(
      'ble-saved-reopen-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final ids = await seedRecordedPresets(directory);
    final original = await _Fixture._prepareSaved(directory);
    final storage = await CoreStorage.open(dataDirectory: directory);
    try {
      await storage.connections.delete(original.id);
    } finally {
      await storage.close();
    }
    final replacement = await _Fixture._prepareSaved(directory);
    require(original.id != replacement.id, 'Different saved IDs');
    File('${directory.path}/recorded-receipt.json').writeAsStringSync(
      jsonEncode({
        'released': true,
        'exited': true,
        'runs': <String, String>{},
        'presetIds': {
          for (final entry in ids.entries) entry.key.name: entry.value,
        },
        'savedIdSha256': await savedBleDigest(original.id),
      }),
    );
    await expectLater(
      recorded_storage.main(['reopen-saved', directory.path]),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Original saved connection and last-used reference survived Quit',
        ),
      ),
    );
  });

  for (final saved in [false, true]) {
    final checkMode = saved ? 'saved-ble-check' : 'first-start-check';
    final pingMode = saved ? 'saved-ble-ping' : 'first-start-ping';
    test(
      saved
          ? checkMode
          : '$checkMode completes finite Check and quits without recording',
      () async {
        final fixture = await _Fixture.open(checkMode, [
          RecordedPeerMode.check,
        ], saved: saved);
        await fixture.device.check();
        await fixture.state(
          (s) =>
              s.deviceCheck?.released == true && s.gate == DeviceGateState.free,
        );
        final check = fixture.runtime.snapshot.deviceCheck!;
        expect(check.failure, isNull);
        expect(check.info?.nodeName, 'PROTOCOL_ONLY_FIXTURE');
        final native = fixture.backend.attempts.single;
        expect(native.writeCount, 2);
        expect(native.registeredRunsAtCreate, 0);
        await fixture.history.apply();
        expect(fixture.history.page?.items, isEmpty);
        fixture.receipts['runs'] = <String, String>{};
        fixture.receipts['checkReleased'] = check.released;
        expect(native.query.isCompleted && native.appStart.isCompleted, isTrue);
        expect(fixture.peer.attempts, isEmpty);
        expect(check.sessionCleanup, DeviceCleanup.succeeded);
        expect(check.observerCleanup, DeviceCleanup.succeeded);
        expect(check.gateReleased, isTrue);
        expect(check.info?.target, fixture.device.selectedTarget);
        await fixture.finishFirstStart();
      },
    );

    test(
      saved ? pingMode : '$pingMode records directly in a fresh runtime',
      () async {
        final fixture = await _Fixture.open(pingMode, [
          RecordedPeerMode.ping,
        ], saved: saved);
        final attempt = await fixture.start(DiagnosticOperation.ping);
        final settled = await fixture.settled(attempt);
        await fixture.readExact(settled, DiagnosticOperation.ping);
        expect(fixture.runtime.snapshot.deviceCheck, isNull);
        expect(fixture.peer.attempts.single.receivedPing, 1);
        expect(fixture.backend.attempts.single.registeredRunsAtCreate, 1);

        final runs = {settled.runId!: 'ping'};
        await fixture.history.apply();
        expect(fixture.history.page!.items.single.runId.value, settled.runId);
        await fixture.export.start(fixture.history.selection!);
        expect(fixture.export.job?.published, isTrue);
        final exported = File(fixture.platform.target).readAsStringSync();
        checkExport(jsonDecode(exported) as Map<String, dynamic>, runs);
        fixture.checkPrivate(exported, extra: fixture.profileIds.values);

        fixture.receipts['runs'] = runs;
        fixture.receipts['startedWithoutCheck'] = true;
        await fixture.finishFirstStart();
        fixture.checkPersistedProjection();
      },
    );

    test(saved ? 'saved-ble-denied' : 'ordinary worker rejects selected BLE before any recording or native connection', () async {
      final fixture = await _Fixture.open(
        saved ? 'saved-ble-denied' : 'default-denied',
        [],
        production: true,
        saved: saved,
      );
      final afterScan = fixture.backend.nativeCalls;
      await fixture.device.check();
      expect(
        fixture.device.checkRequestFailure?.host,
        CoordinationFault.commandPathUnverified,
      );
      expect(fixture.runtime.snapshot.deviceCheck, isNull);
      for (final operation in [
        DiagnosticOperation.ping,
        DiagnosticOperation.respond,
      ]) {
        await fixture.configure(operation);
        expect(fixture.diagnostics.canStart, isTrue);
        await fixture.diagnostics.startDiagnostic();
        expect(
          fixture.diagnostics.actionFailure?.host,
          CoordinationFault.commandPathUnverified,
        );
        expect(fixture.diagnostics.attempt, isNull);
        await fixture.state((s) => s.gate == DeviceGateState.free);
        fixture.checkPrivate(fixture.diagnostics.actionFailure.toString());
      }
      await fixture.history.apply();
      expect(fixture.history.page?.items, isEmpty);
      expect(fixture.backend.attempts, isEmpty);
      expect(fixture.backend.nativeCalls, afterScan);
      fixture.receipts['runs'] = <String, String>{};
      fixture.receipts['checkRefused'] = true;
      fixture.receipts['defaultRefused'] = true;
      fixture.receipts['nativeConnectionAttempts'] = 0;
      await fixture.finishFirstStart();
    });
  }

  test(
    'selected BLE runs both directions, reads exact History and exports',
    () async {
      final fixture = await _Fixture.open('round-trips', [
        RecordedPeerMode.check,
        RecordedPeerMode.ping,
        RecordedPeerMode.ping,
        RecordedPeerMode.respond,
        RecordedPeerMode.ping,
      ]);
      await fixture.device.check();
      await fixture.state(
        (s) =>
            s.deviceCheck?.released == true && s.gate == DeviceGateState.free,
      );
      final check = fixture.runtime.snapshot.deviceCheck!;
      expect(check.info?.nodeName, 'PROTOCOL_ONLY_FIXTURE');
      expect(fixture.backend.attempts.single.registeredRunsAtCreate, 0);

      // Check-page options and results are independent of Diagnostics.
      fixture.device.request.text = 'not a timeout';
      fixture.backend.holdDisconnect = true;
      final ping = await fixture.start(DiagnosticOperation.ping);
      await fixture.state(
        (s) =>
            s.operation?.attemptId == ping &&
            s.operation?.logicalSave?.state == RecordingSaveState.committed,
      );
      final nativePing = fixture.backend.attempts[1];
      await nativePing.canceled.future;
      final pending = fixture.diagnostics.attempt!;
      final pingId = pending.runId!;
      checkSuccessfulResult(pending.summary!);
      expect(pending.registration?.state, RecordingSaveState.committed);
      expect(pending.resourcesReleased, isFalse);
      expect(pending.cleanupSave?.finalCleanup, isNot(true));
      expect(fixture.runtime.snapshot.gate, DeviceGateState.occupied);
      expect(fixture.diagnostics.canStart, isFalse);
      expect(fixture.device.canCheck, isFalse);
      await fixture.history.select(pingId);
      final pendingRun = fixture.history.detail!;
      expect(pendingRun.result?.reason, LogicalReason.completed);
      expect(pendingRun.cleanup.core.state, CleanupState.pending);
      expect(nativePing.registeredRunsAtCreate, 1);
      expect(nativePing.connecting.isCompleted, isTrue);
      expect(fixture.peer.attempts.single.receivedPing, 1);
      fixture.receipts['pendingCleanup'] = {
        'runId': pingId,
        'logicalSaveCommitted': true,
        'storedCoreCleanup': pendingRun.cleanup.core.state.name,
        'finalCleanupSaved': false,
        'deviceGate': fixture.runtime.snapshot.gate.name,
      };

      nativePing.proveRelease();
      final released = await fixture.settled(ping);
      expect(released.runId, pingId);
      await fixture.readExact(released, DiagnosticOperation.ping);
      fixture.backend.holdDisconnect = false;
      final continuationPing = await fixture.start(DiagnosticOperation.ping);
      final continuation = await fixture.settled(continuationPing);
      await fixture.readExact(continuation, DiagnosticOperation.ping);
      final continuationId = continuation.runId!;
      final responder = await fixture.start(DiagnosticOperation.respond);
      expect(responder, isNot(ping));
      final responded = await fixture.settled(responder);
      final respondId = responded.runId!;
      expect(respondId, isNot(pingId));
      await fixture.readExact(responded, DiagnosticOperation.respond);
      final nativeRespond = fixture.backend.attempts.last;
      expect(nativeRespond.registeredRunsAtCreate, 3);
      expect(nativeRespond.connecting.isCompleted, isTrue);
      expect(nativeRespond.generation, isNot(nativePing.generation));
      expect(fixture.peer.attempts.last.receivedPong, 1);
      expect(fixture.peer.attempts.last.reads, greaterThanOrEqualTo(2));

      // After the newest Ping, the Responder tests the filter and the two
      // older Pings test the page-size limit.
      final latestPing = await fixture.start(DiagnosticOperation.ping);
      final latestPingResult = await fixture.settled(latestPing);
      await fixture.readExact(latestPingResult, DiagnosticOperation.ping);
      final latestPingId = latestPingResult.runId!;
      final expected = {
        pingId: 'ping',
        continuationId: 'ping',
        respondId: 'respond',
        latestPingId: 'ping',
      };
      fixture.history.size = expected.length;
      await fixture.history.apply();
      expect(fixture.history.page!.items.map((run) => run.runId.value), [
        latestPingId,
        respondId,
        continuationId,
        pingId,
      ]);
      expect(fixture.history.canExport, isTrue);
      final connections = fixture.backend.attempts.length;
      final captured = fixture.history.selection!;
      await fixture.export.start(captured);
      final job = fixture.export.job!;
      expect(job.selection, same(captured));
      expect(job.count, expected.length);
      expect(job.more, isFalse);
      expect(
        job.published && job.cleanupComplete && job.failure == null,
        isTrue,
      );
      final exported = File(fixture.platform.target).readAsStringSync();
      expect(exported, fixture.platform.stagedJson);
      checkExport(jsonDecode(exported) as Map<String, dynamic>, expected);
      fixture.checkPrivate(exported, extra: fixture.profileIds.values);
      expect(fixture.backend.attempts.length, connections);

      // The local export boundary uses an atomic no-replace publish in this
      // headless fixture. A collision must leave the published bytes intact.
      await fixture.export.start(captured);
      expect(fixture.export.job?.failure, ExportFailure.targetExists);
      expect(File(fixture.platform.target).readAsStringSync(), exported);
      expect(
        fixture.directory.listSync().where(
          (e) => e.path.contains('.meshchan-summary-'),
        ),
        isEmpty,
      );

      fixture.history
        ..operation = DiagnosticOperation.ping
        ..size = 1;
      await fixture.history.apply();
      expect(fixture.history.page?.items.single.runId.value, latestPingId);
      final nextCursor = fixture.history.page!.nextCursor!;
      await fixture.history.next();
      expect(fixture.history.page?.nextCursor?.runId.value, continuationId);
      final bounded = fixture.history.selection!;
      expect(bounded.after, nextCursor);
      expect(bounded.filter?.operation, DiagnosticOperation.ping);
      expect(bounded.size, 1);
      fixture.platform.target =
          '${fixture.directory.path}/bounded-summary.json';
      await fixture.export.start(bounded);
      expect(fixture.export.job?.published, isTrue);
      expect(fixture.export.job?.count, 1);
      expect(fixture.export.job?.more, isTrue);
      final boundedJson = File(fixture.platform.target).readAsStringSync();
      expect(boundedJson, fixture.platform.stagedJson);
      checkExport(jsonDecode(boundedJson) as Map<String, dynamic>, {
        continuationId: 'ping',
      });
      fixture.checkPrivate(boundedJson, extra: fixture.profileIds.values);

      fixture.receipts['runs'] = expected;
      fixture.receipts['durableRunsAtNativeCreate'] = [
        for (final attempt in fixture.backend.attempts)
          attempt.registeredRunsAtCreate,
      ];
      fixture.receipts['nativeConnects'] = fixture.backend.attempts
          .where((attempt) => attempt.connecting.isCompleted)
          .length;
      fixture.receipts['exportPublished'] = true;
      fixture.receipts['exactExportByteCount'] = utf8.encode(exported).length;
      fixture.receipts['exclusivePublish'] = true;
      fixture.receipts['boundedExportRun'] = continuationId;
      fixture.receipts['boundedExcludedRun'] = respondId;
      fixture.receipts['boundedNextRun'] = pingId;
      await fixture.finish();
      fixture.checkPersistedProjection();
    },
  );

  test(
    'BLE Responder suppresses a duplicate with a reply still available',
    () async {
      final fixture = await _Fixture.open('responder-duplicate', [
        RecordedPeerMode.respond,
      ]);
      await fixture.configure(DiagnosticOperation.respond);
      final form = fixture.diagnostics.form;
      form.explicit.addAll([
        ParameterField.maxResponses,
        ParameterField.maxEntries,
      ]);
      form.inputs[ParameterField.maxResponses]!.text = '2';
      form.inputs[ParameterField.maxEntries]!.text = '3';
      await fixture.diagnostics.startDiagnostic();
      expect(fixture.diagnostics.actionFailure, isNull);
      final attempt = await fixture.settled(fixture.diagnostics.handle!.id);
      final summary = attempt.summary! as RespondSummary;
      expect(summary.reason, LogicalReason.completed);
      expect(summary.listenStopReason, ListenStopReason.entryLimit);
      expect(summary.processedEntries, 3);
      expect(summary.duplicates, 1);
      expect(summary.responseAttempts, 1);
      expect(summary.localResponsesConfirmed, 1);
      final peer = fixture.peer.attempts.single;
      expect(peer.receivedPong, 1);

      await fixture.history.select(attempt.runId!);
      expect(fixture.history.detailError, isNull);
      final run = fixture.history.detail!;
      final configuration = run.configuration as RespondConfiguration;
      expect(configuration.maxResponses, 2);
      expect((run.result! as RespondSummary).duplicates, 1);
      fixture.receipts['responderDuplicate'] = {
        'runId': run.runId.value,
        'maxResponses': configuration.maxResponses,
        'stopReason': summary.listenStopReason!.name,
        'processedEntries': summary.processedEntries,
        'duplicates': summary.duplicates,
        'responseAttempts': summary.responseAttempts,
        'peerPongs': peer.receivedPong,
      };
      await fixture.finish();
    },
  );

  test('real BLE bridge keeps unmatched, stalled and truncated traffic from success', () async {
    final fixture = await _Fixture.open('protocol-negatives', [
      RecordedPeerMode.noPong,
      RecordedPeerMode.wrongPong,
      RecordedPeerMode.emptyResponder,
      RecordedPeerMode.truncatedPong,
      RecordedPeerMode.truncatedPing,
      RecordedPeerMode.earlyPong,
    ]);
    final results = <Map<String, Object?>>[];
    Future<LogicalSummary> run(DiagnosticOperation operation) async {
      final id = await fixture.start(operation);
      final settled = await fixture.settled(id);
      final summary = settled.summary!;
      expect(settled.logicalSave?.state, RecordingSaveState.committed);
      expect(settled.cleanupSave?.state, RecordingSaveState.committed);
      results.add({
        'mode': fixture.peer.attempts.last.mode.name,
        'reason': summary.reason?.name,
        'runId': settled.runId,
        if (summary is PingSummary) ...{
          'roundTripSucceeded': summary.roundTripSucceeded,
          'matchingPongObserved': summary.matchingPongObserved,
          'applicationRttUs': summary.applicationRttUs,
          'localOkObserved': summary.send?.localOkObserved,
          'localWriteCompleted': summary.send?.localWriteCompleted,
          'exactContentValidated': summary.exactContentValidated,
        },
        if (summary is RespondSummary)
          'responseAttempts': summary.responseAttempts,
      });
      return summary;
    }

    for (final badPongs in [0, 4]) {
      final result = await run(DiagnosticOperation.ping) as PingSummary;
      expect(result.reason, LogicalReason.responseTimeout);
      expect(result.send?.localWriteCompleted, isTrue);
      expect(result.send?.localOkObserved, isTrue);
      expect(result.send?.deviceAcceptanceConfirmed, isTrue);
      expect(result.matchingPongObserved, isFalse);
      expect(result.exactContentValidated, isFalse);
      expect(result.roundTripSucceeded, isFalse);
      expect(result.applicationRttUs, isNull);
      expect(result.processedEntries, badPongs);
      expect(fixture.peer.attempts.last.queuedReplies, badPongs);
    }

    final empty = await run(DiagnosticOperation.respond) as RespondSummary;
    expect(empty.reason, LogicalReason.completed);
    expect(empty.listenStopReason, ListenStopReason.durationElapsed);
    expect(empty.responseAttempts, 0);
    expect(empty.localResponsesConfirmed, 0);
    expect(empty.lastSend?.attempted, isFalse);
    expect(empty.lastSend?.localWriteCompleted, isNull);
    expect(empty.lastSend?.localOkObserved, isNull);
    expect(fixture.peer.attempts.last.reads, 1);

    final truncatedPong = await run(DiagnosticOperation.ping) as PingSummary;
    expect(truncatedPong.roundTripSucceeded, isFalse);
    expect(truncatedPong.matchingPongObserved, isFalse);
    expect(truncatedPong.applicationRttUs, isNull);
    expect(truncatedPong.failure?.session?.kind, FailureKind.protocol);

    final truncatedPing =
        await run(DiagnosticOperation.respond) as RespondSummary;
    expect(truncatedPing.responseAttempts, 0);
    expect(truncatedPing.localResponsesConfirmed, 0);
    expect(truncatedPing.failure?.session?.kind, FailureKind.protocol);
    expect(fixture.peer.attempts.last.receivedPong, 0);

    final early = await run(DiagnosticOperation.ping) as PingSummary;
    expect(early.matchingPongObserved, isTrue);
    expect(early.exactContentValidated, isTrue);
    expect(early.send?.localWriteCompleted, isFalse);
    expect(early.send?.deviceAcceptanceConfirmed, isFalse);
    expect(early.roundTripSucceeded, isFalse);
    expect(early.applicationRttUs, isNull);
    expect(early.firstMatchingPongElapsedUs, isNotNull);
    fixture.receipts['negatives'] = results;
    await fixture.finish();
    fixture.checkPersistedProjection();
  });
}

final class _ProcessExportPlatform implements ExportPlatform {
  _ProcessExportPlatform(this.target);
  String target;
  String? stagedJson;

  @override
  Future<String?> choose(int job, String suggestedName) async => target;

  @override
  Future<void> cancelPanel(int job) async {}

  @override
  Future<void> publish(int job, String staging, String target) async {
    stagedJson = await File(staging).readAsString();
    // POSIX hard linking publishes the already flushed same-filesystem file
    // exclusively. The ordinary macOS App uses its native Save panel instead.
    final result = await Process.run('/bin/ln', [staging, target]);
    if (result.exitCode != 0) {
      throw ExportOutputException(
        File(target).existsSync()
            ? ExportFailure.targetExists
            : ExportFailure.publish,
      );
    }
  }
}

final class _Fixture {
  _Fixture(
    this.directory,
    List<RecordedPeerMode> modes,
    bool production,
    _WriteRelay? writeRelay,
    this.quitBarrier,
  ) : writeRelay = writeRelay,
      platform = _ProcessExportPlatform('${directory.path}/summary.json') {
    peer = BleRecordedPeer(
      modes,
      report: (fact) {
        final event = fact['event'] as String;
        final ordinal = (_peerOccurrences[event] ?? 0) + 1;
        _peerOccurrences[event] = ordinal;
        _peerEvents.remove((event, ordinal))?.complete();
      },
    );
    backend = recordedBackend(directory, peer);
    workerControl.listen((event) {
      if (event is SendPort) workerCommands.complete(event);
    });
    runtime = RuntimeController(
      resolveDirectory: () async => directory.path,
      bleDiscovery: BleDiscoveryOwner(backend),
      entry: production
          ? runtimeWorkerEntry
          : writeRelay == null
          ? companionFixtureWorker(workerControl.sendPort)
          : _relayWorker(
              workerControl.sendPort,
              writeRelay.ordered.sendPort,
              writeRelay.control.sendPort,
              quitBarrier?.port.sendPort,
            ),
    );
    device = DeviceModel(runtime);
    diagnostics = DiagnosticsModel(runtime, device);
    history = HistoryModel(runtime)..size = 2;
    export = ExportCoordinator(runtime, platform: platform);
  }
  final Directory directory;
  final _WriteRelay? writeRelay;
  final _QuitCompletionBarrier? quitBarrier;
  late final BleRecordedPeer peer;
  final _ProcessExportPlatform platform;
  final workerControl = ReceivePort();
  final workerCommands = Completer<SendPort>();
  final _peerEvents = <(String, int), Completer<void>>{};
  final _peerOccurrences = <String, int>{};
  final receipts = <String, Object?>{};
  late final CompanionFixtureBackend backend;
  late final RuntimeController runtime;
  late final DeviceModel device;
  late final DiagnosticsModel diagnostics;
  late final HistoryModel history;
  late final ExportCoordinator export;
  late final Map<DiagnosticOperation, String> profileIds;
  late final String selectionToken;
  bool finished = false;

  static Future<_Fixture> open(
    String name,
    List<RecordedPeerMode> modes, {
    bool production = false,
    bool saved = false,
    bool traceWrites = false,
    bool holdPingBeforeNative = false,
    bool failLogicalSave = false,
    bool holdQuitCompletion = false,
  }) async {
    final evidence = Platform.environment['MESHCHAN_BLE_RECORDED_EVIDENCE'];
    final directory = evidence == null
        ? await Directory.systemTemp.createTemp('ble-recorded-$name-')
        : await Directory(evidence).createTemp('$name-');
    final fixture = _Fixture(
      directory,
      modes,
      production,
      traceWrites || holdPingBeforeNative || holdQuitCompletion
          ? _WriteRelay(holdPingBeforeNative)
          : null,
      holdQuitCompletion ? _QuitCompletionBarrier() : null,
    );
    addTearDown(() async {
      try {
        await fixture.finish();
      } finally {
        if (evidence == null) await directory.delete(recursive: true);
      }
    });
    fixture.profileIds = await seedRecordedPresets(directory);
    fixture.receipts['presetIds'] = {
      for (final entry in fixture.profileIds.entries)
        entry.key.name: entry.value,
    };
    final prepared = saved ? await _prepareSaved(directory) : null;
    await fixture.runtime.start();
    expect(fixture.runtime.snapshot.phase, RuntimePhase.ready);
    if (prepared == null) {
      fixture.device.selectMode(DeviceConnectionMode.ble);
    } else {
      final connections = fixture.runtime.connections;
      await connections.restore();
      expect(connections.phase, ConnectionPhase.pending);
      final row = connections.candidate!;
      verifySavedBle(row);
      require(row.id == prepared.id, 'Restored the original saved ID');
      fixture.receipts['savedIdSha256'] = await savedBleDigest(row.id);
      fixture.savedId = row.id;
      expect(fixture.device.mode, DeviceConnectionMode.ble);
      expect(fixture.device.selectedTarget, isNull);
      expect(fixture.device.selectedSource, isNull);
      expect(fixture.device.bleSnapshot!.candidates, isEmpty);
      expect(fixture.runtime.resolveBleSelection(prepared.target), isNull);
    }
    await fixture.configure(DiagnosticOperation.ping);
    await fixture.diagnostics.preview();
    expect(
      fixture.diagnostics.result?.parameters.operation,
      DiagnosticOperation.ping,
    );
    await fixture.history.enter();
    expect(fixture.history.page?.items, isEmpty);
    expect(fixture.backend.nativeCalls, 0);
    expect(fixture.diagnostics.canStart, isFalse);
    fixture.selectionToken = (await fixture.scanAndSelect()).selectionId;
    if (prepared != null) {
      expect(fixture.runtime.resolveBleSelection(prepared.target), isNull);
    }
    expect(fixture.diagnostics.canStart, isTrue);
    fixture.receipts['scenario'] = name;
    if (failLogicalSave) {
      _logicalSaveFault(directory, enabled: true);
      addTearDown(() => _logicalSaveFault(directory, enabled: false));
    }
    return fixture;
  }

  LocalId? savedId;

  // Prepare the pointer with the ordinary worker and a separate discovery
  // owner. No Check or diagnostic runs in this session.
  static Future<({LocalId id, BleTarget target})> _prepareSaved(
    Directory directory,
  ) async {
    final prep = _Fixture(directory, [], true, null, null);
    try {
      await prep.runtime.start();
      final connections = prep.runtime.connections;
      final row = await connections.save(
        BleConnectionContent(name: savedBleName, hint: savedBleHint),
      );
      await connections.read(row.id);
      expect((await connections.lastUsed()).id, isNull);
      expect(prep.backend.nativeCalls, 0);
      final target = await prep.scanAndSelect();
      return (id: row.id, target: target);
    } finally {
      await prep.finish(write: false);
    }
  }

  Future<BleTarget> scanAndSelect() async {
    await device.scanBle();
    await backend.scanning.future;
    device.stopBleScan();
    await state((s) => s.gate == DeviceGateState.free);
    final scan = device.bleSnapshot!;
    expect(scan.phase, BleDiscoveryPhase.frozen);
    final candidate = scan.candidates.single;
    final row = runtime.connections.candidate;
    if (row == null) return device.selectBle(candidate.id)!;
    final calls = backend.nativeCalls;
    await device.confirm(row, bleRow: candidate.id);
    final target = device.selectedTarget as BleTarget;
    final source = device.selectedSource!;
    require(
      source.id == row.id &&
          source.generation == runtime.generation &&
          (await runtime.connections.lastUsed()).id == row.id,
      'Current confirmed saved source and pointer',
    );
    expect(
      runtime.resolveBleSelection(target)?.scanGeneration,
      scan.scanNumber,
    );
    expect(backend.nativeCalls, calls);
    expect(backend.attempts, isEmpty);
    expect(device.canCheck, isTrue);
    return target;
  }

  Future<void> configure(DiagnosticOperation operation) async {
    diagnostics.changeOperation(operation);
    await diagnostics.select(profileIds[operation]!);
    diagnostics.mode = ContentMode.hex;
    diagnostics.content.text = fixturePingHex;
  }

  Future<int> start(DiagnosticOperation operation) async {
    await configure(operation);
    if (runtime.snapshot.reviewAvailable &&
        device.restrictions.contains(DeviceRestriction.ownership)) {
      // A retained write needs an independent observation from the fixture.
      // Its arrival can unlock the control, but must never trigger a Start.
      final before = runtime.deviceIntentCount;
      await state((_) => device.restrictions.isEmpty);
      expect(runtime.deviceIntentCount, before);
    }
    expect(diagnostics.canStart, isTrue);
    await diagnostics.startDiagnostic();
    expect(diagnostics.actionFailure, isNull);
    return diagnostics.handle!.id;
  }

  Future<void> state(bool Function(RuntimeSnapshot) predicate) =>
      deviceState(runtime, predicate);

  Future<void> peerReached(String event, {int ordinal = 1}) async {
    if ((_peerOccurrences[event] ?? 0) >= ordinal) return;
    await _peerEvents
        .putIfAbsent((event, ordinal), Completer<void>.new)
        .future
        .timeout(const Duration(seconds: 10));
  }

  Future<DiagnosticRun> readHistory(String id) async {
    await history.select(id);
    expect(history.detailError, isNull);
    final run = history.detail!;
    expect(run.runId.value, id);
    return run;
  }

  Future<OperationSnapshot> settled(int id) async {
    await state(
      (s) =>
          s.operation?.attemptId == id &&
          s.operation?.done == true &&
          s.gate == DeviceGateState.free,
    );
    final result = diagnostics.attempt!;
    expect(result.attemptId, id);
    expect(result.resourcesReleased, isTrue);
    expect(result.observerCleanupComplete, isTrue);
    expect(result.cleanupSave?.finalCleanup, isTrue);
    return result;
  }

  Future<void> readExact(
    OperationSnapshot attempt,
    DiagnosticOperation operation,
  ) async {
    expect(attempt.registration?.state, RecordingSaveState.committed);
    expect(attempt.logicalSave?.state, RecordingSaveState.committed);
    expect(attempt.cleanupSave?.state, RecordingSaveState.committed);
    final run = await readHistory(attempt.runId!);
    expect(run.operation, operation);
    expect(run.profileId?.value, profileIds[operation]);
    checkSuccessfulRun(run);
    checkPrivate(
      jsonEncode([
        for (final (label, value) in [
          ...configurationFacts(run),
          ...logicalFacts(attempt.summary!),
        ])
          [label, observed(value)],
      ]),
    );
  }

  void checkPrivate(String json, {Iterable<String> extra = const []}) =>
      checkPrivateProjection(
        json,
        secrets: [
          ..._projectionSecrets,
          selectionToken,
          if (savedId case final id?) id.value,
          ...extra,
        ],
        privateBytes: peer.privateBytes,
      );

  void checkPersistedProjection() {
    final database = sqlite3.open(
      '${directory.path}/meshchan.sqlite',
      mode: OpenMode.readOnly,
    );
    try {
      for (final row in database.select(
        'SELECT configuration_json, result_json, cleanup_json FROM stored_runs',
      )) {
        for (final value in row.values.whereType<String>()) {
          checkPrivate(value);
        }
      }
    } finally {
      database.close();
    }
  }

  Future<void> finishFirstStart() async {
    if (savedId case final id?) {
      require(
        device.selectedSource?.id == id &&
            (device.selectedTarget as BleTarget).selectionId ==
                selectionToken &&
            (await runtime.connections.lastUsed()).id == id &&
            runtime.snapshot.gate == DeviceGateState.free &&
            backend.attempts.every(
              (a) =>
                  a.connecting.isCompleted &&
                  a.retired &&
                  a.release == BleRelease.released,
            ),
        'Saved selection remains current after full release',
      );
      receipts['registeredRunsAtCreate'] = [
        for (final attempt in backend.attempts) attempt.registeredRunsAtCreate,
      ];
      receipts['nativeConnectionAttempts'] = backend.attempts.length;
    }
    await finish();
  }

  Future<void> finish({bool write = true}) async {
    if (finished) return;
    finished = true;
    backend.holdDisconnect = false;
    for (final attempt in backend.attempts) {
      if (attempt.canceled.isCompleted &&
          attempt.release != BleRelease.released) {
        attempt.proveRelease();
      }
    }
    try {
      await quitBarrier?.release();
      export.stop();
      await export.drain();
      final result = await runtime.shutdown();
      require(
        result.canExit && result.workerExited && result.resourcesReleased,
        'Normal Quit released runtime and exited worker',
      );
      require(
        runtime.pendingCount == 0 &&
            runtime.openPortCount == 0 &&
            !backend.eventsObserved &&
            backend.attempts.every((attempt) => attempt.retired),
        'Worker mailbox, native observers and BLE connections released',
      );
      receipts.addAll({
        'released': result.resourcesReleased,
        'exited': result.workerExited,
        'ports': runtime.openPortCount,
        'pending': runtime.pendingCount,
      });
      if (write) writeReceipt();
    } finally {
      await disposeFixture();
    }
  }

  void writeReceipt() {
    receipts['fixturePid'] = pid;
    receipts['peer'] = peer.receipts;
    File('${directory.path}/recorded-receipt.json')
        .writeAsStringSync(jsonEncode(receipts), flush: true);
  }

  Future<void> disposeFixture() async {
    diagnostics.dispose();
    device.dispose();
    history.dispose();
    export.dispose();
    workerControl.close();
    quitBarrier?.port.close();
    writeRelay?.dispose();
    await backend.dispose();
  }
}
