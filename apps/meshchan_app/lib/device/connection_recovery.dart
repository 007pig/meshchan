part of 'connection_editor.dart';

Object _fieldsOf(ConnectionContent value) => switch (value) {
  UsbConnectionContent() => (
    value.name,
    value.portPath,
    CompanionTransportKind.usbSerial,
  ),
  TcpConnectionContent() => (value.name, value.host, value.port),
  BleConnectionContent() => (
    value.name,
    value.hint,
    CompanionTransportKind.ble,
  ),
};

extension ConnectionRecovery on ConnectionEditor {
  void captureFrom(ConnectionEditor old) {
    kind = old.kind;
    for (final (index, field) in _fields.indexed) {
      field.value = old._fields[index].value;
    }
  }

  Future<void> recoverFrom(ConnectionEditor old) async {
    await refresh();
    if (listFailed || _session.page == null) {
      throw const RuntimeFault(host: CoordinationFault.observationFailed);
    }
    recoveredCatalog = true;
    editing = old.editing;
    _initial = old._initial;
    _intent = old._intent;
    baseline = old.baseline;
    captureFrom(old);
    if (!editing && _intent == null) return;
    final id = _intent == null ? baseline?.id : _intent!.id;
    if (_intent != null) {
      // Leaving a closed form acknowledged the warning, not the write outcome.
      _unknownAcknowledged = !editing && old._unknownAcknowledged;
      reviewSource =
          old.reviewSource ??
          sourceFor(old.runtime, WriteKind.connection, id?.value);
    }
    if (id == null) {
      if (_intent != null) {
        unknown = true;
        review = 'No connection ID returned. Check saved connections before creating a possible duplicate.';
      }
      return;
    }

    // Reading a row through ConnectionSession.read would select it.
    try {
      final result = await (runtime as RuntimeController).request(
        ReadConnection(id),
      ) as ConnectionValue;
      stored = result.record;
      if (stored != null && stored!.id != id) {
        throw const RuntimeFault(host: CoordinationFault.staleRequest);
      }
    } catch (error) {
      if (RuntimeFault.from(error).core != CoreErrorCode.notFound) rethrow;
      stored = null;
    }
    final row = stored;
    if (_intent != null && _intent!.content == null) {
      review = row == null
          ? 'Connection absent. The delete receipt is missing.'
          : 'Connection still present. No delete was retried.';
    } else if (row == null) {
      unknown = true;
      review = 'Connection absent. Review edits before creating another copy.';
      return;
    } else if (_intent?.content != null &&
        _fieldsOf(_intent!.content!) == _fieldsOf(row.content)) {
      _initial = _intent!.signature;
      review =
          'Stored connection matches the submission. The receipt is missing.';
    } else if (baseline != null &&
        _fieldsOf(baseline!.content) == _fieldsOf(row.content)) {
      if (_intent != null) {
        review = 'Connection matches the original. No change observed.';
      }
    } else {
      unknown = true;
      review = 'Stored connection differs. Review both versions before saving.';
      return;
    }
    _intent = null;
    baseline = row;
  }

  bool get canKeep => editing;
  String get reviewDetails => [
    review!,
    if (stored case final row?) ...[
      'Stored name: ${row.content.name}',
      connectionDetail(row.content),
      'Keeping edits allows a later Save to overwrite these values.',
    ] else if (canKeep)
      'Saving later may create a duplicate.',
    if (stored != null)
      'Discarding edits loads the stored connection without selecting it.'
    else
      'Discarding edits closes this form without saving.',
  ].join('\n');

  void resolveReview(ReviewChoice choice) {
    if (_disposed ||
        !unknown ||
        review == null ||
        !runtime.ordinaryAdmissionOpen ||
        composing ||
        quitting ||
        confirming ||
        deciding ||
        choice == ReviewChoice.keepLocal && !canKeep) {
      return;
    }
    unknown = false;
    review = null;
    reviewSource = null;
    _intent = null;
    baseline = stored;
    editing = choice == ReviewChoice.keepLocal;
    if (!editing && stored != null) {
      begin(switch (stored!.content) {
        UsbConnectionContent() => CompanionTransportKind.usbSerial,
        TcpConnectionContent() => CompanionTransportKind.tcp,
        BleConnectionContent() => CompanionTransportKind.ble,
      }, row: stored);
      return;
    }
    _initial = null;
    _notify();
  }
}
