import 'dart:async';
import 'dart:io';

import 'package:meshchan_app/runtime/recovery.dart';

import 'dart:isolate';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';

import 'support/connection_ui.dart';

void main() {
  test(
    'observation failure after commit retains the draft for review',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'meshchan-draft-observation-',
      );
      final observer = ReceivePort();
      final runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: _holdSave(observer.sendPort, failObservation: true),
      );
      addTearDown(() async {
        observer.close();
        if (runtime.openPortCount != 0) await runtime.shutdown();
        if (runtime.retirement.canReplace) dir.deleteSync(recursive: true);
      });
      await runtime.start();
      final seed = await runtime.saveDraft(title: 'Example', body: 'original');
      expect(runtime.retirement.pendingWrites, isEmpty);
      await expectLater(
        runtime.saveDraft(
          id: seed.id,
          expectedRevision: seed.revision,
          title: seed.title,
          body: 'updated',
        ),
        throwsA(
          isA<RuntimeFault>().having(
            (e) => e.host,
            'host',
            CoordinationFault.observationFailed,
          ),
        ),
      );
      expect((await runtime.shutdown()).canExit, isTrue);
      final write = runtime.retirement.pendingWrites.single;
      expect(write.kind, WriteKind.draft);
      expect(write.objectId, seed.id);
      expect(write.revision, seed.revision);
      final reader = await CoreStorage.open(dataDirectory: dir);
      try {
        final saved = await reader.drafts.read(LocalId(seed.id));
        expect(saved.revision, seed.revision + 1);
        expect(saved.body == 'updated', isTrue);
      } finally {
        await reader.close();
      }
    },
  );

  for (final discard in [false, true]) {
    testWidgets(
      discard
          ? 'Discard before recovery keeps the committed draft through Quit'
          : 'Lost Save reply retains the edit through real owner retirement',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync(
          'meshchan-draft-fault-',
        );
        late final ReceivePort observation;
        final events = <Object?>[];
        late final RuntimeController runtime;
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          observation = ReceivePort();
          observation.listen(events.add);
          runtime = RuntimeController(
            resolveDirectory: () async => dir.path,
            entry: _holdSave(observation.sendPort),
          );
          await runtime.start();
        });
        final ui = ConnectionUi(tester, runtime);
        final editor = ui.quit.editor;
        final generations = [runtime];
        final startGate = Completer<void>();
        final recovery = RuntimeRecovery(
          runtime,
          ui.quit,
          permitted: () => true,
          create: (prior) {
            final next = RuntimeController(
              prepareForResources: () => startGate.future,
              resolveDirectory: () async => dir.path,
              expectedIdentity: prior.storeIdentity!,
              inheritedCommands: prior.retirement.commands,
            );
            generations.add(next);
            return next;
          },
        );
        await ui.until(() => events.isNotEmpty);
        final control = events.single as SendPort;
        addTearDown(() async {
          control.send(_Control.deliver);
          if (runtime.openPortCount != 0) await runtime.shutdown();
          observation.close();
          if (runtime.retirement.canReplace) dir.deleteSync(recursive: true);
        });
        final seed = (await tester.runAsync(
          () => runtime.saveDraft(title: 'Example', body: 'original'),
        ))!;
        await tester.pumpWidget(
          MeshchanApp(
            runtime: runtime,
            recovery: recovery,
            quitCoordinator: ui.quit,
            desktopCommands: ui.commands,
            probe: (_) => throw StateError('Unexpected probe'),
          ),
        );
        await ui.until(
          () => editor.items.isNotEmpty && runtime.pendingCount == 0,
        );
        await ui.click(find.byKey(ValueKey(seed.id)));
        await ui.until(() => editor.baseline != null);
        expect(editor.baseline!.revision, 1);
        const body = 'submitted\r\n';
        const local = 'newer edit';
        editor.body.text = body;
        final saving = editor.save();
        await ui.until(() => events.contains('committed'));
        editor.body.text = local;
        await tester.runAsync(() async {
          runtime.reportHostFailure();
          // The application observer owns fault retirement.
        });
        expect(ui.commands.canSave, isFalse);
        expect(runtime.retirement.canReplace, isFalse);
        await ui.until(() => events.contains('closed') && editor.unknown);
        expect(await saving, isFalse);
        expect(runtime.retirement.pendingWrites, hasLength(1));
        final review = runtime.retirement.pendingWrites.single;
        expect(review.kind, WriteKind.draft);
        expect(review.revision, 1);
        expect(review.objectId, seed.id);
        expect(runtime.retirement.canReplace, isFalse);
        for (final size in [const Size(1100, 850), const Size(800, 600)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          final status = find.textContaining(
            'Pending writes need verification.',
          );
          expect(status.hitTestable(), findsOneWidget);
          expect(
            tester.getBottomLeft(status).dy,
            lessThan(tester.getTopLeft(find.text('New')).dy),
          );
          expect(find.text('Save/delete result unknown'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        expect(await ui.commands.invoke('save'), isFalse);
        control.send(_Control.deliver);
        await ui.until(
          () => runtime.retirement.canReplace && events.length == 4,
        );
        expect(events.last, (
          opens: 1,
          updates: 1,
          shutdowns: 1,
          reports: 1,
          acks: 1,
          deviceRequests: 0,
        ));
        expect(
          find.textContaining('Local resources released.'),
          findsOneWidget,
        );
        expect(find.text('Storage ready'), findsNothing);
        expect(editor.baseline!.revision, 1);
        expect(editor.uncertainSave!.body == body, isTrue);
        expect(editor.body.text == local, isTrue);
        expect(editor.unknown, isTrue);
        expect(editor.dirty, isTrue);
        expect(runtime.retirement.pendingWrites, hasLength(1));
        expect(runtime.retirement.writersSettled, isTrue);
        expect(runtime.retirement.commands.restricted, isFalse);
        expect(runtime.pendingCount, 0);
        expect(runtime.openPortCount, 0);
        expect(generations, hasLength(1));
        if (discard) {
          await ui.click(find.text('Device').first);
          await tester.pumpAndSettle();
          await ui.click(find.text('Discard'));
          await tester.pumpAndSettle();
          expect(editor.body.text, 'original');
        }
        await ui.click(find.text('Recover runtime'));
        await ui.until(() => generations.length == 2);
        final one = recovery.recover(runtime.generation);
        expect(identical(one, recovery.recover(runtime.generation)), isTrue);
        expect(await recovery.requestQuit(), isFalse);
        const latest = '中文  \n';
        if (!discard) editor.body.text = latest;
        startGate.complete();
        await ui.until(() => !recovery.busy);
        expect(await one, isTrue, reason: recovery.failure);
        expect(generations, hasLength(2));
        expect(recovery.owner.openPortCount, 3);
        expect(recovery.owner.snapshot.owner, OwnerFact.held);
        expect(recovery.documents.history.page!.items, isEmpty);
        expect(recovery.owner.connections.phase, ConnectionPhase.manual);
        final recovered = recovery.documents.editor;
        expect(recovered.baseline!.revision, 2);
        expect(recovered.baseline!.body == body, isTrue);
        if (discard) {
          expect(recovered.body.text, body);
          expect(recovered.needsDecision, isFalse);
        } else {
          expect(recovered.body.text == latest, isTrue);
          expect(recovered.dirty, isTrue);
          expect(recovered.unknown, isFalse);
          expect(ui.commands.canSave, isTrue);
          expect(await recovery.recover(runtime.generation), isFalse);
          final save = ui.commands.invoke('save');
          await ui.until(() => recovered.baseline?.revision == 3);
          expect(await save, isTrue);
          final second = recovery.owner;
          second.reportHostFailure();
          await ui.until(() => recovery.canRecover);
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !recovery.busy);
          expect(generations, hasLength(3));
          expect(second.openPortCount, 0);
          expect(recovery.documents.editor.baseline?.revision, 3);
          expect(recovery.documents.editor.body.text == latest, isTrue);
        }
        final exiting = recovery.requestQuit();
        expect(identical(exiting, recovery.requestQuit()), isTrue);
        await ui.until(() => recovery.owner.openPortCount == 0);
        expect(await exiting, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        recovery.documents.disposeEditors();
        ui.commands.dispose();
        await tester.runAsync(() async {
          final reader = await CoreStorage.open(dataDirectory: dir);
          try {
            final saved = await reader.drafts.read(LocalId(seed.id));
            expect(saved.revision, discard ? 2 : 3);
            expect(saved.body, discard ? body : latest);
            expect((await reader.history.query()).items, isEmpty);
          } finally {
            await reader.close();
          }
        });
      },
    );
  }

  test('product CRUD uses one real worker, revisions, cursor, scoped quit save and drain', () async {
    final dir = Directory.systemTemp.createTempSync('meshchan-draft-worker-');
    final runtime = RuntimeController(resolveDirectory: () async => dir.path);
    await runtime.start();
    expect(runtime.fixtureWrites, false);
    final a = await runtime.saveDraft(
      title: ' \n中文\r\n🙂 ',
      body: ' A\rB\nC\r\n e\u0301 �',
    );
    final b = await runtime.saveDraft(title: '', body: '');
    expect(a.revision, 1);
    expect(a.createdAt, a.updatedAt);
    expect(a.createdAt.isUtc, true);
    expect(a.bodyUtf8Bytes, DraftContent(body: a.body).bodyUtf8ByteLength);
    final read = await runtime.readDraft(a.id);
    expect(read.title, a.title);
    expect(read.body, a.body);
    expect(
      read.createdAt.microsecondsSinceEpoch,
      a.createdAt.microsecondsSinceEpoch,
    );
    final noOp = await runtime.saveDraft(
      id: a.id,
      expectedRevision: 1,
      title: a.title,
      body: a.body,
    );
    expect(noOp.revision, 1);
    expect(noOp.updatedAt, a.updatedAt);
    final changed = await runtime.saveDraft(
      id: a.id,
      expectedRevision: 1,
      title: a.title,
      body: '${a.body}Changed',
    );
    expect(changed.revision, 2);
    expect(changed.createdAt, a.createdAt);
    Future<void> code(Future<Object?> action, CoreErrorCode code) =>
        expectLater(
          action,
          throwsA(isA<RuntimeFault>().having((e) => e.core, 'core code', code)),
        );
    await code(
      runtime.saveDraft(
        id: a.id,
        expectedRevision: 1,
        title: changed.title,
        body: changed.body,
      ),
      CoreErrorCode.conflict,
    );
    await code(
      runtime.deleteDraft(a.id, expectedRevision: 1),
      CoreErrorCode.conflict,
    );
    await code(
      runtime.saveDraft(title: '', body: String.fromCharCode(0xd800)),
      CoreErrorCode.invalidInput,
    );
    for (final size in [0, 51]) {
      await code(runtime.listDrafts(size: size), CoreErrorCode.invalidInput);
    }
    final page = await runtime.listDrafts(size: 1);
    expect(page.items.length, 1);
    expect(page.nextCursor, isNotNull);
    expect(page.nextCursor!.id, page.items.last.id);
    expect(page.nextCursor!.updatedAt, page.items.last.updatedAt);
    final next = await runtime.listDrafts(size: 1, after: page.nextCursor);
    expect({page.items.single.id, next.items.single.id}, {a.id, b.id});
    expect(next.nextCursor, null);
    final permit = await runtime.beginDraftDecision(7, targetId: a.id);
    await expectLater(
      runtime.saveDraft(title: 'ordinary', body: ''),
      throwsA(isA<RuntimeFault>()),
    );
    final finalSave = await runtime.saveDraft(
      id: a.id,
      expectedRevision: 2,
      title: a.title,
      body: changed.body,
      decision: permit,
      session: 7,
    );
    expect(finalSave.revision, 2);
    await expectLater(
      runtime.saveDraft(
        id: a.id,
        expectedRevision: 2,
        title: '',
        body: '',
        decision: permit,
        session: 7,
      ),
      throwsA(isA<RuntimeFault>()),
    );
    await runtime.endDraftDecision(permit);
    expect(await runtime.deleteDraft(b.id, expectedRevision: 1), b.id);
    await code(runtime.readDraft(b.id), CoreErrorCode.notFound);
    await code(
      runtime.deleteDraft(b.id, expectedRevision: 1),
      CoreErrorCode.notFound,
    );
    await expectLater(
      CoreStorage.open(dataDirectory: dir),
      throwsA(isA<CoreException>()),
    );
    final accepted = runtime.saveDraft(
      id: a.id,
      expectedRevision: 2,
      title: a.title,
      body: 'last',
    );
    final close = runtime.shutdown();
    expect((await accepted).revision, 3);
    expect((await close).canExit, true);
    expect(runtime.pendingCount, 0);
    expect(runtime.openPortCount, 0);
    final reopened = RuntimeController(resolveDirectory: () async => dir.path);
    await reopened.start();
    expect((await reopened.readDraft(a.id)).body, 'last');
    expect((await reopened.listDrafts()).items.length, 1);
    expect((await reopened.shutdown()).canExit, true);
    dir.deleteSync(recursive: true);
  });
}

enum _Control { deliver }

// Hold only the committed update and final receipt. The dispatcher owns all
// actual storage work, including close. A late duplicated reply cannot resolve
// the editor's uncertainty after the host has lost observation.
void Function(WorkerBootstrap) _holdSave(
  SendPort observer, {
  bool failObservation = false,
}) => (bootstrap) {
  final port = ReceivePort();
  int? update;
  RequestReply? reply;
  ReleaseReport? report;
  var deliver = failObservation;
  var opens = 0,
      updates = 0,
      shutdowns = 0,
      reports = 0,
      acks = 0,
      deviceRequests = 0;
  final worker = WorkerDispatcher(
    bootstrap,
    openStorage: (dir) {
      opens++;
      return CoreStorage.open(dataDirectory: dir);
    },
    send: (event) {
      if (event is RequestReply &&
          event.id == update &&
          event.value is DraftValue) {
        if (failObservation) {
          bootstrap.events.send(
            RequestReply(
              bootstrap.generation,
              event.id,
              error: RuntimeFault.from(StateError('Lost update observation')),
            ),
          );
          return;
        }
        reply = event;
        observer.send('committed');
      } else if (event is ReleaseReport &&
          event.snapshot.storage == StorageState.closed) {
        reports++;
        observer.send('closed');
        if (deliver) {
          bootstrap.events.send(event);
        } else {
          report = event;
        }
      } else {
        bootstrap.events.send(event);
      }
    },
    finish: () {
      observer.send((
        opens: opens,
        updates: updates,
        shutdowns: shutdowns,
        reports: reports,
        acks: acks,
        deviceRequests: deviceRequests,
      ));
      port.close();
    },
  );
  port.listen((message) {
    if (message == _Control.deliver) {
      deliver = true;
      if (reply != null) {
        bootstrap.events.send(reply);
        bootstrap.events.send(reply);
      }
      if (report != null) bootstrap.events.send(report);
      return;
    }
    if (message is ReleaseAcknowledged) acks++;
    if (message is RequestEnvelope) {
      final request = message.request;
      if (request is WriteDraft && request.id != null) {
        updates++;
        update = message.id;
      }
      if (request is ShutdownRuntime) shutdowns++;
      if (request is DeviceStartRequest ||
          request is RefreshDevicePorts ||
          request is ReserveBleScan ||
          request is PrepareBleStart ||
          request is CommitBleStart) {
        deviceRequests++;
        throw StateError('Unexpected device request');
      }
    }
    worker.receive(message);
  });
  observer.send(port.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};
