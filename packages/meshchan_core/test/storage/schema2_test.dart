import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/codec.dart';
import 'package:meshchan_core/src/storage/database.dart';
import 'package:meshchan_core/src/storage/ownership.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../../tool/schema2_peer.dart' show failUpgrade, exerciseConnections;
import 'database_test.dart' show coreError;
import 'generated/schema.dart';

void main() {
  late Directory directory;
  late File file;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('meshchan-schema2-');
    file = File('${directory.path}/$databaseFileName');
  });
  tearDown(() => directory.deleteSync(recursive: true));

  Future<void> legacy() async {
    final old = GeneratedHelper().databaseForVersion(NativeDatabase(file), 1);
    try {
      await old.customStatement(
        "INSERT INTO stored_drafts VALUES (?, '', 'original', 1, 2, 3)",
        ['a' * 32],
      );
    } finally {
      await old.close();
    }
  }

  test('Drift verifies migration from the frozen v1 snapshot', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final db = CoreDatabase(await verifier.startAt(1));
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 2);
    expect(
      decodeSelection(await db.select(db.storedSelection).getSingle()).id,
      isNull,
    );
  });

  for (final lateFault in [false, true]) {
    test(
      'upgrade rollback and same-file retry with late fault = $lateFault',
      () async {
        await legacy();
        await failUpgrade(directory, lateFault: lateFault);
        final raw = sqlite3.open(file.path, mode: OpenMode.readOnly);
        try {
          expect(raw.userVersion, 1);
          expect(
            raw.select(
              "SELECT name FROM sqlite_schema WHERE name IN ('stored_connections', 'stored_selection')",
            ),
            isEmpty,
          );
          expect(
            raw.select('SELECT body FROM stored_drafts').single['body'],
            'original',
          );
          expect(
            raw.select('PRAGMA integrity_check').single.values.single,
            'ok',
          );
        } finally {
          raw.close();
        }
        await (await CoreStorage.open(dataDirectory: directory)).close();
        await exerciseConnections(directory);
      },
    );
  }

  test('failed startup recovery leaves the upgrade committed', () async {
    await legacy();
    final writer = sqlite3.open(file.path);
    try {
      writer.execute(
        "INSERT INTO stored_runs VALUES (?, 'send', 'fixture', NULL, '{}', 1, NULL, 'prepared', NULL, '{}', NULL, NULL, 2)",
        ['b' * 32],
      );
    } finally {
      writer.close();
    }
    await expectLater(
      CoreStorage.open(dataDirectory: directory),
      throwsA(coreError(CoreErrorCode.storageReadFailed)),
    );
    DirectoryOwnership.acquire(directory).release();
    final raw = sqlite3.open(file.path, mode: OpenMode.readOnly);
    try {
      expect(raw.userVersion, 2);
      expect(
        raw
            .select('SELECT connection_id FROM stored_selection')
            .single
            .values
            .single,
        isNull,
      );
      expect(
        raw.select('SELECT record_state FROM stored_runs').single.values.single,
        'prepared',
      );
    } finally {
      raw.close();
    }
  });

  test(
    'fresh USB, TCP and BLE edits, confirmation and deletion are atomic',
    () => exerciseConnections(directory),
  );

  test('SQLite rejects invalid transport shapes and storage classes', () async {
    final db = CoreDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final id = 'a' * 32;
    for (final values in [
      "'bad','n','ble',NULL,NULL,NULL,NULL",
      "'$id'||char(0),'n','ble',NULL,NULL,NULL,NULL",
      "'$id',x'41','ble',NULL,NULL,NULL,NULL",
      "'$id',char(9,12288),'ble',NULL,NULL,NULL,NULL",
      "'$id','n','unknown',NULL,NULL,NULL,NULL",
      "'$id','n','usb',NULL,NULL,NULL,NULL",
      "'$id','n','usb',char(160,65279),NULL,NULL,NULL",
      "'$id','n','usb','x'||char(0),NULL,NULL,NULL",
      "'$id','n','usb',x'41',NULL,NULL,NULL",
      "'$id','n','usb','x','h',NULL,NULL",
      "'$id','n','tcp',NULL,NULL,1,NULL",
      "'$id','n','tcp',NULL,char(9,12288),1,NULL",
      "'$id','n','tcp',NULL,x'41',1,NULL",
      for (final port in ['NULL', '0', '65536', '1.5', "'text'"])
        "'$id','n','tcp',NULL,'host',$port,NULL",
      "'$id','n','tcp',NULL,'host',1,'hint'",
      "'$id','n','ble',NULL,NULL,NULL,x'41'",
      "'$id','n','ble','path',NULL,NULL,NULL",
    ]) {
      await expectLater(
        db.customStatement('INSERT INTO stored_connections VALUES ($values)'),
        throwsA(
          isA<SqliteException>().having((e) => e.resultCode, 'constraint', 19),
        ),
      );
    }
    await expectLater(
      db.customStatement('INSERT INTO stored_selection VALUES (2,NULL)'),
      throwsA(isA<SqliteException>()),
    );
  });

  test('aliased reads reject raw corruption before Drift coercion', () async {
    final db = CoreDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final corrupt = throwsA(coreError(CoreErrorCode.databaseCorrupt));
    await db.customStatement('PRAGMA ignore_check_constraints = ON');
    await db.customStatement(
      "INSERT INTO stored_connections VALUES (?, 'n','tcp',NULL,'host',1,NULL)",
      ['a' * 32],
    );
    final c = db.alias(db.storedConnections, 'c');
    final s = db.alias(db.storedSelection, 's');
    Future<void> read() async {
      final result = await (db.select(c).join([crossJoin(s)])).getSingle();
      decodeConnection(result.readTable(c));
      decodeSelection(result.readTable(s));
    }

    await read();
    for (final change in [
      "port=1.5",
      "name=x'41'",
      "host='bad host'",
      "transport='other'",
      "hint='extra'",
    ]) {
      await db.customStatement('UPDATE stored_connections SET $change');
      await expectLater(read(), corrupt);
      await db.customStatement(
        "UPDATE stored_connections SET name='n', port=1, host='host', transport='tcp', hint=NULL",
      );
    }
    await db.customStatement('PRAGMA foreign_keys = OFF');
    for (final value in ["x'41'", "'bad'"]) {
      await db.customStatement(
        'UPDATE stored_selection SET connection_id=$value',
      );
      await expectLater(read(), corrupt);
    }
  });
}
