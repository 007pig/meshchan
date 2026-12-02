# Phase 2B direct TCP source delivery

Phase 2B delivers explicit direct TCP in the product CLI and macOS App,
repeatable hardware-free regression checks, and a deployment acceptance tool
that evaluates retained evidence offline. Deployment qualification covers
specific workflows on one controlled openHop deployment. The
[2B.6 integration record](../validation/phase-2b6-integration-regression.md)
identifies each product and plan, the observed local and CI checks, and
the evidence limits.

The original plan has ten steps. The six delivery batches below retain the
labels `2B.1`–`2B.6` and the PR history from #63 through #68. Original
steps 7 and 8 were both delivered in batch `2B.4` (PR #66). They cover App
TCP selection and Device Check, and App diagnostics, Cancel, and Quit,
respectively. The [original plan reconciliation](../validation/phase-2b-original-plan-reconciliation.md)
maps all ten steps and records the remaining deployment work.

## Software implementation and regression

| Delivery batch | Delivered | Evidence |
| --- | --- | --- |
| 2B.1 | Direct TCP contract, typed target, lifecycle and ownership rules, and first deployment qualification ledger. | [Contract](../protocol/tcp-transport.md) · [Frozen ledger](../validation/phase-2b1-tcp-contract.md#first-deployment-qualification) |
| 2B.2 | Production stream adapter and default factory, with framing, time budgets, bounded input, and release and local event ownership checks. | [Transport validation](../validation/phase-2b2-tcp-transport.md) |
| 2B.3 | Explicit TCP in `info`, `watch`, and finite `datagram send/listen/ping/respond`, including recorded and unrecorded datagrams, safe projections, and complete native bundle checks. | [CLI validation](../validation/phase-2b3-cli-tcp.md) |
| 2B.4 | Session-local App target selection, captured attempt identity, shared device gate, Check, recorded Ping/Responder, Cancel, and normal Quit with observed worker exit. | [App validation](../validation/phase-2b4-app-tcp.md) |
| 2B.5 | Plan-bound execution, independent receipts, offline evaluation, preserved retries, and scoped real deployment evidence. | [Acceptance guide](../tcp-deployment-acceptance.md) · [Deployment record](../validation/phase-2b5-tcp-deployment.md) |
| 2B.6 | Offline integrity regression and stricter App evidence binding, macOS CI gates for App TCP and complete native CLI deployment loopback, and historical evidence reconciliation. | [Integration record](../validation/phase-2b6-integration-regression.md) · [Test instructions](../testing.md#tcp-integration-and-ci-evidence-2b6) |

The App and CLI use fresh transports and single-use sessions. Core keeps
SQLite schema `1` and its existing recording and recovery semantics. App
and CLI History and safe export exclude TCP endpoints. Independent process
checks reopen the closed database to verify the retained results. App
worker and native CLI loopback checks provide local protocol and release
evidence. The App process check runs without a GUI. The C12 loopback fault
is synthetic. Use the integration record for the exact checkout, CI run
and artifact status.

## Using direct TCP

- **CLI.** Supply `--tcp-host <host> --tcp-port <port>` once per invocation.
  The six Companion commands accept either this pair or a USB `--port`.
  `ports` and `port-check` are USB diagnostics. The
  [CLI guide](../cli.md#connection-selection) has documentation-address
  examples and explains output, exit codes, and recording.
- **App.** On Device, select TCP and enter Host and Port. Start one finite
  Check or use the selection in Diagnostics for a recorded Ping or Responder.
  Diagnostic has its own parameters and can start without a prior Check.
  The target stays in the App session, freezes for each Start, and is absent
  from saved presets and run exports. [App guide](../../apps/meshchan_app/README.md#explicit-finite-device-checks-1d6)
- **Deployment.** Use raw direct TCP on a controlled network with deployment
  access controls and an independently known quiescent, exclusive start.
  Prefer the qualified literal address procedure. A DNS name needs an
  independently verified eligible address on each host. Receive operations
  share the Companion inbox and can consume entries beyond their filters.
  Check access, inbox consent, and operation budgets before starting. Read
  local write, protocol acceptance, RF or peer receipt, cleanup, and
  persistence as independent results. [TCP contract](../protocol/tcp-transport.md#deployment-qualification)

## Controlled deployment qualification

The scope is Repeater `1.1.5.dev231`, Core `1.1.4.dev9`, the recorded literal
LAN endpoint, the one-product-client exclusion procedure, and `local`/`link`
Fabric with an independent Heltec V4.3 on MeshCore 1.18.0. The installed service
reported version metadata consistent with reviewed source. The installed
service bytes and the modem firmware remain incompletely identified. Apply
the result to the inventoried products and topology in the
[deployment record](../validation/phase-2b5-tcp-deployment.md#product-identity).

- **Qualified scope.** The current replay verifies a known-quiescent exclusive
  first start, CLI Info, the r2 10-second Watch, controlled ERR, exact Ping
  and Responder across the recorded zero-hop Direct route in both directions,
  recorded CLI History/export, and the C11 Cancel retest. The earlier C11
  attempt failed and attributed server TX continued after local close.
- **App observations.** The historical signed App record preserves Check,
  recorded Diagnostic, Cancel, and normal Quit/reopen observations. The
  App runs used separately reported server boundaries. They provide no
  combined O3 result for ordinary Check → Diagnostic without an intervening
  independent boundary. The final 2B.5 evaluator accepted A1 Check only. An
  A2 counterpart reservation lacks a matching App closure and blocks
  qualification of later dependent cases. The 2B.6 evaluator requires a
  registry digest for the ingest-time App inventory record. The original
  sidecars lack registry digests. Current evaluation withholds A1
  qualification and keeps the original Check observation and send accounting.
- **Raw datagrams and response budgets.** C3 retest and C5 preserve local
  protocol observations and need independent evidence tying the planned
  payload to the listener. C10 wrote PING, had no OK or in-product matched
  PONG, exited with sending-stage `responseTimeout`, and cleaned up locally.
  The peer and server evidence supports a missed budget window. Airtime start
  and duty-cycle causation are unknown, and the unresolved App reservation
  prevents C10 qualification. The r5 60-second Watch directly observed
  `0x09` and lacked a qualified start. Some evidence for empty `0x0A` and
  `0x83` is inferred from the receive loop.
- **Accounting.** The 2B.5 intermediate summary had 15 qualified workflows.
  The final merged PR recorded nine, with 20 known application sends and a
  21-send upper bound across eight plans. This is application-level accounting
  across failed, canceled, and successful attempts. Delivery, OK, and RF
  transmissions each require their own observations. See the
  [2B.6 reconciliation](../validation/phase-2b6-integration-regression.md#offline-replay-of-the-controlled-deployment)
  for eight qualified workflows and the preserved 20 known sends and
  21-send upper bound.

The scope ends at that deployment and procedure. WebSocket, native Wi-Fi or
Ethernet, serial bridges, and other openHop builds need separate qualification.

## Deferred and unsupported workflows

On December 1, 2026, the operator deferred live C12 and O1–O5. Fixed waits,
local close, a free App gate, new sockets, and process exit establish no
remote quiescence. Resume only under a current authorized window and the
evidence conditions below. A server change creates a new deployment identity.
[2B.5 inputs still required](../validation/phase-2b5-tcp-deployment.md#inputs-still-required)

| Item | Status | Evidence needed to resume |
| --- | --- | --- |
| Live C12, controlled disconnect | Deferred. The native CLI passed the synthetic loopback. | Review a precise fault method that closes or fails only the identified test socket after Watch readiness. Retain the independent fault and timing receipt, product failure classification, and confirmed cleanup. |
| O1, running command | Deferred. Replacement is unsupported. | Attribute the command and its reply to the issuing connection, or establish an enforceable admission hold until remote disposition. |
| O2, queued reply | Deferred. Replacement is unsupported. | Identify the old reply owner and observe enqueue, write to that owner or discard, or prove that enforced admission waits for disposition. |
| O3, ordinary Check → Diagnostic | Deferred and unqualified. | Observe Check command origin, reply disposition and server quiescence before admission, then bind Diagnostic results to its own session. |
| O4, manual retry | Deferred. Retry after unresolved work is unsupported. | Establish reply isolation between attempts or demonstrate enforced admission until remote disposition is known. |
| O5, cross-interface ownership | Deferred. Reply and inbox ownership are unverified. | Attribute command origin and reply destination, including enqueue, write or discard, and show inbox isolation or an effective admission boundary across enabled interfaces. |
| Finder first LAN connection | Unverified. The live App ran from its executable and macOS attributed network access to the already-authorized host application. | Observe first LAN access from Finder with an identified signed App and relevant initial OS permission state. Retain the actual attribution and runtime outcome. |

## Release status and artifact identities

| Identity | Scope |
| --- | --- |
| Public macOS arm64 Build 10 | Frozen product commit `c5cd5021da5e62c60127678b650d970721263296`; USB product access. This remains the public download. [Publication record](phase-1e12-publication.md) |
| Current 2B source | Explicit direct TCP, App `0.1.0-rc.1+10`, CLI `0.1.0-rc.1`, SQLite schema `1`. The version strings are shared with the public cut. [Identity checks](../development.md#product-version-and-native-identity-1e2) |
| 2B.5 validation products | Separate CLI and signed App inputs, inventory digests, and scoped case evidence. Development peer and evaluator sources have their own identities. [Per-product mapping](../validation/phase-2b6-integration-regression.md#artifact-identity-and-applicability) |
| 2B.6 local and CI builds | Software verification products for their actual tested checkout. The CI snapshot captures workflow, report, and logs with 30-day artifact retention. Product byte identity and distribution require separate evidence. [CI retention](phase-1e8-ci-retention.md) |

Phase 2B delivers source and validation records. The public tag, Release,
and DMG remain the frozen Build 10 assets. The signing policy is
[`local-adhoc`](../../tool/release_signing_policy.json). Developer ID,
notarization, and stapling require a separate policy decision. Allocate a
new App build number when creating a changed distributable App.

## Handoff to 2C–2F

| Phase | Starting point and work |
| --- | --- |
| 2C, BLE | Reuse the typed `BleTarget`, fresh factory boundary, and App worker ownership from the [Companion architecture](../architecture/companion-connections.md#tcp-and-ble-adapter-handoff). Start from the [2A execution-location decision](../validation/phase-2a4-ble-worker.md#execution-location-decision), with root-owned native plugin operations and worker-owned proxy/session. Verify production admission, full Companion frame capacity, actual device behavior, and affirmative release. |
| 2D, saved connections and migration | Start from the current explicit session-local selection, separate operation presets, and SQLite schema `1`. Design saved selections and verify a data migration with earlier databases and safe History/export. [Data and privacy contract](../protocol/tcp-transport.md#data-and-privacy) |
| 2E, recovery and switching | Build on actual release, attempt identity and generation, and admission checks. Handle old-reply ownership, unresolved remote work and unknown local release independently before enabling retry, reconnect or switching. [Lifecycle contract](../protocol/tcp-transport.md#lifecycle-and-cleanup) |
| 2F, broader acceptance and engineering release | Expand device, firmware, service and RF topology coverage. Carry C12, O1–O5 and Finder first LAN access until the applicable phase and operator can supply the needed evidence. Use the [engineering release tooling](../development.md#release-tooling) and `local-adhoc` signing for distribution work. |
