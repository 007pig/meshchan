# Phase 2B.5 controlled TCP deployment qualification

## Baseline and scope

The run on November 30, 2026 started from a clean `master` at
`b6d1149b0cfb701a2902bbcf2fd4a227a7b22d96`. GitHub reported
[PR #66](https://github.com/007pig/meshchan/pull/66) as merged at
2026-11-29T22:58:26Z, with head `b0f4b8bcc4b06ac6d379dda761992335deaaf2ed`
and that merge commit. `git diff --quiet` found the merge tree identical to
the PR head. The work uses `claude/phase-2b5-tcp-deployment`.

2B.5 is the controlled real TCP deployment qualification and product
end-to-end acceptance. It moves the 2B.2–2B.4 local software evidence toward
a product TCP qualification for one identified openHop deployment. It keeps
these facts separate: deployment identity, reply and inbox ownership, product
CLI and signed App behavior, real RF, and Cancel and release. A result can be a
pass, a scoped pass, a failure or unverified.

**On November 30 this run delivered the tool, the offline and owned-loopback
verification, and a reviewable plan.** Historical addresses, ports, versions
and past authorizations were not reused as current inputs. On December 1, with
user-supplied inputs and written authorization, it executed the CLI and signed
App cases against the user's openHop deployment. Those results are under
[live deployment status](#live-deployment-status) and the
[authorized live follow-up](#authorized-live-follow-up). The latest
[review reconciliation](#review-of-app-ownership-and-receipt-lineage)
records the current qualification. Replacement, manual retry, cross-interface
ownership and the fault boundary remain unqualified.
[Acceptance guide](../tcp-deployment-acceptance.md) ·
[Contract](../protocol/tcp-transport.md#deployment-qualification) ·
[2B.1 ledger](phase-2b1-tcp-contract.md#first-deployment-qualification)

## Tool decisions

The existing 1B.9 tools hard-code native USB side A and a source-only peer
on side B. They also fix the H0–H7 cases, the dev.2 build directories, slots
and budgets, and the zero-hop 131-byte boundary. Their H0 is excluded from the
runner. `_send_limit()` rejects `tcp-host`, `tcp-port` and `record`. Extending
them would reinterpret retained historical evidence. 2B.5 therefore adds the
adjacent [`tcp_deployment_acceptance.py`](../../tool/tcp_deployment_acceptance.py),
which follows the same validate-first, finite, file-drained process pattern.
The H0–H7 tools, inputs, summaries and tests are unchanged, and each tool
rejects the other's plans.

| Requirement | Implementation |
| --- | --- |
| Offline by default | `prepare`, `validate`, `retest`, `ingest` and `summarize` open no socket, resolve no name, start no process and read no secret. Tests patch sockets, name lookup and `Popen` to fail. `resolve` is the separate DNS preflight. |
| Draft vs. execution plan vs. invocation | Missing inputs produce a `draft` plan whose blocked cases have no argv. Execution needs a ready case, the operator's authorization file bound to the plan SHA-256, and an append-only registry entry written before any process starts. |
| Strict prevalidation | `validate` rebuilds each case from its recipe and compares argv, budgets, content, peer configuration bytes and ceilings. `execute` re-hashes the complete CLI bundle and the peer sources before and after each run. |
| Finite sends | Ceilings come from actual argv. Unknown facts keep the ceiling. Nothing is refunded after timeout, Cancel or missing OK. One invocation per case, and `retest` mints new IDs, content and data directories. |
| Ordering | Receivers start first. Development peer readiness uses its events. A product receiver gets only a scheduling guard recorded as not readiness. A failed receiver prevents the initiator from starting. |
| Remote disposition gate | Every Companion-touching case needs G1 and an independent quiescence receipt after the latest earlier work, or a qualified O3 with settled earlier work. App receipts are checked against the same rule after the fact. |
| Current product output | Info, Watch NDJSON, unrecorded and recorded datagrams, History and safe export use the current contracts. Endpoint leaks outside Info or Watch `ready` fail. |
| Ownership | The evaluator mirrors the 2B.2 fixture audits. Any old reply reaching B is `UNCONFIRMED` even if the product Session matched it. Missing orderings are `UNVERIFIED`. An admission boundary qualifies only its constrained flow. |

## Product identity

| Product | Source and bytes |
| --- | --- |
| Native CLI | Built fresh with `dart build cli --target=lib/src/meshctl.dart` from `b6d1149`. The compiled inputs had no worktree changes. PATH started with the bundled Dart directory and `/usr/bin`, as in 2B.3. A first attempt with Homebrew `clang-18` first on PATH failed in the `libserialport_plus` link hook (`library 'System' not found`). `meshctl --version` reported `0.1.0-rc.1`. SHA-256: `bin/meshctl` `b05949ad7152519767e2f59c853b8b41fc5f8b95264592b39068f9c845ee2913`, `lib/liblibserialport_plus.dylib` `6a3fbe15228b7e860b0cd9ec3fd8a60b55f0e40fbbe2ef3b5cef0f3a7ea4a56d`, `lib/libsqlite3.dylib` `25bcc2da4d154c4bf6d0f516cfc66f257cf13d68a8aad94e45255c446258e5d9`. Inventory digest `802cb6d40f1d587b71e359570dd636420a43961ba46efd1efb86e5d5520f7f7d`. |
| Signed Release App | Reused the complete 2B.4 build. Its recorded `source.patch` (SHA-256 `6047f7ba93f7935337dcc9e15755601b36ab8030fd1e63fc59b2e6605083085a`) equals `git diff 1185ea5 b0f4b8b -- apps/meshchan_app/lib apps/meshchan_app/macos` byte for byte. That range changed no package or lockfile input. Strict all-architecture `codesign --verify` passed again today. Identifier `org.meshchan.meshchan`, ad hoc signature, CDHash `ef80d563e1661014bdefe9dcfcaef842e4ac03fd`, and an empty effective entitlements dictionary. Runner `bddc70ad…6874` and App AOT `fa1d57f5…6dfe` match the 2B.4 hashes. Inventory of 29 files and 12 symbolic links, digest `c87baaa28c5a68ac11ef4897f0acdb72d1d9d01985785f5109b3caadc7597c57`. |

The CLI library hashes equal the 2B.3 bundle. Its executable digest differs
from the retained 2B.3 executable
(`b462cd9adad3003c88760f758b40cb70f2546ef407cd9f9d39b1a8555fa50afc`) although
`git diff 65f6c38 b6d1149` shows no change to the CLI compiled inputs. This
record binds the bytes it built and makes no reproducibility claim. No DMG,
notarization, installer or release was produced.

## Verification

The host was macOS 27.2.1 (26B131), arm64. Python was
`/opt/homebrew/bin/python3`, resolving to
`/opt/homebrew/opt/python@3.15/bin/python3.15`, version 3.15.2. Dart 3.14.0
stable (`macos_arm64`) came from the Homebrew Flutter SDK. Private evidence
for this run is under `/private/tmp/opencode/meshchan-2b5.aMQpMX`.

### Tool tests

`tcp_deployment_acceptance_test.py` uses a scripted stand-in for the native
product. It verifies tool behavior and classification only. All 40 tests
passed. They cover:

- separation from the H0–H7 formats, the target and route rules, and the
  inert public template;
- offline prepare, validate and summarize with sockets, name lookup and
  `Popen` patched to fail;
- argv-derived ceilings, including App sends, and tamper detection;
- the receiver-first order and a failed receiver that leaves the initiator
  unstarted;
- active Cancel after an exact PONG, and watchdog reclaim;
- authorization, single execution, retest IDs and integrity failures;
- current product output parsing, including the real ERR line below;
- the ownership negative control and the review regressions below.

The existing 1B.9 H0–H7 runner and summarizer tests (51) still pass
unchanged.

### Owned loopback with the real native CLI

[`check_tcp_deployment_loopback.py`](../../tool/check_tcp_deployment_loopback.py)
ran `execute` with the built CLI bundle against an owned IPv4 loopback peer,
after local permission to bind `127.0.0.1:0`. It permits loopback for that
fixture only. The fixture's own accept and EOF log served as the controlled
capture for its synthetic G1 and quiescence receipts.

| Case | Product observation | Verdict |
| --- | --- | --- |
| C1 Info | DEVICE_QUERY and APP_START, TCP projection, client EOF | PASS |
| C2 Watch | State and `ready` NDJSON with the endpoint only in `ready`, duration end, EOF | PASS |
| C4 controlled ERR | Send on slot 7, fixture ERR code 2, exit 69 `deviceRejected` `not found`, cleanup succeeded, EOF | PASS |
| Recorded send | Exit 0, committed saves, closed storage, the same run ID in History and safe export | Parsed, matched |

The fixture saw four connections with no extra connection. The summary
counted one known send with integrity intact. This run found one tool defect.
For the real ERR, the unrecorded projection reports `localOkObserved: false`
without `commandFailure`, so the first evaluator treated the associated ERR as
unresolved remote work. The fix treats an associated `deviceRejected` for
opcode `0x3E` as a settled reply. A regression test uses the actual product
line. These results establish no openHop, inbox, ownership or RF fact.

### Independent review follow-up

A separate review of the tool reproduced three false-PASS paths and further
gaps. Each item below was fixed, and a regression test now covers it:

- **App receipts bypassed the start gate.** An App receipt with no G1 could
  pass. Now one gate applies before execution, to App counterpart runs, and
  afterward to App receipts. It checks dependencies and G1, each ended before
  the start, plus G1 window coverage and remote disposition.
- **CLI verdicts were fixed at execution time.** `evaluate_evidence` now
  re-checks every CLI PASS against the complete timeline. Earlier work that
  is ingested later can turn a PASS into `UNCONFIRMED`.
- **Evidence from different deployments was pooled.** Verdicts, receipts
  and gates are now scoped to one `deploymentDigest`.
- **Quiescence had no upper time bound.** A quiescence receipt must now fall
  between the earlier work's end and the case start. G1's own idle
  observation must lie within its receipt span.
- **`touchesCompanion` was taken from the receipt.** The catalog value now
  decides it, and a mismatch fails.
- **App runs were not bound.** App receipts need a controlled observation
  source. A2 must use the planned IDs and overlap its counterpart run. A4
  needs a passing A2 run in the reopened History and export. App sends count
  against plan and authorization ceilings.
- **Ownership checks were looser than the 2B.2 fixtures.** Scenario 4 now
  requires B admitted before A's late reply. Scenario 5 requires B pending
  across the other client's command.
- **Missing executor files and loose fault receipts.** A missing
  `execution.json` or `notes.json` is an integrity problem. Fault receipts
  must match the deployment digest and fall within the C12 run.
- **Process handling.** A child that fails to start is recorded as not
  started. SIGTERM and SIGHUP are deferred like SIGINT. A post-SIGKILL wait
  timeout no longer escapes.
- **Malformed receipts.** Receipt bodies are validated structurally, and
  attachment hashes are checked before anything is written. Repeated retests
  get distinct IDs, and G1 must cover every planned interface.

After the fixes, the owned loopback check ran again (`loopback-2`) with the
same four connections, verdicts and recorded-send match.

## Counterpart preflight

The user selected a separate Heltec V4 as the `usb-cli` RF counterpart. They
flashed it with the official MeshCore 1.18.0 Heltec V4 Companion USB firmware
from the [October 15, 2026 release](https://blog.meshcore.io/2026/10/15/release-1-18-0).
No firmware file hash was supplied. The user selected
`<private-USB-port>` and authorized one Info for it on the host Mac.

On November 30, 2026, the native CLI bundle above ran
`meshctl info --port=<private-USB-port> --json` once. It sent DEVICE_QUERY
and APP_START, plus the single USB completion query if the existing USB policy
recognized the board. Nothing else was sent: no RF send, no inbox read and no
retry. It exited 0 with initialization completed
and the session closed.

| Fact | Observed |
| --- | --- |
| Hardware | `Heltec V4.3 OLED`, 40 channels |
| Firmware | Protocol 14, `v1.18.0-81dbae5`, built 15-Oct-2026. The commit prefix matches the repository's pinned MeshCore revision. |
| Radio | 869,618 kHz, 62,500 Hz bandwidth, SF8, CR 8 |

The user confirmed that these radio settings match the openHop modem. Its
own settings remain unverified until openHop metadata is available.
**Channel key equality is not confirmed.** It needs the read-only
[channel audit](../openhop-acceptance.md#finite-read-only-channel-audit) to
compare the 16-byte keys returned by both Companions in memory. The raw
output with node identity stays in private evidence (`counterpart-info/`).

The user then authorized one channel audit of every reported slot on both
sides. B used the openHop WebSocket proxy. It ran at 10:22:06–10:22:11 UTC with
the same source revision, and it exited 69 with `comparisonPerformed: false`:

- **A (Heltec over USB)** passed. It sent one initialization and 40
  `GET_CHANNEL` queries, and cleanup succeeded. Slots 0–8 have names and are
  eligible for comparison. Slots 9–39 have no name.
- **B (openHop)** failed at Session `opening` with a `transport` failure.
  No initialization command and no query were sent, and cleanup succeeded. The
  safe projection does not show whether the cause was DNS, refusal, the HTTP
  upgrade, credentials or the registration name.

The audit sent no RF datagram, no inbox read and no configuration write. It
was not retried. Key equality remains unconfirmed. The run is in
`channel-audit-1/`.

For diagnosis, the user then authorized one development peer `info` with the
same management URL, registration name and JWT reference. It ran at
10:23:58–10:24:01 UTC. It exited 69 with `stage: rest` and
`reason: preflightFailed`, and `webSocketAttempted: false`. The peer folds
every REST error into that reason. So the management API rejected or could not
complete the first read-only GET, and no Companion session was opened. The
records together point to the management endpoint or credential, not the
Companion. They do not separate unreachable from rejected. The run is in
`peer-info-1/`.

The user then replaced the JWT (file modified at 10:27 UTC, mode 600) and
re-confirmed the address and registration name. One more authorized `info` at
10:28 UTC gave the same `rest`/`preflightFailed` result without a WebSocket
attempt (`peer-info-2/`). The cause is still not separated.

The user then authorized one credential-free reachability check. At 10:30 UTC,
`/usr/bin/curl` sent one GET to the management base URL root, from the same
execution environment. It sent no JWT and requested no Companion path. The
reply was HTTP 200, with a TCP connect time of about 2.5 ms. The body was not
retained (`connectivity-1/`). The host and port are therefore reachable,
which makes a local network permission block unlikely; only the system `curl`
was tested.

In the peer, a missing registration would report `selectionNotFound`, and a
response-type error after a GET would not use the REST reason. The failure
therefore happened inside one of the read-only GETs. It was a non-200
status, an oversized or non-JSON body, or `success` not true. Credential
rejection and an API that differs from the reviewed revision both remain
possible.

### Development peer preflight classification

The diagnosis exposed a gap in the development tool. `openHopPreflight` in
[`openhop_peer_runner.dart`](../../apps/meshctl/tool/support/openhop_peer_runner.dart)
caught every error inside a GET, including its own HTTP rejection, and
reported `preflightFailed`. The fix names the request in the stage
(`rest.companionList`, `rest.selfInfo` or `rest.channels`). The reason is
one fixed value: `connectFailed`, `redirected`, `authenticationRejected`
(401 or 403), `pathNotFound`, `httpClientError`, `httpServerError`,
`httpStatusUnexpected`, `readFailed`, `responseLimit`, `invalidJson`,
`serverRejected`, `unexpectedData` or `selectionNotFound`. The REST failure
still stops before any WebSocket attempt. No status text, body or credential is
retained. Product code is unchanged.

Eight new loopback tests in
[`openhop_peer_test.dart`](../../apps/meshctl/test/openhop_peer_test.dart)
cover each status class and response shape. They cover a later named request
and a refused connection, and they check that server text and the JWT are
absent. All 32 tests in that file passed, and `dart analyze --fatal-infos` and
`dart format` reported no issues. The Apple toolchain must come first on PATH
for the native build hook, as in 2B.3.

With the fix in place, the user authorized one more `info` with the same
configuration. It ran at 10:32:24–10:32:27 UTC and reported
`rest.companionList`/`connectFailed`, with no WebSocket attempt
(`peer-info-3/`). The Dart HTTP client could not establish a connection
that `/usr/bin/curl` had completed from the same environment three minutes
earlier.

Neither the environment nor system settings configure a proxy. The unified log
records the curl attempt to port 8000 with `nw_path_libinfo_path_check …
unsatisfied (Local network prohibited)`, attributed to the developer
process. The log has no entry for the `dart` process. This environment's
process chain ends at the Paseo host application. The evidence points to
macOS local network privacy for that host application as the likely cause of
the Dart failures. It is not proven, because curl still connected and the
Dart socket path left no log entry. The 2B.5 checks have not reached the
openHop REST API, WebSocket proxy or Companion.

The user then enabled local network access for the host application but had
not restarted its long-running daemon. One more authorized `info` at about
10:45 UTC gave the same `rest.companionList`/`connectFailed` result
(`peer-info-4/`). The daemon and its children had kept their original start
times.

After the user restarted the host application, the process chain had new
start times on December 1, 2026. One more authorized `info` at about 05:50
UTC got past the connection: `rest.companionList` returned
`authenticationRejected` (HTTP 401 or 403), with no WebSocket attempt
(`peer-info-5/`). Local network privacy for the host application is therefore
confirmed as the cause of the earlier `connectFailed` results. The JWT
replaced about 19 hours earlier was rejected by the management API. Whether it
expired or was never valid for this API is not distinguished. The openHop
WebSocket proxy and Companion have still not been reached.

The user logged in again and replaced the JWT at 05:53 UTC. One more
authorized `info` ran at 05:53:21–05:53:24 UTC and exited 0 (`peer-info-6/`).
All three read-only GETs succeeded and the registration matched. The WebSocket
session sent DEVICE_QUERY and APP_START, completed initialization and closed
with cleanup succeeded. No RF send, inbox read or configuration write was
made. This was a Companion access through the WebSocket proxy, before any G1
window.

| Fact | openHop Companion (current) | Heltec counterpart |
| --- | --- | --- |
| Model | `openHop-Repeater-Companion`, protocol 14, firmware `14.0` built 13 Feb 2026 | `Heltec V4.3 OLED`, protocol 14, `v1.18.0-81dbae5` |
| Channels | 40 reported; REST lists slots 0–7 | 40 reported; slots 0–8 named |
| Radio | 869,618 kHz, 62,500 Hz, SF8, CR 8; TX 16 dBm | 869,618 kHz, 62,500 Hz, SF8, CR 8; TX 10 dBm |

The REST radio read matched the session readback. Both Companions now report
the same frequency, bandwidth, spreading factor and coding rate, which backs
the user's radio confirmation with current readbacks from each side. REST
reported `is_running: false` for the registration although its WebSocket
session initialized. That flag is retained as observed and is not treated as
Companion state. The firmware string is the virtual Companion's protocol
report, not an installed Repeater or Core build, so deployment identity stays
`PENDING_VERIFICATION`. Key equality is still unconfirmed.

The user then authorized one more channel audit of all slots on both sides. It
ran at 05:55:59–05:56:04 UTC and exited 69 (`channel-audit-2/`). A sent
DEVICE_QUERY and APP_START and then timed out waiting for SELF_INFO
(`requestTimeout`, `initializing`, opcode 0x01, expected 0x05). B was not
opened, no channel was queried, and cleanup succeeded. The audit was not
retried. The earlier audit's A passed on the same device and source. This
matches the documented intermittent Heltec USB SELF_INFO stall
([session timeout investigation](../hardware-validation.md#session-timeout-investigation-on-november-9-2026)).

The audit tool built A from a bare `SerialTransport`. The product CLI's USB
path instead adds the Heltec completion query that releases that stall. The
development tool now uses `createUsbCompanionTransport(..., appCompletionQueries:
false)`, the same policy as the product CLI. Its result adds
`aUsbInitializationPolicy: productCli` and documents that `hostCommandOpcodes`
lists Session commands only. All 16 channel audit tests passed and analysis
reported no issues. Product code and the audit's command allowlist are unchanged.

The user authorized one more audit, which ran at 05:58:32–05:58:37 UTC and
exited 0 (`channel-audit-3/`). Each side completed initialization and 40
`GET_CHANNEL` queries, and cleanup succeeded on both. A, the Heltec, has named
slots 0–8. B, the openHop Companion, has named slots 0–7. Eight slot pairs
returned equal 16-byte keys, and each key appeared in one slot per side:

| Heltec (A) | openHop (B) |
| --- | --- |
| 0 | 0 |
| 1 | 3 |
| 2 | 1 |
| 3 | 2 |
| 4 | 4 |
| 5 | 5 |
| 6 | 6 |
| 8 | 7 |

Heltec slot 7 has no counterpart. The scope is equal 16-byte Companion
readback only, and a hidden extended key would not be observable. The audit
sent no RF datagram, inbox read or configuration write. Names, keys and
fingerprints were not output. Which pair carries test traffic is an operator
choice, because traffic on a shared channel reaches everyone on it.

The same privacy control can affect the product. The native CLI started from
this environment would need the same permission for a LAN target. The signed
Release App has no `NSLocalNetworkUsageDescription`, and 2B.4 exercised only
guest loopback. How the App behaves when it connects to a LAN address is
unverified. Neither the Info.plist nor the entitlements were changed in
advance.

## Current deployment metadata

On December 1, 2026, the user asked for the openHop management panel or API
to be used to continue. The test deployment's admin credentials are kept
outside the checkout, and a refresh script renews the 60-minute JWT. The reads
below used only management GETs: `/api/stats`, `/api/companion/`,
`/api/identities` and `/api/logs`. No Companion session was opened. Before the
read, `/api/companion/` confirmed that the only companion had a non-empty
name. The upstream `identities` handler writes the configuration back only
when a name is empty, so this read made no change.

| Item | Current value | Status |
| --- | --- | --- |
| Repeater and Core | `1.1.5.dev231` and `1.1.4.dev9`, matching the historical report | `CURRENT_METADATA_VERIFIED` |
| Companion listener | `tcp_port` 5050, `bind_address` 0.0.0.0, no `tcp_timeout`, one registered companion with 8 channels | `CURRENT_METADATA_VERIFIED` |
| Radios | Fabric `tx_mode: bridge`, `origin_tx: all`, `repeat_on_ingress`. Two `modem_tcp` radios, `local` and `link`, both 869.618 MHz, BW 62.5 kHz, SF8, CR 8, both connected | `CURRENT_METADATA_VERIFIED` |
| Duty cycle | 10% maximum airtime, enforced | `CURRENT_METADATA_VERIFIED` |
| Modem firmware | Not exposed by these endpoints | `UNKNOWN` |

The `local` modem's host name contains the same suffix as the Heltec
counterpart's node name. Both modems report connected while the Heltec runs
Companion USB firmware, so they are probably different devices. The user
still has to confirm this.

### Core source review for the installed version

`openhop_core` branch `dev` at `63f9d305a7de79b3356123c07fe7d2f8d3f1e448`
declares `1.1.4.dev9`. The version string matches, but no installed bytes are
bound to that source. Findings:

- The frame server keeps one client per Companion, and a new connection evicts
  the old one. Eviction cancels the old writer and replaces the write queue, so
  replies still queued for the old client are discarded.
- `_enqueue_frame` writes into whichever queue is current when the reply is
  produced. A command still running when another client is admitted therefore
  delivers its reply to the new client. Replacement while work is pending, and
  manual retry with unresolved remote work, are not isolated at source level.
  They stay unsupported (scenarios 1 and 4).
- The reader awaits each command handler before reading again. An
  `INFO Companion client disconnected (port=5050): <reason>` line is logged only
  for a client that was not evicted. That line means every command the client
  sent had finished its handler. With no client connected, late replies are
  dropped.
- An unconfigured send channel returns `ERR_CODE_NOT_FOUND` (2) before any
  bridge or RF action. That is the C4 method, using slot 39.
- The Repeater sets the idle timeout from `tcp_timeout`. Current upstream
  paths default to 8 hours or 120 seconds, and the effective value was not
  observed. Sessions stay under the historical 95-second lower bound.

### Server-side observation

`/api/logs` returns a rolling buffer of 300 entries, about 25 minutes, with UTC
timestamps. It records Companion client connect, disconnect and eviction,
`Push control data skipped: no client connection`, web logins, and per-radio
`TX local`, `TX link` and `RX` packet lines. It does not record command
dispatch or reply enqueue at INFO level. The log is the independent source for
client admission, quiescence after a clean disconnect, and RF egress and
receipt. It cannot observe enqueue and write ordering. O1, O2, O4 and O5
therefore stay unverified, and O3 is blocked for the same reason. Logs must be
captured right after each case.

## Live deployment status

### Windows, plans and authorization

| Item | First window | Second window |
| --- | --- | --- |
| Authorized (UTC, December 1) | 06:58–08:59 | 17:44–19:45 |
| Plan | r2, SHA-256 `22903558…4f6b6b`, no channel pair | r3, SHA-256 `0f9ae796…b93be0`, Heltec slot 8 and openHop slot 7 (`#ioi-test`) |
| Cases run | G0, G1, C1, C2, C4 | G1, C3, C5–C9, C11, A1–A4 |
| Application sends | 1 of 19 | 17 of 18 |

The user confirmed three facts. The Heltec is a different physical device
from the `local` modem. No other client uses the Companion during either
window. Each run may consume up to 16 inbox entries, including ordinary chat.
The first window ended before the channel pair was chosen. A quiescence
receipt attempted after it expired was registered as failed and kept. Each
retest has its own plan, derived with `retest`, and its own authorization with
the same window. A capture-based G1 was registered under plan r4, which has the
same deployment digest. Budgets were 30 s per command, 15 s initialization and
0 ms startup delay, with every session under 95 s. Routes were zero-hop Direct
in both directions.

### Executed cases

| Case | UTC | Product result | Server log | Verdict |
| --- | --- | --- | --- | --- |
| G0 metadata | 06:40–06:50 | — | Management reads above | PASS |
| G1, window 1 | 06:59:45 | — | No Companion admission in the buffer | PASS |
| C1 Info | 06:59:51 | Exit 0. TCP projection, closed session, `14.0` | Connect, then `empty_read` 4 ms later | PASS |
| C2 Watch | 07:00:02–12 | Exit 0. One `ready`, 10 s duration end | Connect and `empty_read` | PASS |
| C4 controlled ERR | 07:00:18 | Exit 69. `deviceRejected` 2 `not found` after local write | Connect, `empty_read`, no TX | PASS |
| G1, window 2 | 17:44:20 | — | No Companion admission in the buffer | PASS |
| C3 send | 17:45:32 | The receiver consumed 16 backlog entries in 2 s. The send never started. | — | FAIL |
| C3 retest | 17:48:28 | OK in 2.6 s. Heltec slot 8 datagram, 15 B, Direct, SNR 12.5 dB | `TX local` and `TX link` GRP_DATA DIRECT 37 B | PASS |
| C5 listen | 17:50:06 | Heltec OK in 0.4 s. Product slot 7 `0x1B` datagram, 15 B, SNR 12.5 dB | Both modems `RX GRP_DATA` | PASS |
| C6 ping | 17:51:46 | Exact PONG, RTT 3.05 s | PING TX on both modems, PONG RX | PASS |
| C7 respond | 17:52:11 | Heltec empty PING, product PONG confirmed, RTT 16.6 s | PING RX 17:52:22, first PONG TX 17:52:37: 15.6 s elapsed | PASS |
| C8 boundary | 17:52:49 | 131-byte content exact, RTT 7.7 s | 181-byte TX on both modems | PASS |
| C9 recorded | 17:53:16 | Exact PONG, RTT 4.1 s. One History row and one export row with the same run ID | PING TX, PONG RX | PASS |
| C11 cancel | 17:53:45 | SIGINT after the PONG but before its OK. `pendingAtTermination` | `TX link` at 17:54:06.512 after local close, then `empty_read` | FAIL |
| C11 retest | 17:55:08 | Response confirmed, then SIGINT 5 s later. Exit 130, cleanup succeeded | Clean disconnect | PASS |
| A1 Check | 17:59:16 | Check closed, session and observer cleanup succeeded | Connect and `empty_read` | PASS |
| A2 diagnostic | 18:25:17 | The Heltec responder timed out on DEVICE_QUERY. The App PING went unanswered (`responseTimeout`). | PING TX on both modems, no PONG | FAIL |
| A2 retest | 18:48:16 | The Heltec consumed a 16-entry backlog before the App started | No connection | FAIL |
| A2 retest 2 | 18:50:17 | Run `edd04b2e…`. Exact PONG, RTT 3.02 s, local acceptance, all saves committed. History and export show it, with no endpoint. | Connect 18:50:47.724 without eviction, PING TX, PONG RX, `empty_read` | PASS |
| A3 cancel | 18:58:39 | Run `b0370461…` `canceled` during receiving, 0 responses, released, gate free | 45.5 s of a 60 s window, `empty_read` | PASS |
| A4 quit | 19:01:21 | Shutdown receipt: `resourcesReleased` and `workerExited` true, 0 pending requests and receive ports, exit 0 | 24.5 s of a 60 s window, `empty_read` | PASS |

After A4 the App owner had exited. A read-only SQLite check gave `quick_check`
ok and `user_version` 1. The CLI then read History and safe export from the
App's data directory. Both closed storage and listed the same four runs: A4's
canceled responder, A3, A2 retest 2 and the first A2. Neither contained an
endpoint field, address or port.

The offline summary over all seven plans passed its integrity check. It
counted 18 application sends, all known.

### Findings

- **Origin ordering on the deployment.** The command handler runs to
  completion before the frame server reads EOF. In C11 the product closed at
  17:54:06.188. The server still transmitted on `link` at 17:54:06.512 and only
  then logged `disconnected`. Accepted work therefore continues after local
  close, as the contract warns. The disconnect line marks the completion of
  the client's commands, which is the basis of the quiescence receipts.
- **`origin_tx=all` delays OK.** The bridge transmits on `local` and then on
  `link`, and returns OK after both. A counterpart can receive the PONG about
  0.6 s before OK. The executor now waits 5 s after the counterpart's exact
  PONG before signaling (scheduling only). The C11 verdict is unchanged.
- **Send delay.** C7's PONG first transmitted about 15.6 s after the PING
  arrived, while the 10% airtime limit was enforced. This is within the
  30 s per-command budget. The retained capture establishes the elapsed
  time and does not isolate the duty-cycle wait from other scheduling.
- **Inbox backlog.** Both Companions accumulate ordinary channel traffic, so
  a 16-entry receiver can stop on old entries. With user consent, drains read
  and discarded queued entries without any RF send: openHop 358, 3 and 0, and
  Heltec 0 and 0. Drain runs are kept in private evidence outside the
  acceptance root. Their server connections were captured and preceded by or
  covered with quiescence receipts.
- **Heltec initialization.** One USB open timed out on DEVICE_QUERY. A
  following Info and later responders initialized normally.
- **Log coverage.** The rolling buffer can cover only about seven minutes
  under heavy RF traffic. One quiescence receipt was therefore unsupported.
  A combined receipt that would have asserted idleness across a six-minute gap
  was stopped. A continuous read-only `/api/logs_stream` capture then ran from
  18:41 to 19:02 with contiguous ids. A new G1 used a positive `no client
  connection` line at 18:45:15. The next App connection logged no eviction.
  The window-1 G1 and the window-2 G1 at 17:44 relied on the buffer having no
  admission. Neither checked that the buffer reached the previous disconnect,
  which is a weaker basis than the capture-based G1.

| Workflow | Status | Basis |
| --- | --- | --- |
| Exclusive initial start | QUALIFIED | A fresh G1 based on a server-observed clean disconnect, followed by C1 in plan r5 |
| CLI Info, Watch, controlled ERR, ping, respond, recorded, Cancel | QUALIFIED | C1, C2, C4, C6–C9 and C11 |
| Raw send and listen over RF | Qualification withheld | The C3 retest and C5 establish local send or receive facts. The retained capture lacks the planned payload correlation required for each attempt. |
| Real RF for exact diagnostic round trips | QUALIFIED for zero-hop Direct on `#ioi-test` in both directions | C6–C9 and C11 |
| App Check | QUALIFIED | A1 has a captured quiescence boundary and its signed App receipt |
| App recorded Diagnostic with History and export, Cancel, normal Quit and reopen | NOT QUALIFIED | A historical A2 reservation lacks its App closure receipt. The later A2–A4 product observations remain in the record. |
| Sequential Check → Diagnostic without a server boundary | NOT QUALIFIED | O3 cannot be observed with INFO logs |
| Replacement, manual retry after timeout or Cancel | NOT SUPPORTED | Source review shows late replies reach the current client. Behavior was not exercised. |
| Cross-interface activity | UNVERIFIED | Other clients excluded by procedure and monitored. O5 not observable. |
| CLI response budget (C10) | NOT QUALIFIED | The live 2 s response-budget observation is retained. The unresolved earlier App reservation prevents qualification of the start boundary. |
| Fault boundary (C12) | UNVERIFIED | Native CLI behavior verified on an owned loopback. Live C12 needs a reviewed fault method. |

The qualification applies to Repeater `1.1.5.dev231` and Core `1.1.4.dev9`
with the configuration above. It covers the literal LAN endpoint on port
5050, one product client at a time under the exclusion procedure, and the
`local`/`link` Fabric with a Heltec V4.3 counterpart on MeshCore 1.18.0. It
covers the CLI bundle and signed App identified above. It does not extend to
other openHop builds, WebSocket, native Wi-Fi or Ethernet, or serial bridges.

### Ledger status

Every row of the [2B.1 ledger](phase-2b1-tcp-contract.md#first-deployment-qualification)
keeps its recorded evidence. `summarize` adds:

| Item | Added in 2B.5 |
| --- | --- |
| Deployment identity | `CURRENT_METADATA_VERIFIED` |
| Endpoint and access | `CURRENT_METADATA_VERIFIED`, `CURRENT_BEHAVIOR_VERIFIED` |
| Binary stream protocol | `CURRENT_BEHAVIOR_VERIFIED` |
| Binary capability | `CURRENT_BEHAVIOR_VERIFIED`. Product evidence covers `0x3E` with OK, ERR and `0x1B`. The passing C11 retest provides structural evidence for empty `0x0A` and `0x83`. |
| Bridge sender, RF topology | `CURRENT_METADATA_VERIFIED`, `CURRENT_BEHAVIOR_VERIFIED` |
| Client slot, cross-interface ownership, delay and close | `CURRENT_METADATA_VERIFIED`. Behavior `PENDING_VERIFICATION`. |
| Inbox, reply isolation | `PENDING_VERIFICATION`. By source, replies are not isolated across replacement or retry. |

### Inputs still required

**Deferred by the operator on December 1, 2026.** The pull request carries
the tool and completed qualification for the identified deployment under the
controlled single-client procedure. It carries no new live result for C12
or O1–O5. Resume those cases under separate authorization and keep the
qualification scoped to the deployment and admission policy that produced
the evidence.

- **C12.** A reviewed operator method that closes only the test Watch
  connection after readiness, or a modem-loss method that demonstrably
  closes or fails that connection. Record the action independently and
  authorize it for the named window. A server-side close of only the test
  socket keeps both radios and the listener available. The reviewed public
  Companion management endpoint does not expose a confirmed single-session
  close operation. Confirm access to the openHop host or another scoped
  administrative control before scheduling C12.
- **O1–O5.** The current capture records connection and RF events.
  Qualification needs command origin and reply destination, including
  enqueue/write or discard across the relevant ordering. Ordinary DEBUG
  logging in the reviewed source does not identify a destination at every
  enqueue and write. An instrumented build needs separate approval and its
  own deployment identity. Replacement and retry stay unsupported on the
  current deployment based on source review.
  [Core frame transport](https://github.com/openhop-dev/openhop_core/blob/63f9d305a7de79b3356123c07fe7d2f8d3f1e448/src/openhop_core/companion/frame_server/transport.py) ·
  [Companion management endpoints](https://github.com/openhop-dev/openhop_repeater/blob/main/repeater/web/companion_endpoints.py)

| Deferred case | Evidence needed to resume |
| --- | --- |
| C12, controlled disconnect | Identify the active test socket on the server. Observe product Watch readiness, then independently timestamp the authorized close of that socket. Retain the expected product exit 69, transport or disconnect classification, successful cleanup, and a plan-bound fault receipt. |
| O1, running command | Attribute the command and its reply to the original connection, or show that later admission is blocked until remote work settles. |
| O2, queued reply | Identify the owner of the queued reply and show that it was written to that owner or explicitly discarded, or that enforced admission held until the queue was settled. |
| O3, Check to Diagnostic | Attribute Check's command and reply disposition, establish server quiescence, then bind Diagnostic's results to its own session. The existing App results establish the workflow with an independent start boundary. |
| O4, manual retry | Establish reply isolation between attempts, or prove that enforced admission held the next attempt until remote disposition was known. |
| O5, cross-interface ownership | Establish command and inbox isolation across the enabled interfaces, or retain evidence that admission was denied under a policy enforcing single-client access. |

Review the installed server bytes before attributing behavior to source.
Use connection and command identifiers, phase, reply destination and
disposition in the observations. A server change to add these observations
or enforce admission needs a separate deployment identity.

### Offline follow-up

The evaluator now requires a local PING write, the expected response-budget
expiry, one confirmed counterpart PONG and an independent deferral or late
first-transmission receipt for C10. For C12 it binds the fault to the
reviewed plan and authorization, and binds the captured fault time to the
Watch-ready boundary. Setting the historical deferral measurement in the
follow-up plan preserved the current deployment digest.

The passing C11 retest reported three completed reads and one published
entry. At most one read can settle at termination without publishing.
An earlier read therefore returned empty, and a later read needed new demand
from `MSG_WAITING`. The active Cancel parser now contributes this evidence
to the binary capability ledger. This is a structural inference from the
[product receive loop](../../packages/meshcore_link/lib/src/session/meshcore_reception.dart).
The prior Watch did not directly observe an `0x83` frame.

The original native CLI produced exit 69, `responseTimeout` and successful
cleanup against an owned fixture that received the PING and withheld OK.
Its send was pending at termination, so the evaluator kept remote work
unresolved. A separate owned listener closed only the Watch socket after
the product reported ready. C12 passed after its independent fault receipt
was ingested. These checks do not qualify either case on openHop.

### Authorized live follow-up

On December 1, 2026 the operator authorized a new two-hour exclusive window
for C1, a 60 s C2 and one C10. Plan r5 kept the deployment digest and the
test pair, Heltec slot 8 and openHop slot 7. The window allowed two
application sends, up to 16 inbox entries per endpoint invocation and, if
needed for backlog, one zero-send drain of up to 512 entries per endpoint.
No live C12 fault was selected.

A targeted read-only channel audit confirmed equal returned 16-byte keys
for the selected slots, with zero sends and zero inbox reads. The continuous
management log stream recorded the audit TCP session ending with
`empty_read` at 19:33:53.568 UTC, with no eviction or other client in the
authorized window. This supplied positive evidence for the fresh G1.
The new product Info radio values agreed with the retained Heltec readback.

| Case | Result | Independent observation |
| --- | --- | --- |
| C1 Info | PASS. Direct TCP, exit 0 and session closed. | The C1 connection following G1 ended with `empty_read`. |
| C2 Watch | PASS. One ready, duration elapsed after 60 s, exit 0 and cleanup succeeded. It observed three `0x09` responses. | One owned connection followed by `empty_read`. The Watch produced zero sends and consumed zero inbox entries. |
| C10 response budget | PASS. The product wrote the PING, exited 69 with `responseTimeout` in the sending stage, and cleaned up. Its send was pending at termination, with no OK and no matched PONG in the product process. The Heltec confirmed one matching responder send and cleaned up. | The first attributed test TX confirmation was after the product exited. Both egress radios reported transmitting the same 69-byte Direct PING. |

Before C10, recent receive activity and the earlier entry-limit failures
were the basis for using the authorized drains. The two drains consumed
five Heltec messages and two openHop messages. Both completed their finite
receive windows and saved counts only. The openHop drain ended with
`empty_read`, which established the C10 start boundary.

The product process exited at 19:37:44.261 UTC. The first TX confirmation,
on `local`, was logged at 19:37:44.606 and the `link` confirmation at
19:37:45.375. The server admission necessarily followed the host's recorded
process start. The difference bounds the server-ahead clock offset over
this short interval at 32.115 ms. Applying that bound still puts the first
TX confirmation at least 313 ms after product exit. The earlier opposite-radio
receive of the same PING also follows product exit within this bound. The
dispatcher logs TX after the radio send returns confirmation. These facts
establish a missed response window and do not resolve when airtime started
or attribute the delay to duty-cycle enforcement.
[Reviewed dispatcher source](https://github.com/openhop-dev/openhop_core/blob/63f9d305a7de79b3356123c07fe7d2f8d3f1e448/src/openhop_core/node/dispatcher.py#L1213-L1257)

The server recorded `writer_failed` after the second TX, following product
exit with its send pending. This is separate from the product's successful
local cleanup, and the observation was not used as a clean start boundary
for another case. A continuous log excerpt and plan-bound response-budget
receipt were retained. No case retried. The read-only log capture stopped
after verification. This window used exactly two application sends.
Across all eight plans the offline summary passed integrity checks and
reported 15 qualified workflows and 20 known application sends. The
`delayAndClose` ledger row still needs C12 for behavior verification.

### PR #67 review follow-up

Reconciliation now verifies each retained attachment against the digest
in its receipt. App qualification requires the bundle inventory result
captured at ingestion. New App receipts bind that result's file hash in
the registry. Older receipts still use their retained inventory result.

The start gate retains prior executions of the same case ID across plans.
An evidence-root lock covers authorization and gate evaluation, reservation,
and completion. A reservation without a completion entry blocks another
execution even when the previous executor left no process evidence.

On Python 3.15.2, `python3 -B -m unittest discover -s tool -p
'tcp_deployment_acceptance_test.py' -v` passed 50 tests. The owned native
CLI loopback passed again. Offline reconciliation of the eight retained
plans produced the same case verdicts, workflow status, ledger, and 20
known sends. This review follow-up used no live deployment calls.

### Review of execution and qualification boundaries

The plan now fixes the evidence directory used for execution and registry
writes. Missing or malformed process records reserve their planned send
ceilings and block another execution. For DNS targets the product connects
to the reviewed numeric address. Qualification uses the product identity
that ran. App A2 requires a passing responder from the same plan, and a
sequential start requires the preceding Companion session to have ended
before the new start. Confirmed reply contamination withdraws the affected
ownership claim for that deployment.

The eight retained plans reconciled with valid integrity and 20 known sends.
The current evaluator reports 13 qualified workflows. The C3 retest and C5
are `UNVERIFIED` because their product and server observations identify the
packet shape and direction but lack an independent capture that ties the
planned payload to both events. The initial failed C3 remains in the
registry. The individual `0x3E+OK` and `0x1B` protocol observations are
retained, along with exact diagnostic round trips and the C10 and A1–A4
qualifications. No live cases were rerun.

On `/opt/homebrew/bin/python3` 3.15.2, all 61 acceptance-tool tests passed.
The owned native CLI loopback passed, including C12 with its independent
Watch disconnect receipt. The eight retained plans also passed offline
validation.

### Review of listener delivery and accounting

Native C3 and C5 now need a hashed observation that identifies the CLI
invocation and the specific Listen event for the actual `0x1B` delivery.
A radio observation alone leaves that delivery unverified. A Listen event
already emitted before the sender starts cannot satisfy the receipt.
Failed DNS lookups supersede older successful lookups. A legacy plan that
records a path through a symlink can still be reconciled, and further
execution requires a new plan and authorization using the canonical path.
An App receipt that exceeds its send allocation retains the reported count
and fails. The reply-isolation ledger requires explicit binding evidence
for O1, O2 and O4 as well as a passing O3.

On `/opt/homebrew/bin/python3` 3.15.2, 64 acceptance-tool tests passed.
Offline reconciliation of the eight retained plans passed again and
reported 13 qualified workflows and 20 known sends. The C3 retest and C5
remain unverified. No live cases were rerun.

### Review of receipt supplements and send reservations

An ingested RF-only receipt can now be supplemented with validated delivery
evidence from the same execution. The original observation and attachments
remain in the registry. A2 retains the App's send allocation from the start
of the counterpart invocation until the App receipt provides its count.

The eight retained plans reconciled with valid integrity and 13 qualified
workflows. The tally includes 20 known sends and a conservative upper bound
of 21. One historical A2 counterpart attempt has no matching App receipt,
so its one App send remains reserved. The C3 retest and C5 remain unverified.
All 65 acceptance-tool tests passed on `/opt/homebrew/bin/python3` 3.15.2.

### Review of App ownership and receipt lineage

A2 now reserves Companion ownership as well as sends from the counterpart's
start until an independent App receipt for that run records its end and
disposition. The receipt must match the planned deployment and App target,
including the pinned address for DNS plans. A valid matching receipt can still
settle both reservations after an earlier wrong-target report was archived.
Reconciliation checks that a raw RF supplement still references its matching
original and that the original attachments are intact. A receipt registry
entry missing an identity field is reported as an integrity problem.

The eight retained plans reconciled with valid integrity, 20 known sends and
a 21-send upper bound. Nine workflows qualify under the updated gate. One
historical A2 counterpart ended before the App was observed to start. Its
retained plan has no matching App closure receipt. The subsequent A2 retest
and A3 are unconfirmed, A4 lacks a qualified diagnostic to reopen, and C10
lacks a qualified start boundary. The original CLI and App observations
remain in the record. C3 and C5 still await independent listener evidence.
All 66 acceptance-tool tests passed on `/opt/homebrew/bin/python3` 3.15.2,
including wrong-target App receipts and incomplete registry entries.

### Review of bundle link containment

The bundle inventory rejects symbolic links that depend on paths outside
the bundle. Both retained product inventories match their plans, including
the 12 in-bundle links in the signed App. All 69 acceptance-tool tests passed
on `/opt/homebrew/bin/python3` 3.15.2, and the retained native CLI passed the
owned loopback check. Offline reconciliation of the eight plans still
reports nine qualified workflows, 20 known sends and a 21-send upper bound.

### Review of overlapping App and CLI work

An App receipt with a failed start gate now leaves the Companion timeline
unsettled for later cases, even when it reports its own work settled. The
regression test overlaps an App Check with a CLI Info timeout and confirms
that C4 cannot start on the strength of the earlier O3 verdict. C4 passes
once its independent quiescence receipt covers the end of both attempts.
All 70 acceptance-tool tests passed on `/opt/homebrew/bin/python3` 3.15.2.
Offline reconciliation of all eight retained plans passed integrity checks
and reports nine qualified workflows, 20 known sends and a 21-send upper
bound.

### Review of cross-interface ownership evidence

O5 reply isolation now requires a disposition for the overlapping operation
on the other interface. The regression tests verify that an incomplete trace
leaves the O5 case and cross-interface workflow unverified and the ownership
ledger pending. They also cover an attributed reply, discard or isolated inbox
consumption after the other interface dispatches. All 72 acceptance-tool tests
passed on `/opt/homebrew/bin/python3` 3.15.2. Offline reconciliation passed for
all eight retained plans, with cross-interface ownership still pending.

## Checks run

From the repository root, with `E` set to the private evidence directory:

```sh
PY3=/opt/homebrew/bin/python3
"$PY3" -B -m unittest discover -s tool -p 'tcp_deployment_acceptance_test.py' -v
"$PY3" -B -m unittest discover -s tool -p '*openhop_acceptance_test.py'
"$PY3" -B tool/check_tcp_deployment_loopback.py --cli-bundle "$E/native/cli/bundle" \
  --source-commit b6d1149b0cfb701a2902bbcf2fd4a227a7b22d96 --evidence-root "$E/loopback-2"
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin "$PY3" -B -m unittest discover -s tool -p '*_test.py'
"$PY3" tool/tcp_deployment_acceptance.py prepare --input "$E/private-input.json" --output "$E/draft-plan-final"
"$PY3" tool/tcp_deployment_acceptance.py validate --plan "$E/draft-plan-final/plan.json"
git diff --check
```

| Check | Result |
| --- | --- |
| Focused acceptance-tool tests | 41 passed, including the multi-plan summary regression |
| 1B.9 runner and summarizer tests | 51 passed |
| Owned loopback with the native CLI | Passed twice: `loopback-1` before the review fixes, `loopback-2` after |
| Development peer and channel audit Dart tests | `openhop_peer_test.dart` 32 passed, `channel_audit_test.dart` 16 passed |
| Full meshctl Dart suite | 334 passed (`final-meshctl.log`), with the Apple toolchain first on PATH for the native hook |
| Workspace analysis and format | `flutter analyze --no-pub --fatal-infos` and `dart format --set-exit-if-changed` reported no issues |
| Full Python tool suite | 794 passed (`python-suite-final.log`) |
| Follow-up focused and full Python suites | 44 and 797 passed with Python 3.15.2. The final full suite used the host's default `022` umask for the release-mode tests. |
| Follow-up native CLI on owned loopback | PING response-budget expiry and C12 Watch disconnect both passed (`loopback-followup-final`). |
| Follow-up offline plan and historic evidence | The draft validates with the same deployment digest. The historical summary has 14 qualified workflows, 18 known sends, a passing integrity check and updated binary capability. |
| Authorized live follow-up | G1, C1, C2 and C10 passed against the identified deployment. Reconciliation over all eight plans passed with 20 known sends. |
| Final PR validation | Repeated `dart test --concurrency=1 --reporter json` under `apps/meshctl` with 334 passing tests. `flutter analyze --no-pub --fatal-infos` reported no issues, and the three changed Dart files passed the format check. |
| Live plans | `prepare` and `validate` passed for r2, r3, r4 and every retest plan |
| Offline summary | Integrity passed over all seven plans; 18 known application sends |
| Markdown and patch | UTF-8, LF, final newline, fences, tables, local links and anchors (`check-markdown.py`), plus `git diff --check` |

Product source did not change. The CLI bundle and the signed App above are
the bytes that ran, and the executor re-hashed the CLI around each case. The
App inventory was re-checked at each App receipt. Changes to the development
peer and channel audit tools affect only source-only tools, so the Link, Core
and App suites and the VM GUI regression were not rerun. The App ran on the
host, launched from its executable with a private `--data-dir`. Because that
launch was attributed to the host application that already had local network
access, no macOS prompt appeared. How a Finder-launched App behaves on the
first LAN connection remains unverified.
