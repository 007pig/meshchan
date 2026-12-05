import 'dart:convert';
import 'dart:io';

import 'package:meshchan_core/meshchan_core.dart';

import 'ble_recorded_peer.dart';
import 'device_scenario.dart' show require;

const _title = 'BLE lifecycle fixture';
const _body = 'Saved while the BLE release was held';

Future<void> main(List<String> args) async {
  if (args.length != 2 || !args[1].startsWith('/')) {
    exitCode = 64;
    return;
  }
  final directory = Directory(args[1]);
  switch (args[0]) {
    case 'seed':
      require(directory.listSync().isEmpty, 'Empty owned fixture');
      final preset = recordedPreset(DiagnosticOperation.ping);
      final ping = preset.parameters as PingProfileParameters;
      final storage = await CoreStorage.open(dataDirectory: directory);
      try {
        await storage.profiles.save(
          ProfileContent(
            name: preset.name,
            parameters: PingProfileParameters(
              budgets: const ProfileBudgets(
                taskTimeoutSeconds: 180,
                initializationTimeoutSeconds: 180,
              ),
              sendChannelIndex: ping.sendChannelIndex,
              receiveChannelIndex: ping.receiveChannelIndex,
              route: ping.route,
              endpoints: ping.endpoints,
              responseTimeoutSeconds: ping.responseTimeoutSeconds,
              maxEntries: ping.maxEntries,
            ),
          ),
        );
      } finally {
        await storage.close();
      }
      File('${directory.path}/active-lifecycle').createSync();
    case 'reopen':
      final receipt = jsonDecode(
        File('${directory.path}/lifecycle-receipt.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      require(
        receipt['workerExited'] == true &&
            receipt['resourcesReleased'] == true &&
            receipt['appExited'] == true,
        'Previous normal Quit and independent process exit',
      );
      final ids = (receipt['runs'] as List<dynamic>).cast<String>().toSet();
      require(ids.length == 2, 'Two unique run IDs');
      final storage = await CoreStorage.open(dataDirectory: directory);
      try {
        final drafts = (await storage.drafts.list()).items;
        require(
          drafts.length == 1 &&
              drafts.single.title == _title &&
              drafts.single.body == _body &&
              drafts.single.revision == 1,
          'Exact first draft revision saved before teardown',
        );
        final page = await storage.history.query(size: PageSize(3));
        require(
          page.items.length == 2 && page.nextCursor == null,
          'Exactly two recordings',
        );
        for (final id in ids) {
          final run = await storage.history.read(LocalId(id));
          require(
            run.operation == DiagnosticOperation.ping &&
                run.recordState == DiagnosticRecordState.settled &&
                run.result?.reason == LogicalReason.canceled &&
                run.cleanup.core.state == CleanupState.succeeded &&
                run.cleanup.aggregate == CleanupState.succeeded &&
                run.recoveryReason == null,
            'Exact canceled run and released cleanup persisted in SQLite',
          );
        }
        stdout.writeln(jsonEncode({'runs': ids.toList(), 'drafts': 1}));
      } finally {
        await storage.close();
      }
      stdout.writeln(jsonEncode({'storageClosed': true}));
    default:
      exitCode = 64;
  }
}
