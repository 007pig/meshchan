# Phase 2B original plan reconciliation and remaining acceptance

Reconciled December 2, 2026, from clean `master` at
`a9bd8bf20e51810c7d0c32c3cb2dc12e06c4bb8a`. GitHub reported the same default
branch head, no open PRs, and [PR #68](https://github.com/007pig/meshchan/pull/68)
merged from `5e64b49f406edb7492c51db7cdafaea407cd17a7`. The original plan has
ten steps. Labels `2B.1` through `2B.6` identify the six historical
delivery batches and their validation records. Original step 7 is App TCP
selection and Device Check. Original step 8 is App diagnostics, Cancel, and
Quit. This reconciliation covers all ten.

## Original plan and delivered source

The evidence column describes software observations at the recorded checkout
and environment. The [evidence review](#evidence-reviewed-in-this-reconciliation)
tracks which originals were accessible and rechecked. The
[deployment boundary](#original-step-9-deployment-qualification) applies to
every product feature below.

| Original step | Delivery batch and current source | Software evidence and remaining condition |
| --- | --- | --- |
| 1. Freeze the TCP contract and first acceptance scope | 2B.1 / [#63](https://github.com/007pig/meshchan/pull/63). The [TCP contract](../protocol/tcp-transport.md) sets framing, budgets, local ownership, data projections, and deployment criteria. The [2B.1 ledger](phase-2b1-tcp-contract.md#first-deployment-qualification) identifies the first candidate and separates metadata, observed behavior, and pending claims. | Design/source review with the earlier development adapter as a reference. Use the independent deployment observations in step 9 for real server behavior. |
| 2. Implement the production adapter and stream handling | 2B.2 / [#64](https://github.com/007pig/meshchan/pull/64). [`TcpTransport`](../../packages/meshcore_link/lib/src/transport/tcp_transport.dart) uses a single ordered reader, the incremental serial-frame decoder, bounded input, and one attempt per transport. | [Adapter and loopback suites](phase-2b2-tcp-transport.md#controlled-io-and-loopback-evidence) exercise split/coalesced framing, EOF, invalid input, and length/noise limits. Identical tests were in the retained 2B.4 macOS Link run. The deployed peer's behavior remains subject to step 9. |
| 3. Cover connection lifecycle, cancellation, and errors | 2B.2 / #64. The adapter and [`MeshCoreSession`](../../packages/meshcore_link/lib/src/session/meshcore_session.dart) cover cancellation of a pending open, terminal errors, actual socket/reader release, and retired local events. | [TCP Session](../../packages/meshcore_link/test/tcp_session_test.dart) and [ownership fixtures](../../packages/meshcore_link/test/tcp_ownership_test.dart) cover ordering and include wrong-owner negative controls. Local ownership evidence covers O6. Remote work, reply disposition, and live fault behavior still need the relevant step 9 cases. |
| 4. Wire the default factory and Session | 2B.2 / #64. [`createCompanionTransportFactory`](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart) produces a fresh unopened transport for each typed target. Session owns initialization, command association, and cleanup. | [Factory tests](../../packages/meshcore_link/test/companion_transport_factory_test.dart) and [real socket loopback](../../packages/meshcore_link/test/tcp_loopback_test.dart) exercise the production branch without USB enumeration. CLI, App, and deployment observations apply only to their own inputs and attempts. |
| 5. CLI `info` and `watch` | 2B.3 / [#65](https://github.com/007pig/meshchan/pull/65). [Session command](../../apps/meshctl/lib/src/session_command.dart) uses the explicit CLI selector, safe projections, and the existing cleanup path. | [CLI Session tests](../../apps/meshctl/test/session_cli_test.dart), [TCP loopback](../../apps/meshctl/test/tcp_cli_loopback_test.dart), and the [2B.3 native smoke](phase-2b3-cli-tcp.md#verification-boundaries) exercise selection, Info, optional Watch duration, signals, and output failures. Real qualification uses r2 Info and the 10-second Watch. |
| 6. CLI datagrams and recording | 2B.3 / #65. [Datagram dispatcher](../../apps/meshctl/lib/src/datagram_command.dart) and [recorded path](../../apps/meshctl/lib/src/recorded_datagram_command.dart) run finite send/listen/ping/respond, with recording registration before transport construction. | [Business datagram tests](../../apps/meshctl/test/business_datagram_test.dart), [`smoke_cli.py`](../../tool/smoke_cli.py), and the [2B.3 record](phase-2b3-cli-tcp.md) cover recorded/unrecorded behavior and independent History/export after native bundle relocation. Real Ping, Respond, recorded CLI, and Cancel have qualified workflows. Raw C3/C5 and C10 have separate gaps below. |
| 7. App TCP selection and Device Check | 2B.4 / [#66](https://github.com/007pig/meshchan/pull/66). Explicit session-local TCP form, typed Start and bounded Check use the normal worker. | [App trace below](#original-steps-7-and-8-app-implementation) and [2B.4 signed VM and process evidence](phase-2b4-app-tcp.md#tools-and-evidence). Historical live A1 is withheld. A new A1 package is prepared below. |
| 8. App diagnostics, Cancel, and Quit | 2B.4 / #66. Recorded Ping/Responder, safe results, release-aware Cancel, and normal Quit use the existing runtime and recording path. | The same 2B.4 record covers focused tests, host worker processes, and signed guest GUI. Step 9 retains unqualified live A2–A4 observations and the separate O3 gap. |
| 9. Real deployment and wireless round trips | 2B.5 / [#67](https://github.com/007pig/meshchan/pull/67), reviewed in 2B.6 / [#68](https://github.com/007pig/meshchan/pull/68). [Acceptance planner and evaluator](../../tool/tcp_deployment_acceptance.py) bind plans, products, receipts, and scopes with preserved lineage. | [2B.5 controlled deployment](phase-2b5-tcp-deployment.md#live-deployment-status), [2B.6 historical replay](phase-2b6-integration-regression.md#offline-replay-of-the-controlled-deployment), and this reconciliation's exact-merge offline replay. See the [case boundaries](#original-step-9-deployment-qualification). |
| 10. Regression, documentation, and phase delivery | 2B.6 / #68. [Source delivery](../releases/phase-2b-delivery.md), [CI workflow](../../.github/workflows/ci.yml), and stricter offline App evidence and accounting. | [Integration record](phase-2b6-integration-regression.md#local-checks-and-ci), [merge CI](https://github.com/007pig/meshchan/actions/runs/46871976665), and [release identities](#original-step-10-source-delivery-and-release-status). Source and validation records are delivered. A changed distributable App requires its own engineering and publication evidence. |

## Original steps 7 and 8 App implementation

The App runtime, tests, process driver, native build inputs, Link and Core
packages, and dependency inputs match the reviewed PR #66 head
`b0f4b8bcc4b06ac6d379dda761992335deaaf2ed` at the reconciliation checkout.

| Check | Source and software regression |
| --- | --- |
| Explicit, USB-independent TCP entry | [`DeviceModel`](../../apps/meshchan_app/lib/device/model.dart) uses `selectedTarget`, `tcpInput`, `selectMode`, and `check()`. It validates the full Host and decimal Port (1–65535). Mode and field edits only update the form. TCP Check doesn't require fresh USB inventory. [Widget tests](../../apps/meshchan_app/test/device_widget_test.dart) cover TCP text validation and Check starting independently of USB metadata. |
| Captured target and historical Check | `check()` captures the typed target and Check options at Start. [`FiniteDeviceCheck.run`](../../apps/meshchan_app/lib/runtime/device_check.dart) stores `DeviceInformation` with that target and UTC time. The worker retains the historical information. Widget tests include `TCP Check freezes inputs and starts independently of USB metadata` and `history keeps captured source/time and units after navigation/rebuild`. |
| Production worker admission | [`StartDeviceCheck` and `StartDiagnostic`](../../apps/meshchan_app/lib/runtime/protocol.dart) validate the typed target. [`WorkerDispatcher`](../../apps/meshchan_app/lib/runtime/worker.dart) routes both to `createCompanionTransportFactory`. Check, Diagnostic, and USB Refresh use the same `DeviceGate`. [Admission tests](../../apps/meshchan_app/test/diagnostic_admission_test.dart) exercise both directions of USB/TCP contention and reject unsupported raw requests. The process driver exercises the default factory with real `TcpTarget` values. |
| Shared selection and independent Diagnostic | [`DiagnosticsModel.canStart` and `startDiagnostic`](../../apps/meshchan_app/lib/diagnostics/model.dart) capture the selection and their operation inputs and budgets. Local admission requires no earlier Check result. [Diagnostics tests](../../apps/meshchan_app/test/diagnostics_test.dart) cover shared selection with separate budgets and late admission keyed to its own attempt. |
| Recording order | `WorkerDispatcher._record` resolves the parameters in the database queue and passes a lazy factory to [Core recording](../../packages/meshchan_core/lib/src/recording/recording.dart). Registration commits and the pre-transport cancellation check runs before construction. `each recorded factory starts after registration commits` and the adjacent admission tests cover construction ordering, resolver and registration failures, and cancellation around registration. |
| Recorded Ping/Responder and retained results | [Recording adapter tests](../../apps/meshchan_app/test/recording_adapter_test.dart) check logical and command-acceptance results, saves, resource cleanup, and observation independently. [`check_tcp_process.py`](../../apps/meshchan_app/tool/check_tcp_process.py) drives the worker, then reopens the closed database in a separate process and joins History and safe export by run ID. |
| Privacy | [Device display](../../apps/meshchan_app/lib/device/view.dart) may show the captured endpoint. The TCP Diagnostic projection shows connection kind and attempt identity. `RuntimeFault.from`, `DeviceFailure.from`, [Core projections](../../packages/meshchan_core/lib/src/recording/projection.dart), and [History repository](../../packages/meshchan_core/lib/src/history/history_repository.dart) use field allowlists. Tests and process observations cover endpoint-free Diagnostic, saved configuration, History, safe export, and safe errors. |
| Cancel | Acknowledging Cancel records intent. `FiniteDeviceCheck`, the recording adapter and `WorkerDispatcher._runCheck` / `_record` track actual task settlement, transport/session release, and observer termination before returning the gate. The adapter and [worker tests](../../apps/meshchan_app/test/diagnostic_worker_test.dart) exercise held cleanup, observer failure, and gate quarantine when release is unknown. |
| Normal Quit | Worker cleanup yields a `ReleaseReport`. The [controller](../../apps/meshchan_app/lib/runtime/controller.dart) processes `ReleaseAcknowledged` and observes the independent isolate exit. [Device Quit](../../apps/meshchan_app/test/device_quit_test.dart), [Diagnostic Quit](../../apps/meshchan_app/test/diagnostic_quit_test.dart), [runtime shutdown](../../apps/meshchan_app/test/runtime_shutdown_test.dart), and [timeout](../../apps/meshchan_app/test/runtime_timeout_test.dart) cover active work, late or lost acknowledgments, actual release, and pending requests and receive ports. The process and VM receipts independently cover normal exit and database reopen. |

The retained 2B.4 and 2B.6 host process receipts each show six owned peer
EOFs, three matching run IDs across execution and independent reopen, and
Quit with an active Check, resources released, worker exited, and zero
pending requests and receive ports. These processes did not launch AppKit.
The retained arm64 VM receipt covers the signed Release GUI, explicit
selection without a device, frozen Check history, Check → recorded Ping,
active Cancel, and normal Quit. Four guest peers saw client EOF. The
independent post-exit History and export match the retained Ping run ID and
report SQLite `quick_check=ok` and schema 1. Check → Ping on this owned
guest fixture establishes local product behavior. O3, stale server reply
attribution, cross-interface inbox ownership, RF, and remote quiescence
require observations from the real deployment.

## Original step 9 deployment qualification

The controlled scope is the recorded literal LAN listener, Repeater
`1.1.5.dev231`, Core `1.1.4.dev9`, exclusive single-product-client
procedure, `local`/`link` Fabric and an independent Heltec V4.3 on MeshCore
1.18.0. Installed version metadata agrees with the reviewed source.
Installed service bytes and complete modem firmware identity remain
unbound. The [per-product record](phase-2b6-integration-regression.md#artifact-identity-and-applicability)
identifies the native CLI, signed App, and source-only development peer.
Other openHop builds, WebSocket, native Wi-Fi/Ethernet, and serial bridges
need their own qualification.

The early 2B.5 summary had 15 qualifications. The merged #67 replay had
nine. The historical 2B.6 replay and this reconciliation's exact-merge
offline replay have **eight qualified workflows across eight plans**.
They are the exclusive initial start, CLI Info, the r2 10-second Watch,
controlled ERR, exact Ping, Respond, recorded CLI History/export, and the
C11 Cancel retest. Both 2B.6 replay results retain **20 known application
sends and a 21-send upper bound**. A local write, protocol OK, RF
transmission, and receiver delivery are independently counted or observed.
The first C11 failed, and attributed server TX continued after local close.

| Open item | Retained evidence and condition |
| --- | --- |
| Historical App inventory | The five retained App sidecars have no registry digest. The exact-merge replay retains the observations and withholds qualification of all historic live App workflows. A1 had passed the merged #67 evaluator. A current bundle hash establishes the bundle today and cannot establish the historical ingestion. |
| A2 reservation | `A2-app-diagnostic.r2-f327` retains a failed counterpart, no matching App closure, and an App case marked `NOT_RUN` in the summary. Its send accounting is 0 known / 1 upper, with the send allocation and Companion ownership open. The missing closure supplies no evidence that the App sent nothing or released ownership. The later exact recorded A2 observation cannot settle this reservation. |
| C3 and C5 | The original C3 receiver guard stopped the initiator. C3 retest and C5 retain local protocol observations and remain `UNVERIFIED`. Native Listen channel, type, and length or an RF RX event cannot establish which payload was delivered. No `raw-rf` intake or independent listener-delivery candidate was found in the documented registry and evidence roots. A qualifying receipt must bind actual `0x1B` delivery to the original invocation, delivery time, datagram index, and observed payload digest. Original dependencies and start gates still apply. |
| C10 and r5 Watch | C10 wrote PING, had no OK or in-product matched PONG, exited with sending-stage `responseTimeout`, and cleaned up locally. Independent historical evidence supports a missed response window. Airtime start and duty-cycle causation are unknown. The unclosed earlier reservation leaves the r5 start `UNCONFIRMED`. The r5 60-second Watch contributes direct `0x09` observations. The r2 10-second Watch retains the qualification. Some empty `0x0A` and `0x83` evidence is inferred from receive behavior. |
| O3 and App scope | The retained App attempts used separately reported server boundaries. Ordinary Check → Diagnostic needs a continuous attributed ordering for the previous Check and the next Diagnostic on the real deployment. O3 remains deferred and unqualified. |
| Finder first LAN connection | Unverified. The actual live App executable was launched by an already-authorized host application. A separately scoped run needs an identified signed App, the relevant initial Local Network permission state, and Finder-attributed prompt and outcome. |
| Product/deployment identity | Bind installed configuration and observed version metadata separately from service and firmware bytes. Bind each product to its source/patch and full bundle inventory. Shared version strings do not establish equal bytes, historical receipt binding, or new qualification. |

The December 1 operator deferral of live C12 and O1–O5 stays in force.
The replay's blocked placeholders and O6's software result supply no live
disposition. These are the retained conditions for a separately authorized
resumption. [2B.5 inputs still required](phase-2b5-tcp-deployment.md#inputs-still-required)

| Deferred case | Independent evidence needed |
| --- | --- |
| C12, live fault | A reviewed authorized method limited to the identified test socket after Watch readiness, or a separately scoped modem-loss method that demonstrates that session's failure. Timestamp the action and retain product classification, expected exit, and cleanup. The synthetic CLI loopback exercises a local disconnect. |
| O1, running command | Attribute command and reply to their issuing connection, or prove admission stayed blocked until remote disposition. Replacement is unsupported during unresolved work. |
| O2, queued reply | Identify the old reply owner and observe enqueue, write to that owner or discard, or prove enforced admission held until disposition. |
| O3, ordinary Check → Diagnostic | Attribute Check origin, reply disposition and server quiescence before admission, then attribute Diagnostic replies to its own connection. Two independent starts leave this ordering untested. |
| O4, manual retry | Prove isolation between attempts or enforce and observe an admission hold until disposition. Retry after unresolved work is unsupported. |
| O5, cross-interface ownership | Attribute command origin and reply destination, enqueue/write/discard, and the other interface's reply or inbox disposition. Alternatively establish an effective admission boundary across enabled interfaces. Cross-interface isolation remains unverified. |

## Next limited acceptance package

### A1 objective and inputs

Prepare exactly one new `A1-app-check` with one preceding
`G1-exclusive-start`. A separately authorized read-only `G0-metadata`
receipt can document the inputs. A1 qualifies one signed App TCP Check
from an independently verified exclusive start. It uses one product TCP
connection, at most one DEVICE_QUERY and one APP_START on a successful
initialization, **zero application RF sends and zero inbox reads**. The
initialization commands can change Companion state. No counterpart is part
of A1. Future qualification is specific to the new attempt. Historic A1,
other App cases, O3, RF and Finder's first-access behavior require their
own evidence.

- **Candidate product.** Reuse the retained 2B.4 signed Release App at the
  planned path only while its checks still match. Build base
  `1185ea58729dcf4cd932f6976cd3a634ebcd3da3` plus patch SHA-256
  `6047f7ba93f7935337dcc9e15755601b36ab8030fd1e63fc59b2e6605083085a`
  matches the App production diff through the source commit
  `b0f4b8bcc4b06ac6d379dda761992335deaaf2ed`. The draft inventoried 29 files
  and 12 internal symlinks with digest
  `c87baaa28c5a68ac11ef4897f0acdb72d1d9d01985785f5109b3caadc7597c57`.
  Strict all-architecture signature verification passed on disk.
  Identifier `org.meshchan.meshchan`, local ad hoc CDHash
  `ef80d563e1661014bdefe9dcfcaef842e4ac03fd`, and Release entitlements
  empty in the historical build record. This is the intact candidate
  today. No product was built or launched for the draft.
- **Execution host and deployment.** The proposed host alias
  `macos-arm64-host` refers to this macOS 27.2.1 (26B131) arm64 Mac.
  The public deployment alias is `openhop-direct-tcp`. Confirm the actual
  host, signed App launch context, installed service/configuration and
  firmware facts or unknowns, and effective boundary, ACL, client slot,
  idle window, and full interface set for the selected deployment. Put the
  authorized literal address and port in the private input's
  `target.host` and `target.port`. Keep the old product and deployment
  identities separately traceable.
- **Actual planner blockers.** A1 reports `target.host`, `target.port`,
  `interfaces[1].control` (the template's other interface), and
  `network.clientSlotPolicy` missing. G1 reports both target fields,
  `interfaces[1].control`, and `observation.remoteQuiescence` missing.
  Replace the template list with the actual complete interface/client
  set. Document each other interface's exclusion, isolation, or disabled
  state, and the independent source used to establish zero pending commands
  and queued replies. Confirm the deployment metadata for the claimed
  scope even where it does not affect the A1 case's structural readiness.
- **Admission beyond planner readiness.** The missing list does not carry
  the operator's plan-SHA-bound authorization, a bounded window, synthetic
  inbox consent for G1, or actual server-state evidence. Bind authorization
  to A1 with zero application sends, zero inbox allowance, replacement
  disallowed, and no faults or counterpart. Reserve only the reviewed
  G1/A1 scope. The historical A2 reservation currently blocks another
  same-deployment start in the reconciled archive before a new G1 or
  quiescence option is considered. Seek an independently attributable
  closure for that exact reservation, including actual start/end or
  independently evidenced abort, the matching target, send count, and
  disposition. A new G1 cannot clear the reservation, and `retest` cannot
  clear it by minting a new ID or data directory. Keep the same scope blocked
  while these conditions are unresolved.

If an execution cannot be recovered, the [existing recovery rules](../tcp-deployment-acceptance.md#gates)
require independent confirmation of real processes and server state,
current authorization, and a fresh G1 for an independently established
new scope. Confirm that the proposed scope is genuinely independent and
its own ledger and dependencies allow admission. A new path, socket, G1,
or omitted plan supplies no such independence. Preserve the old archive,
relevant plans, and the unresolved accounting. If the boundary cannot be
demonstrated, A1 stays blocked.

### Planner and review

Use the [existing input schema](../examples/tcp-deployment-acceptance-input.example.json)
with canonical private paths outside the checkout and a fresh run ID. The
retained draft is owner-only and derives from that example. It uses null for
the endpoint and facts that have not been confirmed. It proposes 5 s per
command, 15 s total initialization, 0 ms startup delay, and a 10 s observation
margin. The margin is for the reviewer's stop decision. It supplies no App
watchdog, cancellation proof, or new cleanup deadline.

```sh
MESHCHAN_PYTHON=/opt/homebrew/bin/python3
"$MESHCHAN_PYTHON" tool/tcp_deployment_acceptance.py prepare \
  --input "$MESHCHAN_PRIVATE_INPUT" --output "$MESHCHAN_NEW_PLAN_DIRECTORY"
"$MESHCHAN_PYTHON" tool/tcp_deployment_acceptance.py validate \
  --plan "$MESHCHAN_NEW_PLAN_DIRECTORY/plan.json"
"$MESHCHAN_PYTHON" tool/tcp_deployment_acceptance.py validate \
  --plan "$MESHCHAN_NEW_PLAN_DIRECTORY/plan.json" --case A1-app-check
```

All three commands ran successfully on Python 3.15.2. The private
`plan.json`, `commands.txt`, `missing.json`, and both validation reports
were retained. Plan SHA-256
`2aa91d83fb257197b4baa036738c9b36567ccfbd70207e7585dc557e3ea8a7aa`
has `planStatus: draft`, `validated: true`, `networkAccess: false`, and A1
and G1 are both `ready: false`. There are 44 missing fields across the
catalog. Only metadata and reused O6 report structurally ready. The catalog
currently has no planned application sends. A later plan may remain
`draft` while A1 and G1 are structurally ready. An unrelated CLI bundle, RF
counterpart, and RF inputs are outside this first window. Treat
`commands.txt` as review material. The full catalog carries no authorization.

### Future operator sequence after admission

1. Confirm the exact planned App bytes/signature, private target, isolated
   data directory, and authorization using the
   [existing authorization format](../examples/tcp-deployment-authorization.example.json).
   Establish the applicable history boundary and start an approved independent
   server observation before A1, covering the previous disposition, G1, and
   this attempt with no gap. Record the interface exclusions, latest
   attributable idle observation with zero pending commands and queued
   replies, synthetic inbox consent, and UTC G1 window. Ingest the plan-bound
   G1 receipt using the existing schema, and reconcile the start conditions
   before operating the App. Historical source and software results alone
   cannot open a live window.
2. On the named host, open the signed Release App with `--data-dir` pointing
   to its private data directory. Select TCP on Device, enter the planned
   literal Host and Port, confirm the Check budgets, and press Start once.
   A1 uses the manual App entry point. The case catalog defines no CLI
   `execute` invocation for A1. Correlate product target kind/alias, timestamps, and
   initialization with independently attributed server admission and
   the same connection's command/reply handling.
3. Observe successful Check session cleanup, observer termination, and gate
   release separately. Record the server-observed disconnect and remote
   disposition independently, retaining the clock and attachment
   attribution. Stop the window after this attempt. If admission, eviction,
   observation coverage, command or initialization timing, cleanup, worker
   release, or remote disposition is ambiguous or fails, preserve that
   observed outcome and do not retry or start another case. If the Check
   is still active after the planned initialization plus observation margin,
   stop advancing the window, request the normal bounded operation's Cancel
   if needed, and keep watching actual cleanup. Count Cancel, a forced
   reclaim, or unknown remote disposition according to its observed outcome.
   If a precondition blocks Start, record the blocker and keep the case
   unstarted. Only record an App attempt span when it is observed.
4. Save a new `kind: app` [version 1 receipt](../tcp-deployment-acceptance.md#receipts)
   with `caseId: A1-app-check`, `planSha256`, `deploymentDigest`, actual
   UTC start/end, `touchesCompanion: true`, truthful
   `unresolvedRemoteWork`, independent attribution, and full SHA-256 for
   each retained attachment. Include `body.app` inventory and codesign
   observations with `developmentTransport: false` and `fakeProbe: false`,
   plus `targetAlias`, actual `appSends`, and
   `check.initializationCompleted`, `targetKind`, `sessionCleanup`,
   `observerCleanup`, and `gateReleased` under `check`.
5. With the planned bundle still available, use `ingest --plan "$PLAN"
   --case A1-app-check --evidence "$EVIDENCE" --receipt "$APP_RECEIPT"`.
   Ingestion validates attachments, remeasures the complete planned bundle,
   and retains the receipt and attachments. It writes version 2
   `app-integrity.json` with planned and observed inventory digests, plan
   digest, receipt ID and digest, time and result. The append-only registry
   binds the receipt and the sidecar's `appIntegritySha256`. Keep all of
   these with the plan. Then run `summarize` into a fresh output path,
   explicitly including every relevant original and retry plan for the
   archive. Read integrity, the A1 verdict, workflow status, ledger,
   application send counts and unsettled work. Keep the new receipt and
   summary traceable to this attempt and the actual App identity.

### Later cases and minimum independent evidence

- **A2.** Requires a passing A1 for the same App source/inventory, G1 and
  the applicable independent start boundary, approved RF topology, route
  and channel inputs, and one authorized counterpart. Follow the
  [App case procedure](../tcp-deployment-acceptance.md#app-cases). Start the
  counterpart first through the case-gated executor. Its start reserves the
  App's send and Companion ownership. Budget at most one App PING and one
  counterpart PONG. Bind the plan's IDs and exact content to the overlapping
  counterpart response, the App's acceptance and cleanup, and the saved
  run ID in History and safe export. Retain the matching App closure even
  if the App was aborted without sending. Uncertain disposition or an
  outstanding reservation blocks later admission. Independent A1 and A2
  starts supply their own case evidence. O3 still requires its specific
  continuous ordering.
- **A3 and A4.** Use current G1/start evidence. For A3 establish that the
  operation was still active when canceled, the cancellation result, actual
  cleanup and gate release. For A4 Quit with active work and observe
  resource release, release acknowledgment, actual worker exit, pending
  requests/receive ports at zero and app process exit 0. Reopen after owner
  exit without copying an active database. Check schema 1, integrity, and
  a passing A2's actual run ID in both History and export. The evaluator's
  A2 reopen dependency is additional to A4's explicit G1 gate.
- **C3 and C5.** Require G1, passing C1 for the same CLI product, a valid
  start, and a controlled RF path with explicit inbox consent. The
  preferred historical follow-up is a genuinely retained independent
  listener-delivery observation for the original invocation. Use the
  [existing raw datagram format](../tcp-deployment-acceptance.md#native-raw-datagram-observations)
  for the first intake. Where a raw RF receipt already exists, use the
  supplement format and preserve both receipts and their relationship.
  Match invocation ID, time, index and digest from the observed delivery.
  When that observation was never captured, a future authorized retest
  must observe it independently. Planned bytes or an RF-only capture leave
  the listener-delivery question open.

## Original step 10 source delivery and release status

[Merge CI run 46871976665, attempt 1](https://github.com/007pig/meshchan/actions/runs/46871976665)
reported success for `check` and `macos-app` at the exact merged SHA.
The macOS App worker process and native CLI deployment loopback passed in CI.
The macOS contract retains `tcp_process`, `native_cli`, and
`tcp_deployment_loopback` in order. These CI checks exercise software with
owned fixtures. The 2B.5 signed App and CLI have their own measured bytes and
deployment scope. The [CI evidence contract](../releases/phase-1e8-ci-retention.md)
covers the job reports, logs and workflow bytes with 30-day artifact
retention.

Both merge-run evidence ZIPs were available. The outer SHA-256 and sizes
match GitHub's metadata. The repository verifier checked the report identity,
workflow bytes, and all required log sizes and hashes for each job.

| Job | Artifact ID | Size (bytes) | SHA-256 |
| --- | --- | ---: | --- |
| `check` | `15600166426` | 42,520 | `188d14d800e7691aae7e986ff4cbc5c2ce54e363cd0f66f6005bef0012069a6c` |
| `macos-app` | `15598902881` | 62,947 | `63f33ded26223110c261eb31d98072b736759d9ba13fe6463d9d352cfb298a4f` |

The [PR run 46862539788](https://github.com/007pig/meshchan/actions/runs/46862539788)
reports success for head `5e64b49` on its generated merge checkout
`c92eb5d92955db21a820e3fcc0908d8731eefb34`. The merge-run artifacts above
are from the separate push of `a9bd8bf`. The locally retained 2B.6 CI
snapshot for run `46774594151` belongs to the earlier PR head `496c961`.

GitHub's release list and tag ref identify
[`v0.1.0-rc.1` public Build 10](https://github.com/007pig/meshchan/releases/tag/v0.1.0-rc.1)
at `c5cd5021da5e62c60127678b650d970721263296`. The public macOS arm64 DMG
predates 2A and 2B and has USB product access. The 2B source has explicit
TCP with the same App `0.1.0-rc.1+10` and CLI `0.1.0-rc.1` strings.
[Build 10 publication record](../releases/phase-1e12-publication.md)

## Evidence reviewed in this reconciliation

- **Contract and Link.** Reviewed the committed 2B.1 ledger alongside the
  current source and committed 2B.2 report. The original 2B.2 final and
  review-fix directories were absent at the recorded locations. The
  retained 2B.4 full Link receipt shows 345
  passing tests, including the unchanged TCP suite.
- **CLI and App software.** Checked the retained 2B.3 native process report
  (124 expected exits), and selected 2B.4 App, Link and Core logs
  (296, 345 and 364 passing). Read the original 2B.4 host default-worker
  process and VM records, and the 2B.6 App process receipt and independent
  reopen projection. The original 2B.4 VM `acceptance.json` matches
  recorded SHA-256
  `7c23cc3045730399e8850211fa0849a39be56a18d6da3315e85424e35b55a271`.
  Compared the retained App source patch with the corresponding Git diff,
  verified the complete bundle signature, and remeasured the inventory
  through `prepare`. The historical complete signed development probe
  remains unavailable in the 2B.4 record, and that probe does not supply
  the production App evidence above.
- **Deployment archive.** Read the original retained 2B.5 archive and
  eight plans with the final merged evaluator because the historical
  replay snapshot preceded the final #68 review fixes. The retained
  historical summary matches its recorded SHA-256
  `17f51dfaef1e23d9657add3a17b91ba4d2955a5e7a0c0731a5d4fe92f4fad4b7`.
  The exact-merge evaluator SHA-256 is
  `184e4acb20af5a37ad96402c51aca41b61d883ee009fc8fcae2ac352e8758472`.
  The existing guarded `run-offline.py` invokes the merged
  `tool/tcp_deployment_acceptance.py summarize --evidence "$ARCHIVE"`
  with all eight repeated `--plan` arguments from the retained
  `plan-paths.txt` and a new `--output` path.
  It blocks socket creation, name lookup and child launch. It exited 0
  with no integrity problems. All summary fields except `generatedUtc`
  match the historical summary. The new private
  summary SHA-256 is
  `96547cc1b3676e4d1a774bbe780584811b3cb3a2985c0aa9915def2698c9fec3`.
  Checked unchanged input hashes for the registry, eight plans, old and
  current evaluator bytes, and prior summary. All eight archived plans
  recorded canonical evidence paths and were supplied unchanged. The
  archive was read in place. The guide separately describes how
  `summarize` can read legacy plans using a symlink path while `validate`
  and registry writes require a canonical root. Exit 0 means the integrity
  checks passed. The verdicts and unresolved accounting above describe
  the result.
- **Hosted CI and public release.** Used `gh api` to read the current branch,
  PRs, release/tag, runs, jobs, and artifact metadata. The two exact merged
  run downloads passed `shasum -c -a 256` and
  [`verify_job_zip`](../../tool/ci_evidence.py) on Python 3.15.2, including
  checked-in workflow, capture-tool, and lockfile hashes. PR run status
  came from GitHub metadata. The public DMG was identified through the
  release and tag metadata and its publication record.
- **Retained integration tests.** Read the original 2B.6 logs for the 76
  focused acceptance tests, 27 CI contract and caller tests, and 831 full
  Python engineering tests. The retained logs report success at their
  recorded local source. The merge-run job evidence above covers its own
  exact checkout.
- **Document checks.** RDoc parsed the three changed Markdown files. A
  dedicated Python check verified UTF-8/LF, table structure, fenced blocks,
  relative link destinations and heading anchors, and all ten steps in
  order. `bash -n` and `jq -e .` checked fenced shell and JSON examples.
  `git diff --check` and the separate whitespace check for the new file
  reported no errors.
- **Toolchain and scope.** New offline Python commands used
  `/opt/homebrew/bin/python3` (3.15.2, resolving through
  `/opt/homebrew/opt/python@3.15/bin/python3.15`). The existing SDK cache
  identifies Flutter 3.50.0 at `/opt/homebrew/share/flutter`. Bundled Dart
  reported 3.14.0 stable at `bin/cache/dart-sdk/bin/dart` within the SDK.
  No new product execution, tests, VM run, deployment access, USB or RF
  observation, DNS resolution, receipt ingestion, package, or release was
  required or performed. Historical test passes above are retained
  observations.

The reconciliation delivers the original-plan mapping, a corrected delivery
entry and a planner-validated A1 draft. No reproducible product or evaluator
defect emerged from the reviewed paths. Product, acceptance tool, CI and
historical records remain at their delivered revisions. Explicit TCP can be
handed off as source. The [2C–2F handoff](../releases/phase-2b-delivery.md#handoff-to-2c2f)
carries the independent release and deployment limits, including pending
admission and ownership for retry, reconnect and switching. Select each
next phase by its own scope. The deferred deployments do not create a
blanket prerequisite for BLE.
