import 'dart:typed_data';

/// One connection attempt carrying complete inner Companion content.
/// Neither opening nor accepting outgoing bytes establishes a device session.
abstract interface class CompanionTransport {
  /// Single-subscription stream. Subscribe before opening and consume without
  /// pausing. Canceling or pausing requests connection shutdown.
  Stream<Uint8List> get frames;

  Future<void> open();
  Future<void> sendFrame(Uint8List content);
  Future<void> close();
}

/// Install before opening. Recheck permission before acquiring a connection
/// and before every write, including retries and compatibility queries.
/// A thrown error stops access. Cleanup must remain unconditional.
abstract interface class GuardedCompanionTransport
    implements CompanionTransport {
  /// Add a required check without replacing any earlier permission checks.
  void guardAccess(void Function() guard);

  /// Run checks in installation order, stopping at the first rejection.
  static void Function() compose(
    void Function()? previous,
    void Function() next,
  ) {
    if (previous == null) return next;
    return () {
      previous();
      next();
    };
  }
}
