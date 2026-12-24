import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart'
    show TcpTransport;

import '../tool/device_fixture.dart';
import '../tool/diagnostic_fixture.dart';
import 'support/connection_ui.dart';

const _host = 'Lab.Invalid.';
final _target = TcpTarget(host: _host, port: 65535);

class _Observed implements CompanionTransport {
  _Observed(this.inner, this.events);
  final CompanionTransport inner;
  final SendPort events;

  @override
  Stream<Uint8List> get frames => inner.frames;
  @override
  Future<void> sendFrame(Uint8List content) {
    events.send('dispatch');
    return inner.sendFrame(content);
  }

  @override
  Future<void> open() {
    events.send('open');
    return inner.open();
  }

  @override
  Future<void> close() async {
    await inner.close();
    events.send('closed');
  }
}

// Observe both start envelopes before admission. The controlled lookup and
// connector never contact an external service.
void Function(WorkerBootstrap) _entry(SendPort events) => (bootstrap) {
  final port = ReceivePort();
  final peers = ScriptedPeerOwner();
  CompanionTransport observe(
    ConnectionTarget target,
    CompanionTransport inner,
  ) {
    events.send(target);
    if (inner is DeviceFixtureTransport) peers.track(target, inner);
    return _Observed(inner, events);
  }

  final worker = WorkerDispatcher(
    bootstrap,
    wiredEvidence: peers.evidence,
    send: (event) {
      if (event is SnapshotEvent &&
          event.snapshot.gate == DeviceGateState.free) {
        peers.observe();
      }
      bootstrap.events.send(event);
    },
    finish: port.close,
    createCheckTransport: (target) => observe(
      target,
      target == _target
          ? TcpTransport(
              target as TcpTarget,
              resolver: (host) async {
                events.send('lookup');
                return InternetAddress.loopbackIPv4;
              },
              connector: (host, port) async {
                events.send((host, port));
                throw const SocketException('private connector detail');
              },
            )
          : DeviceFixtureTransport(),
    ),
    createDiagnosticTransport: (target) =>
        observe(target, DiagnosticFixtureTransport()),
  );
  port.listen((message) {
    if (message == 'sample') {
      events.send('sample');
      return;
    }
    if (message is RequestEnvelope) {
      switch (message.request) {
        case DeviceStartRequest start:
          events.send(start);
        case WriteConnection():
          events.send('save');
        case ConfirmConnection():
          events.send('confirm');
        default:
          break;
      }
    }
    worker.receive(message);
  });
  events.send(port.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};

Directory _directory(WidgetTester tester) {
  tester.view.physicalSize = const Size(1100, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('meshchan-tcp-ui-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

class _Launch {
  _Launch(this.tester, this.dir);
  final WidgetTester tester;
  final Directory dir;
  late final ConnectionUi ui;
  late final SendPort control;
  final events = <Object>[];
  late final device = ui.quit.device;
  late final diagnostics = ui.quit.diagnostics;

  Future<void> start() async {
    await tester.runAsync(() async {
      final port = ReceivePort();
      port.listen((dynamic e) => events.add(e as Object));
      final runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: _entry(port.sendPort),
      );
      addTearDown(() async {
        await runtime.shutdown();
        port.close();
      });
      await runtime.start();
      ui = ConnectionUi(tester, runtime);
    });
    await ui.until(() => events.isNotEmpty);
    control = events.removeAt(0) as SendPort;
    await sample();
    await ui.mount();
    await sample();
  }

  // The marker follows every previous event from this worker, including
  // requests with no UI state change.
  Future<void> sample([List<Object> expected = const []]) async {
    control.send('sample');
    await ui.until(() => events.contains('sample'));
    expect(events, [...expected, 'sample']);
    events.clear();
  }

  void blocked() {
    expect(device.selectedTarget, isNull);
    expect(device.selectedSource, isNull);
    expect(device.canCheck, isFalse);
    expect(diagnostics.canStart, isFalse);
  }

  Future<void> pointer(LocalId? id) async {
    expect((await tester.runAsync(ui.session.lastUsed))!.id, id);
  }

  Future<LocalId> save() async {
    await ui.tap('new');
    await ui.type('TCP');
    await ui.enter('name', 'Desk');
    await ui.enter('host', _host);
    await ui.enter('port', '65535');
    await ui.tap('save');
    await ui.until(
      () =>
          ui.session.page?.items.isNotEmpty == true &&
          ui.runtime.pendingCount == 0,
    );
    final id = ui.session.page!.items.single.id;
    blocked();
    await pointer(null);
    await sample(['save']);
    await ui.tap('open', id);
    await ui.until(() => ui.session.candidate?.id == id);
    blocked();
    await sample();
    return id;
  }

  Future<SavedSource> apply(LocalId id) async {
    await ui.click(find.byKey(const ValueKey('confirm-tcp')));
    await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
    expect(device.selectedTarget, _target);
    expect(device.selectedSource?.id, id);
    await ui.until(() => device.canCheck && diagnostics.canStart);
    await pointer(id);
    await sample(['confirm']);
    return ui.session.source!;
  }

  Future<void> close(LocalId? pointer, {int runs = 0}) async {
    await ui.close();
    await tester.runAsync(() async {
      final storage = await CoreStorage.open(dataDirectory: dir);
      try {
        expect((await storage.connections.lastUsed()).id, pointer);
        expect((await storage.history.query()).items, hasLength(runs));
      } finally {
        await storage.close();
      }
    });
  }

  Future<void> check(TcpTarget target, SavedSource? source) async {
    await ui.until(() => device.canCheck);
    await ui.click(
      find.text(device.canCheckAgain ? 'Check again' : 'Check device'),
    );
    await ui.until(
      () =>
          device.checkAttempt?.released == true &&
          device.canCheck &&
          events.isNotEmpty,
    );
    final start = events.removeAt(0) as StartDeviceCheck;
    expect(
      (start.id, start.target, start.source),
      (device.handle!.id, target, source),
    );
    expect(device.checkAttempt!.target, target);
    expect(ui.runtime.snapshot.gate, DeviceGateState.free);
    await sample([
      target,
      'open',
      if (target == _target) ...[
        'lookup',
        ('127.0.0.1', 65535),
      ] else ...[
        'dispatch',
        'dispatch',
      ],
      'closed',
    ]);
  }
}

void main() {
  testWidgets(
    'TCP fields keep invalid text and agree on exact endpoint syntax offline',
    (tester) async {
      final f = _Launch(tester, _directory(tester));
      await f.start();
      final ui = f.ui;
      final d = f.device;
      await ui.click(find.text('Connection: USB'));
      await tester.pumpAndSettle();
      await ui.click(find.text('TCP').last);
      await tester.pumpAndSettle();
      for (final saved in [false, true]) {
        if (saved) {
          await ui.tap('new');
          await ui.type('TCP');
          await ui.enter('name', 'Desk');
          expect(
            (d.connectionEditor.host.text, d.connectionEditor.port.text),
            ('', ''),
          );
        }
        Finder field(String name) => saved
            ? ui.control(name)
            : find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.controller == (name == 'host' ? d.host : d.port),
              );
        Future<void> enter(String name, String value, [String? error]) async {
          final finder = field(name);
          await tester.ensureVisible(finder);
          await tester.enterText(finder, value);
          await tester.pump();
          final input = tester.widget<TextField>(finder);
          expect(input.controller!.text, value);
          expect(
            input.decoration!.errorText,
            error == null ? isNull : contains(error),
          );
          if (error == null) return;
          if (saved) {
            expect(
              tester.widget<FilledButton>(ui.control('save')).onPressed,
              isNull,
            );
            await ui.tap('save');
          }
          f.blocked();
          await d.check();
          await f.diagnostics.startDiagnostic();
        }

        for (final (host, port) in [
          (_host, 65535),
          ('192.0.2.1', 1),
          ('2001:DB8::1', 65535),
        ]) {
          await enter('host', host);
          await enter('port', '$port');
          if (saved) {
            expect(d.connectionEditor.canSave, isTrue);
          } else {
            expect(d.selectedTarget, TcpTarget(host: host, port: port));
            expect(d.selectedSource, isNull);
          }
        }
        for (final host in [
          ' ',
          '[::1]',
          'fe80::1%en0',
          '1.2.3.400',
          'Lab.Invalid.\n',
        ]) {
          await enter('host', host, 'ASCII');
        }
        await enter('host', _host);
        for (final port in [' ', '+4', '-4', '0', '65536', '80\n', '９']) {
          await enter('port', port, '65535');
        }
        expect(ui.session.page!.items, isEmpty);
        await f.pointer(null);
        await f.sample();
      }
      await ui.enter('host', 'other.invalid');
      await ui.enter('port', '123');
      await ui.tap('cancel');
      await tester.pumpAndSettle();
      await ui.click(find.text('Discard'));
      await tester.pumpAndSettle();
      expect((d.host.text, d.port.text), (_host, '９'));
      await f.close(null);
    },
  );

  testWidgets('restored TCP confirmation ends with no access or new History', (
    tester,
  ) async {
    final dir = _directory(tester);
    final first = _Launch(tester, dir);
    await first.start();
    final id = await first.save();
    await first.apply(id);
    await first.close(id);
    final restored = _Launch(tester, dir);
    await restored.start();
    expect(restored.ui.session.phase, ConnectionPhase.pending);
    await restored.apply(id);
    await restored.sample();
    expect(restored.ui.runtime.snapshot.operation, isNull);
    expect(restored.ui.runtime.snapshot.deviceCheck, isNull);
    await restored.close(id);
  });

  testWidgets(
    'TCP restore and apply stay offline and both buttons forward the restored source',
    (tester) async {
      final dir = _directory(tester);
      final first = _Launch(tester, dir);
      await first.start();
      final id = await first.save();
      await first.apply(id);
      await first.close(id);

      final f = _Launch(tester, dir);
      await f.start();
      final ui = f.ui;
      expect(ui.session.phase, ConnectionPhase.pending);
      expect(ui.session.candidate!.id, id);
      expect(find.textContaining('Host: $_host\nPort: 65535'), findsWidgets);
      await f.pointer(id);
      f.blocked();
      await ui.click(find.text('Diagnostics').first);
      await ui.until(() => find.text('Start and record').evaluate().isNotEmpty);
      expect(
        find.textContaining('Confirm the saved connection on Device'),
        findsOneWidget,
      );
      await f.diagnostics.startDiagnostic();
      await ui.click(find.text('Device').first);
      await ui.until(() => find.text('Check device').evaluate().isNotEmpty);
      await f.device.check();
      await f.sample();
      final source = await f.apply(id);
      await f.check(_target, source);
      expect(f.device.checkAttempt!.failure?.kind, 'transport');
      expect(find.textContaining('private connector detail'), findsNothing);
      await f.pointer(id);

      // Check failure does not invalidate selection or block a separate Ping.
      await ui.click(find.text('Diagnostics').first);
      await tester.runAsync(() async {
        final params = await ui.runtime.resolveParameters(diagnosticRequest());
        final profile = await ui.runtime.saveProfile(
          ProfileContent(name: 'Preset', parameters: params.parameters),
          session: 1,
        );
        await f.diagnostics.select(profile.id.value);
      });
      f.diagnostics.mode = ContentMode.hex;
      f.diagnostics.content.text = '0080ff';
      await tester.pump();
      await f.sample();
      await ui.click(find.text('Start and record'));
      await ui.until(
        () =>
            f.diagnostics.matchingAttempt?.done == true && f.events.isNotEmpty,
      );
      final start = f.events.removeAt(0) as StartRecordedDiagnostic;
      expect(start.parameters, isA<PingParameterRequest>());
      expect(
        (start.id, start.target, start.source),
        (f.diagnostics.handle!.id, _target, source),
      );
      expect(f.diagnostics.attemptTarget, _target);
      await f.sample([
        _target,
        'open',
        ...List.filled(5, 'dispatch'),
        'closed',
      ]);
      await f.close(id, runs: 1);
    },
  );

  testWidgets(
    'A failed saved Check preserves earlier information and the same manual endpoint has no source',
    (tester) async {
      final f = _Launch(tester, _directory(tester));
      await f.start();
      final ui = f.ui;
      final id = await f.save();
      await ui.click(find.byKey(const ValueKey('use-manual')));
      final d = f.device;
      expect((d.host.text, d.port.text), ('', ''));
      d.host.text = '192.0.2.1';
      d.port.text = '1';
      await tester.pump();
      final previous = TcpTarget(host: d.host.text, port: 1);
      expect(d.selectedTarget, previous);
      await f.pointer(null);
      await f.sample();
      await f.check(previous, null);
      expect(d.snapshot.lastDeviceInfo!.target, previous);
      await ui.tap('open', id);
      await ui.until(() => ui.session.candidate?.id == id);
      final source = await f.apply(id);
      await f.check(_target, source);
      expect(
        find.textContaining('Opening connection: transport'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Source target: TCP 192.0.2.1:1'),
        findsOneWidget,
      );
      expect(d.snapshot.lastDeviceInfo!.target, previous);
      expect(d.selectedSource, source);
      await f.pointer(id);
      await ui.click(find.byKey(const ValueKey('use-manual')));
      expect(d.selectedTarget, previous);
      d.host.text = _host;
      d.port.text = '65535';
      await tester.pump();
      expect(d.selectedTarget, _target);
      expect(d.selectedSource, isNull);
      await f.sample();
      await f.check(_target, null);
      await f.pointer(id);

      await ui.tap('open', id);
      await ui.until(() => ui.session.candidate?.id == id);
      f.blocked();
      expect(await f.apply(id), isNot(source));
      await ui.tap('delete', id);
      await tester.pumpAndSettle();
      await ui.tap('confirm-delete');
      await ui.until(
        () =>
            ui.session.page?.items.isEmpty == true &&
            ui.runtime.pendingCount == 0,
      );
      expect(ui.session.candidate, isNull);
      expect(find.textContaining('Host: $_host'), findsNothing);
      f.blocked();
      await f.close(null);

      final next = _Launch(tester, f.dir);
      await next.start();
      expect(next.ui.session.candidate, isNull);
      expect((next.device.host.text, next.device.port.text), ('', ''));
      next.blocked();
      await next.close(null);
    },
  );
}
