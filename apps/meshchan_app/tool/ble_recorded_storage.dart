import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshchan_core/meshchan_core.dart';

import 'ble_recorded_peer.dart';
import 'device_scenario.dart' show require;

Future<Map<DiagnosticOperation, String>> seedRecordedPresets(
  Directory directory,
) async {
  final storage = await CoreStorage.open(dataDirectory: directory);
  try {
    return {
      for (final operation in [
        DiagnosticOperation.ping,
        DiagnosticOperation.respond,
      ])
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
    case 'reopen':
      final receipt = jsonDecode(
        File('${directory.path}/recorded-receipt.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      require(
        receipt['exited'] == true && receipt['released'] == true,
        'Previous normal Quit',
      );
      final expected = receipt['runs'] as Map<String, dynamic>;
      final storage = await CoreStorage.open(dataDirectory: directory);
      try {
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
        jsonEncode({'passed': true, 'runs': expected, 'storageClosed': true}),
      );
    default:
      exitCode = 64;
  }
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

void checkExport(Map<String, dynamic> root, Map<String, dynamic> expectedRuns) {
  void keys(Map<String, dynamic> value, String fields) {
    final expected = fields.split(' ').toSet();
    require(
      value.length == expected.length && value.keys.every(expected.contains),
      'Export object matches v1 field whitelist',
    );
  }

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
    final sent = result[isPing ? 'send' : 'lastSend'] as Map<String, dynamic>;
    keys(
      sent,
      'attempted pendingAtTermination deviceAcceptanceConfirmed dispatched localWriteCompleted localOkObserved commandFailure',
    );
    keys(
      result['reception'] as Map<String, dynamic>,
      'reason publishedEntries dispatchedReads completedReads',
    );
    require(
      result['failure'] == null && sent['commandFailure'] == null,
      'Successful export has no unobserved failure facts',
    );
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
