# Phase 2F cumulative acceptance

[Plan and dependencies](../releases/phase-2f-plan.md) · [Inventory](#inventory) ·
[BLE](#ble-cases) · [Configuration and recovery](#configuration-and-recovery) ·
[Deployment](#external-deployment) · [Candidate](#candidate-and-radio-trials)

## Reading and extending the record

PASS covers only a measured expectation. FAIL retains a contrary result.
NOT_RUN means no execution. UNVERIFIED means evidence is insufficient.
Read historical observations separately from 2F results and eligibility.
A dated skip or waiver stays with its batch. A blocked row retains its
execution status until the stated condition is met. Use unknown for missing
facts or counts, N/A for inapplicable fields and 0 only for demonstrated absence.
This inventory used system metadata only. No device trials ran.

Keep parent IDs and append one execution per branch and attempt. Inherit
the linked batch's environment, entry, product and evidence unless overridden.
For aggregated software passes retain individual test names and exceptions in
the linked source. Split rows on different outcomes. Never overwrite an earlier
failure, interrupted run or unmeasured side effect.

| Case and attempt | UTC, environment, operator and scope | Commit, patch, build, signer, binary and DMG SHA-256 | Starting facts, trigger and independent observations | Result, limitations, receipt and next owner |
| --- | --- | --- | --- | --- |
| 2F/INV.1 | 2026-12-31 07:55–07:59 UTC, H1, automated read-only review ENV-F1 | Clean master at f6fc4f185bbb069f346f522eb19e479dd00c9d91 before documentation, build/signature/image N/A | OS and device metadata below, no current operator confirmation, no device sessions, test submissions or RF budget used | PASS for local facts only. Device readiness UNVERIFIED. Recheck before use in 2F.2 and at each new window. |

For every operation capture independent counts for Open, native connects,
commands, inbox reads, registrations, History delta, local writes, Companion
acknowledgments, application submissions, retries and per-radio transmissions.
Record the actual run ID privately and use a correlated alias here. Separate
the original result, local cleanup, remote disposition and storage commit.
For Check and pre-registration rejection expect no new row. For each registered
attempt including cancellation, failure or unknown outcome require exactly one
row under the original ID. Compare History, single-page redacted export and
independent SQLite read after normal exit. Keep an unresolved save open until
reconciled. No automatic replay, bystander traffic, secret export or duplicate row.

Document checks used `/opt/homebrew/bin/python3` (Homebrew Python 3.15.3)
for UTF-8, table widths, relative links and anchors, case sets and source
symbols. Check new files individually with Git whitespace checks as well
as reviewing tracked, staged and untracked paths.

### Inbox accounting

For each receiver and attempt, record the following separately at the stop
boundary and after settlement. Use N/A for fields outside the operation
and unknown for missing observations. See the [reception contract](../protocol/companion-session.md#explicit-bounded-reception-1b4)
and [recorded fields](../../packages/meshchan_core/lib/src/recording/projection.dart).

| Measure | Evidence and interpretation |
| --- | --- |
| `maxEntries` | Resolved limit on published entries. Verify the authorized device consumption limit separately. |
| `dispatchedReads`, `completedReads` | Count automatic reads dispatched and those settled, including failures. Exclude withdrawn reservations. Trace manual reads separately. |
| `publishedEntries`, `processedEntries` | Count entries added to the stream and entries processed by the diagnostic task separately. Neither counts device removals. |
| Device entries consumed | Correlate each consuming command and reply with independent device or service evidence of removal, empty response or unresolved disposition. Retain counts and aliases only. |

For Stop, Cancel, Quit, deadline, entry limit or disconnect, mark when
reception actually stopped. Verify no new automatic read dispatched after
that point. Follow each in-flight read through local settlement and remote
disposition, including any consumption after stop. A [late reply](../../packages/meshcore_link/test/meshcore_reception_test.dart)
can complete a read with zero published entries. Zero processing or sends
also cannot establish zero consumption. If consumption remains unknown,
keep the affected claim UNVERIFIED and block dependent reuse. Record any
confirmed excess as FAIL. Never drain or reread to reconstruct a count.

## Inventory

All current observations share INV.1 and private reference ENV-F1. Historical
columns name **roles**, with no assumed continuity of boards or authorizations.
The last column assigns the earliest verification. Repeat it on any change.

| ID | Source and past or proposed scope | Direct observation and limit | Next evidence |
| --- | --- | --- | --- |
| H1 | Local sw_vers, uname and sysctl | PASS for Mac14,6, virtualization flag 0, macOS 27.3.1 (26C91), arm64. System Profiler controller state on after an inconclusive sandbox read. | 2F.4 recheck switch and OS before Scan. |
| A1 | [Ordinary entry](../../apps/meshchan_app/lib/main.dart) and [bundle setting](../../apps/meshchan_app/macos/Runner/Configs/AppInfo.xcconfig) | PASS for source identity org.meshchan.meshchan only. Installed binary, current attributable Bluetooth permission, first prompt, pairing and retained bond each unknown. | 2F.4 record signer, hash, permission baseline, prompt and separate device state before each branch. |
| G1 | [Existing macOS guest](phase-2e10-guest.md#build-and-evidence), prior 27.2.1 | VM configuration present. Current boot, version and availability unknown. | 2F.7 check guest readiness for hardware-free GUI only. |
| B1 | [2C.9 stock audit](phase-2c9-ble-hardware-acceptance.md#stock-v119-observation-limits) and [samples](phase-2c9-ble-hardware-acceptance.md#december-7-bench-preparation), Heltec V4.3 OLED, official v1.19.0 OLED BLE target | Operator history and installer hash, 176-byte descriptor and four 64-byte code samples matched then. Engineering protocol 14. Current board, reported version, running image, BLE, optional Wi-Fi TCP, USB command support, clients and bond unknown. | 2F.2 bind board to active partition and interfaces using the [qualification checklist](../releases/phase-2f-plan.md#first-qualification). |
| P1, P2 | H1 device directory and USB registry | Two usbmodem callout nodes, USB JTAG/serial debug product visible. Node mapping, physical count behind nodes, owners and Companion availability unknown. | 2F.6 correlate registry parents with operator board labels and firmware before any authorized USB selection. |
| U1 | [2D/USB-08](phase-2d9-integration-regression.md#host-acceptance), Heltec V4.3 OLED Companion USB reported v1.19.0-a292187 | Current board, port, image and enabled services unknown. Same board reflashed and separate boards both possible. | 2F.6 compare physical labels and deployment history with B1, verify actual USB service and owner. |
| B2 | [Original Heltec official v1.18.0 BLE target](../protocol/ble-transport.md#owners-and-admission) | Hardware, compatible running BLE image and availability unknown. A USB package cannot qualify BLE. | 2F.6 require board and variant match, then repeat B1 cases separately or exclude v1.18 support. |
| B3 | [Expansion](../releases/phase-2f-plan.md#work-sequence) | Second model, availability, firmware and interfaces unknown. | 2F.6 identify a distinct board type and supported BLE build, repeat B1 cases or omit cross-board claims. |
| T1 | [Board TCP possibility](phase-2c9-ble-hardware-acceptance.md#first-start-decision) | Historically reported enabled. Live listener, board image, sharing with B1, current client, other writers and inbox users unknown. | 2F.2 obtain owner inventory without dialing. Treat as shared until isolated. |
| O1-peer | [2B deployment](phase-2b5-tcp-deployment.md#current-deployment-metadata) | Historical Repeater 1.1.5.dev231, Core 1.1.4.dev9, one Companion service. Current versions, listener, client, alternate command paths and inbox users unknown. | 2F.6 obtain authorized service inventory and exclusive window independently of T1. |

The [November 23 USB report](phase-2c4-ble-gatt-transport.md#operator-reported-v119-firmware)
identified v1.18.0-81dbae5. The December BLE installer and December 17
USB report refer to different observations. Preserve all three even when
the display label matches. A download hash identifies the package, samples
identify only the bytes read, and a device version string identifies its
report. For running-image attribution require a current board-bound record
of the active image and boot selection. Current physical trials for every
inventory target are NOT_RUN.

### Physical mapping and authority

| Endpoint | Historical mapping and source | Present transmitter, independence and budget | Required before use |
| --- | --- | --- | --- |
| B1, possibly T1 | [CE](phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) used one Heltec side | Radio R-B, mapping and allowance/unit unknown | Identify physical transmitter and shared dispatcher. Never count board TCP as a second end without proof. |
| U1 | [D25 counterpart](phase-2b5-tcp-deployment.md#counterpart-preflight) used a USB board with an earlier image | R-U, relation to R-B and allowance/unit unknown | Independently confirm board, radio and test inbox. |
| O1-peer local | [D25 Fabric](phase-2b5-tcp-deployment.md#current-deployment-metadata) local modem | R-L presence, firmware, use and allowance/unit unknown | Verify modem-to-radio binding and counters. |
| O1-peer link | Same Fabric, second modem | R-K presence, firmware, use and allowance/unit unknown | Verify second mapping, counters and forwarding cost separately. |

Historical bridge settings included origin_tx all and repeat_on_ingress true.
CE used zero-hop Direct, slots 1 and 3, 869.618 MHz, 62.5 kHz, SF8, CR8.
Current Fabric mode, both flags, route, channels and RF settings are unknown.
Two modems within one peer count as one endpoint. For each round trip
verify two independent working ends and matching nonsecret radio and route
settings before starting either side.

Before **any** physical trial that can consume inbox entries or transmit,
record a designated operator, start/end, time zone and approved stop rules
(all unknown). For consuming operations require exclusive test inboxes and
an authorized entry limit per invocation (both unknown). Before starting,
verify the worst-case consumption, including in-flight work, fits that
allowance under the [inbox accounting rules](#inbox-accounting). For possible RF
reserve the worst case against approved caps and units per transmitter
(unknown), including forwarding. Without RF authority, proceed only with
independent evidence that the fixture prevents transmission throughout
the trial. An initially empty inbox cannot establish this. Count each actual transmission
separately from submissions and reserved maxima. Stop on lost observation,
unexpected traffic, ambiguous send, failure, lost exclusivity, uncertain
release, expiry or insufficient remaining margin. No carryover from D25 or CE.

## BLE cases

The [2C.10 source ledger](phase-2c10-integration-regression.md#ble-01-through-ble-12-acceptance-ledger)
defines the 18 parent IDs below. Suffixes separate independently reportable
branches. Receipt codes in the history column link through this index.
All four batches used local builds (DMG N/A). Hardware labels here refer to
historical counterparts only. The [delivery identities](../releases/phase-2c-delivery.md#build-identities-and-evidence)
distinguish even the builds with identical display versions.

| Batch and original evidence | Execution environment and inputs | Evidence boundary |
| --- | --- | --- |
| C4 [capacity](phase-2c4-ble-gatt-transport.md#acceptance-disposition) | 2026-12-04, arm64 Mac 27.2.1 (26B131), reported Heltec V4.3 OLED stock v1.19 BLE, openHop peer. [Base](phase-2c4-ble-gatt-transport.md#source-baseline) `0826ccfd640a5b4a460953a21a1ffccd646bcb4d` plus staged engineering changes. | [Ad hoc capacity bundle](phase-2c4-ble-gatt-transport.md#signed-engineering-bundle), revised signed stock observer, separate signing harness and TX probe. Individual identities where available follow the linked observations. Exact unreported revisions and signatures unknown. No blanket attribution to the initial bundle. |
| C9 [ordinary receipt](phase-2c9-ble-host-receipt.json) and [host matrix](phase-2c9-ble-hardware-acceptance.md#acceptance-matrix) | 2026-12-06 UTC, same OS and architecture, matching advertisement for operator-selected Heltec, reported stock Companion v1.19 OLED BLE. Clean `3639c4429d26a4bbec9477d364f4bb86df4f2087`, ad hoc Release `org.meshchan.meshchan`, main.dart, 0.1.0-rc.1+10. | Receipt binds executable and Dart AOT hashes and per-action times. Installed digest, reported device version and bond unknown. No peer process. Post-Scan passive assertion negative as expected. |
| CE [engineering receipt](phase-2c9-ble-engineering-link-receipt.json) and [link cases](phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) | 2026-12-07 UTC, host Heltec V4.3 OLED stock v1.19.0 BLE as reported, dual-modem openHop. Ad hoc `org.meshchan.ble.channelaudit`, staged link.dart, base `30748a007850af9a66aa670d4340cdcda4d7ca6f`, manifest SHA-256 `a24d013a2695a2762b21a21dbac21cbaa9cf0ff1c715d26bdf9b4845306a5e03`. | Channel audit direct TCP open failed, host handshake and one-shot relay succeeded. Two zero-hop Direct trials, 16 diagnostic bytes, 55-byte writes and 59-byte received frames. Each side submitted twice overall, no retries, physical counts unknown. Both sessions cleaned up. Ordinary IDs N/A, including Cancel and Quit. |
| CS [controlled cases](phase-2c10-integration-regression.md#admission-timing-and-storage-observations) and [VM](phase-2c10-integration-regression.md#signed-macos-vm-checks) | December 2026 integration, Dec 8 guest, arm64 host and guest OS 27.2.1 (26B131). `6f972b0c8d3ac264765447836a4b08c34ed6a6cb` with [test and verifier changes](phase-2c10-integration-regression.md#final-pre-pr-software-run) for final run. Software signing and firmware N/A. | Initial 677 App tests, final 680. Guest ad hoc ordinary Debug and Release plus separate synthetic lifecycle entry, all `org.meshchan.meshchan` 0.1.0-rc.1+10. [Three-process sequence](phase-2c10-integration-regression.md#first-start-software-sequence-under-the-hardware-skip) uses controlled evidence. |

### Host controls and admission

Unless specified, each new physical row targets the signed ordinary App
on H1 with B1, after identifying the actual board, running image and enabled
interfaces. Use an owned directory. Capture a clean baseline before each
case. Observe each negative case independently. **Denied** requires
`commandPathUnverified`, zero factory, Open, native connects, commands,
registrations and History delta, with the gate released. Collect actual
per-operation counters and an independent closed-store comparison.
Apply the [window and budget rules](#physical-mapping-and-authority) first.
**Eligible** requires fresh selection, exclusive command and inbox ownership,
proof of old-command disposition and reply exclusion through first submission,
and confirmed release of any previous local owner. No automatic retries,
unrelated inbox access or unbudgeted transmissions. A new build, target,
firmware or path requires renewed evidence for affected rows. The last column
gives the earliest owner and candidate repeat, in Phase 2F step numbers.

| Source and case | History | 2F | Trigger and new evidence required | Owner → repeat |
| --- | --- | --- | --- | --- |
| 2C/BLE-01.passive | C9 PASS | NOT_RUN | Cold launch, open Device and BLE. Verify zero central/peripheral allocations, requests, scans and connections through passive Quit. | 4 → 10 |
| 2C/BLE-01.scan | C9 PASS | NOT_RUN | Explicit Scan alone starts permission handling and authorized discovery. No connection on selection. | 4 → 10 |
| 2C/BLE-02.stop | C9 PASS | NOT_RUN | Stop an active scan. Observe native stop, observer release and frozen results, then allow explicit rescan. | 4 → 10 |
| 2C/BLE-02.timeout | C9 PASS, one match | NOT_RUN | Let Scan expire from UI start including permission time. Verify cutoff, frozen match and release. | 4 → 10 |
| 2C/BLE-02.select | C9 PASS clear, reselect, rescan, relaunch. CS PASS stale token | NOT_RUN | Select, clear and reselect. Separately rescan, leave BLE, relaunch or reset backend. Reject stale generations before connect. | 4 → 10 |
| 2C/BLE-02.empty | C9 deliberate empty NOT_RUN, brief Stop inconclusive | NOT_RUN | Controlled absence through deadline. No phantom choice or retained token. | 6 → 10 |
| 2C/BLE-02.full | CS PASS, C9 NOT_RUN | NOT_RUN | Observe 64 distinct rows and overflow on an authorized fixture. Bound the list and preserve target attribution. | 6 → 10 |
| 2C/BLE-02.duplicates | CS PASS, C9 NOT_RUN | NOT_RUN | Correlate actual repeated callbacks to one row, ignore late events after Stop. | 6 → 10 |
| 2C/BLE-02.off | C9 NOT_RUN | NOT_RUN | Known adapter-off and loss during Scan. Show unavailable, release observers and invalidate selection without reconnect. | 6 → 11 |
| 2C/BLE-03a.allow | C9 PASS OS grant and reuse, click UNVERIFIED | NOT_RUN | Record attributable initial privacy state, actual prompt and grant on Scan, then relaunch and observe consent reuse without assuming a bond. | 4 → 10 |
| 2C/BLE-03a.deny | C9 NOT_RUN | NOT_RUN | Known undecided state, deny access. Also verify loss invalidates selection. No discovery while denied or prompt loop. | 4 → 10 |
| 2C/BLE-03a.retry | C9 NOT_RUN | NOT_RUN | With authorized restored permission require explicit Scan, fresh results and no automatic connect. | 4 → 10 |
| 2C/BLE-03b.first | System pairing NOT_RUN, CE bond UNVERIFIED | NOT_RUN | Eligible, independently unpaired. Observe macOS pairing during protected I/O through Session ready. Never capture PIN. | 4 → 10 |
| 2C/BLE-03b.reuse | C9 NOT_RUN | NOT_RUN | Eligible, confirmed bond. Observe reuse and authenticated Session readiness, beyond Notify enable. | 4 → 10 |
| 2C/BLE-03b.reject | CS PASS authentication fault, C9 NOT_RUN | NOT_RUN | Eligible, reject actual pairing. Attribute only observed errors, stop and release without retry. | 6 → 11 |
| 2C/BLE-03b.cancel | CS PASS held setup, C9 NOT_RUN | NOT_RUN | Eligible, cancel during prompt. Distinguish system dismissal from App Cancel, verify immediate App close intent on Cancel and terminal release. | 6 → 11 |
| 2C/BLE-03b.timeout | CS PASS deadline, C9 NOT_RUN | NOT_RUN | Eligible, leave setup unresolved. Earlier applicable deadline wins without renewal or invented rejection, then release. | 6 → 11 |
| 2C/BLE-04b.denied | C9 PASS refusal, CS PASS | NOT_RUN | First run Check with no proof. Require Denied. Historical physical dispatch counts unknown. | 4 → 10 |
| 2C/BLE-04a.ready | CS PASS, CE PASS engineering readiness | NOT_RUN | After negative controls, eligible Check. Observe exact GATT service, with-response RX, confirmed TX Notify, ordered complete DEVICE_INFO and SELF_INFO and bounded Session ready. | 4 → 10 |
| 2C/BLE-04b.positive | C9 NOT_RUN | NOT_RUN | Correlate 04a to ordinary Check result, no inbox reads, RF, registration or History delta. Verify terminal native and owner release, normal Quit and independent reopen. | 4 → 10 |
| 2C/BLE-09a.proof | C9 UNVERIFIED | NOT_RUN | Run the [paired procedure controls](../releases/phase-2f-plan.md#first-qualification) before Worker integration. Retain separate decisions for complete evidence and the same inputs minus one reply or isolation witness. Only the complete set qualifies. Default App refusal proves neither decision. [Prior decision](phase-2c9-ble-hardware-acceptance.md#first-start-decision). | 2 → 3 provider, 4 host, 10 installed |
| 2C/BLE-09a.A-PENDING-01 | C9 NOT_RUN, skipped | NOT_RUN | Reset option only. Prove a marked pending command before an authorized, continuously observed boot boundary and its invalidation afterward. No inference from elapsed time. | 2 → 10 if used |
| 2C/BLE-09a.A-MIRROR-01 | C9 NOT_RUN, skipped | NOT_RUN | Separate reset control only. Prove a queued marked copy on another interface first, then exclude delivery across boot on every path. [Skip](phase-2c9-ble-hardware-acceptance.md#operator-disposition-for-the-reset-controls). | 2 → 10 if used |
| 2C/BLE-09a.scope | CS PASS controlled admission | NOT_RUN | Test missing, stale, wrong runtime, generation, target, path or purpose at Prepare and Commit. Reject before registration. With valid proof require durable registration before factory and Open. | 3 → 7, 10 |
| 2C/BLE-09a.expiry | CS PASS controlled expiry | NOT_RUN | Expire after Commit at Open and separately before first native write. Fence expired dispatch, prove no submission, release and preserve any registered result. | 3 → 7, 10 |
| 2C/BLE-09a.denied | C9 PASS finite Responder refusal and zero reopened runs, CS PASS Ping and Responder | NOT_RUN | Before positive Check use a valid preview without proof. Require Denied for each role. C9 per-Start factory, Open and native counters unknown. | 4 → 10 |
| 2C/BLE-09a.first | C9 positive NOT_RUN, support UNVERIFIED, 2026-12-07 waiver only for old batch | NOT_RUN | After positive Check, release and normal Quit, reopen identical signed App. Rescan, select and qualify independently. Apply the [quiet Responder criteria](#quiet-responder). RF remains open. | 4 → 10 |
| 2C/BLE-09b.same | CS PASS, C9 NOT_RUN | NOT_RUN | Same process after release, prove fresh disposition before explicit successor. Reject retained replies even after success. | 6 → 11 |
| 2C/BLE-09b.restart | CS PASS, C9 PASS refusal only | NOT_RUN | Relaunch after recording, rescan. Deny prior proof and unresolved replies. Admit only independently eligible new operation. | 6 → 11 |
| 2C/BLE-09b.switch | CS PASS, C9 NOT_RUN | NOT_RUN | Switch both ways with U1 or T1. Hold shared or unknown routes and mirrors. Prove fresh destination eligibility through write, preserving old restrictions. | 6 → 11 |

### Quiet Responder

For 2C/BLE-09a.first verify the resolved settings before Start. Set
`maxResponses=1`, a positive `maxEntries` within the inbox allowance and
a finite listen duration with time for initialization and settlement inside
the task deadline. Reserve capacity for one possible automatic PONG on
every affected radio or document enforced prevention of RF. A queued
request can trigger a reply even without an active peer.

Observe receive on the isolated quiet inbox. Require
`listenStopReason=durationElapsed` and final `reason=completed`, zero
response attempts, confirmed replies, datagram submissions and physical
transmissions, successful cleanup and exactly one durable run. A failed
read, task timeout or cancellation cannot pass even after listen expiry.
Keep initialization and inbox commands separate from datagram counts.
Apply [inbox accounting](#inbox-accounting) through the last read, even
when the listener reports no entries.
See the [Responder contract](../protocol/diagnostic-tasks.md#finite-responder-and-deduplication)
and [settlement logic](../../packages/meshcore_link/lib/src/diagnostics/responder_task.dart).

### Directional capacity and radio

For each BLE-07 case start eligible and separately authorize the fixture,
peer and budget. Record firmware, negotiated ATT MTU, API maximum, exact
inner bytes or synthetic digests including the tail, and corresponding
firmware or independent peer, native, root and worker observations.
Separate a probe from any ordinary path claim. Do not split writes, splice
notifications, consume unrelated entries or count a stale match as a new
exchange. The [C4 writes](phase-2c4-ble-gatt-transport.md#stock-outbound-full-content-verification-with-sign_data)
verified the command body with tail controls. APP_START replies alone lacked
that evidence. The [long notifications](phase-2c4-ble-gatt-transport.md#stock-inbound-long-frame-retries)
matched earlier fixtures across attempts. Preserve the original 173-byte
fixture mismatch and 174-byte protocol fault. Of 22 started 174-byte attempts,
16 returned ordinary text, five ended before reading and one showed truncation.
[ATT and Read observations](phase-2c4-ble-gatt-transport.md#negotiated-att-mtu-and-stock-tx-readback)
apply only to this setup.

| Source and case | History | 2F | Trigger and new evidence required | Owner → repeat |
| --- | --- | --- | --- | --- |
| 2C/BLE-07a.write173 | C4 PASS | NOT_RUN | Mac writes 173 bytes once with response. Verify all 173 at command ingress or equivalent. | 5 → 10 |
| 2C/BLE-07a.write174 | C4 PASS | NOT_RUN | Repeat for 174, including byte 174. | 5 → 10 |
| 2C/BLE-07a.write176 | C4 PASS | NOT_RUN | Repeat for 176, including byte 176. | 5 → 10 |
| 2C/BLE-07a.short | C4 PASS [33 bytes](phase-2c4-ble-gatt-transport.md#stock-short-frame-pass-and-173-byte-stop), CE PASS 59 | NOT_RUN | Deliver short known frames separately. Verify single complete Notify and decoded content for each. | 5 → 10 |
| 2C/BLE-07a.notify173 | C4 PASS capacity only | NOT_RUN | Verify one 173-byte notification with exact 164-byte payload from this attempt. | 5 → 10 |
| 2C/BLE-07b.notify174 | C4 **FAIL** at ATT MTU 176, only 173 received | NOT_RUN | Require 174 bytes including all 165 payload bytes in one Notify. Compare declared and actual length independently. | 5 → 10 |
| 2C/BLE-07b.read174 | C4 **UNVERIFIED**. 64-byte control passed, two long stimuli missed probe | NOT_RUN | Independently correlate TX Read to the same 174-byte value before replacement. Read cannot pass Notify. | 5 → 10 |
| 2C/BLE-07a.limit | CS PASS software guards | NOT_RUN | Exceed the smallest of 176, API and qualified write limits. Reject before native write. Reject malformed or oversize input without dispatch as valid data. | 5 → 10 |
| 2C/BLE-07b.truncated | C4 PASS Session rejection only | NOT_RUN | Present known truncated input under control. Require protocol error, release and no successful application result. A narrower profile needs enforceable peer limits too. | 5 → 10 |
| 2C/BLE-05 | CS PASS synthetic, CE PASS engineering 2.190 s at Heltec | NOT_RUN | Eligible installed B1 Ping after the independent TCP peer is ready (RF3). Verify exact peer request and matching PONG, application RTT and initiator run ID. | 10 → 11 records |
| 2C/BLE-06 | CS PASS synthetic, CE PASS engineering 3.072 s at openHop | NOT_RUN | Eligible installed B1 Responder ready before the independent TCP peer sends Ping (RF4). Verify matching request, exact reply received independently and Responder run ID. | 10 → 11 records |

For 05 and 06 use one fresh zero-hop Direct exchange per direction with
separate verified endpoints and owned inboxes. Require local write and
Companion acknowledgment at **each** sender, both terminal results, release
and record attribution. No retransmission on uncertainty. Compare to the
short CE fixture separately from maximum-length trials.

### Interruption and persistence

For 08 and connected 11 cases require eligible operations, independently
visible phases and a controlled peer. Capture native terminal state, observer
and owner release, remote disposition and storage separately. Any uncertainty
blocks reuse of the affected path. Every normal Quit must demonstrate native
cleanup, worker exit, actual process absence and independent SQLite reopen
with integrity and run counts. Apply 12a to every registered outcome.

| Source and case | History | 2F | Trigger and new evidence required | Owner → repeat |
| --- | --- | --- | --- | --- |
| 2C/BLE-08.connect | CS PASS | NOT_RUN | Cancel while connecting. Fence late success and verify terminal callback, no setup write. | 6 → 11 |
| 2C/BLE-08.subscribe | CS PASS | NOT_RUN | Cancel during subscription. No initialization write or late readiness. | 6 → 11 |
| 2C/BLE-08.write | CS PASS | NOT_RUN | Cancel during write. Distinguish no submission from unresolved command, never replay. | 6 → 11 |
| 2C/BLE-08.receive | CS PASS, CE PASS zero submissions | NOT_RUN | Cancel active ordinary receive. Stop inbox work, prove no new send and retain canceled result. | 6 → 11 |
| 2C/BLE-08.failure | CS PASS | NOT_RUN | Independently confirm failed Connect. Show bounded failure with no command and terminal cleanup. | 6 → 11 |
| 2C/BLE-08.disconnect | CS PASS controlled loss | NOT_RUN | Independently observe remote disconnect during live operation. Correlate one terminal outcome and no automatic restart. | 6 → 11 |
| 2C/BLE-08.recover | CS PASS controlled successors | NOT_RUN | After loss verify holds first. With confirmed release and fresh proof rescan, reselect and explicitly start a new attempt. | 6 → 11 |
| 2C/BLE-10.host | CS PASS controlled only | NOT_RUN | Trace real recovery in 08 with attempt and generation IDs. Unknown release quarantines the owner, unresolved replies keep the route blocked. | 6 → 11 |
| 2C/BLE-10.software | CS PASS [lifecycle controls](phase-2c8-ble-lifecycle.md) | NOT_RUN | Rerun controlled Swift, proxy, Link and process gates with changed code and before freeze. Both deadline orders preserve absolute cutoff and one result. Accept early valid responses and equal payloads with distinct sequences. Ignore retired callbacks. Fault duplicate or missing sequences, invalid services and credit overflow. Keep Close available and missing release isolated across worker loss. | 7 → 11 host effects |
| 2C/BLE-11a | C9 PASS native scan stop, exit, quick_check ok, zero runs | NOT_RUN | Quit during Scan, observe stop and zero new records. Separate expected negative passive assertion after Scan from shutdown and prior invalid preview. | 6 → 11 |
| 2C/BLE-11b.prepare | CS PASS, C9 NOT_RUN | NOT_RUN | Quit during observed Prepare before Commit. Fence late approval and verify zero registrations. | 6 → 11 |
| 2C/BLE-11b.connected | CE PASS receive Quit, zero submissions | NOT_RUN | Quit during registered receive. Observe cancellation and exactly one original ID after exit. | 6 → 11 |
| 2C/BLE-11b.continue | CS PASS, C9 NOT_RUN | NOT_RUN | Quit with unsaved edits, continue editing. Keep process and edits, then verify later normal Quit. | 6 → 11 |
| 2C/BLE-11b.save | CS PASS, C9 NOT_RUN | NOT_RUN | Choose Save during live Quit. Verify exact revision after exit. A failed save must retain edits. | 6 → 11 |
| 2C/BLE-11b.discard | C9 NOT_RUN | NOT_RUN | Explicitly discard during Quit. Reopen last committed draft without saving discarded edits. | 6 → 11 |
| 2C/BLE-12a | CS PASS synthetic, C9 PASS zero only | NOT_RUN | For each real recording compare task, result, cleanup and save fields by original ID in History, redacted single-page export and independent closed SQLite. Require one row, no private fields. Check and pre-registration refusals add none. | 10 → 11 |
| 2C/BLE-12b.offline | CS PASS schema 1 fixtures | NOT_RUN | Installed App and CLI on isolated copies, firmware N/A. Check offline drafts, presets, schema transition, version refusal and exit without device access. | 9 → 11 |
| 2C/BLE-12b.usb | CS PASS fixtures | NOT_RUN | Identify U1 USB firmware and exclusive path. Exercise installed App and explicit CLI Check separately, require complete replies and release without fallback or inbox work. | 10 → 11 |
| 2C/BLE-12b.tcp | CS PASS loopback | NOT_RUN | Identify the qualified TCP service, firmware and exclusive route per 2F/TCP-CHECK. Repeat via explicit direct TCP with attributable permission. No takeover of another client or implicit reconnect. | 10 → 11 |

## Configuration and recovery

### Historical execution keys

The following keys apply to every row in the corresponding group. All local
Apps here used the ordinary `org.meshchan.meshchan` entry and displayed
`0.1.0-rc.1+10`. DMG SHA-256 is N/A for these local runs. CLI signing
identity is unknown where only executable hashes were recorded. Historical
hosts, guests and boards have no assumed continuity with H1, G1, U1 or B1.

| Key and observation date | Inputs, environment and original receipts | Observed scope |
| --- | --- | --- |
| D9, Dec 17, 2026 | [Product and binary hashes](phase-2d9-integration-regression.md#source-and-evidence), clean `20dcb1be91bcfd80ddf4143dd420989a43c9d55a`, [receipt](phase-2d9-receipt.json), [corrections](phase-2d9-integration-regression.md#run-ledger-and-corrections) | Controlled tests, local AOT CLI, [nine guest sessions A–I](phase-2d9-integration-regression.md#signed-desktop-upgrade) on macOS 27.2.1, universal ad hoc App with empty entitlements. Host USB follow-up at checkout `d327a98` used the same launcher and AOT hashes on macOS 27.3. |
| E10, Dec 30, 2026 UTC | [Product](phase-2e10-integration-regression.md#provenance) `2cface509b9afe8eadaa418a3738fd00909b7051`, working tests captured at `0de7776`, checker addition `e336111`. Host macOS 27.3.1 arm64. [Corrections](phase-2e10-integration-regression.md#corrections-and-regression-results), [counts](phase-2e10-counts.json) | [PASS](phase-2e10-integration-regression.md#decision) for 733 focused and 1,262 full Flutter tests with one external skip covered by two dedicated tests, Link 423, Core 433, CLI 340 on rerun after two timeouts, Python 912, Darwin 19 groups, isolated RunnerTests 22. [Ten drivers and two startup sequences](phase-2e10-integration-regression.md#process-and-interoperability-evidence). Physical USB, BLE, RF, deployment and installation NOT_RUN. |
| E10-G, same host date, guest clock Dec 27 | [Local builds](phase-2e10-integration-regression.md#macos-builds), [guest hashes](phase-2e10-guest.md#build-and-evidence). E10 product, macOS 27.2.1 guest. Direct Xcode ad hoc output passed strict verification but **FAIL** for runtime policy. Exclude its exploratory launch. | PASS for ten launches of the separately policy-signed local-adhoc copy with hardened launcher. [Loopback](phase-2e10-guest.md#guest-tcp-results), [Pinyin, Save/Quit, layouts and export](phase-2e10-guest.md#desktop-export-and-storage), [closed reads](phase-2e10-guest.md#independent-checks). No external peer or physical radio. |

### Saved targets and data

All IDs below carry the **2D/** prefix and link through the [48-case D9
index](phase-2d9-integration-regression.md#case-index) to the [original
actions and side effects](../releases/phase-2d-plan.md#acceptance-matrix)
and [delivery guide](../releases/phase-2d-delivery.md). Each grouped ID is
a separate trial. Default target is the App on an owned store with controlled
adapters or loopback, firmware N/A. Repeat software cases at 2F.7 against
the changed product, including the original stale, failed and successful
variants. Repeat the indicated installed checks after any candidate change
affecting the path. Only explicit discovery may enumerate or scan. Local
actions alone must cause no authorization, lookup, open, command or run.

| 2D/ cases | Trigger and required observation | History | 2F | Owner and next evidence |
| --- | --- | --- | --- | --- |
| USE-00, USE-01 | Browse all restored choices pending. Pick manual USB/BLE from current lists or type TCP. Save a copy. No inherited target or pointer change. | PASS D9 controls and guest | NOT_RUN | 2F.7 counters, 2F.9 installed cold reopen |
| USE-02, USE-03 | Delete a spare. Fail create, edit, confirmation and deletion separately. Reopen with committed selection intact, safe error, no revival of retired choices. | PASS D9 | NOT_RUN | 2F.7 fault and explicit retry, 2F.9 spare deletion |
| USB-01, USB-02, USB-03, USB-09 | Save and reopen pending. Refresh, click exact path even if unique and await commit. Refresh again invalidates immediately through the next click. No open on selection. | PASS D9 including guest I restore | NOT_RUN | 2F.7 list and commit counts, 2F.10 U1 native list |
| USB-04 | Delete selected row with same-path spare. Pointer clears atomically, no restored target. | PASS D9 software, native NOT_RUN | NOT_RUN | 2F.7 controls, 2F.11 U1 reopen |
| USB-05, USB-06, USB-07 | Remove or change path, fail enumeration or replay stale success/failure. No substitution or stale open. Temporary alternate leaves storage intact. Edit requires fresh selection. | PASS D9 | NOT_RUN | 2F.7 injected lists, 2F.11 U1 reselection |
| [USB-08](phase-2d9-integration-regression.md#host-acceptance) | Reopen pending, refresh and click exact port. Separate finite Check, active Cancel and active normal Quit. Verify handle loss, exit, same pointer and zero runs on independent reopen. No queue read or RF. | Initially NOT_RUN then PASS D9 host, Heltec V4.3 OLED, operator-reported Companion USB, Check reported v1.19.0-a292187. Short open unsampled, Quit release aggregate. | NOT_RUN | 2F.10 H1 with verified U1 and fresh authority per Check, 2F.11 active stops and handle checks |
| TCP-01, TCP-02, TCP-03, TCP-04 | Save and reopen original spelling pending. Explicit use commits pointer without dialing. Delete selected and reopen empty. | PASS D9 B/C/G/H and controls | NOT_RUN | 2F.7 counters, 2F.9 installed restore |
| TCP-05, TCP-06, TCP-07, TCP-08 | Enter manual directly or via mode change from pending, initially blank. Valid input leaves pointer alone. Invalid input blocks Save/use. Only explicit Check reaches unreachable peer, safe error and no run. | PASS D9 injected failure and UI | NOT_RUN | 2F.7 connector counts, 2F.9 manual fields |
| [TCP-09](phase-2d9-integration-regression.md#empty-tcp-history) | Apply pending saved loopback on empty store, Check, release, separately authorized Ping and Quit. Compare accepts/EOF/runs from 0/0/0 to 1/1/0 to 2/2/1, exact Pong and one settled ID. | PASS D9. Guest C separately went from four to five runs. E10 helper supplies wired proof after owned peer retirement. | NOT_RUN | 2F.7 owned process and reader. Require independent O3 evidence before the corresponding deployment sequence. |
| BLE-01, BLE-02, BLE-03, BLE-05, BLE-06 | Save hint, reopen without token, scan to completion or stop and release. Pick each duplicate separately. Empty rescan clears choice. No fallback or connection. | PASS D9 controls and guest E hint | NOT_RUN | 2F.7 controls, 2F.4 B1 selection, 2F.10 installed |
| BLE-04, BLE-07 | Delete selected and reopen empty. Separately invalidate by rescan, mode, power, permission, reset, mapping loss or retirement. Reject late rows, retain pointer except on deletion. | PASS D9 software, physical deletion NOT_RUN | NOT_RUN | 2F.7 controls, 2F.6 B1 permitted invalidations, 2F.11 installed |
| [BLE-08](phase-2d9-integration-regression.md#ble-processes) | Withhold proof on fresh selection, rescan and relaunch. Check and Start must refuse before Commit with zero downstream effects. | PASS D9 software, hardware NOT_RUN | NOT_RUN | 2F.4 ordinary B1 refusal, 2F.10 installed |
| [BLE-09](phase-2d9-integration-regression.md#ble-processes) | Independent saved-target Check and first Ping with fresh fixture proof. Each connects once. Check registers nothing, Ping registers before creation and reopens one exact result. | PASS D9 controlled only | NOT_RUN | 2F.7 process rerun, 2F.4 independent ordinary admission and 2F.10 B1 Ping need new evidence |
| [BLE-10](phase-2d9-integration-regression.md#historical-review) | Compare archived builds and waivers with 2C rows. Keep original failures and omissions. No authority from review. | PASS D9 offline archive comparison | NOT_RUN | 2F.12 reconcile scope with candidate receipts, no inherited hardware pass |
| [RACE-01](phase-2d9-integration-regression.md#admitted-work-and-release) | Rename, edit or delete during admitted Check or Start. Original attempt retains target through cleanup. Suspend new use, edited row pending, deleted pointer gone. | PASS D9 | NOT_RUN | 2F.7 held attempts, 2F.11 installed switch |
| RACE-02, RACE-03, RACE-04 | Delay old reads and replies, withdraw to manual or invalidate BLE before and after commit. No stale publication. Reopen pending on old or new pointer according to commit order. | PASS D9 | NOT_RUN | 2F.7 replay both orders |
| RACE-05, RACE-06, RACE-07 | Hold edit/delete or BLE withdrawal and deliver stale success. Reject Check and Start even before withdrawal arrives. Require fresh confirmation after failed mutation of unpublished choice. | PASS D9 | NOT_RUN | 2F.7 hold each message, compare reopen and zero opens |
| [RACE-08, RACE-09](phase-2d9-integration-regression.md#admitted-work-and-release) | Edit/delete before Worker Commit with valid proof retires Prepare without open or registration. After acceptance hold Commit notice and/or Open. Preserve only admitted mapping, one open, zero Check rows or one registered Start. | PASS D9 | NOT_RUN | 2F.3 retest both requests with provider, 2F.7 repeat barriers |
| [MIG-01, MIG-02](phase-2d9-integration-regression.md#interoperability) | App first and CLI first. Contender busy, CLI exit 69 where applicable, normal handoff after release. Compare both independent stores below. | PASS D9 and E10 legacy fixtures | NOT_RUN | 2F.7 both orders, 2F.9 installed matrix below |
| MIG-03 | Fail before migration commit, verify version 1 objects and rows unchanged, retry once. Old CLI rejects upgraded copy with 74 and unchanged files including sidecars. | PASS D9 and E10 dev2 rejection | NOT_RUN | 2F.7 controlled rollback, 2F.9 legacy refusal and backup restore |
| MIG-04, MIG-05 | After App selects A, CLI draft list leaves A pending. Omitted device on recorded Ping exits 64 with no access or registration. Explicit loopback B alone gets Ping and adds one matched run. | PASS D9 and E10 | NOT_RUN | 2F.7 counters, 2F.9 installed CLI and App reopen. Only explicit USB or direct TCP for device operations, no BLE or App pointer inheritance or overwrite. |
| [DATA-01, DATA-02](phase-2d9-integration-regression.md#interoperability) | Compare marked old and new snapshots, errors, History and export. No endpoint, connection identity, discovery, proof or payload leaks. Preset ID in storage and App detail only, absent from CLI History and default export. | PASS D9 and E10 dedicated matrix, five stores with 13 appearances including repeats | NOT_RUN | 2F.7 marker controls, 2F.9 installed CLI, 2F.11 actual recordings |

### Installation deltas

Use [D9 interoperability](phase-2d9-integration-regression.md#interoperability)
and [E10 closed copies](phase-2e10-integration-regression.md#closed-copies)
as controls. Both used dev2 `e237be5` and PR79 `12c6447`, with 1 and 4
original runs respectively. Their matrix manifests and AOT CLI hashes
differ by batch. Neither producer substitutes for the public binary.
For **each** existing source, close App and CLI normally, preserve the
entire closed directory and sidecars, then make two complete independent
copies for MIG-01 and MIG-02. Open first with the installed App on one
and installed storage-using CLI (`draft list --json`) on the other.
Repeat after handoff. Compare physical schema, integrity, foreign keys,
draft IDs, revisions, exact bodies and line endings, timestamps, presets,
defaults, settings, History including failures and cleanup, and safe output
apart from verified generation time. No device activity or silent data loss.

| ID and entry condition | Expected delta | Historical exact candidate | 2F | Owner and retest |
| --- | --- | --- | --- | --- |
| 2F/NEW, distinct empty directories | Each product initializes schema 2 with no saved target or runs. Cross-open after release. | NOT_RUN | NOT_RUN | 2F.7 prepare, 2F.9 every installed candidate |
| 2F/V1, verified [public Build 10](../releases/phase-1e12-publication.md) data | Migrate 1 → 2 exactly once, preset port hint intact, empty connection list and null pointer. Reopen without another migration. | NOT_RUN | NOT_RUN | 2F.7 adapt harness, 2F.9 both installed orders |
| 2F/V2-D, D9 populated copy | 2 → 2, no migration, same configurations and last-used ID pending. | NOT_RUN | NOT_RUN | 2F.7 prepare, 2F.9 both installed orders |
| 2F/V2-E, E10 populated copy | Same 2 → 2 invariants including recovery facts and stable archived IDs. | NOT_RUN | NOT_RUN | 2F.7 prepare, 2F.9 both installed orders |
| 2F/BACK, after MIG-03 | Restore a separate pre-upgrade backup with its original client. Verify baseline content. No downgrade in place or claim to retain later edits. | NOT_RUN | NOT_RUN | 2F.9 each prior product, repeat on storage or package change |

### Recovery controls

All rows use **2E/** IDs. Reproduce the [admission contract](../releases/phase-2e-plan.md#admission-contract-for-a-and-b),
[counting rules](../releases/phase-2e-plan.md#counting-contract),
[R matrix](../releases/phase-2e-plan.md#acceptance-matrix) and
[E sequences](../releases/phase-2e-plan.md#end-to-end-acceptance-expectations)
against changed inputs at 2F.7. E10 used the App Worker with controlled
adapters, clock, loopback and real storage, firmware N/A. Keep injected
timing cases in software. Repeat applicable visible behavior at 2F.11
with a freshly authorized installed target after changes to the binary,
device, firmware or ownership. Preserve A's result and time. Track local
release, remote execution, reply disposition and durable saves separately.
For each block attempt related Check and Start separately. Require no
increment in children, factories, connections, submissions, registrations
or History from B, even after release. No automatic replay. Distinguish
request, dispatch, bytes, acceptance, peer receipt and physical RF counts.

| 2E/ ID and source | Trigger and expected evidence | History | 2F | Owner and next check |
| --- | --- | --- | --- | --- |
| [R01, R02](phase-2e10-integration-regression.md#tcp-and-recording) | Finish Check with two commands, close and idle. Separately fail lookup before dial, prove no transfer or submission and full release. No recording or default reconnect. Only fresh authorized manual action or E02. | PASS E10 | NOT_RUN | 2F.7 count peer, resolver and gate, 2F.11 released manual control |
| [R03a, R03b, R03c](phase-2e10-integration-regression.md#additional-barriers) | Cancel during lookup, hold physical close, then separately hold observer cancellation after EOF. Block through each barrier. Close any late transfer once. Neither Cancel nor EOF frees the lease alone. | PASS E10 | NOT_RUN | 2F.7 hold each completion, 2F.11 observe actual release |
| R04 | Unknown cleanup, wrong lease then matching late release. Only matching proof clears local hold. Expired remote authority still blocks. | PASS E10 barriers | NOT_RUN | 2F.7 compare all three checkpoints |
| R05a | Withhold query or startup reply past timeout. One or two commands, no run. Block related access despite local close. | PASS E10 TCP | NOT_RUN | 2F.7 both initialization stages |
| R05b | After accepted Ping withhold second read. Preserve one ID, acceptance and possible consumption. No reread or purge. | PASS E10 TCP | NOT_RUN | 2F.7 compare both reads and blocked B |
| R05c, [E04](phase-2e10-integration-regression.md#end-to-end-controls) | Withhold send acknowledgment. Queue or delay OK and ERR. Keep one original timeout with unknown acceptance. Block shared or unknown TCP, USB and BLE paths in both directions. Independent B must use its own reply and cannot clear A. | PASS E10 controlled mirrors and sockets, E10-G separate 73-byte send timeout versus 74 bytes in controlled case with one more payload byte | NOT_RUN | 2F.7 replay all timings, 2F.6 and 2F.11 require independent disposition before actual switch |
| R06 | Accept Ping, settle all reads, miss PONG. One ID, local acceptance only, no resend. | PASS E10 TCP | NOT_RUN | 2F.7 compare send rejection separately, 2F.11 inspect retained outcome |
| R07a | Invalidate revision before Start even if values restored. No child. Keep already admitted snapshot. | PASS E10 barriers | NOT_RUN | 2F.7 stale revision |
| R07b, E06 | Select BLE after scan release without proof. Both requests return `commandPathUnverified`, no Commit, connect, command, registration or run. | PASS E10 software | NOT_RUN | 2F.3 controls, 2F.4 B1 and 2F.10 installed refusal |
| E06 control | Fresh scoped proof per isolated fixture. Check connects once with two commands and no datagram or run. First Ping registers before creation, connects once, one send, matched PONG and one ID. | PASS E10 injected only | NOT_RUN | 2F.3 and 2F.7 controlled proof, ordinary B1 separately at 2F.4 and 2F.10 |
| R07c, R07d | Stop after registration before factory, one canceled ID and no open. Separately Quit before admission, Resume cannot revive work, no run. | PASS E10 barriers | NOT_RUN | 2F.7 reconcile registration and saves |
| [R08, E07](phase-2e10-integration-regression.md#recovery-quit-and-persistence) | Lose Worker while editing. Unknown ownership freezes access and History delta stays unknown. Only after matching shutdown, drained writers, original lock release, resource retirement, ports closed and actual exit, coalesce explicit recovery into one exclusive owner. Reconcile missing receipts and edits, restore pending only, zero new runs or device authority. | PASS E10 separate blocked and eligible controls | NOT_RUN | 2F.7 contender and failed replacements, 2F.11 offline handoff |
| E01 | Confirm pending TCP and browse with retry enabled. No timer, lookup, open, submission or run. | PASS E10 controls | NOT_RUN | 2F.7 counters, 2F.9 installed cold start |
| E02, E03 | Opt in only for this TCP Check. Proven temporary lookup failure before dial, no possible submission, released and revalidated within budget. Second child after 1 s succeeds with one initialization pair. Exhaustion caps at three children with 1 s and 2 s waits. Cancel backoff and replay wake, no new work. Generic errors never qualify. | PASS E10 controls. E10-G opening timeout then explicit successful Check only, no DNS classification. | NOT_RUN | 2F.7 clock, expiry and cancellation, 2F.11 safe manual retry |
| E05 | Dismiss leaves A active. Stop once, replace B with C during close. Cancel switch drops proposal only. After release at most C pending. Confirm and start separately with authority. Late Cancel A cannot affect C. | PASS E10 controls, E10-G C remained blocked after confirmation | NOT_RUN | 2F.6 qualified and blocked paths, 2F.7 barriers, 2F.11 installed |
| [Responder controls](phase-2e10-integration-regression.md#tcp-and-recording) | Two distinct eligible requests yield two matched replies and two OKs. Quiet deadline yields no send. One run each. | PASS E10 loopback | NOT_RUN | 2F.7 decode both, 2F.10 separately verify actual RF |
| [Quit matrix](phase-2e10-integration-regression.md#quit-and-export) | Hold backoff, accepted Ping waiting, close, observer, destination review, resolution, registration, logical save, final cleanup save and maintenance separately. At each join two native requests and lifecycle Quit. Confirm directly or Continue then confirm. Continue retains dirty edits and owner without reviving withdrawn actions. | PASS E10 20 completions on corrected rerun, independent of 20 TCP trials | NOT_RUN | 2F.7 require completion markers after reads, 2F.11 actual active Quit and draft |
| [History and edits](phase-2e10-integration-regression.md#recovery-quit-and-persistence) | Lose revision 2 receipt and continue typing. Preserve dirty edits against durable revision 2 until explicit Save, including hidden documents and conflicts. Recover prepared and unresolved cleanup separately without changing settled IDs or archive times on second open. | PASS E10 four-row control, E10-G separate composition and revision 2 reopen | NOT_RUN | 2F.7 controlled loss, 2F.9 and 2F.11 installed persistence |

Track the ten [Quit positions](../../apps/meshchan_app/test/quit_matrix_test.dart)
in table order as 2E/Q01 through 2E/Q10, each with D (direct confirmation)
and C (Continue, then confirm). Record all 20 completions individually.
Continue alone emits zero shutdown intents or reports. Backoff has one
lookup and zero submissions. Other Check cases have two commands. Dispatched
Ping cases have five commands and one datagram.

For each Quit require one final shutdown intent, Worker shutdown and ready
report, actual exit, owner release and zero outstanding timers, requests
and ports. Missing proof blocks normal exit. Count completed observer and
native releases separately from requests and [port counts](phase-2e10-integration-regression.md#resource-observations).
Check and pre-registration refusals add no rows. Direct Quit during resolution
registers nothing, during registration permits one registration without
construction. Every committed registration, including cancellation, failure
and uncertain delivery, must reconcile to exactly one original ID.
Count intermediate cleanup commits separately from final settlement
(two intermediate in E10 recorded TCP trials, one in R07c).
Compare each ID, logical time, result, cleanup, nulls and recovery fields in
App History, redacted single-page export, closed read-only SQLite after OS
exit and two successive exclusive Core reads on a copy. Cancel before writer
admission must publish nothing. Drain admitted exports without overwriting
existing files. Reconcile unknowns explicitly before claiming a pass.

## External deployment

### Deployment evidence index

- **D25** covers [December 1, 2026 on macOS 27.2.1 (26B131), arm64](phase-2b5-tcp-deployment.md#live-deployment-status).
  The [actual products](phase-2b6-integration-regression.md#artifact-identity-and-applicability)
  were ad hoc signed, DMG N/A. CLI `0.1.0-rc.1` came from `b6d1149b0cfb701a2902bbcf2fd4a227a7b22d96`
  (inventory prefix `802cb6d40f1d`). The ordinary App `org.meshchan.meshchan` came
  from `1185ea58729dcf4cd932f6976cd3a634ebcd3da3` plus the 2B.4 App patch through
  `b0f4b8b` (inventory prefix `c87baaa28c5a`, CDHash prefix `ef80d563`).
  The [deployment](phase-2b5-tcp-deployment.md#current-deployment-metadata)
  reported openHop Repeater `1.1.5.dev231`, Core `1.1.4.dev9`, installed bytes
  and modem firmware incompletely identified. The [operator confirmed](phase-2b5-tcp-deployment.md#windows-plans-and-authorization)
  a separate [Heltec V4.3 OLED USB on v1.18.0-81dbae5](phase-2b5-tcp-deployment.md#counterpart-preflight).
  The zero-hop Direct peer was independent of the two-radio bridge. One
  submission could [transmit on both radios before OK](phase-2b5-tcp-deployment.md#findings).
- **D26** covers the [December 2026 offline replay](phase-2b6-integration-regression.md#offline-replay-of-the-controlled-deployment)
  of the same eight plans. The early 15 qualifications fell to 13 after listener
  review, then nine after the missing A2 closure left ownership reserved,
  then eight when registry digests for App inventory evidence were required.
  [A1 Check remains observed](../releases/phase-2b-delivery.md#controlled-deployment-qualification)
  but all App workflows are unverified. Exclusive initial start and CLI Info,
  Watch, controlled ERR, Ping, Respond, recording and Cancel qualified.
  [Keep the original C11 failure and passing retest](phase-2b6-integration-regression.md#plan-and-attempt-mapping),
  C3/C5 missing listener attribution and C10 timeout despite local release.
  The 20 known application sends and upper bound of 21 include an A2 reservation
  in the bound. Neither counts physical transmissions or grants new authority.
  [Synthetic C12](phase-2b6-integration-regression.md#local-checks-and-ci)
  passed on a different native CLI (same OS, `1fcb028` plus 2B.6 patch,
  inventory prefix `60dfbec786ee`, actual signer unknown, DMG N/A).

### Independent starts and seven deployment gaps

All rows inherit the [original deferrals](../releases/phase-2b-delivery.md#deferred-and-unsupported-workflows),
[resumption criteria](phase-2b6-integration-regression.md#deployment-and-resumption-boundaries)
and [ordered scenarios](../protocol/tcp-transport.md#execution-and-evidence).
D25 applies to that deployment alone. Bind each new row to H1, the exact product,
O1-peer direct Companion service and actual modem firmware, or open a separate
series for T1 board TCP. Recheck after changes to product, service, firmware,
route, client policy or interfaces. Require fresh authorization, a single
verified listener, exclusive test command and inbox control for the entire
window, and a timestamped server trace or equivalent independent witness.
No probe, displaced bystander, inbox clearing, automatic retry or unbudgeted RF.
Only authorized test clients may overlap in a controlled scenario.

| ID | History | 2F | Entry, trigger and evidence needed | Earliest review and affected operation |
| --- | --- | --- | --- | --- |
| 2B/FIRST | D25 PASS for exclusive CLI start and r2 Info only in this scope | NOT_RUN | Establish remote idle after all prior attempts, including pending replies and copies. Run one explicit CLI TCP Info. Match both initialization replies and actual release without inbox reads, RF or History growth. | 2F.10 may run once independently cleared, even with other gaps open. A separate signed App Check needs its own boundary and receipt. |
| 2B/C12 | Live NOT_RUN, D26 loopback PASS | NOT_RUN | After CLI Watch readiness, close only the server-identified test socket under the approved plan. Bind the independent timestamp and socket to the [fault receipt](phase-2b5-tcp-deployment.md#inputs-still-required). Require exit 69, transport or disconnect classification, successful observer release and close. No collateral disconnect, reconnect or extra inbox consumption. | 2F.6 review the fault method. Hold live fault claims until 2F.11 installed CLI verification. |
| 2B/O1 | Live NOT_RUN | NOT_RUN | While A's send handler runs, attempt B admission. Trace late OK and ERR with B initializing or pending and B's reply withheld. Only A receives its result or the server discards it, or B is demonstrably blocked until settled. | 2F.6 review before replacement. Repeat on the installed path in 2F.11 if supported. |
| 2B/O2 | Live NOT_RUN | NOT_RUN | Hold A's writer after enqueue. Attempt B and trace queue ownership through delivery or discard. No old bytes may reach B, even before initialization. An enforced hold through disposition qualifies only that restriction. | 2F.6 review before socket reuse via a new connection. Repeat in 2F.11. |
| 2B/O3 | Live NOT_RUN, separate App windows UNVERIFIED for sequence | NOT_RUN | In one ordinary signed App flow trace Check query/start, replies, actual close and observer settlement, remote quiescence or proven isolation, then Diagnostic admission, own replies and run ID. No Check row or inherited reply. | 2F.6 review. Pause the combined 2F.10 sequence until observable on the same timeline. Two independent starts cannot pass it. |
| 2B/O4 | Live NOT_RUN | NOT_RUN | After dispatched work times out or is canceled, verify local release and request a manual retry. Trace A's late result separately while B is pending or prove enforced denial through disposition. Never credit A to B or resend automatically. | 2F.6 review before retry. Withhold installed 2F.11 recovery on unresolved paths. |
| 2B/O5 | Live NOT_RUN | NOT_RUN | With a command or test read pending, trace a controlled second interface's command and synthetic inbox item. Prove origin, enqueue, destination or discard for both operations and sole consumption, or observe enforced exclusion. | 2F.6 review all shared interfaces before 2F.10 role changes and 2F.11 switches. Preserve the old restriction on independent targets. |
| 2B/FINDER | Finder NOT_RUN, attribution UNVERIFIED | NOT_RUN | From known first-use LAN permission state launch the exact installed signed App via Finder. Explicitly confirm an owned LAN target and Check once. Capture attribution, prompt or absence, decision, actual access or denial and release. No implicit dial or grant inferred from another process. | 2F.9 reserve a fresh context before LAN use. Verify first access in 2F.10 and repeat with fresh state if identity changes. |

The [reply contract](../protocol/tcp-transport.md#reply-ownership-and-acceptance-scenarios)
has no wire request ID for OK or ERR. Local cleanup, a different interface,
a new socket or elapsed time alone cannot release an unresolved path.
Keep any affected outcome unconfirmed when attribution is missing.

## Candidate and radio trials

These are new [2F gates](../releases/phase-2f-plan.md#work-sequence).
Use the same installed image hash for every candidate result, keeping
G1 and H1 evidence separate. Reopen affected rows after binary, packaging,
OS, device, route, authority or firmware changes. No publication in this phase.

For product checks prefer O1-peer or use another qualified direct TCP
Companion. Record the deployment alias, service, firmware, interface owners
and physical radio mapping per attempt. Apply the initial ownership checks
in 2B/FIRST to that deployment. For RF1–4 prove independence from the
opposite endpoint. B1's own T1 service cannot serve as its RF peer.
Keep separate receipts per deployment. An alternate peer cannot close
any of the seven openHop gaps.

| ID | History | 2F | Entry, trigger and evidence | Owner and condition |
| --- | --- | --- | --- | --- |
| 2F/BUILD | [E10-G policy difference](phase-2e10-integration-regression.md#macos-builds) | NOT_RUN | Check version availability, frozen tree, exact passing CI run and attempt, software matrix, materials, both product inventories and local signatures including runtime and nested code. No stale output. | 2F.7 then 2F.8 on final inputs |
| 2F/IMAGE | [Build 10 precedent](../releases/phase-1e12-publication.md) only | NOT_RUN | Independently mount read-only. Compare complete App and CLI against manifest, verify hashes and unsigned image policy, detach cleanly. | 2F.8 after BUILD and each repack |
| 2F/INSTALL | Earlier [release process](../development.md#release-tooling) only | NOT_RUN | Record download origin, quarantine presence or absence, Finder outcome and product verification without removing protections. Run NEW, V1, V2-D, V2-E, BACK and storage-using CLI independently. | 2F.9 after IMAGE, reserve 2B/FINDER separately |
| 2F/USB-CHECK | D9 App only in prior scope | NOT_RUN | H1, verified U1. Separate App and explicit CLI checks under fresh authority. Match both replies, cleanup and no reads of the inbox or runs. | 2F.10 after IMAGE and USB-08 preconditions |
| 2F/TCP-CHECK | D25 CLI, App attribution open | NOT_RUN | H1, qualified TCP service. Separate ordinary App and CLI direct checks with distinct receipts. Same invariants as USB. | 2F.10 after IMAGE and independent starts per 2B/FIRST |
| 2F/RF1 | D25 different product | NOT_RUN | U1 App Ping → TCP peer Responder | 2F.10 after USB and TCP clearance |
| 2F/RF2 | D25 different product | NOT_RUN | TCP peer Ping → U1 App Responder | 2F.10 after independent role reversal clearance |
| 2F/RF3 | CE engineering only | NOT_RUN | B1 App Ping → TCP peer Responder, 2C/BLE-05 | 2F.10 after installed admission and size checks |
| 2F/RF4 | CE engineering only | NOT_RUN | TCP peer Ping → B1 App Responder, 2C/BLE-06 | 2F.10 after independent role reversal clearance |
| 2F/TAKEOVER | D9 and E10 controlled | NOT_RUN | After installed active stops and normal Quit, verify original PID gone, device handles and directory released, then explicit CLI storage access and matching History. No device action on takeover. | 2F.11 after each applicable installed sequence |
| 2F/ARCHIVE | [Prior retention process](../releases/phase-1e8-ci-retention.md) | NOT_RUN | Restore sealed materials, image and receipts in a separate directory. Match hashes, scope all claims and document installation, fallback and exclusions without private locators. | 2F.12 after evidence review, repeat on archive change |

For RF1–4 use the installed ordinary App on each controlled desktop, including
the explicit TCP side, or identify a separate peer tool and verify the App TCP
role separately. Bind each to [actual radios](#physical-mapping-and-authority).
Reserve a fresh exclusive window per trial. Apply 2B/O3–O5 where relevant.

Before **each** RF1–4 trial, including role reversals, record both sides'
[resolved parameters](../../packages/meshchan_core/lib/src/parameter_resolver.dart)
after applying saved profiles and overrides. Check endpoint aliases, channel
slots, zero-hop Direct routes, inbox limits, listen and reply windows and task
deadlines against the approved plan. Require `maxResponses=1` on the App
Responder or an equivalent enforced one-attempt limit on a peer tool.
A saved value can override the default. Do not start with a higher or
unverified limit. Recheck if the selected profile or parameters change.

Start the receiver first and prove readiness. Use a unique benign 16-byte
diagnostic fixture. Require exactly one PING submission by the initiator,
one [reply attempt](../../packages/meshcore_link/lib/src/diagnostics/responder_task.dart)
and one PONG submission by the Responder, with no retries. An extra attempt
or submission fails the trial even with a matching PONG. Stop further trials
and retain the evidence. At each end record local write, attributable
Companion result, independent exact peer bytes, timing, outcome, actual RF
counts, [inbox settlement](#inbox-accounting) and cleanup. Verify the matching
PONG at the initiator and follow registered IDs through 2F.11. Neither local
acceptance nor a peer log alone qualifies.
Budget capacity probes separately. All future counts remain unknown.
