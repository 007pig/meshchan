part of 'controller.dart';

extension ConnectionWriteFailure on RuntimeFault {
  // For saved connection mutations, stopped is an admission rejection.
  // Once enqueued, a write drains even if admission closes before its reply.
  bool get connectionWriteOutcomeUnknown =>
      dispatched != false &&
      (cleanupUnconfirmed ||
          (core == null && host != CoordinationFault.stopped));
}

enum ConnectionPhase {
  manual,
  loading,
  pending,
  confirming,
  confirmed,
  invalidated,
  changing,
  unknown,
}

/// Session-local selection. Only a successful current confirmation may
/// publish a (target, source) pair to Device and Diagnostics.
final class ConnectionSession {
  ConnectionSession._(this._runtime);
  final RuntimeController _runtime;
  int _load = 0, _list = 0, _revision = 0;
  // Manual -> saved -> manual must invalidate discovery even though the
  // candidate is null at both ends of the request.
  int _discoveryGeneration = 0;
  int get discoveryGeneration => _discoveryGeneration;
  SavedConnection? _candidate;
  SavedConnection? get candidate => _candidate;
  ConnectionPage? _page;
  ConnectionPage? get page => _page;
  ConnectionPhase _phase = ConnectionPhase.manual;
  ConnectionPhase get phase => _phase;
  RuntimeFault? _failure;
  RuntimeFault? get failure => _failure;
  ConnectionTarget? _selection;
  SavedSource? _source;
  // Caller-provided Refresh numbers can repeat across entry points.
  int _usbRefreshGeneration = 0;
  int get usbRefreshGeneration => _usbRefreshGeneration;
  String? _usbPath;
  int? _scan;
  BleCandidateId? _bleRow;

  /// Only discovery for the current candidate can offer confirmation.
  bool get currentScan =>
      _scan != null && _scan == _runtime.bleSnapshot?.scanNumber;
  BleCandidateId? get selectedBleRow => target is BleTarget ? _bleRow : null;
  final _writes = <LocalId>{};
  // Restore only identifies its row in the reply. Track mutations for the
  // current load so an unrelated write cannot suppress that reply.
  final _changedDuringLoad = <LocalId>{};
  bool changing(LocalId id) => _writes.contains(id);
  int _creating = 0;
  bool get creating => _creating != 0;

  ConnectionTarget? get target {
    final current = _selection;
    if (_phase != ConnectionPhase.confirmed ||
        !_runtime.acceptsControlRequests ||
        _runtime.stopIntent ||
        current is BleTarget && _runtime.resolveBleSelection(current) == null) {
      return null;
    }
    return current;
  }

  SavedSource? get source => target == null ? null : _source;

  void _notify() => _runtime._notifySession();
  void _requireAdmission() {
    if (!_runtime.ordinaryAdmissionOpen) {
      throw const RuntimeFault(host: CoordinationFault.stopped);
    }
  }

  void _require(bool valid) {
    _requireAdmission();
    if (!valid) throw const RuntimeFault(host: CoordinationFault.invalidState);
  }

  Future<ConnectionPage> list({int size = 20, LocalId? after}) async {
    final token = ++_list;
    final result =
        await _runtime._request(ListConnections(size, after)) as ConnectionPage;
    if (token == _list) {
      _page = result;
      _notify();
    }
    return result;
  }

  Future<LastUsedConnection> lastUsed() async =>
      (await _runtime.request(const ReadLastUsed()) as LastUsedValue).selection;

  // A displaced confirmation may still be inside SQLite commit. Its receipt
  // remains relevant even after its source no longer names the selection.
  int _confirmations = 0;
  bool get confirmationPending => _confirmations != 0;

  /// Keep the current selection intact until the caller verifies that the
  /// destination still belongs to this switch, including after an ABA change.
  Future<void> stageSwitch(
    LocalId id,
    int revision,
    bool Function() current,
    void Function() installed,
  ) async {
    final token = _load;
    final value = await _runtime.request(ReadConnection(id)) as ConnectionValue;
    if (!current() ||
        token != _load ||
        changing(id) ||
        value.record?.id != id ||
        value.revision != revision) {
      return;
    }
    _reset(ConnectionPhase.pending)?.ignore();
    _install(value);
    installed();
    _notify();
  }

  Future<void> read(LocalId id) => _open(ReadConnection(id));
  Future<void> restore() => _open(const RestoreConnection());

  Future<void> _open(ConnectionRequest request) async {
    _requireAdmission();
    _reset(ConnectionPhase.loading);
    // A manual BLE token belongs to the root, not to the saved choice
    // dropped by _reset. Displace it even when a device lease is active.
    if (_runtime.bleTarget case final manual?) {
      // Manual starts have no saved source to withdraw. Retire a matching
      // Prepare before a delayed reply can trigger Commit. Once Commit is
      // dispatched, the broker must preserve the attempt's mapping.
      if (_runtime._preparingStart?.start.target == manual) {
        _runtime._retirePreparingStart(CoordinationFault.staleRequest);
      }
      _runtime._bleBroker?.retireSelection(manual);
    }
    final token = _load;
    try {
      final result = await _runtime._request(request) as ConnectionValue;
      if (token != _load) return;
      if (_changedDuringLoad.contains(result.record?.id)) {
        _phase = ConnectionPhase.invalidated;
        return;
      }
      _install(result);
      // A normal empty launch has no displaced choice to reactivate. Do
      // this under the load token so late restores cannot reset newer input.
      if (request is RestoreConnection && result.record == null) {
        _phase = ConnectionPhase.manual;
      }
    } catch (error) {
      if (token == _load) {
        _failure = RuntimeFault.from(error);
        _phase = ConnectionPhase.invalidated;
      }
      rethrow;
    } finally {
      if (token == _load) _changedDuringLoad.clear();
      _notify();
    }
  }

  // Fence already delivered replies whose continuations have not run yet.
  // Keep the last list and candidate for reference, without live authority.
  void _retire() {
    ++_list;
    ++_load;
    _invalidateDiscovery();
    _changedDuringLoad.clear();
    final unresolved = _runtime._writes.values.any(
      (write) =>
          (write.kind == WriteKind.connection ||
              write.kind == WriteKind.lastUsed) &&
          write.objectId == _candidate?.id.value,
    );
    _phase = unresolved || _phase == ConnectionPhase.unknown
        ? ConnectionPhase.unknown
        : ConnectionPhase.invalidated;
    _drop();
  }

  void _invalidateDiscovery() {
    ++_discoveryGeneration;
    _usbPath = null;
    // The generation check fences pending grants. An admitted scan also
    // needs to stop, even if adapter activation has not returned yet.
    _runtime._ble?.stop();
    _scan = null;
  }

  void _install(ConnectionValue value) {
    _invalidateDiscovery();
    _candidate = value.record;
    _revision = value.revision;
    _phase = candidate == null
        ? ConnectionPhase.invalidated
        : ConnectionPhase.pending;
  }

  Future<SavedConnection> save(
    ConnectionContent content, {
    LocalId? id,
  }) async => (await _change(WriteConnection(content, id: id), id)).record!;
  Future<void> delete(LocalId id) async {
    await _change(DeleteConnection(id), id);
  }

  Future<ConnectionValue> _change(
    ConnectionRequest request,
    LocalId? id,
  ) async {
    _require(id == null || !_writes.contains(id));
    if (id == null) {
      ++_creating;
    } else {
      _writes.add(id);
    }
    ++_list;
    _page = null;
    if (_phase == ConnectionPhase.loading && id != null) {
      _changedDuringLoad.add(id);
    }
    final matching = id != null && id == candidate?.id;
    final token = _load;
    final previous = _phase;
    if (matching) {
      _runtime.retireCheckRetry();
      _phase = ConnectionPhase.changing;
      _failure = null;
      if (previous != ConnectionPhase.confirmed) _drop();
    }
    _notify();
    try {
      final value = await _runtime._request(request) as ConnectionValue;
      if (matching && token == _load) {
        _drop();
        _install(value);
      }
      return value;
    } catch (error) {
      if (matching && token == _load) {
        final fault = _failure = RuntimeFault.from(error);
        if (fault.connectionWriteOutcomeUnknown) {
          _phase = ConnectionPhase.unknown;
          _drop();
        } else {
          _phase = previous == ConnectionPhase.confirmed && _selection != null
              ? ConnectionPhase.confirmed
              : ConnectionPhase.pending;
          _checkBle();
        }
      }
      rethrow;
    } finally {
      if (id == null) {
        --_creating;
      } else {
        _writes.remove(id);
      }
      _notify();
    }
  }

  Future<void> confirmTcp() async {
    final content = candidate?.content;
    _require(content is TcpConnectionContent);
    final tcp = content as TcpConnectionContent;
    await _confirm(TcpTarget(host: tcp.host, port: tcp.port));
  }

  Future<void> confirmUsb(String path) async {
    _require(_usbPath == path);
    await _confirm(UsbSerialTarget(portPath: path));
  }

  Future<void> confirmBle(BleCandidateId row) async {
    _require(
      candidate?.content is BleConnectionContent &&
          currentScan &&
          _runtime.deviceMutationOpen &&
          _runtime.bleSnapshot?.phase == BleDiscoveryPhase.frozen &&
          !_writes.contains(candidate?.id),
    );
    final selected = _runtime.selectBle(row);
    _require(selected != null);
    await _confirm(selected!, bleRow: row);
  }

  Future<void> _confirm(
    ConnectionTarget selected, {
    BleCandidateId? bleRow,
  }) async {
    final row = candidate;
    _require(
      row != null &&
          !_writes.contains(row.id) &&
          phase != ConnectionPhase.unknown,
    );
    _runtime.retireCheckRetry();
    _drop();
    _phase = ConnectionPhase.confirming;
    _failure = null;
    _selection = selected;
    _bleRow = bleRow;
    final choice = _source = (
      generation: _runtime.generation,
      id: row!.id,
      request: _runtime._nextId + 1,
    );
    ++_confirmations;
    _notify();
    try {
      final reply = await _runtime._request(
        ConfirmConnection(row, _revision, selected),
      ) as LastUsedValue;
      _checkBle();
      if (_source != choice) return;
      if (reply.selection.id != row.id) {
        throw const RuntimeFault(host: CoordinationFault.requestUnknown);
      }
      _phase = ConnectionPhase.confirmed;
    } catch (error) {
      if (_source == choice) {
        final fault = _failure = RuntimeFault.from(error);
        _phase =
            fault.cleanupUnconfirmed ||
                fault.host == CoordinationFault.requestUnknown ||
                !_runtime.acceptsControlRequests
            ? ConnectionPhase.unknown
            : ConnectionPhase.pending;
        _drop();
      }
      rethrow;
    } finally {
      --_confirmations;
      _notify();
    }
  }

  void _checkBle() {
    final selected = _selection;
    if (selected is BleTarget &&
        _runtime.resolveBleSelection(selected) == null) {
      if (_phase != ConnectionPhase.changing) {
        _phase = ConnectionPhase.invalidated;
      }
      _drop();
      _notify();
    }
  }

  /// Invalidate immediately, even when the worker has not seen withdrawal.
  Future<WithdrawalOrder>? _drop() {
    final old = _source;
    final selected = _selection;
    _source = null;
    _selection = null;
    _bleRow = null;
    if (selected is BleTarget) {
      _runtime._bleBroker?.retireSelection(selected);
    }
    if (old == null ||
        !_runtime.acceptsControlRequests ||
        _runtime._shutdownSent) {
      return null;
    }
    final result = _runtime
        ._request(WithdrawConnection(old))
        .then((reply) => (reply as WithdrawalValue).order);
    unawaited(result.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    return result;
  }

  Future<WithdrawalOrder>? _reset(ConnectionPhase next) {
    _runtime.retireCheckRetry();
    ++_load;
    _invalidateDiscovery();
    _changedDuringLoad.clear();
    _candidate = null;
    _failure = null;
    _phase = next;
    _notify();
    return _drop();
  }

  Future<WithdrawalOrder>? useManual() => _reset(ConnectionPhase.manual);

  SavedConnection? _refreshing() {
    ++_usbRefreshGeneration;
    final row = candidate;
    if (row?.content is! UsbConnectionContent) return null;
    _usbPath = null;
    _drop();
    if (_phase != ConnectionPhase.changing &&
        _phase != ConnectionPhase.unknown) {
      _phase = ConnectionPhase.pending;
    }
    _notify();
    return row;
  }

  void _refreshed(SavedConnection? row, DevicePortsValue result) {
    if (row == null || !identical(candidate, row) || result.failure != null) {
      return;
    }
    final path = (row.content as UsbConnectionContent).portPath;
    if (result.ports.any((port) => port.path == path)) _usbPath = path;
  }
}
