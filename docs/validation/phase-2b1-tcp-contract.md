# Phase 2B.1 TCP contract validation

## Checkout and scope

Reviewed on November 29, 2026, in the Meshchan repository root. The worktree
was on `master` at `fa69c68cdfc6117064460350e7a3396e0fb80d53` with an empty
worktree diff, empty index diff, and no untracked entries at intake.
`origin` is `https://github.com/007pig/meshchan.git` for fetch and push.
The local `origin/master` ref and HEAD matched the planning reference,
the merge of PR #62. No source difference affected the 2A handoff.
The comparison uses the local tracking ref as observed without a new fetch.

The authoritative planned contract and executable acceptance design are in
the [TCP transport specification](../protocol/tcp-transport.md).
This record covers document delivery and static source review.
Production TCP implementation and behavioral qualification are pending.

The verified interpreter was `/opt/homebrew/bin/python3`, Python 3.15.2.
The Homebrew Flutter SDK is `/opt/homebrew/share/flutter`, with cached
framework metadata at 3.50.0 and bundled Dart 3.14.0 stable. The bundled
Dart binary reported `macos_arm64`. The Flutter wrapper and build tooling
were unnecessary for these checks.

## Source findings and decisions

Reviewed the applicable Agent Guidance and CONTRIBUTING, developer and
testing instructions, 2A delivery and Steps 7–9 evidence, the architecture
and protocol baselines, the CLI guide, and the relevant openHop and hardware
records. The 2A tests and binaries retain their original evidence scopes.
[2A delivery](../releases/phase-2a-delivery.md) ·
[CLI migration](phase-2a7-cli-connection-targets.md) ·
[App migration](phase-2a8-app-connection-targets.md) ·
[Integration regression](phase-2a9-integration-regression.md)

| Boundary | Existing capability and source | Work due in 2B and decision fixed in 2B.1 |
| --- | --- | --- |
| Public Link and factory | `TcpTarget` validates and preserves exact fields. The public barrel exports the typed target and synchronous factory. The latter creates an unopened USB initialization wrapper and rejects TCP and BLE. [Exports](../../packages/meshcore_link/lib/meshcore_link.dart) · [Target](../../packages/meshcore_link/lib/src/connection_target.dart) · [Factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart) | Add internal `TcpTransport` via the existing factory, one independent unopened instance per creation. Reuse the target and API. Preserve the typed unsupported BLE branch. |
| Transport, USB and codec | `CompanionTransport.frames` is single-subscription. `SerialTransport` owns the serial reader, writes and close. `createUsbCompanionTransport` confines VID/PID, Heltec sync and completion policy to USB. The shared framing codec emits owned buffers and reports completed frames before a same-chunk error. [Interface](../../packages/meshcore_link/lib/src/transport/companion_transport.dart) · [Serial adapter](../../packages/meshcore_link/lib/src/transport/serial_transport.dart) · [USB wrapper](../../packages/meshcore_link/lib/src/transport/usb_initialization_transport.dart) · [Framing](../../packages/meshcore_link/lib/src/protocol/serial_framing.dart) | Use the shared codec with a worker-local TCP socket in the App. Keep 1–176 inner bytes and the 3-byte stream envelope. The channel codec permits a 165-byte payload in a 174-byte receive frame. [Channel codec](../../packages/meshcore_link/lib/src/protocol/companion_messages.dart) |
| Session and tasks | `MeshCoreSession` subscribes before open. It matches DEVICE_INFO and SELF_INFO in sequence, requiring both a local write result and a parsed expected reply. It keeps one pending slot and a bounded FIFO. `MeshCoreReception` owns the explicit inbox lease, holds off other reads, and bounds consumption. Ping/Responder and raw runners own their task timers. [Session](../../packages/meshcore_link/lib/src/session/meshcore_session.dart) · [Reception](../../packages/meshcore_link/lib/src/session/meshcore_reception.dart) · [Tasks](../../packages/meshcore_link/lib/src/diagnostics/diagnostic_tasks.dart) | Reuse association and existing 0 ms, 5 s and 15 s defaults. The initialization timer bounds connect, and a finite task can end sooner. Require independent actual cleanup and external ownership evidence for replies across attempts. |
| CLI input and session output | `runCli`, `SessionOptions.target`, and `requiredUsbTarget` implement explicit USB. `requiredPortOption` preserves the string. `infoFields`, `failureFields`, and Watch events project whitelisted fields. [Dispatch](../../apps/meshctl/lib/meshctl.dart) · [Input helpers](../../apps/meshctl/lib/src/business_input.dart) · [Session runner](../../apps/meshctl/lib/src/session_command.dart) · [Display](../../apps/meshctl/lib/src/cli_display.dart) | Share the TCP pair parser across applicable commands. Retain version 1 and exact USB outputs. TCP Info and Watch ready have a discriminated `connection` object in place of the USB-only `port` field. Other events and errors remain address-free. |
| Datagrams and recording | `DatagramInput.target` and `DatagramOptions.target` already carry `ConnectionTarget`. `ParameterInput` resolves operation-specific values. `runStoredDatagram` resolves parameters through Core. The unrecorded runner creates its own session, and `runRecordedDatagram` supplies a closure capturing the target. Core recording commits registration and checks cancellation before calling it. [Options](../../apps/meshctl/lib/src/datagram_options.dart) · [Dispatch](../../apps/meshctl/lib/src/stored_datagram_command.dart) · [Unrecorded](../../apps/meshctl/lib/src/datagram_command.dart) · [Recorded](../../apps/meshctl/lib/src/recorded_datagram_command.dart) · [Core recording](../../packages/meshchan_core/lib/src/recording/recording.dart) · [Raw operation](../../packages/meshchan_core/lib/src/recording/raw_operation.dart) | Add explicit TCP selection to the parser and preserve resolution, registration, cancellation, logical/save/cleanup results and exit precedence. Retain host-selected existing finite budgets. |
| App models and local projection | `DeviceModel` Check relies on a listed, nonstale USB selection. `DiagnosticsModel.canStart` checks listed/stale and freezes `frozenPort` and `attemptPort`. `DeviceInformation` and `DeviceCheckSnapshot` use path-only `port` fields. [Device](../../apps/meshchan_app/lib/device/model.dart) · [Diagnostics](../../apps/meshchan_app/lib/diagnostics/model.dart) · [Local Check projection](../../apps/meshchan_app/lib/runtime/device_protocol.dart) | Add explicit USB/TCP choice, static TCP validation independent of USB enumeration, and attempt-ID-scoped typed local targets. Show the TCP address in Device/Info only. Check remains a historical snapshot. |
| App admission and shutdown | `StartDeviceCheck` and `StartRecordedDiagnostic` already carry `ConnectionTarget`. Controller Diagnostic admission, both worker Start cases, and the `FiniteDeviceCheck.target` type enforce USB. `DeviceGate` leases across Refresh/Check/Diagnostics. The controller's normal Quit awaits affirmative release and observed worker exit. [Requests](../../apps/meshchan_app/lib/runtime/protocol.dart) · [Controller](../../apps/meshchan_app/lib/runtime/controller.dart) · [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) · [Check runner](../../apps/meshchan_app/lib/runtime/device_check.dart) | Admit USB and TCP through the typed worker paths. Keep one gate, attempt barriers and settlement ordering, including cancellation before acquisition and Quit. Checked both entitlements files and the Runner Xcode target's configured entitlements/signing. Outbound access on the built App remains a behavior check. |
| Storage and safe data | `ConnectionProfile.portHint` is a preset hint. The parameter resolver returns operation inputs. SQLite `databaseSchemaVersion` is 1. History safe export projects through explicit allowlists. [Profile](../../packages/meshchan_core/lib/src/models/connection_profile.dart) · [Resolution](../../packages/meshchan_core/lib/src/parameter_resolver.dart) · [Database](../../packages/meshchan_core/lib/src/storage/database.dart) · [History repository](../../packages/meshchan_core/lib/src/history/history_repository.dart) | No migration or saved TCP target. Core continues to receive the zero-argument closure. Addresses, credentials and raw frames stay out of safe error, Operation, History and export fields. |
| Development reference | `OpenHopTcpTransport` reuses serial framing and uses a local flush; its tests cover fragment/coalesced reads, late connect, paused delivery and peer closure. The peer's REST/WS and private delay policy live in the tools. [Development transport](../../apps/meshctl/tool/support/openhop_frame_transport.dart) · [Loopback tests](../../apps/meshctl/test/openhop_tcp_test.dart) | Use this as a reference for behavior and fault cases. The product adapter uses independent Link code and no REST/JWT or WebSocket. |

Reviewed these protocol contracts against the implementations above.
[Serial framing](../protocol/serial-framing.md) ·
[Session](../protocol/companion-session.md) ·
[Initialization](../protocol/companion-initialization.md) ·
[Channel datagrams](../protocol/channel-datagrams.md) ·
[Diagnostic tasks](../protocol/diagnostic-tasks.md) · [CLI](../cli.md)

The bundled Dart SDK's `lib/io/socket.dart` and VM socket implementation
expose a full-destruction Future through `RawSocket.close()`. The high-level
`Socket.close()` closes the write sink, while `Socket.destroy()` returns
`void`. The production adapter uses `RawSocket` so close can await the
acquired socket's release even when a write is backpressured. This is a
source check of the SDK contract. Adapter and peer release behavior will
be verified in 2B.2.

The upstream check used read-only GitHub file retrieval at the pins in the
transport baseline. In both Core revisions, the evict path retires the old
writer and installs a new queue. The reader awaits command handling, while
reply helpers enqueue into the current server queue. The binary send handler
awaits the bridge result before OK or ERR. The Repeater pin's proxy opens
TCP to the selected Companion and its persisted inbox path pops entries.
The MeshCore pin's Wi-Fi and Ethernet paths retain their send queues across
receive reset during client replacement, and the multi-interface manager can
forward replies across enabled interfaces. These are source findings for the
reviewed commits. A fresh Core queue does not establish isolation of a command
that had not yet produced its result.
[Source citations and revisions](../architecture/companion-transport-baseline.md#initial-acceptance-targets)

## First deployment qualification

Status applies to the evidence in its row. `SOURCE_REVIEWED` means pinned code
only. `HISTORICAL_OBSERVATION` includes separately identified historical
operator/config reports and dated measured behavior. `CURRENT_METADATA_VERIFIED`
requires fresh, authorized current-build or configuration evidence.
`CURRENT_BEHAVIOR_VERIFIED` requires a current run with matched deployment and
scenario evidence. `PENDING_VERIFICATION` means a verification path exists
and has yet to run. `UNKNOWN` marks facts the available records cannot resolve.
No row reached either current verified status in 2B.1. This table keeps its
2B.1 evidence. Later dated results are recorded separately, starting with the
[2B.5 deployment record](phase-2b5-tcp-deployment.md#ledger-status).

| Item | Available evidence | Source | Status and next verification |
| --- | --- | --- | --- |
| Deployment identity | Historically reported Repeater `1.1.5.dev231`, Core `1.1.4.dev9`, virtual Companion protocol 14/version `14.0`, and Heltec V4.3 with openHop `1.4.0`. Those reports do not bind today's installed builds to source hashes. | [Historical target B](../architecture/companion-transport-baseline.md#initial-acceptance-targets) | `HISTORICAL_OBSERVATION`. Current identity `PENDING_VERIFICATION`. Obtain redacted installed version/build identities and the selected virtual Companion/modem mapping from the operator or authorized management metadata. |
| Endpoint and access | Historical direct port 5050. No current host/port, listener scope, reachability, or access policy is established. | [Selected TCP continuation](phase-1d8-hardware-2026-11-15.md#explicit-tcp-continuation-and-real-rf) | `HISTORICAL_OBSERVATION`. Current binding/access `UNKNOWN`. Obtain explicit endpoint privately plus redacted effective binding, network boundary and ACL. Use a literal IP or verify single-address resolution from both product hosts. Verify access only in the authorized behavior window. |
| Binary stream protocol | Pinned Core parses the serial envelope. The historical TCP peer initialized and exchanged binary frames. | [Reviewed source and historical runs](../architecture/companion-transport-baseline.md#initial-acceptance-targets) | `SOURCE_REVIEWED` and `HISTORICAL_OBSERVATION`. Current `PENDING_VERIFICATION`. Verify direct binary query/start and socket framing in the authorized window. A text command interface is insufficient. |
| Binary capability | Pinned send/receive handlers and MSG_WAITING path. Historical TCP peers observed standard OK and exact binary RF trials and inbox retrieval. The historical record does not cover every current case. | [Binary push](https://github.com/openhop-dev/openhop_core/blob/e07722ea96093752ac8b3c6772d653f8b68224bf/src/openhop_core/companion/frame_server/push.py#L95-L131) · [TCP RF matrix](phase-1d8-hardware-2026-11-15.md#explicit-tcp-continuation-and-real-rf) · [Standard OK](phase-1d11-openhop-ok-investigation.md#upstream-contract-and-actual-observations) | `SOURCE_REVIEWED` and `HISTORICAL_OBSERVATION`. Current `PENDING_VERIFICATION`. Trace bounded `0x3E` send with associated OK and controlled ERR, `0x83`, `0x0A` retrieval yielding complete `0x1B`, and the empty-queue result. Use synthetic binary content and a consented test inbox. |
| Bridge sender | The pinned handler calls the configured bridge binary path and uses its result. Historical accepted sends and a delayed case were measured. The precise configured sender and completion semantics of the live deployment are unknown. | [Binary handler](https://github.com/openhop-dev/openhop_core/blob/e07722ea96093752ac8b3c6772d653f8b68224bf/src/openhop_core/companion/frame_server/commands_messaging.py#L151-L195) · [Timing investigation](phase-1d11-openhop-ok-investigation.md#upstream-contract-and-actual-observations) | `SOURCE_REVIEWED` and `HISTORICAL_OBSERVATION`. Current sender `UNKNOWN`. Confirm redacted sender wiring and identify what its awaited result proves. Compare authorized command/bridge completion with a separately attributed RF receipt. |
| Client slot | Pinned Core has one slot per Companion and evicts the older client. Historical connections were displaced before MeshCore One closed. This does not settle current rejection vs. replacement. | [Core source path](../architecture/companion-transport-baseline.md#initial-acceptance-targets) · [Historical displacement and passive window](../openhop-acceptance.md#passive-window-and-actual-direct-execution-follow-up) | `SOURCE_REVIEWED` and `HISTORICAL_OBSERVATION`. Current `PENDING_VERIFICATION`. Inventory slot policy and correlate separately authorized two-client behavior using a controlled Companion and held test sessions. |
| Inbox | Repeater pin can retrieve by consuming persisted entries. Build 5's B sessions reported 60 entries in 62 reads. Other-channel entries and chat can be consumed before filtering. | [Shared queue policy](../openhop-acceptance.md#prepare-a-reviewable-matrix) · [Build 5 accounting](phase-1d11-rf-matrix-completion.md#accounting-and-data-integrity) | `SOURCE_REVIEWED` and `HISTORICAL_OBSERVATION`. Current sharing/persistence across clients/interfaces `PENDING_VERIFICATION`. Verify queue scope and consumption with synthetic entries and explicit consent. Never purge an existing inbox. |
| Cross-interface ownership | Pinned Repeater WS uses the selected TCP server. Pinned native MeshCore can forward output to each enabled interface. The actual B interface inventory and routing are unknown. | [Pinned source paths](../architecture/companion-transport-baseline.md#pinned-firmware-differences) · [Repeater proxy](https://github.com/openhop-dev/openhop_repeater/blob/13eb8b2ea8b1cdb4a07ed6e282dc99e3aa8a5a8b/repeater/web/companion_ws_proxy.py) | `SOURCE_REVIEWED`. Current `UNKNOWN`. Inventory USB/BLE/TCP/WS and additional clients/proxies. Prove isolation or obtain and verify an enforceable sole command/inbox ownership window. |
| Reply isolation | Late work can enqueue into the replacement socket's current queue in both pinned Core versions. Separate native Wi-Fi/Ethernet source retains outgoing replies across replacement. Current openHop isolation for queued and still-running work has no evidence. | [Pinned reply ownership](../architecture/companion-transport-baseline.md#initial-acceptance-targets) | `SOURCE_REVIEWED`. Current `PENDING_VERIFICATION`. Run the two reply-origin scenarios, normal Check to Diagnostic, and uncertain manual retry under the documented deployment boundary. |
| Delay and close | A historical 15 s send timeout followed local flush while server logs showed a 19.1 s deferral. That close did not establish remote send revocation. The historical passive TCP window measured a lower bound of about 95 s. No current modem-fault or idle-close boundary is established. | [Delayed OK investigation](phase-1d11-openhop-ok-investigation.md#upstream-contract-and-actual-observations) · [Passive window](phase-1d8-hardware-2026-11-15.md#explicit-tcp-continuation-and-real-rf) | `HISTORICAL_OBSERVATION`. Current `PENDING_VERIFICATION`. Obtain effective idle and duty-cycle settings where available. Measure bounded deferred response, local cleanup, remote disconnect and separately authorized modem-fault behavior, with attribution. |
| RF topology | The historical Fabric reported two modem TCP radios and `origin_tx=all`. An operator identified one modem as physically distinct from USB A. The records establish end-to-end Direct RF exchanges and leave exact modem egress and current logical-to-physical mapping open. | [Historical Fabric](phase-1d8-hardware-2026-11-15.md#openhop-and-network-diagnosis) · [Build 5](phase-1d11-rf-matrix-completion.md#actual-host-matrix) · [RC1 Build 10](phase-1e12-publication.md#same-image-host-hardware-verification) | `HISTORICAL_OBSERVATION`. Current topology `UNKNOWN`. Identify the independently owned radio and actual Fabric routing. Correlate the exact RF trial with that modem and distinct peer. |
| Qualification conclusion | Historical direct TCP development peers established bounded initialization, binary/RF exchanges and selected cleanup cases on recorded builds. The planned product workflow and current deployment have no behavior signoff. | [Workflow acceptance and restrictions](../protocol/tcp-transport.md#qualification-decision) | `PENDING_VERIFICATION`. Keep replacement and uncertain retry unsupported until positive isolation evidence exists. Qualify any narrower exclusive workflow by its own evidence, including normal Check to Diagnostic if claimed. |

Historical runs used a separate openHop development peer. The November 17
Build 5 matrix exercised both PING/PONG directions. The November 23 RC1 Build
10 first attempt stopped on USB initialization before B TCP. The follow-up
on the same restored image observed one B-initiated Direct exchange and local
App Cancel/Quit. These outcomes apply to those artifacts and scenarios.
[Build 5 results](phase-1d11-rf-matrix-completion.md#actual-host-matrix) ·
[Build 10 first attempt](phase-1e12-publication.md#same-image-host-hardware-attempt) ·
[Build 10 follow-up](phase-1e12-publication.md#same-image-host-hardware-verification)

The separately selected WebSocket development path used JWT and has its own
historical initialization and interrupted passive-window evidence. REST/JWT
management reads give metadata only. Native Wi-Fi/Ethernet firmware and
transparent serial bridges are separate later categories with their own
binary, ownership and release requirements.
[Development interface boundaries](../openhop-acceptance.md#reviewed-compatibility-baseline) ·
[WS history](../openhop-acceptance.md#passive-window-and-actual-direct-execution-follow-up)

## Checks and execution boundaries

- Verified the repository root, branch, worktree and staged status, HEAD,
  remote, local tracking ref and historical reference with `git rev-parse`,
  `git status --short --branch`, `git remote -v` and `git show -s`.
- Verified the installed Python and bundled Dart versions with their absolute
  binaries and read Flutter SDK version metadata with `jq`.
- Traced the local sources and checked the fixed upstream GitHub files listed
  above. Reviewed historical records separately against the deployable product
  and development-peer boundary.
- `git diff --check` and `git diff --cached --check` passed.
  `git diff --no-index --check -- /dev/null <file>` reported no whitespace
  diagnostics for either new file. Its status 1 reflects the file addition.
- A read-only `/opt/homebrew/bin/python3 -c` check passed for strict UTF-8,
  LF and final newlines across all five files. It checked table columns,
  headings and code fences in both new documents, resolved 101 relative links
  and heading anchors in the new content, and parsed all six JSON/NDJSON
  examples against their field and privacy boundaries. The final scope check
  found five Markdown paths and an empty index.
- A separate read-only review compared the contract with the Session, CLI,
  App, and bundled Dart implementation. The final text bounds the release
  guarantee to connector settlement and actually acquired sockets, preserves
  the Session's event-order semantics, covers an old ERR during B's
  initialization, and names specific product entry-point checks.
- No product tests, builds, GUI, raw TCP or RF actions, inbox reads, deployment
  mutations, or live metadata reads were run. The local records and pinned
  public source cover the available evidence. No authorized current deployment
  metadata or behavior session was available to this review.

### Follow-up on the TCP contract review

- The bundled Dart 3.14.0 VM can begin another address candidate before the
  first connect settles. The first single-client deployment therefore needs
  a literal address or verified single-address resolution from the product
  hosts. Multi-address deployments need separate ownership evidence for
  overlapping candidates within one open.
- The existing product PING response timer starts before send submission.
  The revised contract specifies sizing the response timeout independently
  of the command and task budgets. The production clock origin stays the
  same. [PING timer](../../packages/meshcore_link/lib/src/diagnostics/ping_task.dart)
- A temporary dependency-free probe ran with the bundled Dart binary using
  `dart --disable-dart-dev <probe.dart>`. Completing a write-abort Future
  immediately after queuing two frames and a stream error delivered the
  abort before frame two. Waiting for stream termination delivered both
  frames and the error or clean EOF before the abort. Pausing the
  subscriber held stream delivery open until subscription cancellation.
  The probe used only Dart Streams and Futures and was removed after the
  check. The 2B.2 fixture still needs to verify the adapter and Session.
- Repeated the tracked, staged, and new-file whitespace checks with Git.
  The Python 3.15.2 document check passed for all five files, including 102
  relative links and heading anchors and all six JSON/NDJSON examples.
  These revisions changed only the specification and verification record.

## Handoff to 2B.2

Implement internal `TcpTransport` and bind its default branch in
`companion_transport_factory.dart`. Retain factory signatures, exports, and
USB and BLE behavior. Reuse `CompanionTransport` and both halves of the
framing codec. Keep connector and socket instrumentation package-internal.
Use the existing Session and finite task types for loopback integration.

Start with an owned loopback server and controlled synthetic I/O. Cover
fresh unopened factory identity and zero pre-open acquisition, exact target
forwarding, split and coalesced frames, maximum wire/content sizes, buffer
ownership, and valid frame before a trailing bad frame. Exercise clean and
partial EOF, invalid length, noise limit, short/zero writes and write
failure, refused open,
cancel before and during connect including before the connection task exists,
late-socket destruction, pause/cancel, close while awaiting write readiness,
failed or unconfirmed release, repeated close, and first-fault races. With
a write stalled on a short or zero write, deliver two valid frames followed
by an outer framing fault in one read. Verify that Session observes both
frames before the stream fault and that an aborted write cannot win as the
primary fault. In a separate run, deliver clean EOF during a stalled write
and require `disconnected`. Exercise a send attempted during queued
inbound termination, plus pause and cancel while delivery is pending.
Verify zero additional socket writes and that actual close completes once
socket release is confirmed even if public delivery stalls. Assert
query/start order, distinct local and remote results, deadline nesting and
Session timer callback order, the absence of automatic retries, and bounded
binary send/reception including inbox lease behavior.
Add the controlled ownership scenarios and their negative controls at the
fixture level. Retain the USB factory regression and BLE refusal coverage.
[2B.1 lifecycle](../protocol/tcp-transport.md#lifecycle-and-cleanup) ·
[Acceptance scenarios](../protocol/tcp-transport.md#reply-ownership-and-acceptance-scenarios)

Later 2B steps own product entry-point integration and acceptance. Exercise
these checks using owned fixture targets and an owned database before the
signed-build and deployment runs:

- Through the CLI dispatcher, reject missing and mixed selections with exit
  64 and zero network, storage or factory calls. Check the USB output shape
  and exact path against the 2A baseline. Check TCP Info and Watch ready
  against the version 1 examples. Exercise all four datagram leaves, including
  recorded admission with registration-before-factory, cancellation before
  connect, and address-free errors and output. Use controlled delayed
  acceptance in a TCP PING. With ample command and task budgets, a short
  response budget must yield `responseTimeout` while local send acceptance
  is still pending. A separately started fixture case
  with a sufficient response budget must require actual OK and the exact
  PONG for success. Check the same clock origin for the recorded App path.
- Through the App model, controller and worker, switch mode and enter or edit
  a TCP target with no connection before explicit Start. Verify TCP admission
  with empty and stale USB lists. Hold Start acknowledgment, edit the target,
  and verify the admitted attempt still uses its captured target and local
  result projection. Hold actual close or observer cleanup through Cancel
  and normal Quit, and assert the gate and exit barriers. Exercise both
  transport directions of the shared gate and confirm USB and offline
  behavior, History and safe export.

Adapter work can proceed immediately. The minimum external inputs
for deployment acceptance are the exact chosen endpoint supplied privately,
build and redacted listening/access/configuration metadata, the mapping to the
independent modem and test RF peer, and an authorized test-only window covering
potential replacement, shared-inbox consumption, RF, and fault cases. The owner
must also provide a way to verify command origin and either endpoint reply
isolation or enforced exclusive admission and remote quiescence. Metadata alone
leaves behavior pending. Without reply ownership evidence, the affected
workflows and any potentially contaminated command results remain unconfirmed.
