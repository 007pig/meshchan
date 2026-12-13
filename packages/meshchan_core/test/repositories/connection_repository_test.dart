import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/storage.dart';
import 'package:test/test.dart';

import '../storage/database_test.dart' show coreError;
import '../storage/fixtures.dart' show fixtureId;
import 'draft_repository_test.dart' show Control;

// Compare the entire SQL row, including unexpected columns and stale values
// after changing transports. Never put a private fixture value in a diff.
Future<void> _verifyDisk(
  CoreStorage storage,
  List<SavedConnection> expected,
  LocalId? pointer,
) async {
  final (rows, selection, runs) = await (storage as StorageHandle).useDatabase(
    (db) async => (
      await db.customSelect('SELECT * FROM stored_connections').get(),
      await db.customSelect('SELECT * FROM stored_selection').getSingle(),
      await db.customSelect('SELECT 1 FROM stored_runs').get(),
    ),
  );
  expect(rows, hasLength(expected.length));
  for (final record in expected) {
    final content = record.content;
    final row = rows.singleWhere((r) => r.data['id'] == record.id.value);
    final fields = <String, Object?>{
      'id': record.id.value,
      'name': content.name,
      'transport': switch (content) {
        UsbConnectionContent() => 'usb',
        TcpConnectionContent() => 'tcp',
        BleConnectionContent() => 'ble',
      },
      'port_path': content is UsbConnectionContent ? content.portPath : null,
      'host': content is TcpConnectionContent ? content.host : null,
      'port': content is TcpConnectionContent ? content.port : null,
      'hint': content is BleConnectionContent ? content.hint : null,
    };
    expect(row.data.keys, unorderedEquals(fields.keys));
    for (final field in fields.entries) {
      expect(
        row.data[field.key] == field.value,
        isTrue,
        reason: 'Unexpected stored_connections.${field.key}',
      );
    }
  }
  expect(selection.data.keys, unorderedEquals(['singleton', 'connection_id']));
  expect(selection.data['singleton'], 1);
  expect(selection.data['connection_id'] == pointer?.value, isTrue);
  expect(runs, isEmpty);
}

void main() {
  const name = '  山顶\u0000📻  ';
  final usb = UsbConnectionContent(name: name, portPath: ' /dev/private Path ');
  final tcp = TcpConnectionContent(
    name: name,
    host: 'Test.Example.invalid.',
    port: 65535,
  );
  final ble = BleConnectionContent(name: name, hint: '蓝色\u0000🎒 ');
  final missing = throwsA(coreError(CoreErrorCode.notFound));
  final corrupt = throwsA(coreError(CoreErrorCode.databaseCorrupt));
  final conflict = throwsA(coreError(CoreErrorCode.conflict));
  final writeFailure = throwsA(coreError(CoreErrorCode.storageWriteFailed));
  final readFailure = throwsA(coreError(CoreErrorCode.storageReadFailed));

  late Directory directory;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('meshchan-connections-');
    addTearDown(() => directory.deleteSync(recursive: true));
  });
  Future<CoreStorage> open({
    Control? control,
    LocalId Function()? generate,
  }) async {
    final s = control == null && generate == null
        ? await CoreStorage.open(dataDirectory: directory)
        : await openStorage(
            directory,
            hooks: StorageHooks(
              connectionId: generate,
              executorFactory: control == null
                  ? null
                  : (file) => NativeDatabase(file).interceptWith(control),
            ),
          );
    addTearDown(s.close);
    return s;
  }

  test(
    'DATA-01 invalid saved inputs disclose only the validation code',
    () async {
      final s = await open();
      final saved = await s.connections.save(tcp);
      await s.connections.confirm(saved);
      for (final build in <ConnectionContent Function()>[
        () =>
            UsbConnectionContent(name: name, portPath: '${usb.portPath}\u0000'),
        () => TcpConnectionContent(
          name: name,
          host: '${tcp.host}/',
          port: tcp.port,
        ),
        () => TcpConnectionContent(name: name, host: tcp.host, port: 65536),
        () => BleConnectionContent(name: name, hint: '${ble.hint}\ud800'),
      ]) {
        try {
          await s.connections.save(build(), id: saved.id);
          fail('Invalid edit accepted');
        } on CoreException catch (error) {
          expect(error.toString() == 'CoreException(invalid_input)', isTrue);
        }
        await _verifyDisk(s, [saved], saved.id);
      }
    },
  );

  test(
    'same-name and same-path records page by ID and restore beyond page one',
    () async {
      final s = await open();
      final repo = s.connections;
      expect(s.connections, same(repo));
      expect((await repo.lastUsed()).id, isNull);
      expect(await repo.restore(), isNull);
      final ids = [for (var i = 0; i < 51; i++) (await repo.save(usb)).id];
      ids.sort((a, b) => a.value.compareTo(b.value));
      expect(ids.toSet(), hasLength(51));
      expect((await repo.lastUsed()).id, isNull);
      final page = await repo.list();
      expect(page.items.map((row) => row.id), ids.take(50));
      expect(page.nextCursor, ids[49]);
      final row = await repo.read(ids.last);
      expect((row.content as UsbConnectionContent).portPath, usb.portPath);
      expect(row.content.name, name);
      expect((await repo.confirm(row)).id, row.id);
      expect((await repo.restore())?.id, row.id);
      await repo.delete(page.nextCursor!);
      final last = await repo.list(after: page.nextCursor, size: PageSize(1));
      expect(last.items.single.id, row.id);
      expect(last.nextCursor, isNull);
      await s.close();
      final reopened = (await open()).connections;
      expect((await reopened.restore())?.id, row.id);
      await reopened.delete(row.id);
      expect((await reopened.lastUsed()).id, isNull);
      expect(await reopened.restore(), isNull);
      await expectLater(reopened.read(row.id), missing);
      await expectLater(reopened.save(tcp, id: row.id), missing);
      await expectLater(reopened.delete(row.id), missing);
      await expectLater(reopened.confirm(row), missing);
    },
  );

  test('rename and transport switches retain selection, replacing all fields exactly', () async {
    final repo = (await open()).connections;
    final original = await repo.save(usb);
    await repo.confirm(original);
    final id = original.id;
    await repo.save(
      UsbConnectionContent(name: 'New', portPath: usb.portPath),
      id: id,
    );
    expect((await repo.restore())!.content.name, 'New');
    await expectLater(repo.confirm(original), conflict);
    for (final port in [1, 65535]) {
      await repo.save(
        TcpConnectionContent(name: name, host: tcp.host, port: port),
        id: id,
      );
      final content = (await repo.restore())!.content as TcpConnectionContent;
      expect((content.host, content.port), (tcp.host, port));
    }
    for (final hint in [ble.hint, '', null]) {
      await repo.save(
        BleConnectionContent(name: name, hint: hint),
        id: id,
      );
      final content = (await repo.restore())!.content as BleConnectionContent;
      expect((content.name, content.hint), (name, hint));
    }
    await repo.save(usb, id: id);
    expect(
      ((await repo.restore())!.content as UsbConnectionContent).portPath,
      usb.portPath,
    );
    expect((await repo.lastUsed()).id, id);
  });

  test(
    'generated key conflicts retry only eight times without overwriting',
    () async {
      var calls = 0;
      final repo = (await open(generate: () => fixtureId(++calls <= 2 ? 1 : 2)))
          .connections;
      final a = await repo.save(usb);
      final b = await repo.save(tcp);
      expect(calls, 3);
      await repo.confirm(a);
      await expectLater(repo.save(ble), writeFailure);
      expect(calls, 11);
      expect((await repo.read(b.id)).content, isA<TcpConnectionContent>());
      expect((await repo.restore())?.id, a.id);
    },
  );

  test(
    'dangling pointer has no fallback and a missing singleton fails closed',
    () async {
      final s = await open() as StorageHandle;
      final repo = s.connections;
      final row = await repo.save(ble);
      final absent = fixtureId(88);
      await s.useDatabase((db) async {
        await db.customStatement('PRAGMA foreign_keys = OFF');
        await db.customStatement(
          'UPDATE stored_selection SET connection_id = ?',
          [absent.value],
        );
        await db.customStatement('PRAGMA foreign_keys = ON');
      });
      expect((await repo.lastUsed()).id, absent);
      expect(await repo.restore(), isNull);
      expect((await repo.lastUsed()).id, absent);
      await s.useDatabase(
        (db) => db.customStatement('DELETE FROM stored_selection'),
      );
      await expectLater(repo.lastUsed(), corrupt);
      await expectLater(repo.restore(), corrupt);
      await expectLater(repo.confirm(row), corrupt);
      await expectLater(repo.lastUsed(), corrupt);
    },
  );

  test(
    'strict row reads reject damaged content and malformed references',
    () async {
      final s = await open() as StorageHandle;
      final repo = s.connections;
      final row = await repo.save(tcp);
      await repo.confirm(row);
      await s.useDatabase((db) async {
        await db.customStatement('PRAGMA ignore_check_constraints = ON');
        await db.customStatement('UPDATE stored_connections SET port = 1.5');
      });
      await expectLater(repo.list(), corrupt);
      await expectLater(repo.read(row.id), corrupt);
      await expectLater(repo.restore(), corrupt);
      await expectLater(repo.save(ble, id: row.id), corrupt);
      await expectLater(repo.delete(row.id), corrupt);
      await s.useDatabase((db) async {
        await db.customStatement('PRAGMA foreign_keys = OFF');
        await db.customStatement(
          "UPDATE stored_selection SET connection_id = 'bad'",
        );
      });
      await expectLater(repo.lastUsed(), corrupt);
      await expectLater(repo.restore(), corrupt);
    },
  );

  for (final operation in ['create', 'edit', 'delete', 'confirm']) {
    test(
      'USE-03 failed $operation rolls back actual writes across reopen',
      () async {
        final control = Control(readTable: 'stored_connections');
        final s = await open(control: control);
        final repo = s.connections;
        final a = await repo.save(usb);
        final b = await repo.save(tcp);
        await repo.confirm(a);
        await _verifyDisk(s, [a, b], a.id);
        String? observedId;
        int? count;
        String? transport;
        control.afterWrite = (QueryExecutor executor) async {
          observedId =
              (await executor.runSelect(
                    'SELECT connection_id FROM stored_selection',
                    [],
                  )).single['connection_id']
                  as String?;
          final rows = await executor.runSelect(
            'SELECT id, transport FROM stored_connections',
            [],
          );
          count = rows.length;
          transport =
              rows.where((r) => r['id'] == a.id.value).firstOrNull?['transport']
                  as String?;
          throw StateError(
            'private-write-2d8-$operation ${a.id.value} ${tcp.host}',
          );
        };
        await expectLater(
          switch (operation) {
            'create' => repo.save(ble),
            'edit' => repo.save(ble, id: a.id),
            'delete' => repo.delete(a.id),
            _ => repo.confirm(b),
          },
          throwsA(
            isA<CoreException>().having(
              (e) => e.toString() == 'CoreException(storage_write_failed)',
              'safe error',
              isTrue,
            ),
          ),
        );
        expect(control.rollbacks, 1);
        expect(count, switch (operation) {
          'create' => 3,
          'delete' => 1,
          _ => 2,
        });
        expect(transport, switch (operation) {
          'edit' => 'ble',
          'delete' => null,
          _ => 'usb',
        });
        final expectedPointer = switch (operation) {
          'delete' => null,
          'confirm' => b.id.value,
          _ => a.id.value,
        };
        expect(observedId == expectedPointer, isTrue);
        await _verifyDisk(s, [a, b], a.id);
        await s.close();
        final retry = await open();
        await _verifyDisk(retry, [a, b], a.id);
        final reopened = retry.connections;
        expect(
          (await reopened.list()).items.map((r) => r.id),
          unorderedEquals([a.id, b.id]),
        );
        expect((await reopened.lastUsed()).id, a.id);
        expect(
          ((await reopened.restore())!.content as UsbConnectionContent)
              .portPath,
          usb.portPath,
        );
        expect(
          (await reopened.read(b.id)).content,
          isA<TcpConnectionContent>(),
        );
        final rows = [a, b];
        LocalId? pointer = a.id;
        switch (operation) {
          case 'create':
            rows.add(
              SavedConnection(id: (await reopened.save(ble)).id, content: ble),
            );
          case 'edit':
            await reopened.save(ble, id: a.id);
            rows[0] = a.replace(ble);
          case 'delete':
            await reopened.delete(a.id);
            rows.removeAt(0);
            pointer = null;
          case 'confirm':
            await reopened.confirm(b);
            pointer = b.id;
        }
        await _verifyDisk(retry, rows, pointer);
        await retry.close();
        final committed = await open();
        await _verifyDisk(committed, rows, pointer);
        expect((await committed.connections.restore())?.id == pointer, isTrue);
      },
    );
  }

  test(
    'asynchronous withdrawal or a failed gate rolls back the pointer',
    () async {
      final repo = (await open()).connections;
      final a = await repo.save(usb);
      final b = await repo.save(tcp);
      await repo.confirm(a);
      final entered = Completer<void>();
      final grant = Completer<bool>();
      final pending = repo.confirm(
        b,
        beginCommit: () {
          entered.complete();
          return grant.future;
        },
      );
      await entered.future;
      grant.complete(false);
      await expectLater(pending, conflict);
      await expectLater(
        repo.confirm(
          b,
          beginCommit: () async =>
              throw const FormatException('Private failure'),
        ),
        writeFailure,
      );
      expect((await repo.lastUsed()).id, a.id);
    },
  );

  test('withdrawal rolls back and commit failure after the gate never reports success', () async {
    final control = Control(readTable: 'stored_connections');
    final repo = (await open(control: control)).connections;
    final a = await repo.save(ble);
    final b = await repo.save(tcp);
    await repo.confirm(a);
    await expectLater(repo.confirm(b, beginCommit: () => false), conflict);
    expect((await repo.lastUsed()).id, a.id);
    var began = false;
    control.beforeCommit = () async =>
        throw StateError('Private commit failure');
    await expectLater(
      repo.confirm(b, beginCommit: () => began = true),
      writeFailure,
    );
    expect(began, isTrue);
    expect(control.rollbacks, 2);
    expect((await repo.lastUsed()).id, a.id);
  });

  test(
    'closing drains a blocked confirmation and refuses subsequent work',
    () async {
      final control = Control(readTable: 'stored_connections');
      final s = await open(control: control);
      final repo = s.connections;
      final row = await repo.save(usb);
      control.readFailure = StateError('Private read failure');
      await expectLater(repo.read(row.id), readFailure);
      final reached = Completer<void>(), release = Completer<void>();
      control.afterWrite = (_) async {
        reached.complete();
        await release.future;
      };
      final pending = repo.confirm(row);
      await reached.future;
      final closed = s.close();
      try {
        expect(s.state, StorageState.closing);
        await expectLater(repo.restore(), readFailure);
        await expectLater(repo.confirm(row), writeFailure);
        expect(s.state, StorageState.closing);
      } finally {
        release.complete();
      }
      expect((await pending).id, row.id);
      await closed;
      await expectLater(repo.lastUsed(), readFailure);
      await expectLater(repo.save(ble), writeFailure);
      expect((await (await open()).connections.restore())?.id, row.id);
    },
  );
}
