import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../tool/tcp_fixture.dart';
import 'diagnostic_admission_test.dart' show ControlledStorage;
import 'support/connection_ui.dart';
import 'support/manual_deadline_clock.dart';

enum _Trial {
  e02,
  e03,
  firstSuccess,
  thirdSuccess,
  exhausted,
  cancelSecond,
  cancelSecondLookup,
  cancelAfterSuccess,
  switchFirstWait,
  switchSecondWait,
  switchVerification,
  switchAdmitted,
  r03a,
  manual,
  switchBack,
  editHost,
  editPort,
  withdraw,
  rename,
  delete,
  pause,
  stop,
  permanent,
  refused,
  generic,
  secondPermanent,
  early,
  late,
  exact,
  subsecond,
  expiredDns,
  heldCleanup,
  cleanupTimeout,
  disabled,
}

// Independent of evidence and server-side EOF.
final class _Socket implements TcpSocket {
  _Socket(this.raw, this.closed);
  final RawSocket raw;
  final void Function() closed;
  @override
  Stream<RawSocketEvent> get events => raw;
  @override
  int available() => raw.available();
  @override
  Uint8List? read(int count) => raw.read(count);
  @override
  int write(Uint8List bytes, int offset) => raw.write(bytes, offset);
  @override
  set writeEventsEnabled(bool value) => raw.writeEventsEnabled = value;
  @override
  Future<void> close() async {
    await raw.close();
    closed();
  }
}

class _Clock extends ManualDeadlineClock {
  final scheduled = <Timer, void Function()>{};
  int fired = 0;
  Iterable<Timer> get active => scheduled.keys.where((t) => t.isActive);
  @override
  Timer schedule(Duration delay, void Function() callback) {
    final timer = super.schedule(delay, () {
      fired++;
      callback();
    });
    scheduled[timer] = callback;
    return timer;
  }
}

typedef _Counts = ({
  int requests,
  int children,
  int factories,
  int lookups,
  int settled,
  int dials,
  int closes,
  int registrations,
  int active,
  int fired,
  int timers,
  List<DeviceAttemptKey> keys,
  List<int> leases,
  List<(int?, int, int, int, int, int, int, ReleaseState?)> links,
});

void Function(WorkerBootstrap) _entry(_Trial trial, SendPort events) => (boot) {
  final commands = ReceivePort();
  late ControlledStorage store;
  late WorkerDispatcher worker;
  final clock = _Clock();
  final held = Completer<void>();
  final attempts = <DeviceAttempt>[];
  var lookups = 0, settled = 0, dials = 0, closes = 0;
  Future<InternetAddress> resolve(String host) async {
    final n = ++lookups;
    try {
      if (trial == _Trial.r03a ||
          (trial == _Trial.cancelSecondLookup ||
                  trial == _Trial.switchAdmitted) &&
              n == 2) {
        events.send('resolving');
        await held.future;
      }
      if (trial == _Trial.expiredDns && n == 2) {
        // Advance the clock without delivering the initialization timer.
        clock.current += const Duration(seconds: 2);
        return InternetAddress.loopbackIPv4;
      }
      if (trial == _Trial.permanent ||
          trial == _Trial.secondPermanent && n == 2) {
        throw const SocketException('private resolver detail');
      }
      final failures = switch (trial) {
        _Trial.firstSuccess || _Trial.refused => 0,
        _Trial.thirdSuccess ||
        _Trial.cancelSecond ||
        _Trial.switchSecondWait ||
        _Trial.cancelSecondLookup => 2,
        _Trial.exhausted => 3,
        _ => 1,
      };
      if (n <= failures) throw const TemporaryLookupFailure();
      return InternetAddress.loopbackIPv4;
    } finally {
      settled++;
    }
  }

  CompanionTransport create(ConnectionTarget target) {
    // Capture each evidence object before the next admit trims the ledger.
    attempts.add(worker.attempts.latest!);
    return TcpTransport(
      target as TcpTarget,
      resolver: trial == _Trial.generic ? null : resolve,
      connector: (host, port) async {
        dials++;
        if (trial == _Trial.generic || trial == _Trial.refused) {
          throw const SocketException('private connector detail');
        }
        if (host != InternetAddress.loopbackIPv4.address) {
          throw StateError('Expected an owned loopback address');
        }
        final task = await RawSocket.startConnect(host, port);
        return TcpConnectionTask(
          socket: task.socket.then((raw) => _Socket(raw, () => closes++)),
          cancel: task.cancel,
        );
      },
    );
  }

  worker = WorkerDispatcher(
    boot,
    openStorage: (dir) async =>
        store = ControlledStorage(await CoreStorage.open(dataDirectory: dir)),
    send: boot.events.send,
    finish: commands.close,
    bleClock: clock,
    createCheckTransport: create,
    createDiagnosticTransport: (_) => throw StateError('Unexpected Start'),
    cancelCheckObserver: (subscription) async {
      await subscription.cancel();
      final holdCleanup = switch (trial) {
        _Trial.cancelAfterSuccess => attempts.length == 2,
        _Trial.heldCleanup ||
        _Trial.subsecond ||
        _Trial.cleanupTimeout ||
        _Trial.expiredDns => attempts.length == 1,
        _ => false,
      };
      if (holdCleanup) {
        events.send('closing');
        await held.future;
      }
    },
  );
  void Function()? queued;
  ConfirmCheckRetry? confirmation;
  commands.listen((message) {
    switch (message) {
      case ConfirmCheckRetry() when trial == _Trial.switchVerification:
        confirmation = message;
        events.send('verifying');
      case 'counts':
        final _Counts counts = (
          requests: worker.attempts.requests,
          children: worker.attempts.children,
          factories: attempts.length,
          lookups: lookups,
          settled: settled,
          dials: dials,
          closes: closes,
          registrations: store.records,
          active: clock.active.length,
          fired: clock.fired,
          timers: clock.scheduled.length,
          keys: attempts.map((a) => a.key).toList(),
          leases: attempts.map((a) => a.lease).toList(),
          links: [
            for (final l in attempts.map((a) => a.link))
              (
                l.dnsCalls,
                l.dnsSettled,
                l.opens,
                l.deliveries,
                l.submissions,
                l.datagrams,
                l.closeRequests,
                l.resources[LinkResource.lease],
              ),
          ],
        );
        events.send(counts);
      case Duration elapsed:
        clock.current += elapsed;
        clock.fireDue();
      case 'queue':
        queued = clock.scheduled[clock.active.single]!;
      case 'replay':
        queued!();
        if (confirmation != null) worker.receive(confirmation);
      case 'early':
        clock.fireFirst();
      case 'release':
        held.complete();
      default:
        worker.receive(message);
    }
  });
  events.send(commands.sendPort);
  boot.events.send(WorkerHello(boot.generation, commands.sendPort));
  worker.start();
};

const _label = 'Retry temporary DNS failures for this check';

void main() {
  for (final (trial, passive) in [
    for (final trial in _Trial.values) (trial, false),
    (_Trial.manual, true),
    (_Trial.e02, true),
  ]) {
    final name = passive ? 'E01 passive' : 'TCP Check';
    testWidgets('$name ${trial.name}', (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('meshchan-retry-');
      addTearDown(() => dir.deleteSync(recursive: true));
      late ConnectionUi ui;
      late OwnedTcpLoopback listener;
      final events = <Object>[];
      await tester.runAsync(() async {
        listener = await OwnedTcpLoopback.bind();
        addTearDown(listener.close);
        final port = ReceivePort();
        port.listen((dynamic e) => events.add(e as Object));
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: _entry(trial, port.sendPort),
        );
        addTearDown(() async {
          await runtime.shutdown();
          port.close();
        });
        await runtime.start();
        ui = ConnectionUi(tester, runtime);
      });
      await ui.mount();
      final control = events.removeAt(0) as SendPort;
      final d = ui.quit.device;
      final runtime = ui.runtime;
      Future<Object> next() async {
        await ui.until(() => events.isNotEmpty);
        return events.removeAt(0);
      }

      Future<_Counts> counts() async {
        control.send('counts');
        return await next() as _Counts;
      }

      LocalId? id;
      expect(find.text(_label), findsNothing);
      if (const {
        _Trial.manual,
        _Trial.switchBack,
        _Trial.editHost,
        _Trial.editPort,
      }.contains(trial)) {
        d.selectMode(DeviceConnectionMode.tcp);
        d.host.text = 'owned.invalid';
        d.port.text = '${listener.target.port}';
        await tester.pump();
      } else {
        await ui.tap('new');
        await ui.type('TCP');
        await ui.enter('name', 'Lab');
        await ui.enter('host', 'owned.invalid');
        await ui.enter('port', '${listener.target.port}');
        await ui.tap('save');
        await ui.until(
          () =>
              ui.session.page?.items.isNotEmpty == true &&
              runtime.pendingCount == 0,
        );
        id = ui.session.page!.items.single.id;
        await ui.tap('open', id);
        await ui.until(() => ui.session.phase == ConnectionPhase.pending);
        if (passive) {
          await tester.runAsync(() async {
            expect((await ui.session.lastUsed()).id, isNull);
          });
        }
        await ui.click(find.byKey(const ValueKey('confirm-tcp')));
        await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
        if (passive) {
          await tester.runAsync(() async {
            final before = await ui.session.lastUsed();
            expect(before.id, id);
            await ui.session.restore();
            expect(ui.session.phase, ConnectionPhase.pending);
            expect(ui.session.target, isNull);
            expect(ui.session.source, isNull);
            expect((await ui.session.lastUsed()).id, id);
          });
          await tester.pump();
          await ui.click(find.byKey(const ValueKey('confirm-tcp')));
          await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
        }
      }
      if (trial == _Trial.exact) {
        d.initialization.text = '2';
        d.startup.text = '1000';
      }
      if (trial == _Trial.expiredDns) d.initialization.text = '5';
      await tester.pump();
      expect(find.text(_label), findsOneWidget);
      expect(d.retryTemporaryDns, isFalse);
      if (trial != _Trial.disabled) {
        await ui.click(find.text(_label));
        expect(d.retryTemporaryDns, isTrue);
      }
      if (passive) {
        for (final page in ['Diagnostics', 'History', 'Device']) {
          await ui.click(find.text(page).first);
          await ui.until(() => runtime.pendingCount == 0);
        }
        control.send(const Duration(minutes: 1));
        await tester.pump(const Duration(minutes: 1));
      }
      final idle = await counts();
      expect(
        (
          runtime.deviceIntentCount,
          idle.requests,
          idle.children,
          idle.factories,
          idle.lookups,
          idle.dials,
          idle.active,
        ),
        (0, 0, 0, 0, 0, 0, 0),
      );
      expect(listener.peers, isEmpty);
      Future<void> closeAndInspect() async {
        await ui.close();
        await tester.runAsync(() async {
          final store = await CoreStorage.open(dataDirectory: dir);
          try {
            expect((await store.history.query()).items, isEmpty);
            expect((await store.connections.lastUsed()).id, id);
          } finally {
            await store.close();
          }
        });
      }

      if (passive) {
        expect(idle.links, isEmpty);
        expect((idle.registrations, idle.timers, idle.closes), (0, 0, 0));
        await closeAndInspect();
        return;
      }
      final check = find.text('Check device');
      await tester.ensureVisible(check);
      await tester.pump();
      await tester.tap(check);
      await tester.tap(check);
      await tester.pump();
      expect(d.retryTemporaryDns, isFalse);

      Future<void> waitForDelay(int child) async {
        await ui.until(
          () =>
              runtime.snapshot.retry?.child == child &&
              runtime.snapshot.retry?.waiting != null &&
              !d.starting,
        );
        final status = runtime.snapshot.retry!;
        expect(status.results, hasLength(child));
        expect(status.results.last.observedAt, isNotNull);
        expect(status.results.last.failure?.temporaryLookupFailure, isTrue);
        expect(status.results.last.released, isTrue);
        expect(runtime.snapshot.gate, DeviceGateState.free);
        expect(
          d.canCheckAgain ||
              d.canCheck ||
              d.canDiscover ||
              ui.quit.diagnostics.canStart,
          isFalse,
        );
        expect(d.canCancelCheck, isTrue);
        expect(find.text('Check again'), findsNothing);
        final sample = await counts();
        expect((sample.children, sample.active, sample.dials), (child, 1, 0));
        expect(sample.links.last.$8, ReleaseState.released);
        control.send('queue');
      }

      Future<void> advanceDelay(int seconds) async {
        const tick = Duration(microseconds: 1);
        control.send(Duration(seconds: seconds) - tick);
        final before = await counts();
        expect((before.children, before.dials, before.active), (seconds, 0, 1));
        control.send(tick);
      }

      void stopAndSwitch() {
        expect(runtime.switchReleased, isFalse);
        final identity = d.switchIdentity!;
        d.stopAndSwitch(identity, manual: DeviceConnectionMode.usb);
        expect(d.canAccess, isFalse);
      }

      if (trial == _Trial.r03a) {
        expect(await next(), 'resolving');
        await ui.click(find.text('Cancel check'));
        await ui.until(() => d.checkAttempt?.cancelApplied == true);
        final pending = await counts();
        expect(
          (pending.lookups, pending.settled, pending.links.single.$8),
          (1, 0, ReleaseState.acquired),
        );
        control.send('release');
      }
      if (const {
        _Trial.heldCleanup,
        _Trial.subsecond,
        _Trial.expiredDns,
        _Trial.cleanupTimeout,
      }.contains(trial)) {
        expect(await next(), 'closing');
        control.send(switch (trial) {
          _Trial.cleanupTimeout => const Duration(seconds: 15),
          _Trial.subsecond => const Duration(milliseconds: 14001),
          _ => const Duration(seconds: 2),
        });
        final pending = await counts();
        expect(
          (pending.children, pending.links.single.$8),
          (1, ReleaseState.acquired),
        );
        control.send('release');
      }
      final waits = !const {
        _Trial.firstSuccess,
        _Trial.r03a,
        _Trial.permanent,
        _Trial.refused,
        _Trial.generic,
        _Trial.exact,
        _Trial.subsecond,
        _Trial.cleanupTimeout,
        _Trial.disabled,
      }.contains(trial);
      DateTime? first;
      if (waits) {
        await waitForDelay(1);
        first = d.checkAttempt!.resultObservedAt!;
        switch (trial) {
          case _Trial.switchFirstWait:
            stopAndSwitch();
          case _Trial.switchVerification:
            await advanceDelay(1);
            expect(await next(), 'verifying');
            stopAndSwitch();
          case _Trial.e03:
            await ui.click(find.text('Cancel check'));
          case _Trial.pause:
            await tester.runAsync(() async {
              await runtime.pauseAdmission();
              await runtime.resumeAdmission();
            });
          case _Trial.stop:
            await tester.runAsync(runtime.stop);
            await expectLater(
              runtime.resumeAdmission(),
              throwsA(isA<RuntimeFault>()),
            );
          case _Trial.withdraw:
            await tester.runAsync(() async => ui.session.useManual());
          case _Trial.rename:
            await tester.runAsync(
              () => ui.session.save(
                TcpConnectionContent(
                  name: 'Renamed',
                  host: 'owned.invalid',
                  port: listener.target.port,
                ),
                id: id,
              ),
            );
          case _Trial.delete:
            await tester.runAsync(() => ui.session.delete(id!));
            id = null;
          case _Trial.switchBack:
            d.selectMode(DeviceConnectionMode.usb);
            d.selectMode(DeviceConnectionMode.tcp);
          case _Trial.editHost || _Trial.editPort:
            final input = trial == _Trial.editHost ? d.host : d.port;
            final old = input.text;
            input.text = '';
            input.text = old;
          case _Trial.late:
            control.send(const Duration(seconds: 15));
          default:
            if (trial == _Trial.e02) {
              tester.view.physicalSize = const Size(800, 600);
              await ui.click(find.text('Diagnostics').first);
              await ui.click(find.text('Device').first);
              await ui.until(() => runtime.pendingCount == 0);
              expect(
                find.textContaining('Retry delay: 1 second'),
                findsOneWidget,
              );
              final target = d.selectedTarget!;
              for (final conflict in [
                StartDeviceCheck(
                  2,
                  target,
                  const DeviceCheckOptions(),
                  source: d.selectedSource,
                ),
                StartRecordedDiagnostic(
                  1,
                  target,
                  PingParameterRequest(),
                  source: d.selectedSource,
                ),
                const RefreshDevicePorts(2),
              ]) {
                await expectLater(
                  runtime.request(conflict),
                  throwsA(isA<RuntimeFault>()),
                );
              }
              d.initialization.text = '1';
            }
            if (trial == _Trial.manual) {
              d.host.selection = const TextSelection.collapsed(offset: 1);
            }
            if (trial == _Trial.early) {
              control.send('early');
              control.send('replay');
            }
            await advanceDelay(1);
            if (trial == _Trial.cancelSecondLookup ||
                trial == _Trial.switchAdmitted) {
              expect(await next(), 'resolving');
              await ui.until(() => runtime.snapshot.retry?.child == 2);
              if (trial == _Trial.switchAdmitted) {
                stopAndSwitch();
              } else {
                await ui.click(find.text('Cancel check'));
              }
              await ui.until(() => d.checkAttempt?.cancelApplied == true);
              final pending = await counts();
              expect(
                (pending.lookups, pending.settled, pending.links.last.$8),
                (2, 1, ReleaseState.acquired),
              );
              control.send('release');
            }
            if (const {
              _Trial.thirdSuccess,
              _Trial.exhausted,
              _Trial.cancelSecond,
              _Trial.switchSecondWait,
            }.contains(trial)) {
              await waitForDelay(2);
              if (trial == _Trial.switchSecondWait) {
                stopAndSwitch();
              } else if (trial == _Trial.cancelSecond) {
                await ui.click(find.text('Cancel check'));
              } else {
                await advanceDelay(2);
              }
            }
        }
      }

      final success = const {
        _Trial.e02,
        _Trial.cancelAfterSuccess,
        _Trial.firstSuccess,
        _Trial.thirdSuccess,
        _Trial.manual,
        _Trial.early,
        _Trial.heldCleanup,
      }.contains(trial);
      if (success) {
        await tester.runAsync(() async {
          final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
          await peer.initialize();
          await peer.expectEof([0x16, 1]);
        });
      }
      DateTime? observedBeforeCancel;
      if (trial == _Trial.cancelAfterSuccess) {
        expect(await next(), 'closing');
        await ui.until(() => d.checkAttempt?.info != null);
        observedBeforeCancel = d.checkAttempt!.info!.observedAt;
        await ui.click(find.text('Cancel check'));
        await ui.until(() => d.checkAttempt?.cancelApplied == true);
        expect(d.checkAttempt!.observerCleanup, DeviceCleanup.pending);
        expect(runtime.snapshot.gate, DeviceGateState.occupied);
        expect(runtime.snapshot.retry!.active, isTrue);
        control.send('release');
      }
      await ui.until(
        () =>
            d.checkAttempt?.gateReleased == true &&
            !d.starting &&
            runtime.snapshot.retry?.active != true,
      );
      final result = runtime.snapshot.retry;
      if (const {
        _Trial.switchFirstWait,
        _Trial.switchSecondWait,
        _Trial.switchAdmitted,
        _Trial.switchVerification,
      }.contains(trial)) {
        await ui.until(
          () =>
              d.mode == DeviceConnectionMode.usb && d.switchDestination == null,
        );
        expect(runtime.switchReleased, isTrue);
        expect(ui.session.phase, ConnectionPhase.manual);
        expect(d.selectedTarget, isNull);
        expect(d.retryTemporaryDns, isFalse);
      }
      final children = switch (trial) {
        _Trial.thirdSuccess || _Trial.exhausted => 3,
        _Trial.e02 ||
        _Trial.manual ||
        _Trial.cancelSecond ||
        _Trial.switchSecondWait ||
        _Trial.switchAdmitted ||
        _Trial.cancelSecondLookup ||
        _Trial.cancelAfterSuccess ||
        _Trial.early ||
        _Trial.heldCleanup ||
        _Trial.expiredDns ||
        _Trial.secondPermanent => 2,
        _ => 1,
      };
      if (trial == _Trial.disabled) {
        expect(d.canCheckAgain, isTrue);
      } else {
        expect(result!.results, hasLength(children));
        expect(result.end, switch (trial) {
          _Trial.exhausted => RetryEnd.exhausted,
          _Trial.stop ||
          _Trial.switchFirstWait ||
          _Trial.switchSecondWait ||
          _Trial.switchVerification ||
          _Trial.switchAdmitted ||
          _Trial.cancelSecondLookup ||
          _Trial.e03 ||
          _Trial.cancelSecond ||
          _Trial.r03a => RetryEnd.canceled,
          _Trial.late ||
          _Trial.exact ||
          _Trial.subsecond ||
          _Trial.cleanupTimeout ||
          _Trial.expiredDns => RetryEnd.budget,
          _Trial.generic ||
          _Trial.refused ||
          _Trial.permanent ||
          _Trial.secondPermanent => RetryEnd.failed,
          _ => success ? RetryEnd.success : RetryEnd.revoked,
        });
        if (waits) expect(result.results.first.observedAt, first);
        if (trial == _Trial.cancelAfterSuccess) {
          expect(result.results.last.succeeded, isTrue);
          expect(result.results.last.observedAt, observedBeforeCancel);
          expect(
            runtime.snapshot.lastDeviceInfo?.observedAt,
            observedBeforeCancel,
          );
          expect(find.text('Attempt 2 of 3 succeeded.'), findsOneWidget);
          expect(find.textContaining('Check canceled.'), findsNothing);
        }
      }
      if (success) {
        expect(find.textContaining(tcpFixtureNode), findsOneWidget);
        expect(d.checkAttempt!.options.initializationSeconds, 15);
        expect(d.canCheck || ui.quit.diagnostics.canStart, isFalse);
        if (waits) {
          expect(
            find.textContaining('Attempt 1 of 3 failed during host lookup at'),
            findsOneWidget,
          );
        }
      }
      final finished = await counts();
      expect(finished.active, 0);
      control.send(const Duration(minutes: 1));
      if (waits) control.send('replay');
      await tester.pump(const Duration(minutes: 1));
      final total = await counts();
      expect(
        (total.active, total.fired, total.timers),
        (0, finished.fired, finished.timers),
      );
      expect(
        (runtime.deviceIntentCount, total.requests, total.children),
        (1, 1, children),
      );
      final dns = trial == _Trial.generic ? 0 : children;
      expect(
        (total.factories, total.lookups, total.settled),
        (children, dns, dns),
      );
      final delivered = success ? 1 : 0;
      expect(
        (total.dials, total.closes, listener.peers.length, total.registrations),
        (
          trial == _Trial.generic || trial == _Trial.refused ? 1 : delivered,
          delivered,
          delivered,
          0,
        ),
      );
      expect(total.keys.map((k) => k.child), [
        for (var i = 1; i <= children; i++) i,
      ]);
      expect(
        total.keys.map((k) => (k.runtime, k.id, k.kind)).toSet(),
        hasLength(1),
      );
      expect(total.leases.toSet(), hasLength(children));
      for (var n = 0; n < children; n++) {
        final connected = n == children - 1 ? delivered : 0;
        expect(total.links[n], (
          dns == 0 ? null : 1,
          dns == 0 ? 0 : 1,
          1,
          connected,
          connected * 2,
          0,
          1,
          ReleaseState.released,
        ));
      }

      if (trial == _Trial.disabled) {
        // After the original budget has elapsed, only a new intent can dial.
        await ui.click(find.text('Check again'));
        await tester.runAsync(() async {
          final peer = AppTcpPeer(await listener.accept().timeout(tcpWatchdog));
          await peer.initialize();
          await peer.expectEof([0x16, 1]);
        });
        await ui.until(
          () =>
              d.checkAttempt?.info != null &&
              d.checkAttempt!.gateReleased &&
              !d.starting,
        );
        control.send(const Duration(minutes: 1));
        final pair = await counts();
        expect(
          (runtime.deviceIntentCount, pair.requests, pair.children),
          (2, 2, 2),
        );
        expect(pair.keys.map((k) => k.child), [1, 1]);
        expect(pair.keys.map((k) => k.id).toSet(), hasLength(2));
        expect(
          (
            pair.factories,
            pair.lookups,
            pair.settled,
            pair.dials,
            pair.closes,
            listener.peers.length,
            pair.registrations,
            pair.active,
          ),
          (2, 2, 2, 1, 1, 1, 0, 0),
        );
        expect(pair.links.first, total.links.single);
        expect(pair.links.last, (1, 1, 1, 1, 2, 0, 1, ReleaseState.released));
        expect(runtime.snapshot.retry, isNull);
      }
      await closeAndInspect();
    });
  }
}
