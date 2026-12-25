import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';
import 'package:sqlite3/sqlite3.dart';

import '../tool/ble_bridge_process.dart' show CompanionFixtureBackend;
import '../tool/device_fixture.dart';
import 'support/connection_ui.dart';

const _path = ' /dev/offline  ';
const _host = 'Lab.Invalid.';
const _name = '  测试 🌲  ';
const _hint = '  靠窗\nDesk 📻  ';

// Inject only at the discovery and transport factories. Keep the real worker,
// SQLite repository, queue, selection transaction and shutdown protocol.
void Function(WorkerBootstrap) _entry(SendPort receipt) => (bootstrap) {
  final port = ReceivePort();
  var enumerations = 0, restores = 0, reads = 0, writes = 0;
  final transports = <DeviceFixtureTransport>[];
  DeviceFixtureTransport create(ConnectionTarget target) {
    final transport = DeviceFixtureTransport();
    transports.add(transport);
    return transport;
  }

  final worker = WorkerDispatcher(
    bootstrap,
    send: bootstrap.events.send,
    finish: () {
      receipt.send((
        enumerations: enumerations,
        restores: restores,
        reads: reads,
        writes: writes,
        factories: transports.length,
        opens: transports.fold<int>(0, (count, t) => count + t.opens),
        closes: transports.fold<int>(0, (count, t) => count + t.closes),
      ));
      port.close();
    },
    enumeratePorts: () {
      enumerations++;
      return const [SerialPortDescription(path: _path)];
    },
    createCheckTransport: create,
    createDiagnosticTransport: create,
  );
  port.listen((event) {
    if (event is RequestEnvelope) {
      switch (event.request) {
        case RestoreConnection():
          restores++;
        case ReadConnection():
          reads++;
        case WriteConnection() || DeleteConnection() || ConfirmConnection():
          writes++;
        default:
          break;
      }
    }
    worker.receive(event);
  });
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};

Directory _fixture(WidgetTester tester, {bool narrow = false}) {
  tester.view.physicalSize = narrow
      ? const Size(440, 720)
      : const Size(1100, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('meshchan-saved-ui-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

final class _Launch {
  _Launch(this.dir);
  final Directory dir;
  late final ConnectionUi ui;
  late final Future<dynamic> receipt;
  late final CompanionFixtureBackend ble;
  ConnectionSession get session => ui.session;
  List<SavedConnection> get rows => session.page!.items;
  LocalId get id => session.candidate!.id;

  Future<void> start(WidgetTester tester) async {
    final runtime = (await tester.runAsync(() async {
      final port = ReceivePort();
      receipt = port.first;
      ble = CompanionFixtureBackend(dir, sameNamePeers: true);
      final runtime = RuntimeController(
        resolveDirectory: () async => dir.path,
        entry: _entry(port.sendPort),
        bleDiscovery: BleDiscoveryOwner(ble),
      );
      addTearDown(() async {
        await runtime.shutdown();
        await ble.dispose();
        port.close();
      });
      await runtime.start();
      return runtime;
    }))!;
    ui = ConnectionUi(tester, runtime);
    await ui.mount();
    expect(ble.nativeCalls, 0);
    unavailable();
  }

  void unavailable() {
    expect(ui.quit.device.selectedTarget, isNull);
    expect(ui.quit.device.selectedSource, isNull);
    expect(ui.quit.device.canCheck, isFalse);
    expect(ui.quit.diagnostics.canStart, isFalse);
  }

  Future<void> pointer(LocalId? expected) async {
    final value = await ui.tester.runAsync(session.lastUsed);
    expect(value!.id, expected);
  }

  Future<void> close({
    required int writes,
    int reads = 0,
    int enumerations = 0,
    bool scanned = false,
    bool checked = false,
  }) async {
    await ui.close();
    expect(await ui.tester.runAsync(() => receipt), (
      enumerations: enumerations,
      restores: 1,
      reads: reads,
      writes: writes,
      factories: checked ? 1 : 0,
      opens: checked ? 1 : 0,
      closes: checked ? 1 : 0,
    ));
    expect(ble.nativeCalls, scanned ? greaterThan(0) : 0);
    expect(ble.attempts, isEmpty);
    final db = sqlite3.open(
      '${dir.path}/meshchan.sqlite',
      mode: OpenMode.readOnly,
    );
    try {
      expect(db.select('SELECT * FROM stored_runs'), isEmpty);
    } finally {
      db.close();
    }
  }

  Future<void> save() async {
    await ui.tap('save');
    await ui.until(
      () =>
          ui.control('name').evaluate().isEmpty &&
          session.page != null &&
          ui.runtime.pendingCount == 0,
    );
  }

  Future<LocalId> create(
    String type, {
    String name = _name,
    String path = _path,
    String hint = _hint,
    String host = _host,
    String port = '4242',
  }) async {
    final previous = rows.map((row) => row.id).toSet();
    await ui.tap('new');
    await ui.type(type);
    await ui.enter('name', name);
    switch (type) {
      case 'USB':
        await ui.enter('path', path);
      case 'TCP':
        await ui.enter('host', host);
        await ui.enter('port', port);
      case 'BLE':
        await ui.enter('hint', hint);
    }
    await save();
    final created = rows.singleWhere((row) => !previous.contains(row.id));
    expect(created.content.name, name);
    expect(ui.control('row', created.id), findsOneWidget);
    expect(find.textContaining(created.id.value), findsNothing);
    return created.id;
  }

  Future<void> open(LocalId row) async {
    await ui.tap('open', row);
    await ui.until(
      () =>
          session.candidate?.id == row &&
          session.phase == ConnectionPhase.pending,
    );
    expect(find.text('Pending confirmation'), findsOneWidget);
    unavailable();
  }

  Future<void> apply(Finder finder) async {
    await ui.click(finder);
    await ui.until(() => session.phase == ConnectionPhase.confirmed);
    expect(ui.quit.device.selectedSource?.id, id);
    expect(ui.quit.device.canCheck, isTrue);
    expect(ui.quit.diagnostics.canStart, isTrue);
    expect(find.text('Selected for this session'), findsWidgets);
  }

  Future<void> delete(LocalId row, {bool cancel = false}) async {
    await ui.tap('delete', row);
    await ui.tester.pumpAndSettle();
    await ui.tap(cancel ? 'cancel-delete' : 'confirm-delete');
    if (!cancel) {
      await ui.until(
        () =>
            session.page != null &&
            rows.every((r) => r.id != row) &&
            ui.runtime.pendingCount == 0,
      );
    }
    await ui.tester.pumpAndSettle();
  }
}

Finder get _confirm => find.byKey(const ValueKey('confirm-tcp'));
Finder get _manual => find.byKey(const ValueKey('use-manual'));

void main() {
  testWidgets(
    'Offline USB, BLE and TCP survive a rename and two normal restarts',
    (tester) async {
      final dir = _fixture(tester, narrow: true);
      final a = _Launch(dir);
      await a.start(tester);
      expect(a.rows, isEmpty);
      expect(a.session.candidate, isNull);
      final path = '  /dev/${'long' * 40}\n📻  ';
      final usb = await a.create('USB', path: path);
      final ble = await a.create('BLE');
      final tcp = await a.create('TCP');
      expect(
        (a.rows.singleWhere((r) => r.id == usb).content as UsbConnectionContent)
            .portPath,
        path,
      );
      a.unavailable();
      await a.pointer(null);
      await a.open(tcp);
      await a.apply(_confirm);
      final device = a.ui.quit.device;
      final original = device.selectedSource;
      expect(device.selectedTarget, TcpTarget(host: _host, port: 4242));
      await a.ui.tap('edit', usb);
      await a.ui.enter('name', 'Unrelated');
      await a.save();
      expect(device.selectedSource, original);
      await a.delete(usb);
      expect(device.selectedSource, original);
      await a.ui.tap('edit', tcp);
      final renamed = ' 测试 💬\n${'Lab' * 40} ';
      await a.ui.enter('name', renamed);
      expect(device.selectedSource, original);
      await a.save();
      a.unavailable();
      expect(a.session.phase, ConnectionPhase.pending);
      expect(a.id, tcp);
      await a.pointer(tcp);
      await a.close(writes: 7, reads: 1);

      final b = _Launch(dir);
      await b.start(tester);
      expect(b.id, tcp);
      final restored = b.session.candidate!.content as TcpConnectionContent;
      expect(
        (restored.name, restored.host, restored.port),
        (renamed, _host, 4242),
      );
      expect(find.text('Pending confirmation'), findsOneWidget);
      await b.ui.click(find.text('Diagnostics').first);
      await b.ui.until(
        () => find.text('Start and record').evaluate().isNotEmpty,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Start and record'),
            )
            .onPressed,
        isNull,
      );
      await b.ui.click(find.text('Device').first);
      await b.ui.until(
        () =>
            b.ui.control('delete', tcp).evaluate().isNotEmpty &&
            b.ui.runtime.pendingCount == 0,
      );
      await b.delete(tcp, cancel: true);
      expect(b.id, tcp);
      await b.pointer(tcp);
      await b.delete(tcp);
      expect(b.session.candidate, isNull);
      b.unavailable();
      await b.close(writes: 1);

      final c = _Launch(dir);
      await c.start(tester);
      expect(c.session.candidate, isNull);
      await c.pointer(null);
      expect(c.rows.single.id, ble);
      await c.open(ble);
      expect(
        (c.session.candidate!.content as BleConnectionContent).hint,
        _hint,
      );
      expect(find.textContaining(_hint), findsWidgets);
      await c.close(writes: 0, reads: 1);
    },
  );

  testWidgets('Paging and same-name row actions preserve the off-page choice', (
    tester,
  ) async {
    final dir = _fixture(tester);
    final a = _Launch(dir);
    await a.start(tester);
    for (var n = 0; n < 4; n++) {
      await a.create('TCP');
    }
    a.unavailable();
    final ui = a.ui;
    if (a.rows.length == 1) {
      await ui.tap('previous');
      await ui.until(() => a.rows.length == 3);
    }
    final first = a.rows.first.id;
    final cursor = a.session.page!.nextCursor!;
    await ui.tap('next');
    await ui.until(() => a.rows.length == 1);
    final last = a.rows.single.id;
    expect(last.value.compareTo(cursor.value), greaterThan(0));
    await a.open(last);
    await a.apply(_confirm);
    await ui.tap('previous');
    await ui.until(() => a.rows.length == 3);
    expect(a.rows.first.id, first);
    expect(ui.quit.device.selectedSource?.id, last);
    await ui.tap('edit', first);
    await ui.type('BLE');
    await ui.enter('hint', 'Discard this');
    await ui.tap('cancel');
    await tester.pumpAndSettle();
    await ui.click(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(a.rows.first.content, isA<TcpConnectionContent>());
    expect(ui.quit.device.selectedSource?.id, last);
    await a.close(writes: 5, reads: 1);

    final b = _Launch(dir);
    await b.start(tester);
    expect(b.id, last);
    expect(b.rows.map((r) => r.id), isNot(contains(last)));
    await b.apply(_confirm);
    await b.ui.tap('next');
    await b.ui.until(() => b.rows.length == 1);
    await b.ui.tap('edit', last);
    await b.ui.type('BLE');
    await b.ui.enter('hint', _hint);
    expect(b.ui.quit.device.selectedTarget, isA<TcpTarget>());
    await b.save();
    b.unavailable();
    expect(b.id, last);
    expect((b.session.candidate!.content as BleConnectionContent).hint, _hint);
    await b.pointer(last);
    await b.delete(last);
    expect(b.rows, hasLength(3));
    await b.pointer(null);
    await b.close(writes: 3);
  });

  testWidgets(
    'Manual TCP has independent input before and after Open and Save',
    (tester) async {
      final dir = _fixture(tester);
      final a = _Launch(dir);
      await a.start(tester);
      final ui = a.ui;
      final device = ui.quit.device;
      final id = await a.create('TCP');
      await a.open(id);
      await a.apply(_confirm);
      Future<void> mode(String from, String to) async {
        await ui.click(find.text('Connection: $from'));
        await tester.pumpAndSettle();
        await ui.click(find.text(to).last);
        await tester.pumpAndSettle();
      }

      const host = '2001:DB8::00a';
      const port = '00001';
      for (final typed in [false, true]) {
        for (final direct in [true, false]) {
          await a.open(id);
          if (direct) {
            await ui.click(_manual);
          } else {
            await mode('TCP', 'USB');
            await mode('USB', 'TCP');
          }
          expect(a.session.candidate, isNull);
          expect(device.selectedSource, isNull);
          expect((
            device.host.text,
            device.port.text,
          ), typed ? (host, port) : ('', ''));
          if (!typed) a.unavailable();
        }
        if (!typed) {
          for (final (controller, value) in [
            (device.host, host),
            (device.port, port),
          ]) {
            final manualField = find.byWidgetPredicate(
              (w) => w is TextField && w.controller == controller,
            );
            await tester.ensureVisible(manualField);
            await tester.enterText(manualField, value);
            // Let the focused field finish scrolling before revealing Open.
            await tester.pumpAndSettle();
          }
        }
        expect(device.selectedTarget, TcpTarget(host: host, port: 1));
        expect(device.canCheck, isTrue);
        expect(ui.quit.diagnostics.canStart, isTrue);
      }
      await ui.tap('copy');
      await ui.enter('name', _name);
      await a.save();
      final duplicate = a.rows.singleWhere((r) => r.id != id);
      final content = duplicate.content as TcpConnectionContent;
      expect((content.host, content.port), (host, 1));
      expect(device.selectedSource, isNull);
      await a.delete(duplicate.id);
      expect(device.selectedTarget, TcpTarget(host: host, port: 1));
      await a.pointer(id);
      await a.close(writes: 4, reads: 5);
      final b = _Launch(dir);
      await b.start(tester);
      expect(b.id, id);
      await b.close(writes: 0);
    },
  );

  testWidgets(
    'Deleting the candidate and deleting the pointer use distinct IDs',
    (tester) async {
      final a = _Launch(_fixture(tester));
      await a.start(tester);
      final used = await a.create('TCP');
      final other = await a.create('TCP');
      final third = await a.create('TCP');
      await a.open(used);
      await a.apply(_confirm);
      await a.open(other);
      await a.delete(other);
      expect(a.session.candidate, isNull);
      await a.pointer(used);
      await a.open(third);
      await a.delete(used);
      expect(a.id, third);
      await a.pointer(null);
      a.unavailable();
      await a.apply(_confirm);
      await a.delete(third);
      a.unavailable();
      await a.close(writes: 8, reads: 3);
      final b = _Launch(a.dir);
      await b.start(tester);
      await b.pointer(null);
      expect(b.rows, isEmpty);
      expect(b.session.candidate, isNull);
      await b.close(writes: 0);
    },
  );

  testWidgets(
    'Field errors retain the exact invalid input without dispatching writes',
    (tester) async {
      final a = _Launch(_fixture(tester));
      await a.start(tester);
      final ui = a.ui;
      await ui.tap('new');
      Future<void> reject(String field, String value, String error) async {
        await ui.enter(field, value);
        final input = tester.widget<TextField>(ui.control(field));
        expect(input.controller!.text, value);
        expect(input.decoration!.errorText, contains(error));
        expect(
          tester.widget<FilledButton>(ui.control('save')).onPressed,
          isNull,
        );
        await ui.tap('save');
        expect(ui.runtime.pendingCount, 0);
        expect(a.rows, isEmpty);
        a.unavailable();
      }

      await ui.enter('path', _path);
      await reject('name', '  ', 'nonblank');
      await ui.enter('name', _name);
      for (final path in ['  ', 'private\u0000marker']) {
        await reject('path', path, 'NUL');
      }
      await ui.type('TCP');
      await ui.enter('port', '1');
      for (final host in [
        'ü.example',
        '[::1]',
        'fe80::1%en0',
        'a\n',
        '1.2.3.400',
      ]) {
        await reject('host', host, 'ASCII');
      }
      await ui.enter('host', _host);
      for (final port in ['0', '65536', '+4', '9x', '９', '80\n']) {
        await reject('port', port, '65535');
      }
      await ui.enter('port', '65535');
      await a.save();
      final content = a.rows.single.content as TcpConnectionContent;
      expect((content.host, content.port), (_host, 65535));
      await a.pointer(null);
      await a.close(writes: 1);
    },
  );

  testWidgets(
    'An untouched optional BLE hint retains null and empty string distinctly',
    (tester) async {
      final dir = _fixture(tester);
      await tester.runAsync(() async {
        final storage = await CoreStorage.open(dataDirectory: dir);
        try {
          for (final hint in [null, '']) {
            await storage.connections.save(
              BleConnectionContent(name: _name, hint: hint),
            );
          }
        } finally {
          await storage.close();
        }
      });
      final a = _Launch(dir);
      await a.start(tester);
      expect(
        a.rows.map((row) => (row.content as BleConnectionContent).hint),
        unorderedEquals([null, '']),
      );
      for (final row in a.rows) {
        final hint = (row.content as BleConnectionContent).hint;
        await a.ui.tap('edit', row.id);
        final editor = a.ui.quit.device.connectionEditor;
        expect((editor.baseline!.content as BleConnectionContent).hint, hint);
        expect(editor.hint.text, hint ?? '');
        await a.ui.enter('name', 'Updated');
        await a.save();
        final updated = a.rows.singleWhere((r) => r.id == row.id);
        expect(updated.content.name, 'Updated');
        expect((updated.content as BleConnectionContent).hint, hint);
      }
      await a.close(writes: 2);
    },
  );

  for (final type in ['BLE', 'USB']) {
    testWidgets(
      '$type requires explicit discovery and a row click on every launch',
      (tester) async {
        final dir = _fixture(tester);
        final isBle = type == 'BLE';
        late final LocalId id;
        for (final restored in [false, true]) {
          final a = _Launch(dir);
          await a.start(tester);
          final ui = a.ui;
          final device = ui.quit.device;
          if (!restored) {
            id = await a.create(type);
            await a.open(id);
          }
          expect(a.id, id);
          await a.pointer(restored ? id : null);
          expect(a.ble.nativeCalls, 0);
          if (isBle) {
            expect(device.selectedBleLabel, isNull);
            await ui.click(find.text('Scan'));
            await ui.until(() => device.bleSnapshot!.candidates.length == 2);
            await ui.click(find.text('Stop scan'));
            await ui.until(() => device.canSelectBle);
            final rows = device.bleSnapshot!.candidates;
            expect(rows.first.name, rows.last.name);
            a.unavailable();
            final calls = a.ble.nativeCalls;
            await a.apply(find.byKey(ObjectKey(rows.last.id)));
            expect(device.selectedBleCandidate, same(rows.last.id));
            expect(device.selectedBleLabel, contains('device 2'));
            expect(a.ble.nativeCalls, calls);
          } else {
            final confirm = find.byKey(const ValueKey('confirm-usb'));
            expect(confirm, findsNothing);
            await ui.click(find.text('Refresh'));
            await ui.until(() => confirm.evaluate().isNotEmpty);
            expect(device.ports.single.path, _path);
            a.unavailable();
            await a.apply(confirm);
            expect(device.selectedTarget, UsbSerialTarget(portPath: _path));
          }
          await a.pointer(id);
          if (restored) {
            await a.delete(id);
            a.unavailable();
            expect(a.session.candidate, isNull);
          }
          await a.close(
            writes: 2,
            reads: restored ? 0 : 1,
            enumerations: isBle ? 0 : 1,
            scanned: isBle,
          );
        }
        final last = _Launch(dir);
        await last.start(tester);
        await last.pointer(null);
        expect(last.session.candidate, isNull);
        expect(last.rows, isEmpty);
        await last.close(writes: 0);
      },
    );
  }

  testWidgets(
    'A copied manual USB port stays manual and Check opens the fixture once',
    (tester) async {
      final a = _Launch(_fixture(tester));
      await a.start(tester);
      final ui = a.ui;
      final device = ui.quit.device;
      await ui.click(find.text('Refresh'));
      await ui.until(() => device.ports.isNotEmpty);
      await ui.click(find.text('Select a port'));
      await tester.pumpAndSettle();
      await ui.click(find.text(_path).last);
      await tester.pumpAndSettle();
      await ui.tap('copy');
      await ui.enter('name', _name);
      await a.save();
      expect((a.rows.single.content as UsbConnectionContent).portPath, _path);
      expect(device.selectedSource, isNull);
      expect(device.selectedTarget, UsbSerialTarget(portPath: _path));
      await ui.click(find.text('Check device'));
      await ui.until(() => device.checkAttempt?.settled == true);
      expect(device.checkAttempt!.info, isNotNull);
      await a.pointer(null);
      await a.close(writes: 1, enumerations: 1, checked: true);
    },
  );

  testWidgets(
    'Composition, native commands and canceled departures protect editor text',
    (tester) async {
      final a = _Launch(_fixture(tester));
      await a.start(tester);
      final ui = a.ui;
      await ui.tap('new');
      await ui.enter('path', _path);
      await ui.enter('name', '');
      final input = tester.widget<TextField>(ui.control('name')).controller!;
      const marked = TextEditingValue(
        text: 'zhongwen',
        selection: TextSelection.collapsed(offset: 8),
        composing: TextRange(start: 0, end: 8),
      );
      tester.testTextInput.updateEditingValue(marked);
      await tester.pump();
      expect(ui.quit.device.composing, isTrue);
      expect(ui.commands.canOpenSettings, isFalse);
      expect(await ui.commands.invoke('save'), isFalse);
      expect(await ui.quit.requestQuit(), isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      for (final action in [
        ui.control('type'),
        ui.control('save'),
        ui.control('cancel'),
        find.text('Diagnostics').first,
      ]) {
        await tester.ensureVisible(action);
        await tester.pump();
        await tester.tap(action, kind: PointerDeviceKind.mouse);
        await tester.pump();
        expect(input.value, marked);
        expect(ui.control('name'), findsOneWidget);
        expect(a.rows, isEmpty);
      }
      await ui.enter('name', '中文');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: ui.control('path'),
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      await ui.click(find.text('Diagnostics').first);
      await tester.pumpAndSettle();
      expect(find.text('Leave this connection?'), findsOneWidget);
      expect(await ui.commands.invoke('cancelDialog'), isTrue);
      await tester.pumpAndSettle();
      final pending = ui.quit.requestQuit();
      await tester.pumpAndSettle();
      await ui.click(find.text('Continue editing'));
      await tester.pumpAndSettle();
      expect(await pending, isFalse);
      await ui.until(() => ui.runtime.pendingCount == 0);
      expect(input.text, '中文');
      expect(ui.commands.canSave, isTrue);
      final save = ui.commands.invoke('save');
      await ui.until(() => a.session.page?.items.isNotEmpty == true);
      expect(await save, isTrue);
      expect(a.rows.single.content.name, '中文');
      await a.close(writes: 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
