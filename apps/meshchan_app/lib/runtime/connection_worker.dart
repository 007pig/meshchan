part of 'worker.dart';

/// The last cancellable point is inside the SQLite transaction. Once Core
/// starts committing, withdrawal must wait for the real outcome.
final class _Confirmation {
  _Confirmation(this.source, this.target);
  final SavedSource source;
  final ConnectionTarget target;
  bool withdrawn = false, committing = false;
  WithdrawalOrder? outcome;
  final waiters = <int>[];
  bool get authorized => !withdrawn && outcome == WithdrawalOrder.committed;

  bool beginCommit() => committing = !withdrawn;
}

extension _ConnectionWorker on WorkerDispatcher {
  void _withdraw(int id, SavedSource source) {
    final choice = _pendingChoices[source] ?? _choice;
    if (choice == null || choice.source != source) {
      _reply(id, value: const WithdrawalValue(WithdrawalOrder.stale));
      return;
    }
    choice.withdrawn = true;
    _retireSource(source);
    if (choice.committing && choice.outcome == null) {
      choice.waiters.add(id);
    } else {
      _reply(
        id,
        value: WithdrawalValue(choice.outcome ?? WithdrawalOrder.beforeCommit),
      );
    }
  }

  void _retireSource(SavedSource source) {
    if (_retry?.start.source == source) _retry?.retire(RetryEnd.revoked);
    if (_blePreparation?.start.source == source) {
      _retirePreparation(CoordinationFault.staleRequest);
    }
  }

  void _connectionRequest(int id, ConnectionRequest request) {
    if (!_canAdmit) {
      _reply(id, error: const RuntimeFault(host: CoordinationFault.stopped));
      return;
    }
    // A canceled or stale read must not replace the global runtime status.
    // The initiating session classifies the scoped reply.
    void enqueue(Future<ReplyValue> Function() action) =>
        _enqueue(id, action, reportFailure: false);
    final repository = _storage!.connections;
    switch (request) {
      case ListConnections():
        enqueue(() async {
          final page = await repository.list(
            size: PageSize(request.size),
            after: request.after,
          );
          return ConnectionPage(
            page.items,
            page.nextCursor,
            Map.unmodifiable({
              for (final row in page.items) row.id: _revisions[row.id] ?? 0,
            }),
          );
        });
      case ReadLastUsed():
        enqueue(() async => LastUsedValue(await repository.lastUsed()));
      case ReadConnection() || RestoreConnection():
        enqueue(() async {
          final row = request is ReadConnection
              ? await repository.read(request.id)
              : await repository.restore();
          return ConnectionValue(row, _revisions[row?.id] ?? 0);
        });
      case WriteConnection() || DeleteConnection():
        final key = request is WriteConnection
            ? request.id
            : (request as DeleteConnection).id;
        // Fence starts at message receipt, before any database await.
        if (key != null) {
          if (!_mutating.add(key)) {
            _reply(id, error: const CoreException(CoreErrorCode.conflict));
            return;
          }
          final choice = _choice;
          if (choice != null && choice.source.id == key) {
            if (!choice.authorized) choice.withdrawn = true;
            _retireSource(choice.source);
          }
        }
        enqueue(() async {
          try {
            SavedConnection? row;
            if (request is WriteConnection) {
              row = await repository.save(request.content, id: key);
            } else {
              await repository.delete(key!);
            }
            final changed = key ?? row!.id;
            _revisions[changed] = id;
            if (_choice?.source.id == changed) _choice!.withdrawn = true;
            return ConnectionValue(row, id);
          } catch (error) {
            if (key != null &&
                _choice?.source.id == key &&
                (error is! CoreException || error.cleanupUnconfirmed)) {
              _choice!.withdrawn = true;
            }
            rethrow;
          } finally {
            _mutating.remove(key);
          }
        });
      case ConfirmConnection():
        final key = request.record.id;
        final valid = switch (request.record.content) {
          TcpConnectionContent(:final host, :final port) =>
            request.target == TcpTarget(host: host, port: port),
          UsbConnectionContent(:final portPath) =>
            request.target == UsbSerialTarget(portPath: portPath),
          BleConnectionContent() => request.target is BleTarget,
        };
        if (!valid ||
            _mutating.contains(key) ||
            request.revision != (_revisions[key] ?? 0)) {
          _reply(
            id,
            error: const RuntimeFault(host: CoordinationFault.staleRequest),
          );
          return;
        }
        if (_choice case final old?) {
          old.withdrawn = true;
          _retireSource(old.source);
        }
        final choice = _choice = _Confirmation((
          generation: bootstrap.generation,
          id: key,
          request: id,
        ), request.target);
        _pendingChoices[choice.source] = choice;
        enqueue(() async {
          try {
            if (choice.withdrawn) {
              throw const CoreException(CoreErrorCode.conflict);
            }
            final selection = await repository.confirm(
              request.record,
              beginCommit: choice.beginCommit,
            );
            choice.outcome = WithdrawalOrder.committed;
            return LastUsedValue(selection);
          } finally {
            choice.outcome ??= choice.withdrawn && !choice.committing
                ? WithdrawalOrder.beforeCommit
                : WithdrawalOrder.failed;
            _pendingChoices.remove(choice.source);
            for (final waiter in choice.waiters) {
              _reply(waiter, value: WithdrawalValue(choice.outcome!));
            }
          }
        });
    }
  }
}
