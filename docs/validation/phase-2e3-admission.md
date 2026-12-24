# Phase 2E.3 · Admission of the next device operation

## Baseline and scope

On December 22, 2026, GitHub reported [PR #90](https://github.com/007pig/meshchan/pull/90)
merged at `e1518248e18b1c2662a31c0ae3b62960a26da18c`, with final head
`ac45874131ee86702e597a30206c862cd6a7d1ee`. The clean local master and
freshly fetched origin/master matched the merge. The validation subject is
the working tree on `codex/phase-2e3-admission` above that merge.

This is a software check of the [A/B contract](../releases/phase-2e-plan.md#admission-contract-for-a-and-b)
using the [2E.2 evidence](phase-2e2-attempts.md#reading-the-evidence-in-2e3).
No product data, hardware, deployment, RF, signing, packaging or GUI acceptance
was involved.

## Decision and handoff to 2E.4

The [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) owns the final
decision. The [admission code](../../apps/meshchan_app/lib/runtime/device_admission.dart)
returns an immutable set of restrictions and the earliest required cutoff.
`WorkerDispatcher.lastAdmission` exposes the last assessment locally for tests.
Only the existing sanitized fault crosses the bridge. The result is a snapshot
of a checkpoint, never a reusable permit. The controller still rejects invalid
and overlapping local actions. A direct message has to pass the Worker too.

| Restriction | Evidence and release condition |
| --- | --- |
| stopped or stale | Runtime and envelope, operation kind and ID, validated inputs, pause, Stop, cancellation and confirmed source. A new request needs current authority. Resume cannot revive an irreversible stop. |
| busy | Gate, connector, socket, transport, Session, frame and inbox owners, task and observer subscriptions. Wait for actual release. No request waits in a queue. |
| quarantined | Failed or unknown release. Only positive owner evidence for the original lease can settle that lease. A remaining component hold still blocks. |
| ownership | Every unresolved wired source and the BLE ledger must be covered. A qualified owner can account for old execution, routed replies, queues and consumers or guarantee disjoint use throughout this destination's operation. |
| expired | Monotonic time must be strictly before all applicable deadlines, including after synchronous provider evaluation. A fresh action needs valid evidence. |

The initial check and lease acquisition are synchronous. BLE Prepare reserves
the gate. The [preflight and Commit](../../apps/meshchan_app/lib/runtime/ble_start_admission.dart)
check scope, mapping and the separate preparation deadline. Only Commit admits
a child. Rechecks exclude the exact current attempt under its lease. The
admitted request keeps its original target, source and resolved parameters.
A later edit changes future choices. Permission is checked after resolution,
inside [registration](../../packages/meshchan_core/lib/src/recording/run_store.dart)
before each candidate insert, before construction, around Open and on each
write. An expired underlying open can still have `openSucceeded == true` and
`wiredEvidenceValidAfterOpen == false`. A skipped post-open check stays null.
USB checks again after the parent write before issuing a compatibility query.
The BLE proxy and GATT owner enforce the evidence deadline on later writes
and forward it to the native submission gate separately from the Session budget.

[Attempts](../../apps/meshchan_app/lib/runtime/device_attempt.dart) keep the
first terminal observations, logical summary and actual save receipts.
Registration, logical save and cleanup failure are separate from physical
release and command submission. Discovery uses only its applicable lease and
release rules. Command uncertainty alone leaves the healthy SQLite owner
available to offline work and History.

For wired use, read all retained attempts and the retirement summaries.
`unresolvedCount` already includes compacted matches and summarized unresolved
empty reads. Incomplete observation remains a hold. A proven withdrawal can
retire that command only. The newest lease for a source group identifies the
inclusive range a proof must cover. A quiescence observation must follow the
last relevant settlement. Isolation cannot qualify the same source or the
overflow bucket. The null bucket requires a global accounting of its sources.
Proof does not delete the observations. Reassessment after trimming still
includes the risk. The limits remain 64 prior attempts, 8,192 historical
command details, 32 named summary buckets and 4,096 detailed empty successes
per attempt.

The [BLE ledger](../../apps/meshchan_app/lib/runtime/ble_command_path.dart)
still owns pending native submissions, uncertain holds and possible mirrored
destinations. It distinguishes verification, clearance and destination checks.
A successful BLE reply may still be mirrored. Wired use advances potentially
shared verification boundaries. Enumeration does not. A different address,
token, path spelling, new socket, EOF or local generation cannot identify an
untagged wire reply.

## E04 and counted controls

The first two [loopback regressions](../../apps/meshchan_app/test/attempt_loopback_test.dart)
failed on the baseline. Both Check and recording returned an acceptance
instead of `commandPathUnverified`. The final matrix uses a fresh directory
per trial and keeps the same Worker alive for A and B. It snapshots counts
before B, after refusal and after releasing the old handler. A separate
listener, factory, resolver, recording wrapper and independent SQLite reopen
check the effects. The [lower-level counterexamples](../../packages/meshcore_link/test/tcp_ownership_test.dart)
still allow misrouting to a replacement pending slot.

For all eight E04 combinations (Check or recording, OK or ERR, already queued
or generated after close), A has one child, one factory, one lookup, one open,
one delivery, one accept, four submissions including one datagram and one
original run. The acceptance wait ends in `requestTimeout`. The old reply is
discarded by its owner after B is refused. No replay occurs. B adds zero
children, factories, lookups, opens, deliveries, accepts, submissions, datagrams,
registrations or History IDs. Trying USB also adds zero. The result and first
observation time match the original run on independent reopen.

With two controlled, independent listeners, B can instead complete one Check.
The old OK is released while B waits for its own query response. B remains
pending until its private peer answers. A subsequent C related to A is refused
even with a receipt for B. A separate Check followed by Ping requires a new
request after a quiescence observation. A failed lookup with zero submissions
needs no remote proof for the next Check.

| Scenario | Control and observation |
| --- | --- |
| R03a–c | Resolver, late transfer, socket close and Check observer barriers reject both B kinds. A closes the late socket once. Release launches nothing. |
| R04 | The [admission matrix](../../apps/meshchan_app/test/device_admission_test.dart) reports unknown release after two Check writes. Wrong-lease proof leaves quarantine. Matching proof clears only the local restriction. Expired destination evidence blocks both B kinds at all three points. |
| R05a–b | Hold DEVICE_QUERY after one write, APP_START after two, or the second queue read after five submissions including one accepted datagram. Both B kinds add zero work. The queue is never reread. |
| History | The admission matrix and [dispatcher tests](../../apps/meshchan_app/test/device_dispatcher_test.dart) cover partial evidence across two sources, USB child write failure, response before write failure, 4,097 reads, command and target overflow, late receipts and trimming between admission and factory. |
| Permission | Mismatched, missing, throwing, future, equal-time and expired observations fail closed. Expiry before insertion leaves no run. Expiry before factory retains the committed run. Expiry before Open yields zero opens. Expiry before the second command allows only the first. |
| R07a, c, d | [Diagnostic tests](../../apps/meshchan_app/test/diagnostic_admission_test.dart) reject invalid saved sources and preserve admitted bindings. Cancellation after durable registration leaves one child, one canceled run and zero factories or writes. Stop followed by Resume still rejects both requests. |
| R07b and E06 | [BLE admission](../../apps/meshchan_app/test/ble/ble_start_admission_test.dart) refuses both actions with selection alone, two requests and zero children, connections, writes or runs. Controlled grants exercise Prepare, Commit, Check and recorded Ping with one open per operation and one Ping run. DNS and TCP accepts are N/A. |
| Discovery and shared interfaces | [Scan tests](../../apps/meshchan_app/test/ble/ble_scan_dispatcher_test.dart), [retained replies](../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart) and [USB selection](../../apps/meshchan_app/test/usb_selection_test.dart) separate scan and observer cleanup from enumeration, selection and authority. Reconfirmation cannot drain a mirrored queue. |
| Normal operations | TCP Check has one accept, two submissions, zero datagrams and no row. [USB](../../apps/meshchan_app/test/usb_initialization_transport_test.dart) has four submissions per successful handshake. A private peer receipt permits the second Check. Finite Responders send zero and two datagrams respectively, each with one run. |

Save counts use registration attempts / committed runs / logical commits /
cleanup commits / new History IDs. The recorded loopback trials, including
all eight E04 trials, observed **1/1/1/3/1**. Two intermediate cleanup
transactions and one final transaction updated the same ID. R07c observed
**1/1/1/2/1** with one intermediate transaction. Cancellation after calling
`record` but before the first insert instead produced no save receipts and
no run. Reopened History establishes durable counts. While a writer still
owns the directory, an independent reader's observation is unknown.

## Production boundary

The normal Worker has no qualified wired evidence provider. A TCP Check's
two successful matches and the extra USB compatibility queries lack verified
exclusive ownership. A subsequent related command therefore remains blocked
even after a locally successful Check. A first operation with no retained
risk or a fully released, proven unsubmitted predecessor can proceed.
Selection alone cannot supply BLE authority. No socket, scan, restart or
delay qualifies a deployment. See [TCP qualification](../protocol/tcp-transport.md#qualification-decision)
and [BLE ownership](../protocol/ble-transport.md#owners-and-admission).
The source ledger lives only within the runtime. No persistent lock, retry,
automatic switch, new wire field or recovery control was added.

The [TCP driver](../../apps/meshchan_app/tool/tcp_process.dart) first uses
the unchanged product entry and observes one EOF and a refused Ping with
empty History. A separate fixture entry uses the default production factories
and publishes receipts only after controlled handlers retire. Withholding
the timed-out handler's receipt blocks Responder on the other listener.
A new explicit request after that receipt succeeds. The qualified scenario
has six EOFs and three runs. Saved Check to Ping has two EOFs and one run.
Both independent inspections passed with no pending requests or receive ports
at shutdown. Scripted USB and diagnostic fixtures similarly observe their own
closed private streams. None of these test providers ships in the product entry.

## Local verification

Used Dart 3.14.0 from Flutter and `/opt/homebrew/bin/python3` 3.15.3.
A Homebrew compiler invocation initially failed to link the system library.
The following process-local PATH selects the SDK and Apple tools without
changing global settings. Two Core child processes initially reported
`storage_open_failed` during overlapping verification. The two exact cases
passed together on rerun and the full Core rerun passed. The trigger was
not established. The first App pass exposed a missing owner receipt in
the USB-09 positive fixture. Its scripted owner now supplies that receipt.
The native-channel tests also check the evidence deadline on later writes.

```sh
export PATH="/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin:/usr/bin:/bin:/opt/homebrew/bin:$PATH"
dart analyze --fatal-infos
git ls-files -m -o --exclude-standard -z -- '*.dart' |
  xargs -0 dart format --output=none --set-exit-if-changed
(cd packages/meshcore_link && dart test)
(cd packages/meshchan_core && dart test)
(cd apps/meshctl && dart test)
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1)
work="$(mktemp -d)"
for suite in tcp diagnostic ble_bridge
do
  /opt/homebrew/bin/python3 "apps/meshchan_app/tool/check_${suite}_process.py" \
    --dart "$(command -v dart)" --evidence-root "$work/$suite"
done
```

Link passed 69 focused and 391 full tests. Core passed 422 and CLI passed
340. The focused App run passed 383 tests. A follow-up covering the revised
release barrier, independent reply timing, irreversible Stop and selection
fixtures passed 61 tests. The TCP driver passed, as did five diagnostic
cases and all four BLE bridge modes (normal, denied, worker loss and root
retirement). The device process and four Python TCP driver tests also passed.

The full App rerun passed 905 tests with one default skip. The closed-store
interop test requires separate `INTEROP_DIR` and `INTEROP_EXPECTED` fixtures.
The affected loopback and gate tests were also rerun separately after
strengthening their barriers. Final analysis reported no issues and formatting
checked 31 Dart files with no changes. Markdown structure, local links and
anchors, baseline and index whitespace, staged changes and untracked files
were reviewed. The index was empty. Local logs and fresh process receipts
are under `/private/tmp/meshchan-e3-1797959080733`.

## Review follow-up on reply delivery and registration

Three regression assertions failed before the fix. A final wired SelfInfo
delivered at the proof cutoff still completed Check, the BLE proxy delivered
a frame at expiry after a successful local write, and a denied insert left
the operation error empty.

The wired adapter now checks permission when delivering frames to Session.
A reply one microsecond before expiry completes Check. At equality the
adapter closes once and the submitted APP_START remains unresolved. The
BLE proxy rejects expired frames before forwarding or acknowledging them.
The controlled release with unknown submission retains an uncertain write.
When the transaction guard declines the first insert, the Worker keeps the
sanitized fault for that attempt. Both terminal and published snapshots
report `commandPathUnverified` with no run, saves or factory calls.

The two affected test files passed 38 tests. A wider App run passed 312
tests including those 38, using `flutter test --no-pub --concurrency=1`
with device admission and dispatch, recording adapter and worker, diagnostic
admission and worker, BLE worker proxy, start admission, retained replies
and GATT transport, USB initialization and TCP attempt loopback tests.
Root analysis with fatal infos, formatting of the five changed Dart files
and whitespace checks passed. The full suites and process counts above
describe the earlier validation before this follow-up.

## Review follow-up on partial wired writes

A single frame can cross multiple TCP readiness events or serial retry
delays. Four controlled Worker tests reproduced a second native write after
the evidence deadline. The first call accepted zero or two bytes on each
transport. The tests advance the Worker clock to the exact cutoff while the
TCP socket awaits write readiness or the serial retry is suspended.

The Worker now installs a synchronous write guard before Open, independently
of evidence instrumentation. USB forwards the guard to the underlying serial
transport and retains its separate check before a compatibility query.
Each transport checks immediately before counting and making each native
write. All four cases now stop at one native call, preserve the original
byte count and unresolved command, and close once. This cannot retract
bytes already handed to the operating system. Positive transport tests
also verify that valid short writes resume at the correct offset and check
permission before every call.

This follow-up passed all 391 Link tests, 15 CLI serial and TCP loopback
tests, and 137 App tests covering device and diagnostic admission, USB
initialization, BLE admission and retained replies, and Worker TCP loopback.
Root analysis with fatal infos, Dart formatting and whitespace checks passed.
Only controlled transports and isolated software fixtures were used.

## Review follow-up on wired open

Three Worker tests reproduced access after expiry during explicit TCP
resolution, USB metadata lookup, or serial object creation. The Worker
now installs the same permission check for opening and writing. At the
deadline, the TCP connector and native serial open are skipped. Two more
tests cover expiry during serial open and configuration. Cleanup still
closes and disposes the acquired port once without starting the reader.

The default TCP connector delegates DNS to RawSocket.startConnect. The
check runs before that call and cannot retract a request already submitted
to the SDK. The post-open check remains in place.

All 393 Link tests, 15 CLI serial and TCP loopback tests, and 140 focused
App tests passed. Root analysis with fatal infos and formatting checks
passed. This follow-up used software fixtures only.

## Review follow-up on expiry before the first write

Two Worker tests expired permission after dispatch but before the first
native TCP or USB serial write. Both previously recorded an unresolved
command despite zero native calls. Both now record an unsubmitted command
and leave no outstanding hold for that attempt. The original source
attempt retains its own risk.

The shared write check only withdraws a command when permission fails
before any native call. Four retry tests still retain unresolved status
after a native call accepts zero or two bytes.

All 393 Link tests, 142 focused App tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on BLE reply before write receipt

With SelfInfo already buffered, a successful APP_START receipt at the
evidence cutoff previously completed Session initialization. The proxy now
rejects that receipt with evidenceExpired. The command remains unresolved
and the bridge reports an uncertain write after release. A receipt one
microsecond earlier still completes initialization with a matched reply.

Both boundary tests passed along with the other tests in eight focused
BLE suites (280 tests total). Root analysis with fatal infos and Dart
formatting checks passed. These tests used software fixtures only.

## Review follow-up on wired replies before write receipts

With SelfInfo buffered, controlled plain and deadline transports both
completed Check incorrectly when the APP_START receipt arrived at the
evidence cutoff. The USB compatibility query already failed at that
boundary in the tested ordering. Both wired send methods now check
permission after local success, before Session can use the cached reply.
The original command retains its completed local write without a spurious
write failure.

Six Worker cases cover all three paths at the cutoff and one microsecond
before it. All 176 focused App tests, 393 Link tests and 15 CLI serial
and TCP loopback tests passed. Root analysis with fatal infos and Dart
formatting checks passed. Validation used software fixtures only.

## Review follow-up on local BLE write evidence

The cached SelfInfo tests now check the APP_START local write flags.
Before the fix, a successful receipt at the evidence cutoff left the
write marked incomplete. The proxy now records success on the command
captured at dispatch before applying the deadlines. At the cutoff the
write is complete without a local failure, while initialization fails,
the command stays unresolved and the bridge reports an uncertain outcome.
One microsecond earlier, initialization succeeds.

All 280 tests in eight focused BLE suites passed with software fixtures.
Root analysis with fatal infos and Dart formatting checks passed.

## Review follow-up on BLE admission diagnostics

Two recorded BLE tests reproduced an empty restriction set after loss of
path evidence before registration or after commit but before transport
creation. Both checks now record the ownership restriction in lastAdmission
before denying access. The first case inserts no run. The second keeps
the committed run and its failure and cleanup records. Neither opens BLE.

All 337 tests across 11 focused App suites passed with software fixtures.
Root analysis with fatal infos and Dart formatting checks passed.

## Review follow-up on silent Responder expiry

The App accepts Ping and Responder starts. Two recorded Responder tests
returned an empty inbox and then sent no further traffic. Before the fix,
both wired and BLE runs recorded completed after their access cutoff.

The Session now watches the effective access deadline on the transport's
evidence clock, independently of request and initialization budgets.
An early wake rechecks the remaining time. Expiry terminates reception
through normal Session failure and cleanup. The diagnostic records
receptionFailed, releases the inbox and frees the gate without another
read. Session invalidation cancels the timer.

The GATT tests distinguish the session access timer from the operation
timers when driving timeout order. All 378 focused App tests, 393 Link
tests and 15 CLI serial and TCP loopback tests passed with software
fixtures. Root analysis with fatal infos and Dart formatting checks passed.

## Review follow-up on delayed timer delivery and TCP handoff

Wired and BLE Responder tests reproduced a completed result when the
evidence clock reached the cutoff but the access timer had not fired.
The diagnostic now checks the same absolute deadline synchronously
before committing success. If reception has already ended, expiry at
commit records sessionFailed. If the access timer interrupts reception
first, it records receptionFailed. Both paths release the inbox and gate.

A controlled TCP test delivered the socket at the cutoff without firing
the timer. The transport previously subscribed to socket events once.
It now takes ownership for cleanup and checks permission before configuring
the socket or starting the reader. The test verifies one close, no reader
subscription and zero command submissions.

The wired control case still completes one microsecond before expiry.
All 382 focused App tests, 393 Link tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on expiry between Session callbacks

Two controlled tests previously completed initialization after the access
cutoff without firing the timer. Session now checks access before settling
a successful command and again in the initialization microtask before
sending APP_START or entering ready.

In the wired Check, SelfInfo settled APP_START while permission was valid.
Expiry before the next microtask preserves that command result and prevents
Check success. In the BLE case the proxy accepted the local write receipt
before expiry, but Session had yet to settle the cached SelfInfo. Expiry
keeps the write complete, the command unresolved and the bridge disposition
uncertain. The timely BLE control still connects.

All 384 focused App tests, 393 Link tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on BLE error reply attribution

The BLE proxy accepted ERR one microsecond before the cutoff. When the
Session clock reached the cutoff during synchronous frame delivery, the
command previously settled as rejected. Session now checks both the
request and access deadlines before attributing a reply. The expired ERR
remains observable on the original command, which stays unresolved with
an uncertain BLE write. A timely ERR still settles as a device rejection
without waiting for a local write receipt.

All 386 focused App tests, 393 Link tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on direct Session dispatch

A Link fixture implements ExpiringCompanionTransport without App guards
or per-command deadline support. With the timer held back, three tests
previously observed an open after timer setup crossed the cutoff, a
DEVICE_QUERY after open completed at the cutoff, and a queued read sent
at the cutoff. Session now checks access immediately before opening and
before recording dispatch or handing a command to the transport.

The expired queued read remains unsubmitted and creates no unresolved
command. The same read one microsecond before expiry completes normally.

All 397 Link tests, 386 focused App tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on expired inbox delivery

With the timer held back, ChannelData at the cutoff reached the inbox
both during a pending read and after an empty read. Session now checks
access after decoding and before publishing to reception or the
unassociated response stream. It keeps the original pending request
to record the observed reply without attributing it to the command.

Four controlled Link cases cover both read states at the cutoff and one
microsecond earlier. Expired frames produce zero published entries and
zero unassociated responses. A pending read stays unresolved, while a
previously completed empty read retains its result.

All 401 Link tests, 386 focused App tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on layered deadlines and BLE history

The wired wrapper previously hid the inner transport's access deadline.
An expired transport opened without a Worker cutoff, and an idle Check
timed out waiting for a reply when the inner clock alone expired. The
Session now watches each deadline on its own clock. Tests use clocks
with different origins, expire each independently, and check that both
timers are canceled during cleanup. An already expired inner deadline
prevents Open even when the Worker has no deadline.

A separate test withdrew wired proof at final admission. The failed
attempt made zero factory calls but previously invalidated a BLE
quiescence observation. The ledger now collects evidence and runs the
remaining checks before committing wired use. The next BLE Prepare
accepts the earlier observation. Actual wired use still invalidates
observations made before settlement.

All 401 Link tests, 390 focused App tests and 15 CLI serial and TCP
loopback tests passed with software fixtures. Root analysis with fatal
infos and Dart formatting checks passed.

## Review follow-up on local write receipts

Recorded Ping and Responder tests used a wired fixture that advanced the
clock to the access cutoff as the local write completed. Before the fix,
both History records reported an incomplete write despite confirmed Link
evidence. The Session now includes that evidence when freezing command
failure details. Both tests read back the saved write and failure facts
and check that the command remains unresolved with device acceptance
unconfirmed.

All 401 Link tests, 85 Core recording tests and 108 focused App tests
passed. Root analysis with fatal infos passed.

## Review follow-up on USB access checks

Four software tests reproduced the USB wrapper gaps before the fix.
An expired inner transport opened once, and an idle session had no
access timer. The wrapper now exposes inner deadlines before Open.
Tests confirm zero opens after expiry and one close on idle expiry.

With an unguarded inner transport, revocation now prevents dispatch
and writing both during initialization and after the handshake. The
compatibility query retains its separate check after the main write.

All 403 Link tests, 81 focused App tests and 3 CLI serial tests passed.
Root analysis with fatal infos and Dart formatting checks passed.

## Review follow-up on USB compatibility queries

Two direct Link tests held the DEVICE_QUERY or APP_START write receipt
until the inner access cutoff, without firing the timer or installing a
Worker guard. Both previously sent one extra query. The USB wrapper now
checks the same inner deadlines as Session before each write. Both tests
confirm the completed primary write, no extra query or evidence entry,
the original expiry error, one close and timer cancellation.

The sandbox denied TCP loopback binding. With local sockets permitted,
all 405 Link tests, 81 focused App tests and 3 CLI serial tests passed.
Root analysis with fatal infos and Dart formatting checks passed.

## Review follow-up on early replies and USB cleanup

With only an access deadline, an early reply previously counted as a
settled response even when the write receipt reached the cutoff. The
exclusive Link test now verifies one unresolved command at the cutoff
and a settled response one microsecond earlier.

Pre-open expiry previously skipped closing an existing USB transport.
Tests now verify zero opens and exactly one close, including when close
fails. The connection reports the original expiry and Session close
reports the cleanup error. Lazy native creation remains deferred.

All 408 Link tests, 124 focused App tests and 3 CLI serial tests passed
with software fixtures. Root analysis with fatal infos and Dart
formatting checks passed.

## Review follow-up on raw Send and Listen

Both Core recording tests previously saved completed when access expired
after OK or an empty read but before the access timer ran. The raw
operation now checks access synchronously. Tests read back sendFailed
and receptionFailed, preserve device acceptance for Send, and verify
timer cancellation and one transport close.

All 424 Core tests passed. After removing a redundant test import,
all 87 recording tests passed again. Root analysis with fatal infos
and Dart formatting checks passed.

## Review follow-up on inbox acquisition

A paused entries subscription prevented the initial read while the access
timer remained dormant. At the cutoff, start previously acquired the inbox.
The synchronous access check now rejects start and leaves the inbox unused.
One microsecond earlier, start still acquires the inbox. Neither paused
case dispatches a read, and both close the transport exactly once.

All 410 Link tests and 87 Core recording tests passed. Root analysis
with fatal infos and Dart formatting checks passed.

## Final pre-PR validation

The final software run used Dart 3.14.0 and `/opt/homebrew/bin/python3`
3.15.3. The full suites passed 410 Link, 424 Core, 340 CLI and 944 App
tests. The App skipped one closed-store interop test because its separate
`INTEROP_DIR` and `INTEROP_EXPECTED` fixtures were absent. Four Python
TCP driver tests passed. Fresh TCP, diagnostic (five cases) and BLE bridge
(four modes) process checks passed. Root analysis with fatal infos,
format checks for 46 changed Dart files, local Markdown links and anchors,
and Git whitespace checks passed. These checks used software fixtures only.

## PR follow-up on inbox duration expiry

With entries paused and the access timer still pending, the duration
callback previously reported normal completion at the access cutoff.
It now checks access first. The receiver reports session failure with
the original expiry cause at the cutoff and normal completion one
microsecond earlier. Both cases release the inbox without a read.

All 412 Link tests, 87 Core recording tests and 57 App admission tests
passed. Root analysis with fatal infos and Dart formatting checks passed.

## PR follow-up on Ping response timeout

After OK, a delayed access timer previously allowed Ping to save a
response timeout at the access cutoff. History now records session
failure at the cutoff and response timeout one microsecond earlier.
Both cases retain device acceptance. Checking every intermediate callback
initially lost a Responder write receipt. Restricting the new check to
timeout decisions preserved that receipt and the existing success checks.

All 412 Link tests, 89 Core recording tests and 83 App admission and
loopback tests passed on rerun. Root analysis with fatal infos and
Dart formatting checks passed.
