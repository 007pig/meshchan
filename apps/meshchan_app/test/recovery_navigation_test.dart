import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/desktop/host_dispatch.dart';
import 'package:meshchan_app/drafts/editor.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/recovery.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show BleTarget;

import '../tool/profile_fixture.dart';
import '../tool/tcp_fixture.dart';
import 'support/connection_ui.dart';

void main() {
  for (final settingsFirst in [false, true]) {
    test(
      'Quit scopes each Save to its own document, settings first: $settingsFirst',
      () async {
        final dir = Directory.systemTemp.createTempSync();
        final runtime = RuntimeController(
          resolveDirectory: () async => dir.path,
        );
        final docs = DraftQuitCoordinator(runtime)
          ..auxiliaryActive = settingsFirst;
        addTearDown(() async {
          if (runtime.openPortCount != 0) await runtime.shutdown();
          docs.disposeEditors();
          if (runtime.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        });
        await runtime.start();
        Future<LeaveChoice> noPrompt({required bool unknown}) =>
            throw StateError('Unexpected prompt');
        await docs.editor.newDraft(noPrompt);
        docs.editor.body.text = 'Pending draft';
        await docs.profiles.openSettings(noPrompt);
        docs.profiles.history.text = '725';
        final prompts = <bool>[];
        docs.prompt = ({required unknown}) async {
          expect(unknown, isFalse);
          expect(docs.editor.deciding, isNot(docs.profiles.deciding));
          prompts.add(docs.profiles.deciding);
          return LeaveChoice.save;
        };
        final exit = docs.requestQuit();
        expect(docs.requestQuit(), same(exit));
        expect(await exit, isTrue);
        expect(prompts, [settingsFirst, !settingsFirst]);
        final reader = await CoreStorage.open(dataDirectory: dir);
        try {
          expect(
            (await reader.drafts.list()).items.single.body,
            'Pending draft',
          );
          expect((await reader.settings.read()).diagnosticHistoryLimit, 725);
        } finally {
          await reader.close();
        }
      },
    );
  }

  for (final settings in [false, true]) {
    testWidgets(
      'Offline preview returns to the recovered ${settings ? "settings" : "preset"} conflict',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync();
        final first = RuntimeController(resolveDirectory: () async => dir.path);
        final ui = ConnectionUi(tester, first);
        final session = RuntimeRecovery(
          first,
          ui.quit,
          permitted: () => true,
          create: (prior) => RuntimeController(
            resolveDirectory: () async => dir.path,
            expectedIdentity: prior.storeIdentity!,
            inheritedCommands: prior.retirement.commands,
          ),
        );
        try {
          final preset = (await tester.runAsync(() async {
            await first.start();
            return first.saveProfile(
              fixtureProfile(DiagnosticOperation.ping, name: 'Original'),
              session: 1,
            );
          }))!;
          await tester.pumpWidget(
            MeshchanApp(
              recovery: session,
              desktopCommands: ui.commands,
              probe: (_) => throw StateError('Unexpected probe'),
            ),
          );
          await ui.until(() => first.pendingCount == 0);
          await ui.click(find.text('Profiles and settings'));
          final original = ui.quit.profiles;
          await ui.until(() => original.items.isNotEmpty);
          if (settings) {
            await ui.click(find.text('Settings'));
            await ui.until(() => original.settings != null);
          } else {
            await ui.click(find.byKey(ValueKey(preset.id.value)));
            await ui.until(() => original.baseline != null);
          }
          await ui.click(find.text('Offline preview'));
          await ui.until(
            () =>
                find.text('Preview parameters').evaluate().isNotEmpty &&
                first.pendingCount == 0,
          );
          ui.quit.preview.content.text = 'Pending  ';
          first.reportHostFailure();
          await ui.until(() => session.canRecover);
          await tester.runAsync(() async {
            final other = await CoreStorage.open(dataDirectory: dir);
            try {
              if (settings) {
                await other.settings.save(
                  AppSettings(diagnosticHistoryLimit: 700),
                );
              } else {
                await other.profiles.delete(preset.id);
              }
            } finally {
              await other.close();
            }
          });
          await ui.click(find.text('Recover runtime'));
          await ui.until(() => !session.busy && session.owner != first);
          expect(session.failure, isNull);
          final current = session.documents.profiles;
          expect(current.unknown, isTrue);
          expect(session.documents.preview.content.text, 'Pending  ');
          expect(find.text('Review stored data'), findsOneWidget);
          expect(
            settings ? current.history.text : current.name.text,
            settings ? '1000' : 'Original',
          );
          await ui.click(find.text('Review stored data'));
          await tester.pumpAndSettle();
          await ui.click(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(current.unknown, isTrue);
          await ui.click(find.text('Review stored data'));
          await tester.pumpAndSettle();
          await ui.click(find.text('Discard local edits'));
          await tester.pumpAndSettle();
          expect(current.unknown, isFalse);
          if (settings) {
            expect(current.history.text, '700');
          } else {
            expect(current.hasDocument, isFalse);
          }
          final quit = session.requestQuit();
          await ui.until(() => session.owner.openPortCount == 0);
          expect(await quit, isTrue);
        } finally {
          if (session.owner.openPortCount != 0) {
            final closing = session.owner.shutdown();
            await ui.until(() => session.owner.openPortCount == 0);
            await closing;
          }
          await tester.pumpWidget(const SizedBox.shrink());
          session.documents.disposeEditors();
          ui.commands.dispose();
          if (session.owner.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        }
      },
    );
  }

  for (final (page, quitFromProfiles) in [
    ('History sheet', false),
    ('Device', false),
    ('Diagnostics', false),
    ('Device', true),
    ('Diagnostics', true),
  ]) {
    testWidgets(
      page == 'History sheet'
          ? 'Late native sheet dismissal enables explicit recovery and isolates reused Check IDs'
          : quitFromProfiles
          ? 'Quit from Profiles protects the hidden draft recovered on $page'
          : 'Return to Drafts after recovery from $page',
      (tester) async {
        final sheet = page == 'History sheet';
        final deleted = page == 'Diagnostics';
        tester.view.physicalSize = deleted
            ? const Size(800, 600)
            : const Size(1100, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync();
        final first = RuntimeController(resolveDirectory: () async => dir.path);
        final ui = ConnectionUi(tester, first);
        var creations = 0;
        final session = RuntimeRecovery(
          first,
          ui.quit,
          permitted: () => true,
          create: (prior) {
            creations++;
            return RuntimeController(
              resolveDirectory: () async => dir.path,
              expectedIdentity: prior.storeIdentity!,
              inheritedCommands: prior.retirement.commands,
            );
          },
        );
        try {
          final seed = (await tester.runAsync(() async {
            await first.start();
            return first.saveDraft(title: 'Draft', body: 'Original');
          }))!;
          await tester.pumpWidget(
            MeshchanApp(
              recovery: session,
              desktopCommands: ui.commands,
              probe: (_) => throw StateError('Unexpected probe'),
            ),
          );
          await ui.until(
            () => ui.quit.editor.items.isNotEmpty && first.pendingCount == 0,
          );
          await ui.click(find.byKey(ValueKey(seed.id)));
          await ui.until(() => ui.quit.editor.baseline != null);
          final host = HostPlatformDispatch(
            session.requestQuit,
            commands: ui.commands,
          );
          Future<void> changeSheet(int job, bool active) async {
            expect(
              await host.handle(
                MethodCall('nativeSheetChanged', {
                  'job': job,
                  'active': active,
                }),
              ),
              isTrue,
            );
            await tester.pump();
          }

          final stale = ui.commands.dispatch!;
          late final DeviceCheckKey oldCheck;
          final destination = sheet ? 'Diagnostics' : page;
          await ui.click(find.text(destination).first);
          await ui.until(
            () =>
                first.pendingCount == 0 &&
                find.byKey(const ValueKey('draft-body')).evaluate().isEmpty,
          );
          if (sheet) {
            await ui.click(find.text('History'));
            await ui.until(
              () => ui.quit.history.page != null && first.pendingCount == 0,
            );
            // There is no BLE broker here. Obtain a real handle without
            // dispatching a start that would fence every later generation.
            final refused = first.startDeviceCheck(
              BleTarget(selectionId: 'absent'),
              const DeviceCheckOptions(),
            );
            await expectLater(
              refused.accepted,
              throwsA(
                isA<RuntimeFault>().having(
                  (e) => e.host,
                  'host',
                  CoordinationFault.bleSelectionUnavailable,
                ),
              ),
            );
            oldCheck = refused.key;
            expect(first.commandHandoff.restricted, isFalse);
            await changeSheet(2, true);
          }
          first.reportHostFailure();
          await ui.until(() => session.canRecover);
          await tester.pumpAndSettle();
          final button = find.widgetWithText(FilledButton, 'Recover runtime');
          if (sheet) {
            expect(tester.widget<FilledButton>(button).onPressed, isNull);
            await changeSheet(1, false);
            expect(tester.widget<FilledButton>(button).onPressed, isNull);
            await changeSheet(2, false);
            expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
          } else {
            await tester.runAsync(() async {
              final other = await CoreStorage.open(dataDirectory: dir);
              try {
                final id = LocalId(seed.id);
                if (deleted) {
                  await other.drafts.delete(id, expectedRevision: 1);
                } else {
                  await other.drafts.update(
                    id,
                    const DraftContent(body: 'Changed'),
                    expectedRevision: 1,
                  );
                }
              } finally {
                await other.close();
              }
            });
          }
          expect(creations, 0);
          await ui.click(button);
          await ui.until(() => creations == 1 && !session.busy);
          expect(session.failure, isNull);
          final editor = session.documents.editor;
          expect(ui.commands.dispatch, isNotNull);
          expect(await stale('save'), isFalse);
          expect(await stale('settings'), isFalse);
          if (sheet) {
            final current = session.owner;
            expect(current.deviceIntentCount, 0);
            final listener = (await tester.runAsync(OwnedTcpLoopback.bind))!;
            try {
              final check = current.startDeviceCheck(
                listener.target,
                const DeviceCheckOptions(
                  requestSeconds: 30,
                  initializationSeconds: 45,
                ),
              );
              expect((oldCheck.id, check.id), (1, 1));
              expect(check.generation, isNot(oldCheck.generation));
              await ui.until(
                () =>
                    current.snapshot.deviceCheck?.lease != null &&
                    current.pendingCount == 0 &&
                    listener.peers.isNotEmpty &&
                    listener.peers.single.receivedFrames.isNotEmpty,
              );
              await check.accepted;
              final lease = current.snapshot.deviceCheck!.lease;
              final peer = AppTcpPeer(listener.peers.single);
              final document = editor.body.value;
              final pageBefore = session.page;
              await changeSheet(2, true);
              expect(ui.commands.sheetActive, isFalse);
              await changeSheet(3, true);
              expect(await stale('save'), isFalse);
              expect(await stale('settings'), isFalse);
              expect(await stale('cancelDialog'), isFalse);
              await changeSheet(2, false);
              await expectLater(
                current.cancelDeviceCheck(oldCheck),
                throwsA(
                  isA<RuntimeFault>().having(
                    (e) => e.host,
                    'host',
                    CoordinationFault.staleRequest,
                  ),
                ),
              );
              expect(ui.commands.activeSheetJob, 3);
              expect(ui.commands.canOpenSettings, isFalse);
              expect(ui.commands.canSave, isFalse);
              expect(editor.body.value, document);
              expect(session.page, pageBefore);
              expect(current.snapshot.deviceCheck!.lease, lease);
              expect(current.snapshot.deviceCheck!.cancelApplied, isFalse);
              await changeSheet(3, false);
              await tester.runAsync(() async {
                await peer.initialize();
                await peer.expectEof([0x16, 1]);
              });
              await ui.until(() => current.snapshot.deviceCheck!.gateReleased);
              final result = current.snapshot.deviceCheck!;
              expect(result.info, isNotNull);
              expect(result.cancelApplied, isFalse);
              expect(result.released, isTrue);
              expect(listener.peers, hasLength(1));
              expect(current.deviceIntentCount, 1);
            } finally {
              await tester.runAsync(listener.close);
            }
          }
          if (!sheet) {
            expect(editor.unknown, isTrue);
            if (quitFromProfiles) {
              await ui.click(find.text('Profiles and settings'));
              await ui.until(() => session.documents.auxiliaryActive);
              if (!deleted) {
                await ui.click(find.text('Settings'));
                await ui.until(
                  () => session.documents.profiles.settings != null,
                );
                await tester.enterText(
                  find.byKey(const ValueKey('history-limit')),
                  '900',
                );
              }
              final exit = host.handle(const MethodCall('requestQuit'));
              if (!deleted) {
                await ui.until(
                  () => find.text('Leave this editor?').evaluate().isNotEmpty,
                );
                await tester.pumpAndSettle();
                await ui.click(find.text('Save'));
              }
              await ui.until(
                () => editor.deciding || session.owner.openPortCount == 0,
              );
              expect(editor.deciding, isTrue);
              await tester.pumpAndSettle();
              expect(find.text('Unresolved draft changes'), findsOneWidget);
              await ui.click(find.text('Continue editing'));
              await ui.until(
                () => !session.quitting && session.owner.pendingCount == 0,
              );
              await tester.pumpAndSettle();
              expect(await exit, isFalse);
              expect(session.owner.ordinaryAdmissionOpen, isTrue);
              expect(editor.body.text, 'Original');
              if (!deleted) {
                expect(
                  session.documents.profiles.settings!.diagnosticHistoryLimit,
                  900,
                );
              }
            }
            await ui.click(find.text('Drafts').first);
            await tester.pumpAndSettle();
            expect(find.text('Write result unknown'), findsNothing);
            expect(editor.body.text, 'Original');
            expect(editor.unknown, isTrue);
            expect(session.documents.auxiliaryActive, isFalse);
            expect(editor.canOperate, isTrue);
            expect(ui.commands.canSave, isFalse);
            await ui.click(
              find.text(
                deleted
                    ? 'Prepare a new copy'
                    : 'Inspect stored revision 2 / Reload',
              ),
            );
            await tester.pumpAndSettle();
            expect(editor.confirming, isTrue);
            expect(await stale('cancelDialog'), isFalse);
            expect(ui.commands.canCancelDialog, isTrue);
            await ui.click(find.text('Cancel'));
            await tester.pumpAndSettle();
            expect(editor.unknown, isTrue);
            await ui.click(find.text(page).first);
            await tester.pumpAndSettle();
            expect(find.text('Write result unknown'), findsOneWidget);
            await ui.click(find.text('Discard'));
            await tester.pumpAndSettle();
          }
          expect(creations, 1);
          final quit = session.requestQuit();
          await ui.until(() => session.owner.openPortCount == 0);
          expect(await quit, isTrue);
        } finally {
          if (session.owner.openPortCount != 0) {
            final closing = session.owner.shutdown();
            await ui.until(() => session.owner.openPortCount == 0);
            await closing;
          }
          await tester.pumpWidget(const SizedBox.shrink());
          session.documents.disposeEditors();
          ui.commands.dispose();
          if (session.owner.retirement.canReplace) {
            dir.deleteSync(recursive: true);
          }
        }
      },
    );
  }
}
