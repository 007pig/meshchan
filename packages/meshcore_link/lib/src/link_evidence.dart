import 'dart:collection';

import 'transport/companion_transport.dart';

enum ReleaseState { unused, acquired, releasing, released, failed, unknown }

enum LinkResource {
  session,
  transport,
  frames,
  inbox,
  taskEvents,
  taskEntries,
  checkObserver,
  recordingObserver,
  saveObserver,
  cleanupObserver,
  lease,
  connector,
  socket,
  socketReader,
  usbReader,
  serialConnection,
  serialReader,
}

enum CommandDisposition { queued, unsubmitted, response, rejected, unresolved }

/// A completed write with a matching reply whose ownership is still unproven.
/// The ordinal and optional USB parent refer to the original attempt.
typedef CompactedMatch = ({
  int ordinal,
  int opcode,
  int? parent,
  int? commandId,
  int? writeCalls,
  int? bytes,
  int writeOrder,
  int responseOrder,
  int settlementOrder,
});

/// Optional capability. Wrappers forward the same attempt to their inner owner.
abstract interface class EvidenceTransport {
  void bindEvidence(LinkEvidence evidence);
}

/// One attempt, retained independently of its Session. No transport references,
/// raw input, exceptions or application callbacks. Event order uses a local
/// counter so observation never reads or advances the deadline clock.
final class LinkEvidence {
  LinkEvidence({this.exclusive = false});

  /// Requires external proof covering execution, reply routing and inbox.
  final bool exclusive;
  final resources = <LinkResource, ReleaseState>{
    for (final resource in LinkResource.values) resource: ReleaseState.unused,
  };
  var _commands = <CommandEvidence>[];
  List<CommandEvidence> get commands => UnmodifiableListView(_commands);
  int _lastOrdinal = 0;
  int get reservations => _lastOrdinal;

  // Empty replies do not consume the reception entry budget. Keep a window
  // of individual reads, then count successful empty reads in place. All
  // other ordinals (including every failed or pending read) stay explicit.
  static const emptyReadDetailLimit = 4096;
  int _emptyReads = 0, _unverifiedEmptyReads = 0;
  int get summarizedEmptyReads => _emptyReads > emptyReadDetailLimit
      ? _emptyReads - emptyReadDetailLimit
      : 0;
  int get unresolvedEmptyReadsInSummary => _unverifiedEmptyReads;

  void _completeEmptyRead(CommandEvidence command) {
    if (++_emptyReads <= emptyReadDetailLimit) return;
    // Queued reservations may follow the current command.
    _commands.removeAt(_commands.lastIndexOf(command));
    command._summarized = true;
    if (command.disposition == CommandDisposition.unresolved) {
      _unverifiedEmptyReads++;
      _countUnverified(command.opcode);
    }
  }

  final _matches = <CompactedMatch>[];
  List<CompactedMatch> get compactedMatches => UnmodifiableListView(_matches);
  final _unverifiedMatches = <int, int>{};

  void _countUnverified(int opcode) =>
      _unverifiedMatches.update(opcode, (n) => n + 1, ifAbsent: () => 1);

  /// Summarized and compacted local matches without ownership proof.
  /// They still count toward the original attempt's hold.
  Map<int, int> get unverifiedMatches =>
      UnmodifiableMapView(_unverifiedMatches);
  int get unresolvedCount =>
      _unverifiedEmptyReads + _matches.length + unresolved.length;

  /// Only the retiring owner calls this after release. Preserve individual
  /// failures, pending writes, ambiguous rejections and unanswered reads.
  void compactMatchedCommands() {
    final remaining = <CommandEvidence>[];
    for (final command in _commands) {
      if (command.succeeded == true &&
          command.localWriteCompleted &&
          command.responseObserved &&
          !command.rejectionObserved &&
          command.disposition == CommandDisposition.unresolved) {
        _matches.add((
          ordinal: command.ordinal,
          opcode: command.opcode,
          parent: command.parent,
          commandId: command.commandId,
          writeCalls: command.writeCalls,
          bytes: command.bytes,
          writeOrder: command.writeOrder!,
          responseOrder: command.responseOrder!,
          settlementOrder: command.settlementOrder!,
        ));
        _countUnverified(command.opcode);
      } else {
        remaining.add(command);
      }
    }
    current = null;
    _commands = remaining;
  }

  int _order = 0;
  int opens = 0, deliveries = 0, dnsSettled = 0, closeRequests = 0;
  bool? openSucceeded;

  /// Null when no post-open wired authorization check ran.
  bool? wiredEvidenceValidAfterOpen;
  bool _bindingFailed = false;
  bool get observationIncomplete => _bindingFailed || summarizedEmptyReads != 0;
  // Summarizing old reads does not change ownership of subsequent replies.
  bool get canAttributeReplies => exclusive && !usb && !_bindingFailed;
  int? dnsCalls;
  bool temporaryLookupFailure = false;
  int pongMatches = 0, duplicatePongs = 0;
  bool usb = false, deferredDispatch = false;
  CommandEvidence? current;

  bool _sessionClaimed = false;

  /// Claim once, before invoking any transport hook. Closing the session
  /// preserves its evidence for the original attempt and late receipts.
  void claimSession(CompanionTransport transport) {
    if (_sessionClaimed) {
      throw StateError('Link evidence already claimed by a session.');
    }
    _sessionClaimed = true;
    bind(transport);
    resources[LinkResource.session] = ReleaseState.acquired;
    resources[LinkResource.transport] = ReleaseState.acquired;
  }

  /// Wrappers forward the same attempt to inner transports without claiming it.
  void bind(CompanionTransport transport) {
    if (transport case final EvidenceTransport owner) {
      try {
        owner.bindEvidence(this);
      } catch (_) {
        // Losing instrumentation cannot abort an open or imply no handoff.
        _bindingFailed = true;
        usb = deferredDispatch = false;
      }
    }
  }

  int get submissions =>
      summarizedEmptyReads +
      _matches.length +
      _commands.where((c) => c.dispatched).length;
  int get datagrams =>
      (_unverifiedMatches[0x3e] ?? 0) +
      _commands.where((c) => c.dispatched && c.opcode == 0x3e).length;

  /// Individual exceptions outside compacted matches and summarized reads.
  /// Use [unresolvedCount] for admission.
  Iterable<CommandEvidence> get unresolved =>
      _commands.where((c) => c.disposition == CommandDisposition.unresolved);

  CommandEvidence reserve(int opcode, {int? parent}) {
    final command = CommandEvidence._(this, ++_lastOrdinal, opcode, parent);
    _commands.add(command);
    return command;
  }

  CommandEvidence extraQuery() =>
      current = reserve(0x16, parent: current?.ordinal);
}

/// Run permission checks even when evidence collection is disabled.
void beginGuardedWrite(CommandEvidence? command, void Function()? guard) {
  try {
    guard?.call();
  } catch (_) {
    // A previous native call is ambiguous even if it returned zero bytes.
    if (command != null && command.writeCalls == null) {
      command.proveUnsubmitted();
    }
    rethrow;
  }
  command?.writeCall();
}

final class CommandEvidence {
  CommandEvidence._(this._owner, this.ordinal, this.opcode, this.parent);
  final LinkEvidence _owner;
  final int ordinal, opcode;

  /// Ordinal of the USB initialization command that required this query.
  final int? parent;

  /// Session handoff ID for native evidence. Reservations can leave gaps
  /// between this ID and the attempt-local ordinal.
  int? commandId;
  bool _summarized = false;
  bool get summarized => _summarized;
  bool _withdrawn = false;
  void proveUnsubmitted() {
    if (!responseObserved && !rejectionObserved) _withdrawn = true;
  }

  int? _dispatch, _write, _response, _rejection, _end;
  bool _replyEligible = false, _failed = false;
  bool _requiresSettlement = false;
  int? _calls, _bytes;
  int? get writeCalls => _calls;
  int? get bytes => _bytes;
  bool get dispatched => _dispatch != null;
  bool get localWriteCompleted => _write != null;
  bool get localWriteFailed => _failed;
  bool get responseObserved => _response != null;
  bool get rejectionObserved => _rejection != null;
  // Deadline transports settle normal replies only after a timely write.
  // A timely ERR can settle independently of the write receipt.
  bool get attributable =>
      _replyEligible &&
      (!_requiresSettlement || rejectionObserved || _succeeded == true);
  int? get writeOrder => _write;
  int? get responseOrder => _response;
  int? get rejectionOrder => _rejection;
  int? get settlementOrder => _end;
  bool? _succeeded;
  bool? get succeeded => _succeeded;

  CommandDisposition get disposition {
    if (_withdrawn) return CommandDisposition.unsubmitted;
    if (!dispatched) {
      return _end == null
          ? CommandDisposition.queued
          : CommandDisposition.unsubmitted;
    }
    if (!attributable) return CommandDisposition.unresolved;
    return rejectionObserved
        ? CommandDisposition.rejected
        : CommandDisposition.response;
  }

  void dispatch() {
    if (_end == null) _dispatch ??= ++_owner._order;
  }

  void writeCall() => _calls = (_calls ?? 0) + 1;
  void progress(int count) => _bytes = (_bytes ?? 0) + count;
  void written() => _write ??= ++_owner._order;
  void writeFailed() => _failed = true;

  void reply({
    required bool rejected,
    required bool attributable,
    bool requiresSettlement = false,
  }) {
    if (!dispatched) return;
    _requiresSettlement = requiresSettlement;
    if (rejected) {
      _rejection ??= ++_owner._order;
    } else {
      _response ??= ++_owner._order;
    }
    _replyEligible = attributable && !(responseObserved && rejectionObserved);
  }

  void finish({required bool success, bool emptyRead = false}) {
    if (_end != null) return;
    _end = ++_owner._order;
    _succeeded = success;
    if (emptyRead &&
        opcode == 0x0a &&
        success &&
        localWriteCompleted &&
        responseObserved &&
        !rejectionObserved) {
      _owner._completeEmptyRead(this);
    }
  }
}
