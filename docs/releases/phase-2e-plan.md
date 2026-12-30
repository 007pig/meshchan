# Phase 2E recovery rules and acceptance scenarios

For measured results, see [2E.10 integration](../validation/phase-2e10-integration-regression.md)
and the [source handoff](phase-2e-delivery.md).

**2E.1 decision record.** Reviewed local `master` at
`67b949605732c0dd2f46686f2d6adff0a50dfb49` (December 17, 2026, PR #88).
The baseline below describes that source. The admission rules and scenarios
are requirements for later steps. No 2E runtime or test result is claimed.

**Decision:** Finish A's accounting even when its caller stops waiting.
Before giving B access, prove local release, safe command and reply ownership,
and current permission separately. Reopening storage has its own conditions.

## Baseline and entry points

The [2D handoff](phase-2d-delivery.md#acceptance-and-handoff),
[2D.9 record](../validation/phase-2d9-integration-regression.md#independent-operations)
and [App guide](../../apps/meshchan_app/README.md#saved-connections-2d5)
establish four distinct layers.

1. Core stores a configuration and a last-used reference. [ConnectionSession][choices]
   can restore or open a row as a pending candidate. Restoration leaves the
   reference unchanged.
2. Confirmation binds a session target. TCP requires explicit use, USB a
   fresh path click and BLE a current scan row. The [Worker][confirmation]
   orders withdrawal against the actual confirmation commit. Track row revision
   separately from `SavedSource` (runtime generation, row ID, request ID).
   A missing receipt leaves the outcome uncertain. Reconcile before reuse.
3. [DeviceModel][device] and [DiagnosticsModel][diagnostics] supply the target
   and source for each request. The [controller][controller] and [Worker][worker]
   check admission separately from selection. Editing even the name requires
   reconfirmation for future use. Deletion clears a matching reference.
4. Admitted work keeps its captured target, options or resolved parameters,
   and any required BLE mapping through cleanup. A later selection cannot
   redirect it. Keep last observed information separate from current selection.

Preserve manual TCP input, fresh manual USB selection (including temporary
alternate use) and manual BLE discovery. Manual use leaves the saved reference
alone. Normal launch, navigation, Save, restore and confirmation perform local
work only. None enumerates ports, scans, prompts for Bluetooth access, resolves
DNS or connects. Start has its own initialization and requires no prior Check.

**Access key.** Local means no device or network is needed. Peripheral means
host or device access without an Internet requirement (TCP still needs a
reachable endpoint and possibly a resolver). Controlled means software can
simulate the boundary with an owned fixture. It does not qualify hardware.

| User action and call path | Admission and resource owner | Allowed I/O and normal endpoint | Failure, cancellation and actual release | History and access |
| --- | --- | --- | --- | --- |
| Check device · [DeviceModel.check][device] → [startDeviceCheck][controller] → [FiniteDeviceCheck.run][check] | Valid current target, source if saved, Check options, free Worker DeviceGate and applicable path grant. Check owns its observer and hands transport ownership to Session. | One finite connect and initialization. Publish device information with captured source and UTC observation time, displayed in local time. Close immediately, then stay idle. | Scoped Cancel or failure preserves established facts. Close even a transport left without a Session. Await Session, native work and observer cancellation before settling the lease. Information can precede release. | +0. Local options and prior information. Peripheral initialization. Controlled transport or loopback. |
| Ping · [DiagnosticsModel.startDiagnostic][diagnostics] → [startRecordedDiagnostic][controller] → [WorkerDispatcher._record][worker] → [Recording.run][record] → [MeshchanPingTask][ping] | Current target and valid form, same gate and path checks. Worker resolves parameters again. Core commits one registration and checks cancellation before factory, Session and inbox acquisition. | Initialize, arm reception and correlation, submit one PING, read the queue. Local write completion, attributable Companion OK or ERR and matching PONG are separate. Success requires successful send settlement and a matching PONG, in either observation order. | On rejection, timeout or Cancel keep known facts, never resend. Settle reads, inbox, Session, native work, Core and host subscriptions and [App observers][adapter] before freeing the gate. Save phases separately. | +1 per committed run, +0 if proven unregistered. Local preview and History. Peripheral exchange. Controlled peer. |
| Responder · same recorded Start and Core path → [MeshchanResponderTask][responder] | Same checks and owners as Ping. Require finite budgets and sole access to the shared inbox. | Initialize and [read on demand][inbox]. Reply only to eligible targeted PINGs after channel, IDs, route capacity and duplicate/conflict checks. Pause reads for one outstanding PONG. Stop at listen, task, entry or response limit. | Cancel or failure stops new replies. Account for the pending read or send, then use Ping cleanup. Filtered entries may already be consumed. Zero replies can be normal. | One committed run for zero or many legal replies. Local setup and review. Peripheral listening and sends. Controlled queue. |
| USB Refresh · [DeviceModel.refresh][device] → [refreshDevicePorts][controller] → [RefreshDevicePorts handler][worker] | Discovery enabled, current list and discovery generations, short Worker gate lease. Invalidate previous authority and selection at refresh. | SerialPorts().listPorts enumerates metadata only. Publish the current successful list. Require a click on a current path even for one exact match. | Failure leaves old metadata unusable. Ignore superseded results using refresh, discovery and list generations. Wait for actual enumeration return and gate settlement even if the caller leaves. | +0. Local display only. Peripheral enumeration, no serial open. Controlled enumerator. |
| BLE Scan · [DeviceModel.scanBle][device] → [startBleScan][controller] → [WorkerDispatcher._reserveScan][worker] → [BleDiscoveryBinding._startNative][discovery] → [DarwinBleBackend.startScan][darwin] | Explicit Scan reserves the Worker gate first. Root owns the exclusive scan, selection map and native observer. First access may request macOS authorization. | Discover only. Admitted rescan invalidates old tokens even on empty results. After release, click a completed row for a session token. [Root broker][broker] separately checks the mapping for connection. Command admission needs independent evidence. | Denial, failure, Stop or deadline ends discovery intent. Prove unused or await native stopped **and** observer settled for this scan, then matching Worker release. Keep the event listener for late proof. Unconfirmed release quarantines the lease. | +0. Local hints. Peripheral discovery, no connection or command. Controlled backend. |

### What the existing tests observe

These are source readings. Each right-hand gap needs a later test.

| Existing entry | Observable baseline | Missing 2E check |
| --- | --- | --- |
| [Diagnostic admission][admission-test] | Saved edit/delete fences, shared USB/TCP gate, committed registration before factory | Correlate each child attempt with durable saves across lost replies. |
| [Device Check][check-test] | Initialization pair, timestamp before close, scoped cancellation, separate observer fault, no timeout retry | Fence child attempts and backoff with a single deadline. |
| [Retained BLE replies][ble-test] | Old markers survive reselection and Quit, submission uncertainty and cross-interface refusal | Apply the same decision to prior wired work across Worker loss. |
| [TCP Session][session-test] | Partial writes, response/write ordering, pending connector, timer and release races | Separate resolver outcomes from socket transfer and classify every command. |
| [TCP ownership][ownership-test] and [loopback fixture][fixture] | Bound vs. current destination, carried queue, shared inbox, late socket and stale local callbacks | Drive real App admission and assert zero replacement accepts before proof. |
| [Shutdown][shutdown-test] and [directory ownership][directory-test] | Late release vs. exit, shared close, aliases and competing owners | Recover once after a fault with edits and interrupted recordings intact. |

## Admission contract for A and B

### Facts to retain

Keep the following facts independently for each runtime generation, operation
kind and ID, child attempt and relevant lease. Include the command ordinal and
kind for each dispatch. Match callbacks, timers, Cancel and cleanup to that
identity. A run ID links saves to one recording. It cannot identify a wire reply.

| Fact and authority | Established when | If absent or uncertain |
| --- | --- | --- |
| Logical outcome from Check or the [diagnostic task][tasks] | Freeze the first terminal outcome, observation time, known send, acceptance and reception facts. Keep individual attempt failures under the parent intent. | Show unknown fields. Preserve a timeout even if late evidence settles a resource or command. |
| Persistence from [Core recording][record] and [RecordingAdapter][adapter] | Track registration, logical save and cleanup save separately as unattempted, pending, committed, failed or unknown. Match receipts to the original run. | Keep in-memory facts. Reconcile against durable rows under exclusive ownership before claiming absence or success. Never rerun RF or register again to repair a save. |
| Physical settlement from each actual owner | Every applicable item below is proven unused or released. | Wait for pending work. Quarantine failure or unknown until authoritative matching evidence arrives. |
| Remote disposition from command and endpoint evidence | Every possibly shared path meets the command rules below. | Keep a hold across local release, reselection and Worker loss. Lost evidence cannot default to a clean path. |

For **each** resource distinguish never acquired (proved at the acquisition
boundary), releasing, released, failed and unknown. Repeated close requests
share the same physical completion or failure. A timeout, accepted Cancel,
hidden view, EOF or Worker exit cannot by itself establish release.

- [MeshCoreSession.close][session] owns transport close and frame subscription
  cancellation. [TCP][tcp] must settle an outstanding connector including DNS,
  cancellation and any late socket transfer and close. Wait for native serial
  enumeration, open, writes and close when applicable.
- Settle [inbox][inbox] ownership including outstanding reads, task and host
  listeners, Check or recording observers and actual cancellation futures.
  [BLE ownership](../protocol/ble-transport.md#owners-and-admission) also
  requires root proof for discovery, GATT operations, subscriptions and the
  App's native connection. A proxy acknowledgment alone is insufficient.
- [DeviceGate.settle][worker] must match the original lease. Require runtime
  and operation scope at the bridge too. Keep the lease occupied while pending.
  Late positive evidence can clear only its own quarantine. A wrong lease,
  duplicate or stale negative report cannot free or seize another lease.

### Commands and replies

Track [Session][session] initialization, each additional [USB compatibility
query][usb], every queue read and each channel send through the actual
submission boundary. A queued request can still be canceled before dispatch.

| Classification | Required evidence | Consequence |
| --- | --- | --- |
| Definitely unsubmitted | Owner proves no handoff was possible, including any pending native call | No remote work from this command. Check earlier commands too. |
| Attributable response or rejection | Expected typed response or ERR on an exclusively owned path with no ambiguous predecessor | Record the outcome. Verify residual replies and other commands separately. An OK confirms local acceptance only. |
| Possibly submitted, unresolved | Dispatch may have crossed the boundary without an attributable terminal response | Preserve uncertainty after write error, partial write, timeout or disconnect. No replay, including reads that might already have consumed an entry. |

For example, count a canceled queued send as zero submissions only if the
owner proves withdrawal before dispatch. A partial socket write after one
dispatch counts as one submission with unresolved delivery. In the App USB
wrapper, count the extra DEVICE_QUERY after each initialization command
when dispatched, even if the outer Session reports just two calls.

For related paths require qualified evidence that older execution ended and
all residual replies were attributed or discarded by their owner. Alternatively
prove B independent of every outstanding hazard, including command execution,
reply routing and inbox consumers. Validate scope, observation after relevant
use, exclusivity and expiry through use. Independence leaves A's hold intact.
Never clear a shared inbox for recovery.

The [BLE ledger][ledger] already distinguishes submission dispositions,
quiescence and isolation and checks wired use against BLE history. General
wired ownership across attempts is a 2E requirement. The [TCP analysis](../protocol/tcp-transport.md#reply-ownership-and-acceptance-scenarios)
describes the wire limitation. A new socket, changed address or interface,
one buffer drain, a quiet interval or Worker restart alone proves none of it.

### Two timelines

| Time | Local callback with reused ID | Untagged reply delivered through B |
| --- | --- | --- |
| 1 | Runtime 7, Check 4, child 1 finishes logically. Retain its lease identity. | A submits a command. In the queued case its OK or ERR is already waiting. In the running case the handler is paused before reply generation. |
| 2 | Actual release and all replacement barriers are independently proven. Runtime 8 starts Check 4, child 1. A callback remains delayed. | A closes locally. Block related B before access in both cases. In a deliberately unsafe fixture only, admit B and hold back B's own response. |
| 3 | A's old completion, Cancel or timer arrives. Reject it by generation even with equal numbers. Within a generation check kind, ID and child too. | The retained queue drains to B, or the handler resumes after close and enqueues through the current writer. B's pending slot can accept A's OK or fail on A's ERR. No wire request ID distinguishes them. |
| 4 | A matching late release report updates only A's resource accounting, idempotently if already settled. Neither logical result changes. B continues. | USB, TCP and BLE can reach the same Companion. Block even a different interface if command, queue or inbox ownership may overlap. |

If A's release report is the **only** proof for a required resource, B must
still be waiting at time 2. For a positive wire control, give B an independently
verified exclusive device with disjoint execution, queues and inbox for the
whole attempt. Admit B after local and permission checks, release A's delayed
reply at the fixture and require only B's genuine response to settle B.

### Permission and decision table

Check the live controller generation, operation kind and ID, child, gate lease
or availability, validated inputs, source revision and confirmation, selection
epoch or token, grant scope and expiry, monotonic deadline and cancellation
state. Use the same checks for a manual action and an authorized retry.

1. At admission reject stale or withdrawn requests before allocating work.
   Recheck after asynchronous waits. Preserve [Worker checks at BLE Prepare and Commit][prepare]
   and [controller validation before Commit][controller], including
   preflight ID, runtime, kind, start ID, lease, cutoff, token and path evidence.
2. Before Commit and diagnostic registration revalidate authority. After
   registration reconcile the actual commit and process cancellation before
   construction. Once admitted, check the frozen binding for that operation.
   An edit affects future starts and retries without retargeting active work.
3. Immediately before actual open and first write verify the applicable
   permission, lease, path evidence and remaining budget again. Fence later
   submissions against Stop, Cancel and expiry. If permission lapses after
   open, close without writing. Retain any committed run.
4. A pending switch conveys no start permission. Retain at most the latest
   candidate for confirmation. A manual retry is a new intent. A child retry
   needs the original opt-in, unchanged selection and budget, a qualifying
   transient failure and proof that no command was submitted.

Apply **all** rows. Keep independent reasons even when showing only one.
For example, Cancel retires retry authority while failed release and an
unresolved send still block future manual access. Never open a fallback
to discover whether a missing prerequisite holds.

| Condition | Decision now | Who can change it and what follows |
| --- | --- | --- |
| Cancel, Stop, Quit, expired intent or retired generation | Stop future dispatch and invalidate scheduled work. Continue accounting. | Controller retires the intent. A fresh request needs live admission. A quit prompt pauses admission. Continue cannot revive genuine Stop or Shutdown. |
| Required resource releasing | Wait, no second open | Owner confirms settlement. Reevaluate only a still-authorized child, otherwise await user action. |
| Failed or unknown release | Quarantine | Original owner supplies matching proof. Recheck all other restrictions. No automatic start from release. |
| Old execution or reply unresolved | Block related access before connect, including manual Start | Qualified endpoint owner proves quiescence and disposition or current independence. User confirmation alone cannot clear it. |
| Missing, stale or changed choice or grant | Require selection, confirmation or renewed evidence | User selects again as needed. Provider must independently qualify the path. Require a fresh action after invalidation. |
| Worker lost or storage unsafe | Freeze ordinary admission and preserve fault | Apply the replacement barrier below. Require explicit recovery. |
| Every applicable check passes | Admit exactly one requested operation or eligible child | Worker reserves one lease and rechecks at each boundary. No standing connection or implicit next action. |

### Worker and directory barrier

A normal target switch reuses healthy storage. On Worker loss preserve the
fault and recoverable edits, freeze old ports against new work and retain
only scoped settlement handling. Before replacement require all of the following.

- Account for in-flight writes and registration transactions. Prove no writer
  can still commit, then reconcile any missing receipts on safe reopen.
  [StorageHandle.close][storage] waits for active work, closes the database
  and releases [DirectoryOwnership][owner]. Require authoritative release
  of the original directory identity and lock descriptor or proof it was
  never held. A failed close leaves ownership ambiguous. Neither a marker,
  a path spelling nor an isolate exit certifies release. Never unlink the lock.
- Confirm native resources, observers and leases independently. Retire old
  bridge and communication ports. Observe actual exit for every spawned
  Worker, or prove spawn failed. Use [shutdown facts][controller] and the
  [quit coordinator][quit] output drain for normal Quit. Failure to prove
  shutdown blocks normal exit.
- Only on explicit recovery serialize one new Worker generation. Require
  fresh exclusive acquisition (resolved directory identity, local reservation
  and OS flock) before publishing storage. On contention stop. [recoverRuns][recovery]
  archives interrupted prepared rows and settled rows with unresolved cleanup
  during exclusive open. Archival cannot prove physical cleanup or delivery.
- Reload drafts, profiles, settings, saved candidates and History. Preserve
  unsaved edits for reconciliation without silently overwriting durable data.
  Allow local editing, preview, History review and safe export. Inherit no
  confirmation, native token, timer or command. Preserve unresolved remote
  restrictions even after successful offline recovery.

## Counting contract

Use isolated fixtures, a known initial directory snapshot, one writer and no
retention changes. Record A cumulatively from user action to the named barrier.
Take a second snapshot immediately before requesting B. Count only B's new
effects through the stated cutoff, excluding late A events. Check again after
releasing barriers and advancing the controlled clock. Verify History by run ID
after safe close and independent reopen. While unsafe, leave that observation
unknown. Use `0` only for proven absence, `unknown` for missing evidence and
`N/A` for an inapplicable measure.

| Unit | Start and end of observation | Evidence and remaining work |
| --- | --- | --- |
| Intent and child | Count each user request at entry, even a refusal. Count a child at Worker execution admission, before registration or open. Prepare alone adds none. Follow it through settlement. A wakeup alone adds none. | Model and Worker calls. 2E.2 must correlate parent, generation, kind, ID and child. |
| DNS and open | Count each resolver invocation through return or late settlement and each transport open call through completion. | Controlled connector and [TcpTransport.open][tcp]. Open invokes the connector, so DNS failure can cost one open. Production resolver counts inside RawSocket.startConnect are unknown without separate evidence. |
| Delivered connection and accept | Count each actual transfer to the client including late transfers, and each server accept independently through listener shutdown. | Socket future and [owned listener][process]. Server accept can precede client delivery. TCP accepts are N/A for native USB and BLE. |
| Discovery | Count enumeration calls through return and native scans through confirmed stop separately from reservations, authorization requests and connects. | Injected enumerator, discovery backend and matching release reports. |
| Protocol submission and fragments | Count one logical command at first dispatch to the writing adapter, even if delivery remains uncertain. Count each extra USB query once at its own dispatch. Count each lower-level write call and its byte progress separately through settlement. | Session and adapter spies plus peer frame decoder. Avoid counting wrapper forwarding twice. 2E.2 must record pre-dispatch cancellation vs. uncertain handoff per command. |
| Datagram, OK, ERR and PONG | A channel send is one subset of protocol submissions. Count attributable send OK and ERR separately through command settlement, and matching PONGs through the reception cutoff, separating duplicates. | [Send and receive tasks][tasks], [matching logic][ping], peer barriers. A late ambiguous frame adds no attributable success. RF transmission count remains unknown from writes. |
| Registration and saves | Count register invocations, distinct committed run IDs, committed logical saves and committed cleanup saves separately from request to transaction outcome. | [Recording.prepared, logicalSaved and cleanupSaved][record] plus durable state. Track failed and missing receipts separately. A factory call is no registration counter. |
| History | Count new visible run IDs relative to the initial snapshot after exclusive reopen and recovery. | Independent Core reader as in [2D.9](../validation/phase-2d9-integration-regression.md#empty-tcp-history). Updating or archiving the same ID adds no run. |
| Resource settlement | For each resource count close requests vs. actual successful closes, subscription cancel calls vs. completed cancellations, gate acquisitions vs. releases, spawned Workers vs. observed exits and directory acquisitions vs. releases. | Hold owner futures and observe lease transitions, exit events and descriptor close. Count repeated calls individually but each actual release at most once per acquisition. A failed completion is recorded separately. |

Keep only redacted structure in controlled evidence (scoped ordinals, stages,
relative times, counts and outcomes). Do not add product logging, History
fields or default export fields. Keep fixture source labels off the wire.

## Acceptance matrix

All rows below are expectations. Use a single controlled TCP connector with
one resolver invocation per hostname open unless specified. Hold each barrier
until B has been evaluated. In blocked cases request a related Check and
repeat separately with Start, including manual and any proposed automatic
path. Assert refusal before factory or registration and no delayed dispatch
after settlement without fresh authority. Discovery and unrelated local work
do not count as a replacement connection.

**Table key.** Access counts are `children / DNS / opens / delivered / accepts`.
Writes are `protocol submissions / datagrams`. Saves are
`registration requests / committed runs / logical commits / cleanup commits / new History IDs`.
The shorthand **none** for B means access `0/0/0/0/0`, writes `0/0`
and saves `0/0/N/A/N/A/0` attributable to B, including after safe inspection.
**Check** means access `1/1/1/1/1`, writes `2/0` and saves **unrecorded**.
**unrecorded** means saves `0/0/N/A/N/A/0`.
History values assume eventual safe inspection unless marked unknown.
For Ping, `q` counts actual queue read submissions through the barrier,
including any initial read. Require all earlier reads settled unless the
row explicitly holds one. Count `DEVICE_QUERY` then `APP_START` as two
commands in one normal TCP initialization, without USB completion queries.

| Case | A setup, trigger and observation cutoff | A access | A writes | A saves | B increment allowed |
| --- | --- | --- | --- | --- | --- |
| R01 | Complete TCP Check, observe information, one actual close and free lease. Advance clock while idle. | 1/1/1/1/1 | 2/0 | unrecorded | none without a request |
| R02 | Fail first lookup transiently inside open. Prove connector completed without transfer or peer access, no dispatch and full cleanup. | 1/1/1/0/0 | 0/0 | unrecorded | none by default. One Check for E02 or a separately requested successful manual Check |
| R03a | Hold resolver after invocation, cancel Check, inspect before return. Then fail lookup without transfer. | 1/1/1/0/0 | 0/0 | unrecorded | none |
| R03b | Complete initialization, hold native socket close after one request, zero completed closes at barrier. | 1/1/1/1/1 | 2/0 | unrecorded | none |
| R03c | Complete socket close, hold Check observer cancellation after one request, zero completed observer cancellations. | 1/1/1/1/1 | 2/0 | unrecorded | none |
| R04 | After the pair, report failed or unknown cleanup. Send wrong lease proof, then trusted matching release. Hold destination evidence expired. | 1/1/1/1/1 | 2/0 | unrecorded | none at all three checkpoints |
| R05a | Check dispatches first query. Withhold response past timeout, close locally. Repeat at APP_START after first response. | 1/1/1/1/1 | 1/0 first, 2/0 second trial | unrecorded | none |
| R05b | Register Ping, initialize, send once and receive attributable OK. Signal message waiting and hold the next queue read through timeout and local close, no matching PONG. | 1/1/1/1/1 | (3+q)/1, q ≥ 1 | 1/1/1/1/1 | none |
| R05c | Register Ping, initialize, dispatch send, withhold OK or ERR through timeout and local close. Then generate old reply. | 1/1/1/1/1 | (3+q)/1 | 1/1/1/1/1 | none |
| R06 | Same Ping with one attributable OK, no ERR, all reads settled and zero matching PONGs at deadline. Close and save. | 1/1/1/1/1 | (3+q)/1 | 1/1/1/1/1 | none from timeout |
| R07a | Invalidate saved selection before Start admission. | 0/0/0/0/0 | 0/0 | 0/0/N/A/N/A/0 | none |
| R07b | Select BLE after scan release. Withhold command evidence at Prepare. Try Check and Start separately. | 0/N/A/0/0/N/A | 0/0 | 0/0/N/A/N/A/0 | none, DNS and accepts N/A for BLE |
| R07c | Admit one Ping child. Apply Cancel after registration commits and before factory. Let saves succeed. | 1/0/0/0/0 | 0/0 | 1/1/1/1/1 | none |
| R07d | Enter irreversible Quit before a proposed Start, with no active run. | 0/0/0/0/0 | 0/0 | 0/0/N/A/N/A/0 | none |
| R08 | Observe one unexpected Worker exit during offline editing with no device operation. Hold directory release unknown. | 0/0/0/0/0 | 0/0 | 0/0/N/A/N/A/unknown | none, no new owner. Confirm History delta 0 only after E07 |

| Case | Visible result and next permitted action | Forbidden effect and follow-up step |
| --- | --- | --- |
| R01 | Show observation time and source, then idle. User may request new work after checks. | No reconnect or recording. 2E.2, 2E.10 |
| R02 | Show lookup failure or eligible retry wait. Keep the parent deadline. | No inferred retry from generic connect failure. 2E.2, 2E.5 |
| R03a | Show cancellation pending. Wait for connector and any late transfer cleanup. | No gate release on Cancel. 2E.2, 2E.3 |
| R03b | Keep observed information visible with cleanup pending. Wait for native completion. | No second physical close or premature idle. 2E.3, 2E.6 |
| R03c | Show pending observer cleanup. Await actual cancellation and gate release. | No release inferred from socket close. 2E.3, 2E.9 |
| R04 | Show quarantine through wrong proof. Correct proof clears only A's local hold. Requalify remote state and permission before a new action. | No automatic retry or logical revision. 2E.3, 2E.4 |
| R05a | Show initialization failure with unresolved command. Require endpoint proof. | No repeat query on a related path. 2E.2, 2E.3 |
| R05b | Preserve accepted send and unknown read disposition. Require proof for the inbox and replies. | No repeated read or inbox purge. 2E.2, 2E.4 |
| R05c | Preserve timeout and unknown acceptance in the original run. Requalify before any related access. | No replay or attribution to B. 2E.2, 2E.3 |
| R06 | Show local acceptance and unconfirmed peer response. Review the same run. | Neither unsent nor delivered. No resend or new run. 2E.9 |
| R07a | Show stale choice. Reconfirm current revision and request again. | No registration on old authority. 2E.3, 2E.6 |
| R07b | Show `commandPathUnverified`. Require qualified evidence and a new request. | No Commit, registration or open. 2E.3 |
| R07c | Show canceled run and separate saves under its original ID. | No factory, second attempt or duplicate row. 2E.2, 2E.9 |
| R07d | Show shutdown pending until barriers settle. If already registered, finish under that ID as in R07c when stopped before factory. | No revival by Resume. 2E.9 |
| R08 | Preserve fault and recoverable edits. Wait for proof, then offer explicit offline recovery. | No competing owner, silent overwrite or radio resume. 2E.7, 2E.8 |

For a Responder control, configure a two-response limit and supply two
distinct eligible requests within budget. Require one accepted TCP connection,
two initialization commands, the observed queue reads and two PONG submissions,
with two attributable OKs and one committed run. Repeat with no eligible
requests until the listen deadline. Expect no sends and still one run in
that fresh trial. For discovery controls, inject one USB enumeration and
one authorized BLE scan in separate trials. Stop the scan, hold observer
settlement and verify no connection, command or registration in either trial.
Reject stale list callbacks and superseded tokens. Cover these in 2E.3 and
2E.10.

## End-to-end acceptance expectations

| ID | Controlled sequence and assertions | Starting evidence and next validation |
| --- | --- | --- |
| E01 | Restore saved TCP as pending, explicitly confirm and wait without Check or Start. Expect zero DNS, opens, deliveries, accepts, commands, datagrams, registrations and new History IDs. | [Saved TCP process][process] covers peer and storage counts. Add resolver and dispatch observations in 2E.2, repeat in 2E.10. |
| E02 | Opt in for this Check. Inject R02, settle A, advance through the first delay within budget, revalidate and complete R01. One intent, two children, two resolver calls and opens, one delivery and accept, one initialization pair, zero datagrams, registrations and new History IDs. No third child. | [TCP Session][session-test] supplies connector races. Verify classification in 2E.2 and clock behavior in 2E.5. |
| E03 | Enter backoff after R02. Cancel and advance past the original total deadline. Remain at one child, one lookup and open, no transfer, accept, command, registration or History addition. Retire the existing wakeup and schedule no new timer. | [Check cancellation][check-test] plus a controlled clock in 2E.5 and 2E.9. |
| E04 | Run R05c. After timeout and actual local close, request related B while A's handler is still paused. Generate A's OK late. Keep one original run, zero resends and zero B accepts, writes or registrations. The OK cannot complete B. Repeat with ERR and an already queued reply. | [Ownership fixture][fixture] and [admission][admission-test]. Assert the block before access in 2E.3 and 2E.4, then repeat across interfaces in 2E.10. |
| E05 | Start Check A. Request B, hold A's actual close as in R03b, then choose C. Neither opens or writes automatically, even after release. At most C remains pending confirmation. A owns its result and cleanup. After fresh confirmation and authorized Check C, deliver stale Cancel A and verify C continues. | [Connection actions][actions] and [Check][check-test]. Exercise switching in 2E.6 and cancellation in 2E.9. |
| E06 | In the ordinary App select BLE, then run R07b separately for Check and Start. Both return `commandPathUnverified` with zero connects, commands, registrations and History additions. | [2D.9 BLE processes](../validation/phase-2d9-integration-regression.md#ble-processes) and [retained replies][ble-test]. Repeat in 2E.3 and 2E.10. |
| E06 control | With a controlled backend, fresh token, valid exclusive evidence and ordinary successful initialization, permit one Check connection and two initialization commands, no datagram or registration. Repeat independently with renewed proof for Ping, one connection, one run, one send and matching PONG. | [BLE admission][prepare] and [ledger][ledger]. Verify both gates in 2E.3. Keep this result separate from ordinary App evidence. |
| E07 | Trigger R08. Prove release and satisfy every replacement barrier, then explicitly request recovery. Coalesce duplicate requests into one new Worker and owner. Reread data, restore only pending candidates and preserve edits. Zero device attempts, commands, new runs or replays. | [Shutdown][shutdown-test] and [ownership][directory-test]. Verify 2E.7 release order and 2E.8 exclusive recovery, including a separate interrupted-run trial. |

### Decision walkthroughs

| Checkpoint | E02 · first lookup fails | E04 · old OK generated late |
| --- | --- | --- |
| 1. Count A | One child reached open and lookup. No socket transfer, peer accept or submission. | Registration committed before factory. Peer accepted one connection and the send crossed the submission boundary. |
| 2. Settle A | Verify connector termination, observers, transport and lease. No command from this child can produce a reply. | Save timeout and cleanup separately. Local close releases resources but the server can still finish the command. |
| 3. Decide B | With no older hold, valid opt-in, unchanged authority and time remaining, wait the delay, recheck, then open once more. | Even a fresh click cannot make the delayed OK attributable on a shared path. Block before registration or connect. Never replay the datagram. |
| 4. Verify | Count two children and only one successful peer exchange. | Keep one run. Require independent proof or full disposition before considering any new action. |

For **E07**, observe exit first and keep the directory closed. A trusted
owner report covering writer settlement, database close and lock release
permits consideration of reopen once native, port and exit barriers also
pass. Require user intent and successful exclusive acquisition. Read back
durable state before enabling offline work. Even then, an unresolved send
from an interrupted run still blocks related device access. A new selection,
current command evidence and fresh admission are separate requirements.

## Delivery and evidence boundaries

| Step | Responsibility and acceptance coverage |
| --- | --- |
| 2E.2 | Identify intents, children and command dispositions. Start at [TCP Session][session-test] with a barrier between dispatch and first write progress. Distinguish cancellation before dispatch from failure after partial progress. Correlate R01–R05, R07c and E01–E04 with peer and save counts. |
| 2E.3 | Apply one admission decision at every boundary, including BLE Prepare and Commit. R03–R05, R07, E04, E06. |
| 2E.4 | Explain holds and support fresh manual recovery after proof. R02, R04–R06, E04. |
| 2E.5 | Bound opt-in TCP Check retries and backoff. R02, R03a, E02, E03. |
| 2E.6 | Preserve active snapshots and retire superseded switches. R03b, R07a, E05. |
| 2E.7 | Track Worker loss, native settlement, ports, directory release and exit. R04, R08, E07. |
| 2E.8 | Serialize explicit offline recovery and reconcile interrupted saves. R08, E07. |
| 2E.9 | Verify Cancel, Quit, pending and fault displays, History and preservation of edits. R03–R08, E03–E05, E07. |
| 2E.10 | Repeat R01–R08 and E01–E07 with independent counters and hand off remaining evidence by environment. |

**Proposed 2E.5 defaults.** Disable retries by default. Allow opt-in for
one App TCP Check only. Start with one initial attempt and at most two retries
after delays of 1 and 2 seconds respectively. These numbers are tunable.
Use one monotonic total deadline including lookup, connection, initialization,
cleanup waits and backoff. Expiry ends dispatch authority without excusing
cleanup. Initially qualify only a positively identified transient lookup
failure as in R02. USB, BLE, Ping, Responder and CLI remain single executions.
No persistent connection, background keepalive, automatic device switch or
datagram replay.

Keep explicit USB/TCP arguments, exit codes and output contracts for
`meshctl`. Preserve Drift schema 2, storage and export formats, wire protocol,
product version and `local-adhoc` signing policy.

**Assumptions to verify.** Controlled software can supply an observable
resolver boundary, deterministic time, independently labeled peer events
and late owner reports. Establish which proofs the production adapters and
actual deployments can supply. Where proof is unavailable, keep the hold.
Do not infer production exclusivity or recoverability from a fixture.

- Controlled software checks ordering and counts. An ordinary signed App
  checks actual admission and UI. Engineering programs can exercise injected
  positive paths only within their documented setup. Public Build 10 predates
  saved connections and cannot qualify 2E.
- [2D.9 host acceptance](../validation/phase-2d9-integration-regression.md#host-acceptance)
  covers USB-08 on one Heltec. Ordinary BLE refusal has software evidence.
  Conditional hardware refusal was not run for that build. Successful ordinary
  BLE Check and recording remain unverified on hardware. Leave new packages
  and expanded board, firmware, pairing, disconnect and connected recovery
  validation to 2F.
- Keep [2B deployment work](phase-2d-delivery.md#separate-2b-deployment-work)
  separate. Live C12 disconnect, O1 running commands, O2 queued replies,
  O3 Check-to-Diagnostic isolation, O4 manual retry and O5 cross-interface
  ownership each need deployment evidence. First Finder LAN authorization
  needs its own initial permission state and App attribution.

[device]: ../../apps/meshchan_app/lib/device/model.dart
[diagnostics]: ../../apps/meshchan_app/lib/diagnostics/model.dart
[choices]: ../../apps/meshchan_app/lib/runtime/connection_session.dart
[confirmation]: ../../apps/meshchan_app/lib/runtime/connection_worker.dart
[controller]: ../../apps/meshchan_app/lib/runtime/controller.dart
[worker]: ../../apps/meshchan_app/lib/runtime/worker.dart
[check]: ../../apps/meshchan_app/lib/runtime/device_check.dart
[adapter]: ../../apps/meshchan_app/lib/runtime/recording_adapter.dart
[prepare]: ../../apps/meshchan_app/lib/runtime/ble_start_admission.dart
[ledger]: ../../apps/meshchan_app/lib/runtime/ble_command_path.dart
[darwin]: ../../apps/meshchan_app/lib/ble/darwin_ble_backend.dart
[broker]: ../../apps/meshchan_app/lib/ble/ble_root_broker.dart
[discovery]: ../../apps/meshchan_app/lib/ble/ble_discovery.dart
[quit]: ../../apps/meshchan_app/lib/drafts/quit_coordinator.dart

[session]: ../../packages/meshcore_link/lib/src/session/meshcore_session.dart
[inbox]: ../../packages/meshcore_link/lib/src/session/meshcore_reception.dart
[tcp]: ../../packages/meshcore_link/lib/src/transport/tcp_transport.dart
[usb]: ../../packages/meshcore_link/lib/src/transport/usb_initialization_transport.dart
[ping]: ../../packages/meshcore_link/lib/src/diagnostics/ping_task.dart
[responder]: ../../packages/meshcore_link/lib/src/diagnostics/responder_task.dart
[tasks]: ../../packages/meshcore_link/lib/src/diagnostics/diagnostic_tasks.dart

[owner]: ../../packages/meshchan_core/lib/src/storage/ownership.dart
[storage]: ../../packages/meshchan_core/lib/src/storage/storage.dart
[record]: ../../packages/meshchan_core/lib/src/recording/recording.dart
[recovery]: ../../packages/meshchan_core/lib/src/recording/recovery.dart

[process]: ../../apps/meshchan_app/tool/saved_tcp_process.dart
[actions]: ../../apps/meshchan_app/test/connection_actions_test.dart
[admission-test]: ../../apps/meshchan_app/test/diagnostic_admission_test.dart
[check-test]: ../../apps/meshchan_app/test/device_check_test.dart
[ble-test]: ../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart
[shutdown-test]: ../../apps/meshchan_app/test/runtime_shutdown_test.dart

[session-test]: ../../packages/meshcore_link/test/tcp_session_test.dart
[ownership-test]: ../../packages/meshcore_link/test/tcp_ownership_test.dart
[fixture]: ../../packages/meshcore_link/test/support/tcp_ownership_fixture.dart

[directory-test]: ../../packages/meshchan_core/test/storage/ownership_test.dart
