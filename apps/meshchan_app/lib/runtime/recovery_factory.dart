import 'dart:io';

import 'package:meshchan_core/meshchan_core.dart' show CoreStorage;

import '../ble/ble_discovery.dart';
import '../host_bootstrap.dart';
import 'controller.dart';

/// Keeps the normal launch's directory and resource gates across retries.
final class RuntimeRecoveryFactory {
  RuntimeRecoveryFactory({
    required this.resolve,
    required this.bootstrap,
    required this.discovery,
  });

  final Future<String> Function() resolve;
  final HostResourceBootstrap bootstrap;
  final BleDiscoveryOwner discovery;
  String? _original, _initialIdentity, _directoryIdentity;

  // A later failed retry must never turn a missing store into a first launch.
  bool _mayInitialize = false;

  Future<FileSystemEntityType> _databaseType(String path) =>
      FileSystemEntity.type('$path/meshchan.sqlite', followLinks: false);

  Future<String> initialDirectory() async {
    final path = await resolve();
    final type = await _databaseType(path);
    _mayInitialize = type == FileSystemEntityType.notFound;
    if (_mayInitialize && await Directory(path).exists()) {
      // A rejected spawn cannot report even the empty directory's identity.
      _directoryIdentity = CoreStorage.inspectDirectoryIdentity(
        Directory(path),
      );
    }
    if (type == FileSystemEntityType.file) {
      // A rejected spawn leaves no Worker to report the original identity.
      _initialIdentity = CoreStorage.inspectIdentity(Directory(path));
    }
    return _original = path;
  }

  bool permitted() => !bootstrap.stopped && _original != null;

  RuntimeController create(RuntimeController source) {
    final reportedIdentity = source.storeIdentity;
    final identity =
        reportedIdentity ??
        _initialIdentity ??
        source.openFailure?.failedOpenIdentity;
    final retired = source.retirement;
    // Ownership acquisition and preflight can fail before creation.
    // This evidence can preserve an existing permission, never grant one.
    final preCreationDirectory =
        source.openFailure?.preCreationDirectoryIdentity;
    // The first Worker may have created the directory itself.
    _directoryIdentity ??= preCreationDirectory;
    final expectedDirectory = identity == null ? _directoryIdentity : null;
    if (retired.spawnPending ||
        identity != null ||
        (retired.workerWasSpawned && preCreationDirectory == null)) {
      _mayInitialize = false;
    }
    return RuntimeController(
      inheritedCommands: retired.commands,
      expectedIdentity: identity,
      expectedDirectoryIdentity: expectedDirectory,
      requireAbsent: identity == null,
      bleDiscovery: discovery,
      prepareForResources: bootstrap.prepare,
      resolveDirectory: () async {
        final path = await resolve();
        if (bootstrap.stopped ||
            path != _original ||
            (expectedDirectory != null &&
                CoreStorage.inspectDirectoryIdentity(Directory(path)) !=
                    expectedDirectory)) {
          throw StateError('Original storage is unavailable.');
        }
        // Once known, Core checks the exact identity under its ownership lock.
        if (reportedIdentity == null) {
          final type = await _databaseType(path);
          // Only a verified identity authorizes reopening an existing file.
          // A first creation requires both prior permission and an empty path.
          final allowed = identity != null
              ? type == FileSystemEntityType.file
              : _mayInitialize && type == FileSystemEntityType.notFound;
          if (!allowed) {
            throw StateError('Original storage is unavailable.');
          }
        }
        return path;
      },
    );
  }
}
