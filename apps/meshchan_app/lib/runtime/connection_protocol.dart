part of 'protocol.dart';

/// Identity of one explicit choice, independent of endpoint equality.
typedef SavedSource = ({int generation, LocalId id, int request});

sealed class ConnectionRequest extends RuntimeRequest {
  const ConnectionRequest();
}

final class ListConnections extends ConnectionRequest {
  const ListConnections(this.size, this.after);
  final int size;
  final LocalId? after;
}

final class ConnectionPage extends ReplyValue {
  ConnectionPage(
    Iterable<SavedConnection> rows,
    this.nextCursor, [
    this.revisions = const {},
  ]) : items = List.unmodifiable(rows);
  final List<SavedConnection> items;
  final Map<LocalId, int> revisions;
  final LocalId? nextCursor;
}

final class ReadConnection extends ConnectionRequest {
  const ReadConnection(this.id);
  final LocalId id;
}

final class RestoreConnection extends ConnectionRequest {
  const RestoreConnection();
}

final class ReadLastUsed extends ConnectionRequest {
  const ReadLastUsed();
}

final class LastUsedValue extends ReplyValue {
  const LastUsedValue(this.selection);
  final LastUsedConnection selection;
}

final class WriteConnection extends ConnectionRequest {
  const WriteConnection(this.content, {this.id});
  final ConnectionContent content;
  final LocalId? id;
}

final class DeleteConnection extends ConnectionRequest {
  const DeleteConnection(this.id);
  final LocalId id;
}

/// The revision is worker-local. Even an edit back to identical values
/// invalidates candidates read before that edit.
final class ConnectionValue extends ReplyValue {
  const ConnectionValue(this.record, this.revision);
  final SavedConnection? record;
  final int revision;
}

final class ConfirmConnection extends ConnectionRequest {
  const ConfirmConnection(this.record, this.revision, this.target);
  final SavedConnection record;
  final int revision;
  final ConnectionTarget target;
}

final class WithdrawConnection extends RuntimeRequest {
  const WithdrawConnection(this.source);
  final SavedSource source;
}

enum WithdrawalOrder { beforeCommit, committed, failed, stale }

final class WithdrawalValue extends ReplyValue {
  const WithdrawalValue(this.order);
  final WithdrawalOrder order;
}
