import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';

import '../../../packages/meshchan_core/test/history/support.dart'
    show Fixture, HistoryControl;
import '../../../packages/meshcore_link/test/support/tcp_ownership_fixture.dart';
import '../tool/tcp_fixture.dart';
import 'diagnostic_admission_test.dart' show ControlledStorage;
import 'support/connection_ui.dart';

void Function(WorkerBootstrap) _entry(
  bool lookup,
  SendPort events, {
  required bool holdSave,
}) => (boot) {
  final commands = ReceivePort();
  late ControlledStorage store;
  final resume = Completer<void>();
  var lookups = 0;
  CompanionTransport create(ConnectionTarget target) => TcpTransport(
    target as TcpTarget,
    resolver: (_) async {
      lookups++;
      if (lookup && lookups == 1) throw const TemporaryLookupFailure();
      return InternetAddress.loopbackIPv4;
    },
  );
  final worker = WorkerDispatcher(
    boot,
    openStorage: (dir) async {
      if (!holdSave) {
        return store = ControlledStorage(
          await CoreStorage.open(dataDirectory: dir),
        );
      }
      final control = HistoryControl();
      store = ControlledStorage(
        await Fixture(dataDirectory: dir).open(control: control),
      );
      store.beforeFactory = () {
        // Registration is durable. Hold the first result transaction.
        control.beforeCommit = () {
          events.send('saving');
          return resume.future;
        };
      };
      return store;
    },
    send: boot.events.send,
    finish: commands.close,
    createCheckTransport: create,
    createDiagnosticTransport: create,
  );
  commands.listen((message) {
    if (message == 'resume') {
      if (!resume.isCompleted) resume.complete();
      return;
    }
    // The marker follows every UI request on the same command port.
    if (message == 'counts') {
      final a = worker.attempts.latest!;
      final l = a.link;
      int commits(RecordingPhase phase) =>
          a.recording?.saves
              .where(
                (s) => s.phase == phase && s.state == SaveOutcome.committed,
              )
              .length ??
          0;
      events.send((
        requests: worker.attempts.requests,
        children: worker.attempts.children,
        resolverCalls: lookups,
        factories: a.factoryCalls,
        dns: l.dnsCalls,
        opens: l.opens,
        deliveries: l.deliveries,
        submissions: l.submissions,
        datagrams: l.datagrams,
        lookupFailed: l.temporaryLookupFailure,
        lease: l.resources[LinkResource.lease],
        registrations: store.records,
        registered: commits(RecordingPhase.registration),
        logical: commits(RecordingPhase.logical),
        cleanup: commits(RecordingPhase.cleanup),
      ));
      return;
    }
    worker.receive(message);
  });
  events.send(commands.sendPort);
  boot.events.send(WorkerHello(boot.generation, commands.sendPort));
  worker.start();
};

void main() {
  for (final (lookup, holdSave) in [
    (true, false),
    (false, false),
    (false, true),
  ]) {
    testWidgets(
      lookup
          ? 'R02 Check again after a temporary lookup failure'
          : holdSave
          ? 'E04 switch waits for Ping save and preserves the timed-out send'
          : 'E04 unresolved Ping blocks Check and Start across pages',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final dir = Directory.systemTemp.createTempSync('meshchan-recovery-');
        addTearDown(() => dir.deleteSync(recursive: true));
        late ConnectionUi ui;
        late TcpOwnershipFixture owner;
        late CompanionWork outstanding;
        final events = <Object>[];
        await tester.runAsync(() async {
          owner = await TcpOwnershipFixture.bind();
          final port = ReceivePort();
          port.listen((dynamic e) => events.add(e as Object));
          final runtime = RuntimeController(
            resolveDirectory: () async => dir.path,
            entry: _entry(lookup, port.sendPort, holdSave: holdSave),
          );
          addTearDown(() async {
            await runtime.shutdown();
            port.close();
          });
          await runtime.start();
          ui = ConnectionUi(tester, runtime);
        });
        final listener = owner.endpoint;
        await ui.mount();
        final control = events.removeAt(0) as SendPort;
        if (holdSave) addTearDown(() => control.send('resume'));
        final d = ui.quit.device;
        final m = ui.quit.diagnostics;
        Future<void> sample(int n) async {
          control.send('counts');
          await ui.until(() => events.isNotEmpty);
          final failed = lookup && n == 1;
          final runs = lookup ? 0 : 1;
          // Totals for intent, requests, children, independent resolver and
          // storage calls. The link measurements belong to this child only.
          expect(events.removeAt(0), (
            requests: n,
            children: n,
            resolverCalls: n,
            factories: 1,
            dns: 1,
            opens: 1,
            deliveries: failed ? 0 : 1,
            submissions: failed ? 0 : (lookup ? 2 : 4),
            datagrams: runs,
            lookupFailed: failed,
            lease: ReleaseState.released,
            registrations: runs,
            registered: runs,
            logical: runs,
            cleanup: runs * 3,
          ));
          expect(listener.peers, hasLength(failed ? 0 : 1));
          expect(ui.runtime.deviceIntentCount, n);
        }

        await ui.tap('new');
        await ui.type('TCP');
        await ui.enter('name', 'Lab');
        await ui.enter('host', 'owned.invalid');
        await ui.enter('port', '${listener.target.port}');
        await ui.tap('save');
        await ui.until(
          () =>
              ui.session.page?.items.isNotEmpty == true &&
              ui.runtime.pendingCount == 0,
        );
        final id = ui.session.page!.items.single.id;
        Future<void> confirm() async {
          await ui.tap('open', id);
          await ui.until(() => ui.session.phase == ConnectionPhase.pending);
          await ui.click(find.byKey(const ValueKey('confirm-tcp')));
          await ui.until(() => ui.session.phase == ConnectionPhase.confirmed);
        }

        await confirm();
        final source = d.selectedSource!;
        Future<void> diagnostics() async {
          await ui.click(find.text('Diagnostics').first);
          await ui.until(
            () => find.text('Start and record').evaluate().isNotEmpty,
          );
        }

        Future<void> device() async {
          await ui.click(find.text('Device').first);
          await ui.until(
            () => ui.session.page != null && ui.runtime.pendingCount == 0,
          );
        }

        Future<void> drive() async {
          await tester.runAsync(() async {
            final peer = AppTcpPeer(
              await listener.accept().timeout(tcpWatchdog),
            );
            await peer.initialize();
            if (!lookup) {
              await peer.readPing(content: tcpFixtureContent);
              outstanding = owner.beginWork(Owner.a, 0x3e);
            }
            await peer.expectEof([
              0x16,
              1,
              if (!lookup) ...[0x0a, 0x3e],
            ]);
          });
          if (holdSave) {
            await ui.until(
              () => events.isNotEmpty && m.matchingAttempt?.logical != null,
            );
            expect(events.removeAt(0), 'saving');
            final before = m.matchingAttempt!;
            expect(before.runId, isNotNull);
            expect(before.done, isFalse);
            expect(ui.runtime.switchReleased, isFalse);
            await ui.click(find.text('Stop and switch…'));
            await tester.pump(const Duration(milliseconds: 300));
            await ui.click(find.text('Manual USB'));
            await ui.click(find.text('Stop and switch'));
            await tester.pump(const Duration(milliseconds: 300));
            await ui.until(() => m.matchingAttempt?.cancelRequested == true);
            expect(d.switchDestination, isNotNull);
            expect(d.canAccess || m.canStart, isFalse);
            control.send('resume');
            await ui.until(
              () =>
                  d.switchDestination == null &&
                  d.mode == DeviceConnectionMode.usb,
            );
            expect(m.matchingAttempt!.runId, before.runId);
            expect(m.matchingAttempt!.observedAt, before.observedAt);
            expect(m.matchingAttempt!.logical, before.logical);
            expect(d.selectedTarget, isNull);
            expect(ui.runtime.switchReleased, isTrue);
          }
          await ui.until(
            () =>
                ui.runtime.snapshot.gate == DeviceGateState.free &&
                !d.starting &&
                !m.starting,
          );
        }

        final check = find.text('Check device');
        final start = find.text('Start and record');
        String? run;
        if (lookup) {
          await ui.click(check);
          await ui.until(
            () => d.checkAttempt?.gateReleased == true && !d.starting,
          );
          final first = d.checkAttempt!;
          await sample(1);
          tester.view.physicalSize = const Size(800, 600);
          await diagnostics();
          await device();
          await tester.pump(const Duration(minutes: 1));
          await sample(1);
          final again = find.text('Check again');
          expect(
            (
              d.canCheckAgain,
              d.canCheck,
              d.selectionChanged,
              first.submissions,
              d.snapshot.checkCleanup,
            ),
            (true, true, false, 0, null),
          );
          expect(again, findsOneWidget);
          expect(
            find.textContaining('Host lookup failed. No command was sent.'),
            findsOneWidget,
          );
          expect(first.released, isTrue);
          expect(first.resultObservedAt, isNotNull);
          expect(check, findsNothing);
          await tester.ensureVisible(again);
          await tester.pump();
          await tester.tap(again);
          await tester.tap(again);
          await tester.pump();
          await drive();
          expect(d.selectedSource, source);
          expect(d.checkAttempt!.id, isNot(first.id));
          expect(
            d.checkAttempt!.info!.observedAt,
            isNot(first.resultObservedAt),
          );
          expect(find.textContaining(tcpFixtureNode), findsOneWidget);
          expect(
            find.textContaining(
              'A reply from a previous operation may still arrive.',
            ),
            findsOneWidget,
          );
          await sample(2);
          await diagnostics();
          expect(m.canStart, isFalse);
          await tester.pump(const Duration(minutes: 1));
          await sample(2);
        } else {
          await diagnostics();
          m.mode = ContentMode.hex;
          m.content.text = hexBytes(tcpFixtureContent);
          for (final e in {
            ParameterField.localTestId: 1,
            ParameterField.peerTestId: 2,
            ParameterField.sendChannelIndex: 3,
            ParameterField.receiveChannelIndex: 2,
            ParameterField.requestTimeoutSeconds: 1,
            ParameterField.routeDescriptor: 255,
            ParameterField.responseTimeoutSeconds: 4,
            ParameterField.taskTimeoutSeconds: 10,
          }.entries) {
            m.form.explicit.add(e.key);
            m.form.inputs[e.key]!.text = '${e.value}';
          }
          await tester.pump();
          final stale = tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Start and record'),
              )
              .onPressed!;
          await ui.click(start);
          await drive();
          await sample(1);
          final original = m.attempt!;
          run = original.runId!;
          expect(original.resourcesReleased, isTrue);
          expect(
            (original.summary! as PingSummary)
                .send!
                .commandFailure
                ?.sessionFailure
                .kind,
            FailureKind.requestTimeout,
          );
          expect(owner.isQuiescent, isFalse);
          tester.view.physicalSize = const Size(800, 600);
          await tester.pump();
          await ui.click(find.text('Choose or refresh on Device'));
          final available = d.canCheck;
          await diagnostics();
          expect((available, m.canStart), (false, false));
          expect(
            find.textContaining('The device may have accepted the send.'),
            findsOneWidget,
          );
          expect(m.bytes, tcpFixtureContent);
          stale();
          await ui.click(start);
          await device();
          await confirm();
          await ui.click(check);
          await diagnostics();
          await ui.click(start);
          await sample(1);
          await owner.respond(outstanding, [0], destination: Owner.b);
          expect(owner.audit.last.phase, OwnershipPhase.discarded);
          await sample(1);
          expect(m.attempt!.runId, run);
          expect(m.attempt!.logical, original.logical);
          expect(original.observedAt, isNotNull);
          expect(m.attempt!.observedAt, original.observedAt);
          m.content.text = 'abcd';
          await tester.pump();
          await ui.click(find.text('Read this run from history'));
          await ui.until(() => ui.quit.history.detail != null);
          final row = ui.quit.history.detail!;
          expect(row.runId.value, run);
          expect(row.logicalEndedAt, original.observedAt);
          await ui.click(find.text('Run'));
          expect(m.content.text, 'abcd');
          await sample(1);
        }
        await ui.close();
        final retired = ui.runtime.retirement;
        expect(retired.canReplace, isTrue);
        expect(retired.commands.wired, isTrue);
        expect(retired.commands.restricted, isTrue);
        await tester.runAsync(() async {
          final store = await CoreStorage.open(dataDirectory: dir);
          try {
            expect(
              (await store.history.query()).items.map((r) => r.runId.value),
              [?run],
            );
            expect((await store.connections.lastUsed()).id, id);
          } finally {
            await store.close();
          }
        });
      },
    );
  }
}
