import 'dart:io';

import 'package:drift/native.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/ownership.dart';
import 'package:meshchan_core/src/storage/preflight.dart';
import 'package:meshchan_core/src/storage/storage.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'database_test.dart' show coreError;
import 'generated/schema.dart';
import 'process_support.dart';

Map<String, List<int>?> bytes(String path) => {
  for (final suffix in sqliteSuffixes)
    suffix: File('$path$suffix').existsSync()
        ? File('$path$suffix').readAsBytesSync()
        : null,
};

void main() {
  late Directory directory;
  late String path;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('meshchan-preflight-test-');
    path = '${directory.path}/$databaseFileName';
  });
  tearDown(() => directory.deleteSync(recursive: true));

  Future<void> rejected(CoreErrorCode category) async {
    final before = bytes(path);
    final marker = File('${directory.path}/$markerFileName');
    final original = marker.existsSync() ? marker.readAsBytesSync() : null;
    var factories = 0;
    await expectLater(
      openStorage(
        directory,
        hooks: StorageHooks(
          executorFactory: (_) {
            factories++;
            throw StateError('executor should not run');
          },
        ),
      ),
      throwsA(coreError(category)),
    );
    expect(factories, 0);
    expect(bytes(path), before);
    expect(marker.existsSync() ? marker.readAsBytesSync() : null, original);
  }

  void execute(String sql) {
    final db = sqlite3.open(path);
    try {
      db.execute(sql);
    } finally {
      db.close();
    }
  }

  for (final existing in [false, true]) {
    test(
      'Preflight distinguishes first creation from reopen, existing=$existing',
      () async {
        if (existing) {
          final seed = await CoreStorage.open(dataDirectory: directory);
          await seed.close();
        }
        Directory('$path-journal').createSync();
        await expectLater(
          CoreStorage.open(dataDirectory: directory),
          throwsA(
            isA<CoreException>()
                .having((e) => e.code, 'code', CoreErrorCode.storageOpenFailed)
                .having(
                  (e) => e.databaseCreationNotStarted,
                  'before creation',
                  !existing,
                )
                .having(
                  (e) => e.preCreationDirectoryIdentity,
                  'first directory',
                  existing
                      ? null
                      : CoreStorage.inspectDirectoryIdentity(directory),
                ),
          ),
        );
        expect(File(path).existsSync(), existing);
      },
    );
  }

  test('First creation checks the directory before writing a lock', () async {
    final original = Directory('${directory.path}/original')..createSync();
    final other = Directory('${directory.path}/other')..createSync();
    final link = Link('${directory.path}/data')..createSync(original.path);
    final target = Directory(link.path);
    final identity = CoreStorage.inspectDirectoryIdentity(target);
    Future<CoreStorage> retry() => CoreStorage.open(
      dataDirectory: target,
      expectedDirectoryIdentity: identity,
      requireAbsent: true,
    );
    link.updateSync(other.path);
    await expectLater(
      retry(),
      throwsA(coreError(CoreErrorCode.storageOpenFailed)),
    );
    expect(other.listSync(), isEmpty);
    link.deleteSync();
    await expectLater(
      retry(),
      throwsA(coreError(CoreErrorCode.storageOpenFailed)),
    );
    expect(target.existsSync(), isFalse);
    link.createSync(original.path);
    final store = await retry();
    await store.close();
    expect(File('${original.path}/$databaseFileName').existsSync(), isTrue);
  });

  test(
    'First creation checks absence again under the directory lock',
    () async {
      final first = await CoreStorage.open(
        dataDirectory: directory,
        requireAbsent: true,
      );
      await first.close();
      final before = bytes(path);
      await expectLater(
        CoreStorage.open(dataDirectory: directory, requireAbsent: true),
        throwsA(coreError(CoreErrorCode.storageOpenFailed)),
      );
      expect(bytes(path), before);
    },
  );

  test('random data and all sidecars remain byte-identical', () async {
    File(path).writeAsStringSync('private content, not SQLite');
    File('$path-wal').writeAsStringSync('unrecognized private WAL');
    File('$path-shm').writeAsBytesSync([1, 2, 3]);
    File('$path-journal').writeAsBytesSync([4, 5, 6]);
    await rejected(CoreErrorCode.databaseCorrupt);
  });

  for (final suffix in sqliteSuffixes.skip(1)) {
    test('reject orphaned $suffix without creating a database', () async {
      File('$path$suffix').writeAsStringSync('private');
      await rejected(CoreErrorCode.storageOpenFailed);
    });
  }

  test('busy ownership takes precedence over version checks', () async {
    execute('PRAGMA user_version = ${databaseSchemaVersion + 1}');
    final owner = DirectoryOwnership.acquire(directory);
    try {
      await rejected(CoreErrorCode.dataDirectoryBusy);
    } finally {
      owner.release();
    }
    await rejected(CoreErrorCode.unsupportedDatabaseVersion);
  });

  test('future WAL header alone never creates sidecars', () async {
    execute('''
      PRAGMA journal_mode = WAL;
      CREATE TABLE unknown (payload BLOB);
      PRAGMA user_version = ${databaseSchemaVersion + 1};
    ''');
    expect(File(path).readAsBytesSync().sublist(18, 20), [2, 2]);
    expect(bytes(path).values.skip(1), everyElement(isNull));
    await rejected(CoreErrorCode.unsupportedDatabaseVersion);
  });

  for (final sql in [
    'PRAGMA user_version = -1',
    'CREATE TABLE sqliteXalien (secret TEXT)',
    'CREATE TABLE unrelated (secret TEXT)',
  ]) {
    test('reject invalid initial database with $sql', () async {
      execute(sql);
      await rejected(CoreErrorCode.databaseCorrupt);
    });
  }

  for (final version in [1, 2]) {
    final mutations = {
      'wrong version': 'PRAGMA user_version = ${version == 1 ? 2 : 1}',
      'missing table': 'DROP TABLE stored_drafts',
      'extra object': 'CREATE VIEW unrelated AS SELECT 1',
      'extra column': 'ALTER TABLE stored_runs ADD COLUMN unexpected TEXT',
      'missing index': 'DROP INDEX runs_prepared',
      'partial index': '''
        DROP INDEX runs_prepared;
        CREATE INDEX runs_prepared ON stored_runs (prepared_at_us DESC, run_id DESC)
          WHERE logical_ended_at_us IS NULL;
      ''',
      'wrong index owner': '''
        DROP INDEX drafts_updated;
        CREATE INDEX drafts_updated ON stored_profiles (updated_at_us DESC, id DESC);
      ''',
      'wrong index direction': '''
        DROP INDEX runs_prepared;
        CREATE INDEX runs_prepared ON stored_runs (prepared_at_us, run_id DESC);
      ''',
      'missing default reference': '''
        DROP TABLE stored_settings;
        CREATE TABLE stored_settings (
          singleton INTEGER NOT NULL PRIMARY KEY, default_profile_id TEXT,
          diagnostic_history_limit INTEGER NOT NULL);
      ''',
      if (version == 2) ...{
        'missing connections': 'DROP TABLE stored_connections',
        'wrong selection type': '''
          DROP TABLE stored_selection;
          CREATE TABLE stored_selection (
            singleton INTEGER NOT NULL PRIMARY KEY,
            connection_id INTEGER REFERENCES stored_connections(id) ON DELETE SET NULL);
        ''',
        'wrong selection reference': '''
          DROP TABLE stored_selection;
          CREATE TABLE stored_selection (
            singleton INTEGER NOT NULL PRIMARY KEY,
            connection_id TEXT REFERENCES stored_profiles(id) ON DELETE SET NULL);
        ''',
        'wrong deletion rule': '''
          DROP TABLE stored_selection;
          CREATE TABLE stored_selection (
            singleton INTEGER NOT NULL PRIMARY KEY,
            connection_id TEXT REFERENCES stored_connections(id) ON DELETE CASCADE);
        ''',
      },
    };
    for (final entry in mutations.entries) {
      test('reject v$version with ${entry.key} before executor', () async {
        final db = GeneratedHelper().databaseForVersion(
          NativeDatabase(File(path)),
          version,
        );
        try {
          await db.customSelect('SELECT 1').get();
        } finally {
          await db.close();
        }
        preflight(path);
        execute(entry.value);
        await rejected(CoreErrorCode.databaseCorrupt);
      });
    }
  }

  for (final initial in ['empty directory', 'empty v0']) {
    test('create v2 from $initial and reopen without migration', () async {
      if (initial == 'empty v0') execute('PRAGMA user_version = 0');
      void inspect() {
        final db = sqlite3.open(path, mode: OpenMode.readOnly);
        try {
          expect(db.userVersion, 2);
          expect(
            db.select('PRAGMA integrity_check').single.values.single,
            'ok',
          );
          expect(db.select('PRAGMA foreign_key_check'), isEmpty);
          expect(db.select('SELECT * FROM stored_settings'), isEmpty);
          expect(db.select('SELECT * FROM stored_connections'), isEmpty);
          expect(db.select('SELECT * FROM stored_selection').single, {
            'singleton': 1,
            'connection_id': null,
          });
        } finally {
          db.close();
        }
      }

      final first = await CoreStorage.open(dataDirectory: directory);
      await first.close();
      inspect();
      final second = await CoreStorage.open(dataDirectory: directory);
      await second.close();
      inspect();
      final third = await openStorage(
        directory,
        hooks: StorageHooks(
          afterCreate: () => fail('repeated creation'),
          afterConnectionTable: (_) async => fail('unexpected upgrade'),
        ),
      );
      await third.close();
      inspect();
    });
  }

  for (final journal in ['wal', 'journal']) {
    test(
      'isolation preserves rejected real $journal, including committed WAL version',
      () async {
        final child = await Peer.start(journal, directory);
        try {
          expect(await child.line(), 'ready');
          child.send('crash');
          await child.finish(23);
          expect(
            File('$path-${journal == 'wal' ? 'wal' : 'journal'}').lengthSync(),
            greaterThan(0),
          );
          if (journal == 'wal') {
            // The main header is still 0; the future version lives in the WAL.
            final header = File(path).readAsBytesSync();
            expect(
              header.length < 64 || header.sublist(60, 64).every((v) => v == 0),
              isTrue,
            );
          } else {
            expect(File('$path-journal').readAsBytesSync().take(8), [
              0xd9,
              0xd5,
              0x05,
              0xf9,
              0x20,
              0xa1,
              0x63,
              0xd7,
            ]);
          }
          await rejected(CoreErrorCode.unsupportedDatabaseVersion);
        } finally {
          await child.dispose();
        }
      },
    );
  }

  test(
    'valid WAL sidecars are supported and accepted data is visible',
    () async {
      final storage = await CoreStorage.open(dataDirectory: directory);
      await storage.close();
      final child = await Peer.start('wal-supported', directory);
      try {
        expect(await child.line(), 'ready');
        child.send('crash');
        await child.finish(23);
        final opened = await CoreStorage.open(dataDirectory: directory);
        await (opened as StorageHandle).useDatabase((database) async {
          expect(
            (await database.select(database.storedDrafts).get()).single.title,
            'WAL',
          );
        });
        await opened.close();
      } finally {
        await child.dispose();
      }
    },
  );

  test('invalid host input and I/O failures stay safe and do not masquerade as busy', () async {
    await expectLater(
      CoreStorage.open(dataDirectory: Directory('')),
      throwsA(coreError(CoreErrorCode.invalidInput)),
    );
    final file = File('${directory.path}/ordinary-file')
      ..writeAsStringSync('secret');
    await expectLater(
      CoreStorage.open(dataDirectory: Directory(file.path)),
      throwsA(coreError(CoreErrorCode.storageOpenFailed)),
    );
    try {
      await openStorage(
        directory,
        hooks: StorageHooks(
          executorFactory: (_) =>
              throw const FileSystemException('SECRET path payload'),
        ),
      );
      fail('Expected open failure');
    } on CoreException catch (e) {
      expect(e.code, CoreErrorCode.storageOpenFailed);
      expect(e.databaseCreationNotStarted, isFalse);
      expect(e.failedOpenIdentity, isNull);
      expect(e.toString(), 'CoreException(storage_open_failed)');
    }
    final storage = await CoreStorage.open(dataDirectory: directory);
    await storage.close();
  });

  for (final resource in [
    databaseFileName,
    ownershipFileName,
    '$databaseFileName-wal',
  ]) {
    test('reject resource symlink $resource outside owned directory', () async {
      final outside = directory.parent.createTempSync('meshchan-outside-test-');
      try {
        final target = File('${outside.path}/target')
          ..writeAsStringSync('private');
        Link('${directory.path}/$resource').createSync(target.path);
        await rejected(CoreErrorCode.storageOpenFailed);
        expect(target.readAsStringSync(), 'private');
      } finally {
        outside.deleteSync(recursive: true);
      }
    });
    test(
      'reject resource hard link $resource outside owned directory',
      () async {
        final outside = directory.parent.createTempSync(
          'meshchan-hardlink-test-',
        );
        try {
          final target = File('${outside.path}/target')
            ..writeAsStringSync('private');
          final linked = Process.runSync('/bin/ln', [
            target.path,
            '${directory.path}/$resource',
          ]);
          expect(linked.exitCode, 0, reason: '${linked.stderr}');
          await rejected(CoreErrorCode.storageOpenFailed);
          expect(target.readAsStringSync(), 'private');
        } finally {
          outside.deleteSync(recursive: true);
        }
      },
    );
  }
}
