import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AlertDialog;
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/desktop/host_dispatch.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/recovery.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/codec.dart'
    show encodeCleanupSummary, encodeLogicalSummary;
import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../packages/meshchan_core/test/history/support.dart'
    show Fixture, HistoryControl;
import '../tool/diagnostic_fixture.dart';
import 'diagnostic_admission_test.dart' show ControlledStorage;
import 'support/manual_deadline_clock.dart';

enum _Hold {
  backoff,
  pong,
  close,
  observer,
  destination,
  resolve,
  registration,
  logical,
  finalCleanup,
  maintenance;

  bool get ping => this == pong || this == resolve || transaction;
  bool get transaction =>
      this == registration ||
      this == logical ||
      this == finalCleanup ||
      this == maintenance;
  bool get holdClose => this == close || this == destination;
}

class _Peer extends DiagnosticFixtureTransport {
  _Peer(this.hold, this.events, Completer<void> gate)
    : super(closeBarrier: hold.holdClose ? gate : null);

  final _Hold hold;
  final SendPort events;

  @override
  Future<void> sendFrame(Uint8List bytes) async {
    if (hold == _Hold.pong && bytes.first == 0x0a && pending != null) {
      // The scripted Companion already acknowledged this Ping. Retain the
      // matching reply at the peer, without blocking the local write.
      sent.add(Uint8List.fromList(bytes));
      events.send('held');
      return;
    }
    await super.sendFrame(bytes);
  }

  void reply() {
    if (pending case final bytes?) {
      pending = null;
      if (received.isClosed) {
        events.send('late');
      } else {
        received.add(bytes);
        events.send('pong');
      }
    }
  }

  @override
  Future<void> close() async {
    if (hold.holdClose) events.send('held');
    await super.close();
    events.send('closed');
    if (hold == _Hold.pong) reply();
  }
}

void Function(WorkerBootstrap) _entry(_Hold hold, SendPort events) => (boot) {
  final port = ReceivePort();
  final gate = Completer<void>();
  final clock = ManualDeadlineClock();
  late WorkerDispatcher worker;
  late ControlledStorage store;
  _Peer? peer;
  var dns = 0;
  var rejectDraft = false;
  CompanionTransport create(ConnectionTarget target) {
    events.send('factory');
    if (hold == _Hold.backoff) {
      return TcpTransport(
        target as TcpTarget,
        resolver: (_) async {
          dns++;
          throw const TemporaryLookupFailure();
        },
      );
    }
    return peer = _Peer(hold, events, gate);
  }

  Future<void> pause() {
    events.send('held');
    return gate.future;
  }

  worker = WorkerDispatcher(
    boot,
    openStorage: (dir) async {
      final control = HistoryControl();
      store = ControlledStorage(
        await Fixture(dataDirectory: dir).open(control: control),
      );
      if (hold == _Hold.resolve) store.beforeResolve = pause;
      // Arm on the transaction itself. Startup maintenance, draft reads and
      // independent commits must never consume the barrier.
      control.selected = (sql, args, rows) async {
        if (sql.startsWith('INSERT INTO "stored_drafts"')) {
          if (rejectDraft) {
            rejectDraft = false;
            control.beforeCommit = () async {
              events.send('rejected');
              throw StateError('Controlled draft rollback');
            };
          } else {
            control.afterCommit = () => events.send('saved');
          }
        }
        if (sql.startsWith('INSERT INTO "stored_runs"')) {
          events.send('insert');
          control.afterCommit = () => events.send('registered');
          if (hold == _Hold.registration) control.beforeCommit = pause;
        }
        if (hold == _Hold.maintenance &&
            sql.startsWith('SELECT * FROM stored_runs') &&
            !gate.isCompleted) {
          await pause();
        }
        if (hold == _Hold.finalCleanup &&
            sql.startsWith('SELECT') &&
            sql.contains('"stored_runs"') &&
            worker.attempts.latest?.recording?.saves.lastOrNull?.finalCleanup ==
                true &&
            !gate.isCompleted) {
          control.beforeCommit = pause;
        }
      };
      control.updated = (sql, args) {
        if (hold == _Hold.logical && sql.contains('result_json')) {
          control.beforeCommit = pause;
        }
      };
      return store;
    },
    bleClock: clock,
    createCheckTransport: create,
    createDiagnosticTransport: create,
    cancelCheckObserver: (subscription) async {
      events.send('cancel observer');
      if (hold == _Hold.observer) await pause();
      await subscription.cancel();
      events.send('observer canceled');
    },
    send: boot.events.send,
    finish: () {
      final a = worker.attempts.latest!;
      final link = a.link;
      events.send(<String, int>{
        'requests': worker.attempts.requests,
        'children': worker.attempts.children,
        'dns': dns,
        'opens': link.opens,
        'deliveries': link.deliveries,
        'submissions': link.submissions,
        'datagrams': link.datagrams,
        'records': store.records,
        'close requests': link.closeRequests,
        'active timers': clock.hasActiveTimers ? 1 : 0,
        'send frames': peer?.sent.where((b) => b.first == 0x3e).length ?? 0,
      });
      port.close();
    },
  );
  port.listen((event) {
    if (event == 'reject next draft') {
      rejectDraft = true;
    } else if (event == 'advance') {
      clock.current += const Duration(minutes: 2);
      clock.fireDue();
      events.send(clock.hasActiveTimers ? 'armed' : 'retired');
    } else if (event == 'release') {
      if (!gate.isCompleted) gate.complete();
      if (hold == _Hold.pong) peer?.reply();
    } else {
      if (event is RequestEnvelope) {
        if (event.request is ShutdownRuntime) events.send('shutdown');
        if (event.request is CancelDeviceCheck) events.send('cancel');
      }
      worker.receive(event);
    }
  });
  events.send(port.sendPort);
  boot.events.send(WorkerHello(boot.generation, port.sendPort));
  worker.start();
};

const _text = 'Draft  \n测试  \n';

Future<void> _verify(
  Directory dir,
  String? draftId,
  OperationSnapshot? op,
) async {
  final db = sqlite3.open(
    '${dir.path}/meshchan.sqlite',
    mode: OpenMode.readOnly,
  );
  try {
    expect(db.select('PRAGMA user_version').single.values.single, 2);
    expect(
      db
          .select('SELECT connection_id FROM stored_selection')
          .single
          .values
          .single,
      isNull,
    );
    final drafts = db.select('SELECT id, revision, body FROM stored_drafts');
    expect(drafts, hasLength(draftId == null ? 0 : 1));
    if (draftId != null) expect(drafts.single.values, [draftId, 1, _text]);
    final rows = db.select('SELECT * FROM stored_runs');
    expect(rows, hasLength(op == null ? 0 : 1));
    if (op != null) {
      expect(rows.single['run_id'], op.runId);
      expect(rows.single['record_state'], 'settled');
      expect(
        rows.single['logical_ended_at_us'],
        op.logicalSave!.snapshot!.logicalEndedAt!.microsecondsSinceEpoch,
      );
      expect(rows.single['result_json'], encodeLogicalSummary(op.summary!));
      expect(rows.single['cleanup_json'], encodeCleanupSummary(op.cleanup!));
      expect(rows.single['recovered_at_us'], isNull);
    }
  } finally {
    db.close();
  }
  for (var pass = 0; pass < 2; pass++) {
    final storage = await CoreStorage.open(dataDirectory: dir);
    try {
      final drafts = (await storage.drafts.list()).items;
      expect(drafts, hasLength(draftId == null ? 0 : 1));
      if (draftId != null) {
        final d = await storage.drafts.read(drafts.single.id);
        expect((d.id.value, d.revision, d.body), (draftId, 1, _text));
      }
      final rows = (await storage.history.query()).items;
      expect(rows, hasLength(op == null ? 0 : 1));
      if (op != null) {
        expect(rows.single.runId.value, op.runId);
        final run = await storage.history.read(rows.single.runId);
        expect(run.recordState, DiagnosticRecordState.settled);
        expect(run.recoveredAt, isNull);
        expect(run.result!.reason, op.logical);
        expect(run.cleanup.aggregate, op.aggregate);
        expect(run.logicalEndedAt, op.logicalSave!.snapshot!.logicalEndedAt);
        final ping = run.result! as PingSummary;
        final observed = op.summary! as PingSummary;
        expect(
          ping.send?.deviceAcceptanceConfirmed,
          observed.send?.deviceAcceptanceConfirmed,
        );
        expect(ping.matchingPongObserved, observed.matchingPongObserved);
      }
    } finally {
      await storage.close();
    }
  }
}

void main() {
  for (final hold in _Hold.values) {
    for (final resume in [false, true]) {
      testWidgets(
        'Native and Flutter Quit at ${hold.name}, Continue first: $resume',
        (tester) async {
          final dir = Directory.systemTemp.createTempSync(
            'meshchan-quit-matrix-',
          );
          final events = <Object>[];
          late RuntimeController runtime;
          late RuntimeRecovery recovery;
          late DraftQuitCoordinator docs;
          late SendPort commands;
          var intents = 0, reports = 0;
          await tester.runAsync(() async {
            final port = ReceivePort();
            port.listen((dynamic e) => events.add(e as Object));
            runtime = RuntimeController(
              resolveDirectory: () async => dir.path,
              entry: _entry(hold, port.sendPort),
            );
            docs = DraftQuitCoordinator(
              runtime,
              afterShutdownIntent: () => intents++,
              afterRelease: (result, _) async {
                expect(result.canExit, isTrue);
                reports++;
              },
            );
            recovery = RuntimeRecovery(
              runtime,
              docs,
              create: (_) => throw StateError('Unexpected recovery'),
              permitted: () => true,
            );
            addTearDown(() async {
              for (final control in events.whereType<SendPort>()) {
                control.send('release');
              }
              if (!runtime.snapshot.workerExited) {
                await runtime.shutdown().timeout(const Duration(seconds: 4));
              }
              port.close();
              docs.disposeEditors();
              recovery.dispose();
              dir.deleteSync(recursive: true);
            });
            await recovery.startInitial();
            await docs.editor.newDraft(
              ({required unknown}) async => LeaveChoice.discard,
            );
            docs.editor.body.text = _text;
          });
          await tester.pumpWidget(
            MeshchanApp(
              recovery: recovery,
              probe: (_) => throw StateError('Unexpected probe'),
            ),
          );
          Future<void> until(bool Function() done) async {
            final watch = Stopwatch()..start();
            do {
              await tester.runAsync(() => Future<void>.delayed(Duration.zero));
              await tester.pump();
              if (done()) return;
            } while (watch.elapsed < const Duration(seconds: 8));
            fail(
              'Barrier missed: $events, ${runtime.snapshot.phase}, ${runtime.snapshot.operation?.logical}',
            );
          }

          await until(
            () =>
                events.whereType<SendPort>().isNotEmpty &&
                runtime.pendingCount == 0,
          );
          commands = events.whereType<SendPort>().single;
          final device = docs.device;
          device.selectMode(DeviceConnectionMode.tcp);
          device.host.text = 'owned.invalid';
          device.port.text = '5000';
          if (hold.ping) {
            await tester.runAsync(() async {
              await runtime
                  .startRecordedDiagnostic(
                    TcpTarget(host: 'owned.invalid', port: 5000),
                    diagnosticRequest(),
                  )
                  .accepted;
            });
          } else {
            device.setRetryTemporaryDns(hold == _Hold.backoff);
            await tester.runAsync(device.check);
          }
          await until(
            () => hold == _Hold.backoff
                ? runtime.snapshot.retry?.waiting != null
                : events.contains('held') &&
                      (hold.ping || runtime.snapshot.deviceCheck?.info != null),
          );
          final observed = runtime.snapshot.deviceCheck?.resultObservedAt;
          if (hold == _Hold.destination) {
            device.stopAndSwitch(
              device.switchIdentity!,
              manual: DeviceConnectionMode.usb,
            );
            expect(device.switchDestination, 'Manual USB');
            device.stopAndSwitch(
              device.switchIdentity!,
              manual: DeviceConnectionMode.tcp,
            );
            expect(device.switchDestination, 'Manual TCP');
          }
          final dispatch = HostPlatformDispatch(recovery.requestQuit);
          const quit = MethodCall('requestQuit');
          final discard =
              (hold.transaction || hold == _Hold.resolve) && !resume;
          final failSave = resume && hold == _Hold.backoff;
          for (final choice in [
            if (resume) 'Continue editing',
            if (failSave) 'Reject save',
            if (discard) 'Discard' else 'Save',
          ]) {
            final keep =
                choice == 'Continue editing' || choice == 'Reject save';
            if (choice == 'Reject save') commands.send('reject next draft');
            final decisions = <Object?>[];
            await tester.runAsync(() async {
              unawaited(dispatch.handle(quit).then(decisions.add));
              unawaited(
                tester.binding.handleRequestAppExit().then(decisions.add),
              );
              unawaited(dispatch.handle(quit).then(decisions.add));
            });
            await until(
              () => find.text('Continue editing').evaluate().isNotEmpty,
            );
            await tester.pump(const Duration(milliseconds: 300));
            expect(find.text('Continue editing'), findsOneWidget);
            expect(decisions, isEmpty);
            expect(device.switchDestination, isNull);
            if (hold == _Hold.backoff) {
              commands.send('advance');
              await until(() => events.contains('retired'));
              expect(runtime.snapshot.retry?.end, RetryEnd.revoked);
            }
            if (keep && hold == _Hold.pong) {
              commands.send('release');
              await until(() => runtime.snapshot.operation?.done == true);
            }
            await tester.tap(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.text(choice == 'Reject save' ? 'Save' : choice),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            if (!keep &&
                !resume &&
                (hold.holdClose ||
                    hold == _Hold.observer ||
                    hold.transaction ||
                    hold == _Hold.resolve)) {
              await until(() => runtime.snapshot.stopReceived);
              expect(reports, 0);
              expect(runtime.snapshot.owner, OwnerFact.held);
              expect(decisions, isEmpty);
              commands.send('release');
            }
            await until(() => decisions.length == 3);
            expect(
              decisions,
              unorderedEquals([
                !keep,
                !keep,
                keep ? AppExitResponse.cancel : AppExitResponse.exit,
              ]),
              reason:
                  'events=$events, phase=${runtime.snapshot.phase}, '
                  'error=${runtime.snapshot.error?.code}, editor=${docs.editor.error?.code}, '
                  'intents=$intents, reports=$reports, dirty=${docs.editor.dirty}',
            );
            if (keep) {
              expect((intents, reports), (0, 0));
              expect(docs.editor.body.text, _text);
              expect(runtime.snapshot.admissionPaused, isFalse);
              if (hold.holdClose || hold == _Hold.observer) {
                expect(runtime.snapshot.gate, DeviceGateState.occupied);
              }
              commands.send('release');
              await until(() => runtime.snapshot.gate == DeviceGateState.free);
              expect(device.switchDestination, isNull);
              expect(device.mode, DeviceConnectionMode.tcp);
            }
          }
          await until(() => events.whereType<Map<String, int>>().isNotEmpty);
          expect(await recovery.requestQuit(), isTrue);
          expect((intents, reports), (1, 1));
          expect(runtime.openPortCount, 0);
          expect(runtime.pendingCount, 0);
          expect(runtime.snapshot.workerExited, isTrue);
          expect(runtime.snapshot.owner, OwnerFact.released);
          final skipped = hold == _Hold.resolve && !resume;
          final registered = hold.ping && !skipped ? 1 : 0;
          final acquired = skipped || hold == _Hold.registration && !resume
              ? 0
              : 1;
          final sent = acquired * registered;
          int count(String name) => events.where((e) => e == name).length;
          expect(count('shutdown'), 1);
          expect(count('rejected'), failSave ? 1 : 0);
          expect(count('saved'), discard ? 0 : 1);
          expect(count('cancel'), hold == _Hold.destination ? 1 : 0);
          expect(count('factory'), acquired);
          expect(count('closed'), hold == _Hold.backoff ? 0 : acquired);
          expect(count('cancel observer'), hold.ping ? 0 : 1);
          expect(count('observer canceled'), hold.ping ? 0 : 1);
          expect(count('insert'), registered);
          expect(count('registered'), registered);
          if (hold == _Hold.pong) expect(count(resume ? 'pong' : 'late'), 1);
          expect(events.whereType<Map<String, int>>().single, {
            'requests': 1,
            'children': 1,
            'dns': hold == _Hold.backoff ? 1 : 0,
            'opens': acquired,
            'deliveries': 0,
            'submissions': hold == _Hold.backoff
                ? 0
                : hold.ping
                ? sent * 5
                : 2,
            'datagrams': sent,
            'records': registered,
            'close requests': acquired,
            'active timers': 0,
            'send frames': sent,
          });
          expect(runtime.snapshot.deviceCheck?.resultObservedAt, observed);
          final op = runtime.snapshot.operation;
          if (skipped) {
            expect(op!.noResourcesAcquired, isTrue);
            expect(op.cancelRequested, isTrue);
            expect(op.runId, isNull);
            expect(op.registration, isNull);
          } else if (hold.ping) {
            expect(op!.registration?.state, RecordingSaveState.committed);
            expect(op.logicalSave?.state, RecordingSaveState.committed);
            expect(op.cleanupSave?.state, RecordingSaveState.committed);
            expect(op.cleanupSave?.finalCleanup, isTrue);
            expect(op.resourcesReleased, isTrue);
            final canceled =
                !resume && (hold == _Hold.pong || hold == _Hold.registration);
            expect(
              op.logical,
              canceled ? LogicalReason.canceled : LogicalReason.completed,
            );
            if (sent == 1) {
              expect(
                (op.summary! as PingSummary).send?.deviceAcceptanceConfirmed,
                isTrue,
              );
            }
          } else {
            expect(op, isNull);
          }
          final draftId = docs.editor.baseline?.id;
          expect(draftId, discard ? isNull : isNotNull);
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async {
            await _verify(dir, draftId, skipped ? null : op);
            if (Platform.environment['MESHCHAN_TEST_COUNTS'] == '1') {
              stdout.writeln('QUIT completed ${hold.name} resume=$resume');
            }
          });
        },
      );
    }
  }
}
