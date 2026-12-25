# Direct TCP Companion transport

## Scope and status

Phase 2B.1 defines the production contract and first deployment acceptance
for explicit direct TCP. Phase 2B.2 implements the shared Link adapter and
default factory and validates them with owned loopback and controlled I/O.
Phase 2B.3 connects the product CLI to the shared adapter through explicit
TCP arguments. Phase 2B.4 connects the macOS App's Device Check and recorded
diagnostics to the same adapter. Phase 2B.5 adds the deployment acceptance
tool and records qualification on one controlled deployment. Phase 2B.6
adds repeatable integration and evidence checks. New live work requires a
current authorized deployment window. The openHop development tools have a
separate TCP path.
Phase 2B covers initialization, binary commands and bounded tasks, and basic
disconnect, cancellation and release. CLI Watch retains its optional duration
and otherwise observes until stopped or failed.

Phase 2C owns production BLE, 2D owns saved connections and migration, 2E owns
automatic reconnect, switching and task recovery, and 2F broadens deployment
coverage and handles engineering delivery. Direct TCP uses a raw byte stream
on a controlled network with deployment-provided access controls. The product
contract includes neither a TLS or authentication handshake nor REST/JWT,
WebSocket, discovery, transport fallback, or automatic resend.

Each TCP transport accepts one Open. The [App's optional TCP Check
policy](../../apps/meshchan_app/README.md#optional-tcp-check-retries-2e5)
can create a fresh Session and transport after a confirmed temporary
resolver failure before dialing and complete local release. The system
connector still receives the original host and port and owns address
selection. Its generic errors cannot qualify. No transport retries a
connection or replays a command.

## Source baseline

The merged 2A baseline supplies the typed target, synchronous factory, and
migrated USB entry points. The 2B.1 record maps the existing call paths and
preserves the evidence status of each deployment claim.
[2A delivery](../releases/phase-2a-delivery.md) ·
[2B.1 validation record](../validation/phase-2b1-tcp-contract.md) ·
[2B.2 implementation and validation](../validation/phase-2b2-tcp-transport.md) ·
[2B.3 CLI integration and validation](../validation/phase-2b3-cli-tcp.md) ·
[2B.4 App integration and validation](../validation/phase-2b4-app-tcp.md) ·
[2B.5 deployment acceptance](../validation/phase-2b5-tcp-deployment.md) ·
[2B.6 integration regression](../validation/phase-2b6-integration-regression.md) ·
[2B source delivery](../releases/phase-2b-delivery.md)

The design uses the public Link contracts, the serial framing codec, and the
existing Session and task contracts. The development TCP adapter and loopback
tests provide behavior and race-test references. Production code has no
dependency on the development tool or its connection and management policy.
[Public Link API](../../packages/meshcore_link/lib/meshcore_link.dart) ·
[Development adapter](../../apps/meshctl/tool/support/openhop_frame_transport.dart) ·
[Development tests](../../apps/meshctl/test/openhop_tcp_test.dart)

## Responsibilities and API

| Owner | Contract |
| --- | --- |
| Target | Reuse public `TcpTarget(host: ..., port: ...)` as a pure explicit value. |
| Factory | Keep `CompanionTransportFactory` and `createCompanionTransportFactory(appCompletionQueries: ...)`. The default switch creates a direct TCP adapter and retains the typed unsupported BLE branch. Every invocation returns an independent unopened instance, including equal targets. TCP configuration and construction perform zero I/O or platform queries. |
| Adapter | Internal `TcpTransport` implements `CompanionTransport` using `dart:io` and opens a single byte pipe on explicit `open()`. It owns framing, one socket reader, writes and actual socket release. Its connector, socket facade, and failure details are package-internal. |
| Session | Own one fresh transport for one attempt. Subscribe before open, read once without pausing, and reuse the existing command association, timers, bounded ready FIFO and sole explicit inbox read lease. |
| CLI and App | Validate and freeze the explicit target before admission. CLI owns its local attempt and output. App passes a typed value to its existing worker. The worker creates and owns the TCP socket, transport and Session through release. TCP uses no Flutter root broker. |
| USB policy | `appCompletionQueries` applies only to USB initialization. VID/PID lookup, Heltec startup synchronization, and USB-specific completion queries stay with USB. |

Use one `RawSocket.startConnect` invocation with the exact target fields. DNS
resolution and the Dart socket implementation's address selection happen in
open. There is one logical connection attempt, with no application-level
redial, fallback, or socket reuse. For a name with multiple resolved
addresses, the SDK may start another candidate before the first has settled.
The first deployment constrains these candidates as part of qualification.
An accepted socket gets its receive subscription before open completes.
Require the public frame subscriber before opening. Keep the native
subscription unpaused and use asynchronous ordered delivery to the public
subscriber.

## Target and input rules

Use the existing static `TcpTarget` rules. Accept ASCII DNS names with
1–63 byte labels consisting of letters, digits, and internal hyphens, up to
253 bytes before an optional final dot. Single labels, Punycode and numeric
single labels are valid. Dotted all-numeric names must parse as IPv4 literals.
Accept IPv4 and bare IPv6 literals without brackets or zone IDs. Reject
whitespace, Unicode host spelling, URLs, credentials, and embedded ports.
Require an independently supplied integer port in `1..65535`. CLI and App
port text uses ASCII decimal digits only, including optional leading zeros.
Validate the whole string and range before attempting I/O. There is no default
port. Keep host spelling verbatim. Equality uses the exact host string and
integer port, with no DNS, case, or IP normalization.

Display a host and port together as `host:port` or `[IPv6]:port`. Brackets
belong to display only. Structured local output keeps the raw host and the
separate integer port. USB retains the exact nonblank, NUL-free path and its
existing path validation. A URL-shaped USB path still selects USB.
[Target implementation](../../packages/meshcore_link/lib/src/connection_target.dart)

## Framing and capacity

Use `encodeSerialFrame` for host output and one `SerialFrameDecoder` per
connection for device input. The host marker is `0x3C` and the device marker is
`0x3E`. A uint16 little-endian content length follows the marker and counts
the opcode and remaining inner bytes. The three outer bytes are excluded.
TCP delivers an ordered byte stream in arbitrary chunks. Split and coalesced
reads use the same incremental decoder. Complete frames delivered to the
Session own independent content buffers. Encoding copies caller content
before asynchronous writes. Frames already completed in an input chunk are
published in wire order before its first terminal error. Discard the
remaining bytes after that error and end the attempt.

| Input or limit | Contract |
| --- | --- |
| Inner Companion content | `1..176` bytes, at most 179 with the TCP envelope. |
| Binary channel receive | At most 174 inner bytes with the legal 165-byte radio payload and 9 bytes of Companion metadata. Channel send limits remain route dependent. |
| Clean peer EOF | Call `finish()` once. Between frames, end the stream and report Session `disconnected` if active. Permitted discarded noise alone is a clean framing end. |
| EOF in a header or body | Emit the decoder's `truncatedFrame` fault followed by stream termination. |
| Invalid declared length | Emit `invalidLength` and terminate, including zero or over 176. |
| Out-of-frame noise | Use the decoder default of 1,024 skipped bytes between completed frames. The next skipped byte produces `noiseLimitExceeded`. |
| Local shutdown | Discard partial decoder state. A local cancel generates no synthetic peer EOF or truncation fault. |

Handle `RawSocketEvent.read` with nonblocking reads and use
`readClosed` or the final socket event to finish input once, after consuming
available input and while the attempt is still active. A read error ends the
attempt as a transport failure without manufacturing an EOF.

The TCP envelope, inner Companion frame, and wireless payload have separate
limits and meanings. Keep the channel encoder/decoder and diagnostic content
checks unchanged. Parse the outer header before interpreting any opcode.
[Serial framing](serial-framing.md) ·
[Channel layers and opcodes](channel-datagrams.md#layers-commands-and-fields) ·
[Channel capacities](channel-datagrams.md#capacity-and-implementation-discrepancies)

## Initialization and time budgets

The Session registers its transport subscription before opening and owns the
total initialization timer. It runs `DEVICE_QUERY` (`16 03`) expecting parsed
`DEVICE_INFO` (`0D`), then `APP_START` (`01`, seven reserved zero bytes, and
the application name) expecting parsed `SELF_INFO` (`05`). Each step advances
only after the local write and first permitted response both succeed, in
either arrival order. An ERR while a request is pending terminates the
Session. Other valid unmatched responses are observations. The app target
version stays 3. Initialization sends no inbox reads and both commands can
change Companion state. Info and Check also require permission to connect.

| Clock | Owner and boundary |
| --- | --- |
| TCP connect | DNS and connection establishment spend the remaining Session initialization budget and, for a finite datagram task, its remaining task budget. There is no additional TCP timer, separate user option, or budget added to initialization. Effective initialization or task expiry starts Session shutdown, which requests cancellation of the connector. A direct adapter test must supply its own deadline and call close. |
| Total initialization | Session default 15 s from before open through startup delay, both local writes, and both replies. Explicit startup delay defaults to 0 ms and counts inside this budget. |
| Per command | Session default 5 s from pending registration at dispatch to local write and matching reply. It excludes FIFO wait. The existing `sendTimeout` seam defaults to `requestTimeout`. A command timeout is session-terminal. |
| Whole finite datagram operation | Raw send/listen and Ping/Responder runners start their existing monotonic task deadline before Session connect. It covers initialization, FIFO wait, the operation, and nested receive/response windows. Storage preparation/registration precede it. Cleanup, saving results, and output finalization can outlast it. |
| PING response | The existing CLI `--response-timeout` or App diagnostic response timeout starts immediately before the high-level send call. It includes any FIFO wait and time awaiting send acceptance until the first exact PONG. Local send settlement is still required for success. |
| Watch | Its optional duration starts at ready. Without it, signal or failure ends observation. Watch performs no inbox retrieval. |

Run overlapping budgets concurrently so the first effective expiry stops
logical work. Preserve the Session's Dart timer and event-order semantics.
An expired timer takes effect when its callback runs and the attempt is still
active. I/O scheduled first may finish or advance a Session step before the
timer callback. Preserve the finite runners' existing monotonic elapsed
checks at their task boundaries. Socket progress, unrelated input, queue
notices, and duplicate replies never renew deadlines. Preserve current
CLI `--timeout`, `--init-timeout`, `--startup-delay` and task budget options
and App Check and diagnostic budget inputs. For a controlled deployment whose
duty-cycle delay can exceed 5 s, choose an explicit existing request budget
that covers local write plus the expected delay to OK or ERR. For PING,
also set the existing response timeout to cover the time from send
submission through the anticipated PONG, including server deferral and any
FIFO wait. A short response timeout can end the task while it still awaits
acceptance even when both other budgets have time left. Give the whole task
enough time for initialization and those overlapping waits. Keep the
production PING clock origin on TCP, with `responseTimeoutFromAcceptance`
left at its default `false`. Record the configured budgets and observed
acceptance and PONG timing in deployment evidence.
Keep the global defaults and the 2B option set. A dedicated send-only override,
if needed later, should change only the explicit channel-send budget via the
existing Session seam and preserve the total task deadline.

A complete frame write through `RawSocket.write` establishes the production
local write boundary once the socket has accepted every byte. The development
tool's `Socket.flush()` establishes its local sink boundary. A correctly
associated Companion OK completes local acceptance after the local write
succeeds. A correlated receiver observation or exact PONG provides separate RF
or application round-trip evidence. Local cleanup has its own evidence. A timeout,
cancellation, or socket close leaves dispatched work with no confirmed reply
unconfirmed. Accepted work or delayed server work can still send after close.
[Initialization matching](companion-session.md#matching-and-failures) ·
[Session deadlines](companion-session.md#deadlines-cancellation-and-cleanup) ·
[Task deadlines](diagnostic-tasks.md#observation-time-and-settlement)

## Lifecycle and cleanup

The adapter has one progression through unopened, opening, open, stopping
and terminal. A fault can enter stopping from opening or open. One stored
close Future reports actual local release. A separate stored terminal cause
preserves the first effective operation fault.

| Event | Required action and evidence |
| --- | --- |
| Close before open | Enter terminal and end public delivery. No connector or socket was acquired. Future open and sends fail safely. |
| Cancel or timeout while opening | Invalidate the attempt and settle logical open promptly. Observe the outstanding `startConnect` Future, including DNS. Cancel the connection task as soon as it is available, and observe the task's socket Future on every path. |
| Socket arrives after stop | Its original attempt owns and destroys it. Never publish ready, start a live reader, or transfer it to the next attempt. Actual close stays pending until the connector settles and any acquired socket is released. |
| Write pending during local close | Stop write admission, disable write readiness, and settle the public pending send promptly. Start full socket close without waiting for a graceful output drain or the peer. Ignore old readiness callbacks. The production adapter has no IOSink flush Future to settle. |
| Inbound termination interrupts a write | Stop socket I/O and start actual close immediately. Use the frame stream for the terminal cause. Order settlement of interrupted or racing sends after that stream notification as specified below. |
| Peer EOF or error races local stop | Deliver at most one terminal event for an effective fault. Preserve an already observed primary fault or committed command fact. If local stop wins, suppress subsequent input and late I/O faults as operation results. Record any independent cleanup failure. |
| Socket open, read, write, or parse fails | Stop admission, surface a controlled error through the operation Future or stream, and start the shared cleanup. Attach error observers at initiation to each asynchronous operation. Publish earlier decoded frames before publishing a decoder error. |
| Public subscriber pauses or cancels | Request terminal shutdown. End delivery independently of native cleanup. A paused or absent public observer cannot hold socket release by blocking stream `close()`. Session owns and cancels its own subscription after transport close. |
| Second open, out-of-state send, repeated close | Reject a second open, sends outside open, and overlapping sends with a controlled state failure. A send racing already queued inbound termination follows the ordering rule below. Return the same pending, successful, or failed close result each time. |
| Actual close succeeds or fails | For each acquired socket, await `RawSocket.close()` and cancel/await the owned receive subscription where installed. Discard pending write bytes and readiness interest. A failed cleanup step retains its own failure and still attempts remaining safe steps. |

When EOF, a read fault, or a decoder fault stops the connection, queue the
completed frames ahead of the stream terminal notification. Use stream done
for clean EOF and one stream error for an inbound fault, followed by done.
The blocked send and any send attempted while that notification is queued
perform no further writes. Their public failures wait until the stream
terminal notification is delivered or the owner explicitly stops delivery
by closing, pausing, or canceling. This lets Session observe prior frames
and classify the inbound cause before a write-abort Future can compete
with it. A write fault that independently wins first still reaches Session
through the write Future. Start the internal release path without invoking
the owner's early-settlement path. With an unpaused subscriber, completion
of the public stream controller's close Future can acknowledge terminal
delivery. Permit Session to call close from its stream callback. Keep actual
socket release independent of the public delivery barrier, including when
the subscriber pauses or cancels.

Turn off initial write readiness. Hold at most one encoded write with an
offset. Reject invalid caller frame length before socket I/O. Attempt a
nonblocking write at dispatch. If it is partial or zero,
rearm the one-shot write event and continue at that offset. Enable write
events only while a write needs them. Complete `sendFrame()` once the entire
frame has been accepted. Session deadlines and cancellation bound the
logical wait.

`RawSocket.close()` exposes a Future for full connection destruction.
Await it independently of peer EOF and the public stream controller.
Continue to observe the connection task's result after requesting
cancellation. A terminal connector failure can establish that no socket
was transferred and no socket can later be transferred by that task.
The SDK owns all address candidates it never transfers. Its cancellation
requests native close and can settle the task before those private candidates'
destruction events. The adapter's release guarantee covers its connector
ownership and every socket the SDK transfers to it. It does not attest
individual SDK-internal descriptor closure or that the server saw no connect.
An injected connector must likewise settle ownership or transfer any acquired
socket for observed close. If it cannot establish either fact, keep release
unconfirmed. 2B.2 must exercise held connect and write paths with
deterministic tests, plus independent loopback disconnect evidence for
acquired sockets.
If the SDK or connector leaves release unconfirmed, keep close pending or
return a classified cleanup failure with unknown release. No elapsed time,
cancel acknowledgment, stream controller done event, or detached Future can
stand in for release. SDK address resolution may outlive logical cancellation.
[Existing transport boundary](../../packages/meshcore_link/lib/src/transport/companion_transport.dart)

Local stop invalidates timers and callbacks by attempt identity. Session owns
logical initialization and command settlement, invalidates its pending/FIFO
work, and awaits actual transport close and inbound-subscription cancellation.
Task runners freeze logical results and preserve cleanup as a separate result.
CLI and App owners settle their own observers, and recorded operations settle
the applicable saves. App worker releases its device lease only after the
existing gate's required release and observer facts. Pending cleanup keeps
the gate occupied. Failed or unknown release quarantines it. Normal Quit
requires affirmative worker resource release and observed worker exit if
started, with draft, storage, maintenance, and recording barriers intact.
Worker exit by itself cannot prove release.
[Task cleanup](diagnostic-tasks.md#results-and-actual-cleanup) ·
[App normal Quit](../architecture/flutter-host.md#normal-quit-and-desktop-behavior)

## Errors and safe projections

Reuse the existing Session classifications and safe CLI/App fields. Keep TCP
operation stage and decoder category structural in the adapter. Session
`cause` remains internal debugging data. The TCP adapter must not format
native exception strings, socket addresses or input bytes into projected errors.

| Condition | Session or admission result | Host handling |
| --- | --- | --- |
| Missing, mixed or invalid selection | Pre-admission input rejection | CLI usage 64. App reports invalid form/input and leaves transport unopened. |
| Known local ownership conflict | Existing App `deviceBusy` or applicable storage/task admission failure | Use the existing local busy category. No remote occupancy claim. |
| DNS, connection refusal, open/read/write failure | `transport` at the current Session stage | CLI expected failure 69. App safe Session failure. TCP connection refusal establishes refusal of the connection. It does not establish Companion busy. |
| Outer frame decoder fault | `transport`, as with an error from the source transport stream | Retain the safe decoder category internally. No new Session enum or machine fields. |
| Invalid inner response | `protocol` | Safe Session failure. |
| Associated explicit Companion ERR | `deviceRejected` with safe numeric code and known name if available | Preserve the device's reported result. No remote slot reason without explicit evidence. |
| Clean remote EOF, no reply, or expired operation | `disconnected`, `requestTimeout`, `initializationTimeout`, or existing task timeout | Preserve facts already observed. Reason for remote silence or closure is unknown. |
| Local cancel | `canceled` or existing task cancel result | Keep first effective stop precedence, including CLI SIGINT/SIGTERM. |
| Actual close or observer cleanup fails | `cleanup` or existing host cleanup failure | Separate cleanup evidence. With no earlier cause, use the existing finalization failure rule. App prevents new admission when the release barrier fails. |

The safe projections whitelist session kind, stage, opcodes and device error
code/name where applicable. Signal, output and cleanup precedence stays
with the existing host contracts. For CLI, preserve exit 0 for success,
64 for usage, 69 for expected device/task or cleanup failures, 74 for
applicable host/output failures, 70 for unexpected process failures, and
130/143 for the first effective SIGINT/SIGTERM. An earlier primary failure
survives later signals or finalization errors. A provisional success can
still fail during finalization.
[CLI finalization](../cli.md#independent-finalization-output-and-exit-codes) ·
[Datagram failure precedence](../cli.md#new-machine-schema-and-exit-precedence)

## Product CLI contract

`info`, `watch`, and `datagram send/listen/ping/respond` require exactly one
selection mode. USB uses `--port <usb-path>`. TCP uses both
`--tcp-host <host>` and `--tcp-port <port>`, each once. Reject missing or mixed
flags, repeated TCP options, and invalid values before data directory
selection, signal registration, device access, storage admission, or recording.
All six callers use the same parser and pass its typed `ConnectionTarget`
to the existing runner. `ports` and
`port-check` remain native serial diagnostics.
Datagram content, route, channel and profile resolution keep their existing
validation boundaries. In recorded mode Core commits registration and
checks cancellation before invoking the zero-argument closure over the
explicit target.

CLI commands using documentation addresses. The [CLI guide](../cli.md#connection-selection)
also shows complete examples for the four datagram operations.

```sh
meshctl info --tcp-host companion.example --tcp-port 5050 --json
meshctl watch --tcp-host 2001:db8::25 --tcp-port 5050 --duration 10 --json
```

The CLI uses `schemaVersion: 1` and preserves the USB Info and Watch-ready
shape, including the top-level string `port`. In the TCP Info and
Watch-ready alternative, omit `port` and require
`"connection":{"kind":"tcp","host":"companion.example","port":5050}`.
The nested port is an integer. Consumers distinguish TCP by the presence of
`connection.kind == "tcp"` and legacy USB by the existing top-level string
`port`. This is additive for the new opt-in TCP invocation. Replacing the
existing USB `port` type or removing the field from USB would be breaking.
Watch state, unassociated response, failure and end records retain their
existing address-free shape. Datagram result envelopes stay address-free.
CLI schemaVersion and SQLite schema version are independent.

Info JSON after confirmed cleanup, using synthetic fields:

```json
{
  "schemaVersion": 1,
  "command": "info",
  "connection": {"kind": "tcp", "host": "companion.example", "port": 5050},
  "initializationCompleted": true,
  "sessionClosed": true,
  "appTargetVersion": 3,
  "device": {"protocolVersion": 14, "firmwareVersion": "example", "firmwareBuildDate": "Nov 29 2026", "hardwareModel": "Example Companion", "maxContacts": 64, "maxChannels": 8, "repeatEnabled": false, "pathHashMode": 0},
  "self": {"nodeName": "Example", "advertType": 1, "txPowerDbm": 10, "maxTxPowerDbm": 20, "radioFrequencyKhz": 915000, "radioBandwidthHz": 125000, "radioSpreadingFactor": 7, "radioCodingRate": 5, "publicKeyPrefix": "0123456789abcdef"}
}
```

Text uses the existing Info fields and escaping. The following shows
the connection and status portion of a Watch-ready record. Info prints the
same projection without the `ready:` heading and with `sessionClosed: true`
after cleanup.

```text
ready:
connection:
  kind: tcp
  host: 2001:db8::25
  port: 5050
initializationCompleted: true
sessionClosed: false
appTargetVersion: 3
```

Successful Watch NDJSON example, showing selected lines. The
`ready` record represents a snapshot at that moment.

```ndjson
{"schemaVersion":1,"command":"watch","event":"state","previous":"opening","state":"initializing"}
{"schemaVersion":1,"command":"watch","event":"ready","connection":{"kind":"tcp","host":"2001:db8::25","port":5050},"initializationCompleted":true,"sessionClosed":false,"appTargetVersion":3,"device":{"protocolVersion":14,"firmwareVersion":"example","firmwareBuildDate":"Nov 29 2026","hardwareModel":"Example Companion","maxContacts":64,"maxChannels":8,"repeatEnabled":false,"pathHashMode":0},"self":{"nodeName":"Example","advertType":1,"txPowerDbm":10,"maxTxPowerDbm":20,"radioFrequencyKhz":915000,"radioBandwidthHz":125000,"radioSpreadingFactor":7,"radioCodingRate":5,"publicKeyPrefix":"0123456789abcdef"}}
{"schemaVersion":1,"command":"watch","event":"end","reason":"duration","exitCode":0,"cleanup":"succeeded"}
```

Failure examples. A missing TCP port prints
`Error: --tcp-host and --tcp-port must be supplied together.` on stderr and
exits 64 with no result. Connection failure before initialization gives Info
empty stdout and exit 69, with a safe stderr diagnosis such as:

```text
Error: Session failure: {"kind":"transport","stage":"opening","commandOpcode":null,"expectedResponseOpcode":null,"deviceErrorCode":null,"deviceErrorName":null}
```

Watch uses the same stderr diagnosis and these NDJSON records on stdout in
addition to applicable state records. The end line below assumes confirmed
cleanup and observer settlement.

```ndjson
{"schemaVersion":1,"command":"watch","event":"failure","kind":"transport","stage":"opening","commandOpcode":null,"expectedResponseOpcode":null,"deviceErrorCode":null,"deviceErrorName":null}
{"schemaVersion":1,"command":"watch","event":"end","reason":"failure","exitCode":69,"cleanup":"succeeded"}
```

## macOS App contract

- Device offers explicit USB and TCP choices, with separate Host and Port
  fields for TCP. Only USB Check/Diagnostic readiness depends on selected
  path, listed presence and a fresh USB enumeration. Switching the form mode,
  editing it, opening the App, and navigating are offline. Refresh remains a
  USB enumeration action.
- TCP Check and Diagnostic Start require a valid explicit TCP target and
  pass the existing runtime, gate, IME composition, and operation admission
  checks. Check options apply only to Check. Diagnostics use their own
  parameters and can start without a successful Check. Each Start captures
  the shared Device selection and its own operation inputs. The attempt keeps
  its target through edits, delayed Start acknowledgments, and cleanup.
- Both Start paths carry `ConnectionTarget` through controller validation,
  pending admission, and worker admission. One gate covers USB Refresh and
  USB or TCP work. Request/lease generations and cleanup barriers continue to
  apply. Device Check does bounded query/start and closes. TCP sends one
  DEVICE_QUERY and one APP_START and uses no USB completion queries.
  Its UTC-timestamped result is historical and can be visible while cleanup
  is pending. It carries no ongoing online status.
- `DeviceInformation` and `DeviceCheckSnapshot` hold their own typed target.
  The Diagnostics model keeps the target of the latest Start and the fallback
  for a retained previous result, keyed by attempt ID. Device displays exact
  endpoints for the current form and explicit Info/Check. Diagnostics shows
  the TCP kind and observed attempt ID, or the exact local USB path.
- Diagnostics reuse Ping/Responder, recording, History, Cancel and the
  existing Quit contract. Recorded operation parameters and snapshots for
  History still exclude the connection target.

The project does not currently enable App Sandbox. Debug/Profile entitlements
enable JIT and the development network server. Release's entitlements are
empty. The project uses its existing signing setup and local ad hoc policy.
The 2B implementation requires no anticipatory `network.client` entitlement
change. The 2B.4 validation record tracks the signed Release app's effective
entitlements, local outbound connection, and applicable OS/network outcomes.
Sandbox or distribution configuration changes require their own review.
[Debug/Profile entitlements](../../apps/meshchan_app/macos/Runner/DebugProfile.entitlements) ·
[Release entitlements](../../apps/meshchan_app/macos/Runner/Release.entitlements) ·
[Host signing baseline](../architecture/flutter-host.md)

## Data and privacy

`ConnectionProfile` remains a parameter preset. Its existing `portHint`
grants no device selection, ownership or connection permission. Active TCP selection lasts only for the current CLI invocation or App
session. SQLite schema 2 can separately store a user-authored TCP host and
port as offline connection data. Core keeps its zero-argument recording
transport closure and owns storage and registration ordering. Use explicit field projections.
Connection addresses and ports are restricted to the local selection and
Info views described above, including CLI Watch ready. Safe errors,
Operation/History persistence and safe export gain no connection address,
port, credential, raw frame, or newly allowed content field. Publish
documentation addresses and sanitized structural evidence only.

## Deployment qualification

The first candidate is the user's controlled openHop direct TCP Companion.
Qualification is per deployed build, endpoint, client policy and RF topology.
For the first deployment, use a literal IP address or verify that the
configured name resolves to a single eligible address for the intended
listener from each product host. The SDK can overlap candidate dials for
a multi-address name. Two candidates reaching the same single-client
listener can replace each other during one logical open. A multi-address
deployment requires separate evidence that overlapping candidate dials
preserve client and reply ownership within one open, even if the addresses
all reach the same listener.
Version/configuration reads are metadata. A raw Companion connection can
replace an active client before any command. Query/start changes device state,
and reception can consume ordinary chat. Require a separately authorized
behavior window with sole command and inbox ownership before connecting.
No port scan or implicit raw open belongs to metadata verification.

The current qualification ledger gives sources, evidence status and the next
verification for each item. The [deployment acceptance guide](../tcp-deployment-acceptance.md)
turns these requirements into gated cases, receipts and offline verdicts. Direct TCP, binary WebSocket, REST/JWT management,
native Wi-Fi/Ethernet and serial bridges have separate qualification. A
successful experiment on one category cannot qualify another.
[First deployment ledger](../validation/phase-2b1-tcp-contract.md#first-deployment-qualification)

## Reply ownership and acceptance scenarios

`OK` and `ERR` lack a wire request ID. The Session's pending slot and local
attempt tokens filter old local callbacks. A valid old reply arriving on the
new socket can still satisfy or reject the new pending command. The two
reviewed openHop Core revisions replace the writer and allocate a fresh reply
queue. The old command handler can still complete and enqueue through the
server's current queue. Already-queued replies and replies generated after
replacement exercise different ownership paths. Pinned native MeshCore Wi-Fi
and Ethernet retain their outgoing queues at client replacement. Those
observations apply to the reviewed revisions. Current deployment behavior
requires its own evidence.
[Pinned sources and paths](../architecture/companion-transport-baseline.md#initial-acceptance-targets)

One buffer drain, a fixed quiet wait, and a fresh socket each leave unresolved
server work possible. Target value equality identifies an exact input tuple
only. It provides no device authentication, cross-process lock, or
cross-interface exclusivity. The inbox lease excludes other readers in one
Session. External clients may read shared entries, change device state, or
create replies visible on another interface. Local close and gate release
cannot retract deferred server work or establish remote quiescence.

### Execution and evidence

Use an owned deterministic loopback server with distinct connections A and B,
barriers for dispatch, reply generation, enqueue, write, and replacement, and
a second source to model shared interface behavior. Test both valid OK and ERR,
and hold B's genuine response until after the controlled A release. Label
sources in fixture instrumentation only. Send ordinary Companion frames without
adding a correlation field. Capture ordered structural evidence for server
command ownership, output destination, B's pending slot and logical result,
local transport and observer release, and the App gate as applicable. Include
a negative control that deliberately violates reply ownership and record the
ambiguity as unconfirmed even if a raw Session type-match succeeds. This
control must never be counted as qualified success. Use barrier
synchronization instead of timing guesses.

Repeat applicable server scenarios against the exact controlled deployment
only with explicit authorization, test-only traffic and inbox consent,
known starting server state, and an independent source of attribution
(retained server-side facts or equivalent controlled observation). Scope
and record any external admission policy and how it proves quiescence.
When a required ordering cannot be made observable, leave the scenario
unverified. Never recover by clearing the shared inbox. Check which enabled
interfaces can affect which frame or inbox path before RF tests. Preserve any
independent evidence of an accepted send or PONG separately from release.

| Scenario and precondition | Steps and evidence | Pass condition and restriction on failure | Execution |
| --- | --- | --- | --- |
| 1. A request still running. A owns the slot and the A channel-send handler has started with no result yet. | Hold A's completion. Close A and establish B. In a replacement variant, admit B while A still occupies the slot under the authorized test arrangement. Initialize B and make B's same command pending. Release A's OK or ERR while withholding B's true result. Repeat with B still in initialization and A releasing ERR while B awaits DEVICE_INFO or SELF_INFO. Trace old dispatch, new pending slot, old completion and actual reply destination. | A's completion cannot affect B. B stays pending until its own reply, or an independently evidenced deployment boundary blocks B before its command can enter this ordering. If A's result reaches B or attribution is unknown, withhold replacement support and mark affected command outcomes unconfirmed. | 2B.2 fixture specification and test. Controlled 2B deployment acceptance repeats or verifies the enforced admission boundary. |
| 2. A reply already queued. Hold A's writer after enqueue but before delivery. | Replace A with B and let the writer progress. Observe which queue and socket receive A's ACK/error. Inspect the first B input before and during B initialization and a same-class request. | A's queued reply remains with A or is discarded, or the deployment prevents replacement while that work remains. A stale reply on B fails even if observed as unassociated. Withhold replacement support when the queue destination is unknown. | 2B.2 fixture and controlled 2B deployment acceptance. |
| 3. Normal Check then Diagnostic. Exclusive clients and a known idle or proven isolated server start. | Run Check through query/start, local close, and observer settlement. Verify remote command/reply disposition. Start Diagnostic with a new frozen target attempt and confirm its initialization and own command result. Capture gate and actual release evidence. | The follow-on starts with remote quiescence or verified reply isolation and matches only its own work. Local Check close alone is insufficient. Without the remote evidence, the Check-to-Diagnostic path is unqualified. | 2B.2 Session/adapter fixture then 2B App integration and controlled deployment acceptance. |
| 4. Manual retry after timeout or cancel. A dispatched a send with unresolved remote work. | Terminate A locally, observe actual release, and request explicit B. With A delayed, exercise the reply-isolating endpoint path or demonstrate controlled B admission is held until independently established remote quiescence. Observe A's final outcome separately. | The qualified path cannot count A's reply as B success. Missing or failing isolation leaves the manual retry unqualified and possibly affected results unconfirmed. Close and expiry do not authorize retry. | 2B.2 fixture then CLI/App integration and controlled 2B deployment acceptance. |
| 5. Cross-interface activity. Inventory each client/interface of the same Companion with test inbox consent. | With a pending B command or read lease, use the designated second test interface/client to issue a command or exercise consumption of a synthetic inbox entry. Observe whether replies are shared and which owner consumes each entry. | Verified partitioning or enforced sole command/inbox ownership prevents interference within the supported topology. Shared or unknown ownership requires enforceable exclusivity before qualification. The App gate cannot police another process or interface. | 2B.2 fixture with two modeled sources; controlled 2B deployment acceptance checks actual interfaces or enforces their exclusion. |
| 6. Pure local late event. Attempt A is stopped with a gated socket result, write, timer or subscription callback. | Release each old local event at the start or during operation of a fresh B on the fixture. When A still owns resources, assert that App admission waits or quarantines. Track late-socket destruction and event/attempt IDs. B receives only its own wire replies. | A contributes no state, output or cleanup success to B. A's cleanup remains pending until proven, and its late socket is closed by A. A failure blocks the affected host lifecycle path until fixed. | 2B.2 adapter/Session fixture, then CLI/App lifecycle integration. Validates local isolation independently of remote reply ownership. |

### Qualification decision

Support replacement only with evidence that the endpoint binds replies to the
issuing client and retires its old queue, or that an enforced deployment
boundary prevents new admission until all previous remote work and replies
are accounted for across enabled interfaces. An implementation fix or an
enforceable operator-controlled isolation procedure is an external prerequisite
when the endpoint lacks this guarantee. A deployment that can guarantee only
an exclusive, known-quiescent start may qualify that narrower path independently.
It still needs evidence for normal sequential Check to Diagnostic if claiming
that workflow. When a preceding remote outcome is uncertain, withhold manual
retry from the supported procedure unless its specific isolation condition is
met. No generic client-side probing, retry override, or persisted lock can
supply this proof across processes. Raw tools and the generic adapter have no
wire mechanism to detect the guarantee. Record affected results as unconfirmed
in acceptance evidence and withhold any success claim for an unqualified path.

After ownership evidence, qualify binary framing, initialization, bounded
send with actual OK and a controlled ERR case, `MSG_WAITING`, complete
`CHANNEL_DATA_RECV` retrieval and empty-queue handling, and a finite exact
PING/PONG over the identified RF route. Exercise both production hosts on
TCP in separate authorized runs. Use the product CLI for Info, Watch and
finite datagram behavior. Use the signed App for TCP Check followed by a
recorded TCP diagnostic and History verification. A development peer can
serve as the independent RF counterpart. Separate the peer RF and application
observations from the bridge sender result, local close, and observer/gate
facts. Include an authorized disconnect/modem-loss boundary, active Cancel,
and normal App Quit on the built and signed App. Retain the product build,
service versions, topology, consented conditions and actual result per case.
These are 2B correctness gates, including reply ownership for the workflows
claimed. Automatic recovery remains 2E work.

## Handoff

2B.2 delivers the adapter, factory branch, and local transport, Session,
task, and ownership verification. 2B.3 delivers product CLI integration,
including the recording and finalization paths. 2B.4 delivers App selection,
worker admission, and local TCP projections through Check and recorded
diagnostics. Controlled deployment checks start from the first
deployment verification ledger. 2B.5 delivers the acceptance tool, its
offline tests and evidence evaluation, and the current deployment result.
2B.6 closes the source-stage integration and records the applicable
deployment evidence and gates that remain open.
[2B.2 implementation and handoff](../validation/phase-2b2-tcp-transport.md#handoff) ·
[2B.3 CLI validation](../validation/phase-2b3-cli-tcp.md) ·
[2B.4 App validation](../validation/phase-2b4-app-tcp.md) ·
[2B.5 deployment acceptance](../validation/phase-2b5-tcp-deployment.md) ·
[2B source delivery and handoff](../releases/phase-2b-delivery.md) ·
[First deployment ledger](../validation/phase-2b1-tcp-contract.md#first-deployment-qualification)
