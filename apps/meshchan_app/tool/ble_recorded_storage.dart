import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'ble_capacity/evidence.dart' show bytesSha256;
import 'ble_recorded_peer.dart';
import 'device_scenario.dart' show require;

const savedBleName = 'SAVED_PROCESS_NAME 设备';
const savedBleHint = '  SAVED_PROCESS_HINT 🛰️  ';

// Compare the generated local ID across independent processes without
// copying it or the user-written fields into the evidence directory logs.
Future<String> savedBleDigest(LocalId id) => bytesSha256(utf8.encode(id.value));

void verifySavedBle(SavedConnection row) {
  final content = row.content;
  require(
    content is BleConnectionContent &&
        content.name == savedBleName &&
        content.hint == savedBleHint,
    'The saved BLE fields survived normal Quit',
  );
}

const lifecycleDraftTitle = 'BLE lifecycle fixture';
const lifecycleDraftBody = 'Committed draft survives the owned process';
const _recordedOperations = [
  DiagnosticOperation.ping,
  DiagnosticOperation.respond,
];

Future<Map<DiagnosticOperation, String>> seedRecordedPresets(
  Directory directory,
) async {
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    return {
      for (final operation in _recordedOperations)
        operation: (await storage.profiles.save(recordedPreset(operation)))
            .id
            .value,
    };
  } finally {
    await storage.close();
  }
}

Future<void> main(List<String> args) async {
  if (args.length != 2 || !args[1].startsWith('/')) {
    exitCode = 64;
    return;
  }
  final directory = Directory(args[1]);
  switch (args[0]) {
    case 'seed':
      require(
        directory.existsSync() && directory.listSync().isEmpty,
        'Empty owned fixture',
      );
      final ids = await seedRecordedPresets(directory);
      stdout.writeln(
        jsonEncode({
          for (final entry in ids.entries) entry.key.name: entry.value,
        }),
      );
    case 'reopen' || 'reopen-saved':
      final receipt = _readReceipt(directory);
      require(
        receipt['exited'] == true && receipt['released'] == true,
        'Previous normal Quit',
      );
      require(
        FileSystemEntity.typeSync(
              '${directory.path}/meshchan.sqlite',
              followLinks: false,
            ) ==
            FileSystemEntityType.file,
        'Existing recorded fixture database',
      );
      final expected = receipt['runs'] as Map<String, dynamic>;
      final presetIds = receipt['presetIds'] as Map<String, dynamic>?;
      final storage = await CoreStorage.open(dataDirectory: directory);
      try {
        if (args.first == 'reopen-saved') {
          final row = (await storage.connections.list()).items.single;
          verifySavedBle(row);
          require(
            presetIds != null &&
                await savedBleDigest(row.id) == receipt['savedIdSha256'] &&
                (await storage.connections.lastUsed()).id == row.id,
            'Original saved connection and last-used reference survived Quit',
          );
        }
        if (expected.isEmpty || presetIds != null) {
          final profiles = (await storage.profiles.list()).items;
          for (final operation in _recordedOperations) {
            final name = recordedPreset(operation).name;
            require(
              profiles.any(
                (profile) =>
                    profile.operation == operation &&
                    profile.name == name &&
                    (presetIds == null ||
                        profile.id.value == presetIds[operation.name]),
              ),
              'Seeded ${operation.name} preset survived normal Quit',
            );
          }
        }
        final page = await storage.history.query(size: PageSize(20));
        require(
          page.items.length == expected.length && page.nextCursor == null,
          'Exactly the expected persisted recordings',
        );
        for (final entry in expected.entries) {
          final run = await storage.history.read(LocalId(entry.key));
          require(
            run.operation.name == entry.value,
            'Reopened exact run and operation',
          );
          checkSuccessfulRun(run);
        }
        if (expected.isNotEmpty) {
          final published = File('${directory.path}/summary.json')
              .readAsStringSync();
          final summary = jsonDecode(published) as Map<String, dynamic>;
          checkExport(summary, expected);
          final fresh = jsonDecode(
            (await storage.history.exportSummary(
              size: PageSize(expected.length),
            )).json,
          );
          require(
            jsonEncode(summary['runs']) == jsonEncode(fresh['runs']),
            'Published rows match reopened SQLite byte for byte',
          );
          // The headless gate also exports a filtered continuation. The VM
          // fixture uses the same verifier for its native Save panel export.
          if (receipt['boundedExportRun'] case final String boundedId) {
            final bounded = jsonDecode(
              File('${directory.path}/bounded-summary.json').readAsStringSync(),
            ) as Map<String, dynamic>;
            checkExport(bounded, {boundedId: 'ping'});
            final excludedId = receipt['boundedExcludedRun'] as String?;
            final filter = excludedId == null
                ? HistoryQuery(recordState: DiagnosticRecordState.settled)
                : HistoryQuery(operation: DiagnosticOperation.ping);
            final first = await storage.history.query(
              filter: filter,
              size: PageSize(1),
            );
            final cursor = first.nextCursor!;
            if (excludedId != null) {
              final unfiltered = await storage.history.query(
                size: PageSize(1),
                after: cursor,
              );
              require(
                unfiltered.items.single.runId.value == excludedId &&
                    unfiltered.items.single.operation ==
                        DiagnosticOperation.respond,
                'Dropping the operation filter changes the continuation row',
              );
            }
            final page = await storage.history.exportSummary(
              filter: filter,
              size: PageSize(1),
              after: cursor,
            );
            if (receipt['boundedNextRun'] case final String nextId) {
              final widerPage = await storage.history.query(
                filter: filter,
                size: PageSize(2),
                after: cursor,
              );
              require(
                page.nextCursor?.runId.value == boundedId &&
                    widerPage.items.length == 2 &&
                    widerPage.items.first.runId.value == boundedId &&
                    widerPage.items.last.runId.value == nextId,
                'A larger page would include another matching Ping',
              );
            }
            final second = jsonDecode(page.json);
            require(
              jsonEncode(bounded['runs']) == jsonEncode(second['runs']),
              'Bounded export preserved the applied filter, size and input cursor',
            );
          }
        }
      } finally {
        await storage.close();
      }
      stdout.writeln(
        jsonEncode({
          'passed': true,
          'runs': expected,
          'storageClosed': true,
          if (args.first == 'reopen-saved') 'savedVerified': true,
        }),
      );
    case 'reopen-lifecycle':
      await _reopenLifecycle(directory);
    case 'reopen-quit-order':
      await _reopenQuitOrder(directory);
    case 'recover-interruption':
      await _verifyRecovered(directory, interruptedOwner: true);
    case 'inspect-save-failure':
      await _verifyRecovered(directory, interruptedOwner: false);
    default:
      exitCode = 64;
  }
}

Map<String, dynamic> _readReceipt(Directory directory) => jsonDecode(
  File('${directory.path}/recorded-receipt.json').readAsStringSync(),
) as Map<String, dynamic>;

Future<void> _verifyDraft(CoreStorage storage, String id) async {
  final draft = await storage.drafts.read(LocalId(id));
  require(
    draft.id.value == id &&
        draft.title == lifecycleDraftTitle &&
        draft.body == lifecycleDraftBody &&
        draft.revision == 1,
    'Reopened the exact committed lifecycle draft',
  );
}

Map<String, Object?> _runFacts(DiagnosticRun row) => {
  'operation': row.operation.name,
  'recordState': row.recordState.name,
  'logical': row.result?.reason?.name,
  'coreCleanup': row.cleanup.core.state.name,
  'hostCleanup': row.cleanup.hostSubscriptions.state.name,
};

Future<void> _reopenQuitOrder(Directory directory) async {
  final receipt = _readReceipt(directory);
  require(
    receipt['exited'] == true &&
        receipt['released'] == true &&
        receipt['ports'] == 0 &&
        receipt['pending'] == 0,
    'Normal shutdown and worker exit',
  );
  final expected = switch (receipt['scenario']) {
    'quit-before-disconnect' => LogicalReason.canceled,
    'disconnect-before-quit' => LogicalReason.sendFailed,
    _ => throw StateError('Expected a Quit ordering fixture'),
  };
  final order = receipt['quitOrder'] as Map<String, dynamic>;
  final id = LocalId(order['runId'] as String);
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    final page = await storage.history.query(size: PageSize(2));
    require(
      page.items.single.runId == id && page.nextCursor == null,
      'Exactly one recorded run after Quit',
    );
    final row = await storage.history.read(id);
    require(
      row.operation == DiagnosticOperation.ping &&
          row.recordState == DiagnosticRecordState.settled &&
          row.result?.reason == expected &&
          row.cleanup.core.state == CleanupState.succeeded &&
          row.cleanup.hostSubscriptions.state == CleanupState.notRequired &&
          row.recoveryReason == null &&
          (expected == LogicalReason.canceled ||
              row.result?.failure?.session?.kind == FailureKind.disconnected),
      'Preserve the exact logical outcome and final cleanup after normal Quit',
    );
  } finally {
    await storage.close();
  }
  stdout.writeln(
    jsonEncode({
      'runId': id.value,
      'logical': expected.name,
      'normalOwnerRelease': true,
      'storageClosed': true,
    }),
  );
}

Future<void> _reopenLifecycle(Directory directory) async {
  final receipt = _readReceipt(directory);
  require(
    receipt['exited'] == true && receipt['released'] == true,
    'Application shutdown acknowledged before process exit',
  );
  final expected = receipt['lifecycleRuns'] as Map<String, dynamic>;
  final operations = {
    for (final entry in expected.entries) entry.key: entry.value['operation'],
  };
  final draftId = receipt['draftId'] as String;
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    await _verifyDraft(storage, draftId);
    final page = await storage.history.query(size: PageSize(20));
    require(
      page.items.length == 5 && expected.length == 5 && page.nextCursor == null,
      'Exactly five canceled, failed, and successful recordings',
    );
    for (final entry in expected.entries) {
      final row = await storage.history.read(LocalId(entry.key));
      final actual = _runFacts(row);
      final recorded = entry.value as Map<String, dynamic>;
      require(
        actual.keys.every((key) => actual[key] == recorded[key]) &&
            row.recordState == DiagnosticRecordState.settled &&
            row.logicalEndedAt != null &&
            row.recoveryReason == null &&
            row.cleanup.aggregate == CleanupState.succeeded,
        'Exact logical result and final cleanup survive normal owner release',
      );
    }
    final all = await storage.history.exportSummary(size: PageSize(5));
    final files = receipt['lifecycleExport'] as Map<String, dynamic>;
    final filter = HistoryQuery(operation: DiagnosticOperation.ping);
    final successful = await storage.history.query(
      filter: filter,
      size: PageSize(2),
    );
    final cursor = successful.nextCursor!;
    require(
      cursor.runId.value == files['inputCursorRun'] &&
          successful.items.every(
            (r) => r.result?.reason == LogicalReason.completed,
          ),
      'The persisted bounded export input cursor follows two successful Pings',
    );
    final withoutFilter = await storage.history.query(
      size: PageSize(1),
      after: cursor,
    );
    require(
      withoutFilter.items.single.runId.value == files['excludedResponder'],
      'The query filter excludes the intervening canceled Responder',
    );
    final failedId = files['boundedRun'] as String;
    final bounded = await storage.history.exportSummary(
      filter: filter,
      size: PageSize(1),
      after: cursor,
    );
    final continuation = await storage.history.query(
      filter: filter,
      size: PageSize(1),
      after: bounded.nextCursor!,
    );
    require(
      bounded.nextCursor?.runId.value == failedId &&
          continuation.items.single.runId.value == files['nextRun'],
      'The filtered page contains only the failed Ping and has one continuation',
    );
    for (final (name, projection, runs) in [
      ('summary.json', all, operations),
      ('bounded-summary.json', bounded, {failedId: 'ping'}),
    ]) {
      final published = jsonDecode(
        File('${directory.path}/$name').readAsStringSync(),
      ) as Map<String, dynamic>;
      checkExport(published, runs, successful: false);
      require(
        jsonEncode(published['runs']) ==
            jsonEncode(jsonDecode(projection.json)['runs']),
        'Published fault export rows match the reopened product projection',
      );
    }
  } finally {
    await storage.close();
  }
  stdout.writeln(
    jsonEncode({
      'draftId': draftId,
      'runs': expected,
      'normalOwnerRelease': true,
      'storageClosed': true,
    }),
  );
}

Future<void> _verifyRecovered(
  Directory directory, {
  required bool interruptedOwner,
}) async {
  final receipt = _readReceipt(directory);
  final failure = receipt['logicalSaveFailure'] as Map<String, dynamic>?;
  final stored = interruptedOwner
      ? receipt['interruptedRun'] as Map<String, dynamic>
      : failure!['stored'] as Map<String, dynamic>;
  final id = interruptedOwner
      ? stored['runId'] as String
      : failure!['runId'] as String;
  if (interruptedOwner) {
    require(
      receipt['workerExited'] == true &&
          receipt['storageReleaseReported'] == false &&
          receipt['nativeReleasedAtShutdown'] == false &&
          receipt['canExit'] == false &&
          receipt['fixtureNativeRetired'] == true,
      'Worker loss and missing owner release refused clean Quit',
    );
  } else {
    require(
      receipt['exited'] == true &&
          receipt['released'] == true &&
          failure!['observedLogical'] == 'completed' &&
          failure['finalCleanupSaved'] == true &&
          failure['peerPings'] == 1,
      'Normal shutdown after one observed Ping whose logical save failed',
    );
  }
  final wasPrepared = stored['recordState'] == 'prepared';
  final reason = wasPrepared
      ? RecoveryReason.interrupted
      : RecoveryReason.cleanupUnconfirmed;
  final database = sqlite3.open(
    '${directory.path}/meshchan.sqlite',
    mode: OpenMode.readOnly,
  );
  try {
    final persisted = database
        .select(
          'SELECT run_id, operation, record_state, result_json, cleanup_json, recovery_reason FROM stored_runs',
        )
        .single;
    final cleanup = jsonDecode(persisted['cleanup_json'] as String);
    final logical = persisted['result_json'] as String?;
    require(
      persisted['run_id'] == id &&
          persisted['operation'] == 'ping' &&
          persisted['record_state'] == (wasPrepared ? 'prepared' : 'settled') &&
          (wasPrepared
              ? logical == null
              : jsonDecode(logical!)['reason'] == 'canceled') &&
          persisted['recovery_reason'] == null &&
          cleanup['core']['state'] ==
              (interruptedOwner
                  ? (wasPrepared ? 'unconfirmed' : 'pending')
                  : 'succeeded') &&
          cleanup['hostSubscriptions']['state'] == 'not_required',
      'Raw durable recording phase, logical result, and scopes before recovery',
    );
  } finally {
    database.close();
  }
  final storage = await CoreStorage.open(dataDirectory: directory);
  late final DiagnosticRun row;
  try {
    if (interruptedOwner) {
      await _verifyDraft(storage, receipt['draftId'] as String);
    }
    final page = await storage.history.query(size: PageSize(20));
    require(
      page.items.single.runId.value == id && page.nextCursor == null,
      'Exactly one owned recording',
    );
    row = await storage.history.read(LocalId(id));
    require(
      row.operation == DiagnosticOperation.ping &&
          row.recordState == DiagnosticRecordState.recoveredArchived &&
          row.recoveryReason == reason &&
          row.recoveredAt != null &&
          row.result?.reason == (wasPrepared ? null : LogicalReason.canceled) &&
          (row.logicalEndedAt == null) == wasPrepared &&
          row.cleanup.core.state ==
              (interruptedOwner
                  ? CleanupState.unconfirmedAfterExit
                  : CleanupState.succeeded) &&
          row.cleanup.hostSubscriptions.state == CleanupState.notRequired,
      'Recovery preserves committed logical and cleanup facts for the same run',
    );
  } finally {
    await storage.close();
  }
  stdout.writeln(
    jsonEncode({
      'runId': id,
      'before': stored,
      'after': _runFacts(row),
      'recoveryReason': reason.name,
      'normalOwnerRelease': !interruptedOwner,
      'storageClosed': true,
    }),
  );
}

void checkSuccessfulRun(DiagnosticRun run) {
  require(
    run.recordState == DiagnosticRecordState.settled &&
        run.logicalEndedAt != null &&
        run.result?.reason == LogicalReason.completed &&
        run.cleanup.core.state == CleanupState.succeeded &&
        run.cleanup.hostSubscriptions.state == CleanupState.notRequired &&
        run.cleanup.aggregate == CleanupState.succeeded &&
        run.recoveryReason == null &&
        run.profileId != null,
    'Persisted logical result, profile attribution and final cleanup',
  );
  final configuration = run.configuration as TaskConfiguration;
  require(
    configuration.sendChannelIndex == fixtureSendChannel &&
        configuration.receiveChannelIndex == fixtureReceiveChannel &&
        configuration.route.routeDescriptor == fixtureRoute &&
        configuration.route.pathByteCount == fixturePath.length,
    'Persisted safe configuration corresponds to the captured invocation',
  );
  checkSuccessfulResult(run.result!);
}

void checkSuccessfulResult(LogicalSummary summary) {
  bool localAccepted(SendFacts? send) =>
      send?.attempted == true &&
      send?.dispatched == true &&
      send?.localWriteCompleted == true &&
      send?.localOkObserved == true &&
      send?.deviceAcceptanceConfirmed == true &&
      send?.pendingAtTermination == false;
  switch (summary) {
    case PingSummary():
      require(
        summary.reason == LogicalReason.completed &&
            localAccepted(summary.send) &&
            summary.matchingPongObserved == true &&
            summary.exactContentValidated == true &&
            summary.roundTripSucceeded == true &&
            summary.applicationRttUs != null &&
            summary.applicationRttUs == summary.firstMatchingPongElapsedUs,
        'Successful App Ping required exact Pong and actual local acceptance',
      );
    case RespondSummary():
      require(
        summary.reason == LogicalReason.completed &&
            summary.responseAttempts == 1 &&
            summary.localResponsesConfirmed == 1 &&
            summary.processedEntries! >= 2 &&
            localAccepted(summary.lastSend) &&
            summary.listenStopReason == ListenStopReason.responseLimit,
        'Finite App Responder recorded its local acknowledgment and response limit',
      );
    default:
      throw StateError('Expected Ping or Responder summary');
  }
}

void checkExport(
  Map<String, dynamic> root,
  Map<String, dynamic> expectedRuns, {
  bool successful = true,
}) {
  void keys(Map<String, dynamic> value, String fields) {
    final expected = fields.split(' ').toSet();
    require(
      value.length == expected.length && value.keys.every(expected.contains),
      'Export object matches v1 field whitelist',
    );
  }

  void session(Map<String, dynamic> value) => keys(
    value,
    'kind stage commandOpcode expectedResponseOpcode deviceErrorCode deviceErrorName',
  );

  keys(root, 'diagnosticSummaryFormatVersion exportedAt runs');
  require(
    root['diagnosticSummaryFormatVersion'] == 1 &&
        DateTime.parse(root['exportedAt'] as String).isUtc,
    'Export format and UTC clock',
  );
  final runs = (root['runs'] as List).cast<Map<String, dynamic>>();
  require(
    runs.length == expectedRuns.length &&
        runs.map((r) => r['runId']).toSet().length == runs.length,
    'Unique exported run IDs',
  );
  for (final run in runs) {
    keys(
      run,
      'runId operation appVersion diagnosticSummaryFormatVersion configuration preparedAt logicalEndedAt recordState result cleanup recoveredAt recoveryReason',
    );
    final operation = run['operation'];
    require(
      expectedRuns[run['runId']] == operation,
      'Export associates the same run and operation',
    );
    final config = run['configuration'] as Map<String, dynamic>;
    final isPing = operation == 'ping';
    final taskFields = isPing
        ? 'responseTimeoutSeconds contentByteLength'
        : 'listenDurationSeconds maxResponses cacheCapacity cacheTtlUs';
    keys(
      config,
      'operation budgets appTargetVersion maxQueuedCommands sendChannelIndex receiveChannelIndex route maxEntries maxReadsPerBatch diagnosticWireVersion diagnosticDataType $taskFields',
    );
    keys(
      config['budgets'] as Map<String, dynamic>,
      'requestTimeoutSeconds initializationTimeoutSeconds startupDelayMilliseconds taskTimeoutSeconds',
    );
    keys(
      config['route'] as Map<String, dynamic>,
      'routeDescriptor pathByteCount',
    );
    final cleanup = run['cleanup'] as Map<String, dynamic>;
    keys(cleanup, 'core hostSubscriptions aggregate');
    for (final scope in ['core', 'hostSubscriptions']) {
      final value = cleanup[scope] as Map<String, dynamic>;
      keys(value, 'state failures');
      require(
        (value['failures'] as List).isEmpty,
        'Successful export cleanup has no failures',
      );
    }
    final result = run['result'] as Map<String, dynamic>;
    final resultFields = isPing
        ? 'send reception processedEntries matchingPongObserved exactContentValidated roundTripSucceeded firstMatchingPongElapsedUs applicationRttUs matchingPongDuplicates'
        : 'lastSend reception processedEntries listenStopReason responseAttempts localResponsesConfirmed duplicates conflicts cacheCapacityRejections returnCapacityRejections';
    keys(result, 'operation reason stage failure $resultFields');
    final sent = result[isPing ? 'send' : 'lastSend'] as Map<String, dynamic>?;
    if (sent != null) {
      keys(
        sent,
        'attempted pendingAtTermination deviceAcceptanceConfirmed dispatched localWriteCompleted localOkObserved commandFailure',
      );
      if (sent['commandFailure'] case final Map<String, dynamic> failure) {
        keys(
          failure,
          'commandOpcode dispatched localWriteCompleted matchingResponseObserved sessionFailure',
        );
        session(failure['sessionFailure'] as Map<String, dynamic>);
      }
    }
    final reception = result['reception'] as Map<String, dynamic>?;
    if (reception != null) {
      keys(reception, 'reason publishedEntries dispatchedReads completedReads');
    }
    if (result['failure'] case final Map<String, dynamic> failure) {
      keys(failure, 'domain kind stage hostCleanupStage session');
      if (failure['session'] case final Map<String, dynamic> value) {
        session(value);
      }
    }
    if (successful) {
      require(
        result['failure'] == null &&
            reception != null &&
            sent != null &&
            sent['commandFailure'] == null,
        'Successful export has no unobserved failure facts',
      );
    }
  }
}

void checkPrivateProjection(
  String json, {
  required Iterable<String> secrets,
  required Iterable<List<int>> privateBytes,
}) {
  final lower = json.toLowerCase();
  void absent(String value) => require(
    !lower.contains(value.toLowerCase()),
    'Private fixture data does not leak into diagnostic projection',
  );
  for (final secret in secrets) {
    absent(secret);
  }
  for (final id in [
    fixtureLocalTestId,
    fixturePeerTestId,
    0xc837e752,
    0x12345678,
  ]) {
    absent('$id');
    absent(id.toRadixString(16));
    final bytes = ByteData(4)..setUint32(0, id, Endian.little);
    absent(base64Encode(bytes.buffer.asUint8List()));
  }
  for (final bytes in privateBytes.where((bytes) => bytes.length >= 4)) {
    absent(bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join());
    absent(base64Encode(bytes));
    absent(base64UrlEncode(bytes).replaceAll('=', ''));
    absent(jsonEncode(bytes));
    absent(String.fromCharCodes(bytes));
  }
}
