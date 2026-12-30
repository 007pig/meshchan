import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/device/connection_editor.dart';
import 'package:meshchan_app/device/model.dart' show TargetSwitchActions;
import 'package:meshchan_app/drafts/editor.dart' show LeaveChoice;
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/profiles/write_review.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';

import '../tool/diagnostic_fixture.dart';
import 'support/connection_ui.dart';
import 'support/connection_worker.dart';

final _endpoint = TcpConnectionContent(
  name: 'PRIVATE-25',
  host: 'Secret.Invalid.',
  port: 4242,
);

class _Actions {
  _Actions(this.tester);
  final WidgetTester tester;
  final dir = Directory.systemTemp.createTempSync('connection-actions-');
  late final runtime = RuntimeController(
    resolveDirectory: () async => dir.path,
    entry: connectionWorker(events.sendPort),
  );
  late final ui = ConnectionUi(tester, runtime);
  late final session = runtime.connections;
  late final editor = ui.quit.device.connectionEditor;
  late final SendPort control;
  late final LocalId a, b;
  late final events = ReceivePort();
  final replies = <Object>[];
  void send(ConnectionAction action) => control.send(action);
  Future<void> receive(Object expected) async {
    await ui.until(() => replies.isNotEmpty);
    expect(replies.removeAt(0), expected);
  }

  Future<void> start({bool holdRestore = false, bool holdList = false}) async {
    await tester.runAsync(() async {
      events.listen((dynamic event) => replies.add(event as Object));
      final seed = await CoreStorage.open(dataDirectory: dir);
      final row = await seed.connections.save(_endpoint);
      a = row.id;
      b = (await seed.connections.save(_endpoint)).id;
      await seed.connections.confirm(row);
      await seed.close();
      await runtime.start();
      control = replies.removeAt(0) as SendPort;
      if (holdRestore) send(ConnectionAction.holdRestore);
      if (holdList) send(ConnectionAction.holdList);
    });
    addTearDown(() async {
      send(ConnectionAction.proceed);
      if (runtime.openPortCount != 0) await runtime.shutdown();
      events.close();
      dir.deleteSync(recursive: true);
    });
    await ui.mount(waitForRestore: !holdRestore, waitForPage: !holdList);
  }

  Future<void> open(LocalId id) async {
    await ui.tap('open', id);
    await ui.until(() => session.candidate?.id == id);
  }

  Future<void> apply() => ui.click(find.byKey(const ValueKey('confirm-tcp')));
  Future<void> select() async {
    await apply();
    await ui.until(() => session.target != null);
    expect(ui.quit.device.canCheck, isTrue);
    expect(ui.quit.diagnostics.canStart, isTrue);
  }

  void blocked() {
    expect(ui.quit.device.selectedTarget, isNull);
    expect(ui.quit.device.selectedSource, isNull);
    expect(ui.quit.device.canCheck, isFalse);
    expect(ui.quit.diagnostics.canStart, isFalse);
  }

  Future<void> mutate({required bool delete}) async {
    if (delete) {
      await ui.tap('delete', b);
      await tester.pumpAndSettle();
      await ui.tap('confirm-delete');
      await tester.pumpAndSettle();
    } else {
      await ui.tap('edit', b);
      await ui.enter('name', 'Renamed');
      await ui.tap('save');
    }
  }

  Future<void> idle() => ui.until(
    () => !editor.pending && !editor.loading && runtime.pendingCount == 0,
  );

  Future<void> beforeRetry(LocalId pointer, String message) async {
    expect(find.text(message), findsOneWidget);
    final target = session.target;
    final source = session.source;
    final candidate = session.candidate?.id;
    final rows = await tester.runAsync(() => session.list());
    expect(rows!.items, hasLength(2));
    for (final id in [a, b]) {
      final row = rows.items.singleWhere((record) => record.id == id);
      final tcp = row.content as TcpConnectionContent;
      expect(tcp.name == _endpoint.name, isTrue);
      expect(tcp.host == _endpoint.host, isTrue);
      expect(tcp.port == _endpoint.port, isTrue);
    }
    expect((await tester.runAsync(session.lastUsed))!.id == pointer, isTrue);
    expect(session.target == target, isTrue);
    expect(session.source == source, isTrue);
    expect(session.candidate?.id == candidate, isTrue);
    send(ConnectionAction.counts);
    await receive([0, 0]);
    send(ConnectionAction.usbCounts);
    await ui.until(() => replies.isNotEmpty);
    final counts = replies.removeAt(
      0,
    ) as ({int enumerations, int confirmations, int commits, int records});
    expect(counts.records, 0);
  }

  Future<void> pauseWorkerOnly() async {
    send(ConnectionAction.delayPauseSnapshot);
    await tester.runAsync(() => runtime.request(const PauseAdmission()));
    expect(runtime.ordinaryAdmissionOpen, isTrue);
  }

  Future<void> finish(
    LocalId? pointer, {
    bool opened = false,
    int runs = 0,
  }) async {
    send(ConnectionAction.counts);
    await receive(opened ? [0, 1, 1, 1] : [0, 0]);
    await ui.close();
    await tester.runAsync(() async {
      final storage = await CoreStorage.open(dataDirectory: dir);
      try {
        expect((await storage.connections.lastUsed()).id, pointer);
        expect((await storage.connections.restore())?.id, pointer);
        final history = (await storage.history.query()).items;
        expect(history, hasLength(runs));
        if (opened) {
          final rows = (await storage.connections.list()).items;
          expect(rows, hasLength(pointer == null ? 1 : 2));
          expect(
            rows.where((row) => row.id == b).map((row) => row.content.name),
            pointer == null ? isEmpty : equals(['Renamed']),
          );
          if (runs == 1) {
            final run = await storage.history.read(history.single.runId);
            expect(run.recordState, DiagnosticRecordState.settled);
          }
        }
      } finally {
        await storage.close();
      }
    });
  }
}

void main() {
  testWidgets(
    'Uncertain create can retry the failed page without enabling writes',
    (tester) async {
      final f = _Actions(tester);
      await f.start();
      await tester.runAsync(() async {
        await f.session.save(_endpoint);
        await f.session.save(_endpoint);
        await f.editor.refresh();
      });
      final first = f.session.page!.items.first.id;
      await f.ui.tap('new');
      await f.ui.enter('name', 'Pending');
      f.editor.unknown = true;
      f.editor.review = 'No connection ID returned.';
      await tester.runAsync(() => f.editor.refresh());
      await tester.pump();
      f.send(ConnectionAction.failList);
      await f.ui.tap('next');
      await f.idle();
      expect(f.editor.listFailed, isTrue);
      await f.ui.tap('retry');
      await f.idle();
      expect(f.editor.listFailed, isFalse);
      expect(f.editor.pageNumber, 2);
      expect(f.session.page!.items, hasLength(1));
      await f.ui.tap('previous');
      await f.idle();
      expect(f.session.page!.items.first.id, first);
      expect(f.editor.name.text, 'Pending');
      expect(f.editor.unknown, isTrue);
      expect(f.editor.available, isFalse);
      expect(await f.ui.commands.invoke('save'), isFalse);
      f.editor.resolveReview(ReviewChoice.useStored);
      await f.finish(f.a);
    },
  );

  for (final heldRead in [false, true]) {
    for (final resume in [false, true]) {
      testWidgets(
        'Quit invalidates a switch, reading=$heldRead, Continue=$resume',
        (tester) async {
          final f = _Actions(tester);
          await f.start();
          await f.select();
          final docs = f.ui.quit;
          await tester.runAsync(
            () => docs.editor.newDraft(
              ({required unknown}) async => LeaveChoice.discard,
            ),
          );
          docs.editor.body.text = 'Pending  \n';
          f.send(ConnectionAction.holdOpen);
          await f.ui.click(find.text('Check device'));
          await f.receive(f.session.target!);
          await f.ui.click(find.text('Stop and switch…'));
          final destination = find.byKey(ValueKey('switch-${f.b.value}'));
          await f.ui.until(() => destination.evaluate().isNotEmpty);
          await tester.pumpAndSettle();
          await f.ui.click(destination);
          final confirm = tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Stop and switch'),
              )
              .onPressed!;
          if (heldRead) {
            confirm();
            await tester.pumpAndSettle();
            f.send(ConnectionAction.holdReply);
            f.send(ConnectionAction.proceed);
            await f.receive('held');
            expect(docs.device.switchDestination, isNotNull);
          }
          bool? result;
          docs.requestQuit().then((allowed) => result = allowed);
          await f.ui.until(
            () => find.text('Continue editing').evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          expect(docs.device.switchDestination, isNull);
          await f.ui.click(
            find.text(resume ? 'Continue editing' : 'Discard').last,
          );
          if (resume) {
            await f.ui.until(() => result != null);
            expect(result, isFalse);
            expect(docs.editor.body.text, 'Pending  \n');
          }
          confirm();
          expect(docs.device.switchDestination, isNull);
          f.send(
            heldRead ? ConnectionAction.deliver : ConnectionAction.proceed,
          );
          if (resume) {
            await f.ui.until(
              () =>
                  f.runtime.pendingCount == 0 &&
                  f.runtime.snapshot.deviceCheck?.gateReleased == true,
            );
            expect(f.session.candidate?.id, f.a);
            docs.prompt = ({required unknown}) async => LeaveChoice.discard;
            await f.ui.close();
          } else {
            await f.ui.until(() => result != null);
            expect(result, isTrue);
            await f.ui.unmount();
          }
          expect(f.runtime.openPortCount, 0);
          await tester.runAsync(() async {
            final reader = await CoreStorage.open(dataDirectory: f.dir);
            try {
              expect((await reader.connections.lastUsed()).id, f.a);
              expect((await reader.history.query()).items, isEmpty);
              expect((await reader.drafts.list()).items, isEmpty);
            } finally {
              await reader.close();
            }
          });
        },
      );
    }
  }

  testWidgets('Switch review keeps duplicate rows distinct across pages', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.select();
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await f.session.save(_endpoint);
      }
      await f.editor.refresh();
    });
    final firstPage = f.session.page!;
    await tester.runAsync(() => f.editor.refresh(next: true));
    final row = f.session.page!.items.last;
    await tester.runAsync(() => f.editor.refresh(previous: true));
    f.send(ConnectionAction.holdOpen);
    await f.ui.click(find.text('Check device'));
    await f.receive(f.session.target!);
    await f.ui.click(find.text('Stop and switch…'));
    Finder button(LocalId id) => find.byKey(ValueKey('switch-${id.value}'));
    await f.ui.until(
      () => button(firstPage.items.first.id).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    for (final (index, item) in firstPage.items.indexed) {
      expect(
        tester.getSemantics(button(item.id)).label,
        contains('Item ${index + 1} on page 1'),
      );
    }
    await f.ui.click(find.text('Next').hitTestable());
    await f.ui.until(() => button(row.id).evaluate().isNotEmpty);
    final summary =
        '${_endpoint.name} · TCP · ${_endpoint.host} · Port ${_endpoint.port}\nItem 2 on page 2';
    expect(tester.getSemantics(button(row.id)).label, summary);
    await f.ui.click(button(row.id));
    expect(find.text('Next: $summary'), findsOneWidget);
    await f.ui.click(find.text('Stop and switch'));
    await tester.pumpAndSettle();
    expect(find.text('Next: $summary'), findsOneWidget);
    expect(f.editor.pageNumber, 1);
    await f.ui.click(find.text('Diagnostics').first);
    await f.ui.until(() => find.text('Start and record').evaluate().isNotEmpty);
    expect(
      find.text('Next: ${_endpoint.name} · Item 2 on page 2'),
      findsOneWidget,
    );
    expect(find.textContaining(_endpoint.host), findsNothing);
    f.send(ConnectionAction.proceed);
    await f.ui.until(() => f.session.phase == ConnectionPhase.pending);
    expect(f.session.candidate?.id, row.id);
    expect((await tester.runAsync(f.session.lastUsed))!.id, f.a);
    await f.ui.close();
  });

  test('Unconfirmed cleanup takes precedence over admission rejection', () {
    const fault = RuntimeFault(
      host: CoordinationFault.stopped,
      cleanupUnconfirmed: true,
    );
    expect(fault.connectionWriteOutcomeUnknown, isTrue);
  });

  testWidgets('A stopped create keeps the form until explicit retry', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.ui.tap('new');
    await f.ui.enter('name', 'Offline');
    await f.ui.enter('path', ' /local ');
    await f.pauseWorkerOnly();
    await f.ui.tap('save');
    await f.idle();
    expect(f.editor.unknown, isFalse);
    expect(f.editor.canSave, isFalse);
    await tester.runAsync(f.runtime.resumeAdmission);
    await tester.pump();
    expect(f.editor.canSave, isTrue);
    expect(f.editor.path.text, ' /local ');
    await f.ui.tap('save');
    await f.idle();
    expect(f.session.page!.items, hasLength(3));
    await f.finish(f.a);
  });

  testWidgets(
    'A rejected create keeps input and a committed retry survives list failure',
    (tester) async {
      final f = _Actions(tester);
      await f.start();
      await f.ui.tap('new');
      await f.ui.enter('name', 'PRIVATE-25');
      await f.ui.type("USB");
      await f.ui.enter('path', ' /private-path ');
      f.send(ConnectionAction.holdChange);
      await f.ui.tap('save');
      await f.receive('waiting');
      expect(f.session.creating, isTrue);
      expect(f.editor.canSave, isFalse);
      expect(await f.ui.commands.invoke('save'), isFalse);
      expect(f.editor.notice, isNull);
      f.send(ConnectionAction.fail);
      await f.idle();
      expect(f.editor.name.text, 'PRIVATE-25');
      expect(f.editor.notice, endsWith('Try again.'));
      badMarkerCheck(f.editor.notice);
      expect(f.session.page!.items, hasLength(2));
      f.blocked();
      await f.beforeRetry(
        f.a,
        'Save failed (storage_write_failed). Try again.',
      );
      f.send(ConnectionAction.failList);
      await f.ui.tap('save');
      await f.idle();
      expect(f.editor.listFailed, isTrue);
      expect(f.editor.editing, isFalse);
      expect(f.editor.notice, contains('saved'));
      await f.ui.tap('retry');
      await f.idle();
      expect(f.session.page!.items, hasLength(3));
      f.blocked();
      await f.finish(f.a);
    },
  );

  testWidgets('Confirmation failure allows retry and cannot publish early', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.open(f.b);
    f.send(ConnectionAction.holdCommit);
    await f.apply();
    await f.receive('waiting');
    f.blocked();
    f.send(ConnectionAction.fail);
    await f.idle();
    expect(f.session.phase, ConnectionPhase.pending);
    expect(f.session.failure?.core, CoreErrorCode.storageWriteFailed);
    f.blocked();
    await f.beforeRetry(
      f.a,
      'The local update failed. Review the saved values and try again.',
    );
    await f.select();
    await f.finish(f.b);
  });

  for (final delete in [false, true]) {
    testWidgets(
      'Worker admission rejection permits explicit retry, delete=$delete',
      (tester) async {
        final f = _Actions(tester);
        await f.start();
        await f.open(f.b);
        await f.select();
        final source = f.session.source;
        await f.pauseWorkerOnly();
        await f.mutate(delete: delete);
        await f.idle();
        expect(f.session.failure?.host, CoordinationFault.stopped);
        expect(f.runtime.ordinaryAdmissionOpen, isFalse);
        expect(f.editor.available, isFalse);
        expect(f.editor.unknown, isFalse);
        expect(f.session.phase, ConnectionPhase.confirmed);
        await tester.runAsync(f.runtime.resumeAdmission);
        await tester.pump();
        expect(f.session.source, source);
        expect(f.ui.quit.device.canCheck, isTrue);
        expect(f.ui.quit.diagnostics.canStart, isTrue);
        expect(f.editor.notice, contains('Try again'));
        expect(f.session.candidate?.content.name, _endpoint.name);
        if (delete) {
          await f.ui.tap('retry');
          await f.idle();
          await f.mutate(delete: true);
        } else {
          expect(f.editor.name.text, 'Renamed');
          expect(f.editor.canSave, isTrue);
          await f.ui.tap('save');
        }
        await f.idle();
        f.blocked();
        expect(f.session.candidate?.content.name, delete ? null : 'Renamed');
        await f.finish(delete ? null : f.b);
      },
    );

    testWidgets(
      'Known failure restores a published choice until retry, delete=$delete',
      (tester) async {
        final f = _Actions(tester);
        await f.start();
        await f.open(f.b);
        await f.select();
        final source = f.session.source;
        f.send(ConnectionAction.holdChange);
        await f.mutate(delete: delete);
        await f.receive('waiting');
        f.blocked();
        expect(f.editor.pending, isTrue);
        f.send(ConnectionAction.fail);
        await f.idle();
        expect(f.session.source, source);
        expect(f.editor.notice, contains('failed'));
        badMarkerCheck(f.editor.notice);
        await f.beforeRetry(
          f.b,
          '${delete ? "Delete" : "Save"} failed (storage_write_failed). Try again.',
        );
        f.send(ConnectionAction.holdReply);
        if (delete) {
          await f.mutate(delete: true);
        } else {
          await f.ui.tap('save');
        }
        await f.receive('held');
        f.blocked();
        f.send(ConnectionAction.deliver);
        await f.idle();
        f.blocked();
        expect(f.session.candidate?.content.name, delete ? null : 'Renamed');
        await f.finish(delete ? null : f.b);
      },
    );

    for (final fail in [false, true]) {
      testWidgets(
        'Committed confirmation arrives during mutation, delete=$delete fail=$fail',
        (tester) async {
          final f = _Actions(tester);
          await f.start();
          await f.open(f.b);
          f.send(ConnectionAction.holdReply);
          await f.apply();
          await f.receive('held');
          f.send(ConnectionAction.holdChange);
          await f.mutate(delete: delete);
          await f.receive('waiting');
          f.send(ConnectionAction.deliver);
          await f.ui.until(() => f.runtime.pendingCount == 1);
          f.blocked();
          f.send(fail ? ConnectionAction.fail : ConnectionAction.proceed);
          await f.idle();
          f.blocked();
          expect(f.session.candidate?.id, delete && !fail ? null : f.b);
          if (f.editor.editing) {
            await f.ui.tap('cancel');
            await tester.pumpAndSettle();
            await f.ui.click(find.text('Discard'));
            await tester.pumpAndSettle();
          }
          await f.finish(delete && !fail ? null : f.b);
        },
      );
    }
  }
  testWidgets(
    'Quit blocks device work during an unrelated save until failure',
    (tester) async {
      final f = _Actions(tester);
      await f.start();
      await f.select();
      final device = f.ui.quit.device;
      final source = f.session.source;
      f.send(ConnectionAction.holdChange);
      await f.mutate(delete: false);
      await f.receive('waiting');
      expect(device.canCheck, isTrue);
      final quit = f.ui.quit.requestQuit();
      await tester.pump();
      expect(f.runtime.ordinaryAdmissionOpen, isTrue);
      expect(device.canCheck, isFalse);
      expect(device.canDiscover, isFalse);
      expect(f.ui.quit.diagnostics.canStart, isFalse);
      await device.check();
      await device.refresh();
      await f.ui.quit.diagnostics.startDiagnostic();
      expect(f.runtime.snapshot.deviceCheck, isNull);
      expect(f.runtime.snapshot.operation, isNull);
      f.send(ConnectionAction.fail);
      await f.idle();
      expect(await quit, isFalse);
      expect(f.session.source, source);
      expect(device.canCheck, isTrue);
      expect(device.canDiscover, isTrue);
      expect(f.ui.quit.diagnostics.canStart, isTrue);
      await f.ui.tap('save');
      await f.idle();
      await f.finish(f.a);
    },
  );

  for (final quit in [false, true]) {
    testWidgets(
      'Device composition during a save defers ${quit ? "Quit" : "navigation"}',
      (tester) async {
        final f = _Actions(tester);
        await f.start();
        f.send(ConnectionAction.holdChange);
        await f.mutate(delete: false);
        await f.receive('waiting');
        bool? allowed;
        if (quit) {
          f.ui.quit.requestQuit().then((result) => allowed = result);
        } else {
          await f.ui.click(find.text('Diagnostics').first);
        }
        expect(f.editor.deciding, isTrue);
        final request = f.ui.quit.device.request;
        final field = find.byWidgetPredicate(
          (widget) => widget is EditableText && widget.controller == request,
        );
        await tester.ensureVisible(field);
        await tester.showKeyboard(field);
        const marked = TextEditingValue(
          text: 'wu',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        );
        tester.testTextInput.updateEditingValue(marked);
        await tester.pump();
        expect(f.ui.quit.device.composing, isTrue);
        f.send(ConnectionAction.proceed);
        await f.ui.until(() => quit ? allowed != null : !f.editor.deciding);
        await tester.pumpAndSettle();
        if (quit) expect(allowed, isFalse);
        expect(field, findsOneWidget);
        expect(request.value, marked);
        expect(f.editor.editing, isFalse);
        tester.testTextInput.enterText('5');
        await tester.pump();
        if (!quit) {
          await f.ui.click(find.text('Diagnostics').first);
          await tester.pumpAndSettle();
          expect(find.text('Start and record'), findsOneWidget);
        }
        await f.finish(f.a);
      },
    );
  }

  for (final fromQuit in [false, true]) {
    testWidgets('Quit waits for the connection save, from dialog=$fromQuit', (
      tester,
    ) async {
      final f = _Actions(tester);
      await f.start();
      await f.open(f.b);
      expect(f.ui.quit.device.canConfirm, isTrue);
      await f.ui.tap('edit', f.a);
      await f.ui.enter('name', 'Final edit');
      f.send(ConnectionAction.holdChange);
      if (!fromQuit) await f.ui.tap('save');
      bool? allowed;
      final quit = f.ui.quit.requestQuit().then((result) => allowed = result);
      if (fromQuit) {
        await tester.pumpAndSettle();
        await f.ui.click(find.text('Save'));
      }
      await f.receive('waiting');
      expect(allowed, isNull);
      expect(f.editor.pending, isTrue);
      expect(f.runtime.ordinaryAdmissionOpen, isTrue);
      expect(f.ui.quit.device.canConfirm, isFalse);
      await f.ui.quit.device.confirm(f.session.candidate!);
      expect(f.session.phase, ConnectionPhase.pending);
      f.send(ConnectionAction.proceed);
      await f.ui.until(() => allowed != null);
      expect(await quit, isTrue);
      expect(f.runtime.openPortCount, 0);
      await f.ui.unmount();
      await tester.runAsync(() async {
        final db = await CoreStorage.open(dataDirectory: f.dir);
        try {
          final row = await db.connections.restore();
          expect(row?.id, f.a);
          expect(row?.content.name, 'Final edit');
        } finally {
          await db.close();
        }
      });
    });
  }

  for (final fail in [false, true]) {
    testWidgets(
      'A late page cannot replace the page after creation, fail=$fail',
      (tester) async {
        final f = _Actions(tester);
        await f.start(holdList: true);
        await f.receive('held');
        await f.ui.tap('new');
        await f.ui.enter('name', 'Third');
        await f.ui.enter('path', 'USB');
        await f.ui.tap('save');
        await f.ui.until(() => f.session.page?.items.length == 3);
        f.send(
          fail ? ConnectionAction.deliverReadFailure : ConnectionAction.deliver,
        );
        await f.idle();
        expect(f.editor.listFailed, isFalse);
        expect(f.session.page!.items, hasLength(3));
        await f.finish(f.a);
      },
    );

    testWidgets('Opening a different row supersedes late read, fail=$fail', (
      tester,
    ) async {
      final f = _Actions(tester);
      await f.start();
      f.send(ConnectionAction.holdReply);
      await f.ui.tap('open', f.a);
      await f.receive('held');
      await f.open(f.b);
      await f.select();
      final source = f.session.source;
      f.send(
        fail ? ConnectionAction.deliverReadFailure : ConnectionAction.deliver,
      );
      await f.idle();
      expect(f.session.source, source);
      expect(f.session.failure, isNull);
      expect(f.session.candidate?.id, f.b);
      await f.finish(f.b);
    });
  }
  testWidgets('Host fault preserves an unacknowledged last-used change', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.open(f.b);
    f.send(ConnectionAction.holdReply);
    await f.apply();
    await f.receive('held');
    expect(f.session.confirmationPending, isTrue);
    f.send(ConnectionAction.usbCounts);
    await f.receive((
      enumerations: 0,
      confirmations: 1,
      commits: 1,
      records: 0,
    ));
    f.runtime.reportHostFailure();
    f.runtime.shutdown().ignore();
    f.send(ConnectionAction.deliver);
    await f.ui.until(() => f.runtime.retirement.canReplace);
    f.blocked();
    final change = f.runtime.retirement.pendingWrites.single;
    expect(change.kind, WriteKind.lastUsed);
    expect(change.objectId, f.b.value);
    expect(f.runtime.retirement.writersSettled, isTrue);
    expect(f.runtime.retirement.commands.restricted, isFalse);
    await f.ui.unmount();
    await tester.runAsync(() async {
      final reader = await CoreStorage.open(dataDirectory: f.dir);
      try {
        expect((await reader.connections.lastUsed()).id, f.b);
        expect((await reader.history.query()).items, isEmpty);
      } finally {
        await reader.close();
      }
    });
  });
  testWidgets('A lost delete reply requires acknowledgment before departure', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.open(f.b);
    await f.select();
    f.send(ConnectionAction.holdReply);
    await f.mutate(delete: true);
    await f.receive('held');
    await tester.pump(f.runtime.deadline);
    await f.ui.until(() => f.editor.unknown);
    expect(f.editor.editing, isFalse);
    expect(f.editor.pending, isFalse);
    expect(f.runtime.retirement.pendingWrites, hasLength(1));
    expect(f.runtime.retirement.canReplace, isFalse);

    await f.ui.click(find.text('Diagnostics').first);
    await tester.pumpAndSettle();
    expect(find.text('Write result unknown'), findsOneWidget);
    await f.ui.click(find.text('Continue editing'));
    await tester.pumpAndSettle();
    final quit = f.ui.quit.requestQuit();
    await tester.pumpAndSettle();
    expect(find.text('Write result unknown'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
    await f.ui.click(find.text('Continue editing'));
    await tester.pumpAndSettle();
    expect(await quit, isFalse);

    await f.ui.click(find.text('Diagnostics').first);
    await tester.pumpAndSettle();
    await f.ui.click(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Start and record'), findsOneWidget);
    expect(f.editor.unknown, isTrue);
    expect(f.editor.locked, isTrue);
    expect(f.editor.needsDepartureDecision, isFalse);
    await f.finish(null);
  });

  testWidgets('A lost edit reply stays unknown until an independent reopen', (
    tester,
  ) async {
    final f = _Actions(tester);
    await f.start();
    await f.open(f.b);
    await f.select();
    f.send(ConnectionAction.holdReply);
    await f.mutate(delete: false);
    await f.receive('held');
    await tester.pump(f.runtime.deadline);
    await f.ui.until(() => f.editor.unknown);
    f.blocked();
    expect(f.editor.canSave, isFalse);
    expect(f.editor.notice, contains('unknown'));
    badMarkerCheck(f.editor.notice);
    expect(f.runtime.retirement.pendingWrites, hasLength(1));
    expect(f.runtime.retirement.canReplace, isFalse);
    await f.ui.unmount();
    await tester.runAsync(() async {
      final result = await f.runtime.shutdown();
      expect(result.canExit, isTrue);
      expect(f.runtime.retirement.canReplace, isTrue);
      expect(f.runtime.retirement.writersSettled, isTrue);
      expect(f.runtime.retirement.pendingWrites, hasLength(1));
      final db = await CoreStorage.open(dataDirectory: f.dir);
      try {
        expect((await db.connections.restore())?.content.name, 'Renamed');
        expect((await db.history.query()).items, isEmpty);
      } finally {
        await db.close();
      }
    });
  });
  for (final phase in ['restore', 'open', 'before commit', 'after commit']) {
    testWidgets('Manual withdrawal wins over late $phase replies', (
      tester,
    ) async {
      final f = _Actions(tester);
      await f.start(holdRestore: phase == 'restore');
      if (phase == 'open') {
        f.send(ConnectionAction.holdReply);
        await f.ui.tap('open', f.b);
      } else if (phase.endsWith('commit')) {
        await f.open(f.b);
        f.send(
          phase == 'before commit'
              ? ConnectionAction.holdCommit
              : ConnectionAction.holdReply,
        );
        await f.apply();
        if (phase == 'after commit') {
          // Leave the reply pending just inside the request deadline.
          await tester.pump(
            f.runtime.deadline - const Duration(milliseconds: 1),
          );
        }
      }
      await f.receive(phase == 'before commit' ? 'waiting' : 'held');
      await f.ui.click(find.byKey(const ValueKey('use-manual')));
      expect(f.session.phase, ConnectionPhase.manual);
      f.send(
        phase == 'before commit'
            ? ConnectionAction.proceed
            : ConnectionAction.deliver,
      );
      await f.idle();
      expect(f.session.phase, ConnectionPhase.manual);
      f.blocked();
      await f.finish(phase == 'after commit' ? f.b : f.a);
    });
  }

  for (final record in [false, true]) {
    for (final delete in [false, true]) {
      testWidgets(
        'Admitted task keeps its target, record=$record delete=$delete',
        (tester) async {
          final f = _Actions(tester);
          await f.start();
          await f.open(f.b);
          await f.select();
          final target = f.session.target!;
          expect(f.session.source!.id, f.b);
          f.send(ConnectionAction.holdOpen);
          if (record) {
            await f.ui.click(find.text('Diagnostics').first);
            await tester.runAsync(() async {
              final params = await f.runtime.resolveParameters(
                diagnosticRequest(),
              );
              final profile = await f.runtime.saveProfile(
                ProfileContent(name: 'Preset', parameters: params.parameters),
                session: 1,
              );
              await f.ui.quit.diagnostics.select(profile.id.value);
            });
            f.ui.quit.diagnostics.mode = ContentMode.hex;
            f.ui.quit.diagnostics.content.text = '0080ff';
            await tester.pump();
            await f.ui.click(find.text('Start and record'));
          } else {
            await f.ui.click(find.text('Check device'));
          }
          await f.receive(target);
          int? attempt() => record
              ? f.runtime.snapshot.operation?.attemptId
              : f.runtime.snapshot.deviceCheck?.id;
          await f.ui.until(() => attempt() != null);
          final captured = attempt();
          if (record) await f.ui.click(find.text('Device').first);
          await f.idle();
          await f.mutate(delete: delete);
          f.blocked();
          await f.idle();
          f.blocked();
          expect(f.session.candidate?.id, delete ? null : f.b);
          expect(attempt(), captured);
          f.send(ConnectionAction.usbCounts);
          await f.receive((
            enumerations: 0,
            confirmations: 1,
            commits: 1,
            records: record ? 1 : 0,
          ));
          expect(
            record
                ? f.ui.quit.diagnostics.attemptTarget
                : f.runtime.snapshot.deviceCheck!.target,
            target,
          );
          f.send(ConnectionAction.proceed);
          // The Worker can publish completion before it settles the lease.
          await f.ui.until(() {
            final snapshot = f.runtime.snapshot;
            if (snapshot.gate == DeviceGateState.occupied) return false;
            return record
                ? snapshot.operation?.done == true
                : snapshot.deviceCheck?.settled == true;
          });
          expect(attempt(), captured);
          expect(f.runtime.snapshot.gate, DeviceGateState.free);
          expect(
            record
                ? f.runtime.snapshot.operation!.resourcesReleased
                : f.runtime.snapshot.deviceCheck!.gateReleased,
            isTrue,
          );
          f.blocked();
          await f.finish(
            delete ? null : f.b,
            opened: true,
            runs: record ? 1 : 0,
          );
        },
      );
    }
  }
}

void badMarkerCheck(String? message) {
  expect(message, isNotNull);
  expect(
    ['PRIVATE-25', 'Secret.Invalid', 'private-path'].any(message!.contains),
    isFalse,
    reason: 'Unexpected private value in the editor notice.',
  );
}
