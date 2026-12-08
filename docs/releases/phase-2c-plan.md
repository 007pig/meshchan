# Phase 2C macOS App BLE development plan

Phase 2C adds explicit, finite BLE Companion access to the macOS App.
**2C.1 is complete.** The 2C.2 backend passed the signed App passive VM
check and the focused regressions for the native notification cutoff. See the
[2C.2 validation record](../validation/phase-2c2-ble-backend.md).
The 2C.4 root GATT implementation and software validation passed. The
174-byte inbound channel case failed on the tested stock Companion v1.19
target. [2C.4 disposition](../validation/phase-2c4-ble-gatt-transport.md#acceptance-disposition)
Use the [BLE transport contract](../protocol/ble-transport.md) for normative
behavior and the [2C.1 validation record](../validation/phase-2c1-ble-contract.md)
for source findings and evidence.

## Source starting point and scope

The shared Link package already exposes `BleTarget` and the synchronous
`CompanionTransportFactory`. The default factory builds fresh USB or TCP
transports and throws typed unsupported for BLE. The App accepts USB and TCP
targets in its runtime protocol, Device and diagnostics entry points. Check
and recorded diagnostics have independent worker factory entry points. Device
offers USB Refresh/explicit port selection and TCP Host/Port selection.
The [2C.2 backend](../validation/phase-2c2-ble-backend.md) provides the
production App root and Darwin primitives. The private 2A probe remains
historical integration evidence.
All three transports can share the finite Session and task model after the
BLE host and proxy are wired.
[Current App call paths](../architecture/companion-connections.md#macos-app) ·
[2B source delivery](phase-2b-delivery.md)

Carry forward the 2B USB/TCP source baseline. Selected openHop live flows,
loopback software checks, and App integration have separate evidence. Live
C12 and O1–O5, initial Finder LAN/TCC attribution, and
outstanding App deployment receipt qualifications remain at their recorded
status. They do not gate BLE implementation. The published Build 10 is the
earlier USB image.
[2B limits](phase-2b-delivery.md#deferred-and-unsupported-workflows) ·
[2B original plan reconciliation](../validation/phase-2b-original-plan-reconciliation.md)

| Stage | Scope |
| --- | --- |
| 2C | macOS App finite Scan and explicit selection, permission and system pairing, finite BLE Device Check and recorded Ping/Responder, History and safe export, basic Cancel, failures, disconnect, late callback isolation and normal Quit. Include the user's next explicit operation in the same process after confirmed release and known command disposition. |
| 2D | Saved connections, cross-launch selection restoration, unified connection configuration, and database migration. |
| 2E | Automatic reconnect, retry and backoff, in-flight switching, worker recovery, and broader recovery strategies. |
| 2F | Expanded hardware/firmware coverage and engineering distribution. |
| Outside required 2C scope | CLI BLE, BLE on other platforms, and long-form message transfer and discussion. Long-form work is Phase 3. |

The App keeps the current finite operation model. An explicit BLE selection
is session-local. `ConnectionProfile` continues to mean an operation preset.

## Fixed implementation steps

“Areas” refers to existing source areas and intended responsibilities.
Any new backend or bridge files are suggested within those areas.

| Step and state | Goal and prerequisites | Areas and deliverable | Acceptance and exclusions |
| --- | --- | --- | --- |
| 2C.1 · Complete | Audit the current tree, pinned sources and evidence. Starts from the 2B source handoff. | This plan, normative contract, source and validation record, and minimal indexes. | Final Markdown, source correspondence and scope checks. No product implementation or device operations. |
| 2C.2 · Passive VM gate and review regressions passed | Integrate the production backend, dependency provenance, native configuration, and lazy acquisition. Requires 2C.1. | App manifest and root lock, App macOS Runner/configuration, App-owned backend and controlled Darwin derivative. See the [2C.2 validation record](../validation/phase-2c2-ble-backend.md). | Signed Debug and Release confirmed zero manager allocations during passive startup and normal Quit in the VM. The Swift harness verifies that a fault or close stops successful notifications. Device workflow and directional capacity remain later gates. |
| 2C.3 · Software and passive VM checks passed | Implement bounded scan, list, token validity and explicit selection. Requires 2C.2 backend boundary and the 2C.1 scopes. | Production root owner, worker reservation, Device selection model, and scan shutdown. See the [2C.3 validation record](../validation/phase-2c3-ble-discovery.md). | The production-channel and Swift fixtures cover discovery, the owned process covers the scan portion of BLE-11, and signed Debug/Release pass the passive VM gate. Full controls and real adapter, TCC, and connection evidence have later gates. |
| 2C.4 · Implementation and software validation passed, 174-byte inbound failed | Deliver root connect/GATT/complete frame I/O with release and qualify the directional capacity early. Requires 2C.2 and a valid explicit token from 2C.3 or owned harness equivalent. | Production root link and isolated engineering harness using the controlled Darwin backend. [Validation record](../validation/phase-2c4-ble-gatt-transport.md) | The early harness covers the root and Session boundary for BLE-04. Stock v1.19 signing verified complete outbound commands through 176 bytes. Inbound delivered 173 complete bytes. The 174-byte fixture lost its final byte before the native receipt, so full BLE-07 qualification remains open. |
| 2C.5 · Bridge software and passive VM checks passed | Integrate broker/proxy, bootstrap, admission and both factory entry points. Requires 2C.1 for fake development, and 2C.2–2C.4 for formal integration. | App host, runtime protocol/controller/worker and bridge, shared factory delegation and Link-facing proxy. [Validation record](../validation/phase-2c5-ble-worker-bridge.md) | BLE Prepare and Commit, bounded preflight and command-path admission in both directions (BLE-09), release evidence, Session deadline handoff (BLE-10), peer-loss coverage with a fake, and USB/TCP factory regressions. No second Session or CLI backend. |
| 2C.6 · Software and passive signed VM checks passed | Wire Device BLE controls and finite Check. Requires 2C.3–2C.5. | Device model/view and Check projection, App VM and controlled scenarios. [Validation record](../validation/phase-2c6-ble-device-check.md) | Explicit Scan and selection, prompt Cancel, phase-specific guidance, timestamped observations, and affirmative close. Covers default command-path refusal and controlled Session initialization. |
| 2C.7 · Recorded diagnostics software checks passed | Wire BLE recorded Ping/Responder, History and safe export. Requires 2C.5, 2C.6 selection, and a declared 2C.4 capacity disposition. | Diagnostics captures the current typed selection and uses the existing worker, recording, and History/export paths. [Validation record](../validation/phase-2c7-ble-recorded-diagnostics.md) | Independent synthetic peer verified both directions. The normal worker without evidence declined before registration or connection. Owned SQLite and export verified registration-first construction, separate task/cleanup/save facts, and the redacted projection. |
| 2C.8 · Software and signed VM checks passed | Exercise cross-module exceptions and lifecycle. Requires 2C.3–2C.7 cleanup to exist where resources are acquired. | Deterministic native boundary/bridge/Session/runtime tests, worker-loss and SQLite process gates, and signed macOS VM flows. [Validation record](../validation/phase-2c8-ble-lifecycle.md) | Software evidence for BLE-08 through BLE-12 includes retained replies, cancellation and deadline order, missing releases, actual worker exit, and interrupted recovery. Formal App qualification with hardware remains with 2C.9. |
| 2C.9 · Complete under first positive Start waiver | Qualify the signed App on the controlled host Mac and named hardware. Requires 2C.4 measurements, 2C.6–2C.8, and fresh authorization/topology/build confirmation. | [Host acceptance and 2C.10 handoff](../validation/phase-2c9-ble-hardware-acceptance.md) · [Host receipt](../validation/phase-2c9-ble-host-receipt.json) · [Engineering receipt](../validation/phase-2c9-ble-engineering-link-receipt.json) | Ordinary Release found A, refused Check and recorded Start, and quit during active Scan with a clean independent SQLite check. Independent engineering sessions passed both short RF round trips, root GATT readiness, and receive-stage Cancel and Quit. The operator waived first positive Start for step completion. Pairing, ordinary connected diagnostics and recording, and full capacity remain unqualified. |
| 2C.10 · Source handoff complete | Integrate regression and reconcile BLE-01 through BLE-12 after the 2C.9 disposition. | [User support and 2D–2F handoff](phase-2c-delivery.md) · [Integration regression and acceptance ledger](../validation/phase-2c10-integration-regression.md) | Workspace, native, process, legacy SQLite, signed VM, and offline archive checks passed. Ordinary physical support covers discovery, selection, default refusal, and Quit during Scan. The first positive Start waiver and failed 174-byte inbound case remain in the ledger. |

2C.2 and fake-driven bridge development can proceed in parallel once this
contract is stable. Implement cleanup with each resource-acquiring step.
2C.8 exercises faults across those already integrated boundaries.

## Initial qualification target

| Evidence class | Initial baseline |
| --- | --- |
| Proposed support target | macOS arm64 with the signed Meshchan App, a controlled Heltec V4.3 (ESP32) with the official V4 Companion Bluetooth v1.18.0 build, and the reviewed Darwin backend lineage. Verify the actual installed build, Bluetooth state and relationship to the pinned source before a run. |
| Source-reviewed | MeshCore Companion v1.18.0 and the pinned Darwin 6.2.1 baseline define the candidate GATT and framing behavior. Exact site capacity, Apple prompt timing and connection lifecycle need observation. [Contract](../protocol/ble-transport.md) |
| Historical probe measurement | An observation-only probe passed paired short query/start and release in a fresh process. An earlier signed dual-patch worker probe passed one paired Check, normal Quit and independent SQLite reopen. Both have build-specific provenance and limits. [2C.1 evidence record](../validation/phase-2c1-ble-contract.md#inherited-evidence) |
| Early capacity checkpoint | Stock v1.19 delivered exact 33- and 173-byte inbound frames. The 174-byte fixture arrived as 173 bytes and the Session rejected the incomplete frame. Mac logs confirmed ATT MTU 176. The short GATT readback control passed and the 174-byte readback remains unverified. Stock `SIGN_DATA` verified 173-, 174-, and 176-byte outbound values, including their tails. [Inbound results](../validation/phase-2c4-ble-gatt-transport.md#stock-inbound-long-frame-retries) · [ATT follow-up](../validation/phase-2c4-ble-gatt-transport.md#negotiated-att-mtu-and-stock-tx-readback) · [Outbound verification](../validation/phase-2c4-ble-gatt-transport.md#stock-outbound-full-content-verification-with-sign_data) |
| Current product measurement | See the [2C.4 validation record](../validation/phase-2c4-ble-gatt-transport.md#signed-app-builds-and-passive-vm-run) for signed build configuration and passive startup, Device navigation, and Quit. Active product BLE measurements remain open. |
| Required measurements | Early full-frame boundaries, actual first/system pairing and known-bond reuse, connect/write/notify cancellation or disconnect, follow-on attempts, and precise application round trips. |

For RF, use a separate controlled radio and peer process with independent
peer-side observations. The recorded [openHop and independent radio setup](../releases/phase-2b-delivery.md#controlled-deployment-qualification)
is a candidate. Confirm topology, both firmware builds, channel and route,
readiness, authorization, exclusive command ownership and known quiescence
before real use. Continue to separate acceptance of a local command, peer
content, and the window/route in which RF occurred.

## Acceptance matrix

Rows remain open until all owning steps have their required evidence.
“Fake” includes deterministic boundary,
bridge, Session, or runtime tests as indicated. Hardware-free macOS GUI work
uses the [project VM workflow](../macos-vm-gui-testing.md). Ordinary App
support claims require host tests through the signed product with real
Bluetooth. The 2C.4 and 2C.9 engineering results apply to the measured
transport paths and fixtures. The 2C.9 waiver closes the step while first
positive Start remains unverified. Hardware work requires its own authorized run.

| ID | Scenario and layer | Prerequisite | Pass criterion and required evidence | Owner | Current status and limit |
| --- | --- | --- | --- | --- | --- |
| BLE-01 | Offline start, Device mode selection, explicit Scan. Fake/VM and signed real Mac App. | Fresh App start, controlled Bluetooth and permission state. | Observe zero native central/peripheral allocations or Bluetooth requests at startup, Device open and mode switch. Record first allocations and discovery/permission only after explicit Scan. | 2C.2–2C.3, 2C.6, 2C.9 | [2C.6 signed VM checks](../validation/phase-2c6-ble-device-check.md#signed-macos-vm) and the [2C.9 ordinary Release host run](../validation/phase-2c9-ble-hardware-acceptance.md#acceptance-matrix) confirmed zero passive central/peripheral allocations. The host recorded the signed App’s Bluetooth permission request after explicit Scan and the resulting grant. |
| BLE-02 | Scan, Stop/deadline, no device, repeat adverts, denied permission, Bluetooth off, stale selection. Fake/VM and real adapter states. | Distinct scan generations and known input/state. | Evidence of native stop/observer release, frozen or empty list, one row per repeated device, safe denial/off feedback and zero connect calls for stale tokens. A normal stop leaves latest valid selection usable. | 2C.3, 2C.6, 2C.9 | The [2C.9 host matrix](../validation/phase-2c9-ble-hardware-acceptance.md#acceptance-matrix) records discovery and timeout, explicit native Stop, and selection clearing and reselection. Denied consent, Bluetooth off, deliberate absence, repeated callback delivery, and the 64-row cap remain unverified on hardware. [2C.3 software discovery checks](../validation/phase-2c3-ble-discovery.md#software-validation) cover the controlled cases. |
| BLE-03 | System first pair, saved bond reuse, prompt cancellation or timeout. Fake timing plus signed real App. | Controlled unpaired and paired states, authorized instructions and known PIN at operator. | Successful unpaired setup reaches Session ready, subsequent use reuses the known bond. Capture bounded, actionable Cancel/failure/timeout and native release. Record which system events actually occurred without recording PIN. | 2C.4, 2C.6, 2C.8–2C.9 | [2C.6](../validation/phase-2c6-ble-device-check.md) exercises held GATT setup, cancellation, explicit authentication errors, ordinary deadlines, and release with a controlled backend. First pair, bond reuse, and system-prompt interaction remain open. |
| BLE-04 | Finite Device Check across GATT, Session and release. Boundary fake and real App. | Valid token, known idle target and compatible GATT. | Readiness follows matching connected/discovered/subscribed evidence. Actual query/start reaches Session ready, Check projects result and timestamp, close settles both sides, and no inbox read/recording occurs. Capture ordered phase and release receipts. | 2C.4, 2C.6, 2C.9 | [2C.6](../validation/phase-2c6-ble-device-check.md) passed the controlled Device model → worker → root BLE → Session Check. The [2C.9 engineering run](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) confirmed root GATT and Session readiness and release on A. The ordinary Device Check produced the expected refusal. |
| BLE-05 | App initiates recorded Ping. Task fake and real BLE/RF. | Exclusive BLE traffic, separate ready RF peer, unique transaction and payload. | Peer sees exact Ping ID and content and sends the expected Pong, and App verifies that Pong and saves the task. Record native/Session, independent peer and logical/save/cleanup evidence. | 2C.7, 2C.9 | 2C.7 verified exact Ping/Pong and saved RTT in software. The [2C.9 engineering run](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) passed A Ping → B Pong over RF with exact content and a 2.190 s RTT. Ordinary App recorded RF remains unverified. |
| BLE-06 | App responds to peer-initiated Ping. Task fake and real BLE/RF. | App Responder ready, separate peer, matching channel and unique fixture. | App receives exact Ping, responds with matching Pong and saves result. Independent peer receives and verifies exact reply and content. Capture evidence and resource release. | 2C.7, 2C.9 | 2C.7 verified Responder and saved the locally confirmed response in software. The [2C.9 engineering run](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) passed B Ping → A Pong over RF with exact content and a 3.072 s RTT. Ordinary App recorded RF remains unverified. |
| BLE-07 | Full frames, boundary cases and bad input. Boundary fake, early real target, formal App repeat. | Legal, exact known test frames, controlled route/stimulus and identified firmware. | Match complete host writes to exact Companion ingress or independently corroborated full command content. Compare firmware notification content to native/root in the real harness and to native/root/worker in the formal App, including 176-byte legal write and 174-byte maximum channel receive. Pre-I/O rejection above effective send limit and explicit structural failure. Record directional limits and exact comparison. | 2C.4 checkpoint, 2C.5 bridge, 2C.9 | The 2C.4 stock v1.19 checkpoint verified 176-byte outbound content with `SIGN_DATA` and 173-byte complete inbound channel delivery. The 174-byte channel case failed. TX readback at that length, the worker bridge, and the signed App repeat remain open. [2C.4 disposition](../validation/phase-2c4-ble-gatt-transport.md#acceptance-disposition) |
| BLE-08 | Cancel during connect, subscription, write and receive wait, plus connect failure after selection and controlled disconnect. Deterministic at every stage, real when safely controllable. | Held fake phase or independently reproducible real phase and owned device. | Acknowledge intent promptly, no new work, settle all owners, deny false readiness, distinguish remote disconnect and canceled/indeterminate command, close independent of blockage. Capture phase and actual release. | 2C.4–2C.8, 2C.9 | [2C.8 software evidence](../validation/phase-2c8-ble-lifecycle.md) covers held phases and ordered disconnect. The [2C.9 engineering run](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) passed receive-stage Cancel on A with confirmed release. Other physical stages, remote disconnect and ordinary connected Cancel remain unverified. |
| BLE-09 | Check → Check, Check → Diagnostic, and Cancel → explicit next operation in one process. Admission across reselection, transport changes in both directions, and relaunch. Fake/VM and real App for follow-on and controlled admission. | Valid fresh selection and confirmed local release. Model unresolved work and retained copies of successful replies. Control preflight timing and cancellation. | Normal follow-on succeeds with a fresh attempt. Missing or canceled preflight releases the lease. Reselection, relaunch, and transport changes cannot bypass admission. Qualify first-Start and any mixed-use admission procedure by observing prior work and reply exclusion independently on the named target. | 2C.5–2C.9 | Owned peer queues retained replies through reselection, transport changes, and normal Quit/relaunch. Stale approval and expired or absent evidence refused before device or storage work. Explicit follow-on passed with matching fresh evidence. Production deployment qualification remains open. [2C.8 evidence](../validation/phase-2c8-ble-lifecycle.md) |
| BLE-10 | Late connect/notify/write, early response, deadline races, duplicate/gap, service invalidation, missing release, worker loss. Boundary/bridge/runtime fakes. | Forced order, controllable clock, old generation, full mailbox or withheld terminal evidence. | Early valid responses survive while Session waits for write completion. Independent identical notifications survive, and stale callbacks never finish new work. Both deadline event orders preserve the applicable Session timeout. Corruption or frame-credit exhaustion faults visibly and starts close within the queue bound. Worker loss starts native cleanup, and uncertain ownership retains quarantine. Capture order, counters, close and gate state. | 2C.2, 2C.4–2C.5, 2C.8 | Deterministic bridge/Session expiry orders, current and retired messages, 16-frame credits, release quarantine, and actual worker loss passed in software. [2C.8 evidence](../validation/phase-2c8-ble-lifecycle.md) |
| BLE-11 | Normal Quit during Prepare, Scan, and active connection, actual worker exit, independent SQLite reopen. Process/VM fake and signed real host. | Owned data directory, pending or admitted work, separately observable owners. | Draft decision freezes new admission, including Commit. Real Quit stops Scan/connection. Successful Quit completes native and runtime/storage release, observes worker and App process exit, then a different process opens and checks expected SQLite state. Missing release refuses successful Quit. Capture exit and reopen receipts. | 2C.3–2C.6, 2C.8–2C.9 | The [2C.9 host matrix](../validation/phase-2c9-ble-hardware-acceptance.md#acceptance-matrix) confirms ordinary Release Quit during Scan, worker and process exit, and independent SQLite reopen. The engineering App separately confirmed connected receive-stage Quit and BLE release. Ordinary connected Quit and the live Prepare/dirty-draft decision remain unverified. [2C.8 software and VM evidence](../validation/phase-2c8-ble-lifecycle.md) |
| BLE-12 | History, safe export, and USB/TCP/offline regression. Workspace tests, VM GUI/process, eligible recorded real App results. | Known fixture and affected existing regressions selected. | Verify logical/cleanup/save projections and owned SQLite, ensure safe export omits transport identifiers, names, PIN and frames, and exercise USB/TCP and offline entry points using appropriate fixtures. Capture exact build/test results and limited host evidence. | 2C.7–2C.10 | Persisted fault/cancel facts and safe bounded export passed alongside USB/TCP/offline regression. Eligible physical recordings remain open. [2C.8 evidence](../validation/phase-2c8-ble-lifecycle.md) |

### Deterministic follow-on and deadline cases

- **BLE-09, unresolved command.** Have the fake Companion hold the first
  attempt's reply after it accepts a command. Expire or cancel the operation,
  then confirm local release. Let a fresh Scan and selection rediscover the
  same Companion while the reply is still queued. Configure the fake to
  deliver that reply on the next connection with the new native generation if
  admitted. Verify the second Start is blocked before Session or native
  connection dispatch. Provide independent evidence of command disposition and
  quiescence or a proven isolated endpoint, then verify an explicit Start
  succeeds with its own reply. Capture device identity, admission, and dispatch
  facts in the fixture. [Command disposition and release](../protocol/ble-transport.md#deadlines-and-lifecycle)
- **BLE-09, relaunch and preflight scope.** Repeat with a normal Quit after
  local release. Start a fresh runtime and reselect the same fake Companion
  with its reply still queued. Replay a preflight reply from the retired
  runtime and, separately, one from an expired lease in the fresh runtime.
  Verify neither can authorize a Start. Withhold device-side evidence and
  verify the fresh Start is blocked before Session creation and native
  connection dispatch. Supply qualified quiescence or isolation evidence,
  then verify that fresh preflight authorizes an explicit Start and that
  only its own reply settles the command.
- **BLE-09, silent or late preflight.** For Check and recorded diagnostics,
  hold the root reply past the worker cutoff or retire it through Cancel
  or Stop. Verify local lease settlement without root acknowledgment,
  and zero recording registration, factory calls, or Open requests.
  Deliver the old approval after retirement and during a successor
  preflight. Verify it cannot settle the successor or start work.
  Check that an approval at the cutoff loses even if the timer callback
  is queued, and that an earlier Start deadline caps the preflight wait.
- **BLE-09, controller Start deadline.** Cap the worker cutoff at the host
  deadline. Deliver the worker's expiry reply before the controller timer
  in one run and after it in another. In both, assert a recoverable Start
  timeout, no Commit or device side effects, and correct worker lease
  settlement. Try another explicit Start after the controller observes
  gate availability and prove it can succeed. Also delay a prepared reply
  past the host cutoff and verify no Commit is sent. A timely prepared
  reply and Commit transfer the same lease. Deliver Commit at or after the
  cutoff to verify the controller receives a correlated refusal. Withhold
  the reply to a timely sent Commit to verify that unknown-outcome handling
  remains in force.
- **BLE-09, submission boundary.** Cancel the same ready command at two
  checkpoints. Hold it in the bridge queue before the native call, then
  repeat with the native call issued and the reply withheld. Confirm local
  release in both cases. Verify correlated `notSubmitted` permits a fresh
  Start on the otherwise quiescent path. Verify `submitted` or missing
  submission evidence holds admission after reselection.
- **BLE-09, shared path through USB or TCP.** Establish BLE verification
  and release the attempt. In the same runtime, start a USB or TCP operation
  and leave a reply pending after local release. Verify that a new BLE Scan
  and selection leave Start blocked before Session creation or connection
  until fresh quiescence or isolation evidence is available. Cover USB and
  TCP, Check and recorded diagnostics, and targets with a known shared path
  or unknown identity. Verify that USB metadata Refresh alone preserves
  verification.
- **BLE-09, USB or TCP after unresolved BLE.** Submit a BLE command and cancel
  or expire it with a reply still pending. Confirm local release. Attempt
  USB and TCP Starts through Check and recorded diagnostics, with known
  shared and unknown target identities. Verify refusal before recording
  registration or either factory runs. While the reply remains pending, run
  a qualified independent target and verify that the original hold remains.
  Supply independent evidence for the held path, then verify an explicit
  Start on it receives only its own reply. If mixed use across Quit or
  another client is claimed, verify the deployment's external access
  control while the old reply is pending.
- **BLE-09, USB or TCP after successful BLE.** Complete a BLE Check and
  confirm local release while the fake firmware retains a mirrored
  `DEVICE_INFO` or `SELF_INFO` on the next endpoint. Verify the USB or TCP
  Start remains blocked before either factory runs even though no BLE
  command is unresolved. Supply evidence for the selected destination and
  verify the explicit Start initializes with its own replies. Repeat BLE
  work and verify the earlier destination evidence cannot authorize
  another switch.
- **BLE-10, deadline ordering.** For pending open and pending write, deliver
  bridge expiry before the Session timer in one fixture and after it in
  another. During initialization, cover both the shorter request deadline and
  the total initialization cutoff, including a tie. Inject a late success and
  the generic fallout from close. Assert one correctly classified timeout, no
  late readiness or command success, and independent cleanup settlement.
  With the native write already complete, deliver an associated Companion
  `ERR` after the cutoff but before the timer callback. Verify the same
  timeout outcome as when the timer runs first.
  Complete the final `APP_START` write and reply before the total cutoff,
  then run the ready continuation at or after it while holding the timer
  callback. Verify `initializationTimeout`, no ready transition, and actual
  cleanup settlement. In a separate fixture cross the same cutoff before
  the `DEVICE_QUERY` continuation and verify that `APP_START` is never
  dispatched. Use an on-time continuation as the success control.
  [Deadline contract](../protocol/ble-transport.md#deadlines-and-lifecycle)

### Deterministic Quit case

- **BLE-09 / BLE-11, draft decision before BLE Commit.** Begin Quit with a
  dirty draft while Check or a recorded diagnostic is in Prepare. Deliver
  the prepared reply after host admission freezes and while the prompt is
  open. Verify the controller sends no Commit. In a separate worker case,
  deliver Commit after the worker applies the freeze and verify a correlated
  refusal. In both cases verify local lease settlement and zero recording
  registrations, factory calls, or Open requests. Cancel Quit and confirm
  the old Prepare stays retired and a new explicit Start can succeed after
  normal resume. Use an attempt that committed before the freeze as the
  control for already admitted work.
- **BLE-11, draft veto and teardown order.** During an active Scan or recorded
  diagnostic, cancel the dirty-draft Quit decision and verify no BLE stop or
  teardown is dispatched. With Quit confirmed and any Save settled, hold
  worker logical completion and deliver the intentional root disconnect and
  any write-abort result immediately after the worker records cancellation
  intent. Assert that the diagnostic result is canceled, cleanup settles
  separately, and normal Quit still waits for actual worker exit. In a separate
  fixture, deliver an independent remote disconnect before cancellation and
  verify the existing failure classification.
  [Quit and release contract](../protocol/ble-transport.md#deadlines-and-lifecycle)
