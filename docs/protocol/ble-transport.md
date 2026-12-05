# macOS App BLE transport contract

This is the Phase 2C implementation contract. The [plan](../releases/phase-2c-plan.md)
owns sequencing and acceptance, and the [2C.1 record](../validation/phase-2c1-ble-contract.md)
owns source findings and evidence. The first target is a controlled macOS arm64
App and Heltec V4.3 ESP32 Companion Bluetooth v1.18.0 configuration.

## Owners and admission

| Owner | Responsibilities |
| --- | --- |
| Flutter root isolate | Lazily acquire the central manager, own discovery and the selection map, broker one native attempt, handle GATT, receive native events, and prove release of its scan, subscriptions, pending operations, and App connection. |
| App worker isolate | Own the transport proxy, `MeshCoreSession`, `DeviceGate`, the single session inbox lease, SQLite, recording, and cleanup projections. Session owns command association and inbox consumers. |
| Darwin backend | Serialize CoreBluetooth state on the backend's native queue and observe native delegate settlement. Root-isolate ownership is a Flutter boundary. Platform channel dispatch and the native delegate queue have their own threading requirements. [Flutter platform channels][flutter-channels] |

Bootstrap adds generation-scoped communication endpoints. Pass only sendable
values, byte snapshots, and ports across isolates. Peripheral and characteristic
objects, plugin instances, and closures over native state stay with their owner.
Registering the plugin and creating the root broker or bridge endpoints must
leave the central manager unallocated. Offline launch, visiting Device, and
choosing BLE mode do not invoke Bluetooth. The first explicit Scan may acquire
the backend and trigger macOS Bluetooth authorization.

Both worker factory entry points, Check and recorded diagnostics, synchronously
construct a fresh, unopened proxy for `BleTarget`. Its first `open()` asks the
root to validate the token and acquire the native connection. Keep the existing
App USB/TCP factory behavior and the pure Dart default factory's typed BLE
unsupported result. See the [App worker](../../apps/meshchan_app/lib/runtime/worker.dart)
and [shared factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart).

Reserve the worker's existing device gate before dispatching a root scan.
The root holds the scan reservation until discovery and its observers settle,
then reports the outcome to the worker. Use that same gate for USB Refresh,
Check, and recorded diagnostics. The root also enforces its own mutually
exclusive scan/connection lease and validates the current runtime and admitted
attempt before native access. A queued or conflicting action fails admission
without starting native work. Start a connection only after scan release has
been confirmed. Start a new scan only after the active operation and any
relevant root resources have released. Each owner checks its own release facts.
Install a tracked scan work/release barrier on worker admission before
dispatch. Treat a healthy active scan as compatible with offline and draft
decision admission, as existing Check and recording already are. Normal
Quit must still allow Save, Discard, or Cancel for a dirty draft.

The worker still admits tasks before doing device work. For recording, resolve
parameters, commit registration, and check cancellation before calling the
factory. Opening the transport then follows normal Session ownership. Logical
result, cleanup, and record save remain independent facts.
[Recording implementation](../../packages/meshchan_core/lib/src/recording/recording.dart)

## Discovery and selection

Scan explicitly with the Companion service filter. Start listening before asking
the backend to discover. Present a bounded list and coalesce repeated
advertisements by root-local peripheral identity within the scan generation.
Bind discovery events to that generation before native-to-Dart enqueue.
Use the advertised name and optional RSSI for display. A list at its candidate
limit may update existing rows and report that the list is full. Use a
10-second scan budget and a 64-candidate limit for the initial implementation.
An empty scan is a normal result with a retry action. Stop, timeout, Cancel, or
Quit retires discovery and waits for affirmative stopped state and observer
settlement. Late scan events cannot change the frozen list or enter a new scan.

| Scope | Identity and retirement |
| --- | --- |
| Runtime | One generation per root/worker binding. Retire on Quit or worker loss. A later binding has a new generation and no inherited selections. |
| Scan | Allocate a generation on each admitted Scan. Its events and candidates belong to that generation. Normal stop or the end of the scan window freezes latest results and preserves their validity. Starting an admitted new scan invalidates the previous list and selection, even if the new scan ends empty. |
| Selection | Mint a fresh opaque `BleTarget.selectionId` when the user explicitly selects a candidate from the latest list. It maps to the root's peripheral and scan generation. Changing or clearing the selection, changing away from BLE mode, losing the backend mapping, adapter off or permission loss, backend reset, new scan, or runtime retirement invalidates it. A known-null or unusable mapping requires a new Scan. Normal attempt close preserves the selection if its scope and mapping remain valid. |
| Attempt | Allocate a connection attempt ID on each open and a native generation before submitting native connect. Bind the callbacks and newly discovered GATT objects to that native generation. Retain the retired identity long enough to discard queued old events and finish its own cleanup. Cleanup with unknown ownership blocks a new attempt. |
| Write | Allocate a monotonically increasing operation ID within the attempt. It correlates only the native result of that write and is never reused within the attempt. |

Each Start captures an immutable target and options. Gate reservations prevent
a new scan or mode/selection changes while an admitted operation owns the
target. System invalidation during the operation ends it safely through the
old attempt's cleanup. The root rejects an unknown, expired, wrong-runtime,
or wrong-scan token before allocating a connection or initiating GATT. The
token is scoped to the current App session. It conveys neither a BLE MAC,
stable device identity, nor a persistent database key. After initialization,
Companion information comes from the protocol separately from the discovery
metadata. `ConnectionProfile` remains an operation preset.

## Backend and native configuration

Use the reviewed `bluetooth_low_energy` 6.2.1 baseline and a source-pinned,
project-controlled Darwin derivative for 2C.2. Keep the façade and platform
interface aligned at 6.2.1, and pin the Darwin archive/commit and an auditable
production patch or derivative revision. The private probe's path override is
an evidence input. 2C.2 must select a reproducible workspace dependency
resolution suitable for the App and CI, verify Dart/Swift channel agreement,
and record license, notices, modified source, and corresponding distribution
inputs. The dependency stays in the App host boundary.
[Pinned plugin source][ble-native] · [Versioned archive][ble-archive] ·
[Probe manifest](../../tool/ble_probe/pubspec.yaml.template) ·
[Probe lock](../../tool/ble_probe/pubspec.lock)

| Behavior | Reviewed 6.2.1 behavior and required disposition |
| --- | --- |
| Lazy manager | The 6.2.1 façade acquires the Dart manager on demand. Darwin registration creates host wrappers with lazy native central and peripheral managers. Preserve that behavior, defer the Dart constructor and its native initialization, and verify allocations in the actual signed App before Scan. |
| Discovery, write and notification state | Upstream provides discovery, per-write-type maximum, with-response write completion, and notification enable callbacks. Add a scan generation, stop evidence, actual notifying state, unsolicited state changes and service invalidation as needed. Lifecycle- or data-impacting callback errors must reach the owner and terminate the attempt. Darwin 6.2.1 does not support explicit `authorize()`, `requestMTU()`, or `mtuChanged`. |
| Notification source | The upstream value callback also handles reads, and its general Dart notification stream does not give the needed native generation, source and errors. The observation patch stamps the original event, tracks native peripheral/TX instance and generation, and emits separate structural receipts. Supply production provenance on the delivery path and propagate matching native errors, including errors without bytes. The observation patch alone does not provide the production error contract. |
| Pending connect/cancel | The lifecycle patch settles pending connect on disconnect, settles pending cancel on terminal connect failure, and handles a terminal callback that beats the queued cancel. Retain these semantics per attempt, with safe terminal settlement for discovery, notify, and write as well. A cancellation API return alone is insufficient. |
| TX binding | The lifecycle patch removes the blanket ban on reuse of a `CBCharacteristic` object across attempts. Discover and bind afresh after the native terminal fence, even when CoreBluetooth reuses object identity. Stamp events before native enqueue and verify terminal ordering and rebinding. [Apple disconnect callback][apple-disconnect] |
| Evidence and logging | Preserve source, instance, generation, error, and ordering checks on the production event path. The probe's second receipt channel, passive counters, fixture-specific lengths, and fixed observation window are instrumentation. Keep production logging allow-listed and free of identifiers, PIN, and bytes. Use independent structural proof in acceptance builds. |

[Observation patch](../../tool/ble_probe/darwin-observation.patch) ·
[Lifecycle patch](../../tool/ble_probe/darwin-lifecycle.patch) ·
[Pinned Darwin Dart wrapper][ble-dart] ·
[Probe boundary tests](../../tool/ble_probe/test/darwin_backend_test.dart.txt)

In 2C.2, add the App's `NSBluetoothAlwaysUsageDescription` and inspect the
effective built plist, entitlements, deployment support, plugin registration,
and signature. The current Release entitlements are empty and Debug/Profile
declare JIT and network server. Preserve the existing unsandboxed, local ad
hoc signing route. Inspect the built configuration before deciding if an
entitlement change is needed. Verify startup/registration does not allocate
either native manager, and check the compiled dependency for unsafe logging.
[Apple Bluetooth usage declaration][apple-usage] ·
[Local signing](../releases/phase-1e6-signing.md)

## GATT readiness and pairing

| GATT role | UUID | Required capability |
| --- | --- | --- |
| Nordic UART Service | `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` | Select the unambiguous Companion service instance. |
| Device RX, host to Companion | `6E400002-B5A3-F393-E0A9-E50E24DCCA9E` | Write with response for the reviewed ESP32 path. An additional Write Without Response property is compatible. |
| Device TX, Companion to host | `6E400003-B5A3-F393-E0A9-E50E24DCCA9E` | Notify, with native confirmation that this exact characteristic is notifying. The reviewed ESP32 supplies Read and a CCCD. Read is unnecessary for the App path. |

Check the active peripheral, connect, discover services and characteristics,
bind the unique matching instances, check RX capability and maximum, and
subscribe to TX. Announce open-ready only after confirmed notification enable
and write capability, with the listener and close control already installed.
Treat missing, ambiguous, or incompatible instances as a GATT failure. Validate
each incoming value against its native attempt, peripheral, service and TX
instance. Accept only successful subscribed notifications. Keep active reads
out of the receive path. A current-attempt notification failure, unexpected
loss of subscription, or service invalidation terminates the attempt.
[Pinned ESP32 service, security, and callbacks][esp32-ble]

`CompanionTransport.frames` is a single-subscription stream. Subscribe before
`open()`, consume continuously, and begin shutdown on pause or cancellation.
Open-ready means GATT only. `MeshCoreSession` performs `DEVICE_QUERY` and
`APP_START`, waits for the expected replies, and owns initialization and
response decoding. BLE uses the generic path and no USB startup synchronization,
USB completion queries, or extra startup delay by default.
[Transport interface](../../packages/meshcore_link/lib/src/transport/companion_transport.dart) ·
[Session implementation](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)

The firmware uses authenticated encryption, PIN and bonding. macOS owns the
system prompt and stored bond. The App may tell the user to respond to macOS
and offer Cancel. The PIN stays in the system flow, and the App leaves bond
management to macOS. Pairing may occur during subscription or protected I/O.
Confirmed notify enable alone
does not establish authenticated operation. Report prompt rejection or
authentication failure only when observed. An unclassified delay expires at
the earlier applicable request or initialization deadline. An App Cancel
starts close immediately while macOS handles its own prompt state.
The user can retry explicitly after confirmed release
and command disposition. Pairing does not renew either deadline. Evidence for
a successful first-time flow includes Session readiness.

A successful with-response write completes the local transport operation.
The Companion's matching command response indicates Companion-level disposition.
An RF exchange requires the expected application response or independent
peer observation. These are three separate observations. Cancel does not undo
bytes already submitted or an accepted RF send.

## Complete frame capacity

One GATT write or notification carries one complete **inner Companion frame**
of 1–176 bytes. USB/TCP markers and outer lengths are absent. The codec caps
channel data payload at 165 bytes. Send content is `5 + pathBytes + payloadBytes`,
with payload at most `min(165, 176 - 5 - pathBytes)`. The receive layout has
nine fixed bytes and up to 165 payload bytes, for 174 bytes. Structural lengths
outside the adapter range fail at the transport, while Session handles
command-specific decode and existing extension/unknown-opcode behavior.
[Serial content bound](../../packages/meshcore_link/lib/src/protocol/serial_framing.dart) ·
[Companion codec](../../packages/meshcore_link/lib/src/protocol/companion_messages.dart) ·
[Pinned firmware frame bound][meshcore-frame] · [Pinned channel handlers][meshcore-channel]

The negotiated ATT MTU, reported per-type maximum, a value that the Mac and
firmware can transfer in one logical write, and a complete notification are
different quantities. The ESP32 firmware requests 176 MTU. If 176 is negotiated,
a normal notification carries at most 173 bytes after ATT overhead. This may
affect the valid 174-byte receive. An API report of 512 for with-response
writes and short query/start results leave both directions unqualified.
ATT prepare/execute can deliver a single assembled value on the reviewed
ESP32 stack. Whether macOS and the actual firmware exercise that path remains
open. Multiple ordinary writes do not implement ATT long write. The reviewed
firmware consumes one value per write callback, and some other stacks can
produce notification chunks or partial retries. 2C does not split a write or
reassemble notifications without a proven framing contract.
[Capacity by layer](../architecture/companion-transport-baseline.md#capacity-by-layer) ·
[ESP32 prepare/execute source][esp32-long-write]

Enforce an outgoing ceiling of the smallest of 176, the current with-response
API maximum, and any smaller bound qualified for the supported configuration.
The early measurement harness may exercise still-unqualified lengths within
the codec and API bounds. The installed firmware and exact content evidence
determine the supported range.

2C.4 qualifies the real path before broad UI integration.

1. Record the Mac, firmware build and chip, GATT properties, pairing state,
   backend revision, per-type maximum, and negotiated MTU when observable.
   Keep the target and other enabled command interfaces exclusive and idle.
2. Use legal commands and known test content. Exercise actual
   with-response writes around the ordinary value boundary, including 173
   and 174 bytes if the MTU is 176, and the 176-byte inner maximum. A legal
   owned `APP_START` fixture can use its eight-byte prefix and a 168-byte
   UTF-8 application name, verified by an independent exact receipt at
   firmware command ingress. A short
   `SELF_INFO` alone cannot prove the trailing name arrived. A separate
   channel-send option uses a legal Direct path and payload combination
   verified against target settings. One candidate layout is 5 fixed bytes,
   6 encoded path bytes, and 165 payload bytes. Validate the selected route
   before choosing the fixture. A zero-hop or shorter legal fixture only proves
   its tested length. Collect native write result and corroborate complete
   command/payload content at the Companion or intended controlled peer.
   Record any firmware instrumentation separately and establish correspondence
   before applying that evidence to the unmodified supported target.
3. Independently produce known inbound channel payloads for a short control,
   164-byte payload (173-byte inner frame), and 165-byte payload (174-byte
   inner frame). Observe firmware/peer emission and drain through the Session
   inbox lease and `SYNC_NEXT` after the firmware's message-waiting hint.
   In 2C.4 compare expected content to actual native and root values on the
   real Mac. A fake bridge only proves synthetic forwarding. In 2C.9 repeat
   with the real worker and compare exact bytes and lengths across all layers.
   Count exactly one complete frame per notification.
   A broader inbound 176-byte claim needs its own legal response and evidence.
4. Prove an over-limit send is rejected before native write. Exercise invalid
   lengths, detectable malformed/truncated notifications, and queue failure
   with deterministic fixtures. A truncated channel receive whose declared
   payload length is preserved fails Session decoding. Missing expected
   responses fail the operation. Some other truncations can still decode as
   a shorter frame if the shape lacks an independent length or the header is
   also changed. Treat disagreement with external observations as a
   qualification failure. Never silently truncate, discard, or
   concatenate values to claim success.
5. If the measured path is limited, record exact direction, boundary and
   disposition. Only a defined, enforceable limited scope can be claimed.
   Otherwise keep that target's full-frame support unaccepted. Reject known
   oversized outgoing values before I/O, and keep the shared USB/TCP limit.

## Root and worker bridge

The bridge carries owned, sendable messages over generation-scoped endpoints.
Start preflight and its reply use `runtime`, the worker's gate lease,
Start ID and kind, and the preflight ID. They precede Session creation. All messages from Open
onward use `runtime` and the attempt ID allocated by Open. Every result
identifies its request, and every native-derived event identifies its bound
native generation. The root assigns that generation at open and returns it
in Ready or attempt failure/terminal diagnostics as applicable. A release
must correlate even if native connect was never submitted or Ready never arrived.

| Direction and message | Additional fields | Rule |
| --- | --- | --- |
| Worker ↔ root Start preflight | Selection token, absolute preflight deadline, opaque command-path key or safe rejection | Resolve against the existing discovery map without native I/O or resource acquisition. Discard expired replies and replies for retired runtimes, leases, or preflight IDs. The worker checks the command-path admission rules before creating a Session. |
| Worker → root preflight Commit | Matching preflight scope and worker acceptance instant | Record Commit in the ordered stream before Open. The acceptance instant must precede the Prepare cutoff. Later registration and Open use their own budgets. |
| Worker → root Open | Gate lease, request ID, preflight ID, selection token, preflight path key, absolute initialization deadline, evidence validity cutoff | Revalidate the matching preflight, token, path key, and lease. Consume the preflight when claiming the native attempt. Darwin binds both absolute cutoffs to the native attempt at create and checks them before native connection and GATT preparation. Cleanup is independent of these cutoffs. |
| Root → worker Ready / OpenFailed | Open request ID, native generation if allocated, safe failure, typed initialization expiry, or effective write ceiling | The root checks evidence before sending Ready, and the worker checks again before accepting it. Ready precedes frames on the data path. OpenFailed begins release or reports failure while an independent close remains possible. |
| Root → worker Frame | Native generation, frame sequence, owned bytes | One complete TX notification. It can arrive before a write result or without a write. |
| Worker → root FrameConsumed | Acknowledged sequence | Return credit after subscriber delivery or idempotent retirement. Queueing in a worker stream does not return credit. Credit is separate from Companion disposition. |
| Worker → root Write | Write ID, deadline and its Session timeout kind, owned bytes | At most one outstanding logical write. Check generation, time, length and capacity before native dispatch. Check command-path evidence before queuing the first write and again before native dispatch. Every Darwin method-channel write carries the same Session deadline in monotonic microseconds. The first also carries its evidence cutoff. Swift checks both before calling CoreBluetooth and records `notSubmitted` on expiry. |
| Root → worker WriteResult | Write ID, native generation, success, safe failure, or typed deadline expiry | Resolve only the matching outstanding write. |
| Root → worker Terminal | Native generation if allocated, safe reason, intentional shutdown identity when applicable | Stop ordinary I/O. On an unexpected remote disconnect, deliver the terminal stream signal ahead of related write-abort errors. Route intentional Quit teardown through the cancellation path below. |
| Worker → root Close | Close request ID, unresolved write ID and intentional shutdown identity when applicable | Idempotent attempt close, dispatchable independently of pending open/write or data credit. |
| Root → worker Release | Close request ID, native generation if allocated, released / failed / unknown, and native submission fact for the queried write ID | Released settles successful `close()`. A terminal failed result completes it with error. Unknown is provisional and keeps the actual close pending. Replay the latest fact for duplicate Close without another native cancel. |

Track pending preflight as device work under the current Start and gate
lease before sending the request. This lets Check Cancel, diagnostic Cancel,
and Stop address it while the root is silent. A healthy pending preflight
keeps offline and draft decision admission available.

The controller and worker use two phases for BLE Start. Prepare carries
the runtime generation, operation kind and Start ID, frozen target and
options, and originating Start deadline. Prepare can reserve the worker
lease and resolve the read-only root preflight. It cannot register a
recording, invoke a transport factory, create a Session, or send Open.
Use operator evidence already supplied for the captured selection. If more
evidence is needed, reject Prepare and allow an explicit retry. The worker
returns a prepared reply with the matching Start, lease, preflight ID, and
effective cutoff. That reply grants permission to send Commit and does
not report the Start as accepted.

The worker and root use the process monotonic clock in microseconds.
`DeadlineCompanionTransport` is the pure Dart Session capability for
absolute deadlines and semantic command disposition. It keeps the base
transport method signatures and existing USB/TCP timing intact.

The controller sends Commit only while the matching Prepare is current,
ordinary device admission is open, and the effective cutoff has not been
reached. It retires the Prepare timer when it sends Commit. The worker
accepts Commit once, before the same cutoff, after validating the
identifiers, checking cancellation, and rechecking its own ordinary
device admission. Both checks honor a draft decision, Pause, Stop, or
shutdown. The matching Prepare lease supplies the gate reservation for
this check. Commit acquires no second lease. Only worker acceptance
transfers the lease to the admitted operation.
It ends the worker's preflight timer and permits the existing Check or
recorded diagnostic flow, including the usual cancellation checkpoints
through registration and Open. The controller observes a sent Commit as a
side-effecting request using its existing unknown-outcome handling if the
Commit reply goes missing. A reply that confirms refusal before admission
instead reports a known Start failure.

On preflight timeout, refusal, Cancel, or Stop, the worker retires the
preflight and settles its device work and lease locally. It does this
without waiting for a root reply or native close because preflight owns no
native resources. Reply to Commit for a retired preflight with a correlated
refusal. A consumed approval cannot transfer the lease again.
If the host timer fires before Commit is sent, settle that Start as a
recoverable preflight timeout and ignore a late prepared reply. The
controller can request scoped retirement without waiting for root or
using a runtime-faulting request timer. It continues to observe the
worker's lease settlement and permits an explicit retry once the gate is
available. Prepare timeout neither faults the runtime nor establishes
lease release. If the worker's expiry reply arrives first, report the
same Start timeout. Local lease settlement leaves the usual Stop, Quit,
and independent runtime fault barriers intact.

An ordinary admission freeze retires uncommitted Prepare on each side.
The controller does this when it freezes local admission, before awaiting
the worker. The worker does it when it applies the freeze, settling any
Prepare lease locally without waiting for root. Ignore a late prepared
reply on the controller. If Commit is already in flight but the worker's
freeze takes effect first, return a correlated admission refusal before
any recording or connection work. The controller keeps observing a sent
Commit under the existing reply rules. If the worker accepted it before
the freeze, apply the existing policy for admitted work. Resuming
admission after a canceled draft decision or Pause requires a new explicit
Start for retired Prepare.
[Controller request handling](../../apps/meshchan_app/lib/runtime/controller.dart)

Use ordered delivery for Ready, frames, write results, and terminal events,
with monotonic per-direction sequence validation for ordered operation/data
traffic. Reserve bounded control delivery for close and peer loss even if the
data path has faulted. Preserve Open → Close dispatch order until the root
binds the attempt, or install a cancel tombstone before replying with
no-submission release when Close overtakes Open. It must fence any subsequent
Open with the same identity. Accept correlated closing receipts during runtime
retirement. Use a fixed initial credit of 16 frames (at most
`16 * 176` outstanding bytes, including values sent into the worker mailbox).
Stage valid pre-Ready frames after notification enable within the same allowance
and deliver them in order after Ready. A paused or canceled subscriber triggers
close and cannot block release.
When capacity is exhausted, fail the attempt visibly and close. A frame's
sequence is bridge delivery identity. Two real notifications can carry identical
bytes and both must be delivered. A current sequence gap, unexpected duplicate,
or inconsistent request/result identity faults the data path without replaying
the effect. Stale generations cannot mutate a new attempt, and old close
receipts cannot free a new lease. Byte views are copied to owned snapshots
before enqueue or transferred with exclusive ownership. Neither side mutates
or reuses the sender's buffer while a consumer can see it.

The worker retains the outstanding write ID until Session settles its
Companion response or the close submission fact is reconciled. The root
retains the matching native submission evidence past local write completion
and through close, including when root teardown starts before the worker's
Close arrives. For that write,
report `submitted` when the backend invoked the native write,
`notSubmitted` only when the attempt is fenced and the backend can prove it
never invoked the write, or `unknown` when neither is established. This fact
concerns native submission. Companion response matching stays with Session.

On either peer's loss, fail waiter futures/streams with a safe terminal reason,
stop accepting new work, and let every live owner close its own resources.
The root closes on worker loss, even without a Close message. Do not recover
the worker or resume business automatically. The 2A private bridge's
query/start whitelist, two-write/two-response limit, precomputed node-name
length, receipt-matching window, and `UsbSerialTarget` token wrapper are
probe-only. The production proxy uses a real `BleTarget`, and the Session
associates Companion replies and push handling independently of write IDs.
[Probe worker broker](../../tool/ble_probe/lib/src/worker_bridge.dart.txt) ·
[Probe worker proxy](../../tool/ble_probe/lib/src/worker_proxy.dart.txt)

## Deadlines and lifecycle

| Budget | Start and coverage | On expiry |
| --- | --- | --- |
| Scan, 10 seconds | From the admitted explicit Scan, including bridge/adapter readiness, permission and discovery. Release observation is separate. | Stop discovery, freeze valid rows if the adapter remains usable, and report the observed result. |
| BLE Start Prepare, 5 seconds initially | Worker-owned from taking the gate lease through accepting the matching controller Commit. Count bridge dwell and cap it at the originating Start deadline if sooner. Reject an already expired Prepare before dispatching root preflight. The Session deadline starts later. | The worker reports preflight timeout, retires the request, and settles the lease locally. The controller's Prepare timeout is also recoverable before Commit is sent. Check the absolute cutoff even if a timer is queued. |
| BLE Start Commit acknowledgment | The controller uses its existing request deadline starting when it sends Commit. This does not extend the worker's cutoff for accepting Commit or change Session budgets. | Preserve existing unknown-outcome handling when a sent Commit cannot be confirmed. |
| Connection, discovery and notify readiness | Use the remaining Session initialization budget. It begins at Session initialization before `open()` and includes bridge dwell, connect, preparation and notification confirmation. No phase resets it. | Report initialization expiry and begin close independently. An open result after expiry cannot mark the Session ready. |
| Session initialization, 15 seconds by default | Same budget through query/start and the Session ready transition, including any explicitly configured startup delay. Keep existing validated App options. | Session `initializationTimeout` and close. |
| Request/send, 5 seconds by default | From Session dispatch after its FIFO, including bridge wait, native write/result and expected Companion response. During initialization use the earlier cutoff, with the total initialization deadline taking precedence on a tie. Preserve existing explicit budgets and delayed-OK behavior where already applicable. | Report `requestTimeout` if that cutoff applies, or `initializationTimeout` if the total budget applies. Retire the write identity and begin close. |
| Bridge queues | Use the origin's absolute monotonic cutoff, including time on both sides of the port. Verify a comparable process-monotonic clock across isolates on the supported runtime and test clock races. A control close is separate from operation cutoffs. | Reject expired dispatch or results with the typed deadline outcome below. Report queue exhaustion before the deadline as a transport failure. |
| Diagnostic task | The existing task timer starts before Session connect. It can cut off initialization or requests and excludes registration and resource release. | Cancel and close under the existing task rules. |
| Release observation, 10 seconds initially | From first close or stop intent, including observer cleanup and native disconnect/terminal observation. Request TX disable if feasible, but begin disconnect without waiting for a stuck disable. Keep existing separate controller Quit deadline (30 seconds by default). | Report unknown when only observation expired. Keep the actual close pending and retain ownership isolation. A terminal cleanup failure enters quarantine. |

Today the transport methods take no deadline arguments, and Session treats
generic open, write, and frame-stream errors as transport failures. In 2C.5
provide a worker-local BLE handoff at the actual Session open and command
dispatch points. Supply the Session's absolute cutoff and timeout kind.
Preserve the existing methods and timing for USB/TCP callers.

The root starts close as soon as it rejects expired work and reports the
typed expiry against the matching open request or write ID. The worker also
checks the same cutoff before accepting bridge results. Session checks it
before accepting any associated reply, including a Companion `ERR`, as the
pending command's disposition, and again before committing command success
if it had to wait for the local write. An associated reply processed at or
after the cutoff produces the applicable timeout even if the native write
already completed and the timer callback has yet to run. A terminal event,
including a frame decode failure, also produces that timeout when observed
at or after the applicable cutoff, including during startup delay. Session
settles a still-current operation with the corresponding timeout whether
the typed expiry or the Session timer is observed first. Deliver that
outcome ahead of stream termination or aborted-I/O errors caused by the same expiry.
Treat later signals for the settled operation as stale while continuing to
observe cleanup. An earlier independent failure or explicit Cancel that
already settled the operation retains its outcome.

The `APP_START` write and reply complete that request. Initialization
commits only when Session transitions to ready. The BLE Session checks the
total initialization cutoff inside the guarded continuation immediately
before publishing ready. If the total cutoff has been reached, settle
`initializationTimeout` and close, even when both `APP_START` events were
accepted in time and the timer callback is still queued. Apply the same
total cutoff before dispatching the next initialization command from a
deferred continuation. A request that completed within its own budget
keeps that completion when only the total initialization budget expires.
[Session implementation](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)

| State | Entry and allowed transitions |
| --- | --- |
| Fresh | Unopened worker proxy. Close without dispatch is a local release. Once Open has been sent, await the root disposition. |
| Connecting | Root lease and native generation allocated before connect. Cancel or failure enters Closing. A successful current connect enters GATT preparation. |
| GATT preparation | Discover, bind and enable notification. Preparation success enters Open-ready. Any failure or timeout enters Closing. |
| Open-ready | Transport can deliver frames and accept one write at a time. Session may still be initializing. Cancel, terminal failure, invalidated service, peer loss or Quit enters Closing. |
| Closing | Freeze ordinary I/O. Cancel or fail pending operations, remove observers, and request native disconnect even while open or write remains pending. Close is idempotent and can finish without a functioning data lane. |
| Released | App-owned native connection is affirmatively terminal, in-flight operations settled/retired, attempt subscriptions removed, and ownership relinquished. Logical success/failure remains independent. |
| Release failed or unknown | Keep the relevant gate or root lease quarantined. Late successful connect for this attempt must be canceled and settled against the original identity. Late notifications and write results cannot restore readiness. A real late release can be recorded by the owner. It cannot clear unrelated faults or restore an abandoned runtime. |

A Close intent acknowledgment, a client timeout, loss of a bridge port, and
worker exit cannot substitute for root terminal evidence. Account separately
for logical outcome, pending native operations, scan/notify observers, the
App-local connection, Session/proxy and worker cleanup, and storage. Use a
native terminal callback or an equivalent generation-bound proof of no App
connection and no pending work, including a proven no-submission case.
macOS may retain a physical link for another client. Release is about resources
held for this App. [Apple connection cancellation][apple-cancel]

Normal Quit freezes admission and resolves the draft decision before
initiating BLE teardown. Save must settle. Discard proceeds to shutdown.
Cancel Quit preserves a running scan or already admitted attempt and
restores admission according to the normal coordinator policy. Prepare
retired by the freeze stays retired.

After shutdown intent, send worker Stop/Close, stop scanning, and fence queued
Opens, pending GATT preparation steps, and writes before native dispatch.
Darwin reserves the attempt's synchronous fence token before queuing connection
creation. The reservation does not acquire the peripheral. Stop uses that token
to block creation, preparation and writes queued on the Flutter platform thread.
Root deadline handling defers to the worker's Close once Stop sets the fence.
A native service discovery callback reports its result to Dart. The root must
check the preparation fence before requesting characteristic discovery.
For a live device operation, the worker records attempt-scoped cancellation before
asking root to tear down the connection. A direct host request for root
teardown can start after acknowledgment of that same cancellation intent.
Root and worker cleanup can then proceed in parallel. The root labels events
caused by that teardown with the shutdown identity. The proxy uses them to
settle cleanup without emitting an unexpected disconnect or a generic I/O
failure ahead of cancellation. Independently observed remote failure retains
its normal outcome. Worker loss still triggers independent root cleanup.

Keep control endpoints available until both sides settle. Require native
owner and bridge settlement, Session and observer cleanup, admitted saves and
SQLite owner release, then acknowledged shutdown and observed worker exit.
Use the existing Quit policy when release remains unconfirmed. Verify process
exit and reopen the owned SQLite fixture independently in acceptance.
[App Quit contract](../architecture/flutter-host.md#normal-quit-and-desktop-behavior)

A clean local release permits another explicit attempt with a valid selection
and a known quiescent, exclusive Companion command/inbox path. Keep other
command producers inactive during controlled use. A matching local generation
cannot determine which interface initiated a Companion reply or eliminate
queued device replies. A normal Check can proceed to another operation after
its expected replies have settled and release is confirmed under that exclusive
condition on the same verified endpoint. Cancel before native command
submission can proceed after release once there is affirmative evidence
of no submission. For a still-unresolved
write, `submitted`, `unknown`, or missing submission evidence all require
a command-path admission hold. The worker installs the hold before making
the released device gate available for a new Start. Scan and USB metadata
Refresh may run after release.

Key the hold by the root-resolved Companion command path, with a key that is
stable across discovery generations within the runtime. A new token for the
same Companion resolves to the same key. An ambiguous mapping cannot bypass
an existing hold.

Each command path starts unverified in a fresh runtime, including after a
normal Quit with confirmed local release. Before its first Session or native
connection, and whenever an unresolved-command hold needs to be lifted,
require independent evidence that prior work is settled and its replies
cannot reach the new Session, or qualify an isolated endpoint that excludes
prior work. Relaunch and rediscovery supply no evidence of either condition.

For the first controlled deployment, preflight may accept an explicit
operator confirmation that a documented, qualified device-side procedure
has just established this condition for the selected path. Qualification
must show how the procedure eliminates or isolates both pending work and
queued replies and how it excludes other command producers. A device-side
check for idle command processing and an empty reply queue, or a reset
verified to clear pending commands and queued replies, are candidates.
If no procedure or isolated endpoint can be qualified for the target, keep
Start blocked. Retain the verified condition for that path only while
exclusive ownership continues in the current runtime. A preliminary
admission check keeps any hold covered by time-limited evidence in place
so the native Open can carry the earliest required cutoff. The evidence
must remain valid through the first native write, including any startup
delay and bridge dwell after Ready. An unresolved BLE write advances its
own path's verification boundary at settlement. Clearing the hold cannot
make an observation from before that write valid for a later retry.

While holding the shared device gate, the worker invalidates BLE
verification before invoking a USB or TCP transport factory for Check or a
recorded diagnostic that could share the Companion command path. USB and TCP
targets lack a common device identity with BLE, so invalidate every
verified BLE path whose independence has not been established by qualified
deployment evidence. USB metadata-only Refresh and offline operations
leave verification intact. The shared gate serializes local attempts but
remote work can continue after release. Returning to an invalidated BLE
path requires fresh evidence of quiescence or reply isolation before
Session creation or native connection. For quiescence, require an
observation after the potentially shared wired operation has settled.
Keep any existing unresolved-command
hold until the evidence requirement is met.

Before queuing a BLE command for native submission, the worker marks
potentially shared USB and TCP destinations for that Companion unverified.
Apply this to initialization writes as well. A successful BLE reply settles
the BLE-side command, but an alternate interface may still have a mirrored
copy queued. Local release and successful BLE completion therefore preserve
the destination restriction. Affirmative proof that the attempt submitted
no writes can remove the restriction caused by that attempt while preserving
any earlier restriction.

Under the shared device gate, check both unresolved BLE holds and
destination verification for USB and TCP Starts. If the target may share
the affected command path, including when its independence is unknown,
require independent evidence that the earlier work and queued replies
cannot reach the selected endpoint. This check precedes recording
registration, either factory, and native connection. When admission depends
on time-limited evidence, recheck its earliest cutoff after wired Open and
before the first command is handed to the adapter. A qualified independent
target can proceed with its existing behavior and leaves the original
restrictions in place. Path-wide proof of quiescence can clear the hold
and destination restrictions it covers. Proof for one isolated endpoint
authorizes only that endpoint, and later BLE submissions invalidate any
earlier quiescence evidence for potentially shared destinations.
[Shared firmware command path](../architecture/companion-transport-baseline.md#pinned-firmware-differences)

The App holds admission within its current runtime. For controlled mixed
use across Quit or from another client, keep access to the potentially
shared USB or TCP command endpoint restricted until the same evidence is
available. Use a qualified deployment control that can withhold access
independently of App lifetime, such as keeping the other interface
unavailable to command clients. An App restart cannot clear remote work.
Withhold qualification for mixed use when that access cannot be controlled.
No cross-launch selection or admission state is saved. Automatic replay,
queue clearing, rediscovery, and business recovery remain outside 2C.

## App outcomes and data

Check ends after finite initialization and cleanup. Display the latest result
with its time, and project active, closing, and cleanup-unknown states
separately. A successful snapshot alone does not imply a live connection.
Reuse existing Check, diagnostic, recording, and Session error boundaries.
Use a small, transient, allow-listed BLE reason for actionable host guidance.

| Observation | Existing boundary and user-facing meaning |
| --- | --- |
| Empty result, permission denied, Bluetooth off or unavailable | Report discovery status locally. During an operation, adapter or authorization loss is a transport failure with cleanup. |
| Expired or missing selection | Block Start when known locally. A stale race detected at open is a safe admission/transport failure, with a request for fresh selection. |
| BLE command path or transport-switch destination unverified, or previous BLE command disposition unresolved on a potentially shared path | Block Start at admission. Explain the qualified procedure when one is available. Confirmation of local release is a separate fact. |
| Start preflight expires | Report a recoverable admission timeout if Commit was never sent or if the worker confirms refusal before admission. A new Start requires a new preflight after gate availability is observed. |
| Missing service/capability, system pairing or connect failure, write/notify failure, known capacity limit | Report transport failure plus safe, phase-specific guidance. |
| Session cutoff reached, observed by timer or matching bridge expiry | Preserve the applicable Session initialization or request timeout. Track actual close separately. |
| Value outside the frame boundary, corrupt bridge, malformed decoded response | Treat framing/bridge violations as terminal transport failures. Preserve Session protocol failure for decoder violations that reach it. |
| Unexpected disconnect | End the active stream as disconnected and complete pending operations accordingly. Preserve a safe reason and release result separately. |
| Cleanup failed or unknown | Project the existing cleanup failure and gate quarantine. Do not promote a successful operation result to a successful cleanup or save. |

Keep selection tokens, command-path keys, peripheral UUIDs, advertisement
and Companion names, PINs, and raw frames out of generic error strings,
generic logs and default safe exports. Display only locally necessary
metadata in explicit discovery or device information views. The existing
DEVICE_INFO decoder discards the PIN field. Reuse allow-listed History/export
projections and retain preset semantics, current SQLite schema, registration
order, and separate logical, cleanup, and save results.
[Device projections](../../apps/meshchan_app/lib/runtime/device_protocol.dart) ·
[Recording projection](../../packages/meshchan_core/lib/src/recording/projection.dart)

[flutter-channels]: https://docs.flutter.dev/platform-integration/platform-channels#channels-and-platform-threading
[ble-native]: https://github.com/yanshouwang/bluetooth_low_energy/blob/b97633b24405ace7dea0f0b30a08c0599aece19e/bluetooth_low_energy_darwin/darwin/bluetooth_low_energy_darwin/Sources/bluetooth_low_energy_darwin/CentralManagerImpl.swift
[ble-dart]: https://github.com/yanshouwang/bluetooth_low_energy/blob/b97633b24405ace7dea0f0b30a08c0599aece19e/bluetooth_low_energy_darwin/lib/src/central_manager_impl.dart
[ble-archive]: https://pub.dev/packages/bluetooth_low_energy_darwin/versions/6.2.1
[esp32-ble]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/esp32/SerialBLEInterface.cpp
[meshcore-frame]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/BaseSerialInterface.h
[meshcore-channel]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp
[esp32-long-write]: https://github.com/espressif/arduino-esp32/blob/5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2/libraries/BLE/src/BLECharacteristic.cpp#L228-L323
[apple-cancel]: https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/cancelperipheralconnection(_:)
[apple-disconnect]: https://developer.apple.com/documentation/corebluetooth/cbcentralmanagerdelegate/centralmanager(_:diddisconnectperipheral:error:)
[apple-usage]: https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription
