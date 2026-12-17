import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/history/view.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show SerialPortDescription, UsbSerialTarget;
import 'package:sqlite3/sqlite3.dart';

import '../../../packages/meshchan_core/test/support/interop_privacy.dart';
import '../tool/device_scenario.dart' show deviceState;
import '../tool/diagnostic_fixture.dart';

const _path = ' /synthetic/usb-2d8 ';
const _name = 'offline-name-2d8';
const _preset = 'preset-name-2d8';
const _hint = '/synthetic/profile-2d8';
const _cause = 'transport-private-2d8';
const _payload = 'bytes-2d8';

final _payloadBytes = utf8.encode(_payload);
final _payloadHex = _payloadBytes
    .map((b) => b.toRadixString(16).padLeft(2, '0'))
    .join();
final _containsBytes = privateByteMatcher([_payloadBytes]);

bool _containsPayload(String output) =>
    output.contains(_payload) ||
    output.toLowerCase().contains(_payloadHex) ||
    _containsBytes(output);

final class _FailedOpen extends DiagnosticFixtureTransport {
  @override
  Future<void> open() async {
    await super.open();
    throw StateError('$_cause $_path');
  }
}

void Function(WorkerBootstrap) _entry(SendPort receipt) => (bootstrap) {
  final port = ReceivePort();
  final attempts = <DiagnosticFixtureTransport>[];
  var exact = true;
  final worker = WorkerDispatcher(
    bootstrap,
    send: bootstrap.events.send,
    enumeratePorts: () => const [SerialPortDescription(path: _path)],
    createDiagnosticTransport: (target) {
      exact &= target is UsbSerialTarget && target.portPath == _path;
      attempts.add(
        attempts.isEmpty ? _FailedOpen() : DiagnosticFixtureTransport(),
      );
      return attempts.last;
    },
    finish: () {
      receipt.send([
        exact,
        for (final attempt in attempts) (attempt.opens, attempt.closes),
      ]);
      port.close();
    },
  );
  port.listen(worker.receive);
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};

void main() {
  test('DATA-01 detects USB payloads inside frames and encoded output', () {
    final bytes = utf8.encode(_payload);
    final frame = [255, ...bytes, 85];
    for (final value in [
      jsonEncode({'detail': frame}),
      'received $frame',
      base64Encode(frame),
      base64UrlEncode(frame).replaceAll('=', ''),
      '62797465732D326438',
    ]) {
      expect(_containsPayload(value), isTrue);
    }
    final other = [255, ...bytes.take(bytes.length - 1), 0, 85];
    expect(_containsPayload(jsonEncode(other)), isFalse);
    expect(_containsPayload(base64Encode(other)), isFalse);
  });

  testWidgets(
    'DATA-01 saved USB open failure and retry preserve only diagnostic facts',
    (tester) async {
      final markers = [_name, _preset, _hint, _path.trim(), _cause];
      void check(String output, String surface) {
        expect(
          markers.any(output.contains) || _containsPayload(output),
          isFalse,
          reason: 'Unexpected private value in $surface',
        );
      }

      final runs = (await tester.runAsync(() async {
        final dir = Directory.systemTemp.createTempSync(
          'meshchan-usb-privacy-',
        );
        final events = ReceivePort();
        final receipt = events.first;
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: _entry(events.sendPort),
        );
        try {
          await runtime.start();
          final session = runtime.connections;
          final row = await session.save(
            UsbConnectionContent(name: _name, portPath: _path),
          );
          markers.add(row.id.value);
          final resolved = await runtime.resolveParameters(diagnosticRequest());
          final profile = await runtime.saveProfile(
            ProfileContent(
              name: _preset,
              portHint: _hint,
              parameters: resolved.parameters,
            ),
            session: 1,
          );
          await session.read(row.id);
          final saved = session.candidate!.content as UsbConnectionContent;
          expect(saved.name == _name && saved.portPath == _path, isTrue);
          final preset = await runtime.readProfile(profile.id.value);
          expect(preset.name == _preset && preset.portHint == _hint, isTrue);
          await runtime.refreshDevicePorts(1);
          await session.confirmUsb(_path);
          final source = session.source!;
          final target = session.target!;
          expect(source.id == row.id, isTrue);
          final runs = <DiagnosticRun>[];
          for (final failed in [true, false]) {
            final handle = runtime.startRecordedDiagnostic(
              target,
              PingParameterRequest(
                profileId: profile.id,
                content: utf8.encode(_payload),
              ),
              source: source,
            );
            await handle.accepted;
            await deviceState(
              runtime,
              (s) =>
                  s.operation?.attemptId == handle.id &&
                  s.operation!.done &&
                  s.gate == DeviceGateState.free,
            );
            final id = runtime.snapshot.operation!.runId!;
            final value = await runtime.historyRequest(
              ReadHistory(id),
            ) as HistoryRunValue;
            final run = value.run;
            runs.add(run);
            expect(
              run.runId.value == id && run.profileId == profile.id,
              isTrue,
            );
            expect({row.id, profile.id, run.runId}.length, 3);
            expect(run.recordState, DiagnosticRecordState.settled);
            final result = run.result! as PingSummary;
            if (failed) {
              expect(result.reason, LogicalReason.initializationFailed);
              expect(result.failure!.session!.kind, FailureKind.transport);
              expect(result.failure!.session!.stage, SessionStage.opening);
            } else {
              expect(result.roundTripSucceeded, isTrue);
              expect(result.exactContentValidated, isTrue);
            }
            final exported = await runtime.historyRequest(
              const ExportHistoryPage(HistorySelection()),
            ) as HistoryExportValue;
            final body = exported.page.json;
            check(body, 'export');
            final decoded = jsonDecode(body) as Map<String, dynamic>;
            check(decoded.toString(), 'decoded export');
            expect(decoded.toString().contains(profile.id.value), isFalse);
            final exportedRuns = decoded['runs'] as List;
            expect(exportedRuns.length, runs.length);
            for (final (index, record) in runs.reversed.indexed) {
              expect(
                exportedRuns[index]['runId'] == record.runId.value,
                isTrue,
              );
            }
            expect((await session.lastUsed()).id == row.id, isTrue);
            expect(
              session.source == source && session.target == target,
              isTrue,
            );
          }
          expect((await runtime.shutdown()).canExit, isTrue);
          expect(await receipt.timeout(const Duration(seconds: 5)), [
            true,
            (1, 1),
            (1, 1),
          ]);
          final db = sqlite3.open(
            '${dir.path}/meshchan.sqlite',
            mode: OpenMode.readOnly,
          );
          try {
            final raw = db.select('SELECT * FROM stored_runs');
            expect(raw.length, 2);
            for (final data in raw) {
              expect(data['profile_id'] == profile.id.value, isTrue);
              expect(runs.any((r) => r.runId.value == data['run_id']), isTrue);
              check(jsonEncode(data), 'run');
              for (final key in [
                'configuration_json',
                'result_json',
                'cleanup_json',
              ]) {
                final decoded = jsonDecode(data[key] as String).toString();
                check(decoded, key);
                expect(decoded.contains(profile.id.value), isFalse);
              }
            }
          } finally {
            db.close();
          }
          return runs;
        } finally {
          await runtime.shutdown();
          events.close();
          dir.deleteSync(recursive: true);
        }
      }))!;
      for (final run in runs) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: HistoryDetail(run: run)),
            ),
          ),
        );
        final text = tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data ?? w.textSpan!.toPlainText())
            .join('\n');
        check(text, 'HistoryDetail');
        expect(
          text.contains('Saved profile ID: ${run.profileId!.value}'),
          isTrue,
        );
        expect(text.contains('Run ID: ${run.runId.value}'), isTrue);
        expect(
          text.contains(
            run == runs.first
                ? 'Failure session kind: transport'
                : 'Round trip succeeded: true',
          ),
          isTrue,
        );
      }
    },
  );
}
