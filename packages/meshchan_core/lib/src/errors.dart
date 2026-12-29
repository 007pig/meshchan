/// Stable business/storage categories, independent of enum order or spelling.
enum CoreErrorCode {
  invalidInput('invalid_input'),
  notFound('not_found'),
  conflict('conflict'),
  dataDirectoryBusy('data_directory_busy'),
  storageOpenFailed('storage_open_failed'),
  storageReadFailed('storage_read_failed'),
  storageWriteFailed('storage_write_failed'),
  unsupportedDatabaseVersion('unsupported_database_version'),
  databaseCorrupt('database_corrupt');

  const CoreErrorCode(this.code);
  final String code;
}

/// Safe default description; no original exception, stack, or user input.
final class CoreException implements Exception {
  const CoreException(
    this.code, {
    this.cleanupUnconfirmed = false,
    this.preCreationDirectoryIdentity,
    this.failedOpenIdentity,
  });
  final CoreErrorCode code;

  /// Resources may still be owned. The host must not report a completed close.
  /// This flag never includes native error text or changes the primary category.
  final bool cleanupUnconfirmed;

  /// This opener failed to acquire ownership or failed preflight with no
  /// database. It never attempted creation and has no outstanding ownership.
  /// A retry must still check database absence under its own lock.
  final String? preCreationDirectoryIdentity;
  bool get databaseCreationNotStarted => preCreationDirectoryIdentity != null;

  /// Opaque identity observed under the original lock after failed creation.
  /// Only for validating a retry. Never log it or treat it as ownership.
  final String? failedOpenIdentity;

  @override
  String toString() =>
      'CoreException(${code.code}${cleanupUnconfirmed ? ", cleanup_unconfirmed" : ""})';
}
