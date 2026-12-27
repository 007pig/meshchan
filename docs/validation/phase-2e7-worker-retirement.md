# Phase 2E.7 Worker retirement

## Scope and baseline

On December 26, 2026, the initial clean local master and fetched origin/master
both resolved to [284b58b](https://github.com/007pig/meshchan/commit/284b58b88267c8cac7ea63ea2b0226fde7a0f886),
the merge of PR #94. The implementation branch is
`phase-2e7-worker-retirement`. This covers R08 and the retirement portion of
[E07](../releases/phase-2e-plan.md#worker-and-directory-barrier).
There is no recovery action, replacement controller, alternate directory,
automatic retry, lock manipulation, or change to schema 2.

## Evidence contract

The application constructs the [controller](../../apps/meshchan_app/lib/runtime/controller.dart)
in [main](../../apps/meshchan_app/lib/main.dart). It keeps the original
directory resolver and an in-memory, generation-scoped
[retirement view](../../apps/meshchan_app/lib/runtime/retirement.dart).
Read a new view on notification. Previously returned views and shutdown
outcomes remain immutable. A page does not own the fault listener.

| Question | Authority and stopping rule |
| --- | --- |
| Can the generation still start work? | The controller fences requests before notifying listeners, cancels reply timers, revokes retry and preparation, and rejects late grants. A dispatched request may have run. The Worker stops the parent, active child and registration through its existing stop path. |
| Was a Worker created? | Only a final creation result settles this question. Early stop, directory resolution failure and SDK rejection need no exit. A late creation success still requires the original exit port. Losing Hello does not authorize disposal. |
| Can a writer still commit? | The [dispatcher](../../apps/meshchan_app/lib/runtime/worker.dart) waits for opening, the database queue, device work, maintenance and History before closing. [StorageHandle](../../packages/meshchan_core/lib/src/storage/storage.dart) drains active work, closes SQLite and releases [DirectoryOwnership](../../packages/meshchan_core/lib/src/storage/ownership.dart), including the original reservation and flock descriptor. No product reader probes the lock. |
| Is the receipt usable? | A sent Shutdown, its request ID, the outer and inner generation, closed phase, free gate, settled applicable resources and a closed store or consistent nonacquisition are required. The root acknowledges a positive report once. A report does not replace business state. An ordinary closed event, exit notification, timeout or error alone never suffices. |
| What stays open? | With a live child the three client ports carry events, errors and exit. After exit with a sent Shutdown but no usable receipt only the event port stays available for a late report. Without a sent Shutdown no report can correlate, so the client disconnects and records unknown ownership indefinitely. No retry timer polls for proof. |
| What about Bluetooth? | The [root broker](../../apps/meshchan_app/lib/ble/ble_root_broker.dart) fences native work and independently retires both bridge ports on confirmed peer loss or rejection. The discovery binding waits for the scan, connection hold, frames and passive observer. The Worker receipt covers proxy and session settlement. Neither broker idle nor zero client ports proves native release. |
| What permits Quit? | [DraftQuitCoordinator](../../apps/meshchan_app/lib/drafts/quit_coordinator.dart) retains the editor and composition decisions, shared native exit request and output drain. The controller requires release and actual exit for a spawned Worker, then finishes client disposal. |

A failed open with confirmed nonacquisition can report owner none. A read
failure after opening can retain a live owner. Ambiguous cleanup, failed
close and lost receipts leave replacement blocked. The ordinary build has
no independent witness for the missing Worker report. History and the last
commit are unknown in that case, even if an isolated test owner can report
them privately.

## Event order and counts

The [shutdown tests](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
use real SDK isolates, a test command port and synthetic owner facts. They
hold exit independently of ACK. The receipt after exit is injected on the
existing event channel. These Workers acquire no SQLite or native device
resources. Their reports establish protocol behavior only.

| Order | Intermediate observation | Final observation |
| --- | --- | --- |
| Exit before correlated report | One pending read completes once with an unknown result. The first Quit remains false. One event port remains after exit. | One Shutdown, one positive report and one observed exit. The root sends ACK to a dead endpoint, so receipt by the child is unobservable. Zero pending requests and ports. Replacement allowed. |
| Report before exit | One Shutdown, one report, ACK observed by the live child. Holding exit keeps three ports and blocks replacement. | One exit, zero pending requests and ports. The first timed-out result is still false. A later Quit succeeds. |
| Exit without Shutdown | One observed exit, zero Shutdown envelopes. Unsolicited release cannot settle the owner. | Zero client ports, no valid receipt or ACK, ownership and History unknown. Quit and replacement remain blocked. |
| Observer held | Positive receipt and exit precede permission to finish passive cancellation. The observer remains a blocker. | Releasing the observer permits retirement with zero bridge ports and zero native calls. |
| Creation held | Both startup and shutdown deadlines expire before the launch gate opens. No queued read reaches the child. | Rejection yields no child, exit or Shutdown. Success yields one child, one Shutdown and real exit. Both keep the first fault. |

No controller in those trials creates a replacement. A separate trial
sends wrong request IDs, mismatched generations, inconsistent storage and
gate facts, duplicate reports and late failure. Only the matching report
earns an ACK. A sequence 2 receipt leaves the sequence 10 terminal failure
and UTC observation intact. A wrong Check lease fails to settle the held gate. The Worker-loss-in-backoff trial starts with
a free gate and a live parent. Late release cannot reopen admission.

## Real owners and retained edits

- The [draft test](../../apps/meshchan_app/test/draft_worker_test.dart)
  uses an isolated SQLite directory, production dispatcher and real editor.
  It withholds the reply after a committed update, edits again, reports a
  host failure, requests shutdown and holds the close receipt. It then duplicates the late
  update reply. One initial open, one update, one Shutdown, one closed
  report, one ACK and zero device requests were counted. The original
  revision, uncertain submission and newer local edit stay distinct.
  The status is hit-testable above the controls at 1100 × 850 and 800 × 600.
- The [connection trial](../../apps/meshchan_app/test/connection_actions_test.dart)
  holds a committed confirmation reply. One confirmation and commit, zero
  enumerations and records. An independent reader verifies the last-used
  pointer and empty History after release.
- The [timeout trials](../../apps/meshchan_app/test/runtime_timeout_test.dart)
  hold real open, Hello or settings read. A competing open reports
  `dataDirectoryBusy`. Each trial counts one open, one shutdown and one
  close. After release the independent reader verifies the draft revision,
  original text and empty History. The seed, losing contender and verification
  reader are fixture operations. No product reopen occurs.
- The [recording trials](../../apps/meshchan_app/test/recording_worker_test.dart)
  check the logical result, registration, logical save and cleanup save
  separately from gate release and closed storage. The active trial holds
  transport cleanup after cancellation. No release report arrives at that
  barrier. [Core ownership tests](../../packages/meshchan_core/test/storage/ownership_test.dart)
  confine failed close and failed open cleanup to subprocesses.

The no-device edit fixture intercepts device starts, enumeration and scan
requests at the dispatcher boundary. Without these requests it has no path
to DNS, socket, radio, command, datagram or registration work. Those are
structural exclusions, not separate native counters. The independent
readers are used only after their actual fixture owner confirms close.

## Handoff to 2E.8

Read `controller.retirement.canReplace` and `blockers` before considering
an explicit recovery request. Carry `pendingWrites` into reconciliation
after exclusive acquisition. The list retains operation and request IDs,
object IDs and revisions when available. It contains no text, targets,
credentials or native tokens. A closed writer cannot tell the caller
whether an unacknowledged write committed.

Pass `retirement.commands` to `inheritedCommands`. The two sticky bits in
[CommandHandoff](../../apps/meshchan_app/lib/runtime/command_handoff.dart)
cover wired starts and BLE Commit before the envelope leaves the root.
They survive missing snapshots, retry children, read queues and compacted
history. This deliberately overestimates exposure, including some starts
that failed before submission. The ordinary build lacks a complete
cross-generation proof of remote quiescence and response isolation.
No address, transport change, scan, elapsed time or local close lifts the
inherited hold. Same-generation admission still uses its own ledger.

The [loopback trials](../../apps/meshchan_app/test/attempt_loopback_test.dart)
hide all post-start events from the client. A private observer sees one
child, four submissions, one Ping datagram and real close. The controller
sees exit, three missing recording receipts and no owner proof. A separate
dispatcher on a different fixture inherits the hold with an empty ledger
and reused request and operation IDs. It admits a settings read and blocks
both device starts. New children, lookups, factories and recordings are
all zero. The controlled peer discards delayed OK, ERR and mirrored PONG.
A private post-close reader finds one original run. This isolated admission
test does not implement application recovery.

## Reproduction and corrections

The focused baseline passed 548 tests before edits. The final focused run
adds the GATT transport, profile and recovery status files and the new
cases inside the existing files. Run from the repository root with Apple
tools ahead of Homebrew. Keep Flutter and native asset builds sequential.

```bash
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
flutter pub get --enforce-lockfile --offline
dart analyze --fatal-infos
(
  cd apps/meshchan_app
  flutter analyze --no-pub --fatal-infos
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{profiles,recovery_status,runtime,runtime_shutdown,runtime_timeout,runtime_verification}_test.dart \
    test/{draft_editor,draft_worker,recording_worker,history_worker,export}_test.dart \
    test/{connection_session,connection_actions,device_quit,diagnostic_quit}_test.dart \
    test/{device_worker,device_admission,diagnostic_admission,tcp_retry,attempt_loopback,manual_recovery}_test.dart \
    test/ble/{ble_gatt_transport,ble_scan_runtime,ble_scan_dispatcher,ble_device_check_runtime,ble_start_admission,ble_worker_proxy}_test.dart \
    test/ble/{saved_ble_admission,ble_retained_reply,ble_recording_order}_test.dart
  flutter test --no-pub --concurrency=1 -r expanded
)
(
  cd packages/meshchan_core
  dart test -r expanded test/storage/ownership_test.dart \
    test/recording/run_store_test.dart test/recording/recovery_test.dart
)
for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
  (cd "$member" && dart test -r expanded)
done
PYTHON=/opt/homebrew/bin/python3
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
WORK="$(mktemp -d)"
"$PYTHON" -m unittest discover -s tool -p check_tcp_process_test.py
for suite in runtime device tcp diagnostic ble_bridge; do
  "$PYTHON" "apps/meshchan_app/tool/check_${suite}_process.py" \
    --dart "$DART" --evidence-root "$WORK/$suite"
done
(
  cd apps/meshchan_app
  flutter build macos --release --no-pub
  codesign --verify --deep --strict --all-architectures \
    build/macos/Build/Products/Release/Meshchan.app
)
```

Early runs exposed synchronous stream reentry during fault notification,
premature return from rejected creation, and a widget fixture that mixed
fake time with real Worker initialization. The controller now freezes
synchronously and queues notification, disconnects Worker listeners
independently of passive BLE settlement and initializes startup waiting
in the launch context. The widget fixture uses the real event loop.

Freezing every Worker snapshot initially hid matching USB, TCP and BLE
cleanup. The controller now merges scoped cleanup while preserving the
displayed result. The first matching Check snapshot after a missing Commit
reply can identify the attempt. A separate Stop regression reported
revocation instead of cancellation. Stop now revokes root consent locally
and lets the Worker apply cancellation. Connection invalidation also
preserves the unknown outcome of an outstanding mutation.

## Local validation

The Mac ran macOS 27.3, Xcode 27.3 (27C47), Flutter stable 3.50.0
(ab2912035e), Dart 3.14.0 on arm64 and
`/opt/homebrew/bin/python3` 3.15.3. Offline resolution enforced the
workspace lock. Both analyzers passed with fatal infos. Format verification
reported no changes across the 35 edited and added Dart files.

| Check | Result |
| --- | --- |
| App focused and full reruns | 733 focused passed. Full suite passed 1,091 with one conditional skip. The interop rendering test requires external INTEROP_DIR and INTEROP_EXPECTED fixtures. Neither was supplied. |
| Focused corrections | 12 passed, including wrong lease, timed-out shutdown, BLE fault and Commit order, saved selection, mutation and TCP Stop |
| Core ownership, run store and recovery | 33 passed, including isolated close failure |
| Link, Core and CLI full suites | 423, 426 and 340 passed respectively |
| TCP process checker unit tests | 4 passed |
| Runtime, device, TCP, diagnostic and BLE bridge process checks | All five passed with separate evidence roots |
| Release and signature | Clean macOS build output, universal arm64 and x86_64, 51.3 MB, ad hoc signature. Deep strict verification of all architectures passed. |

The initial device fault child rejected a projection that lost a known
held owner. A negative correlated report with an open database and a
blocked gate now preserves that fact. The repeated checker confirmed
quarantine and isolated process reclamation. An earlier CLI run exceeded
the standard 30-second limit in the competing-owner test and failed the
following native-close test. Both passed in the unchanged full CLI rerun.
The earlier App run included a saved-selection wait timeout, BLE cleanup
and mutation regressions and an incremental compiler using a pre-lease
protocol with the newer test. The selected rerun used the final interface.
No timeout was extended. Host load varied substantially during these runs.
The timing failures did not establish a product cause.

### Build and guest availability

The previous ignored macOS build was moved aside before building. The
current sources still specify 0.1.0-rc.1+10. The executable identities
below refer to the newly built ordinary Release only.

| File | SHA-256 |
| --- | --- |
| Meshchan | `b506b7fab0ba2b38ffeff54668bae91865686ee4f93f768631dd16fce9552861` |
| App.framework/Versions/A/App | `8ba0e9dedcf37abe99b7c25386f9fa110d66633e9ed83855be5dda9919a014b2` |

Both the preflight and the post-build SSH connection to the configured
[macOS guest](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
timed out before deployment. Guest startup, actual native Pinyin, navigation
during input, visual inspection at both sizes, Save and normal Quit remain
unverified. The widget geometry and editor assertions above cover Flutter
only. No host GUI fallback, physical hardware, external relay or RF trial
was used.

### Alternate guest preflight

On December 26 the requested UTM guest `Meshchan-c5cd502-Clean-20261123`
started and displayed the macOS password login screen. Its current address
differed from the original test configuration and its SSH service refused
the connection before authentication. The Apple backend did not support
guest command execution through UTM. The local probe built and passed
signature verification. Both Release hashes matched the table above.
No existing credentials were sent to the alternate address. The guest
runner could not start before login and verified remote access.

After the operator confirmed desktop login, two more TCP checks against
the running alternate guest returned connection refused on port 22.
SSH host-key verification and authentication could not begin. The native
Release scenarios remain unrun. No host GUI fallback was used.

A later scan reached SSH. The temporary host helper counted an SSH banner
comment as a second key and stopped before the fingerprint prompt. After
excluding comments and requiring exactly one valid ED25519 entry for the
target, the live preflight passed. The interactive check reached the prompt
and was cancelled before authentication. Independent fingerprint confirmation
and guest login over SSH are still pending.

After the operator verified the fingerprint and established an SSH session,
the controller confirmed the expected VirtualMac hardware UUID, console user,
macOS 27.2.1, SIP enabled and an unlocked desktop. The existing signed guest
executor reported one display but no Accessibility or screen capture access.
Preparation exited with status 77 before launching Meshchan. The initial
input source list contained only an Irish keyboard layout and the previous
input source shortcut was disabled.

After guest setup, ABC and Simplified Pinyin were present and the previous
source shortcut was enabled on Control-Space. The product executor started
and verified the signed ordinary Release in a fresh guest fixture. All three
Device fields had the expected values (5, 15, 0) and collapsed end selections.
The foreground and focus owner PIDs matched the launched process. A separate
macOS capture consent prompt interrupted the first interaction sequence.
The foreground guard stopped input. This interruption provides no evidence
of a Worker failure or a normal shutdown.

### Completed alternate guest run

On December 26 the operator cleared the capture prompt. The same isolated
Release regained foreground focus. The results below supersede the earlier
connection and permission blockers for the alternate guest. The original
guest was not retried. The host used `/opt/homebrew/bin/python3` 3.15.3 and
the [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner).
A temporary copy of the guarded guest driver added window positioning only
to fit the taller frame above the Dock. Product code and launch flags were
unchanged. The signed executable hash matched the Release table.

| Scenario | Observed result |
| --- | --- |
| Startup and navigation | The ordinary app opened an isolated offline fixture. Device input validation rejected invalid timeout combinations. Navigation to Drafts and back retained no port selection. No Refresh or hardware operation was requested. |
| Layout | The measured 1100 × 882 and 800 × 632 frames included a 32-point title bar. Device and Drafts showed the ready and held states at both requested content sizes. Device guidance wrapped at the smaller width with lower controls below the fold. Drafts stacked the list above the editor and kept the saved status and revision visible. |
| System Pinyin | For both the Device timeout and draft body, original screenshot regions and focus records confirmed marked composition, the expected first candidate and matching focus and foreground PIDs. Navigation and Quit retained the composition in each field. Draft Save also deferred and showed its guidance. A single Space committed each candidate. Both fields returned to ABC and accepted subsequent Latin or numeric input. |
| Save and Quit | Command-S saved revision 1. Continue editing retained the editor. The next dirty Quit with Save completed normally. The app process was gone, the owner was released, Worker creation and exit were confirmed, and pending requests and receive ports were both zero. |
| Independent reopen | After normal process exit, the read-only SQLite check returned ok, schema 2, one draft at revision 2 with the expected title and exact nine UTF-8 bytes, and zero recorded runs. The guest executor exited with code zero, its active lock was absent and the temporary SSH session was disconnected. |

The native checks cover ordinary states. Fault-only status text at both
sizes and out-of-order receipts were tested through deterministic fixtures.
No fault injection was added to the ordinary Release. No physical device,
BLE radio or USB acceptance is implied.

### Review follow-up

Four controlled Worker cases in the [shutdown suite](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
failed before the fixes. These tests use real isolates with synthetic save,
maintenance and release observations. They do not perform database writes.

- An intermediate cleanup save removed the only outstanding recording write.
  The final cleanup observation now settles it during normal operation. A
  fault in between keeps it available for reconciliation even if a later
  release report establishes local retirement.
- The maintenance acceptance reply previously removed a scheduled mutation.
  The handoff now carries the action ID until a matching terminal observation
  or definitive rejection. Diagnostic and maintenance IDs may overlap.
  An unrelated terminal action or a matching in-progress action cannot
  clear the entry.
- An omitted operation, different attempt, different generation or missing
  or mismatched known run ID cannot settle an unresolved diagnostic. A
  matching receipt still permits normal shutdown. The existing older report
  test covers the already settled case.

The stricter receipt check exposed a test-only admission Worker that omitted
the diagnostic from its shutdown reply. Its teardown timed out. The fixture
now identifies the observed attempt when confirming nonacquisition. The
production guard and test deadlines were retained.

The 16-file Flutter regression run passed 236 cases and failed only the four
teardowns using that admission fixture. After correcting the fixture, all
25 cases in `diagnostic_worker_test.dart` and `runtime_shutdown_test.dart`
passed together, including all four previous failures. No production code
changed between those runs. Flutter analysis with fatal infos, format checks
on the four affected Dart files and Git whitespace checks passed. The full
suite and native Release checks above predate these review fixes.

### Late cleanup follow-up

Three shutdown assertions reproduced two further issues. The fault projection
retained a busy Check hold and a quarantined diagnostic hold after matching
cleanup cleared them. A diagnostic with all saves acknowledged also stopped
receiving observer and gate settlement. The recording adapter can publish
the final cleanup save before canceling observers and report observer
completion before the Worker frees the device gate.

The controller now copies the cleanup hold only for the matching attempt,
including a cleared hold. A dispatched write still identifies a first late
diagnostic observation when the controller has no prior operation. For a
known diagnostic, matching attempt, generation and known run ID govern
settlement independently of the write list. The controlled Worker test
rejects a different run, observes observer completion with the gate still
occupied, then observes the free gate. The original observation time and
fault survive, and local replacement still requires the shutdown evidence
and Worker exit.

The shutdown, Worker, Quit and BLE suites passed 116 tests. The Diagnostics,
Device widget, manual recovery, admission, runtime and timeout suites passed
128 more. Flutter analysis with fatal infos, format checks on both affected
Dart files and Git whitespace checks passed. These checks cover the review
fixes independently of the earlier native Release run.

### Cancellation during resolution and subsequent diagnostics

Two controlled [shutdown cases](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
failed before this correction. A host fault during parameter resolution
left the merged operation without the Worker's terminal nonacquisition
fact. In the second case, the last completed diagnostic masked the first
late observation of the next dispatched diagnostic.

A matching terminal observation can now confirm cancellation before
registration when neither snapshot has a run ID. The controller accepts a
new diagnostic over a settled predecessor only with a pending recording
write, a higher attempt ID and a newer device lease. The test injects an
undispatched attempt and a reused lease before the matching observation.
It verifies the occupied gate during resolution and the free gate after
cancellation. Both cases retain the original fault and block replacement
until the separate shutdown and exit observations. These event sequences
use a real isolate with synthetic diagnostic facts and no physical device.

All 284 tests across 15 files passed, including runtime shutdown, diagnostic
admission and recording, Quit, device admission, manual recovery, loopback
and BLE coverage. Flutter analysis with fatal infos, format checks on three
Dart files and Git whitespace checks passed. The earlier native Release
run predates these fixes.

### Local cleanup holds and uncertain mutation replies

Before the fix, two controlled shutdown cases accepted a positive receipt
with a free gate and a settled operation despite a local cleanup hold.
A third case lost the identity of a committed draft after an observation
failure. The following checks now cover both sides of the handoff.

- The [dispatcher test](../../apps/meshchan_app/test/device_dispatcher_test.dart)
  models a held reader through the resource ledger after a Check frees its
  lease. The Worker withholds a positive release report. The controller
  independently rejects busy and quarantined holds for both Check and
  diagnostic receipts. An otherwise matching clear receipt receives one
  acknowledgment and retirement still waits for exit.
- The [draft test](../../apps/meshchan_app/test/draft_worker_test.dart)
  commits an update through the production dispatcher in a fresh SQLite
  directory. The test substitutes an observation failure for the successful
  reply. The handoff retains the draft ID and original revision. After
  shutdown, an independent reader confirms the new revision and content.
- A controlled maintenance observation with the same failure also retains
  its action ID. A separate completed action with a confirmed result clears
  normally. Neither case retries a mutation.

All 404 tests across 21 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on six Dart files and Git whitespace checks
passed. The earlier full suite and native Release checks predate these fixes.

### Exit after an earlier fault

Two [shutdown regressions](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
reproduced stale ownership after a host observation failure. A later closing
snapshot or failed shutdown report confirmed that the live Worker held the
directory. After the isolate exited without a positive receipt, the previous
implementation still reported a held owner. The exit listener now invalidates
the live owner independently of first-fault handling. Both the retirement
view and public snapshot report unknown ownership and replacement stays
blocked. Prior acquisition still rules out a late nonacquisition claim.
A matching closed receipt settles the owner without changing either the
first fault or the earlier unsuccessful Quit result. The isolate exit is
real and the ownership observations are controlled test messages.

All 199 tests across 12 affected Flutter test files passed. Flutter analysis
with fatal infos, formatting of both changed Dart files and Git whitespace
checks passed. The native Release run predates this follow-up.

### First late TCP Check during retirement

A [controlled shutdown test](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
withheld the first retry-enabled Check snapshot and admission reply until a
host fault. Before the fix the accepted Check had no retry child in the
controller snapshot. The next cleanup observation identified child 1 and
could not match. The first late Check now carries its own retry identity and
occupied gate into the fault view. The controller checks the parent and child
alongside the destination and lease for later settlement and for a release
receipt covering an unresolved Check.

The test rejected a different child's shutdown receipt and ignored cleanup
from another child or lease. Matching evidence cleared the hold and freed
the gate. The original host fault remained visible, a new retry was denied,
and a matching release and isolate exit completed shutdown. Check and DNS
observations were synthetic. The isolate exit was real.

All 256 tests across 12 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The previous native Release run predates this fix.

### Previously observed cleanup holds with a free gate

Two controlled [shutdown cases](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
reproduced premature release of the directory owner. The controller had
already observed a free gate and a settled Check or diagnostic, but the
corresponding local cleanup hold was still busy. It accepted a closed
receipt omitting that attempt before the fix.

The controller now requires the same identity checks while an independent
hold remains. Each case sends an omitted attempt, then a different Check
lease or diagnostic attempt, followed by a matching quarantine observation
on the same event port. Neither invalid receipt settles ownership. A
matching clear receipt removes the hold from the public snapshot and earns
one acknowledgment. Replacement remains blocked until actual isolate exit
and the original host fault survives. The cleanup and owner observations
are synthetic. No hardware was involved.

All 360 tests across 18 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The previous native Release run predates this fix.

### Late diagnostic identity and final release evidence

Before the fix, a diagnostic snapshot that reused the previous lease assigned
its run ID to all three pending writes. In two other cases the controller
allowed replacement after a matching release report but the Check gate or
diagnostic resources still appeared unreleased.

The controlled isolate tests send a stale run ID before a valid observation.
The pending writes remain unidentified when resolution ends before
registration and carry only the current run ID when registration occurs.
For both Check and diagnostic cleanup, the tests deliver the only final
cleanup evidence in a release report after isolate exit. They verify the
public cleanup state, replacement eligibility and preservation of the
original result, observation time and host fault.

All 399 tests across 19 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and native Release validation predate these fixes.

### BLE Commit before the first operation snapshot

A controlled isolate completed BLE preparation and accepted Commit, then
the host faulted before observing the first Check or diagnostic snapshot.
Before the fix, a release with a different Check lease or target consumed
the acknowledgment and prevented the matching report from updating the
Check. A wrong diagnostic lease in a release bound all three pending writes
to the stale run. The same mismatch in a closing snapshot blocked the
subsequent correct release.

The four regression cases send the conflicting observation first and then
the matching report on the same event port. They verify the committed Check
target and lease or the diagnostic lease and all three write identities,
followed by replacement eligibility after isolate exit. These tests use a
fake BLE backend and synthetic Worker evidence.

All 403 tests across 19 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Reused Check IDs during shutdown

Two regression cases use the Worker dispatcher in an isolate with a scripted
TCP transport. After the first Check settled, a second request reused its ID
for a different target through either the direct request API or the Check
handle API. Before the fix, both requests returned invalidState as expected,
but shutdown timed out because the controller discarded the release report
for the original target.

The controller now rejects IDs at or below the last observed Check ID before
dispatch. Both cases verify the rejection, the original target, successful
shutdown and replacement eligibility. No physical device was involved.

All 405 tests across 19 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Fault before the non-BLE Worker handshake

Two controlled isolate tests delayed creation until after a startup timeout
or a reported host failure. Before the fix, neither Worker received Stop
when the handshake arrived without a prior Quit request.

Both tests now observe exactly one Stop before requesting shutdown. They
verify that replacement remains blocked until release and exit, then check
successful shutdown and preservation of the first fault. The existing
delayed creation cases also check that an already pending shutdown sends
no extra Stop. The tests observe protocol messages with a controlled Worker
and do not open storage or use hardware.

All 407 tests across 19 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Bluetooth observer cancellation after Worker exit

A controlled Worker released ownership and exited before the passive
Bluetooth observer finished cancelling. With a synthetic cancellation
failure, shutdown correctly blocked Quit but the last snapshot still
reported closed before the fix.

The controller test now checks the last notification before stream closure.
A failed observer reports releaseUnconfirmed while the native resources and
directory owner remain released. Quit stays blocked on a second request and
Worker replacement remains unavailable. Successful cancellation still
allows Quit and replacement. The backend received no native calls.

All 544 tests across 20 affected Flutter test files passed, including the
BLE GATT broker tests. Flutter analysis with fatal infos, format checks on
both changed Dart files and Git whitespace checks passed. The full suite
and macOS Release run predate this change.

### First directory ownership evidence after Worker exit

A controlled isolate sent its handshake and withheld the first readiness
snapshot until startup timed out. After shutdown was requested and exit was
observed, the test injected a failed shutdown report with a held owner,
open store and quarantined gate. This simulates conflicting late reports.
The production Worker normally stays alive in quarantine.

Before the fix, the controller accepted a subsequent claim that the Worker
had never acquired ownership. The matching failure report now rules out
that claim without restoring a live owner after exit. The controller accepts
the explicit release that follows and preserves the original timeout fault.
A control case verifies that a failure report for an unrelated request does
not change ownership history.

All 546 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Late storage snapshots and acknowledged device starts

Five cases failed before the fix. A held-owner snapshot delivered after
exit did not prevent a later claim of nonacquisition. For both Check and
diagnostic BLE starts, the controller accepted release reports with an
omitted or different operation ID after Commit was acknowledged but before
the first operation snapshot.

The controlled isolate tests verify that late storage evidence cannot
restore live ownership. A late close failure blocks replacement and the
controller retires its event ports. For acknowledged starts, each invalid
report is followed by a matching receipt. The final Check lease or diagnostic
write identities confirm which receipt was accepted. A rejected wired
Check can still shut down without a corresponding operation in the report.
The diagnostic and BLE admission fixtures now report cleanup for accepted
starts that acquired no transport. No physical hardware was involved.

All 553 tests across 20 affected Flutter test files passed. The two fixture
files changed during the run, so all 55 tests in those files were rerun
and passed. Flutter analysis with fatal infos, format checks on all four
changed Dart files and Git whitespace checks passed. The full suite and
macOS Release run predate these changes.

### First wired device snapshot after Worker exit

Three controlled isolate cases acknowledged a wired start, reported a host
fault and delivered Worker exit before the first device snapshot. The test
then sent the occupied snapshot, a conflicting release report and a matching
release report in order on the same event port. Before the fix, the controller
accepted the wrong Check lease, diagnostic generation or diagnostic run ID.

The controller now processes matching cleanup evidence after exit. All three
cases verify that the cleanup hold is visible with unknown current ownership,
the original host fault survives, and the final identity matches the first
snapshot. The diagnostic cases also check the run ID on all pending writes.
The tests use synthetic protocol messages without hardware.

All 556 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Diagnostic lease progression in release reports

A controlled Worker acknowledged a second wired diagnostic after the first
settled on lease 3. The host faulted before observing the second diagnostic.
Two cases supplied a release report for the new attempt on lease 3 or 2,
followed by a matching report on lease 4. Before the fix, the controller
acknowledged the stale report and still displayed the first attempt.

The shared lease check now rejects both stale reports before acknowledgment.
The tests verify that the controller records the second attempt on lease 4,
sends one acknowledgment, preserves the host fault and waits for Worker exit
before allowing replacement. The tests use synthetic messages without hardware.

All 558 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Failed storage close report after Worker exit

A controlled isolate exited before the controller received a matching
negative release report with closeUnconfirmed. No storage failure snapshot
preceded the report. Before the fix, the test timed out waiting for the
status stream to close without another shutdown request.

The report handler now reconciles shutdown even when exit has already
recorded the first fault. Both the snapshot and report paths close the
stream and retire all ports before the next Quit attempt. The tests verify
that the exit fault is preserved, directory cleanup remains failed, ownership
remains unknown, and Quit and replacement stay blocked. These cases use
synthetic messages without opening storage or accessing hardware.

All 559 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Shared lease progression across Checks and diagnostics

The Worker uses a single device gate for both kinds of start. The controlled
isolate tests now exercise all four combinations of successive wired Checks
and diagnostics. The first operation settled on lease 3. After the second
start was accepted, the host faulted before its first snapshot. Each case
sent older and reused leases through either snapshots or release reports,
then delivered a matching report on lease 4.

Before the fix, six cases failed. Only successive diagnostics rejected stale
leases on both paths. The shared validation now compares a new lease against
both retained device observations. All eight cases verify the final identity,
one acknowledgment, the first host fault and replacement only after exit.
The tests use synthetic messages without hardware.

All 565 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Confirmed DNS retry first observed after a fault

A controlled isolate received confirmation for child 2 of a TCP Check.
The host faulted before observing the new child. With Worker exit delivered
either before or after the delayed snapshot, the controller formerly accepted
the report for child 1 on lease 3 and missed child 2 on lease 4.

The regression cases reject an unconfirmed third child and a reused lease,
then observe the occupied gate and cleanup hold for child 2. Reports naming
the previous child, a mismatched child or lease, or no Check cannot settle
that hold. The matching report clears it without changing the displayed
retry result, the original observation time or the host fault. Admission
stays closed. Both cases use synthetic messages without network or hardware.

All 567 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### First late observation of a retry-enabled Check

Two controlled isolate cases faulted the host after dispatch and before
the first Check observation. The Worker had no confirmation for child 2.
Before the fix, the controller accepted child 2 on lease 5 as the first
observation through either a snapshot or a release report.

Both cases now retain child 1 on lease 4, reject mismatched cleanup evidence
and complete shutdown on the matching receipt. The existing confirmed-retry
cases still admit the authorized next child on a newer lease. The tests
use synthetic messages without DNS requests or physical hardware.

All 568 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Release while DNS retry confirmation is unresolved

After the controller confirmed a retry but before it observed child 2, an
empty release report settled shutdown on child 1's lease 3. Controlled
isolate tests reproduced this both before and after the Worker exited.

The controller now requires a matching final Check report during this
interval. The report can identify child 1 if the Worker stopped during
backoff or child 2 on a fresh lease if the retry started. Both cases passed
without an intervening snapshot. These tests used synthetic messages and
required no DNS requests or physical hardware.

All 569 tests across 20 affected Flutter test files passed. Flutter analysis
with fatal infos, format checks on both changed Dart files and Git whitespace
checks passed. The full suite and macOS Release run predate this change.

### Release before device start acceptance

Four controlled isolate tests withheld the acceptance reply and first
snapshot for Check and recorded diagnostic starts over TCP and BLE. After
a host fault, the Worker reported start 3 before the dispatched start 2.
Before the fix, all four cases acknowledged the unrelated report and lost
the matching result.

The controller now checks new identities against the dispatched Check,
wired diagnostic or BLE commit. A rejected request can still leave the
previous settled result or no operation. The cleanup hold tests now
dispatch a start before reporting its cleanup, so outstanding cleanup
remains the reason to withhold acknowledgement.

All 65 shutdown tests passed. The new cases used a controlled Worker and
a fake BLE backend without physical hardware or network connections.

The broader run passed all 573 tests across 20 affected Flutter test
files. Flutter analysis with fatal infos, format checks on both changed
Dart files and Git whitespace checks passed. The full suite and macOS
Release run predate this change.

### Contradictory BLE Check release reports

Two controlled Worker cases sent a matching, settled Check with a free
gate and no cleanup hold. Only the BLE bridge release fact differed from
the corrected report. Before the fix, the controller acknowledged both
failed and unknown bridge releases and ignored the correction.

The controller now rejects both contradictory reports. The tests verify
that the matching released fact reaches the final snapshot and replacement
is permitted after Worker exit. They use a fake BLE backend.

All 352 tests across 10 runtime, Quit and BLE test files passed, including
the two new cases. Flutter analysis with fatal infos, format checks on
both changed Dart files and Git whitespace checks passed. The full suite
and macOS Release run predate this change.

## Pre-PR verification after the release receipt fixes

The final source passed offline resolution with the lockfile enforced,
both analyzers with fatal infos, format checks on 38 Dart files and local
link and anchor checks in both affected Markdown files.

| Suite | Result |
| --- | --- |
| Flutter App, sequential | 1,149 passed. The external interop rendering fixture was unavailable and one test skipped. |
| Link and Core | 423 and 426 passed respectively. |
| CLI | The default run passed 338 tests and failed two. The competing directory test exceeded 30 seconds and the following native close assertion failed. The unchanged full suite passed all 340 with `dart test --concurrency=1 -r expanded` and the original timeout. The cause of the timing difference remains unconfirmed. |
| Process checks | Four TCP checker unit tests and all five runtime, device, TCP, diagnostic and BLE bridge process checks passed with isolated fixtures and `/opt/homebrew/bin/python3` 3.15.3. |
| macOS Release | Clean universal x86_64 and arm64 build, ad hoc signed. Deep strict verification of both architectures passed. |

The requested alternate VM was stopped at preflight. After startup, SSH
authentication failed both before and after the build. The prior guest
results apply only to the earlier build. No host GUI fallback, physical
hardware or radio tests were used.

| Final Release file | SHA-256 |
| --- | --- |
| Meshchan | `02fde5860633fdd931498e37db268b1d485f9bf6a16baa043b185b0c3cc0454b` |
| App.framework/Versions/A/App | `c08481a132120fed26a79eb781f35b761f9d9c5a0fb6588de2c033dee77f8663` |
