# Companion connections

## Purpose and scope

Phase 2 aims to unify access to Companion devices over USB, TCP, and BLE.
Phase 2A establishes technical feasibility, the connection target model, and
the adapter boundary, then migrates the existing USB entry points internally.
Steps 1 and 2 established the source, protocol, and backend baselines. Steps 3
and 4 provided limited BLE feasibility evidence and established the root/worker
ownership split for later design. Steps 5 and 6 added pure Dart targets and a
synchronous factory for the existing USB transport. Steps 7 and 8 migrated
the CLI and App entry points. Step 9 recorded integration evidence, and the
[Step 10 delivery](../releases/phase-2a-delivery.md) closes the 2A source and
architecture scope. Phase 2B.1 defines the production TCP contract and first
deployment acceptance. Phase 2B.2 delivers the shared Link TCP adapter and
factory branch. Phase 2B.3 adds explicit TCP selection to the product CLI.
Phase 2B.4 adds it to macOS App Check and recorded diagnostics.
Phase 2B.5 records the controlled deployment and 2B.6 closes the software
regression and evidence handoff. Production BLE belongs to 2C, and saved
connections and database migration belong to 2D.
[TCP transport specification](../protocol/tcp-transport.md) ·
[2B source delivery](../releases/phase-2b-delivery.md) ·
[2C development plan](../releases/phase-2c-plan.md)

The baseline is macOS arm64, an explicitly selected device per operation, and
finite device checks and diagnostic tasks. CLI watch is a session observer
with an optional duration and otherwise ends on signal or failure. Changes
to device concurrency, selection, task lifetime, or recovery require a
decision in the applicable later step.

## Reviewed baseline

| Evidence | Baseline |
| --- | --- |
| Step 1 source baseline | On November 23, 2026, the reviewed checkout was clean `master` at `02f39e060194351bad02006418905272fdc9aa47`, matching the planning reference and local `origin/master`. The remote is `https://github.com/007pig/meshchan.git`. The [Dart workspace](../../pubspec.yaml) contains the Flutter App, Dart CLI, and two shared Dart packages. |
| Historical published package | macOS arm64 engineering Build 10 contains App `0.1.0-rc.1+10` and CLI `0.1.0-rc.1`, compiled from frozen source `c5cd5021da5e62c60127678b650d970721263296`. The Step 1 source baseline differs from that commit in 12 Markdown files. [Publication record](../releases/phase-1e12-publication.md) |
| Historical acceptance | The selected USB and openHop runs belong to the inventoried Beta Build 5, the original RC1 Build 9, and the restored RC1 Build 10 image. Each record carries its own source and limits. [Step 1 evidence ledger](../validation/phase-2a-connections.md#historical-evidence) |
| Step 1 changes | This architecture document and the [Step 1 validation record](../validation/phase-2a-connections.md) document the reviewed checkout. |
| Step 2 changes | The [transport baseline](companion-transport-baseline.md) pins the USB, TCP, and BLE sources, records initial acceptance targets, and sets the macOS BLE verification order. The [Step 2 validation record](../validation/phase-2a2-protocol-backends.md) records the separate checkout and static checks. |
| Step 3 changes | The [standalone macOS BLE probe](../../tool/ble_probe/README.md) carries the pinned backend, a private transport, and structural evidence for finite query/start. The [Step 3 validation record](../validation/phase-2a3-ble-host.md) tracks software and real-device evidence. |
| Step 4 changes | The standalone probe adds a private root-to-worker bridge and drives the existing runtime with an owned SQLite fixture. [Step 4 validation record](../validation/phase-2a4-ble-worker.md) |
| Step 5 changes | The public link API adds typed USB serial, TCP, and BLE target values. [Step 5 validation record](../validation/phase-2a5-connection-targets.md) |
| Step 6 changes | Step 6 added synchronous transport creation from a typed target. That baseline supplied the USB wrapper and refused TCP and BLE at creation. [Step 6 validation record](../validation/phase-2a6-transport-factory.md) |
| Step 7 changes | Companion commands parse the invocation's explicit USB path into a typed target and pass it to the public factory after admission. [Step 7 validation record](../validation/phase-2a7-cli-connection-targets.md) |
| Step 8 changes | App Check and Diagnostic freeze the explicit USB selection in typed Start requests and use independent worker-local factories. [Step 8 validation record](../validation/phase-2a8-app-connection-targets.md) |
| Step 9 changes | The integration record maps prior checks to their inputs and identifies the new local CLI builds, App signature and identity checks, and App worker/CLI AOT handoff. [Step 9 validation record](../validation/phase-2a9-integration-regression.md) |
| Step 10 changes | The delivery record brings together the current source scope, evidence and limits, and the work assigned to 2B through 2F. [2A delivery record](../releases/phase-2a-delivery.md) |
| Planned changes and open questions | The [proposed responsibilities](#responsibilities-and-future-seams), [compatibility inventory](#compatibility-inventory), and [handoffs](#phase-and-step-handoffs) identify the future work and the evidence it still needs. |

## Current call paths

### CLI

[`runCli`](../../apps/meshctl/lib/meshctl.dart) dispatches the product commands.
The session and datagram parsers share connection selection. They construct
a `UsbSerialTarget` for the invocation's exact `--port` or a `TcpTarget` for
its exact `--tcp-host` and ASCII decimal `--tcp-port`. Target validation
precedes storage selection, signal registration, and device access. The
injectable `CompanionTransportFactory` defaults to the public factory with
`appCompletionQueries: false`. Serial compatibility policy applies to USB.
[CLI guide](../cli.md#connection-selection)

| Command family | Current path and responsibilities |
| --- | --- |
| `ports` and `port-check` | `runCli` dispatches to `SerialPorts.listPorts` (sorted metadata) or `SerialPorts.checkPort` (open and close the selected path). These native diagnostics have no storage, `MeshCoreSession`, or protocol exchange. [Dispatch](../../apps/meshctl/lib/meshctl.dart) · [Serial port API](../../packages/meshcore_link/lib/src/serial_ports.dart) |
| `info` and `watch` | `runSessionCommand` passes `SessionOptions.target` to the factory for a fresh USB or TCP transport and creates one `MeshCoreSession`. Both send DEVICE_QUERY and APP_START. Info emits an initialized snapshot after confirmed close. Watch observes state and unassociated response summaries without reading the inbox. Its optional duration starts at ready, and JSON watch uses NDJSON. Both settle session and observer cleanup. The Info and Watch ready views display the exact USB `port` or the typed TCP `connection` projection. [Session command](../../apps/meshctl/lib/src/session_command.dart) |
| `datagram send/listen/ping/respond` admission | `DatagramInput.target` carries the invocation's explicit selection. `runStoredDatagram` owns the signal source, opens `BusinessStorage`, and calls `CoreStorage.resolveParameters` before admitting either mode. Presets supply parameters, and `DatagramOptions.effective` carries the same target into the unrecorded runner. [Options](../../apps/meshctl/lib/src/datagram_options.dart) · [Storage dispatch](../../apps/meshctl/lib/src/stored_datagram_command.dart) |
| Unrecorded datagrams | `runDatagramCommand` invokes the factory with `DatagramOptions.target` and creates one session. Its raw runner does one send or one bounded reception, and its task runner delegates to `MeshchanPingTask` or `MeshchanResponderTask`. Unrecorded JSON listen streams datagram summaries and a final result. The command settles actual device, storage, and signal-source cleanup. [Datagram command](../../apps/meshctl/lib/src/datagram_command.dart) |
| Recorded datagrams | `runRecordedDatagram` gives `CoreStorage.record` a zero-argument closure over `DatagramInput.target`. Core commits registration and checks cancellation before invoking the closure, then owns the session and either a raw send/listen operation or a Ping/Responder task. It observes logical and cleanup saves separately. The CLI finalizes storage and its signal source before the final envelope. Recorded listen reports its bounded end summary. [Recorded command](../../apps/meshctl/lib/src/recorded_datagram_command.dart) · [Recording](../../packages/meshchan_core/lib/src/recording/recording.dart) · [Raw operation](../../packages/meshchan_core/lib/src/recording/raw_operation.dart) |

CLI output preserves the versioned JSON/NDJSON and safe failure projections.
The existing exit categories include `64` for usage, `69` for device or
cleanup failures, `74` for host or output failures, and `130`/`143` for
effective interrupts or termination signals. Cleanup and output errors
retain their own evidence under the existing exit precedence.
[Output writer](../../apps/meshctl/lib/src/cli_output.dart) ·
[CLI exit rules](../cli.md#new-machine-schema-and-exit-precedence)

### macOS App

`RuntimeController` sends `ConnectionTarget` values in Start requests to a
long-lived worker isolate. The App captures a `UsbSerialTarget` or `TcpTarget`
from the current explicit selection for each Start. The worker uses one `DeviceGate`
for Refresh, Check, and recorded diagnostics, with separate
`CompanionTransportFactory` injection points for Check and diagnostics.
[Controller](../../apps/meshchan_app/lib/runtime/controller.dart) ·
[Request types](../../apps/meshchan_app/lib/runtime/protocol.dart) ·
[Worker](../../apps/meshchan_app/lib/runtime/worker.dart)

| Entry | Current path and responsibilities |
| --- | --- |
| Offline startup | The worker opens one `CoreStorage` handle and serves offline Drafts, Profiles, Settings, and History. Enumeration and port open occur on explicit device actions. [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) · [App startup and shutdown](../../apps/meshchan_app/README.md#runtime-startup-and-shutdown-1d3) |
| Device Refresh and selection | `DeviceModel.refresh` → `refreshDevicePorts` → `RefreshDevicePorts`. The worker briefly holds the gate while listing USB port metadata. USB selection requires an explicit exact path in a fresh list. A TCP selection uses separate raw Host and Port fields and validates without enumeration or network access. [Device model](../../apps/meshchan_app/lib/device/model.dart) |
| Device Check | `DeviceModel.check` → `startDeviceCheck(target, options)` → `StartDeviceCheck` → worker admission and lease → `FiniteDeviceCheck.run` → a fresh transport and `MeshCoreSession`. Check can publish timestamped device information and its captured target while session and observer cleanup are pending. It does no inbox reads, RF sends, or run recording. [Check runner](../../apps/meshchan_app/lib/runtime/device_check.dart) · [Check projections](../../apps/meshchan_app/lib/runtime/device_protocol.dart) |
| Recorded Ping/Responder | `DiagnosticsModel.startDiagnostic` freezes the current Device target and its own parameter request → `startRecordedDiagnostic` → `StartRecordedDiagnostic`. The worker claims the gate before parameter resolution and gives `CoreStorage.record` a zero-argument closure that creates a transport for the captured target. Core invokes it after registration commits and cancellation is checked. `RecordingAdapter` observes task, save, and cleanup facts and settles App subscriptions. [Diagnostics model](../../apps/meshchan_app/lib/diagnostics/model.dart) · [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) · [Recording adapter](../../apps/meshchan_app/lib/runtime/recording_adapter.dart) |
| Cancel and normal Quit | Attempt-scoped Cancel acknowledges intent. The device gate waits for actual cleanup. Normal Quit also settles the draft decision, admitted storage work, recording saves, and maintenance. The controller requires affirmative release plus observed worker exit when a worker was started. Pending release keeps the gate occupied. Failed or unknown release is held in a faulted or quarantined state and can veto Quit. [Controller](../../apps/meshchan_app/lib/runtime/controller.dart) · [Worker](../../apps/meshchan_app/lib/runtime/worker.dart) · [Quit contract](flutter-host.md#normal-quit-and-desktop-behavior) |

### Shared transport and session

[`CompanionTransport`](../../packages/meshcore_link/lib/src/transport/companion_transport.dart)
already carries complete inner Companion frames through a single-subscription
stream. The owner subscribes before open and consumes without pausing.
[`SerialTransport`](../../packages/meshcore_link/lib/src/transport/serial_transport.dart)
owns native serial configuration, one reader, outer encoding and incremental
decoding, local writes, and actual cleanup. [Serial framing](../protocol/serial-framing.md)

[`MeshCoreSession`](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)
owns a fresh transport for one attempt. `connect` starts bounded initialization
with `DEVICE_QUERY` and `APP_START` and associates `DeviceInfoResponse` and
`SelfInfoResponse` respectively. A single pending request and bounded ready
FIFO associate matching replies with local write results. Initialization and
per-dispatch deadlines are independent. Unassociated input can be observed
without dequeuing the device inbox. Explicit
[`MeshCoreReception`](../../packages/meshcore_link/lib/src/session/meshcore_reception.dart)
holds the sole shared-inbox read lease, including against manual reads.
It issues bounded reads and can consume ordinary queued chat, whose body is
discarded. [Session contract](../protocol/companion-session.md) ·
[Channel datagrams](../protocol/channel-datagrams.md)

`close` stops admission and settles logical work promptly. Its shared future
awaits the actual transport close and inbound subscription cleanup. Close
failures retain their own evidence. One attempt has one session and transport.
The finite [Ping/Responder tasks](../../packages/meshcore_link/lib/src/diagnostics/diagnostic_tasks.dart)
publish separate [result and cleanup facts](../../packages/meshcore_link/lib/src/diagnostics/diagnostic_results.dart)
under the [task contract](../protocol/diagnostic-tasks.md).

### USB initialization policy

The CLI configures its typed factory with `appCompletionQueries: false`. The
App configures both factories inside its worker with
`createCompanionTransportFactory(appCompletionQueries: true)`. On the generic
path the App retains an extra `DEVICE_QUERY` for each initialization command.
The CLI omits those generic completion queries and passes initialization
through on noncandidate USB interfaces.

The USB wrapper checks selected-port metadata for candidate VID/PID
`303a:1001` at open. The serial startup decoder can use bounded initial
`DEVICE_QUERY` synchronization on that candidate interface. A decoded
`Heltec V4.3 OLED` match enables the model-specific path on both hosts, including
an `APP_START` completion query with evidence of `SELF_INFO` and matching
device information after that query. These are host- and device-specific
completion rules. Companion initialization itself continues to use the session's
typed response association and deadlines. The TCP adapter applies its own
stream framing and query/start sequence. BLE needs verified GATT framing and
initialization behavior in 2C. USB-specific handling stays in the USB adapter.
[USB wrapper](../../packages/meshcore_link/lib/src/transport/usb_initialization_transport.dart) ·
[Startup synchronizer](../../packages/meshcore_link/lib/src/transport/usb_startup_sync.dart)

## Responsibilities and future seams

| Concept | Responsibility | Status |
| --- | --- | --- |
| Connection target | Represent the explicit target of one operation. Construction performs no discovery or I/O. | The CLI and App pass a `UsbSerialTarget` or `TcpTarget` from `meshcore_link`. App worker admission validates both supported kinds before leasing the device gate. |
| Transport factory | Create a fresh unopened transport for an explicit target using the host's policy. | The default `meshcore_link` factory supports USB and TCP. BLE returns a typed unsupported error. [Factory contract](#step-6-factory-handoff) |
| Transport | Own one local connection's lifecycle and exchange complete Companion frames. | Existing `CompanionTransport` boundary. |
| Session | Own Companion initialization, command association, deadlines, and inbox access. | Existing `MeshCoreSession` boundary. |
| Operation preset | Supply diagnostic parameters such as operation, channels, routes, endpoint test labels, and budgets. | Existing `ConnectionProfile` and resolver behavior. |
| Saved connection configuration | Persist a selection aid for a future explicit choice. | Planned for 2D, including its schema and migration. |

The current `ConnectionProfile` has a local ID, name, UTC update time, typed
send/listen/Ping/Responder parameters, and an optional `portHint`. The resolver
uses the requested or default preset as a parameter source. The selected USB
path and any per-run payload come from the invocation.
[Profile model](../../packages/meshchan_core/lib/src/models/connection_profile.dart) ·
[Parameter resolver](../../packages/meshchan_core/lib/src/parameter_resolver.dart)

The communication core `meshcore_link` and business/storage core
`meshchan_core` are Flutter-independent. The App owns Flutter UI and runtime
coordination. Reuse the existing frame and session abstraction for new
adapters. For macOS BLE, the chosen direction assigns the plugin, GATT,
notification provenance, and physical connection and release to the Flutter
root isolate. The worker keeps the session, device gate, storage, and recording
responsibilities. The root owns a broker and the worker owns its transport
proxy. The Step 4 fixture exercises open readiness, full frames, actual
per-write results, safe faults, and affirmative close. Cancel starts physical
cleanup independently of a pending open or write. A missing close or worker
release keeps the corresponding owner unavailable. Normal Quit requires
runtime release, acknowledgement, actual worker exit, and root cleanup.
The earlier signed dual-patch 6.2.1 probe verified query/start, physical
release, and normal Quit with independent SQLite reopen on the paired
Heltec target. The final review-fix build has software and guest fake-backend
evidence. Real same-process reconnect, maximum frames, other devices, and
broader recovery remain open. The bridge is private to the probe and the
recording path retains its existing owner.
[Case A receipt](../validation/phase-2a4-ble-worker.md#case-a-receipt-and-release) ·
[Step 4 decision](../validation/phase-2a4-ble-worker.md#execution-location-decision) ·
[Final build checks](../validation/phase-2a4-ble-worker.md#pre-pr-validation)
[Link exports](../../packages/meshcore_link/lib/meshcore_link.dart) ·
[Core boundaries](offline-core.md#package-responsibilities-and-dependency-direction) ·
[App boundaries](flutter-host.md#package-boundaries-and-host-structure)

## Connection targets

`package:meshcore_link/meshcore_link.dart` exports the sealed
`ConnectionTarget` family and `CompanionTransportKind`. Each variant is
immutable and determines its own kind.

| Target | Fields | Kind |
| --- | --- | --- |
| `UsbSerialTarget` | `String portPath` | `usbSerial` |
| `TcpTarget` | `String host` and `int port` | `tcp` |
| `BleTarget` | `String selectionId` | `ble` |

```dart
import 'package:meshcore_link/meshcore_link.dart';

final usb = UsbSerialTarget(portPath: '/dev/cu.meshchan-example');
final tcp = TcpTarget(host: 'companion.example.test.', port: 5050);
final ble = BleTarget(selectionId: 'Host Selection:Example/A');
```

- **USB.** The caller supplies an explicit nonblank path without NUL. The
  value preserves the entire string, including surrounding spaces, and
  accepts platform spellings such as `/dev/ttyUSB0` and `COM3`. A path is
  passed through without expansion or filesystem checks. The kind describes
  the serial adapter category.
- **TCP.** The port is required and ranges from 1 through 65535. The host
  accepts ASCII DNS names, including single labels, `.local`, and already
  encoded Punycode. DNS labels are 1 to 63 bytes of ASCII letters, digits,
  or internal hyphens, with a total of at most 253 bytes before an optional
  final dot. A numeric single label such as `123` or `123.` is allowed.
  Dotted sequences of numeric labels must parse as IPv4 with four decimal
  octets, without leading zeros or a final dot. A colon sends the complete
  host to the bare IPv6 parser, so `2001:db8::1:5050` is an IPv6 address and
  still requires a separate port. This contract rejects whitespace,
  control characters, URI components, bracketed addresses, IPv6 zone IDs,
  and raw Unicode domains. The TCP phase can explicitly extend the input
  contract. Valid hosts keep their exact spelling, including case, the DNS
  final dot, and the IPv6 representation.
- **BLE.** The host supplies an opaque nonblank selection string without
  surrounding whitespace or control characters. The value preserves the
  exact text and accepts arbitrary formats within those constraints. The
  selection has meaning within the supplying host's scope. The future host
  verifies scope and generation, rejects stale selections, and maps a
  valid selection to its physical connection. A selection carries no
  authenticated device identity.

Construction runs synchronous static checks and performs no discovery,
platform queries, DNS resolution, storage access, or connection setup.
Success only establishes input validity. The values carry no connection
state, reselect or retry behavior, or serialized form. Callers can send
the objects directly between isolates that share the same code.

Equality requires the same variant and exact field values. Differences in
TCP spelling can make values unequal even when the names or addresses
refer to the same host. `hashCode` supports local sets and maps within an
isolate. `safeSummary` and `toString()` return only the kind label
(`usbSerial`, `tcp`, or `ble`). Validation errors expose the field and a
fixed reason. The exact field values are available to callers for an
explicit connection operation. Diagnostic snapshots and History exports
continue to use their existing allowlists.

`ConnectionProfile` remains an operation preset with an optional `portHint`.
The resolver supplies parameters, and the invocation supplies the explicit
selection. Saved selection configuration and its schema belong to 2D.
The product CLI constructs the typed USB or TCP target during parsing. The
App captures the target from its Device form at Start and passes it through
the controller and request to the worker. Device's local information carries
the exact captured target. Recorded results keep their local attempt
association and show only the TCP kind or USB path. Production BLE belongs to 2C.

### Step 6 factory handoff

`package:meshcore_link/meshcore_link.dart` exports
`CompanionTransportFactory`, a synchronous
`CompanionTransport Function(ConnectionTarget)`, and
`createCompanionTransportFactory`, which requires an explicit USB
`appCompletionQueries` policy. Each configured factory captures its own
policy. The target supplies selection data, and the host supplies the policy.

```dart
import 'package:meshcore_link/meshcore_link.dart';

final cliFactory = createCompanionTransportFactory(appCompletionQueries: false);
final appFactory = createCompanionTransportFactory(appCompletionQueries: true);
final transport = cliFactory(UsbSerialTarget(portPath: selectedPortPath));
```

The default factory dispatches on the concrete target variant. For a
`UsbSerialTarget`, it passes the original `portPath`, including any surrounding
spaces, and the configured policy to `createUsbCompanionTransport`. It returns
the wrapper directly. The factory retains its configuration between calls
and creates a fresh unopened wrapper on demand even for the same target
or equal targets. Each wrapper has its own frame stream and lifecycle state.
The USB implementation owns the existing metadata handling, startup
synchronization, 115200 baud, and two-second serial write timeout. It still
reads `MESHCHAN_USB_INITIALIZATION_TRACE` at construction and configures the
existing nonblocking stderr sink when tracing is enabled. The zero default
startup delay and existing budgets remain caller and session policy.
[USB initialization policy](#usb-initialization-policy)

For `TcpTarget`, the factory returns a fresh unopened TCP adapter with an
independent frame stream and lifecycle. TCP defers DNS and connection work
to `open()` and uses the exact host and port. Only the USB branch invokes the
USB builder, and its exception propagates unchanged from its single creation
attempt. For `BleTarget`, the factory synchronously throws
`UnsupportedCompanionTransportException`. It carries only the transport kind
and formats a fixed English explanation with that kind.

The factory's work ends at construction. Discovery, device admission, session
creation, storage, and any future reconnect policy stay with their respective
owners. USB metadata lookup and native acquisition stay in `open()`. The
caller arranges a single frame subscription before `open()`, uses the
transport for one attempt, and settles close and subscription cleanup.
The transport and session retain complete inner frames, actual local write
completion, and the distinction between logical completion and affirmative
physical release. The App's `DeviceGate` controls lease reuse based on release.
Successful creation conveys no readiness, device availability, identity, or
lease. Compose factories and builders in the isolate that uses them. Typed
target values can travel between isolates that share code.
[Factory implementation](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)

### Step 7 CLI handoff

The Companion session and datagram commands now use the typed target and
factory described in the [CLI call paths](#cli). `--port` still selects an
exact USB serial path. `ports` and `port-check` keep their direct `SerialPorts`
diagnostic paths. The [Step 7 validation record](../validation/phase-2a7-cli-connection-targets.md)
covers the injection points, output and exit behavior, and deferred device
creation after recording registration.

### Step 8 App handoff

Step 8 carried the frozen USB target through the request envelope to the
independent worker-local factories and associated each local result with its
attempt. Envelope validation runs first. Check tests whether admission is
stopped before validating the Start input. Diagnostic validates the Start
input before `_beginRecording` checks whether admission is stopped. The probe
wraps its private token at the typed Check harness boundary and resolves it
through an injected proxy factory.
[App call paths](#macos-app) ·
[Step 8 validation](../validation/phase-2a8-app-connection-targets.md)

### TCP and BLE adapter handoff

Phase 2B.2 implements the shared adapter and default TCP factory branch. The
CLI uses that branch for all six connection commands as of 2B.3. The App uses
it for explicit Check and recorded diagnostics as of 2B.4. Both App factories
keep the USB completion policy. TCP initialization uses the fixed query/start
pair. The App's single gate and resource settlement cover both transports.
[TCP contract](../protocol/tcp-transport.md) ·
[2B.2 adapter verification](../validation/phase-2b2-tcp-transport.md) ·
[2B.3 CLI validation and handoff](../validation/phase-2b3-cli-tcp.md) ·
[2B.4 App validation and handoff](../validation/phase-2b4-app-tcp.md) ·
[2B.6 integration regression](../validation/phase-2b6-integration-regression.md)

In 2C, the factory can construct a fresh worker-local BLE proxy
synchronously. Its asynchronous `open()` can ask the Flutter root isolate to
validate the opaque selection, map it to a peripheral, and acquire the
native connection. The root owns the plugin, native callbacks, and App connection
release. The worker owns the proxy, session, gate, storage, and recording.
The [2C.1 BLE contract](../protocol/ble-transport.md) specifies the production
bridge and release semantics for later implementation. The Step 4 tokens
and bridge protocol remain private to the probe.
[BLE execution location decision](../validation/phase-2a4-ble-worker.md#execution-location-decision)

## Behavior to preserve

| Area | Compatibility requirement |
| --- | --- |
| Offline and explicit selection | Normal App startup supports offline storage and editing without touching a device. Device Check and diagnostics use the same explicit Device selection. The CLI requires an explicit USB path or TCP host and port even when a preset/default supplies parameters. `portHint` is optional local metadata and grants no device access. [App selection](../../apps/meshchan_app/README.md#explicit-finite-device-checks-1d6) · [Profile model](../../packages/meshchan_core/lib/src/models/connection_profile.dart) |
| Ownership and deadlines | Keep one App device lease, one transport reader per session, one pending request, one bounded FIFO, and one explicit inbox consumption path. Preserve task, initialization, command and reception limits and the absence of implicit retry or reconnect. Development peer send timing is separately opted in. [Session deadlines](../protocol/companion-session.md#deadlines-cancellation-and-cleanup) · [Reception](../protocol/companion-session.md#explicit-bounded-reception-1b4) |
| Delivery evidence | Local write completion proves the adapter's local write boundary. Companion OK associated with a successful local write confirms device acceptance. A correlated exact-content PONG establishes the application round trip when the task also confirms local acceptance. RTT covers the end-to-end application timing. Success and cleanup remain separate. [Result types](../../packages/meshcore_link/lib/src/diagnostics/diagnostic_results.dart) · [Task results](../protocol/diagnostic-tasks.md#results-and-actual-cleanup) |
| Cancel, Quit, and uncertain release | Keep the first logical outcome, wait for actual device and observer cleanup, and settle admitted storage work. Release confirmation controls lease reuse and normal Quit. An uncertain native serial handle or database owner remains quarantined. Cancellation does not undo an accepted or remotely deferred send. [Serial cleanup](../../packages/meshcore_link/lib/src/transport/serial_transport.dart) · [App Quit](flutter-host.md#normal-quit-and-desktop-behavior) · [Storage close](../../packages/meshchan_core/lib/src/storage/storage.dart) |
| Persistence and continuity | Preserve exclusive data-directory ownership through recovery, admitted work, and actual SQLite close. Drift schema `1` has drafts, operation presets, settings, and diagnostic runs. `stored_profiles` carries `port_hint` and typed operation parameters serialized as JSON. Creation is transactional. `onUpgrade` rejects newer versions as unsupported and other upgrade requests as corrupt. A real migration and preserved historical data belong to 2D. [Database](../../packages/meshchan_core/lib/src/storage/database.dart) · [Schema](../../packages/meshchan_core/lib/src/storage/schema.drift) · [Directory owner](../../packages/meshchan_core/lib/src/storage/ownership.dart) |
| Safe diagnostic data | `DiagnosticConfiguration` keeps structural fields such as channels, budgets, route descriptor/path length, and content byte length. Bounded version-1 export can include opaque local run IDs, app version, timestamps, results, and cleanup. Keep connection addresses/paths, peer/device identifiers, profile identity, exact route bytes, nonce, keys and raw frame or payload content out of safe exports. Local preset editing and explicit Device/Info views have separate field boundaries. [Safe snapshot](../../packages/meshchan_core/lib/src/models/diagnostic_configuration.dart) · [History export](../../packages/meshchan_core/lib/src/history/history_repository.dart) · [Export contract](offline-core.md#privacy-retention-query-and-export) |
| USB compatibility | Keep each host's existing initialization policy and the bounded Heltec handling during the migration. Retain the zero default startup delay and existing time budgets. [USB initialization policy](#usb-initialization-policy) |
| Limits and historical closure | Intermittent initialization remains observed, including a stopped Build 10 attempt before the successful follow-up. Beta Build 5 covered one real unplug/error and explicit replug/reselect/new Check. This establishes that finite recovery path. General USB reliability, error timing, independent specified relay paths, and broader platforms remain outside the measured scope. [Build 10 first attempt](../validation/phase-1e12-publication.md#same-image-host-hardware-attempt) · [Beta limits](../validation/phase-1d11-rf-matrix-completion.md#limits-and-1e-handoff) |
| Signing | The macOS App and complete CLI use the ongoing `local-adhoc` policy. Only an explicit maintainer decision to adopt Developer ID Application signing changes that policy. There is no automatic change at Beta, MVP, or any other milestone, including to notarization or stapling. PR #45's Developer ID preflight block is historical. PR #46 introduced the local route. [Release policy](../releases/phase-1e-plan.md#current-signing-decision) · [Signing guide](../releases/phase-1e6-signing.md#local-signing-policy) · [Signing configuration](../../tool/release_signing_policy.json) · [Historical signing record](../validation/phase-1e6-signing.md#historical-developer-id-route) |

## Compatibility inventory

The source-only openHop peer, idle probe, and channel audit share
[`OpenHopPeerConfig.createTransport`](../../apps/meshctl/tool/support/openhop_peer_runner.dart).
An explicit private `tcpPort` selects `OpenHopTcpTransport` on the configured
host. The default `OpenHopFrameTransport` uses a JWT-authenticated binary
WebSocket proxy. REST preflight uses its credential reference separately from
the TCP frame connection. Neither mode falls back to the other. Both adapters
reuse the serial envelope codec over their byte streams, and TCP local write
completion is a socket sink flush. [Development adapters](../../apps/meshctl/tool/support/openhop_frame_transport.dart) ·
[Development acceptance](../openhop-acceptance.md#explicit-development-tcp-mode)

[Existing TCP tests](../../apps/meshctl/test/openhop_tcp_test.dart) use
loopback for split/coalesced input, late-open cleanup, remote close, timing
and cancellation, and explicit connection mode selection. The development
peer can opt in to a separate finite send-confirmation budget and start its
PONG window at acceptance. That policy leaves the total task deadline in
place. A server-deferred send can outlive client close.
[Historical delayed-OK software and native record](../validation/phase-1d11-delayed-ok-client.md)

| Initial target | Reviewed evidence | Open question for follow-up |
| --- | --- | --- |
| USB A on macOS arm64 | Heltec V4.3 OLED, reported firmware `v1.18.0-81dbae5`, protocol code `14`. Build 10 covered Check, recorded RF with the peer, Cancel, Quit, and closed History. [Build 10 host record](../validation/phase-1e12-publication.md#same-image-host-hardware-verification) | Confirm current availability and select representative additional USB targets if needed. |
| Controlled openHop B, direct TCP | Historically selected port `5050`. Build 5 and Build 10 recorded finite Direct RF with the selected peer. Earlier reported installation versions were Repeater `1.1.5.dev231` and Core `1.1.4.dev9`. Reviewed upstream source pins are separate. [Deployment observations](../openhop-acceptance.md#observed-deployment-differences) · [Build 5 matrix](../validation/phase-1d11-rf-matrix-completion.md#actual-host-matrix) · [Build 10 host record](../validation/phase-1e12-publication.md#same-image-host-hardware-verification) | Confirm B's current deployment version and state, physical modem identity and firmware, and compatibility targets beyond this deployment. |
| Controlled openHop B, binary WebSocket | Historical bounded initialization and a later passive-window failure preceded a separately selected TCP run. A virtual Companion has one client slot and a shared inbox. [Development acceptance](../openhop-acceptance.md) · [November 15 follow-up](../validation/phase-1d8-hardware-2026-11-15.md#explicit-tcp-continuation-and-real-rf) | Confirm current deployment and transport behavior separately from direct TCP. |
| BLE candidate | The private probe demonstrated paired query/start and release on the selected Heltec V4.3 and worker cooperation in the earlier real Case A. Production BLE remains a later phase. [Step 3 ledger](../validation/phase-2a3-ble-host.md#real-ble-scenario-ledger) · [Step 4 ledger](../validation/phase-2a4-ble-worker.md#real-ble-scenarios) | Qualify production permissions and backend integration, real same-process follow-on and disconnect/cancel cases, maximum write and complete notification sizes, and additional hardware and firmware. |

The historical Build 10 App and CLI used USB. The source CLI now has explicit
TCP selection, with software evidence from owned fixtures. The historical
openHop evidence applies to the recorded peer, mode, and scenario. Product TCP
deployment qualification is pending.

The [Step 2 transport baseline](companion-transport-baseline.md) records the
shared inner-frame contract, USB/TCP serial envelopes and firmware-specific
BLE characteristic boundaries. Step 2 prioritized `bluetooth_low_energy`
6.2.1 for the minimal macOS host and deferred plugin placement to worker
cooperation tests. The first host attempt on a Heltec V4.3 timed out
on the query and confirmed release. The [separately authorized paired
retest](../validation/phase-2a3-ble-host.md#paired-host-retest) completed both
commands, verified native notifications and expected lengths, and confirmed
release on the same target. [Step 4 adopted the root/worker split](../validation/phase-2a4-ble-worker.md#execution-location-decision)
for subsequent design, with native BLE ownership on the root isolate and a
proxy and session on the worker. The production bridge and broader physical
coverage remain follow-up work.

## Phase and step handoffs

| Subversion | Scope |
| --- | --- |
| 2A | Connection model, BLE feasibility, architecture seams, and existing USB entry migration. |
| 2B | Production TCP support in the CLI and macOS App. |
| 2C | Production BLE support in the macOS App. |
| 2D | Saved connection configurations, unified interaction, and database migration. |
| 2E | Disconnection recovery, connection switching, and lifecycle hardening. |
| 2F | Integrated real-device acceptance and a locally signed engineering release. |

| 2A step | Status | Handoff |
| --- | --- | --- |
| 1 | Completed | Fix the scope and baseline in this document and the [validation record](../validation/phase-2a-connections.md). |
| 2 | Completed | Pin the protocol baseline, acceptance targets, and BLE candidates in the [transport baseline](companion-transport-baseline.md) and [validation record](../validation/phase-2a2-protocol-backends.md). |
| 3 | Host and software checks complete, paired main scenario passed | The [real scenario ledger](../validation/phase-2a3-ble-host.md#real-ble-scenario-ledger) retains both attempts, actual release, and remaining coverage. |
| 4 | Execution location adopted | The earlier signed probe passed [real Case A and normal Quit](../validation/phase-2a4-ble-worker.md#case-a-receipt-and-release). The final review-fix build carries [software and guest fake-backend evidence](../validation/phase-2a4-ble-worker.md#pre-pr-validation). |
| 5 | Completed | The [public model](#connection-targets) represents explicit USB serial, TCP, and BLE selections as plain values. [Validation record](../validation/phase-2a5-connection-targets.md) |
| 6 | Completed | Step 6 introduced the public factory with fresh USB transports and typed refusal of both future target kinds at that baseline. [Validation record](../validation/phase-2a6-transport-factory.md) |
| 7 | Completed | The [CLI session and datagram entry points](#step-7-cli-handoff) pass exact USB targets to the typed factory. [Validation record](../validation/phase-2a7-cli-connection-targets.md) |
| 8 | Completed | [App Check and Diagnostic requests and worker factories](#step-8-app-handoff) use typed targets. [Validation record](../validation/phase-2a8-app-connection-targets.md) |
| 9 | Completed | The [integration regression record](../validation/phase-2a9-integration-regression.md) covers the migrated entry points, workspace tests, local builds and runtime, App worker and CLI AOT handoff, and private BLE probe software. |
| 10 | Completed within the documented source and architecture scope | The [2A delivery record](../releases/phase-2a-delivery.md) summarizes the evidence, limits, and [2B–2F handoff](../releases/phase-2a-delivery.md#handoff-to-2b-through-2f). |
