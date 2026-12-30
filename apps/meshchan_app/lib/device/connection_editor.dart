import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show CompanionTransportKind;

import '../drafts/editor.dart';
import '../profiles/write_review.dart';
import '../runtime/controller.dart';
import '../runtime/protocol.dart';

part 'connection_recovery.dart';

// The management list and switch picker must identify the same row alike.
const savedConnectionPageSize = 3;

String connectionPosition(int item, int page) => 'Item $item on page $page';

String connectionDetail(ConnectionContent content) => switch (content) {
  UsbConnectionContent() => 'USB · ${content.portPath}',
  TcpConnectionContent() => 'TCP · ${content.host} · Port ${content.port}',
  BleConnectionContent() =>
    'BLE · ${content.hint?.isNotEmpty == true ? content.hint : "No hint"}',
};

/// Local form and list navigation only. The session owns all committed rows
/// and selection authority, even while a write or a departure is pending.
final class ConnectionEditor extends ChangeNotifier {
  ConnectionEditor(this.runtime) {
    for (final field in _fields) {
      field.addListener(_edited);
    }
  }

  final AppRuntime runtime;
  ConnectionSession get _session => (runtime as RuntimeController).connections;
  final name = TextEditingController();
  final path = TextEditingController();
  final host = TextEditingController();
  final port = TextEditingController();
  final hint = TextEditingController();
  List<TextEditingController> get _fields => [name, path, host, port, hint];

  bool _disposed = false;
  bool _quitting = false;
  bool _reloadOnCancel = false;
  bool get quitting => _quitting;
  set quitting(bool value) {
    _quitting = value;
    if (!value && _reloadOnCancel) {
      _reloadOnCancel = false;
      unawaited(refresh());
    }
    _notify();
  }

  int session = 0;
  bool editing = false, deciding = false, confirming = false;
  bool unknown = false;
  bool _unknownAcknowledged = false;
  // A timed-out delete leaves neither an open form nor a pending Future.
  bool get needsDepartureDecision =>
      editing || pending || (unknown && !_unknownAcknowledged);
  Future<bool>? _write;
  bool get pending => _write != null;
  bool get composing => _fields.any(
    (field) =>
        field.value.isComposingRangeValid && !field.value.composing.isCollapsed,
  );
  bool get locked => quitting || deciding || confirming || pending || unknown;
  bool get available => !locked && runtime.ordinaryAdmissionOpen;
  SavedConnection? baseline;
  CompanionTransportKind kind = CompanionTransportKind.usbSerial;
  String? notice;
  LocalId? saved;
  Object? _initial;
  ({LocalId? id, ConnectionContent? content, Object signature})? _intent;
  String? review;
  ReviewSource? reviewSource;
  SavedConnection? stored;
  bool recoveredCatalog = false;
  Object get _signature =>
      (kind, name.text, path.text, host.text, port.text, hint.text);
  bool get dirty => editing && _signature != _initial;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _edited() {
    if (editing) _notify();
  }

  void begin(
    CompanionTransportKind type, {
    SavedConnection? row,
    String? manualPath,
    String? manualHost,
    String? manualPort,
  }) {
    if (!available || editing || composing) return;
    ++session;
    review = null;
    baseline = row;
    final content = row?.content;
    kind = type;
    name.text = content?.name ?? '';
    path.text = content is UsbConnectionContent
        ? content.portPath
        : manualPath ?? '';
    host.text = content is TcpConnectionContent
        ? content.host
        : manualHost ?? '';
    port.text = content is TcpConnectionContent
        ? content.port.toString()
        : manualPort ?? '';
    hint.text = content is BleConnectionContent ? content.hint ?? '' : '';
    notice = null;
    saved = null;
    editing = true;
    _initial = _signature;
    _notify();
  }

  void changeType(CompanionTransportKind type) {
    if (!editing || !available || composing) return;
    kind = type;
    _notify();
  }

  // Isolate each field with known-good companion values. Core delegates
  // endpoint syntax to Link and rejects malformed Unicode before storage.
  String? get nameError {
    try {
      BleConnectionContent(name: name.text);
      return null;
    } on CoreException {
      return 'Enter a nonblank name with valid Unicode text.';
    }
  }

  String? get pathError {
    try {
      UsbConnectionContent(name: 'USB', portPath: path.text);
      return null;
    } on CoreException {
      return 'Enter a nonblank Unicode path without NUL characters.';
    }
  }

  String? get hostError {
    try {
      TcpConnectionContent(name: 'TCP', host: host.text, port: 1);
      return null;
    } on CoreException {
      return 'Enter an ASCII DNS name, IPv4, or bare IPv6 address.';
    }
  }

  int? get _port {
    if (RegExp(r'[^0-9]').hasMatch(port.text)) return null;
    final number = int.tryParse(port.text);
    return number != null && number >= 1 && number <= 65535 ? number : null;
  }

  String? get portError =>
      _port == null ? 'Enter a decimal port from 1 to 65535.' : null;

  String? get hintError {
    try {
      BleConnectionContent(name: 'BLE', hint: hint.text);
      return null;
    } on CoreException {
      return 'Enter valid Unicode text.';
    }
  }

  ConnectionContent? get _content {
    final original = baseline?.content;
    try {
      return switch (kind) {
        CompanionTransportKind.usbSerial => UsbConnectionContent(
          name: name.text,
          portPath: path.text,
        ),
        CompanionTransportKind.tcp =>
          _port == null
              ? null
              : TcpConnectionContent(
                  name: name.text,
                  host: host.text,
                  port: _port!,
                ),
        CompanionTransportKind.ble => BleConnectionContent(
          name: name.text,
          hint:
              hint.text.isEmpty &&
                  !(original is BleConnectionContent && original.hint != null)
              ? null
              : hint.text,
        ),
      };
    } on CoreException {
      return null;
    }
  }

  // Store only the exclusive cursors needed to go back. A successful create
  // can land before or after the current page because IDs are random.
  final _cursors = <LocalId>[];
  int get pageNumber => _cursors.length + 1;
  int _read = 0;
  bool loading = false;
  bool listFailed = false;
  Future<void> refresh({bool next = false, bool previous = false}) async {
    if (_disposed || !runtime.ordinaryAdmissionOpen || pending) return;
    if (next) {
      final cursor = _session.page?.nextCursor;
      if (loading || cursor == null) return;
      _cursors.add(cursor);
    } else if (previous) {
      if (loading || _cursors.isEmpty) return;
      _cursors.removeLast();
    }
    if (next || previous) {
      saved = null;
      notice = null;
    }
    final token = ++_read;
    loading = true;
    listFailed = false;
    _notify();
    try {
      while (true) {
        final page = await _session.list(
          size: savedConnectionPageSize,
          after: _cursors.lastOrNull,
        );
        if (_disposed || token != _read || !identical(page, _session.page)) {
          return;
        }
        if (page.items.isEmpty && _cursors.isNotEmpty) {
          _cursors.removeLast();
          continue;
        }
        final seek = saved;
        final cursor = page.nextCursor;
        if (seek == null ||
            cursor == null ||
            cursor.value.compareTo(seek.value) >= 0) {
          return;
        }
        _cursors.add(cursor);
      }
    } catch (_) {
      if (token == _read) listFailed = true;
    } finally {
      if (token == _read) {
        loading = false;
        _notify();
      }
    }
  }

  bool get _writable =>
      editing &&
      !unknown &&
      !pending &&
      !composing &&
      runtime.ordinaryAdmissionOpen &&
      (baseline == null
          ? !_session.creating
          : !_session.changing(baseline!.id));
  bool get canSave => available && _writable && _content != null;

  Future<bool> save() async => canSave && await _save();
  Future<bool> _save() async {
    if (!_writable) return false;
    final content = _content;
    if (content == null) return false;
    return _mutate(baseline?.id, content);
  }

  Future<void> delete(
    SavedConnection row,
    Future<bool> Function() confirm,
  ) async {
    if (!available || composing || editing || _session.changing(row.id)) return;
    confirming = true;
    _notify();
    bool accepted;
    try {
      accepted = await confirm();
    } finally {
      confirming = false;
      _notify();
    }
    if (!accepted ||
        _disposed ||
        !available ||
        composing ||
        _session.changing(row.id) ||
        _session.page?.items.contains(row) != true) {
      return;
    }
    await _mutate(row.id, null);
  }

  Future<bool> _mutate(LocalId? id, ConnectionContent? content) async {
    final completion = Completer<bool>();
    _write = completion.future;
    final submitted = _signature;
    reviewSource = null;
    _unknownAcknowledged = false;
    _intent = (id: id, content: content, signature: submitted);
    review = null;
    ++_read;
    loading = false;
    saved = null;
    notice = null;
    _notify();
    var success = false;
    try {
      if (content == null) {
        await _session.delete(id!);
        notice = 'Connection deleted.';
      } else {
        final row = await _session.save(content, id: id);
        saved = row.id;
        if (id == null) _cursors.clear();
        baseline = row;
        _initial = submitted;
        editing = dirty || composing;
        notice = editing
            ? 'Connection saved. You have newer edits.'
            : 'Connection saved.';
      }
      success = true;
    } catch (error) {
      final fault = RuntimeFault.from(error);
      unknown = fault.connectionWriteOutcomeUnknown;
      notice = unknown
          ? 'Write result unknown. Saved connections need verification.'
          : '${content == null ? 'Delete' : 'Save'} failed (${fault.code}). Try again.';
    } finally {
      _write = null;
      completion.complete(success);
      if (!unknown) {
        _intent = null;
        if (quitting) {
          _reloadOnCancel = true;
        } else {
          unawaited(refresh());
        }
      }
      _notify();
    }
    return success;
  }

  Future<bool> leave(LeavePrompt prompt) async {
    if (composing || confirming || deciding) return false;
    if (!needsDepartureDecision) return true;
    deciding = true;
    _notify();
    try {
      if (_write case final pendingWrite?) {
        if (!await pendingWrite && !unknown) return false;
      }
      if (_disposed || composing) return false;
      if (dirty || unknown) {
        final choice = await prompt(unknown: unknown);
        if (_disposed || composing || choice == LeaveChoice.continueEditing) {
          return false;
        }
        if (choice == LeaveChoice.save) return await _save() && !editing;
        // Discard acknowledges the warning without making retries safe.
        if (unknown && review != null) {
          unknown = false;
          review = null;
          reviewSource = null;
          _intent = null;
        } else if (unknown) {
          _unknownAcknowledged = true;
        }
      }
      editing = false;
      if (!unknown) notice = null;
      return true;
    } finally {
      deciding = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }
}
