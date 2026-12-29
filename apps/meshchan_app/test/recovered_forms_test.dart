import 'dart:io';
import 'dart:isolate';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/profiles/editor.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/write_review.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_app/runtime/recovery.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show CompanionTransportKind;

import '../tool/profile_fixture.dart';

enum _Trial {
  preset,
  beforeCommit,
  create,
  conflict,
  delete,
  settings,
  restore,
  cleanRestore,
  connection,
  newConnection,
  deleteConnection,
  confirm,
}

// Drop either the dispatched request or only the production dispatcher's
// post-commit reply. Shutdown and owner release always go through Core.
void Function(WorkerBootstrap) _entry(
  SendPort seen,
  bool before, {
  bool failLookup = false,
}) => (bootstrap) {
  final port = ReceivePort();
  int? write;
  final worker = WorkerDispatcher(
    bootstrap,
    send: (event) {
      if (event is RequestReply && event.id == write) {
        seen.send(event.error == null);
        return;
      }
      bootstrap.events.send(event);
    },
    finish: port.close,
  );
  port.listen((event) {
    if (failLookup &&
        event is RequestEnvelope &&
        (event.request is ReadProfile || event.request is ReadConnection)) {
      bootstrap.events.send(
        RequestReply(
          bootstrap.generation,
          event.id,
          error: const RuntimeFault(core: CoreErrorCode.storageReadFailed),
        ),
      );
      return;
    }
    if (event is RequestEnvelope &&
        switch (event.request) {
          WriteProfile() ||
          DeleteProfile() ||
          WriteSettings() ||
          RestoreSettings() ||
          WriteConnection() ||
          DeleteConnection() ||
          ConfirmConnection() => true,
          _ => false,
        }) {
      write = event.id;
      if (before) {
        seen.send(true);
        return;
      }
    }
    worker.receive(event);
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};

Future<LeaveChoice> _discard({required bool unknown}) async =>
    LeaveChoice.discard;

void main() {
  test('A later TCP confirmation leaves the missing pointer observation historical', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final seed = await CoreStorage.open(dataDirectory: dir);
    final row = await seed.connections.save(
      TcpConnectionContent(name: 'A', host: 'localhost', port: 1),
    );
    await seed.close();
    final seen = ReceivePort();
    addTearDown(seen.close);
    final first = RuntimeController(
      resolveDirectory: () async => dir.path,
      entry: _entry(seen.sendPort, true),
    );
    final old = DraftQuitCoordinator(first);
    final session = RuntimeRecovery(
      first,
      old,
      permitted: () => true,
      create: (prior) => RuntimeController(
        resolveDirectory: () async => dir.path,
        expectedIdentity: prior.storeIdentity,
        inheritedCommands: prior.retirement.commands,
      ),
    );
    addTearDown(() async {
      await session.owner.shutdown();
      for (final docs in {old, session.documents}) {
        docs.disposeEditors();
      }
    });
    await first.start();
    await first.connections.read(row.id);
    final lost = expectLater(
      first.connections.confirmTcp(),
      throwsA(isA<RuntimeFault>()),
    );
    await seen.first;
    first.reportHostFailure();
    await lost;
    await first.shutdown();
    final request = first.retirement.pendingWrites.single.request;
    expect(await session.recover(first.generation), isTrue);
    final next = session.owner.connections;
    expect((await next.lastUsed()).id, isNull);
    await next.read(row.id);
    await next.confirmTcp();
    expect((await next.lastUsed()).id, row.id);
    expect(
      session.pointerReviews.values.single,
      'At recovery for generation ${first.generation}, request $request, no last-used reference was stored.',
    );
    expect(await session.requestQuit(), isTrue);
  });

  for (final preset in [true, false]) {
    test(
      'Retry a failed identity read after losing the ${preset ? "preset" : "connection"} receipt',
      () async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final seed = await CoreStorage.open(dataDirectory: dir);
        final profile = await seed.profiles.save(
          fixtureProfile(DiagnosticOperation.ping),
        );
        final row = await seed.connections.save(
          TcpConnectionContent(name: 'A', host: 'localhost', port: 1),
        );
        await seed.close();
        final seen = ReceivePort();
        addTearDown(seen.close);
        final first = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: _entry(seen.sendPort, false),
        );
        final old = DraftQuitCoordinator(first);
        var attempts = 0;
        final session = RuntimeRecovery(
          first,
          old,
          permitted: () => true,
          create: (prior) => RuntimeController(
            resolveDirectory: () async => dir.path,
            expectedIdentity: prior.storeIdentity,
            inheritedCommands: prior.retirement.commands,
            entry: _entry(seen.sendPort, false, failLookup: ++attempts == 1),
          ),
        );
        addTearDown(() async {
          await session.owner.shutdown();
          for (final docs in {old, session.documents}) {
            docs.disposeEditors();
          }
        });
        await first.start();
        final editor = old.device.connectionEditor;
        if (preset) {
          await old.profiles.select(profile.id.value, _discard);
        } else {
          editor.begin(CompanionTransportKind.tcp, row: row);
        }
        final name = preset ? old.profiles.name : editor.name;
        name.text = 'B';
        final writing = preset ? old.profiles.save() : editor.save();
        name.text = 'C';
        expect(await seen.first, true);
        first.reportHostFailure();
        await writing;
        await first.shutdown();
        final write = first.retirement.pendingWrites.single;
        expect(await session.recover(first.generation), isFalse);
        expect(
          session.failure,
          contains(preset ? 'Checking presets' : 'Checking saved connections'),
        );
        expect(session.documents, same(old));
        expect(name.text, 'C');
        expect(session.canRecover, isTrue);
        expect(session.owner.openPortCount, 0);
        expect(attempts, 1);
        name.text = 'D  ';
        expect(await session.recover(session.owner.generation), isTrue);
        expect(attempts, 2);
        final p = session.documents.profiles;
        final c = session.documents.device.connectionEditor;
        expect(preset ? p.reviewSource : c.reviewSource, (
          generation: first.generation,
          write: write,
        ));
        expect(preset ? p.baseline!.name : c.baseline!.content.name, 'B');
        expect(preset ? p.name.text : c.name.text, 'D  ');
        expect(preset ? p.unknown : c.unknown, isFalse);
        expect(preset ? p.dirty : c.dirty, isTrue);
        expect(session.owner.connections.target, isNull);
      },
    );
  }

  for (final preset in [false, true]) {
    test(
      'Lost ${preset ? "delete" : "restore"} after a verified save retains the second write for review',
      () async {
        final dir = Directory.systemTemp.createTempSync('meshchan-repeat-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final seed = await CoreStorage.open(dataDirectory: dir);
        final row = await seed.profiles.save(
          fixtureProfile(DiagnosticOperation.ping),
        );
        await seed.settings.save(
          AppSettings(defaultProfileId: row.id, diagnosticHistoryLimit: 700),
        );
        await seed.close();

        Future<ProfilesEditor> open([ReceivePort? seen]) async {
          final runtime = RuntimeController(
            resolveDirectory: () async => dir.path,
            entry: seen == null
                ? runtimeWorkerEntry
                : _entry(seen.sendPort, false),
          );
          addTearDown(runtime.shutdown);
          await runtime.start();
          final editor = ProfilesEditor(runtime, invalidatePreview: () {});
          addTearDown(editor.dispose);
          return editor;
        }

        Future<void> lose(
          ProfilesEditor editor,
          ReceivePort seen,
          Future<bool> writing,
        ) async {
          expect(await seen.first, isTrue);
          final runtime = editor.runtime as RuntimeController;
          runtime.reportHostFailure();
          expect(await writing, isFalse);
          expect((await runtime.shutdown()).canExit, isTrue);
          expect(editor.unknown, isTrue);
        }

        final first = ReceivePort(), second = ReceivePort();
        addTearDown(first.close);
        addTearDown(second.close);
        final a = await open(first);
        if (preset) {
          await a.select(row.id.value, _discard);
          a.name.text = 'B';
        } else {
          await a.openSettings(_discard);
          a.history.text = '357';
        }
        await lose(a, first, a.save());
        final b = await open(second);
        await b.recoverFrom(a);
        expect(b.review, contains('match'));
        expect(b.unknown, isFalse);
        await lose(b, second, preset ? b.delete() : b.restore());
        expect(await b.leave(_discard), isTrue);
        final c = await open();
        await c.recoverFrom(b);
        expect(
          c.reviewSource?.generation,
          (b.runtime as RuntimeController).generation,
        );
        if (preset) {
          expect(c.review, contains('delete receipt'));
          expect(c.storedProfile, isNull);
          expect(c.storedSettings!.defaultProfileId, isNull);
        } else {
          expect(c.review, contains('match'));
          expect(c.history.text, '1000');
          expect(c.defaultId.text, isEmpty);
          expect(c.needsDecision, isFalse);
        }
      },
    );
  }

  for (final (trial, discard) in [
    for (final t in _Trial.values) (t, false),
    (_Trial.preset, true),
    (_Trial.settings, true),
    (_Trial.restore, true),
    (_Trial.newConnection, true),
  ]) {
    test(
      'Real storage preserves forms after lost ${trial.name} receipt, discard=$discard',
      () async {
        final dir = Directory.systemTemp.createTempSync('meshchan-forms-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final seed = await CoreStorage.open(dataDirectory: dir);
        final preset = await seed.profiles.save(
          fixtureProfile(DiagnosticOperation.ping),
        );
        await seed.settings.save(
          AppSettings(defaultProfileId: preset.id, diagnosticHistoryLimit: 700),
        );
        final saved = await seed.connections.save(
          TcpConnectionContent(name: 'A', host: 'localhost', port: 1),
        );
        await seed.close();
        final seen = ReceivePort();
        addTearDown(seen.close);
        final old = RuntimeController(
          resolveDirectory: () async => dir.path,
          entry: _entry(seen.sendPort, trial == _Trial.beforeCommit),
        );
        addTearDown(old.shutdown);
        await old.start();
        final source = DraftQuitCoordinator(old);
        addTearDown(source.disposeEditors);
        final profiles = source.profiles;
        final device = source.device;
        final connection = device.connectionEditor;
        source.preview.form.explicit.add(ParameterField.path);
        source.preview.form.inputs[ParameterField.path]!.text = '0x';
        device.host.text = 'localhost';
        device.port.text = '1234';
        device.selectMode(DeviceConnectionMode.tcp);
        final Future<void> writing;
        switch (trial) {
          case _Trial.cleanRestore:
            await profiles.openSettings(_discard);
            expect(profiles.dirty, isFalse);
            writing = profiles.restore();
          case _Trial.settings || _Trial.restore:
            await profiles.openSettings(_discard);
            profiles.history.text = '357';
            writing = trial == _Trial.restore
                ? profiles.restore()
                : profiles.save();
            profiles.history.text = '7x';
          case _Trial.confirm:
            await old.connections.read(saved.id);
            writing = old.connections.confirmTcp().catchError((Object error) {
              expect(error, isA<RuntimeFault>());
            });
          case _Trial.connection || _Trial.newConnection:
            connection.begin(
              CompanionTransportKind.tcp,
              row: trial == _Trial.connection ? saved : null,
            );
            connection.name.text = 'B';
            connection.host.text = 'localhost';
            connection.port.text = '2';
            writing = connection.save();
            connection.port.text = '12x';
          case _Trial.deleteConnection:
            await connection.refresh();
            writing = connection.delete(
              old.connections.page!.items.single,
              () async => true,
            );
          default:
            if (trial == _Trial.create) {
              await profiles.newProfile(_discard);
              profiles.form.load(preset.parameters);
            } else {
              await profiles.select(preset.id.value, _discard);
            }
            profiles.name.text = 'B';
            writing = trial == _Trial.delete
                ? profiles.delete()
                : profiles.save();
            profiles.name.text = 'C';
        }
        expect(await seen.first, true);
        old.reportHostFailure();
        await writing;
        expect((await old.shutdown()).canExit, true);
        expect(old.retirement.canReplace, true);
        if (discard) {
          if (trial == _Trial.newConnection) {
            expect(
              await source.leaveCurrent(_discard, draftVisible: false),
              isTrue,
            );
            expect(connection.editing, isFalse);
          } else {
            expect(await profiles.leave(_discard), isTrue);
          }
        }
        final write = old.retirement.pendingWrites.single;
        final next = RuntimeController(resolveDirectory: () async => dir.path);
        addTearDown(next.shutdown);
        await next.start();
        if (trial == _Trial.conflict) {
          await next.saveProfile(
            fixtureProfile(DiagnosticOperation.ping, name: 'D'),
            id: preset.id.value,
            session: 8,
          );
        }
        final target = DraftQuitCoordinator(next);
        addTearDown(target.disposeEditors);
        await next.connections.restore();
        final editor = target.profiles;
        await editor.recoverFrom(profiles);
        editor.captureFrom(profiles);
        if (discard) expect(editor.needsDecision, isFalse);
        await target.device.recoverFrom(device);
        target.preview.captureFrom(source.preview);
        expect(target.preview.form.explicit, contains(ParameterField.path));
        expect(target.preview.form.inputs[ParameterField.path]!.text, '0x');
        expect(target.device.selectedTarget, isNull);
        final recovered = target.device.connectionEditor;
        if (write.kind == WriteKind.connection) {
          expect(recovered.reviewSource, (
            generation: old.generation,
            write: write,
          ));
        } else if (trial != _Trial.confirm) {
          expect(editor.reviewSource, (
            generation: old.generation,
            write: write,
          ));
        }
        switch (trial) {
          case _Trial.cleanRestore:
            expect(editor.settings!.diagnosticHistoryLimit, 1000);
            expect(editor.history.text, '1000');
            expect(editor.defaultId.text, isEmpty);
            expect(editor.needsDecision, isFalse);
            // A real edit between verification and publication wins.
            profiles.history.text = '92';
            profiles.history.text = '700';
            editor.captureFrom(profiles);
            expect(editor.history.text, '700');
            expect(editor.dirty, isTrue);
          case _Trial.settings || _Trial.restore:
            expect(
              editor.history.text,
              discard ? '${editor.settings!.diagnosticHistoryLimit}' : '7x',
            );
            expect(
              editor.settings!.diagnosticHistoryLimit,
              trial == _Trial.restore ? 1000 : 357,
            );
            expect(
              editor.settings!.defaultProfileId,
              trial == _Trial.restore ? null : preset.id,
            );
            expect(editor.dirty, !discard);
          case _Trial.delete:
            expect(editor.storedSettings!.defaultProfileId, isNull);
            expect(editor.items, isEmpty);
            expect(editor.unknown, true);
            expect(await editor.save(), false);
          case _Trial.create:
            expect(editor.baseline, isNull);
            expect(await editor.save(), false);
            expect(editor.items, hasLength(2));
          case _Trial.conflict:
            expect(editor.name.text, 'C');
            expect(await editor.save(), false);
            expect(editor.storedProfile!.name, 'D');
            editor.resolveReview(ReviewChoice.useStored);
            expect(editor.name.text, 'D');
            expect(editor.dirty, false);
          case _Trial.preset || _Trial.beforeCommit:
            expect(
              editor.baseline!.name,
              trial == _Trial.beforeCommit ? preset.name : 'B',
            );
            expect(editor.name.text, discard ? 'B' : 'C');
            const value = TextEditingValue(
              text: '中文 \n',
              selection: TextSelection.collapsed(offset: 2),
              composing: TextRange(start: 0, end: 2),
            );
            profiles.name.value = value;
            editor.captureFrom(profiles);
            expect(editor.name.value, value);
            expect(editor.dirty, true);
            expect(await editor.save(), false);
          case _Trial.confirm:
            expect(next.connections.phase, ConnectionPhase.pending);
            expect((await next.connections.lastUsed()).id, saved.id);
          case _Trial.connection || _Trial.newConnection:
            if (trial == _Trial.newConnection) {
              expect(recovered.needsDepartureDecision, !discard);
            }
            if (discard) {
              expect(
                await target.leaveCurrent(
                  ({required unknown}) async =>
                      fail('Already acknowledged the connection warning'),
                ),
                isTrue,
              );
              expect(recovered.review, contains('No connection ID'));
              expect(recovered.available, isFalse);
              expect(next.connections.page!.items, hasLength(2));
            }
            expect(recovered.port.text, '12x');
            expect(recovered.unknown, trial == _Trial.newConnection);
            expect(
              recovered.baseline?.content.name,
              trial == _Trial.newConnection ? null : 'B',
            );
            expect(next.connections.phase, ConnectionPhase.manual);
            target.device.confirmManualTcp();
            expect(target.device.selectedTarget, isNotNull);
          case _Trial.deleteConnection:
            expect(next.connections.page!.items, isEmpty);
            expect(recovered.review, contains('absent'));
        }
        expect(next.retirement.pendingWrites, isEmpty);
        expect((await next.shutdown()).canExit, true);
      },
    );
  }
}
