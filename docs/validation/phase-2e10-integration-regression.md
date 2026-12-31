# Phase 2E.10 integration regression

## Decision

**PASS within the defined 2E software and ordinary App scope.** No open
2E product failure or missing required gate remains after the reruns.
A PASS for refusal requires no downstream work. It does not certify
physical release outside the measured owner or prove remote disposition.

| Layer | Result | Current evidence |
| --- | --- | --- |
| App, Link, Core and CLI | PASS | R01–R08, E01–E07 and Quit. Flutter 733 focused and 1,262 full with one external skip. Link 423, Core 433 and CLI 340 on rerun. |
| Processes and closed copies | PASS | Ten drivers, two additional BLE sequences and two dedicated interoperability tests. |
| Developer checks and native tests | PASS | Python 912, Darwin BLE 19 groups, isolated RunnerTests 22. |
| Ordinary local Release | PASS | Ten policy-signed guest launches. Real composition, loopback and export. Exact timing barriers remain controlled tests. |
| Physical USB and BLE | NOT_RUN | No authorized device and serial path. No hardware or RF action. Ordinary positive BLE hardware acceptance remains in 2F. |
| External deployment and release | NOT_RUN | No openHop deployment, Finder LAN attribution, installation qualification or publication. |

See the [source handoff](../releases/phase-2e-delivery.md) and
[ordinary guest record](phase-2e10-guest.md). The scope follows the
[admission contract](../releases/phase-2e-plan.md#admission-contract-for-a-and-b),
[counting rules](../releases/phase-2e-plan.md#counting-contract) and
[acceptance matrix](../releases/phase-2e-plan.md#acceptance-matrix).

**Recovery succeeds when the prerequisites are met.** A temporary lookup
failure with no possible submission permits a second Check child under
one still-valid opt-in. The ordinary guest also completed a new manual
Check after an opening timeout and release. A separate path stays blocked
even after successful local cleanup. One recorded Ping reached the loopback server
without a timely acknowledgment. Its ID, original failure and observation
time survived. Neither switching interfaces nor replacing a Worker
establishes that a new command can own the next reply.

The historical baselines are [attempts](phase-2e2-attempts.md),
[admission](phase-2e3-admission.md), [manual recovery](phase-2e4-manual-recovery.md),
[retry](phase-2e5-tcp-retry.md), [switching](phase-2e6-target-switch.md),
[retirement](phase-2e7-worker-retirement.md),
[replacement](phase-2e8-runtime-recovery.md) and
[Quit](phase-2e9-status-cancel-quit-history.md#remaining-integration-work).
Only current runs supply the observations below.

## Provenance

The Dart test snapshot is `0de7776a08a8030f0be308b828dde86c68305769`,
tree `b1f44c69288b34a2d09f6f98316ff75c11149d70`. The tests ran from the
working tree, including the focused run started just before that commit.
`e3361116f347ce3000a2bee74c904a028a0409db`, tree
`b580b2d9bfc6106c8b5802ebe8025272f5bc6707`, adds only the Python
log checker and its tests. The delivery commit adds documentation and
redacted results. No later commit is claimed as a tested binary input.

December 30, 2026 UTC. A clean fetch of origin/master matched the local
merge `2cface509b9afe8eadaa418a3738fd00909b7051`, tree
`991df23abb50ab438017863f1695cefc568c7b90`, including PR #97 head
`a66f1a93ed7386b8c41ee165a01ae78a635bc919`. This is the product source
for all layers. Only regression tests, guidance and evidence changed here.
No product inputs changed during validation. No tag or published artifact.

Host macOS 27.3.1 (26C91), arm64, Xcode 27.3 (27C47), Apple Clang 21.0.0
selected by xcrun, Flutter stable 3.50.0 (ab2912035e), Dart 3.14.0,
`/opt/homebrew/bin/python3` 3.15.3 (latest installed stable).
Offline locked resolution preserved pubspec.lock SHA-256
`95be15849240b38cd2ebcd7611e432e8ba8c3c8d5a92968b3532848439d2b286`.
Product check passed for 0.1.0-rc.1 build 10, schema 2.

## Corrections and regression results

The focused App run passed 733 tests. The full run passed 1,262 and
skipped one, “Closed interop stores render saved choices and attributed
History.” The dedicated matrix passed both tests with real closed stores.
Root and Flutter fatal-info analysis, Core schema generation checks and
format verification of all eight changed Dart files passed. The two
Flutter logs agree on every [socket and save count](phase-2e10-counts.json).
The original checker verified TCP cases by name, timing and B kind,
including 14 recorded trials. It counted each of the 20 Quit titles
once per run. The table below was also checked against the generated JSON.

Review reproduced a false pass when a skipped Quit case still printed
its title. The [updated checker](../../tool/check_phase2e_counts.py)
requires one completion marker per hold and Continue choice after the
SQLite check and both Core reads. Use fresh logs for the reproduction
commands below. The original logs predate these markers.

The review rerun used the same expanded reporter and count flag with
quit_matrix_test.dart and attempt_loopback_test.dart (57 passed), then
added interop_test.dart (58 passed, one expected external skip). Both
logs contained all 20 completions and reproduced the published count
file byte for byte. Removing one marker while retaining its title and
the successful summary caused rejection. All four checker tests passed
with `/opt/homebrew/bin/python3` 3.15.3.

The first filter combined multiple --plain-name values conjunctively
and selected no tests (exit 79). A single regular expression exposed
a test compilation error and four rejected assertions. The reverse BLE
fixture needed its callback at construction. The TCP assertion had
equated knowledge of the private peer with Link's exclusive proof.
DeviceAttempt grants Link exclusivity only with a bridge grant. A wired
Session can report local acceptance while retaining an unresolved path.
Count actual peer replies, match observed responses and successful commands,
and assert that the wired ledger still grants no future ownership.
The corrected E04 and socket group passed 26 tests. The focused Link
session rerun passed 15. No production restriction was weakened. The
ordinary Release signing correction is recorded below.

The first CLI suite passed 338 tests and failed two in
[business_process_test.dart](../../apps/meshctl/test/business_process_test.dart).
The invalid arguments and competing owner tests each hit the unchanged
30-second test timeout at elapsed 00:31 and 01:01. At 01:24 the second
test also reported exit 0 where 69 was expected. This late result matters.
The fixture deletes its directory at teardown and the timed-out body can
continue awaiting a subprocess. The initial log does not establish that
the original directory still existed at that point. The host had high
load and memory pressure. Neither a particular scheduling cause nor loss
of a live lock can be established from that run.

The independent contender control used a new owned directory. Run
`dart run test/support/business_process.dart owner DIR` from apps/meshctl
with an open stdin pipe. Wait for ready, record the directory and SQLite
device and inode numbers and require the owner to remain live. Invoke
`dart run bin/meshctl.dart --data-dir DIR draft list --json`.
Observed ready at 6.020 s, busy exit 69 and data_directory_busy at
8.064 s, independent draft creation exit 0 at 10.312 s. Send close,
observe closed at 10.317 s and owner exit 0. Create and reread in the
original directory, both exit 0 with identical text by 14.775 s. The
original device and inode pairs matched throughout. See contender.log.
The unchanged file then passed all six tests with the original deadlines.
The complete CLI rerun used the original sequential command, including
saved_target_interop and tcp_cli_loopback.

### Private log index

Each name maps to a .log file in the private run directory. The status
ledger records UTC finish, exit and elapsed seconds for each invocation.
Durations below follow the name order and have one-second resolution.
All exits were zero except new (79), targeted (1) and meshctl (1), explained
above. The VM action log uses a separate guest clock.

| Log stems | Elapsed seconds | Last listed finish UTC |
| --- | --- | --- |
| tools, pub, lock, version | 4, 2, 0, 0 | 07:31:04 |
| config, release, strict, sign, appversion | 12, 68, 0, 0, 0 | 07:32:24 |
| duplicate, policycheck, finalstrict, finalsign, finalappversion | 1, 2, 0, 0, 0 | 07:33:07 |
| debugconfig, settings, buildtest, host, inspect, runner | 9, 2, 33, 2, 0, 7 | 07:33:52 |
| format, new | 0, 9 | 07:34:01 |
| runtime, draft, profile, history, device, tcp | 20, 13, 15, 21, 16, 11 | 07:35:37 |
| diagnostic, ble_scan, ble_bridge, recorded | 23, 4, 22, 39 | 07:37:05 |
| first-start, saved-first-start | 17, 17 | 07:37:39 |
| format2, targeted | 0, 36 | 07:38:15 |
| generate, verify, copy, earlyseeds, compat, schema2 | 37, 27, 0, 0, 13, 47 | 07:40:19 |
| matrix, reverify, seeds | 90, 24, 0 | 07:42:13 |
| changesformat, initialanalyze, format3, retest | 1, 5, 0, 30 | 07:42:47 |
| vmread, ownership, partial | 34, 4, 1 | 07:43:30 |
| analyze, schema, appanalyze | 5, 9, 5 | 07:43:49 |
| focused, flutter | 148, 394 | 07:52:51 |
| meshcore_link, meshchan_core, meshctl | 15, 510, 379 | 08:07:55 |
| parser, python, ble_native, diff | 0, 179, 16, 0 | 08:11:10 |
| contender, process-retry, cli-retry | 15, 33, 106 | 08:13:47 |
| format-final, lock-final, hash-final, signature-final | 0, 0, 5, 1 | 07:53:36 |

## Measurements

Independent cases use fresh owned fixtures. Normal TCP starts with empty
History. Keep the Worker, directory, ledger and peer through all A and B
checkpoints. Run IDs link transactions only. The socket matrix checks runtime
7, parent 4, child 1, envelope 91, original gate lease and increasing command
ordinals. Runtime generation identifies the controller. Operation generation
identifies the lease. Include kind and BLE grant scope when matching a
callback. Compare intent, Worker attempts and Link evidence against resolver,
adapter, peer and storage observations. A directly submitted Worker request
has no UI intent counter (N/A). Uninstrumented effects are unknown. All RF
counts and actual deployed command outcomes are unknown.

### TCP and recording

See [attempt_loopback_test.dart](../../apps/meshchan_app/test/attempt_loopback_test.dart),
the Worker correlates cases. Read each line as a separate experiment per B
and timing. A normal connection has one child, factory, DNS lookup, open,
dial, delivery, accept, physical close request, completion, EOF and lease
release. Lookup failure stops before dial. Compare ordered peer opcodes
against dispatched commands, and total returned bytes against independently
decoded payload lengths plus three bytes per frame. A short write may
increase call count. Datagrams are included in submissions. The four-byte
test payload accounts for one more byte than the three-byte guest Ping.

For a blocked successor baseline, snapshot children, factories, resolver
calls, peer accepts, registrations, parameter resolutions, commands and
datagrams. Expect the same tuple after each rejection and compare final
counts and reopened IDs. B means a separate Check or recorded Start unless
specified. A refused intent can still increment request counters. A new
action requires fresh admission. The tests never infer permission from EOF.

The table reports the required and observed values per trial. Calls and
bytes reflect this run and can vary with scheduling. The two timeout successors and four
send timings expand ten rows to 20 trials. Each recording had one
registration call, one committed run, one logical commit, **two intermediate
cleanup commits and one final cleanup commit**, one new ID. Unrecorded
operations had zero registrations and new IDs, with other saves N/A.

| Case and trial | B variants | Calls / bytes | Commands / datagrams | Queue reads | Send OK / ERR | Matching PONG | New IDs |
| --- | --- | --- | --- | --- | --- | --- | --- |
| R01 check | idle | 2 / 24 | 2 / 0 | 0 | N/A | N/A | 0 |
| R02 lookup | idle | 0 / 0 | 0 / 0 | 0 | N/A | N/A | 0 |
| R05a query | both | 1 / 5 | 1 / 0 | 0 | N/A | N/A | 0 |
| R05a start | both | 2 / 24 | 2 / 0 | 0 | N/A | N/A | 0 |
| R05b read | both | 5 / 78 | 5 / 1 | 2 | 1 / 0 | 0 | 1 |
| R05c send | both × queued or late × OK or ERR | 4 / 74 | 4 / 1 | 1 | 0 / 0 | 0 | 1 |
| Rejected send | none | 4 / 74 | 4 / 1 | 1 | 0 / 1 | 0 | 1 |
| R06 accepted | idle | 4 / 74 | 4 / 1 | 1 | 1 / 0 | 0 | 1 |
| Quiet Responder | idle | 3 / 28 | 3 / 0 | 1 | 0 / 0 | N/A | 1 |
| Two distinct requests | idle | 6 / 116 | 6 / 2 | 2 | 2 / 0 | N/A | 1 |

**PASS R01, R02, R05a–c, R06 and both Responder controls.** R01
returned information before actual close and observer retirement. R02 threw
TemporaryLookupFailure inside open. Default and opt-in idle controls
advanced the clock without unsolicited access. R05a stopped at DEVICE_QUERY
or APP_START. R05b observed acceptance, a waiting notification and then a
second unresolved read. R05c preserved possible submission and unknown
acceptance. R06 completed all reads without a matching PONG. No read or
datagram was replayed. Each withheld command remained unresolved and
locally written. For each B, access, writes and registration stayed at +0.
For Responder, decode the two returned PONGs and check distinct request
numbers before replying. An empty initial read alone elicited no PONG.

### Additional barriers

Paths below refer to [App tests](../../apps/meshchan_app/test/).
The results apply to the specified fixtures. TCP figures above are not
imputed to synthetic transports.

| Case | Trigger and observation point | Required and observed effect | Evidence and result |
| --- | --- | --- | --- |
| R03a | Cancel after one child, DNS and open, before resolver return | Check and Start both busy, no second child, factory, registration or dispatch. Lookup failure gives zero transfers. Separate delayed transfer has one connector cancel and one late socket closed once. | attempt_loopback, Worker holds the lease through resolver and transfer, PASS |
| R03b | Initialize the real Check and withhold native close | One pair, one close requested and zero completed. Both B kinds refused. First result and time retained, final physical close 1/1. | attempt_loopback, Check waits for both and close and observer, PASS |
| R03c | Allow EOF and hold Check observer cancellation | Socket 1/1, observer 1/0, lease busy. Both B kinds still refused. Observer 1/1 permits release with zero deferred access. | same two barriers, PASS |
| R04 | Inject unknown settlement after two initialization commands, then wrong lease, then matching late release | Both B kinds denied at each checkpoint. Quarantine clears only on match. Expired evidence remains, unchanged result time, +0 factories and registrations. Real DNS and accepts N/A. | device_admission, R04 matching release, PASS |
| R07a | Invalidate saved selection or revision before Start, including edit and restore of same values | Stale authority cannot reach a child, factory or registration. An admitted task retains frozen input after edits or deletion. | connection_session, connection_actions, diagnostic_admission, PASS |
| R07b | Finish discovery and select with no path evidence | Check and Start refused at Prepare. Zero Commit, connection, commands, registrations and new IDs. | E06 below, PASS |
| R07c | Stop and switch after durable Ping registration before factory | One request, child and run, zero factories, opens and submissions. Canceled, logical save, one intermediate and one final cleanup, one original ID. | diagnostic_admission, R07c, PASS |
| R07d | Stop irreversibly before Start, then send Resume | Both kinds refused, zero children, registration and opening. Already committed work is covered separately by R07c and Quit at registration. | device_admission, R07d, PASS |
| R08 | Exit while editing offline without a matching shutdown receipt | One lost Worker, no device work or second owner, text preserved, History delta unknown. | runtime_shutdown, R08, PASS |

**Discovery controls.** In USB-07 of usb_selection, hold one Refresh,
reopen the same row, release success or failure, then try Check and Start.
Old rows lose eligibility. A second explicit refresh and click permit one
confirmation. Replaying the first envelope leaves two enumerations total,
zero opens, registrations and runs. In ble_scan_runtime, hold the stop
receipt after one scan, replace the destination and free the gate only
after native release. The old row cannot mint a token. The scan process
also holds observer settlement through Quit. No discovery connection,
protocol command or recording. Late callbacks and stale Stop are tested
against the next generation.

### End-to-end controls

**E01–E03 · PASS.** In [tcp_retry_test.dart](../../apps/meshchan_app/test/tcp_retry_test.dart),
use the real controller, isolate, storage, controlled clock and resolver
with an owned loopback peer.

- E01 passive manual and saved cases check zero intents, requests, children,
  factories, resolver calls, dials, links, timers, accepts, registrations and
  durable rows after checkbox, Diagnostics, History, Device and one minute.
  Save and Open leave the pointer null. Confirm sets it. Restore keeps it
  while clearing source and target until fresh confirmation. The saved TCP
  process separately verifies cold restore.
- E02 manual and saved each allow the second child after the first clean
  failure and one second. One intent, two child keys and leases, two
  factories, lookups and opens, one dial, delivery, accept, initialization
  pair, close and EOF, zero datagrams and rows. Exhaustion stops after
  three children with waits of one and two seconds. Early wake, insufficient
  time, DNS expiry, late cleanup, edits, deletion and switching do not extend
  the monotonic budget. Disabled retry needs **Check again** for child 1 of
  a new intent. Generic connector failure has one attempt and no classified
  temporary DNS failure.
- E03 cancels during backoff. After advancing past the budget and replaying
  the old wake, counts stay at one child, lookup and open, zero dials,
  accepts, submissions, registrations, active or newly scheduled timers.
  Repeat during the second wait and confirmation. Quit and Continue revoke
  the retry. Retry authority never covers USB, BLE, Ping, Responder or CLI.

**E04 · PASS.** The eight real send-timeout cases each retain one Worker and one
run. The fixture queues before EOF or generates after B's refusal. The old
reply routed toward B is discarded. Related TCP and USB B each add zero
access and registration. The synthetic **remote** handler and its queue
are controlled even in this real socket test. On a separate independent
socket, hold B at its query while A's OK is discarded. B remains pending
until its own information arrives. Fresh proof is scoped to the source,
target, runtime, lease and validity window. Wrong source, stale lease,
expired proof and compacted unresolved reads remain covered by
device_admission.

[Retained reply tests](../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart)
use a real Worker isolate and controlled adapters. Four TCP Ping trials
queue or delay OK or ERR. Each A reaches one registration, factory, open,
four writes, one close and one row. After local release request Check and
Start for shared USB, unknown USB and a selected, previously proven BLE
path. Repeat after staging the reply and after an independently proven USB
Check and a minute of clock advance. All 18 refused intents add zero
children, commits, factories, connections, writes or rows. The private
Check adds one child, one factory, open and close and two synthetic writes.
Both old mirrors remain queued. Reopen confirms A's ID, reason and time.
The synthetic USB link omits native compatibility probes. The production
wrapper counts its extra queries separately in Link tests.

Two reverse trials withhold a BLE Ping acknowledgment. Each has one Commit,
registration, connection and close, four writes and one row. Request both
kinds on TCP and USB before and after staging a late mirrored OK or ERR
and advancing time. Eight refusals leave one child and the same original
result. Reverse previously queued initialization mirrors have separate Check tests.
The mirrored reply remains in the controlled queue because B cannot open.
Delivery to an active successor is outside this refusal test. In Link
tcp_session, stop after zero or two bytes of a dispatched send. A later
writable event and OK leave it unresolved and its queued successor
unsubmitted. Three submissions including initialization, one datagram,
one close and one cancellation.

**E05 · PASS.** Run the seven saved Check switch cases in attempt_loopback.
Dismissal leaves A active. Stop once, hold real close, change B to C and
wait for observer cancellation after EOF. Undo drops the destination only.
B never opens. C stays pending on release. The blocked control cannot
use a new address as proof. Independent C requires reconfirmation and a
separate click. Invoke A's saved button callback and old cancellation
while C is active. C completes on its own replies and closes normally. The activity test
“Both pages follow the admitted kind” checks both pages at 800 × 600 and
1100 × 850 through pending Ping and cleanup, including same-number
operations. Prior Check labels and retry feedback remain scoped to Check.
See the guest record for the independently observed timing.

**E06 · PASS in software.** The production-model scan, ble_start_admission, ble_recording_order,
ble_gatt_transport and ble_worker_proxy cover Prepare withdrawal, grant
expiry, post-Commit selection changes, delayed native callbacks, mapping
retention and actual cancellation. The two fresh three-process sequences
below separate default refusal from injected proof. Each successful Check
connects once, submits two initialization commands, sends zero
datagrams and creates zero rows. The independent first Ping connects once,
registers before transport creation, sends once, matches one PONG and
leaves one row. No ordinary hardware success is inferred.

### Recovery, Quit and persistence

- **E07 · PASS.** E07 and R08 use [shutdown](../../apps/meshchan_app/test/runtime_shutdown_test.dart)
  and [recovery](../../apps/meshchan_app/test/runtime_recovery_test.dart).
  Require a matching Shutdown request, runtime and released resources, actual
  Worker exit and retired ports in either event order. Unexpected exit before
  Shutdown leaves the owner unknown even at zero ports. Preserve the draft
  and pending writes, refuse recovery and leave the History delta unknown.
  No lock removal, trial acquisition or substitute database.
- In `exclusive retries preserve the owner barrier and sticky command risk`,
  the first explicit replacement reads the saved target as pending with no
  peer. Only confirmation and a new Check yield a peer and EOF. Hold a
  competitor, reject spawn, move the original file aside and fail the read
  after opening in separate attempts. Each failed generation must retire.
  Two further successes retain the wired restriction and prior maintenance
  warning. The final owner can save offline. One peer total, empty History,
  three live controller ports while ready, zero after shutdown and one exit
  report across repeated Quit. Other recovery tests cover substitution,
  creation, retained BLE Commit risk and already admitted exports.
- [Navigation](../../apps/meshchan_app/test/recovery_navigation_test.dart)
  exercises the actual recovery button. A refused BLE Check without a broker
  yields Check 1 without starting device work. After replacement, TCP Check 1
  waits at its first real loopback query. Replay old Save, Settings, Escape,
  Cancel and sheet messages. The editor, page, active sheet and lease must
  stay current. Only the new peer supplies the initialization pair and EOF.
  This covers Dart dispatch and injected platform messages. AppKit send to
  Dart receive latency is unknown.
- [Draft Worker](../../apps/meshchan_app/test/draft_worker_test.dart) and
  [recovered forms](../../apps/meshchan_app/test/recovered_forms_test.dart)
  check lost receipts, later edits, hidden documents, conflicts, missing
  identities and repeated failures. Match the durable r2 after losing the
  r1 update reply. Later input stays dirty until explicit Save.
- [Interrupted History](../../apps/meshchan_app/test/recovered_history_test.dart)
  seeds four real rows and closes the owner legally. A simulated old
  controller reports five uncertain writes without opening the fixture.
  Read-only SQLite before recovery and after each of two real Worker opens
  compares schema, full IDs, prepared and logical times, result, cleanup,
  recovery reason and timestamp. Expect prepared to become interrupted,
  unresolved cleanup to become cleanupUnconfirmed with its known failure,
  and settled and previously archived rows to retain their facts. Four
  IDs throughout, stable archive times on the second open.

### Quit and export

The [Quit matrix](../../apps/meshchan_app/test/quit_matrix_test.dart) has
20 cases independent of the 20 TCP observations. Pause at backoff, accepted
Ping awaiting PONG, close, observer cancellation, destination review,
resolution, registration, logical save, final cleanup save and maintenance.
For each, join two native requests and the Flutter lifecycle callback.
Direct confirmation proceeds to retirement. Continue first gives zero
shutdown intents and reports, leaves the owner held, preserves dirty text
and does not reactivate withdrawn work. On final confirmation require one
shutdown intent, one Worker shutdown and one application report, released
owner, exited Worker, zero active timers, pending requests and ports.

One child per trial. Direct Quit during resolution yields zero registrations.
Direct Quit during registration permits one registration but no factory.
All other Ping cases register once and dispatch one datagram with five
commands. Check cases have no rows. Backoff makes one lookup and no
submission. Other Check cases submit two commands. Compare schema 2,
null last-used pointer, full IDs, exact revision 1 text including spaces
and newlines unless discarded, result, logical end, cleanup and absence
of recovery time in read-only SQLite **before** two successive exclusive
Core opens. Missing release proof instead prevents normal exit in
runtime_shutdown. The matrix uses controlled transports and real storage.

The History and export tests retain the applied filter, size and input
cursor across edits. Check panel cancellation and cancellation before
writer admission, wait for accepted work through Quit, verify exclusive
publication, existing-file preservation and cleanup warnings. The Core
history export tests parse all four operation types and check nested fields,
marker absence and typed null, false and zero. The [guest publication](phase-2e10-guest.md#independent-checks)
was independently compared with both Core reads and the original SQLite
row. A failure domain value of `host` is allowed. A `host` endpoint key
fails the scan.

### Resource observations

Counts are creations / peak / requested cancellations / completed
cancellations / remaining. Count subscriptions separately from ports.
The following are assertions in the corresponding suites.

| Scope | During held cancellation | After release |
| --- | --- | --- |
| Device and Diagnostics per simulated generation, diagnostics tests | 2/2/2/0/2 | 2/2/2/2/0 |
| Four document listeners and navigation | 5/5/1/0/5 then 5/5/5/0/5 | 5/5/5/5/0 |
| Recording cleanup and save, each in recording_adapter | 1/1/1/0/1 | 1/1/1/1/0 |
| Passive BLE and GATT events on loss | 2/2/1/0/2 | 2/2/2/2/0 |
| Worker proxy public frame streams across two attempts | Each stream canceled before matching root release | 2/1/2/2/0 |
| Passive listeners across recovery including failed candidates | Peak one, zero native calls | 8/1/8/8/0 |

The broker's two receive ports can reach zero with GATT cancellation
outstanding. Failed passive cancellation has one request and zero successful
completions and blocks replacement. Internal proxy port listener counts,
framework listeners and AppKit delivery delay remain unknown. The proxy
test checks the actual public stream cancellation future and separately
holds bridge release. It cannot count private stream subscriptions.

## Process and interoperability evidence

All ten process drivers and two separate startup sequences returned zero.
Use the case names below as private log stems. Each driver retains its
own timeouts and verifies child results. No watchdog was used as evidence
of normal release.

| Driver | Observation |
| --- | --- |
| runtime | Busy contender, edit and lost reply, committed edit, delete and empty reopen. Released, exited, pending and ports zero. |
| draft, profile | CRUD or typed presets and settings, contender, lost create and frozen retry. One item on independent count. |
| history | Three cases including prepared and logical crash fixtures and repeat recovery. |
| device | Held cleanup, delayed acknowledgment and Cancel, contender and reopen. |
| tcp | Main fixture six client EOFs, three recorded runs, one separate production control EOF. Saved sequence cumulative accepts / EOF / recordings / History of 0/0/0/0, 1/1/0/0 and 2/2/1/1. Restored pending and independently reopened. |
| diagnostic | Five controlled cases. Hardware absent. |
| ble_scan, ble_bridge | Held scan release and independent reopen. Bridge normal, denied, Worker loss and retired root. |
| recorded | Four round-trip rows across Ping and Responder, zero default-denied rows. Fault cases use separate directories. |
| first-start, saved-first-start | Three fresh processes per sequence. Denial, Check and first Ping reopen with 0, 0 and 1 rows. Saved backend connections 0, 1 and 1. Registrations at creation N/A, 0 and 1. All six report released and exited, pending and ports zero. |

The TCP multi-operation helper injects `wiredEvidence` after retirement
of an owned peer. Device and diagnostic fixture factories also provide
test evidence. Ordinary Worker controls and the guest do not gain that
authority. The saved sequence cannot establish ordinary Check-to-Ping
admission. Controlled BLE proof, the default refusal and historical
engineering builds are separate populations.

### Closed copies

Pinned dev2 production `e237be5c2fb9e4fd1cf2f2c26717582f34a5e757`,
legacy harness `d70585f3b913967f3d4d98d0930486f88b678183` and PR79
`12c644769e2afcdec15f9b1949694031ba19f3eb` resolved locally.
Original draft/profile/settings/run counts were 1/2/1/1 and 1/3/1/4.
Separate complete copies covered both open orders, AOT, contention,
migration rollback, legacy rejection, unchanged historical text and
failures, current draft and profile changes and History projections.
Core schema verification and the eight compatibility checks passed.

| Input | SHA-256 |
| --- | --- |
| Verified original manifest before and after the matrix | `d200b610edd826b02d91b5bd0ad0a16e6bda49c31fadce2fbb55a4dbd97594c8` |
| AOT meshctl | `80a50c5eac6fa4cf0a93c1ee0a7ed9f0286a2335b845c8a0c3484c66f3306a1f` |
| liblibserialport_plus.dylib | `b75428ddb91053974c0ec45bf2a0207d4b840dbae711cd62a4e751d8457f9c2c` |
| libsqlite3.dylib | `25bcc2da4d154c4bf6d0f516cfc66f257cf13d68a8aad94e45255c446258e5d9` |

The matrix events.jsonl paired 111 starts with 111 exits. Of these 105
returned zero. Each producer had expected exits 69 (busy), 74 (old CLI)
and 64 (missing device). Exact usage output and unchanged data were
checked. Missing device left both listeners untouched. One explicit Ping
per producer added exactly one matching run, retaining the App pointer.
The [driver](../../tool/check_phase2d_interop.py) passed both
`--dart-define=INTEROP_EXPECTED` and `--dart-define=INTEROP_DIR` to
interop_test.dart. Its stdout assertion required **+2: All tests passed!**.
The widgets passed event covers five closed stores. The sorted History
lengths from widget.json are 1, 1, 2, 4 and 5. The driver scanned both
streams for leaks and compared committed state after rendering. The
ordinary suite's external fixture skip is counted separately.

## macOS builds

**PASS.** Release config-only resolved `lib/main.dart`. The external build
was clean and deep strict verification passed. The earlier incremental
App.framework failure in [2E.9](phase-2e9-status-cancel-quit-history.md#pre-pr-verification-on-december-30-2026)
did not recur. Xcode's direct ad hoc output had empty entitlements and
no hardened runtime. It therefore failed the separate policy comparison.
Its launcher SHA-256 was
`a3c353d411c79c3fe19f8249a5de2ba0c4c4435d681cd9461c4f5832f4d5445f`.
Preserve that output and sign a fresh ditto copy in policy order. Use the
five App items from [local-adhoc](../../tool/release_signing_policy.json)
and the [repository signature checks](../../tool/release_signing.py).
For each item use codesign --force --sign - --timestamp=none, the policy
identifier and bundle arguments. Apply --options runtime and the policy
entitlements to the launcher. Each arm64 and x86_64 signature passed
display_signature and verify_signature_values with local_identity.
Version and deep strict checks passed again. Both final binary hashes
matched in the [guest](phase-2e10-guest.md#build-and-evidence).
This was local App testing without engineering packaging or distribution.

**PASS.** Debug config-only used a separate external DerivedData. Check
the Runner workspace and RunnerTests project settings before execution.
The build target was under Derived/Build/Products/Debug, TEST_HOST ended
in Meshchan.app/Contents/MacOS/Meshchan and the hosted test bundle was
under Contents/PlugIns. The sole generated Runner_macosx27.3-arm64.xctestrun
resolved the same host and injected MESHCHAN_TEST_HOST=disabled-owner-v1.
Only then run test-without-building. Runner.xcresult and runner.log recorded
22 tests, zero failures. The host emitted a system shortcut service warning
without a test failure.

## Reproduce

Use Bash in the repository root, an empty private output directory and
the SDK above. Run groups serially. Capture stdout and stderr separately
per invocation or together in the named log. Preserve exit codes, elapsed
seconds and rejected controls. Use the [guest procedure](phase-2e10-guest.md)
only after signature verification. Keep every live database exclusive.

```bash
set -euo pipefail
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
PY=/opt/homebrew/bin/python3
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
W="$(mktemp -d /private/tmp/meshchan-2e10.XXXXXX)"
T=apps/meshchan_app/tool
S="$W/samples"
CLI="$W/compat/cli/bundle/bin/meshctl"
VERSION=0.1.0-rc.1
shasum -a 256 pubspec.lock > "$W/lock.before"
flutter pub get --enforce-lockfile --offline
shasum -a 256 -c "$W/lock.before"
"$PY" -B tool/check_product_version.py --expected-version "$VERSION" --app-build 10
(
  cd apps/meshchan_app
  flutter build macos --release --no-pub --config-only
  xcodebuild -workspace "$PWD/macos/Runner.xcworkspace" -scheme Runner \
    -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$W/derived-release" COMPILER_INDEX_STORE_ENABLE=NO build
)
APP="$W/derived-release/Build/Products/Release/Meshchan.app"
codesign --verify --deep --strict --all-architectures "$APP"
codesign -d --verbose=4 --entitlements :- "$APP"
"$PY" -B tool/check_product_version.py --expected-version "$VERSION" --app-build 10 --app "$APP"
# Repeat verification and hash both binaries on the policy-signed copy.
(
  cd apps/meshchan_app
  flutter build macos --debug --no-pub --config-only
  xc=(xcodebuild -workspace "$PWD/macos/Runner.xcworkspace" -scheme Runner
      -configuration Debug -destination 'platform=macOS,arch=arm64'
      -derivedDataPath "$W/Derived" -parallel-testing-enabled NO)
  "${xc[@]}" -showBuildSettings
  "${xc[@]}" build-for-testing
  xcodebuild -project macos/Runner.xcodeproj -target RunnerTests -configuration Debug \
    SYMROOT="$W/Derived/Build/Products" -showBuildSettings
  runs=("$W"/Derived/Build/Products/*.xctestrun)
  test "${#runs[@]}" -eq 1
  plutil -p "${runs[0]}"
)
```

After verifying disabled ownership and the actual external host, continue
in the same shell.

```bash
(cd "$W" && xcodebuild -xctestrun "$W"/Derived/Build/Products/*.xctestrun \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -resultBundlePath "$W/Runner.xcresult" test-without-building)
for suite in runtime draft profile history device tcp diagnostic ble_scan ble_bridge; do
  "$PY" -B "$T/check_${suite}_process.py" --dart "$DART" --evidence-root "$W/$suite"
done
for mode in recorded first-start saved-first-start; do
  flags=()
  if [[ $mode != recorded ]]; then flags=(--"$mode"-sequence); fi
  "$PY" -B "$T/check_ble_recorded_process.py" --flutter "$FLUTTER" \
    --dart "$DART" ${flags[@]+"${flags[@]}"} --evidence-root "$W/$mode"
done
"$PY" -B tool/schema1_samples.py generate "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/core"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/guest-copies"
mkdir "$W/compat"
"$PY" -B tool/check_schema_compatibility.py --build-products --dart "$DART" \
  --build-directory "$W/compat" --expected-version "$VERSION"
"$PY" -B tool/verify_schema2.py --samples "$S" --copies "$W/core" --dart "$DART" --cli "$CLI"
"$PY" -B tool/check_phase2d_interop.py --samples "$S" --copies "$W/matrix" \
  --dart "$DART" --flutter "$FLUTTER" --cli "$CLI" \
  --legacy-cli-dir "$W/compat/schema-compatibility/dev2-source/apps/meshctl" \
  --ble-evidence "$W/saved-first-start" --evidence-root "$W/results"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/gui-seeds"
dart analyze --fatal-infos
(cd packages/meshchan_core && dart run tool/check_schema.dart)
(
  cd apps/meshchan_app
  flutter analyze --no-pub --fatal-infos
  export MESHCHAN_TEST_COUNTS=1
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{activity,quit_matrix,desktop,device_widget,diagnostics,connection_actions}_test.dart \
    test/{connection_session,tcp_retry,tcp_selection,usb_selection,manual_recovery,attempt_loopback}_test.dart \
    test/{device_admission,diagnostic_admission,runtime_shutdown,runtime_recovery}_test.dart \
    test/{draft_worker,recovered_forms,recovered_history,recovery_navigation,export}_test.dart \
    test/ble/{ble_gatt_transport,ble_retained_reply,ble_start_admission,ble_recording_order,ble_worker_proxy}_test.dart \
    2>&1 | tee "$W/focused.log"
  flutter test --no-pub --concurrency=1 -r expanded 2>&1 | tee "$W/flutter.log"
)
"$PY" -B tool/check_phase2e_counts.py "$W/focused.log" "$W/flutter.log" > "$W/counts.json"
for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
  (cd "$member" && dart test --concurrency=1 -r expanded)
done
"$PY" -B -m unittest discover -s tool -p '*_test.py'
third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh
git diff --check
```
