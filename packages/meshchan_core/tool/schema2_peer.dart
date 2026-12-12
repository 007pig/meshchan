// Internal, file-backed verification peer for tool/verify_schema2.py.
import 'dart:io';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshchan_core/src/storage/codec.dart';
import 'package:meshchan_core/src/storage/database.dart';
import 'package:meshchan_core/src/storage/ownership.dart';
import 'package:meshchan_core/src/storage/storage.dart';
import 'package:sqlite3/sqlite3.dart';

void _check(bool ok) {
  if (!ok) throw StateError('Schema 2 verification failed.');
}

Future<void> failUpgrade(Directory directory, {required bool lateFault}) async {
  var injected = false;
  Future<void> fail(CoreDatabase db) async {
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('stored_connections','stored_selection')",
        )
        .get();
    _check(version.read<int>('user_version') == (lateFault ? 2 : 1));
    _check(tables.length == (lateFault ? 2 : 1));
    _check((await db.select(db.storedConnections).get()).isEmpty);
    if (lateFault) _check(await _pointer(db) == null);
    injected = true;
    throw StateError('Injected upgrade failure.');
  }

  try {
    final unexpected = await openStorage(
      directory,
      hooks: StorageHooks(
        afterConnectionTable: lateFault ? null : fail,
        beforeUpgradeCommit: lateFault ? fail : null,
      ),
    );
    await unexpected.close();
    throw StateError('Upgrade unexpectedly succeeded.');
  } on CoreException catch (error) {
    _check(
      injected &&
          error.code == CoreErrorCode.storageOpenFailed &&
          !error.cleanupUnconfirmed,
    );
  }
  DirectoryOwnership.acquire(directory).release();
}

Future<LocalId?> _pointer(CoreDatabase db) async =>
    decodeSelection(await db.select(db.storedSelection).getSingle()).id;

final class _Rollback implements Exception {}

Future<void> _abort(CoreDatabase db, Future<void> Function() change) async {
  try {
    await db.transaction(() async {
      await change();
      throw _Rollback();
    });
  } on _Rollback {
    return;
  }
}

Future<void> exerciseConnections(Directory directory) async {
  Future<void> owned(Future<void> Function(CoreDatabase) action) async {
    final storage = await openStorage(directory) as StorageHandle;
    try {
      await storage.useDatabase(action);
    } finally {
      await storage.close();
    }
  }

  final id = LocalId('a' * 32);
  final other = LocalId('b' * 32);
  final variants = [
    UsbConnectionContent(name: '\u0000 串口😀 ', portPath: ' /synthetic/串口 😀 '),
    TcpConnectionContent(name: 'TCP', host: 'MiXeD.Example.', port: 1),
    TcpConnectionContent(
      name: 'TCP renamed',
      host: 'MiXeD.Example.',
      port: 65535,
    ),
    BleConnectionContent(name: 'BLE'),
    BleConnectionContent(name: 'BLE', hint: ''),
    BleConnectionContent(name: 'BLE', hint: ' 中文\u0000😀\r\n'),
  ];
  Future<void> verify(CoreDatabase db, SavedConnection? expected) async {
    _check(await _pointer(db) == expected?.id);
    final rows = await db.select(db.storedConnections).get();
    if (expected == null) {
      _check(rows.isEmpty);
    } else {
      final actual = decodeConnection(rows.single);
      _check(actual.id == expected.id);
      _check(rows.single == encodeConnection(expected));
      _check(rows.single == encodeConnection(actual));
    }
  }

  await owned((db) async {
    await verify(db, null);
    try {
      await db
          .update(db.storedSelection)
          .write(encodeSelection(LastUsedConnection(id)));
      throw StateError('Dangling reference accepted.');
    } on SqliteException catch (error) {
      _check(error.extendedResultCode == 787); // SQLITE_CONSTRAINT_FOREIGNKEY
    }
  });

  for (final content in variants) {
    final saved = SavedConnection(id: id, content: content);
    final alternate = SavedConnection(id: other, content: content);
    await owned((db) async {
      await _abort(db, () async {
        await db.into(db.storedConnections).insert(encodeConnection(saved));
      });
    });
    await owned((db) async {
      await verify(db, null);
      await db.into(db.storedConnections).insert(encodeConnection(saved));
      await db.into(db.storedConnections).insert(encodeConnection(alternate));
      _check(await _pointer(db) == null);
      await db
          .update(db.storedSelection)
          .write(encodeSelection(LastUsedConnection(id)));
      await _abort(db, () async {
        await db
            .update(db.storedSelection)
            .write(encodeSelection(LastUsedConnection(other)));
        _check(await _pointer(db) == other);
      });
      await (db.delete(
        db.storedConnections,
      )..where((t) => t.id.equals(other.value))).go();
      await verify(db, saved);
    });
    final edited = saved.replace(
      content is UsbConnectionContent ? variants.last : variants.first,
    );
    await owned((db) async {
      await verify(db, saved);
      await _abort(db, () async {
        await db
            .update(db.storedConnections)
            .replace(encodeConnection(edited).toCompanion(false));
        await verify(db, edited);
      });
    });
    await owned((db) async {
      await verify(db, saved);
      await db
          .update(db.storedConnections)
          .replace(encodeConnection(edited).toCompanion(false));
    });
    await owned((db) async {
      await verify(db, edited);
      await db
          .update(db.storedConnections)
          .replace(encodeConnection(saved).toCompanion(false));
      await _abort(db, () async {
        await db.delete(db.storedConnections).go();
        await verify(db, null);
      });
    });
    await owned((db) async {
      await verify(db, saved);
      await db.delete(db.storedConnections).go();
    });
    await owned((db) => verify(db, null));
  }
}

Future<void> main(List<String> args) async {
  final directory = Directory(args[1]);
  switch (args.first) {
    case 'open':
      await (await CoreStorage.open(dataDirectory: directory)).close();
    case 'partial':
    case 'rollback':
      await failUpgrade(directory, lateFault: args.first == 'rollback');
    case 'exercise':
      await exerciseConnections(directory);
    default:
      throw ArgumentError('Unknown schema verification action.');
  }
}
