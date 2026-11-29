import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/storage.dart'
    show openStorage, StorageHooks;
import 'package:meshcore_link/meshcore_link.dart' show TcpTarget;
import 'package:meshctl/meshctl.dart';
import 'package:test/test.dart';

import '../../../packages/meshchan_core/test/history/support.dart' as f;
import 'datagram_cli_test.dart'
    show args, tcpArgs, tcpDatagramHost, tcpDatagramPort;
import 'datagram_storage_signals_test.dart' show StorageGates;
import 'session_cli_test.dart' show ControlledSink;
import 'support/audited_storage.dart';

const _watchdog = Duration(seconds: 10);

void main() {
  late f.Fixture fixture;
  setUp(() {
    fixture = f.Fixture();
  });
  tearDown(() => fixture.close());

  void stop(
    String reason,
    StreamController<CliStopRequest> source,
    ControlledSink error,
  ) {
    if (reason == 'output_failure') {
      error.completion.completeError(StateError('SECRET_OUTPUT'));
    } else {
      source.add(
        reason == 'sigint' ? CliStopRequest.sigint : CliStopRequest.sigterm,
      );
    }
  }

  int codeFor(String reason) => switch (reason) {
    'sigint' => 130,
    'sigterm' => 143,
    _ => 74,
  };

  for (final record in [false, true]) {
    for (final phase in ['open', 'resolution']) {
      for (final reason in ['sigint', 'sigterm', 'output_failure']) {
        test(
          '${record ? 'recorded' : 'unrecorded'} $reason precedes later $phase failure',
          () async {
            final entered = Completer<void>(), release = Completer<void>();
            StorageGates? storage;
            Future<CoreStorage> open(Directory directory) async {
              if (phase == 'open') {
                return openStorage(
                  directory,
                  hooks: StorageHooks(
                    afterCreate: () async {
                      entered.complete();
                      await release.future;
                      throw const CoreException(
                        CoreErrorCode.storageOpenFailed,
                      );
                    },
                  ),
                );
              }
              return storage!;
            }

            if (phase == 'resolution') {
              storage = StorageGates(await fixture.open(), 'resolve');
            }
            final out = StringBuffer(), error = ControlledSink();
            var factories = 0, cancellations = 0;
            final source = StreamController<CliStopRequest>.broadcast(
              sync: true,
              onCancel: () {
                cancellations++;
              },
            );
            final arguments = [
              for (final argument in args('send'))
                if (phase != 'resolution' ||
                    !argument.startsWith('--data-type='))
                  argument,
            ];
            final pending = runCli(
              [
                '--data-dir',
                fixture.directory.path,
                ...arguments,
                if (record) '--record',
              ],
              output: out,
              error: error,
              openStorage: open,
              createTransport: (_) {
                factories++;
                throw StateError('Device must not start.');
              },
              stopRequests: source.stream,
            );
            await (phase == 'open' ? entered.future : storage!.entered.future);
            stop(reason, source, error);
            await f.turns();
            if (phase == 'open') {
              release.complete();
            } else {
              storage!.release.complete();
            }
            expect(await pending, codeFor(reason));
            final data = jsonDecode(out.toString());
            expect(data['reason'], reason);
            expect(data['failure'], null);
            final failure = (data['additionalFailures'] as List).single;
            expect(failure['source'], phase);
            expect(
              failure['code'],
              phase == 'open' ? 'storage_open_failed' : 'invalid_input',
            );
            expect(data['result'], null);
            expect(factories, 0);
            expect(cancellations, 1);
            if (storage != null) {
              expect(storage.closes, 1);
              expect(storage.state, StorageState.closed);
            }
            final reopened = await fixture.open();
            expect(await fixture.count(reopened), 0);
            expect('$out${error.buffer}', isNot(contains('SECRET_')));
            expect(const LineSplitter().convert(out.toString()), hasLength(1));
            await source.close();
          },
        );
      }
    }
    test(
      '${record ? 'recorded' : 'unrecorded'} observed resolution failure precedes later signal',
      () async {
        final storage = StorageGates(await fixture.open(), 'close');
        final source = StreamController<CliStopRequest>.broadcast(sync: true);
        final out = StringBuffer();
        final pending = runCli(
          [
            '--data-dir',
            fixture.directory.path,
            ...args('send').where((a) => !a.startsWith('--data-type=')),
            if (record) '--record',
          ],
          output: out,
          error: StringBuffer(),
          openStorage: (_) async => storage,
          createTransport: (_) => throw StateError('Unexpected device.'),
          stopRequests: source.stream,
        );
        await storage.entered.future;
        source.add(CliStopRequest.sigterm);
        storage.release.complete();
        expect(await pending, 64);
        final data = jsonDecode(out.toString());
        expect(data['reason'], 'business_failure');
        expect(data['failure']['code'], 'invalid_input');
        expect(data['additionalFailures'], isEmpty);
        expect(storage.closes, 1);
        await source.close();
      },
    );
  }

  for (final reason in ['sigint', 'sigterm', 'output_failure']) {
    test('TCP $reason precedes later real registration rollback', () async {
      final control = f.HistoryControl();
      final storage = AuditedStorage(await fixture.open(control: control));
      final entered = Completer<void>(), release = Completer<void>();
      storage.onRecord = (_) {
        control.beforeCommit = () async {
          entered.complete();
          await release.future;
          throw StateError('SECRET_REGISTRATION');
        };
      };
      final out = StringBuffer(), error = ControlledSink();
      final source = StreamController<CliStopRequest>.broadcast(sync: true);
      final pending = runCli(
        ['--data-dir', fixture.directory.path, ...tcpArgs('send'), '--record'],
        output: out,
        error: error,
        openStorage: (_) async => storage,
        createTransport: (_) => throw StateError('Device must not start.'),
        stopRequests: source.stream,
      );
      try {
        await entered.future.timeout(_watchdog);
        stop(reason, source, error);
        await f.turns();
        release.complete();
        expect(await pending.timeout(_watchdog), codeFor(reason));
        final data = jsonDecode(out.toString());
        expect(data['reason'], reason);
        expect(data['recording']['registration']['state'], 'failed');
        expect(
          data['recording']['registration']['error']['code'],
          'storage_write_failed',
        );
        expect(data['recording']['logical']['state'], 'notAttempted');
        expect(data['recording']['cleanup']['state'], 'notAttempted');
        expect(data['result'], null);
        expect(
          (data['additionalFailures'] as List).single['source'],
          'recording_registration',
        );
        expect(storage.transportFactories, 0);
        expect(storage.planFactories, 0);
        expect(storage.closes, 1);
        final reopened = await fixture.open().timeout(_watchdog);
        expect(await fixture.count(reopened), 0);
        expect('$out${error.buffer}', isNot(contains('SECRET_')));
      } finally {
        if (!release.isCompleted) release.complete();
        try {
          await pending.timeout(_watchdog);
        } finally {
          await source.close().timeout(_watchdog);
        }
      }
    });
  }
  test(
    'observed registration failure precedes later signal during close',
    () async {
      final control = f.HistoryControl();
      final gates = StorageGates(await fixture.open(control: control), 'close');
      final storage = AuditedStorage(gates);
      storage.onRecord = (_) {
        control.beforeCommit = () async =>
            throw StateError('SECRET_REGISTRATION');
      };
      final source = StreamController<CliStopRequest>.broadcast(sync: true);
      final out = StringBuffer();
      final pending = runCli(
        ['--data-dir', fixture.directory.path, ...args('send'), '--record'],
        output: out,
        error: StringBuffer(),
        openStorage: (_) async => storage,
        createTransport: (_) => throw StateError('Unexpected device.'),
        stopRequests: source.stream,
      );
      await gates.entered.future;
      source.add(CliStopRequest.sigterm);
      gates.release.complete();
      expect(await pending, 74);
      final data = jsonDecode(out.toString());
      expect(data['reason'], 'recording_save_failure');
      expect(data['failure']['code'], 'storage_write_failed');
      expect(storage.transportFactories, 0);
      expect(storage.closes, 1);
      await source.close();
    },
  );
  test('TCP task failure stays primary through late signal, output and maintenance failures', () async {
    final barrier = CloseBarrier();
    final inner = await fixture.open(
      control: barrier,
      runId: () => f.fixtureId(1),
      clock: () => f.instant,
    );
    await inner.settings.save(AppSettings(diagnosticHistoryLimit: 1));
    await inner.history.waitForMaintenance();
    await fixture.seed(inner, [
      f.sample(2, time: f.instant.add(const Duration(days: 1))),
    ]);
    barrier.failDelete = barrier.deletes + 1;
    final storage = AuditedStorage(inner);
    final transport = f.FakeCompanionTransport();
    transport.sending = (_, _) async {
      scheduleMicrotask(
        () => transport.receiveError(StateError('SECRET_NATIVE')),
      );
    };
    final out = StringBuffer(), error = ControlledSink();
    final source = StreamController<CliStopRequest>.broadcast(sync: true);
    final pending = runCli(
      ['--data-dir', fixture.directory.path, ...tcpArgs('send'), '--record'],
      output: out,
      error: error,
      openStorage: (_) async => storage,
      createTransport: (target) {
        expect(target, TcpTarget(host: tcpDatagramHost, port: tcpDatagramPort));
        return transport;
      },
      stopRequests: source.stream,
    );
    try {
      await barrier.entered.future.timeout(_watchdog);
      expect(out.toString(), isEmpty);
      expect(transport.closeCount, 1);
      expect(await storage.operation!.logical.timeout(_watchdog), isNotNull);
      stop('sigterm', source, error);
      stop('output_failure', source, error);
      await f.turns();
      barrier.release.complete();
      expect(await pending.timeout(_watchdog), 69);
      final data = jsonDecode(out.toString());
      expect(data['reason'], 'task_failure');
      expect(data['failure']['session']['kind'], 'transport');
      expect(data['recording']['fullySuccessful'], false);
      for (final phase in ['registration', 'logical', 'cleanup']) {
        expect(data['recording'][phase]['state'], 'committed');
      }
      expect(data['storageClose']['state'], 'closed');
      expect(
        (data['additionalFailures'] as List).single['source'],
        'maintenance',
      );
      expect('$out${error.buffer}', isNot(contains('SECRET_')));
    } finally {
      if (!barrier.release.isCompleted) barrier.release.complete();
      try {
        await pending.timeout(_watchdog);
      } finally {
        await source.close().timeout(_watchdog);
      }
    }
  });
}
