import 'dart:async';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshctl/meshctl.dart';
import 'package:meshctl/src/datagram_options.dart';
import 'package:test/test.dart';

import 'datagram_cli_test.dart' show args, replace;
import 'meshctl_test.dart' show FakeSerialPorts;

const operations = ['send', 'listen', 'ping', 'respond'];
const pairError = 'Error: --tcp-host and --tcp-port must be supplied together.';

void main() {
  final invalidSelections = <List<String>>[
    [],
    ['--tcp-host=socket-input.example'],
    ['--tcp-port=5050'],
    ['--tcp-host='],
    ['--tcp-port='],
    ['--tcp-host=', '--tcp-host=socket-input.example', '--tcp-port=5050'],
    ['--tcp-host=socket-input.example', '--tcp-port=65536', '--tcp-port=5050'],
    [
      '--tcp-host=socket-input.example',
      '--tcp-host=localhost',
      '--tcp-port=5050',
    ],
    ['--tcp-host=socket-input.example', '--tcp-port=5050', '--tcp-port=5051'],
    ['--port=USB', '--tcp-host='],
    ['--port=', '--tcp-port=5050'],
    ['--port=', '--tcp-host=socket-input.example', '--tcp-port=5050'],
    ['--port='],
    ['--port= \t '],
    ['--port=PRIVATE\u0000'],
    for (final host in [
      '',
      'https://user:PRIVATE@socket-input.example:5050',
      'user:PRIVATE@socket-input.example',
      '[2001:db8::25]',
      'fe80::1%en0',
      '例子.example',
      'socket-input.example,',
      ' socket-input.example',
      'socket-input.example\r',
      'socket-input.example\n',
      '256.0.0.1',
      'socket-input.example\u0000',
    ])
      ['--tcp-host=$host', '--tcp-port=5050'],
    for (final port in [
      '',
      '0',
      '65536',
      '+5050',
      '-1',
      '0x13BA',
      '5050.0',
      '5050,',
      ' 5050',
      '5050 ',
      '5050\n',
      '5050\r',
      '５０５０',
      '9' * 100,
    ])
      ['--tcp-host=socket-input.example', '--tcp-port=$port'],
  ];

  for (final command in [
    ['info'],
    ['watch'],
    for (final operation in operations) ['datagram', operation],
  ]) {
    test(
      '${command.join(' ')} rejects malformed targets before admission',
      () async {
        for (final selection in invalidSelections) {
          final base = command.first == 'datagram'
              ? replace(args(command.last), 'port', null)
              : command;
          final errors = await _withoutEffects([...base, ...selection], 64);
          expect(errors, startsWith('Error: '));
          expect(errors, endsWith('Run "meshctl --help" for usage.\n'));
          if (selection.length == 1 && selection.single.startsWith('--tcp-')) {
            expect(errors.split('\n').first, pairError);
          }
          for (final secret in [
            'PRIVATE',
            'socket-input.example',
            '例子.example',
          ]) {
            expect(errors, isNot(contains(secret)), reason: '$selection');
          }
        }
        for (final shortcut in ['--help', '--version']) {
          final arguments = [
            if (shortcut == '--version') shortcut,
            ...command,
            '--port=',
            '--tcp-host=INVALID',
            '--tcp-host=localhost',
            if (shortcut == '--help') shortcut,
          ];
          expect(await _withoutEffects(arguments, 0), isEmpty);
          for (final invalid in ['--unknown', 'extra']) {
            expect(
              await _withoutEffects([...arguments, invalid], 64),
              contains('Invalid command syntax'),
            );
          }
        }
      },
    );
  }

  test('native serial diagnostics reject TCP syntax', () async {
    for (final command in ['ports', 'port-check']) {
      for (final option in [
        '--tcp-host=companion.example',
        '--tcp-port=5050',
      ]) {
        expect(
          await _withoutEffects([command, option], 64),
          contains('Invalid command syntax'),
        );
      }
    }
  });

  for (final operation in operations) {
    test(
      '$operation target is identical through both constructors by value',
      () {
        final parser = datagramParser();
        final base = replace(args(operation), 'port', null).skip(1);
        for (final (selection, target) in <(List<String>, ConnectionTarget)>[
          (['--port= exact path '], UsbSerialTarget(portPath: ' exact path ')),
          (
            ['--port=tcp://[::1]:5050'],
            UsbSerialTarget(portPath: 'tcp://[::1]:5050'),
          ),
          for (final host in [
            'EXAMPLE.',
            'Host.Example.',
            'xn--bcher-kva.example',
            '127.0.0.1',
            '2001:db8::25',
          ])
            (
              ['--tcp-host=$host', '--tcp-port=${'0' * 100}5050'],
              TcpTarget(host: host, port: 5050),
            ),
          (
            ['--tcp-host=localhost', '--tcp-port=1'],
            TcpTarget(host: 'localhost', port: 1),
          ),
          (
            ['--tcp-host=localhost', '--tcp-port=65535'],
            TcpTarget(host: 'localhost', port: 65535),
          ),
        ]) {
          final parsed = parser.parse([...base, ...selection]).command!;
          expect(DatagramOptions(parsed).target, target);
          expect(DatagramInput(parsed).target, target);
        }
        for (final selection in invalidSelections) {
          final parsed = parser.parse([
            ...base,
            for (final option in selection) ...[
              option.substring(0, option.indexOf('=')),
              option.substring(option.indexOf('=') + 1),
            ],
          ]).command!;
          expect(() => DatagramOptions(parsed), throwsFormatException);
          expect(() => DatagramInput(parsed), throwsFormatException);
        }
      },
    );
  }
}

Future<String> _withoutEffects(List<String> arguments, int code) async {
  final ports = FakeSerialPorts();
  final effects = <String>[];
  Never unexpected(String effect) {
    effects.add(effect);
    throw StateError('Unexpected $effect');
  }

  final stops = StreamController<CliStopRequest>.broadcast(
    onListen: () => effects.add('signal registration'),
  );
  final output = StringBuffer();
  final error = StringBuffer();
  try {
    expect(
      await runCli(
        arguments,
        output: output,
        error: error,
        serialPorts: ports,
        selectDataDirectory: (_) => unexpected('data directory selection'),
        openStorage: (_) => unexpected('storage opening'),
        createTransport: (_) => unexpected('transport construction'),
        stopRequests: stops.stream,
      ),
      code,
      reason: '$arguments: $error',
    );
    expect(effects, isEmpty);
    expect(ports.listCalls, 0);
    expect(ports.checkedPaths, isEmpty);
    if (code == 64) expect(output.toString(), isEmpty);
    return error.toString();
  } finally {
    await stops.close();
  }
}
