import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshctl/meshctl.dart';
import 'package:test/test.dart';

import '../../../packages/meshchan_core/test/history/support.dart' as f;
import '../../../packages/meshchan_core/test/support/interop_privacy.dart';
import 'support/audited_storage.dart';

const _usb = '/synthetic/usb-8271';
const _host = 'saved-a.invalid';
const _hint = '/synthetic/preset-4817';
const _recognition = 'remember-blue-3461';
const _fault = 'transport-private-1864';
const _payload = '003c3eff';
final _containsPayload = privateByteMatcher([
  [0, 60, 62, 255],
]);
final _b = TcpTarget(host: 'explicit-b.invalid', port: 61392);

void main() {
  late f.Fixture fixture;
  late ConnectionProfile preset;
  late List<SavedConnection> saved;
  late f.FakeCompanionTransport transport;
  late List<AuditedStorage> handles;
  late List<ConnectionTarget> targets;
  late int opens, registrations, serialCalls;

  setUp(() async {
    fixture = f.Fixture();
    addTearDown(fixture.close);
    final db = await fixture.open();
    preset = await db.profiles.save(
      ProfileContent(
        name: 'local-preset-5134',
        portHint: _hint,
        parameters: f.input(DiagnosticOperation.ping).parameters,
      ),
    );
    saved = [
      for (final content in [
        UsbConnectionContent(name: 'local-usb-6723', portPath: _usb),
        BleConnectionContent(name: 'local-ble-8147', hint: _recognition),
        TcpConnectionContent(name: 'local-tcp-3276', host: _host, port: 62971),
      ])
        await db.connections.save(content),
    ];
    await db.connections.confirm(saved.last);
    await db.close();
    transport = f.FakeCompanionTransport();
    handles = [];
    targets = [];
    opens = registrations = serialCalls = 0;
  });

  void safe(String location, String text) {
    // Normalize JSON escaping, including the JSON inside SQLite text columns.
    final normalized = StringBuffer(text);
    void visit(Object? value) {
      if (value is String) {
        normalized.writeln(value);
        if (value.startsWith('{') || value.startsWith('[')) {
          visit(jsonDecode(value));
        }
      } else if (value is Map) {
        value.keys.forEach(visit);
        value.values.forEach(visit);
      } else if (value is List) {
        value.forEach(visit);
      }
    }

    for (final line in const LineSplitter().convert(text)) {
      final start = line.indexOf('{');
      if (start >= 0) visit(jsonDecode(line.substring(start)));
    }
    final diagnostic = normalized.toString();
    if (_containsPayload(diagnostic)) fail('$location: content bytes');
    // A timing in microseconds may coincide with either port number.
    final rendered = diagnostic.toLowerCase().replaceAll(
      RegExp(r'"(?:firstmatchingpongelapsedus|applicationrttus)":\s*[0-9]+'),
      '',
    );
    for (final marker in <Pattern>[
      for (final item in saved) ...[item.id.value, item.content.name],
      _host,
      _b.host,
      _usb,
      _hint,
      _recognition,
      _fault,
      _payload,
      'private node',
      'connectionid',
      'connection_id',
      'porthint',
      preset.name,
      preset.id.value,
      'profileid',
      'profile_id',
      RegExp(
        r'"(?:host|port|port_path|connection|transport|target|hint|pointer)"\s*:',
      ),
      RegExp(r'\b(?:62971|61392)\b'),
    ]) {
      if (rendered.contains(marker)) fail('$location: private field');
    }
  }

  Never serial() {
    serialCalls++;
    throw StateError('Unexpected serial access.');
  }

  Future<({int code, String out, String err})> invoke(List<String> args) async {
    final out = StringBuffer(), err = StringBuffer();
    var readHistory = false, readConnections = false, readProfiles = false;
    final control = f.HistoryControl();
    final code = await runCli(
      ['--data-dir', fixture.directory.path, ...args, '--json'],
      output: out,
      error: err,
      serialPorts: SerialPorts(
        listPaths: serial,
        createHandle: (_) => serial(),
      ),
      openStorage: (directory) async {
        opens++;
        expect(directory.path, fixture.directory.path);
        final storage = await fixture.open(control: control);
        // Observe business reads only, after SQLite preflight and startup.
        control.selected = (statement, _, _) async {
          final sql = statement.toLowerCase();
          readHistory |= sql.contains('stored_runs');
          readConnections |=
              sql.contains('stored_connections') ||
              sql.contains('stored_selection');
          readProfiles |= sql.contains('stored_profiles');
        };
        final audit = AuditedStorage(storage)
          ..onRecord = (_) => registrations++;
        handles.add(audit);
        return audit;
      },
      createTransport: (target) {
        targets.add(target);
        return transport;
      },
    );
    safe('${args.first} stdout', '$out');
    safe('${args.first} stderr', '$err');
    expect(serialCalls, 0);
    expect(readConnections, isFalse);
    if (args.first == 'history') {
      expect(readHistory, isTrue);
      expect(readProfiles, isFalse);
    }
    return (code: code, out: '$out', err: '$err');
  }

  Future<({int code, String out, String err})> ping(List<String> endpoint) =>
      invoke([
        'datagram',
        'ping',
        '--profile=${preset.id.value}',
        '--content-hex=$_payload',
        '--record',
        ...endpoint,
      ]);

  final host = '--tcp-host=${_b.host}', port = '--tcp-port=${_b.port}';
  test('DATA-01 rejects encoded and framed bytes in transport failures', () {
    for (final detail in [
      [170, 0, 60, 62, 255, 85],
      'ADw+/w==',
      'ADw-_w',
      'qgA8Pv9V',
      'received [170, 0, 60, 62, 255, 85]',
    ]) {
      final output = jsonEncode({
        'failure': {'detail': detail},
      });
      expect(() => safe('failure', output), throwsA(isA<TestFailure>()));
    }
    safe('failure', '{"failure":{"detail":[170,0,60,62,254,85]}}');
  });

  test(
    'MIG-05 invalid target stops before storage, recording and transport',
    () async {
      for (final (endpoint, reason) in [
        (<String>[], 'Select a connection'),
        (['--port=$_usb', host, port], 'cannot be combined'),
        ([host], 'supplied together'),
        ([port], 'supplied together'),
        ([host, '--tcp-host=$_host', port], 'exactly once'),
        ([host, port, '--tcp-port=62971'], 'exactly once'),
        (['--tcp-host=$_host/', port], 'ASCII DNS'),
      ]) {
        final result = await ping(endpoint);
        expect(result.code, 64);
        expect(result.out.isEmpty, isTrue);
        expect(result.err.contains(reason), isTrue);
        expect(
          (opens, registrations, targets.length, transport.calls.length),
          (0, 0, 0, 0),
        );
      }
      final reopened = await fixture.open();
      expect(
        (await reopened.connections.lastUsed()).id == saved.last.id,
        isTrue,
      );
      expect((await reopened.history.query()).items, isEmpty);
    },
  );

  for (final (label, endpoint, expected, failOpen) in [
    ('MIG-05 explicit B', [host, port], _b, false),
    ('TCP open failure', [host, port], _b, true),
    (
      'USB open failure',
      ['--port=$_usb'],
      UsbSerialTarget(portPath: _usb),
      true,
    ),
  ]) {
    test(
      'DATA-01 $label sends only the explicit target to the factory',
      () async {
        if (failOpen) {
          transport.opening = () async => throw StateError(_fault);
        } else {
          transport.sending = (frame, _) async {
            scheduleMicrotask(() {
              switch (frame.first) {
                case 0x16:
                  transport.receive(f.deviceInfo());
                case 1:
                  transport.receive(f.selfInfo());
                case 0x0a:
                  transport.receive([0x0a]);
                case 0x3e:
                  final message = decodeDiagnosticPayload(
                    Uint8List.sublistView(frame, 5),
                  ).message!;
                  expect(message.content.join(',') == '0,60,62,255', isTrue);
                  transport.receive(
                    f.channelFrame(
                      encodeDiagnosticPayload(
                        MeshchanDiagnosticMessage(
                          kind: DiagnosticKind.pong,
                          runNonce: message.runNonce,
                          requestId: message.requestId,
                          senderTestId: message.targetTestId,
                          targetTestId: message.senderTestId,
                          content: message.content,
                        ),
                      ),
                      type: diagnosticDataType,
                    ),
                  );
                  transport.receive([0]);
              }
            });
          };
        }
        final result = await ping(endpoint);
        expect(result.code, failOpen ? 69 : 0);
        expect(
          (opens, registrations, handles.single.transportFactories),
          (1, 1, 1),
        );
        expect((transport.openCount, transport.closeCount), (1, 1));
        expect(targets, [expected]);
        expect(handles.single.state, StorageState.closed);
        final data = jsonDecode(result.out);
        if (failOpen) {
          expect(data['failure']['kind'], 'transport');
          expect(data['failure']['stage'], 'opening');
          expect(
            result.err.contains('Recorded datagram logical failure'),
            isTrue,
          );
          expect(transport.sent, isEmpty);
        } else {
          expect(data['result']['roundTripSucceeded'], true);
          expect(data['recording']['fullySuccessful'], true);
        }
        final db = await fixture.open();
        final run = (await db.history.query()).items.single;
        expect(run.profileId == preset.id, isTrue);
        expect(run.runId.value, data['recording']['runId']);
        expect(run.recordState, DiagnosticRecordState.settled);
        final row = await db.useDatabase(
          (sql) async =>
              (await sql.customSelect('SELECT * FROM stored_runs').getSingle())
                  .data,
        );
        expect(row['profile_id'] == preset.id.value, isTrue);
        safe('stored_runs', jsonEncode({...row}..remove('profile_id')));
        await db.useDatabase((sql) async {
          final rows = await sql
              .customSelect('SELECT * FROM stored_connections')
              .get();
          final expectedRows = [
            for (final item in saved)
              {
                'id': item.id.value,
                'name': item.content.name,
                'transport': switch (item.content) {
                  UsbConnectionContent() => 'usb',
                  TcpConnectionContent() => 'tcp',
                  BleConnectionContent() => 'ble',
                },
                'port_path': item.content is UsbConnectionContent ? _usb : null,
                'host': item.content is TcpConnectionContent ? _host : null,
                'port': item.content is TcpConnectionContent ? 62971 : null,
                'hint': item.content is BleConnectionContent
                    ? _recognition
                    : null,
              },
          ];
          // Do not let a failed comparison dump private rows into the test log.
          expect(
            unorderedEquals(expectedRows).matches(rows.map((r) => r.data), {}),
            isTrue,
            reason: 'Unexpected saved connection columns',
          );
          final profile =
              (await sql
                      .customSelect('SELECT * FROM stored_profiles')
                      .getSingle())
                  .data;
          expect(
            profile['port_hint'] == _hint &&
                profile['name'] == preset.name &&
                profile['id'] == preset.id.value,
            isTrue,
          );
          safe(
            'stored_profiles parameters',
            profile['parameters_json'] as String,
          );
        });
        expect((await db.connections.lastUsed()).id == saved.last.id, isTrue);
        await db.close();

        for (final action in ['list', 'show', 'export']) {
          final history = await invoke([
            'history',
            action,
            if (action == 'show') '--id=${run.runId.value}',
          ]);
          expect(history.code, 0);
          expect(history.out.contains(run.runId.value), isTrue);
          if (failOpen) {
            expect(history.out.contains('"kind":"transport"'), isTrue);
            expect(history.out.contains('"stage":"opening"'), isTrue);
          }
          final reopened = await fixture.open();
          expect(
            (await reopened.connections.lastUsed()).id == saved.last.id,
            isTrue,
          );
          await reopened.close();
        }
        expect((opens, registrations, targets.length), (4, 1, 1));
        expect(handles.every((h) => h.state == StorageState.closed), isTrue);
      },
    );
  }
}
