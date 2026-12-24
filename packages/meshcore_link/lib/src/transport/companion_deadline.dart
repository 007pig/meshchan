import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:typed_data';

import '../timer_delay.dart';
import 'companion_transport.dart';

enum CompanionDeadlineKind { initialization, request }

/// Absolute cutoff in the transport's monotonic clock domain. The cutoff
/// itself is expired, and handoff does not renew or shorten the budget.
final class CompanionDeadline {
  const CompanionDeadline(this.cutoff, this.kind);

  final Duration cutoff;
  final CompanionDeadlineKind kind;
}

/// Expiry of the matching open or write. Report this before any terminal
/// event that results from closing the transport for this expiry.
final class CompanionDeadlineExpired implements Exception {
  const CompanionDeadlineExpired(this.kind);

  final CompanionDeadlineKind kind;

  @override
  String toString() => 'CompanionDeadlineExpired(${kind.name})';
}

/// A remote disconnect, independently observed before local shutdown.
base class CompanionTransportDisconnected implements Exception {
  const CompanionTransportDisconnected();

  @override
  String toString() => 'CompanionTransportDisconnected';
}

abstract interface class CompanionDeadlineClock {
  Duration now();
  Timer schedule(Duration delay, void Function() callback);
}

/// Permission for an entire session, including idle inbox ownership.
/// The clock may differ from the one used for individual request budgets.
typedef CompanionAccessDeadline = ({
  CompanionDeadlineClock clock,
  Duration cutoff,
  Object error,
});

abstract interface class ExpiringCompanionTransport
    implements CompanionTransport {
  CompanionAccessDeadline? get accessDeadline;

  static Iterable<CompanionAccessDeadline> deadlinesOf(
    CompanionTransport transport,
  ) sync* {
    if (transport case ExpiringCompanionTransport(:final accessDeadline?)) {
      yield accessDeadline;
    }
    if (transport is LayeredCompanionTransport) {
      yield* transport.innerAccessDeadlines;
    }
  }
}

/// Wrappers retain inner limits in their original clock domains.
abstract interface class LayeredCompanionTransport
    implements ExpiringCompanionTransport {
  Iterable<CompanionAccessDeadline> get innerAccessDeadlines;
}

/// The Dart VM timeline clock has the same monotonic origin for isolates in
/// one process. Its readings carry microseconds and are not wall time.
final class ProcessCompanionDeadlineClock implements CompanionDeadlineClock {
  const ProcessCompanionDeadlineClock();

  @override
  Duration now() => Duration(microseconds: Timeline.now);

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      Timer(timerDelay(delay), callback);
}

/// A timely matched response or device rejection settles a Companion command.
/// An unresolved command still requires transport submission evidence.
enum CompanionCommandDisposition { response, rejected, unresolved }

/// An optional transport capability for handing Session's existing budgets
/// through asynchronous hops without establishing a second timeout policy.
abstract interface class DeadlineCompanionTransport
    implements CompanionTransport {
  CompanionDeadlineClock get deadlineClock;

  Future<void> openBefore(CompanionDeadline deadline);
  Future<void> sendFrameBefore(
    Uint8List content, {
    required CompanionDeadline deadline,
    required int commandId,
  });

  /// Synchronous, nonthrowing notification once per dispatched command,
  /// including initialization. Runs before the next dispatch or cleanup.
  void commandSettled(int commandId, CompanionCommandDisposition disposition);
}
