import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:meshcore_link/meshcore_link.dart' show CompanionTransport;

import '../errors.dart';
import '../history/history_repository.dart';
import '../history/history_store.dart';
import '../repositories.dart';
import '../repositories/connection_repository.dart';
import '../repositories/draft_repository.dart';
import '../repositories/profile_repository.dart';
import '../repositories/settings_repository.dart';
import '../models/effective_parameters.dart';
import '../parameter_resolver.dart' as resolver;
import '../values.dart';
import '../profile_validation.dart';
import '../validation.dart';
import '../recording/recording.dart';
import '../recording/recovery.dart';
import 'database.dart';
import 'ownership.dart';
import 'preflight.dart';

/// A host-owned lifecycle. No SQL executor or bypass is exposed by the public
/// entry. Use one handle on its opening isolate; other isolates may call open
/// independently and are arbitrated by the same OS lock.
abstract interface class CoreStorage {
  /// A first-launch retry can require an absent database under the lock.
  /// A reopen can instead require a previously observed [expectedIdentity].
  static Future<CoreStorage> open({
    required Directory dataDirectory,
    String? expectedIdentity,
    String? expectedDirectoryIdentity,
    bool requireAbsent = false,
  }) => openStorage(
    dataDirectory,
    expectedIdentity: expectedIdentity,
    expectedDirectoryIdentity: expectedDirectoryIdentity,
    requireAbsent: requireAbsent,
  );

  /// Pins an existing directory even before it contains a database.
  static String inspectDirectoryIdentity(Directory dataDirectory) =>
      DirectoryOwnership.inspectDirectoryIdentity(dataDirectory);

  /// Observes an existing directory and database without opening SQLite or
  /// acquiring ownership. Pass the result to [open] for validation under lock.
  static String inspectIdentity(Directory dataDirectory) =>
      DirectoryOwnership.inspectIdentity(dataDirectory);

  /// Opaque, process-local comparison value. Never a release or lock receipt.
  static String? identityOf(CoreStorage? storage) =>
      storage is StorageHandle ? storage._identity : null;

  StorageState get state;

  /// Persistent drafts bound to this handle. Getting it performs no I/O.
  /// Close rejects new calls and waits for already admitted operations.
  DraftRepository get drafts;

  /// Stable offline repositories on this same owned connection.
  ProfileRepository get profiles;
  ConnectionRepository get connections;
  SettingsRepository get settings;

  /// Stable history access on this owner/connection; getting it performs no I/O.
  DiagnosticHistory get history;

  /// Resolves a consistent profile/settings snapshot and validates invocation
  /// bytes without device I/O or writes. The result is not a safe run snapshot.
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest request,
  );

  /// Admits one entire finite operation before any asynchronous work. The
  /// transport factory must return a fresh, unused transport and is invoked
  /// only after prepared commits. No port hint authorizes this factory.
  /// Invalid input or a closing handle is rejected before device construction.
  /// [beforeRegistration] runs synchronously inside the transaction before
  /// each candidate insert. Throw to decline registration without opening a
  /// transport. The callback must only consult existing facts.
  RecordedOperation record({
    void Function()? beforeRegistration,
    RecordingEvidence? evidence,
    required EffectiveParameters parameters,
    required String appVersion,
    required CompanionTransport Function() createTransport,
    List<RecordingSubscription> subscriptions = const [],
  });
  Future<void> close();
}

enum StorageState { open, closing, closed, closeUnconfirmed }

/// Package-internal fault seams. The factory is invoked only after ownership
/// and successful preflight. Returned executors transfer close responsibility.
final class StorageHooks {
  const StorageHooks({
    this.executorFactory,
    this.afterCreate,
    this.afterConnectionTable,
    this.beforeUpgradeCommit,
    this.draftId,
    this.profileId,
    this.connectionId,
    this.runId,
    this.clock,
  });
  final FutureOr<QueryExecutor> Function(File file)? executorFactory;
  final FutureOr<void> Function()? afterCreate;
  final Future<void> Function(CoreDatabase)? afterConnectionTable;
  final Future<void> Function(CoreDatabase)? beforeUpgradeCommit;
  final LocalId Function()? draftId;
  final LocalId Function()? profileId;
  final LocalId Function()? connectionId;
  final LocalId Function()? runId;
  final DateTime Function()? clock;
}

// Strongly retain ambiguous failures, including their native connections. Never
// silently free their reservation or rely on GC/finalizers as close evidence.
final _quarantined = <Object>[];

Future<CoreStorage> openStorage(
  Directory requested, {
  String? expectedIdentity,
  String? expectedDirectoryIdentity,
  bool requireAbsent = false,
  StorageHooks hooks = const StorageHooks(),
}) async {
  if (requested.path.trim().isEmpty || requested.path.contains('\u0000')) {
    throw const CoreException(CoreErrorCode.invalidInput);
  }
  DirectoryOwnership? owner;
  CoreDatabase? db;
  QueryExecutor? executor;
  var absentAtOpen = false;
  var executorStarted = false;
  try {
    owner = DirectoryOwnership.acquire(
      requested,
      expectedIdentity: expectedIdentity,
      expectedDirectoryIdentity: expectedDirectoryIdentity,
    );
    final path = p.join(owner.directory, databaseFileName);
    if (expectedIdentity != null &&
        (owner.storeIdentity != expectedIdentity ||
            File(path).lengthSync() == 0)) {
      throw const CoreException(CoreErrorCode.storageOpenFailed);
    }
    absentAtOpen =
        expectedIdentity == null &&
        FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.notFound;
    if (requireAbsent && !absentAtOpen) {
      throw const CoreException(CoreErrorCode.storageOpenFailed);
    }
    preflight(path);
    final marker = File(p.join(owner.directory, markerFileName));
    requireRegularOrAbsent(marker.path);
    marker.writeAsStringSync(
      jsonEncode({
        'pid': pid,
        'openedAt': DateTime.now().toUtc().toIso8601String(),
      }),
      flush: true,
    );
    // Even a failed executor construction may leave a database on disk.
    executorStarted = true;
    executor =
        await (hooks.executorFactory?.call(File(path)) ??
            NativeDatabase(
              File(path),
              setup: (connection) {
                connection.execute('PRAGMA foreign_keys = ON');
                connection.execute('PRAGMA journal_mode = DELETE');
                connection.execute('PRAGMA synchronous = FULL');
              },
            ));
    db = CoreDatabase(
      executor,
      afterCreate: hooks.afterCreate,
      afterConnectionTable: hooks.afterConnectionTable,
      beforeUpgradeCommit: hooks.beforeUpgradeCommit,
    );
    // Required even for injected executors. No successful lazy-open handle.
    await db.customStatement('PRAGMA foreign_keys = ON');
    final foreignKeys = await db
        .customSelect('PRAGMA foreign_keys')
        .getSingle();
    if (foreignKeys.read<int>('foreign_keys') != 1) {
      throw const CoreException(CoreErrorCode.storageOpenFailed);
    }
    await db.customSelect('SELECT 1').get();
    await recoverRuns(db, clock: hooks.clock);
    final handle = StorageHandle._(owner, db, hooks);
    if (hooks.executorFactory == null) handle._identity = owner.storeIdentity;
    // Recovery errors still fail open. Maintenance errors are independent safe
    // reports on an otherwise usable handle, including partial committed work.
    await handle.requestHistoryMaintenance(afterStartupRecovery: true);
    return handle;
  } catch (error) {
    final primary = classifyStorageError(
      error,
      CoreErrorCode.storageOpenFailed,
    );
    var unconfirmed = primary.cleanupUnconfirmed;
    try {
      if (db != null) {
        await db.close();
      } else if (executor != null) {
        await executor.close();
      }
    } catch (_) {
      unconfirmed = true;
    }
    String? failedOpenIdentity;
    if (!unconfirmed && absentAtOpen && executorStarted && owner != null) {
      // Observe the file before releasing the original directory lock. A
      // failed lookup must neither obscure the open error nor skip release.
      try {
        failedOpenIdentity = owner.storeIdentity;
      } catch (_) {
        // Creation may have failed before any file appeared.
      }
    }
    if (!unconfirmed) {
      try {
        owner?.release();
      } catch (_) {
        unconfirmed = true;
      }
    }
    if (unconfirmed) _quarantined.add((owner, db, executor));
    // A confirmed lock acquisition failure precedes SQLite. It does not
    // prove the database is absent, so a first creation still checks under lock.
    String? preCreationDirectory;
    if (!unconfirmed && !executorStarted) {
      if (owner == null) {
        preCreationDirectory = primary.preCreationDirectoryIdentity;
      } else if (absentAtOpen) {
        preCreationDirectory = owner.directoryIdentity;
      }
    }
    throw CoreException(
      primary.code,
      cleanupUnconfirmed: unconfirmed,
      preCreationDirectoryIdentity: preCreationDirectory,
      failedOpenIdentity: unconfirmed ? null : failedOpenIdentity,
    );
  }
}

/// Internal access for repositories and fixtures. Every operation must
/// return a Future spanning all its queries/transactions; never retain [db].
final class StorageHandle implements CoreStorage {
  StorageHandle._(this._owner, this._db, StorageHooks hooks) {
    _hooks = hooks;
    drafts = PersistentDraftRepository(
      this,
      generateId: hooks.draftId,
      clock: hooks.clock,
    );
    profiles = PersistentProfileRepository(
      this,
      generateId: hooks.profileId,
      clock: hooks.clock,
    );
    connections = PersistentConnectionRepository(
      this,
      generateId: hooks.connectionId,
    );
    settings = PersistentSettingsRepository(this);
    history = PersistentDiagnosticHistory(this, clock: hooks.clock);
  }
  String? _identity;
  final DirectoryOwnership _owner;
  final CoreDatabase _db;
  late final StorageHooks _hooks;
  @override
  late final DraftRepository drafts;
  @override
  late final ProfileRepository profiles;
  @override
  late final ConnectionRepository connections;
  @override
  late final SettingsRepository settings;
  @override
  late final DiagnosticHistory history;

  final _pinnedRuns = <LocalId>{};
  int _historyRevision = 0;
  Future<HistoryMaintenanceReport>? _maintenance;
  bool _maintenanceRequested = false;
  int _maintenanceRevision = -1;
  HistoryMaintenanceReport? latestHistoryMaintenance;
  HistoryMaintenanceReport? historyMaintenanceFailure;
  int historyMaintenanceFailureCount = 0;

  bool isRunPinned(LocalId id) => _pinnedRuns.contains(id);

  // Called within a mutating transaction before commit. A rollback may cause an
  // unnecessary rescan, but no worker can observe a commit with stale rank.
  void invalidateHistorySelection() => _historyRevision++;

  void acknowledgeHistoryMaintenanceFailures() {
    historyMaintenanceFailure = null;
    historyMaintenanceFailureCount = 0;
  }

  Future<HistoryMaintenanceReport> waitForHistoryMaintenance() =>
      _maintenance ?? Future.value(latestHistoryMaintenance!);

  /// Internal continuation of an existing admission (also used before open
  /// publishes the handle). Register synchronously, even while closing; never
  /// reenter useDatabase after the triggering admission has been released.
  Future<HistoryMaintenanceReport> requestHistoryMaintenance({
    bool afterStartupRecovery = false,
  }) {
    if (_maintenance != null) {
      if (_maintenanceRevision != _historyRevision) {
        _maintenanceRequested = true;
      }
      return _maintenance!;
    }
    _maintenanceRequested = true;
    final completion = Completer<HistoryMaintenanceReport>();
    _maintenance = completion.future;
    _active++;
    unawaited(_runMaintenance(completion, afterStartupRecovery));
    return completion.future;
  }

  Future<void> _runMaintenance(
    Completer<HistoryMaintenanceReport> completion,
    bool afterStartupRecovery,
  ) async {
    var deleted = 0;
    late HistoryMaintenanceReport report;
    try {
      do {
        _maintenanceRequested = false;
        _maintenanceRevision = _historyRevision;
        final pass = await pruneHistory(
          _db,
          isPinned: isRunPinned,
          revision: () => _historyRevision,
          afterStartupRecovery: afterStartupRecovery,
        );
        afterStartupRecovery = false;
        deleted += pass.deletedCount;
        report = HistoryMaintenanceReport(
          state: pass.state,
          deletedCount: deleted,
          historyLimit: pass.historyLimit,
          deferredCount: pass.deferredCount,
          error: pass.error,
        );
        if (report.state == HistoryMaintenanceState.failed) {
          historyMaintenanceFailure = report;
          historyMaintenanceFailureCount++;
          // No failure spin, even if requests arrived during this failed pass.
          break;
        }
      } while (_maintenanceRequested);
      latestHistoryMaintenance = report;
      completion.complete(report);
    } finally {
      _maintenanceRequested = false;
      _maintenance = null;
      if (--_active == 0) _idle?.complete();
    }
  }

  @override
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest request,
  ) => resolver.resolveParameters(this, request);

  @override
  RecordedOperation record({
    void Function()? beforeRegistration,
    RecordingEvidence? evidence,
    required EffectiveParameters parameters,
    required String appVersion,
    required CompanionTransport Function() createTransport,
    List<RecordingSubscription> subscriptions = const [],
  }) {
    validateEffectiveParameters(parameters);
    requireValid(appVersion.trim().isNotEmpty);
    validateUnicode(appVersion);
    if (_state != StorageState.open) {
      throw const CoreException(CoreErrorCode.storageWriteFailed);
    }
    final recording = Recording(
      evidence: evidence,
      input: parameters,
      appVersion: appVersion,
      createTransport: createTransport,
      subscriptions: subscriptions,
      generateId: _hooks.runId,
      clock: _hooks.clock,
      onRegistered: _pinnedRuns.add,
      onChanged: invalidateHistorySelection,
      onCommitted: (run) {
        if (eligibleHistory(run)) requestHistoryMaintenance();
      },
    );
    _active++;
    // This admission is deliberately outside useDatabase's row classification:
    // all device/host boundaries are observed by the recording coordinator.
    unawaited(
      recording.run(_db, beforeRegistration: beforeRegistration).whenComplete(
        () {
          final id = recording.runId;
          if (id != null) {
            _pinnedRuns.remove(id);
            invalidateHistorySelection();
            requestHistoryMaintenance();
          }
          if (--_active == 0) _idle?.complete();
        },
      ),
    );
    return recording;
  }

  StorageState _state = StorageState.open;
  int _active = 0;
  Completer<void>? _idle;
  Future<void>? _closing;

  @override
  StorageState get state => _state;

  Future<T> useDatabase<T>(
    Future<T> Function(CoreDatabase db) action, {
    CoreErrorCode failureCode = CoreErrorCode.storageReadFailed,
  }) async {
    if (_state != StorageState.open) {
      throw CoreException(failureCode);
    }
    _active++;
    try {
      return await action(_db);
    } catch (error) {
      // Generated row readers cast SQLite values before typed codecs run.
      if (error is TypeError || error is FormatException) {
        throw const CoreException(CoreErrorCode.databaseCorrupt);
      }
      throw classifyStorageError(error, failureCode);
    } finally {
      if (--_active == 0) _idle?.complete();
    }
  }

  @override
  Future<void> close() {
    if (_closing != null) return _closing!;
    _state = StorageState.closing;
    return _closing = _close();
  }

  Future<void> _close() async {
    try {
      if (_active != 0) {
        _idle = Completer<void>();
        await _idle!.future;
      }
      await _db.close();
      _owner.release();
      _state = StorageState.closed;
    } catch (_) {
      _state = StorageState.closeUnconfirmed;
      _quarantined.add(this);
      throw const CoreException(
        CoreErrorCode.storageWriteFailed,
        cleanupUnconfirmed: true,
      );
    }
  }
}
