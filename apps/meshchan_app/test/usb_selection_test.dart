import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../tool/diagnostic_fixture.dart';
import 'support/connection_ui.dart';
import 'support/connection_worker.dart';

final _confirm = find.byKey(const ValueKey('confirm-usb'));
Finder _manual(String path) => find.byKey(ValueKey('manual-usb-$path'));
final _target = UsbSerialTarget(portPath: fixturePath);

class _Usb {
  _Usb(this.tester);
  final WidgetTester tester;
  final dir = Directory.systemTemp.createTempSync('usb-selection-');
  final replies = <Object>[];
  late final events = ReceivePort();
  late final runtime = RuntimeController(
    resolveDirectory: () async => dir.path,
    entry: connectionWorker(events.sendPort),
  );
  late final ui = ConnectionUi(tester, runtime);
  late final device = ui.quit.device;
  late final diagnostics = ui.quit.diagnostics;
  late final session = runtime.connections;
  late final SendPort control;
  late final LocalId id;

  Future<void> start() async {
    await tester.runAsync(() async {
      events.listen((dynamic event) => replies.add(event as Object));
      await runtime.start();
      control = replies.removeAt(0) as SendPort;
      final row = await session.save(
        UsbConnectionContent(name: 'Bench', portPath: fixturePath),
      );
      id = row.id;
      final parameters = await runtime.resolveParameters(diagnosticRequest());
      final profile = await runtime.saveProfile(
        ProfileContent(name: 'Preset', parameters: parameters.parameters),
        session: 1,
      );
      await diagnostics.select(profile.id.value);
      diagnostics.mode = ContentMode.hex;
      diagnostics.content.text = '0080ff';
    });
    addTearDown(() async {
      control.send(ConnectionAction.proceed);
      if (runtime.openPortCount != 0) await runtime.shutdown();
      events.close();
      dir.deleteSync(recursive: true);
    });
    await ui.mount();
    await open();
    await counts(0, 0, pointer: null);
  }

  Future<void> open() async {
    await ui.tap('open', id);
    await ui.until(
      () =>
          session.candidate?.id == id &&
          session.phase == ConnectionPhase.pending,
    );
    await blocked();
  }

  Future<void> receive(Object expected) async {
    await ui.until(() => replies.isNotEmpty);
    expect(replies.removeAt(0), expected);
  }

  Future<void> refresh() async {
    await ui.click(find.text('Refresh'));
    await ui.until(() => !device.refreshing && device.canAccess);
    await blocked();
  }

  Future<void> select([String path = fixturePath]) async {
    await ui.click(_confirm);
    await ui.until(() => session.phase == ConnectionPhase.confirmed);
    expect(device.selectedTarget, UsbSerialTarget(portPath: path));
    expect(device.selectedSource?.id, id);
    expect(device.canCheck, isTrue);
    expect(diagnostics.canStart, isTrue);
  }

  Future<void> blocked() async {
    expect(device.selectedTarget, isNull);
    expect(device.selectedSource, isNull);
    expect(device.options, isNotNull);
    expect(device.canCheck, isFalse);
    expect(diagnostics.canStart, isFalse);
    await device.check();
    await diagnostics.startDiagnostic();
    expect(runtime.snapshot.deviceCheck, isNull);
    expect(runtime.snapshot.operation, isNull);
  }

  Future<void> counts(
    int lists,
    int writes, {
    required LocalId? pointer,
    int opens = 0,
    int runs = 0,
  }) async {
    await tester.runAsync(() async {
      expect((await session.lastUsed()).id, pointer);
      final history = await runtime.historyRequest(
        const QueryHistory(HistorySelection()),
      ) as HistoryPageValue;
      expect(history.page.items, hasLength(runs));
    });
    control.send(ConnectionAction.usbCounts);
    await receive((
      enumerations: lists,
      confirmations: writes,
      commits: writes,
      records: runs,
    ));
    control.send(ConnectionAction.counts);
    await receive([
      lists,
      opens,
      for (var i = 0; i < opens; i++) ...[1, 1],
    ]);
  }

  VoidCallback callback(Finder key) => tester
      .widget<TextButton>(
        find.descendant(of: key, matching: find.byType(TextButton)),
      )
      .onPressed!;

  Future<void> refuse(SavedSource old) async {
    final stale = throwsA(
      isA<RuntimeFault>().having(
        (e) => e.host,
        'host',
        CoordinationFault.staleRequest,
      ),
    );
    await expectLater(
      runtime.startDeviceCheck(_target, device.options!, source: old).accepted,
      stale,
    );
    await expectLater(
      runtime
          .startRecordedDiagnostic(_target, diagnosticRequest(), source: old)
          .accepted,
      stale,
    );
  }
}

void main() {
  testWidgets('USB-02 retains a confirmed fixture for passive restore', (
    tester,
  ) async {
    final f = _Usb(tester);
    await f.start();
    await f.refresh();
    await f.select();
    await f.counts(1, 1, pointer: f.id);
    await f.ui.close();
    await tester.runAsync(() async {
      final storage = await CoreStorage.open(dataDirectory: f.dir);
      try {
        expect((await storage.connections.restore())?.id, f.id);
        expect((await storage.history.query()).items, isEmpty);
      } finally {
        await storage.close();
      }
      // Only export a closed copy when preparing a separate guest run.
      final path = Platform.environment['MESHCHAN_USB_RESTORE_FIXTURE'];
      if (path == null) return;
      final output = Directory(path);
      expect(output.isAbsolute, isTrue);
      expect(await output.exists(), isFalse);
      await output.create();
      await for (final file in f.dir.list(followLinks: false)) {
        expect(file, isA<File>());
        await (file as File).copy('$path/${file.uri.pathSegments.last}');
      }
    });
  });

  testWidgets(
    'USB-09 requires a fresh click and commit for the same sole path',
    (tester) async {
      final f = _Usb(tester);
      await f.start();
      await f.refresh();
      final oldClick = f.callback(_confirm);
      await f.select();
      final old = f.device.selectedSource!;
      await f.counts(1, 1, pointer: f.id);

      f.control.send(ConnectionAction.holdPorts);
      await f.ui.click(find.text('Refresh'));
      expect(f.device.refreshing, isTrue);
      await f.blocked();
      await f.receive('held');
      await f.counts(2, 1, pointer: f.id);
      f.control.send(ConnectionAction.deliver);
      await f.ui.until(() => f.device.canAccess);
      expect(f.runtime.snapshot.gate, DeviceGateState.free);
      expect(f.device.ports.single.path, fixturePath);
      expect(_confirm, findsOneWidget);
      await f.refuse(old);
      oldClick();
      await tester.pump();
      expect(f.session.phase, ConnectionPhase.pending);
      await f.blocked();
      await f.counts(2, 1, pointer: f.id);

      f.control.send(ConnectionAction.holdReply);
      await f.ui.click(_confirm);
      await f.receive('held');
      expect(f.session.phase, ConnectionPhase.confirming);
      await f.blocked();
      await f.counts(2, 2, pointer: f.id);
      f.control.send(ConnectionAction.deliver);
      await f.ui.until(() => f.session.phase == ConnectionPhase.confirmed);
      final current = f.device.selectedSource!;
      expect(current.id, f.id);
      expect(current.generation, f.runtime.generation);
      expect(current.request, isNot(old.request));
      expect(f.device.selectedTarget, _target);
      await f.refuse(old);
      await f.counts(2, 2, pointer: f.id);

      for (final check in [false, true]) {
        f.control.send(ConnectionAction.holdStart);
        final start = check
            ? f.device.check()
            : f.diagnostics.startDiagnostic();
        await f.receive(current);
        f.control.send(ConnectionAction.forward);
        await f.ui.until(
          () => check
              ? f.device.checkAttempt?.settled == true
              : f.diagnostics.attempt?.done == true,
        );
        await start;
        expect(
          check
              ? f.device.checkAttempt?.info?.target
              : f.diagnostics.frozenTarget,
          _target,
        );
        await f.counts(2, 2, pointer: f.id, opens: check ? 2 : 1, runs: 1);
      }
      await f.ui.close();
    },
  );

  testWidgets(
    'USB-05 only the clicked alternate becomes manual until explicit edit and reuse',
    (tester) async {
      final f = _Usb(tester);
      await f.start();
      await f.refresh();
      await f.select();
      final old = f.device.selectedSource!;
      f.control.send(ConnectionAction.emptyPorts);
      await f.refresh();
      expect(find.textContaining('No available ports'), findsOneWidget);
      expect(_confirm, findsNothing);
      final alternate = fixturePath.toLowerCase();
      final trimmed = fixturePath.trim();
      f.control.send([alternate, trimmed, ' ', 'bad\x00port']);
      await f.refresh();
      expect(find.textContaining('Saved path missing'), findsOneWidget);
      expect(_confirm, findsNothing);
      expect(_manual(trimmed), findsOneWidget);
      expect(_manual(' '), findsNothing);
      expect(_manual('bad\x00port'), findsNothing);
      final oldAlternate = f.callback(_manual(alternate));
      await f.refresh();
      oldAlternate();
      await f.blocked();
      await f.ui.click(_manual(alternate));
      final manual = UsbSerialTarget(portPath: alternate);
      expect(f.device.selectedTarget, manual);
      expect(f.device.selectedSource, isNull);
      expect(f.device.canCheck, isTrue);
      expect(f.diagnostics.canStart, isTrue);
      f.device.select(trimmed);
      expect(f.device.selectedTarget, manual);
      await f.refuse(old);
      await f.counts(4, 1, pointer: f.id);

      await f.ui.tap('edit', f.id);
      expect(f.device.connectionEditor.path.text, fixturePath);
      await f.ui.enter('path', alternate);
      await f.ui.tap('save');
      await f.ui.until(
        () => f.session.page != null && f.runtime.pendingCount == 0,
      );
      expect(f.session.page!.items.single.id, f.id);
      await f.open();
      expect(
        (f.session.candidate!.content as UsbConnectionContent).portPath,
        alternate,
      );
      expect(_confirm, findsNothing);
      await f.refresh();
      await f.counts(5, 1, pointer: f.id);
      await f.select(alternate);
      expect(f.device.selectedSource, isNot(old));
      await f.counts(5, 2, pointer: f.id);
      await f.ui.close();
    },
  );

  testWidgets(
    'USB-06 failure disables old rows until a successful retry and click',
    (tester) async {
      final f = _Usb(tester);
      await f.start();
      await f.refresh();
      final oldClick = f.callback(_confirm);
      await f.select();
      f.control.send(ConnectionAction.failPorts);
      await f.refresh();
      expect(f.device.refreshFailure?.kind, 'enumerationFailed');
      expect(find.textContaining('refresh failed'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);
      expect(_confirm, findsNothing);
      oldClick();
      await f.blocked();
      await f.counts(2, 1, pointer: f.id);
      f.control.send([fixturePath]);
      await f.refresh();
      expect(f.device.refreshFailure, isNull);
      await f.select();
      await f.counts(3, 2, pointer: f.id);
      await f.ui.close();
    },
  );

  for (final fail in [true, false]) {
    testWidgets(
      'USB-07 reopening the same ID rejects late enumeration (failure=$fail) and replay',
      (tester) async {
        final f = _Usb(tester);
        await f.start();
        f.control.send(fail ? ConnectionAction.failPorts : ['other']);
        f.control.send(ConnectionAction.holdPorts);
        await f.ui.click(find.text('Refresh'));
        await f.receive('held');
        await tester.runAsync(() => f.session.read(f.id));
        f.control.send(ConnectionAction.deliver);
        await f.ui.until(() => !f.device.refreshing && f.device.canAccess);
        expect(f.device.ports, isEmpty);
        expect(f.device.refreshFailure, isNull);
        await f.blocked();
        f.control.send([fixturePath]);
        await f.refresh();
        await f.select();
        final source = f.device.selectedSource!;
        // Admission serializes refreshes. Replay the exact old worker envelope
        // after selection, then use a worker read as an ordering barrier.
        f.control.send(ConnectionAction.replayPorts);
        await f.counts(2, 1, pointer: f.id);
        expect(f.device.refreshing, isFalse);
        expect(f.device.stale, isFalse);
        expect(f.device.ports.single.path, fixturePath);
        expect(f.device.actionFailure, isNull);
        expect(f.device.refreshFailure, isNull);
        expect(f.session.failure, isNull);
        expect(f.device.selectedSource, source);
        expect(f.device.selectedTarget, _target);
        expect(find.text('Selected for this session'), findsWidgets);
        await f.ui.close();
      },
    );
  }

  testWidgets(
    'USB-04 deleting the selected path never restores another matching row',
    (tester) async {
      final f = _Usb(tester);
      await f.start();
      final other = await tester.runAsync(
        () => f.session.save(
          UsbConnectionContent(name: 'Spare', portPath: fixturePath),
        ),
      );
      await tester.runAsync(f.session.list);
      await tester.pump();
      await f.refresh();
      await f.select();
      await f.ui.tap('delete', f.id);
      await tester.pumpAndSettle();
      await f.ui.tap('confirm-delete');
      await f.ui.until(
        () => f.session.page?.items.length == 1 && f.runtime.pendingCount == 0,
      );
      await tester.pumpAndSettle();
      await f.blocked();
      await f.counts(1, 1, pointer: null);
      await f.ui.close();

      await tester.runAsync(() async {
        final reopened = RuntimeController(
          resolveDirectory: () async => f.dir.path,
        );
        try {
          await reopened.start();
          final session = reopened.connections;
          await session.restore();
          expect((await session.list()).items.single.id, other!.id);
          expect((await session.lastUsed()).id, isNull);
          expect(session.candidate, isNull);
          expect(session.target, isNull);
          expect(session.source, isNull);
        } finally {
          expect((await reopened.shutdown()).canExit, isTrue);
        }
      });
    },
  );

  testWidgets('Refresh withdraws a committed USB choice before its reply', (
    tester,
  ) async {
    final f = _Usb(tester);
    await f.start();
    await f.refresh();
    f.control.send(ConnectionAction.holdReply);
    await f.ui.click(_confirm);
    await f.receive('held');
    await f.counts(1, 1, pointer: f.id);
    await f.refresh();
    f.control.send(ConnectionAction.deliver);
    await f.ui.until(() => f.runtime.pendingCount == 0);
    await f.blocked();
    expect(f.session.phase, ConnectionPhase.pending);
    await f.counts(2, 1, pointer: f.id);
    await f.select();
    await f.counts(2, 2, pointer: f.id);
    await f.ui.close();
  });
}
