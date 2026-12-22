# Phase 2E.2 attempt and command evidence

The source baseline was `cd53eba3c90c7f18fb6101a5ce6a21bbd29d9579` on
`master`. The [2E.1 plan](../releases/phase-2e-plan.md) defines the counting
contract. All trials below use owned loopback or controlled transports.

## Reading the evidence in 2E.3

- `RuntimeController.deviceIntentCount` includes local refusals. The
  [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) counts received
  Start and Prepare requests separately from execution admissions. BLE
  Commit admits a child under the existing reservation. Check cancellation
  carries the original runtime generation. The latest intent on each side
  retains only runtime, kind, request ID and diagnostic operation. Admitted
  attempts keep request metadata without Ping content or Send payloads.
- Inspect every outstanding entry in
  [WorkerDispatcher.attempts.retained](../../apps/meshchan_app/lib/runtime/device_attempt.dart).
  Match runtime, kind, request ID, child ordinal and lease. The envelope,
  BLE scope and native write IDs, saved selection source and recording run ID
  have separate meanings. Use the captured target and the immutable
  `attempt.resolvedParameters` for the merged diagnostic settings. They
  exclude message bytes and survive profile edits and deletion. BLE writes
  count at bridge handoff after local capacity and deadline checks.
- [LinkEvidence](../../packages/meshcore_link/lib/src/link_evidence.dart)
  combines Session reservations and replies with actual adapter dispatch,
  write progress and resource settlement. For guarded wired opens,
  `openSucceeded` reports the underlying open. `wiredEvidenceValidAfterOpen`
  reports the separate authorization check and stays null if it never ran.
  USB completion queries reference
  their parent ordinal. Compare response, write and settlement order within
  one attempt. A failed command can still have a response. Check
  `link.unresolvedCount`, incomplete observation and each resource independently.
  When a new attempt supersedes a released wired attempt, successful matches
  without attribution move to `link.compactedMatches`. Each immutable entry
  retains its ordinal, opcode, USB parent, Session handoff ID, write progress
  and event order. Use `link.unverifiedMatches` only for totals by opcode.
  These entries still count as submissions and unresolved work.
  `link.unresolved` lists individual exceptions such as unanswered reads
  and failed writes.
  Ordinary wired matches lack independent proof of exclusive ownership.
  Keep BLE command history and gate checks in force.
- In addition to the current attempt, each Worker keeps up to 64 prior
  attempts and 8,192 command details across them, including compacted matches.
  At admission, ordinary wired matches are summarized first. A single run
  exceeding the command budget goes directly to a summary on retirement.
  If `attempts.historyIncomplete` is true, also inspect
  `attempts.summarizedHolds`. It counts attempts, submissions, datagrams,
  unresolved commands and attempts with other holds at retirement. The first
  32 distinct targets have individual buckets. The null bucket covers all
  additional targets. Treat it as potentially shared with every path.
  Target spelling alone cannot prove independence. Summaries lose individual
  identities and cannot be cleared by a later receipt or successful operation.
- Each attempt retains details for its first 4,096 successful empty queue
  reads. Further empty successes increment `summarizedEmptyReads` and set
  `observationIncomplete`. Their ordinals are the gaps from 1 through
  `reservations` across `commands` and `compactedMatches`. Individual write
  progress, event order and native IDs are unavailable for those gaps.
  `unresolvedEmptyReadsInSummary` is already included in `unresolvedCount`
  and opcode totals. Failed, pending and nonempty reads retain full detail
  until normal retirement.
- [RecordingEvidence](../../packages/meshchan_core/lib/src/recording/recording.dart)
  counts save attempts at their source. Inspect state, phase and
  `finalCleanup` under the original run ID. The first `logicalSummary` and
  `observedAt` survive retirement of the UI snapshots. If `logicalClockFailed`
  is true, the logical phase reports failure before calling storage. It adds
  no logical entry to `saves` and the attempt remains outstanding. Inspect host
  subscriptions and App observer cancellation even after Core reports done.
  Only an independent reader after release establishes the History delta.

## Controlled observations

Access counts are children / lookups / opens / deliveries / accepts.
Writes count submissions / datagrams. Saves count registrations / committed
runs / logical commits / cleanup commits / new History IDs.

| Trial | Access | Writes | Evidence |
| --- | --- | --- | --- |
| E01 restore and confirm | 0/0/0/0/0 | 0/0 | No start, registration or new History ID |
| R01 Check | 1/1/1/1/1 | 2/0 | One connection, client EOF, no run |
| R02 temporary lookup failure | 1/1/1/0/0 | 0/0 | No dial, retry or run |
| R05a held query or App Start | 1/1/1/1/1 | 1/0 or 2/0 | Last command unanswered, no run |
| R05b held read after OK | 1/1/1/1/1 | 5/1 | Two reads, no matching PONG, one run |
| R05c held send | 1/1/1/1/1 | 4/1 | One read, acceptance unknown, one run |
| R06 OK alone | 1/1/1/1/1 | 4/1 | Peer response unconfirmed, one run |
| R07c cancel after registration | 1/0/0/0/0 | 0/0 | No factory, saves 1/1/1/2/1 |

The [Worker trials](../../apps/meshchan_app/test/attempt_loopback_test.dart)
compare actual peer frames and reopened rows, including zero and two
Responder sends. Separate exclusive Core fixtures cancel a Ping with the
read or send held and pause close. Both yield **1/1/1/3/1**. Two intermediate
cleanup changes and one final transaction update the same run. R07c has one
intermediate change. Count actual transactions for each ordering.

The TCP Session barrier distinguishes a withdrawn reservation from a single
dispatch with zero or two bytes accepted. R03 and R04 tests hold lookup,
socket close and observer cancellation separately and exercise failed,
wrong-lease and late release reports. The ownership fixture deliberately
routes queued and newly generated old replies to another pending slot.
Local close leaves the R05c send unresolved. A new connection cannot
establish ownership of an untagged OK or ERR.

## Reproduce

From the repository root with Dart 3.14.0 and
`/opt/homebrew/bin/python3` 3.15.3, use the system compiler for native hooks.

```sh
export PATH="/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin:/usr/bin:/bin:/opt/homebrew/bin:$PATH"
dart analyze --fatal-infos
(cd packages/meshcore_link && dart test)
(cd packages/meshchan_core && dart test)
(cd apps/meshctl && dart test)
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1)
```

Repeat the [TCP process check](../testing.md#macos-app-tcp-2b4) and
[recording process check](../testing.md#recorded-diagnostic-checks-1d7)
with fresh directories. Production DNS internals, RF delivery, physical
hardware and deployed reply isolation remain unverified. These tests cover
single attempts. Unified replacement admission, retries, switching and
Worker-loss recovery remain later work.

## Local results

Analysis and formatting passed. The full suites passed 391 Link, 421 Core,
340 CLI and 877 App tests. The default App suite skipped one closed-store
interop test requiring separate `INTEROP_DIR` and `INTEROP_EXPECTED` fixtures.
The production TCP process reported six client EOFs and three independently
reopened runs, plus two EOFs and one run in the saved-selection trial.
Both workers exited with no pending requests or receive ports. All five
controlled diagnostic process cases passed.
