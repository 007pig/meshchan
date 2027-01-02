# Phase 2F engineering release plan

**December 31, 2026.** The [cumulative acceptance record](../validation/phase-2f-acceptance.md)
is open. The inventory is complete. No physical target has a qualified
command path yet. Start by identifying B1 and its command interfaces.
Keep ordinary BLE operations blocked without evidence.

## Product and baseline

Reviewed clean local master at `f6fc4f185bbb069f346f522eb19e479dd00c9d91`,
the merge of #98, with no later local commits. This review adds only the
plan and ledger. No product was built. The [2E handoff](phase-2e-delivery.md#handoff)
and [decision](../validation/phase-2e10-integration-regression.md#decision)
cover controlled recovery and the ordinary signed guest App. Their
[actual inputs](../validation/phase-2e10-integration-regression.md#provenance)
predate the merge. Physical USB, BLE, RF, deployment and installation still
need their own evidence. Preserve [2C exceptions](phase-2c-delivery.md#handoff)
and [2B deployment limits](phase-2b-delivery.md#deferred-and-unsupported-workflows).

Target macOS arm64 with one read-only, unsigned, unnotarized DMG containing
the ordinary Meshchan App and complete meshctl. Sign both products under
[local-adhoc](phase-1e-plan.md#current-signing-decision) and verify the
[policy](../../tool/release_signing_policy.json), including runtime flags.
Preserve `org.meshchan.meshchan`, [Drift schema 2](../../packages/meshchan_core/lib/src/storage/database.dart),
summary and digest formats, CLI output and exit codes, and radio datagrams.
Propose App `0.2.0-rc.1+11` and CLI `0.2.0-rc.1`. Check availability in
2F.7 and use a later unused Build if needed. The [public Build 10](phase-1e12-publication.md)
is `c5cd5021da5e62c60127678b650d970721263296`, schema 1 at the same database
source path. Its DMG SHA-256 is
`0f7232479e33cdfb28862b2253bfdd92aad623f985e4fbe9a89989cab949e4bb`.
A later local build displaying 0.1.0-rc.1+10 cannot stand in for it.

## Why discovery can succeed while Check and Start fail

1. [main.dart](../../apps/meshchan_app/lib/main.dart) installs passive discovery
   and creates [RuntimeController](../../apps/meshchan_app/lib/runtime/controller.dart)
   with its default entry. [runtimeWorkerEntry](../../apps/meshchan_app/lib/runtime/worker.dart)
   supplies bootstrap, send and finish to WorkerDispatcher. The optional
   `bleEvidence` is absent. The native bridge provides selection and transport.
2. [BleCommandPathLedger](../../apps/meshchan_app/lib/runtime/ble_command_path.dart)
   tracks path effects, pending writes, holds and destination restrictions
   under DeviceGate. It asks a nullable BlePathEvidenceProvider for existing
   observations. Even the first grant needs valid evidence. A selection
   token proves neither quiescence nor isolation.
3. [Prepare](../../apps/meshchan_app/lib/runtime/ble_start_admission.dart)
   assesses existing holds and reserves the gate. After root preflight,
   _requireBleEvidence calls bleOpenEvidence. A missing result fails
   [ownership admission](../../apps/meshchan_app/lib/runtime/device_admission.dart)
   with `commandPathUnverified` on an otherwise valid path. Both requests
   can stop here before Commit, connection or registration.
   [Device Check](../../apps/meshchan_app/lib/runtime/device_check.dart)
   maps that fault. A successful Commit must repeat the check. The Worker
   rechecks before recording and proxy creation. The
   [proxy](../../apps/meshchan_app/lib/ble/ble_worker_proxy.dart) carries
   the cutoff through Open and write dispatch.
4. The [recording-order fixture](../../apps/meshchan_app/test/ble/ble_recording_order_test.dart)
   injects _QualifiedEvidence with a simulated 30-second quiescence window.
   [Retained-reply tests](../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart)
   exercise scoped holds. Controlled success also needs a valid selection,
   released scan, available gate and matching bridge callbacks. These fixtures
   supply no field observation. Preserve the [ownership contract](../protocol/ble-transport.md#owners-and-admission).

## First qualification

For 2F.2 begin with the [inventory](../validation/phase-2f-acceptance.md#inventory)
and case 2C/BLE-09a.proof. Ask the owner to match a physical label to a
dated installation or active-image record for B1, the Heltec V4.3 OLED
stock v1.19.0 BLE candidate. Establish which image is actually running,
whether T1 is enabled, whether USB is debug only and whether U1 is that
board after a firmware change. Review available observation points before
requesting a finite bench window. If stock telemetry cannot cover all
three rows below, prefer a separately identifiable, observable and exclusive
endpoint. Scope its results to that configuration.

| Fact | Independent source and qualifying observation | Scope and expiration |
| --- | --- | --- |
| Old commands ended | Authorized device-side timeline or equivalent instrumented witness covers input queues, dispatcher, active handler and deferred producers including iterators. Account for each marked predecessor through completion or irreversible invalidation. | Same firmware, boot and dispatcher. Observe after the last relevant effect. New input, a trace gap or a boot change invalidates it. |
| No reply can cross | Correlate marked output with enqueue, delivery or discard on BLE RX/TX, TCP transmit queue and every enabled mirror. Include retained copies and alternate clients. Confirm the new session cannot receive an old response. | Same path set and queue generation. Invalidate on new output, route or interface change, unobserved replacement or lost coverage. |
| Exclusive clients | Independent owner inventory plus enforced access control and continuous admission records cover phones, desktop clients, network writers and inbox consumers. Reserve only the intended test client. | From before observation through operation and release. Stop on lease end, new client, authorization loss or unavailable monitoring. |

Record witness identity by alias, monotonic observation and expiry times,
clock mapping, runtime generation, selected target, path, purpose and the
earliest cutoff across all proofs. Reject future observations and expired
windows. Quiescence must strictly postdate the relevant effect. Recheck
before Commit, registration, Open and first write. A changed generation
requires new evidence. Distinguish verifyBle, clearHold and verifyDestination.
A proven isolated destination permits that destination alone. Keep the
source hold until independently cleared.

**2F.2 procedure controls.** Use the same identified target, decision rules
and comparable starting conditions. Keep the witness inputs and decision
for each trial, independently of the ordinary Worker.

1. Establish all three facts and record the scoped decision and expiry.
   In an authorized isolated fixture verify one finite request, its own
   response and release. Repeat from a fresh boundary.
2. Evaluate the same observations with only the alternate reply queue
   evidence withheld. If there is no alternate interface, withhold proof
   of that isolation. Require the procedure to identify the missing fact
   and issue no qualification. Do not send a command for this control.

The current Worker's default refusal cannot distinguish those inputs.
In 2F.3 run both through the integrated provider, then repeat the ordinary
App controls on H1 in 2F.4. Rescanning, waiting, restarting, one OK, a trust switch
or a replacement socket cannot establish those facts. The
[stock observations](../validation/phase-2c9-ble-hardware-acceptance.md#stock-v119-observation-limits)
leave queue state unresolved.

Only if pursuing reset, first obtain separate consent for reset and volatile
inbox loss, isolate every other interface, and arrange continuous independent
boot observation. Run [A-PENDING-01 and A-MIRROR-01](../validation/phase-2c9-ble-hardware-acceptance.md#operator-disposition-for-the-reset-controls)
separately with proven starting states and post-boot disposition. Both remain
NOT_RUN. No qualified source means continued denial. Independent USB, TCP,
database and release preparation can proceed within their own limits.

Before any physical operation that can consume inbox entries or transmit,
apply the [window and budget rules](../validation/phase-2f-acceptance.md#physical-mapping-and-authority).
Even a quiet Responder can automatically reply to a queued PING.

## Work sequence

| Step | Depends on | Output and acceptance condition |
| --- | --- | --- |
| 2F.1 | #98 | Record ENV-F1, review source and receipts, index cases with unknowns and owners. No device action. |
| 2F.2 | 1 | Reproduce the two controls above on an identified target. Document validity and disqualifying events. |
| 2F.3 | 2 qualified source | Supply scoped evidence to the ordinary Worker through the existing ledger. Test missing, expired, wrong-purpose and mismatched input plus expiry before first write. Stop safely and reconcile any committed registration. |
| 2F.4 | 3 and H1 authority | Observe permission, selection and both negative controls first. Complete eligible finite Check, release and normal Quit. Reopen the same signed App, rescan, reselect and independently qualify first recording. Apply 2C/BLE-09a.first with a budget for one possible reply or verified RF prevention. Require normal listen expiry, successful completion, zero reply attempts, release and one saved run. RF remains open. |
| 2F.5 | 4 and authorized fixtures | Measure both directions per device and firmware. Verify complete tails, truncation and pre-write rejection. Document only enforceable limits. |
| 2F.6 | 4–5 for BLE | Exercise failure, real disconnect, Cancel, release, reselect, explicit recovery and switching. Pair eligible recovery with continued refusal. Qualify B2 and B3 separately or narrow claims. Resolve delivery defects before freeze. Review deployment gaps independently. |
| 2F.7 | Tool preparation after 1, final checks after scope settles | Adapt [installation checks](../../tool/installed_release_beta.py) for 1 → 2 and 2 → 2 without changing public summary versions. Confirm versions and Build. Repeat [software, native, process, VM and release checks](../testing.md#review-fixes-and-pre-pr-validation). |
| 2F.8 | 7 and resolved release scope | Freeze a clean commit, bind exact CI attempt and materials, follow [release tooling](../development.md#release-tooling), verify both products and runtime flags. Save manifest and hashes, independently mount and check the sealed image. |
| 2F.9 | 8 | Install from that image. Preserve actual download quarantine and Finder behavior. Complete fresh, upgrade, rollback and standalone CLI cases. |
| 2F.10 | 8 and fresh authority | Install from the same hash. Repeat ordinary BLE refusal, positive admission and capacity. Exercise App USB, BLE and explicit direct TCP, CLI USB and TCP separately and the [four radio trials](../validation/phase-2f-acceptance.md#candidate-and-radio-trials). |
| 2F.11 | 9 and 10 for affected paths | On that installation repeat active Cancel, Quit, disconnect, recovery, switch and draft choices. Reconcile History, export, SQLite, native release and CLI takeover. |
| 2F.12 | 9–11 evidence | Seal and restore in a separate directory. Verify hashes, support limits, installation and upgrade notes. Hand off article signing, chunking, deduplication and resume to Phase 3. Publication is separate. |

Use G1 for hardware-free GUI work and H1 for physical USB and BLE. Assign
one operator per desktop, device and inbox. Steps 9 and 10 can run in
parallel in independent environments from the same image. Prefer O1-peer
for direct TCP. Another qualified independent peer can support product trials
without closing openHop deployment gaps. Verify the
[radio mapping](../validation/phase-2f-acceptance.md#physical-mapping-and-authority)
and budgets first. Hold only operations depending on unresolved
[deployment evidence](../validation/phase-2f-acceptance.md#external-deployment).
Increment Build after distributable App changes, rebuild, and repeat affected
claims against the replacement hash. Limit delivery to demonstrated paths.
