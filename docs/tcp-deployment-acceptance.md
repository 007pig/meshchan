# Product TCP deployment acceptance (2B.5)

This guide qualifies the product CLI and the signed macOS App over direct TCP
against one explicitly identified openHop deployment. A result applies only to
the recorded service build, endpoint, client policy, interface set and RF
topology. It does not qualify other TCP services, WebSocket, REST/JWT
management, native Wi-Fi or Ethernet firmware, or serial bridges.
[Contract](protocol/tcp-transport.md#deployment-qualification) ·
[Reply ownership scenarios](protocol/tcp-transport.md#reply-ownership-and-acceptance-scenarios) ·
[First deployment ledger](validation/phase-2b1-tcp-contract.md#first-deployment-qualification) ·
[2B.5 record](validation/phase-2b5-tcp-deployment.md)

The [2B original plan reconciliation](validation/phase-2b-original-plan-reconciliation.md)
records current qualification, open reservations, and the next limited App
Device Check package. Review its [A1 admission inputs](validation/phase-2b-original-plan-reconciliation.md#a1-objective-and-inputs)
before preparing a new deployment window.

The 1B.9 [openHop development acceptance](openhop-acceptance.md) and its H0–H7
tools stay unchanged as historical USB and development-peer evidence. This
workflow uses separate formats and a separate tool.

## Tool and formats

[`tool/tcp_deployment_acceptance.py`](../tool/tcp_deployment_acceptance.py)
has these subcommands. Only `resolve` and `execute` perform network or process
I/O.

| Subcommand | I/O | Purpose |
| --- | --- | --- |
| `prepare` | Offline | Validate a private input and write `plan.json`, `commands.txt` and `missing.json`. Missing inputs produce a `draft` plan with blocked cases and no argv. |
| `validate` | Offline | Rebuild every ready case from its recipe and compare argv, budgets, content, peer configuration and send ceilings. |
| `retest` | Offline | Derive a one-case plan with new test IDs, content and data directories. The original invocation stays in the evidence. |
| `resolve` | DNS only | Check that a `single-address-verified` name resolves to the plan's one pinned address on this execution host. |
| `execute` | Product processes | Run one authorized CLI case, or the counterpart of one App case, after every gate passes. |
| `ingest` | Offline | Register a metadata, exclusivity, quiescence, ownership, App, raw RF, response-budget or fault receipt with hashes of attached files. |
| `summarize` | Offline | Reconcile the registry with retained files and compute case verdicts, workflow status, capability claims, send totals and ledger statuses. |

The formats are `meshchan-tcp-deployment-input`, `-plan`, `-authorization`,
`-receipt` and `-summary`, each at `formatVersion` 1. They are independent of
the CLI `schemaVersion`, the SQLite schema and the H0–H7 plan. Each tool
rejects the other's files.
[Input template](examples/tcp-deployment-acceptance-input.example.json) ·
[Authorization example](examples/tcp-deployment-authorization.example.json) ·
[Receipt example](examples/tcp-deployment-receipt.example.json)

## Prepare the products

Reuse an existing product only when its source and bytes are both established.
Build a new one when production source changed or provenance is unclear.

```sh
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
PY3=/opt/homebrew/bin/python3
PRIVATE=$(mktemp -d /private/tmp/meshchan-2b5.XXXXXX)   # outside the checkout
export PATH="$(dirname "$DART"):/usr/bin:$PATH"           # Apple toolchain for native hooks
(cd apps/meshctl && "$DART" build cli --target=lib/src/meshctl.dart --output="$PRIVATE/native/cli")
APP=/path/to/signed/Release/Meshchan.app
/usr/bin/codesign --verify --deep --strict --all-architectures --verbose=2 "$APP"
/usr/bin/codesign -d --verbose=4 --entitlements :- "$APP"
```

`prepare` hashes every file of the complete CLI bundle and App bundle. `execute`
re-hashes the CLI bundle before and after each case. `ingest` re-hashes the App
for each App receipt. Bundled symbolic links must resolve within the same
bundle so their targets are covered by the inventory. A changed byte stops
execution or fails the case.

## Write the private input

Copy the template to a private directory and fill it. The public template uses
documentation addresses and nulls. `prepare` reports documentation, example
and loopback hosts as missing, so a copied template cannot run.

| Section | Rule |
| --- | --- |
| `run` | Unique run ID, execution host or guest, and absolute evidence and data roots outside the checkout. Use the reviewed `evidenceRoot` for every registry write. |
| `target` | Explicit host and port with no default. `literal` requires an IP literal. For `single-address-verified`, supply the approved hostname and a concrete IP literal in `resolvedAddress`. Run `resolve` on each execution host before execution. Do not derive the target from a REST URL or an old USB path. |
| `deployment` | Each identity item has `value` and `source`. Leave unknown items null so they stay `UNKNOWN`. |
| `network` | Redacted binding, boundary, ACL, client-slot policy, and an idle timeout or observed lower bound. Historical `deferredSendSeconds` must exceed `budgets.shortResponseSeconds` to enable C10. This measurement is a planning input and does not change the deployment digest. |
| `interfaces` | Every interface and client of the Companion. Exactly one is the product TCP listener. Every other one must be `excluded`, `isolated` or `disabled`. |
| `topology` | Virtual Companion, bridge sender, modem, Fabric egress and counterpart radio. The counterpart must be physically independent. A logical node of the product modem is rejected. |
| `channels`, `routes`, `content` | Each side's local slots, operator confirmations of key and radio match (keys are never exported), separate forward and return routes, and the synthetic raw data type. |
| `budgets` | Explicit finite values. The product defaults are 5 s per command, 15 s initialization and 0 ms startup delay. Size the request and PING response budgets for the deployment's deferral without changing global defaults. Receiver windows must cover the guard plus the initiator task. |
| `coordination` | Receiver scheduling guard and test watchdog margin. Neither is a readiness or cleanup deadline. |
| `counterpart` | `usb-cli` (product `meshctl` over the counterpart's own USB port) or `openhop-peer` (the development peer with a secret reference, on a different Companion and modem). |
| `controlledErr`, `faults` | Optional reviewed methods. Without them the ERR and fault cases stay blocked. The ERR method is a well-formed send to a reviewed unconfigured slot, never a malformed frame. |
| `observation` | Independent sources for command origin, reply destination, enqueue/write/completion, remote quiescence and RF receipt. Local EOF, quiet waits and product success are rejected. |
| `products` | Complete CLI bundle and App paths with their source commits. |

```sh
"$PY3" tool/tcp_deployment_acceptance.py prepare --input "$PRIVATE/input.json" --output "$PRIVATE/plan"
"$PY3" tool/tcp_deployment_acceptance.py validate --plan "$PRIVATE/plan/plan.json"
```

Review `commands.txt`. It shows the exact argv of every ready invocation with
its expected exit, send ceiling and inbox ceiling. Do not paste these commands
into a shell.

For `single-address-verified`, the plan and its authorization cover both the
hostname and the pinned address. `resolve` checks that the hostname resolves
to that one address on the execution host. A failed lookup replaces any earlier
successful preflight on that host. Run `resolve` successfully again before
executing the plan. Product TCP invocations connect to the pinned address.
Use the same address for the App's TCP target. A change to the approved address
requires a new plan and authorization.

## Case matrix

| Case | Entry | Establishes | Expected exit | Send ceiling |
| --- | --- | --- | --- | --- |
| G0 | Metadata receipt | Current metadata from read-only management, configuration files or installed artifacts. Never behavior. | — | 0 |
| G1 | Exclusivity receipt | Bounded window, every other interface excluded, server idle from an independent source, synthetic inbox consent. Every product case depends on it. | — | 0 |
| O1–O5 | Ownership receipts | Reply ownership scenarios 1–5 from attributed server events. | — | Per test session |
| O6 | Reused | Local late-event isolation from 2B.2–2B.4. No deployment claim. | — | 0 |
| C1, C2 | CLI Info, Watch | Binary query/start, the TCP projection, finite Watch and cleanup. | 0 | 0 |
| C3 | Product send, counterpart listen | `0x3E` with associated OK and a forward RF receipt tied to this payload. | 0 | 1 |
| C4 | Product send to a reviewed slot | A real service ERR with its code. | 69 | 1 |
| C5 | Counterpart send, product listen | Complete `CHANNEL_DATA_RECV` retrieval and a return RF receipt tied to this payload. | 0 | 1 |
| C6, C8 | Product ping, counterpart respond | Exact PING/PONG and RTT, with synthetic and boundary-length content. | 0 | 2 |
| C7 | Counterpart ping, product respond | Empty-content PING answered by the product responder. | 0 | 2 |
| C9 | Recorded product ping, then History and export | Saved result with the same run ID after close. | 0 | 2 |
| C10 | Product ping with a short response budget | `responseTimeout` after a local write, one confirmed counterpart PONG and independently observed send deferral. | 69 | 2 |
| C11 | Product respond, SIGINT after counterpart PONG | Active Cancel with confirmed cleanup. | 130 | 3 |
| C12 | Watch with an authorized fault | Disconnect or modem-loss classification and cleanup, plus a fault receipt. | 69 | 0 |
| A1–A4 | Signed App receipts | Check, recorded Ping after Check with History and export, active Cancel, normal Quit and independent reopen. | — | A1 0, A2 2 (App PING and counterpart PONG), A3 1, A4 1 |

Send ceilings come from the actual argv: `send` and `ping` count 1, `respond`
counts `--max-responses`, and `listen`, Info and Watch count 0. A send whose
facts are missing keeps its full ceiling. Timeouts, cancellation and missing
OK never refund a send. Route capacity is computed per route. C8 uses the
smaller of the forward and return diagnostic capacities.

PING nonces come from the existing runtime. The tool adds no wire request ID
and does not change matching.

## Gates

`execute` refuses to start until all of the following hold. It checks them
before any process starts.

1. The plan validates and the case is ready.
2. An authorization file names this plan's SHA-256 and the case. The current
   time is inside its window. The remaining send ceiling covers the case, and
   the inbox limits and consent cover every invocation. The authorization is
   the operator's record. Neither `execute` nor a configuration boolean
   creates one.
3. The case has no earlier invocation under this plan. Use `retest` for a new
   attempt.
4. The evidence registry reconciles with the files on disk.
5. Every dependency has a PASS that ended before the case starts. A G1 that
   ended before the start must pass, and its window must cover the start.
6. Remote disposition is established since the latest earlier
   Companion-touching work. Use one of these:
   - no earlier work, or G1's own server-idle observation lies between that
     work's end and this start;
   - a passing `quiescence` receipt for this case observed between that work's
     end and this start;
   - O3 passed before this start, and the earlier work settled with cleanup
     and no dispatched command left without its reply.
7. The product bytes, and for the peer its sources and configuration, match
   the plan.

Registry writes use the canonical absolute evidence directory in the plan and
take its exclusive lock. `execute` holds the lock from the gate checks through
the final registry entry. A second execution against that root is refused while
the owner is active. `summarize` can read an archived evidence directory.

A legacy plan that recorded a path through a symlink, such as `/tmp` on macOS,
remains readable by `summarize`. Before `validate` or any further evidence
writes, prepare a new plan using the canonical path to the same directory and
obtain authorization for the new plan. Keep the existing registry and evidence
in that directory so the previous attempts can still be reconciled.

The same gate applies to an App counterpart run, and again after the fact to
every App receipt. `summarize` also re-checks each CLI PASS against the final
timeline. Work that is ingested later but happened earlier turns an affected
PASS into `UNCONFIRMED`. The current invocation is identified by its plan
and invocation ID, so a previous attempt with the same case ID remains on
the timeline. Verdicts, receipts and gates are scoped to one
`deploymentDigest`. Evidence for another deployment, including a modified
service, never satisfies this one.

Local EOF, a free App gate, a fixed wait, a new socket, process exit and REST
running state never establish quiescence. A watchdog reclaim is recorded as
abnormal and leaves release unconfirmed. It blocks the next case until a
quiescence receipt covers it. `execute` defers SIGINT, SIGTERM and SIGHUP: it
starts no new process and settles or reclaims the ones it started. A child
that fails to start is recorded as not started. A missing process record
reserves its full send ceiling and blocks further execution until evidence is
reconciled. If the executor itself is killed, its open invocation can never be
shown settled. After independently confirming the processes and server state,
prepare a new plan with a new evidence root, obtain authorization for that
plan, and collect a fresh G1 before continuing.

Receivers start first. For the development peer, `execute` waits for its
`peer_session_ready` or `peer_reception_active` event. The product CLI has no
ready event, so a `usb-cli` receiver gets only the declared scheduling guard,
recorded as `meaning: not readiness`. The initiator's actual outcome decides
the case. If the receiver exits or fails first, the initiator does not start.

## Receipts

Every receipt has `format`, `formatVersion`, `kind`, `caseId`, `planSha256`,
`deploymentDigest`, `startedUtc`, `endedUtc`, `touchesCompanion`,
`unresolvedRemoteWork`, `attribution` (`source`, `method`, `reference`),
`evidenceFiles` (`path`, `sha256`) and `body`. `ingest` validates the body
structure and every attachment hash before it writes anything. A receipt for
a different `deploymentDigest` is `UNVERIFIED`. A modified service is a new
deployment. `touchesCompanion` must equal the case definition: true for
ownership and App cases, false otherwise.

| Kind | Body |
| --- | --- |
| `metadata` | `rawCompanionOpen: false` and `items` such as `deploymentIdentity`, `endpointAccess`, `bridgeSender`, `clientSlot`, `inbox`, `interfaces`, `idleAndDutyCycle`, `rfTopology`, each with `method` and `observedUtc`. Only `management-read-only`, `configuration-file` and `installed-artifact` give `CURRENT_METADATA_VERIFIED`. |
| `exclusive-start` | `interfaces` with states covering every planned interface, `otherClientsExcluded`, `serverIdle` with zero pending commands and queued replies observed within the receipt span, `inboxConsent`, `window`. |
| `quiescence` | Case ID `Q-<label>`, `beforeCase`, and `remoteQuiescence` with `observedUtc` and zero pending commands and queued replies. |
| `ownership` | `mode` (`reply-binding`, `admission-boundary` or `exclusion`) and ordered `events` with `phase`, `owner` (`A`, `B`, `other`) and optional `destination`. |
| `app` | `app` (inventory SHA-256, `codesignVerified`, `developmentTransport: false`, `fakeProbe: false`), `targetAlias`, `targetAddress` for a DNS plan, `appSends`, and the case's `check`, `diagnostic` (with `localId` and `peerId`), `history`, `export`, `cancel`, `quit` and `reopen` observations. |
| `raw-rf` | For C3 or C5 with a native CLI listener, give `payloadSha256`, `transmittedUtc` and `receivedUtc` for the same planned datagram, plus `listenerEvidenceSha256` for the independent listener-delivery attachment. Follow [the native raw datagram guidance](#native-raw-datagram-observations). |
| `response-budget` | `deferredUtc` within the product PING invocation and `deferredMicroseconds` greater than the short budget, or `firstTransmissionUtc` after the product exits and before the counterpart exits. Attribute the deferral or first transmission to this PING and attach the independent evidence. |
| `fault` | `boundary` (`tcp-disconnect` or `modem-loss`) must match the plan and authorization. `actionUtc` falls after the executor observes Watch `ready` and before Watch exits. Attach evidence from the source named in the plan's fault method. |

Attribution sources are `server-instrumentation`, `server-log`,
`admission-boundary`, `controlled-capture` and
`operator-controlled-observation`. Quiescence and ownership need one of these.
`operator-report` and the local sources above are kept as facts but never
qualify a case.

### Ownership classification

The evaluator follows the 2B.2 fixture verdicts.
[Fixture scenarios](../packages/meshcore_link/test/tcp_ownership_test.dart)

- Any A reply or inbox entry written to or consumed by another owner is
  `UNCONFIRMED`, even when the product Session matched it as success. This is
  the negative control.
- An A reply enqueued for B and never discarded is `UNCONFIRMED`.
- If a required ordering is not observed, the result is `UNVERIFIED`.
- `reply-binding` passes as `reply-isolation`. `admission-boundary` passes as
  `constrained-admission` only when B is blocked while A has work and is
  admitted after A's replies are handled and remote quiescence is observed.
  The resulting qualification is limited to that constrained flow.
- For O5 `reply-binding`, observe the other interface dispatch while B is
  pending, B receive its own reply, and the other operation's outcome after
  its dispatch. Attribute that outcome to a reply written to `other`, a
  discarded reply owned by `other`, or an inbox entry owned and consumed by
  `other`.
- The `replyIsolation` ledger requires `reply-isolation` for O1, O2 and O4
  together with a passing O3. A `constrained-admission` pass can qualify its
  own workflow while `replyIsolation` remains pending.

Run these orderings on the real endpoint only in an authorized, test-only
session from a known starting state. Do not alter the service or bypass an
access control to create a replacement. Server instrumentation needs separate
approval and creates a new deployment identity.

## App cases

Run the signed Release App from its normal Device form on the host or guest
named in the plan. Do not use the fake probe, the development transport or
the CLI in its place. For a DNS plan, enter the pinned numeric address in the
App's Host field and record the same address in the App receipt's
`body.targetAddress`. For A2, start the counterpart first:

```sh
"$PY3" tool/tcp_deployment_acceptance.py execute --plan "$PLAN" --case A2-app-diagnostic \
  --role counterpart --evidence "$EVIDENCE" --authorization "$AUTH"
```

Enter the plan's `recipe.ids[0]` as the App's local ID and `recipe.ids[1]` as
its peer ID. Then record:

- A1: Check initialization, target kind and alias, session and observer cleanup,
  and gate release.
- A2: the planned IDs, recorded Ping exact PONG with local acceptance,
  cleanup, run ID, History visibility, and safe export with the run ID and no
  endpoint. The attempt must overlap the counterpart run.
- A3: Cancel while the attempt is active. If the attempt finished before
  Cancel, A3 does not pass.
- A4: Quit during active work. Record `resourcesReleased`, `workerExited`,
  `pendingRequests: 0`, `receivePorts: 0` and App exit 0. Reopen only after
  the owner exits, without copying an active database. Record `quick_check`,
  `user_version`, and the A2 run ID in History and export. A4 needs a passing
  A2.

App receipts pass the same start gate after the fact. An A2 Diagnostic after A1
Check without O3 or a quiescence receipt is `UNCONFIRMED`.
An App receipt with a failed start gate leaves remote disposition unestablished
for the next case, even if the App reports its own work settled. A later case
needs an independent server-idle observation after that App run and any
overlapping Companion work end.

Starting the A2 counterpart reserves the App's send allocation and Companion
ownership. Subsequent cases must wait for an independent App receipt from the
same deployment that records the reserved run's start, end and remote
disposition. Its `targetAlias` and, for DNS plans, `targetAddress` must match
the plan before either reservation can settle. A receipt can document an
aborted attempt with zero sends.
If the receipt leaves remote work unresolved, use the normal quiescence gate
after the recorded end. Report the actual App send count in `appSends`.
Reconciliation replaces the send reservation with that count. It retains
the full count when it exceeds the case allocation and marks the case `FAIL`.

## Server-side observation in practice

These practices come from the first openHop run. The
[2B.5 record](validation/phase-2b5-tcp-deployment.md#findings) has the
evidence.

- **Capture the log continuously.** The `/api/logs` buffer holds 300
  entries, which can be only a few minutes under RF traffic. Run a read-only
  `/api/logs_stream` capture for the whole window, reconnecting with
  `since_id`. Record id gaps, and keep hashed excerpts as receipt
  attachments. A buffer read is acceptable only when it still reaches back to
  the previous connection.
- **G1 needs positive idle evidence.** "No admission in the buffer" is not
  enough on its own. Use a `Push control data skipped: no client connection`
  line after the last admission, or the last client's clean disconnect. Also
  check the next product connection for an eviction line.
- **Quiescence.** The openHop frame server awaits each command handler before
  it reads EOF. Use `Companion client disconnected … empty_read` with no
  eviction since the previous start as the remote-quiescence basis. Never
  combine excerpts across an uncovered gap.
- **Inbox backlog.** Both the product Companion and a MeshCore counterpart
  queue ordinary channel traffic. A receiver with a 16-entry limit can stop
  on old entries before the test traffic arrives. With the operator's
  consent, run a short finite listen with a higher limit right before the
  case. Keep it outside the acceptance evidence root, and cover its connection
  with a quiescence receipt.
- **Cancel timing.** With Fabric `origin_tx=all`, the counterpart can
  receive the PONG before the responder's OK. The executor waits
  `CANCEL_SETTLE_SECONDS` (5 s) after the exact PONG before it signals. The
  verdict still requires a confirmed response with nothing pending.

Summaries list every attempt of a case across plan revisions and retests.
A placeholder from another plan never hides evidence.

### Native raw datagram observations

For native CLI listeners, C3 and C5 require the matching Listen event and a
`raw-rf` receipt for that attempt. Listen reports the channel, type and length.
A queued datagram can have the same values. The receipt ties the observed
transmission, RF reception and CLI delivery to the planned payload during the
attempt. Use the actual case ID, including any retest suffix, and the planned
`observation.rfReceipt` source. Compute `payloadSha256` from the observed
synthetic payload bytes.

Start with the common fields in the [receipt example](examples/tcp-deployment-receipt.example.json).
Set `kind` to `raw-rf`, replace the G1 case, times, attribution and attachments,
and supply this body with values from the independent observation:

```json
{
  "payloadSha256": "REPLACE_WITH_SHA256_OF_OBSERVED_SYNTHETIC_PAYLOAD_BYTES",
  "transmittedUtc": "2026-11-30T09:05:10Z",
  "receivedUtc": "2026-11-30T09:05:11Z",
  "listenerEvidenceSha256": "REPLACE_WITH_SHA256_OF_THE_LISTENER_DELIVERY_JSON_FILE"
}
```

Add the listener-delivery JSON file to `evidenceFiles` using its path and SHA-256.
The file contains exactly these four fields:

```json
{
  "invocationId": "REPLACE_WITH_THE_RETAINED_EXECUTION_ID",
  "deliveredUtc": "2026-11-30T09:05:12Z",
  "datagramIndex": 0,
  "payloadSha256": "REPLACE_WITH_SHA256_OF_OBSERVED_SYNTHETIC_PAYLOAD_BYTES"
}
```

The independent observer must see the actual `0x1B` delivery to that CLI
listener and correlate it with the specific NDJSON event. `datagramIndex`
counts only emitted Listen `datagram` events, starting at zero. Radio-only RX
and the local event's channel, type and length leave CLI delivery unproven.
Retain only the planned synthetic datagram's digest and attribution fields.
Keep raw captures containing ordinary chat out of the evidence.

When a run records how many Listen datagrams were emitted before the sender
started, evidence for any of those events is rejected. Historical runs without
that count can qualify with a valid independent listener-delivery observation.

For C3 with the development peer as the listener, its exact payload match
supplies direct evidence. An otherwise passing native C3 or C5 stays
`UNVERIFIED` until the matching receipt is ingested. Older RF-only receipts
remain readable and do not establish this qualification. `execute` can return
1 while the receipt is pending.

If an RF-only receipt was already ingested, use `ingest` again with the same
plan and case ID to add its listener-delivery evidence. Copy
`payloadSha256`, `transmittedUtc` and `receivedUtc` from the original receipt
and set the receipt span to cover the observed delivery. Attach the
listener-delivery JSON for the original invocation. The tool checks the
attachment against that invocation before registering the supplement.
Keep the original receipt and its attachments in the registry alongside
the supplement. Reconciliation checks the link and rolls back the
qualification if the original evidence is missing or differs.

### Response timeout and controlled disconnect

For C10, the product CLI starts its short response timer at send initiation.
The timer can expire before openHop returns OK. Retain the product send facts,
the counterpart's matching PONG confirmation and the independent capture.
A transmit-only excerpt is sufficient for the late-transmission form of the
receipt only when it establishes the first attributed transmission across
all configured egress radios. This establishes that the send missed the
response window. Attribute a specific cause, such as duty-cycle enforcement,
only when the capture also shows that cause.

For C12, name one method and independent source per planned boundary and list
the authorized boundary in the plan-bound authorization file's `faults`.
Wait for the executor's Watch-ready message before applying the fault. The
executor records the time it saw the product's `ready`. A single-session
close on the server is a TCP disconnect. Any modem-loss method needs its own
evidence that it affected the Watch TCP session. For either case, a product
result with the expected exit stays `UNVERIFIED` until the matching
observation receipt is ingested. For C10 and C12, `execute` can therefore
return 1 while the receipt is pending. Preserve the capture, ingest the
receipt, and run `summarize` to obtain the verdict.

## Execute and summarize

```sh
"$PY3" tool/tcp_deployment_acceptance.py ingest --plan "$PLAN" --case G1-exclusive-start \
  --evidence "$EVIDENCE" --receipt "$PRIVATE/g1.json"
"$PY3" tool/tcp_deployment_acceptance.py execute --plan "$PLAN" --case C1-info \
  --evidence "$EVIDENCE" --authorization "$AUTH"
"$PY3" tool/tcp_deployment_acceptance.py ingest --plan "$PLAN" --case Q-before-C2-watch \
  --evidence "$EVIDENCE" --receipt "$PRIVATE/q-c2.json"
"$PY3" tool/tcp_deployment_acceptance.py summarize --evidence "$EVIDENCE" --plan "$PLAN" \
  --output "$PRIVATE/summary.json"
```

Each invocation keeps its argv, PID, start and end times, actual exit, raw
stdout and stderr, and an append-only registry entry written before any process
starts. `summarize` reports integrity problems for unregistered directories,
duplicate invocations, changed receipts or plans, missing or changed retained
attachments, missing process records, and unfinished executions. It checks each
attachment against its full SHA-256 using the retained copy. Distinct attachments
with the same basename usually have different retained names. If two different
digests map to the same filename on a case-insensitive, Unicode-normalizing
volume, ingestion rejects the receipt before copying.

App qualification requires both the receipt's reported signature check and a
successful local inventory measurement recorded at ingestion. The planned App
inventory must match its recorded SHA-256 digest. If an App receipt has no
available matching plan, reconciliation reports an integrity error until the
operator supplies the plan. The version 2 `app-integrity.json` sidecar records
the planned and measured inventory digests,
receipt ID and digest, plan digest, and check time. Its digest is stored with
the receipt in the registry. Version 1 receipts, plans, summaries, and
authorizations keep their formats. Earlier two-field sidecars with a registry
digest remain usable. A two-field sidecar without a registry digest preserves
the historical observation as unverified. Later reconciliation uses only the
retained measurement. A scan of the bundle today cannot establish what
ingestion observed.

With an integrity problem, no workflow is qualified. An intact App receipt
whose attachment is missing or changed still contributes its recorded sends
when it identifies the attempt. A `touchesCompanion` conflict with the plan,
a verified inventory mismatch, or a confirmed send count above the case
allocation still yields `FAIL`. The incomplete evidence leaves reserved work
unsettled. An unreadable or changed App receipt
keeps its registry-backed attempt, with unknown sends, the planned upper bound,
and unresolved Companion work. Pass every retest
plan with an additional `--plan`. The top-level `products` describe the first
supplied plan used to select matching product inventories. Use each attempt's
`planSha256` to identify its actual inputs.

Case verdicts are `PASS`, `FAIL`, `BLOCKED`, `UNVERIFIED`, `UNCONFIRMED` and
`NOT_RUN`. Workflow status is `QUALIFIED`, `QUALIFIED_CONSTRAINED`,
`NOT_QUALIFIED` or `UNVERIFIED`. Ledger items keep their 2B.1 baseline status
and gain `CURRENT_METADATA_VERIFIED` or `CURRENT_BEHAVIOR_VERIFIED` only from
matching current evidence. Otherwise they stay `PENDING_VERIFICATION`.

### Output interpretation

The evaluator uses the current product contracts instead of the H0–H7
`cleanup(record)` helpers:

- Info success is one TCP projection object. Failed Info has empty stdout and a
  safe stderr diagnosis.
- Watch has exactly one final `end`. Only `ready` may carry the endpoint.
- Unrecorded listen emits `datagram`, `failure` and `end` NDJSON. The other
  operations emit one final object. Recorded output needs committed
  registration, logical and cleanup saves, `aggregate` cleanup, `signalCleanup`,
  `storageClose: closed` and `fullySuccessful`.
- History list and safe export must be closed and contain the same run ID.
- The final record's `exitCode` must equal the process exit. Expected 69 and
  130 exits are normal for C4, C10, C11 and C12. Damaged, partial or
  unknown-schema output fails, and the known build-hook banner is stripped.
- An endpoint outside Info or Watch `ready`, or any endpoint on product stderr,
  fails the case.

`0x3E` with OK comes from send facts and `0x1B` from a product listen datagram.
`0x0A` empty and `0x83` can be inferred from responder or PING reception
counters. Allow one completed read to settle without publishing at
termination. If completed reads exceed published entries by at least two,
an earlier read returned NO_MORE_MESSAGES and a subsequent read needed a
MSG_WAITING notice. Reads are demand-driven and do not poll. This inference
also applies to a passing C11 Cancel. A Watch `unassociated_response` with
opcode `0x83` is direct product evidence. Exact bytes over RF come from an exact
PONG, the development peer's exact payload match, or an independent `raw-rf`
observation of the planned payload and its delivery to the listener. A product
listen reports channel, type and length.

## Evidence and privacy

Keep the input, plans, authorization, receipts and evidence outside the
checkout. They contain the endpoint and internal mappings. Summaries use the
public target alias and digests. Do not record credentials, channel keys,
ordinary chat or unrelated payloads. Development peer secrets stay environment
references. The tool passes the environment through and never reads them.

## Owned loopback check

[`tool/check_tcp_deployment_loopback.py`](../tool/check_tcp_deployment_loopback.py)
drives `execute` with the real native CLI against an owned loopback peer for
Info, Watch and a controlled ERR. It also parses a real recorded send with
History and export. It permits loopback only for its own fixture. Binding
`127.0.0.1:0` needs local permission. It establishes no deployment fact.

```sh
"$PY3" tool/check_tcp_deployment_loopback.py --cli-bundle "$PRIVATE/native/cli/bundle" \
  --source-commit "$(git rev-parse HEAD)" --evidence-root "$PRIVATE/loopback"
"$PY3" -m unittest discover -s tool -p 'tcp_deployment_acceptance_test.py'
```
