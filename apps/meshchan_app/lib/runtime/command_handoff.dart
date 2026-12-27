part of 'protocol.dart';

/// Upper bound on command exposure if this generation's ledgers are lost.
///
/// The application observes envelope dispatch, not individual submissions.
/// One wired start can cover initialization, compatibility writes, queue
/// reads, datagrams and retries. One BLE Commit can outlive its acknowledgment.
/// Nothing in a local close receipt attests to remote execution or mirrored
/// replies, even for an attempt that returned success. Keep these bits across
/// history compaction without retaining targets, payloads or native tokens.
final class CommandHandoff {
  CommandHandoff(this.generation, {CommandHandoff? inherited})
    : wired = inherited?.wired ?? false,
      bleCommit = inherited?.bleCommit ?? false;

  const CommandHandoff._(this.generation, this.wired, this.bleCommit);

  final int generation;
  final bool wired, bleCommit;

  /// No product provider can prove isolation from a lost ledger. This applies
  /// to all command destinations, including a different transport or address.
  bool get restricted => wired || bleCommit;

  /// Latch before sending. Queued work, enumeration, discovery and Prepare
  /// alone have no authority to issue commands. A later result cannot remove
  /// earlier exposure. This handoff only governs *future* generations.
  CommandHandoff beforeDispatch(RequestEnvelope envelope) {
    if (envelope.generation != generation) return this;
    return switch (envelope.request) {
      DeviceStartRequest() when !wired => CommandHandoff._(
        generation,
        true,
        bleCommit,
      ),
      CommitBleStart() when !bleCommit => CommandHandoff._(
        generation,
        wired,
        true,
      ),
      _ => this,
    };
  }
}
