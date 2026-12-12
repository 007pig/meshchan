import 'package:meshcore_link/meshcore_link.dart'
    show TcpTarget, UsbSerialTarget;

import '../errors.dart';
import '../validation.dart';
import '../values.dart';

/// Editable offline data. The subtype determines all transport fields.
sealed class ConnectionContent {
  ConnectionContent({required this.name}) {
    validateUnicode(name);
    requireValid(name.trim().isNotEmpty);
  }

  final String name;
}

// Borrow Link's syntax checks without retaining a runtime target.
void _validateEndpoint(void Function() validate) {
  try {
    validate();
  } on ArgumentError {
    throw const CoreException(CoreErrorCode.invalidInput);
  }
}

final class UsbConnectionContent extends ConnectionContent {
  UsbConnectionContent({required super.name, required this.portPath}) {
    validateUnicode(portPath);
    _validateEndpoint(() => UsbSerialTarget(portPath: portPath));
  }

  final String portPath;
}

final class TcpConnectionContent extends ConnectionContent {
  TcpConnectionContent({
    required super.name,
    required this.host,
    required this.port,
  }) {
    validateUnicode(host);
    _validateEndpoint(() => TcpTarget(host: host, port: port));
  }

  final String host;
  final int port;
}

final class BleConnectionContent extends ConnectionContent {
  BleConnectionContent({required super.name, this.hint}) {
    if (hint != null) validateUnicode(hint!);
  }

  /// User-written recognition text only. Never a scan result or selection ID.
  final String? hint;
}

final class SavedConnection {
  const SavedConnection({required this.id, required this.content});

  final LocalId id;
  final ConnectionContent content;

  /// Every edit, including a rename, requires fresh confirmation by the host.
  SavedConnection replace(ConnectionContent content) =>
      SavedConnection(id: id, content: content);
}

/// A local reference independent of operation presets and live selections.
/// Saving, reading, prefilling, and unfinished discovery leave it unchanged.
final class LastUsedConnection {
  const LastUsedConnection([this.id]);

  final LocalId? id;

  /// The result is a pending candidate, even when the endpoint is valid.
  SavedConnection? candidate(Iterable<SavedConnection> records) {
    if (id == null) return null;
    for (final record in records) {
      if (record.id == id) return record;
    }
    return null;
  }

  /// Proposed value only. The worker determines which writes commit.
  /// Supply the saved source only after explicit TCP application, an exact
  /// fresh USB row click, or a current BLE row click for that candidate.
  /// Manual use has no source, even for an identical endpoint.
  LastUsedConnection afterConfirmedUse({
    required SavedConnection? savedSource,
  }) => savedSource == null ? this : LastUsedConnection(savedSource.id);

  LastUsedConnection afterDelete(LocalId deleted) =>
      deleted == id ? const LastUsedConnection() : this;
}
