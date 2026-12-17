import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/history/view.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';

import '../../../packages/meshchan_core/test/support/interop_privacy.dart';
import '../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../tool/interop.dart' show readInteropHistory;
import 'support/connection_ui.dart';

const _directories = String.fromEnvironment('INTEROP_DIR');
const _expectations = String.fromEnvironment('INTEROP_EXPECTED');

// The separate product processes use the default worker. Instrument only
// these additional widget reopens, before any native I/O could start.
void Function(WorkerBootstrap) _audit(SendPort receipt) => (bootstrap) {
  final port = ReceivePort();
  var calls = 0;
  Never forbidden() {
    calls++;
    throw StateError('Unexpected device access during offline inspection.');
  }

  final worker = WorkerDispatcher(
    bootstrap,
    send: bootstrap.events.send,
    finish: () {
      receipt.send(calls);
      port.close();
    },
    enumeratePorts: forbidden,
    createCheckTransport: (_) => forbidden(),
    createDiagnosticTransport: (_) => forbidden(),
  );
  port.listen(worker.receive);
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};

Future<void> _legacyViews(ConnectionUi ui) async {
  String field(String key) =>
      ui.tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;
  await ui.click(find.text('Drafts').first);
  await ui.until(() => ui.quit.editor.items.isNotEmpty);
  await ui.click(find.byKey(ValueKey(ui.quit.editor.items.single.id)));
  await ui.until(() => ui.quit.editor.baseline != null);
  expect(field('draft-body') == 'legacy 中文😀\r\nbody', isTrue);
  await ui.click(find.text('Profiles and settings').first);
  final profiles = ui.quit.profiles;
  await ui.until(() => profiles.items.isNotEmpty);
  for (final item in profiles.items) {
    final key = find.byKey(ValueKey(item.id.value), skipOffstage: false);
    await ui.tester.ensureVisible(key);
    await ui.tester.pump();
    expect(find.text(item.name).evaluate().isNotEmpty, isTrue);
  }
  final legacy = profiles.items.singleWhere((p) => p.name == 'legacy send');
  await ui.click(find.text('Settings'));
  await ui.until(() => profiles.settings != null);
  expect(field('default-id') == legacy.id.value, isTrue);
  expect(field('history-limit') == '1000', isTrue);
}

bool _containsPrivateMarker(String text, List<String> forbidden) {
  final normalized = text.toLowerCase();
  return forbidden.any((marker) => normalized.contains(marker.toLowerCase()));
}

Future<void> _render(
  WidgetTester tester,
  DiagnosticRun run,
  List<String> forbidden,
  bool Function(String) privateBytes,
  RegExp? savedPort,
  RegExp privateNumeric,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: HistoryDetail(run: run)),
      ),
    ),
  );
  final text = tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(HistoryDetail),
          matching: find.byType(Text),
        ),
      )
      .map((w) => w.data ?? w.textSpan!.toPlainText())
      .join('\n');
  final lines = text.split('\n');
  for (final fact in [
    'Run ID: ${run.runId.value}',
    'Saved profile ID: ${run.profileId?.value ?? 'Not observed'}',
    'Recorded operation: ${run.operation.name}',
    'Prepared at (UTC): ${run.preparedAt.toIso8601String()}',
    'Record state: ${run.recordState.name}',
    'Request timeout (s): ${run.configuration.budgets.requestTimeoutSeconds}',
    'Aggregate cleanup: ${run.cleanup.aggregate.name}',
    'Recovered at (UTC): Not observed',
    'Recovery reason: Not observed',
    if (run.result?.reason case final reason?) 'Reason: ${reason.name}',
    if (run.result is PingSummary) ...[
      'Matching PONG observed: true',
      'Exact content validated: true',
      'Round trip succeeded: true',
      'Send matching local OK observed: true',
      'Send device acceptance confirmed: true',
    ],
  ]) {
    expect(
      lines.where((line) => line == fact).length,
      1,
      reason: 'Missing or duplicate ${fact.split(':').first}',
    );
  }
  bool containsPrivate(String detail) =>
      _containsPrivateMarker(detail, forbidden) ||
      privateBytes(detail) ||
      privateNumeric.hasMatch(detail) ||
      (savedPort?.hasMatch(detail) ?? false);
  expect(
    containsPrivate(text),
    isFalse,
    reason: 'Private value in History detail',
  );
  for (final line in [
    'RSSI: -45',
    'runNonce: b64ce1a53a9ca4f108665fc69f3df2c0',
    'Run nonce = B64CE1A53A9CA4F108665FC69F3DF2C0',
    'dispatchToken: 314',
    'selectionId: AbCdEfGhIjKlMnOpQrStUvWx.1',
    'Selection ID = "_-CdEfGhIjKlMnOpQrStUvWx.z1"',
    'Row 1 · RSSI -45',
    'Sender test ID: 123',
    'Local test ID: 9b5938af',
    'Peer test ID: d78f3b2e',
    'senderTestId=9B5938AF',
    'target_test_id D78F3B2E',
    '001180ff',
    '[0,17,128,255]',
    'ABGA/w==',
    '505249564154455f43484154',
    'UFJJVkFURV9DSEFU',
    '00 f9 e3 a8 b7 c1 fe',
    'PRIVATE_CHAT',
    'synthetic-1b8',
    'pathHex: A7',
    'Route path: a7',
    'Path: [167]',
    'runNonce: ${List<int>.generate(16, (index) => index)}',
    'fenceDispatchAddress: 83217391',
    'Fence dispatch address: 0x4F5CAAF',
    '{"scanNumber":42}',
    'discoveryGeneration=17',
    'Scan number: 42',
    'Discovery generation 17',
    'Device · Scan 42',
    '(device 2) · -27 dBm',
    '(device 2)',
    '-27 dBm',
    '+3 dBm',
    '· 0 dBm',
  ]) {
    expect(containsPrivate('$text\n$line'), isTrue);
  }
  expect(containsPrivate('$text\nRun ID: AbCdEfGhIjKlMnOpQrStUvWx.1'), isFalse);
  expect(
    containsPrivate('$text\nRun ID: a7b52da7\nRoute path bytes: 1'),
    isFalse,
  );
  expect(
    containsPrivate('$text\nRun ID: 9b5938af\nPeer test ID count: d78f3b2e'),
    isFalse,
  );
  expect(
    containsPrivate('$text\n(device unavailable)\n-27 ms\nTX power: 20 dBm'),
    isFalse,
  );
  expect(
    containsPrivate('$text\nRSSI: unknown\nDispatch token count: 3'),
    isFalse,
  );
  expect(
    containsPrivate('$text\nScan 42 devices\nDiscovery generation count: 17'),
    isFalse,
  );
  expect(
    containsPrivate(
      '$text\nRun nonce length: 16\nFence dispatch address: unknown',
    ),
    isFalse,
  );
}

void main() {
  test('History privacy detects hex, Base64 and decimal byte sequences', () {
    const markers = [
      '003c3eff',
      'be91dc4f',
      '00f9e3a8b7c1fe',
      '0011133C3E80FF',
    ];
    for (final value in [
      '003C3EFF',
      'BE91DC4F',
      '00F9e3A8b7C1FE',
      '0011133c3e80ff',
    ]) {
      expect(_containsPrivateMarker('Detail: $value', markers), isTrue);
    }
    expect(_containsPrivateMarker('Detail: 003C3E', markers), isFalse);
    final containsPrivate = privateByteMatcher([
      [0, 60, 62, 255],
      [0, 249, 227, 168, 183, 193, 254],
      [190, 145, 220, 79],
      [0, 17, 19, 60, 62, 128, 255],
      utf8.encode('PRIVATE_CHAT'),
    ]);
    expect(containsPrivate('00 f9 E3 a8 b7 c1 fe'), isTrue);
    expect(containsPrivate('BE\t91\nDC  4F'), isTrue);
    expect(
      containsPrivate('3C 0D 00 3E 03 01 A7 34 12 00 11 13 3C 3E 80 FF'),
      isTrue,
    );
    expect(containsPrivate('00 f9 e3 a8 b7 c1 ff'), isFalse);
    expect(containsPrivate('1BE 91 DC 4F'), isFalse);
    expect(containsPrivate('BE 91 DC 4F0'), isFalse);
    expect(containsPrivate('UFJJVkFURV9DSEFU'), isTrue);
    expect(containsPrivate(utf8.encode('PRIVATE_CHAT').toString()), isTrue);
    for (final value in [
      'ADw+/w==',
      'ADw-_w',
      'APnjqLfB/g==',
      'APnjqLfB_g',
      'vpHcTw==',
      'vpHcTw',
      'ABETPD6A/w==',
      'ABETPD6A_w',
    ]) {
      expect(containsPrivate('Detail: $value'), isTrue);
    }
    expect(containsPrivate('Detail: qgA8Pv9V'), isTrue);
    for (final header in [
      [255],
      [255, 254],
      [255, 254, 253],
    ]) {
      final frame = [...header, 190, 145, 220, 79, 85];
      expect(containsPrivate('frame=${base64Encode(frame)}'), isTrue);
      expect(
        containsPrivate(base64UrlEncode(frame).replaceAll('=', '')),
        isTrue,
      );
    }
    expect(containsPrivate(base64Encode([170, 0, 60, 62, 254, 85])), isFalse);
    expect(containsPrivate('Detail: VPHCTW=='), isFalse);
    expect(containsPrivate('Content: [0, 60, 62, 255]'), isTrue);
    expect(containsPrivate('Route: [190,145,220,79]'), isTrue);
    expect(containsPrivate('Frame: [170, 190, 145, 220, 79, ...]'), isTrue);
    expect(containsPrivate('Frame: [170, 190, 145, 220, 79'), isTrue);
    expect(containsPrivate('Frame: [170, 190, 145, 220, ...]'), isFalse);
    expect(containsPrivate('Frame: [170, 190,\n145, 220, 79, 85]'), isTrue);
    expect(containsPrivate('[10, 60, 62, 255]'), isFalse);
    expect(containsPrivate('[0, 60] [62, 255]'), isFalse);
    expect(containsPrivate('[0, 60, 62, 2550]'), isFalse);
  });

  testWidgets(
    'Closed interop stores render saved choices and attributed History',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final expected =
          jsonDecode(File(_expectations).readAsStringSync()) as Map;
      final paths = _directories.split(':');
      expect(paths.toSet().length, paths.length);
      expect(paths.length, expected.length);
      for (final path in paths) {
        final facts = expected[path] as Map;
        final rows = facts['history'] as List;
        final forbidden = (facts['forbidden'] as List).cast<String>();
        final privateNumeric = RegExp(
          facts['privateNumericPattern'] as String,
          caseSensitive: false,
        );
        final privateBytes = privateByteMatcher(
          (facts['privateBytes'] as List).cast<List>().map(
            (v) => v.cast<int>(),
          ),
        );
        expect(rows.isNotEmpty, isTrue);
        expect(
          path.startsWith('/') &&
              Directory(path).resolveSymbolicLinksSync() == path &&
              FileSystemEntity.typeSync(
                    '$path/meshchan.sqlite',
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.file,
          isTrue,
        );
        late Future<dynamic> calls;
        late CompanionFixtureBackend ble;
        final runtime = (await tester.runAsync(() async {
          final receipt = ReceivePort();
          calls = receipt.first;
          ble = CompanionFixtureBackend(Directory(path), sameNamePeers: true);
          final runtime = RuntimeController(
            resolveDirectory: () async => path,
            entry: _audit(receipt.sendPort),
            bleDiscovery: BleDiscoveryOwner(ble),
          );
          addTearDown(() async {
            await runtime.shutdown();
            await ble.dispose();
            receipt.close();
          });
          await runtime.start();
          return runtime;
        }))!;
        final ui = ConnectionUi(tester, runtime);
        await ui.mount();
        final session = ui.session;
        final candidate = session.candidate;
        final pattern = facts['savedPortPattern'] as String?;
        final savedPort = pattern == null
            ? null
            : RegExp(pattern, caseSensitive: false);
        final content = candidate?.content;
        if (content is TcpConnectionContent) {
          expect(savedPort?.hasMatch('Saved port: ${content.port}'), isTrue);
          for (final entry in [
            {'savedPort': content.port},
            {'tcp_port': content.port},
            {'saved_port': content.port.toString()},
          ]) {
            expect(savedPort?.hasMatch(jsonEncode(entry)), isTrue);
          }
          expect(
            savedPort?.hasMatch(jsonEncode({'durationMs': content.port})),
            isFalse,
          );
          expect(savedPort?.hasMatch('Duration: ${content.port} ms'), isFalse);
        } else {
          expect(savedPort == null, isTrue);
        }
        expect(
          (await tester.runAsync(session.lastUsed))!.id == candidate?.id,
          isTrue,
        );
        if (candidate == null) {
          expect(find.text('No saved connections yet.'), findsOneWidget);
        } else {
          expect(session.phase, ConnectionPhase.pending);
          expect(find.text('Pending confirmation'), findsOneWidget);
          expect(
            find.text('1. ${candidate.content.name}').evaluate().isNotEmpty,
            isTrue,
          );
          expect(ui.control('row', candidate.id).evaluate().isNotEmpty, isTrue);
        }
        expect(ui.quit.device.selectedTarget, isNull);
        if (candidate?.content is! BleConnectionContent) await _legacyViews(ui);
        final runs = (await tester.runAsync(
          () => readInteropHistory(runtime),
        ))!;
        expect(runs.length, rows.length);
        expect(runs.map((r) => r.runId).toSet().length, rows.length);
        for (final run in runs) {
          final expectedRow = rows.singleWhere(
            (r) => r['runId'] == run.runId.value,
          );
          expect(
            run.profileId?.value == expectedRow['profileId'],
            isTrue,
            reason: 'Incorrect saved profile attribution',
          );
        }
        expect(session.source, isNull);
        expect(session.target, isNull);
        expect(
          (await tester.runAsync(session.lastUsed))!.id == candidate?.id,
          isTrue,
        );
        await ui.close();
        expect(
          await tester.runAsync(
            () => calls.timeout(const Duration(seconds: 5)),
          ),
          0,
        );
        expect(ble.nativeCalls, 0);
        expect(ble.attempts, isEmpty);
        // This widget has no open session to reconstruct historical fields from.
        for (final run in runs) {
          await _render(
            tester,
            run,
            forbidden,
            privateBytes,
            savedPort,
            privateNumeric,
          );
        }
      }
    },
    skip: _directories.isEmpty && _expectations.isEmpty,
  );
}
