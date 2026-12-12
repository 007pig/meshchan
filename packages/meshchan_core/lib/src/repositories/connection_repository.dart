import 'dart:async';

import 'package:drift/drift.dart';

import '../errors.dart';
import '../models/saved_connection.dart';
import '../repositories.dart';
import '../storage/codec.dart';
import '../storage/database.dart';
import '../storage/storage.dart';
import '../values.dart';
import 'write_support.dart';

final class PersistentConnectionRepository implements ConnectionRepository {
  PersistentConnectionRepository(
    this._storage, {
    LocalId Function()? generateId,
  }) : _generateId = generateId ?? randomLocalId;

  final StorageHandle _storage;
  final LocalId Function() _generateId;

  Future<T> _write<T>(Future<T> Function(CoreDatabase db) action) =>
      _storage.useDatabase(
        (db) => db.transaction(() => action(db)),
        failureCode: CoreErrorCode.storageWriteFailed,
      );

  void _requireOne(int count) {
    if (count != 1) throw const CoreException(CoreErrorCode.storageWriteFailed);
  }

  Future<SavedConnection?> _find(CoreDatabase db, LocalId id) async {
    final row = await (db.select(
      db.storedConnections,
    )..where((t) => t.id.equals(id.value))).getSingleOrNull();
    return row == null ? null : decodeConnection(row);
  }

  Future<SavedConnection> _read(CoreDatabase db, LocalId id) async =>
      await _find(db, id) ??
      (throw const CoreException(CoreErrorCode.notFound));

  @override
  Future<SavedConnection> read(LocalId id) =>
      _storage.useDatabase((db) => _read(db, id));

  @override
  Future<Page<SavedConnection, LocalId>> list({
    PageSize? size,
    LocalId? after,
  }) => _storage.useDatabase((db) async {
    final limit = (size ?? PageSize()).value;
    final query = db.select(db.storedConnections);
    if (after != null) query.where((t) => t.id.isBiggerThanValue(after.value));
    query
      ..orderBy([(t) => OrderingTerm.asc(t.id)])
      ..limit(limit + 1);
    final rows = (await query.get()).map(decodeConnection).toList();
    return Page(
      items: rows.take(limit),
      nextCursor: rows.length > limit ? rows[limit - 1].id : null,
    );
  });

  @override
  Future<SavedConnection> save(
    ConnectionContent content, {
    LocalId? id,
  }) => _write((db) async {
    final table = db.storedConnections;
    if (id != null) {
      final saved = (await _read(db, id)).replace(content);
      // UPDATE skips absent fields. Keep even the null fields on a type change.
      final row = encodeConnection(saved).toCompanion(false);
      _requireOne(
        await (db.update(
          table,
        )..where((t) => t.id.equals(id.value))).write(row),
      );
      return saved;
    }
    for (var attempt = 0; attempt < 8; attempt++) {
      final saved = SavedConnection(
        id: writeDependency(_generateId),
        content: content,
      );
      final row = await db
          .into(table)
          .insertReturningOrNull(
            encodeConnection(saved),
            onConflict: DoNothing(target: [table.id]),
          );
      if (row != null) return decodeConnection(row);
    }
    throw const CoreException(CoreErrorCode.storageWriteFailed);
  });

  @override
  Future<void> delete(LocalId id) => _write((db) async {
    await _read(db, id);
    // The enabled foreign key clears only a matching selection.
    _requireOne(
      await (db.delete(
        db.storedConnections,
      )..where((t) => t.id.equals(id.value))).go(),
    );
  });

  Future<LastUsedConnection> _selection(CoreDatabase db) async {
    final rows = await (db.select(db.storedSelection)..limit(2)).get();
    if (rows.length != 1) {
      throw const CoreException(CoreErrorCode.databaseCorrupt);
    }
    return decodeSelection(rows.single);
  }

  @override
  Future<LastUsedConnection> lastUsed() => _storage.useDatabase(_selection);

  @override
  Future<SavedConnection?> restore() => _storage.useDatabase(
    (db) => db.transaction(() async {
      final id = (await _selection(db)).id;
      if (id == null) return null;
      return _find(db, id);
    }),
  );

  @override
  Future<LastUsedConnection> confirm(
    SavedConnection expected, {
    FutureOr<bool> Function()? beginCommit,
  }) => _write((db) async {
    final current = await _read(db, expected.id);
    if (encodeConnection(current) != encodeConnection(expected)) {
      throw const CoreException(CoreErrorCode.conflict);
    }
    final selection = (await _selection(db))
        .afterConfirmedUse(savedSource: current);
    _requireOne(
      await (db.update(
        db.storedSelection,
      )..where((t) => t.singleton.equals(1))).write(encodeSelection(selection)),
    );
    if (beginCommit != null) {
      final bool granted;
      try {
        final decision = beginCommit();
        granted = decision is bool ? decision : await decision;
      } catch (_) {
        throw const CoreException(CoreErrorCode.storageWriteFailed);
      }
      if (!granted) throw const CoreException(CoreErrorCode.conflict);
    }
    return selection;
  });
}
