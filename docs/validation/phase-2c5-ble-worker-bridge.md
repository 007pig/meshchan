# Phase 2C.5 BLE worker bridge

## Source and scope

The work started from a clean `master` at
`0a4a5a40414af1a0c9d78bc3e0293c48ffe79707`, the merge of PR #73.
The merge contains the Phase 2C.4 implementation at
`2634565b38910bca2ae234449b973ee03b3b8324`.
The delivery branch is `codex/phase-2c5-ble-worker-bridge`.
[PR #73](https://github.com/007pig/meshchan/pull/73) ·
[2C.4 handoff](phase-2c4-ble-gatt-transport.md#phase-2c5-handoff) ·
[Transport contract](../protocol/ble-transport.md) ·
[Phase 2C plan](../releases/phase-2c-plan.md)

This step connects the existing root GATT transport to the ordinary App
worker. The implementation separates the root broker and native lease,
the worker proxy and command-path ledger, and the shared Link Session
deadline and response disposition. The controller and dispatcher join
these parts to the existing Device, recording, and shutdown flows. The
App uses the same worker Session and inbox lease for all supported
transports. The existing Device and Diagnostics UI projection and formal
signed-App BLE qualification retain their later gates. [Root broker](../../apps/meshchan_app/lib/ble/ble_root_broker.dart) ·
[Worker proxy](../../apps/meshchan_app/lib/ble/ble_worker_proxy.dart) ·
[Command-path ledger](../../apps/meshchan_app/lib/runtime/ble_command_path.dart)

## Production ownership and admission

The host constructs its discovery owner and runtime through the existing
first-frame and AppKit startup path. The root owns the plugin, manager,
discovery, selection map, GATT attempt, and native cleanup. The worker
owns the proxy, Session, single inbox lease, DeviceGate, SQLite, recording,
and result projection. The generation-scoped bootstrap carries ports.
The root and worker register passive listeners. Explicit Scan remains the
first action that can acquire the Bluetooth manager. [App entry](../../apps/meshchan_app/lib/main.dart) ·
[Host bootstrap](../../apps/meshchan_app/lib/host_bootstrap.dart) ·
[Runtime protocol](../../apps/meshchan_app/lib/runtime/protocol.dart)

Check and diagnostic Start capture the immutable target and options and
send Prepare to the worker. The worker installs a tracked work barrier
when it acquires the gate lease. The effective cutoff is the earlier of
the originating Start deadline and five seconds after acquisition. Root
preflight reads the current selection map and returns an opaque path key
within the same runtime, lease, Start kind and ID, and preflight ID.
Prepare performs no registration, factory construction, Session creation,
or native I/O. Only a matching Commit before the cutoff transfers the
same lease to business work. A lost Prepare reply is a recoverable
timeout. A lost reply after Commit was sent uses the normal unknown
outcome path. Cancel, Stop, and admission freeze retire any uncommitted
Prepare. A draft decision can still authorize its existing offline save.
Work already admitted retains its existing cancellation and save rules.
[Controller](../../apps/meshchan_app/lib/runtime/controller.dart) ·
[Worker dispatcher](../../apps/meshchan_app/lib/runtime/worker.dart)

Both worker factories produce a fresh, unopened proxy for the captured
BLE grant. For USB and TCP the worker delegates to the existing App
factory with App completion queries enabled. The pure Dart default
factory continues to report typed unsupported BLE. Check only runs the
generic Session initialization. Diagnostic resolution precedes durable
registration, a cancellation checkpoint, synchronous factory
construction, and Session open. The root claims its own lease only after
revalidating the selection and consuming the committed approval. The
lease fences discovery and selection through native and local cleanup.
[Device Check](../../apps/meshchan_app/lib/runtime/device_check.dart) ·
[Recording lifecycle](../../packages/meshchan_core/lib/src/recording/recording.dart) ·
[Discovery binding](../../apps/meshchan_app/lib/ble/ble_discovery.dart) ·
[Link factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)

## Ordered traffic and release

The bridge distinguishes the worker attempt and native generation, and
maps each bridge write ID to the GATT operation ID that can attest native
submission. Open and Ready carry an Open request ID. A separate data
sequence orders Ready, frames, WriteResult, and Terminal, and each
notification has its own frame sequence. Operation messages back to
the root have a separate ordered sequence. The bridge preserves complete
1–176 byte inner frames and the connection's effective send ceiling.
Equal notification payloads retain different frame identities. The
Session owns response matching and consumes unsolicited pushes.
[Bridge messages](../../apps/meshchan_app/lib/ble/ble_bridge_protocol.dart)

Root staging and forwarded frames share 16 credits with the worker
mailbox and stream. The effective cap is 2,816 bytes of unconsumed
complete frames. A notification captured during enable consumes the
same credit and follows Ready. The proxy uses a synchronous
single-subscriber stream and acknowledges credit after the callback
returns. Close retires remaining credit without waiting for consumption.
The seventeenth unconsumed frame faults the attempt. A paused or
canceled subscriber, a bad sequence, or a terminal failure can initiate
Close on a separate control port. [GATT transport](../../apps/meshchan_app/lib/ble/ble_gatt_transport.dart) ·
[Root broker](../../apps/meshchan_app/lib/ble/ble_root_broker.dart) ·
[Worker proxy](../../apps/meshchan_app/lib/ble/ble_worker_proxy.dart)

If Close arrives first, a scoped tombstone fences the late Open before
the root reports released. If Open acquired resources, Close waits for
affirmative native retirement and local delivery and observer
settlement. Duplicate Close reuses the actual cleanup and replays its
latest matching fact. The first Close starts a ten-second observation.
An unknown observation keeps the actual close pending and quarantines
the lease. A later matching release can still settle that same attempt.
Terminal cleanup failure completes close with an error and retains
quarantine. Native write submission remains queryable after local
completion until the Session disposition or matching Close resolves it.
[Broker release receipts](../../apps/meshchan_app/lib/ble/ble_root_broker.dart) ·
[Proxy release observations](../../apps/meshchan_app/lib/ble/ble_worker_proxy.dart)

## Command-path evidence and deadlines

The root maps its private platform peer identity to an opaque
runtime-local path key that survives scans and selection changes. A
missing reliable identity uses an ambiguous path. Different platform
identities alone cannot bypass a potentially shared hold. The raw
platform identity stays in the root. The worker's evidence provider is
bound to runtime, captured destination, path, monotonic observation
time, and the continued validity of the qualified procedure or endpoint.
The production composition has no qualified provider. A fresh runtime
therefore refuses BLE before creating a Session or a native attempt.
[Private discovery identity](../../apps/meshchan_app/lib/ble/ble_discovery.dart) ·
[Worker evidence types](../../apps/meshchan_app/lib/runtime/ble_command_path.dart)

A dispatched BLE write holds admission until a timely semantic response,
including a matching device rejection, or a fenced submission fact.
The policy covers `DEVICE_QUERY` and `APP_START` as well as ready-state
commands. Submitted, unknown, and missing submission facts for an
unresolved command leave a hold. A confirmed no-submission result
retires the current write's provisional hold. Quiescence evidence can
clear only the path it covers. Qualified independent destination
evidence can admit that destination while preserving the original hold.
USB/TCP work invalidates BLE verification for possibly shared paths.
BLE writes invalidate possibly shared USB/TCP destination verification,
including when the Session succeeds and closes normally. USB metadata
Refresh and offline work do not invalidate verification. Evidence is
checked at the worker admission boundary and rechecked before
registration and factory use as applicable. [Command-path ledger](../../apps/meshchan_app/lib/runtime/ble_command_path.dart)

Link exposes a pure Dart optional deadline capability. The actual
Session dispatch hands the proxy an absolute `Duration` in the
process-monotonic `Timeline.now` domain. Root and worker compare that
same cutoff before native dispatch or acceptance of a successful
completion. The default total initialization budget is 15 seconds and
the default request budget is five seconds. The earlier initialization
or request cutoff applies during initialization, with initialization
winning a tie. Explicit longer Session deadlines travel intact.
Ready-state FIFO dwell precedes request timing. Session checks the
cutoff before accepting a matching response or device error, before
committing success, and before advancing either initialization
continuation. Typed expiry and independent disconnect or cancellation
settle through the existing Session failure path. USB/TCP retain their
existing timing and `SEND_CHANNEL_DATA` retains its explicit
`sendTimeout`. [Link deadline capability](../../packages/meshcore_link/lib/src/transport/companion_deadline.dart) ·
[Session dispatch and settlement](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)

## Normal Quit and peer loss

The draft flow freezes ordinary admission and settles an accepted save
before confirmed Quit. Cancel Quit leaves admitted work and its
deadlines in effect. Confirmed shutdown fences new root work and stops
discovery. The worker records cancellation before sending the
attempt-scoped Close that authorizes intentional active GATT teardown.
Root and worker cleanup can then proceed together. The normal Quit
barrier joins root scan and GATT release, bridge and observer settlement,
worker Session cleanup, saves, SQLite owner release, shutdown
acknowledgment, and actual worker exit. The controller retains its
bounded 30-second observation if proof is missing.
[Quit coordinator](../../apps/meshchan_app/lib/drafts/quit_coordinator.dart) ·
[Runtime shutdown](../../apps/meshchan_app/lib/runtime/controller.dart)

Actual worker exit permits the root to close its native attempt without
worker cancellation or Close and establishes only the root-side
cleanup. An explicit root retirement notice stops worker I/O and ends
its waiters while the worker still observes matching attempt release.
Late native evidence belongs to the original generation and cannot
admit a successor or clear an independent fault. The bridge has no
automatic retry, reconnect, or worker recovery.
[Root retirement](../../apps/meshchan_app/lib/ble/ble_root_broker.dart) ·
[Worker shutdown](../../apps/meshchan_app/lib/runtime/worker.dart)

## Software validation

The local SDK was Flutter 3.50.0 stable (`ab2912035e`), its bundled
Dart 3.14.0 on macOS arm64, and
`/opt/homebrew/opt/python@3.15/bin/python3.15` (3.15.2).
`flutter pub get --enforce-lockfile` succeeded and left `pubspec.lock`
unchanged. Native asset tests used Apple Clang selected by the
command-local PATH, with `/usr/bin` before Homebrew.

### Unit and package checks

| Check | Command and result |
| --- | --- |
| App focused | In `apps/meshchan_app`, `flutter test --no-pub --concurrency=1 --reporter expanded` passed 26 tests across `test/ble/ble_start_admission_test.dart`, `test/ble/ble_worker_proxy_test.dart`, and `test/ble/ble_command_path_test.dart`. The root and Darwin fixture pass covered 110 tests. |
| App full | `flutter test --no-pub --concurrency=1 --reporter expanded` passed all 480 tests. The first run exposed one legacy diagnostic rejection precedence change and two assertions that expected the former unsupported-BLE reason. The final run preserves the diagnostic precedence and asserts the scoped refusal reasons. |
| Link full | `dart test --concurrency=1 --reporter expanded` passed all 368 tests with owned loopback enabled, including 23 new deadline cases. The initial sandbox run passed 333 and failed 35 due to denied localhost binds. |
| Core full | The same Dart test command passed 364 tests, including recording and SQLite ownership. |
| CLI regression | The same Dart test command passed 286 and hit 48 sandbox localhost-bind denials in three files. The approved focused rerun passed all 56 tests in `openhop_peer_test.dart`, `openhop_tcp_test.dart`, and `tcp_cli_loopback_test.dart`, covering all 334 distinct CLI cases across the two executions. |
| Native Darwin | `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` passed 10 state and codec groups, including stable private identity after reselecting a radio through a different scan handle. |
| Format and analysis | `flutter analyze --no-pub --fatal-infos` passed. The recursive `dart format --output=none --set-exit-if-changed apps packages` reported five pre-existing ignored build outputs. The same formatter on the 279 tracked and proposed source files passed with zero changes. |

The focused proxy tests exercised unopened construction, byte
ownership, complete 1/173/174/176-byte delivery, identical notifications,
early responses, pause, independent close, late release, wrong scope,
exact cutoffs, and peer retirement. The ledger tests exercised fresh
runtime refusal, post-write hold, a fenced no-submission result,
reselection, mixed USB and TCP after successful BLE, and evidence scope
and validity. These fixtures use synthetic bytes and owned ports.
[Proxy tests](../../apps/meshchan_app/test/ble/ble_worker_proxy_test.dart) ·
[Ledger tests](../../apps/meshchan_app/test/ble/ble_command_path_test.dart) ·
[Owned process driver](../../apps/meshchan_app/tool/check_ble_bridge_process.py)

The Mac evidence roots are `/private/tmp/meshchan-2c5.wtrHKU`,
`/private/tmp/meshchan-phase2c5-root`, and
`/private/tmp/meshchan-2c5-session.PzPBzUQ1`. The App log is
`app-full-final.log`. Link, Core, and CLI suite logs and the two clock
receipts are in the Session evidence root.

### Real isolate clock checks

`packages/meshcore_link/tool/check_companion_deadline_clock.dart`
passed both source/JIT (`productSnapshot: false`) and `dart compile exe`
AOT (`productSnapshot: true`) using bundled Dart 3.14.0. In both modes
the initial root sample preceded the worker's pre-cutoff sample, the
identical absolute cutoff preceded the worker's expiry callback, and
the actual worker terminated. The AOT executable SHA-256 was
`1f849cbcf2dbbb7318ab418d41cd58f08c8e2497750af092d48b3867844891bc`.
The signed App passive verification also compares a root bracket with
worker reads before and at or after a shared cutoff in each engine mode.

### Owned process checks

The new gate runs from the repository root with its own evidence directory.

```sh
/opt/homebrew/bin/python3 apps/meshchan_app/tool/check_ble_bridge_process.py \
  --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  --evidence-root /absolute/path/to/owned-ble-bridge-evidence
```

The six applications below ran sequentially with the verified Python,
bundled Dart, and a distinct `--evidence-root` for each gate.

| Gate | Final result | Evidence directory |
| --- | --- | --- |
| `check_runtime_process.py` | Passed. A concurrent owner was refused. A new process reopened the closed fixture and read the owned draft. | `final-runtime` |
| `check_device_process.py` | Passed. Held cleanup and delayed admission acknowledgment retained the correct lease and cancellation. The owner contender and independent reopen passed. | `final-device` |
| `check_diagnostic_process.py` | Passed five cases covering registration, delayed acknowledgment, cancellation, resolution, held and failed cleanup, and an independent history read. | `final-diagnostic` |
| `check_tcp_process.py` | Passed controlled loopback. Three Check and three recorded attempts, six independent peer EOFs, active Quit, worker exit, and independent reopen agreed. | `final-tcp` |
| `check_ble_scan_process.py` | Passed. Scan held Quit until its matching release. The worker exited and another process reopened the fixture. | `final-ble_scan` |
| `check_ble_bridge_process.py` | Passed normal, unverified, actual worker loss, and root retirement modes. The normal case used fresh GATT attempts, blocked USB and TCP Check and recording before side effects, faulted on the 17th pre-Ready frame, observed durable registration before native create, and held Quit for native release. A separate process read back one canceled recording and the draft. Actual worker loss caused root cleanup while storage release stayed unproved. | `final-ble_bridge` |

### Documentation and repository checks

`git diff --check` passed. The Markdown check verified fenced blocks
and 299 local paths and heading anchors in the six changed Markdown
files. No dependency or lockfile change was required for the controlled
native identity field.

### Signed engineering App builds

From `apps/meshchan_app`, sequential
`flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release` succeeded. Both bundles passed
`codesign --verify --deep --strict --all-architectures`. The built
identity check used `tool/check_product_version.py --expected-version
0.1.0-rc.1 --app-build 10 --app <bundle>`. Both products reported
`org.meshchan.meshchan`, Apple short version `0.1.0`, build 10, minimum
macOS 12.0, the Bluetooth usage description, and CoreBluetooth linkage.
Debug has JIT, debugger, and network-server entitlements. Release has
empty entitlements.

| Mode | Architectures | Executable SHA-256 | Dart program artifact SHA-256 |
| --- | --- | --- | --- |
| Debug | arm64 | `2e0c25da6dc351ea1048487573a4a8871dd5278f2a3e6a99b533915d3fa9f6a4` | `2e074e73327b0d74fb3c8328a8597f0ee1a8706eb55f347f267b80b2d1237f27` |
| Release | x86_64, arm64 | `8c46e9bf009c3a80a9fe89486d44012cbdf0254af827cfa7bd6d1d7ea3164b98` | `4213730c6597d37eeb1702060732b86cf01f30a41d3355dc6489f7915b08f5ed` |

Debug native linkage resides in `Meshchan.debug.dylib`, SHA-256
`83dc63a0dbc2c9db563b2c0c6d35a56cc3e2da6d23147c496060ff516639c850`.
Release native linkage resides in the main executable. The partial
manifest of changed production sources and the lockfile is
`production-sources.sha256`, SHA-256
`4dc216642f1fc907c1e9a018f4e50c69f6801d147cb0fc844a6560a480e17d05`.
These App bundles are local engineering builds. The frozen Release
materials and distribution gates were not run.

### Passive VM and normal Quit

The existing UTM guest passed its strict SSH identity and console checks
on macOS 27.2.1 (26B131), model `VirtualMac2,1`, with SIP enabled.
Product runner `20261204T185640Z-product-984` verified the signatures in
the guest and matched each signed executable, native artifact, and Dart
artifact hash to the final host build. Use `vm/Debug`, `vm/Release`,
and `vm/session.json` in the App evidence root for receipts and snapshots.

Both modes launched with `--verify-passive-ble` through the product
runner, reached offline readiness, and navigated to Device. The
`registered`, `offlineReady`, and `beforeQuit` receipts recorded
`uninitialized`, unknown authorization, and zero central and
peripheral allocations. The Flutter Debug/JIT and Release/AOT runners
both recorded `clockDomainVerified: true` from production-engine
root/worker samples on opposite sides of absolute cutoffs.

In each mode an owned offline draft remained editable after choosing
Continue editing in a dirty Quit prompt. A second Quit saved the draft.
The host runner observed the App process exit and checked the real
worker-exit receipt, storage and root release, zero pending requests,
and zero open runtime receive ports. Independent read-only
`/usr/bin/sqlite3` returned `quick_check=ok`, schema version 1, and
the exact saved title and body for each closed fixture. The Debug
recipe resumed its original fixture after the signed UI helper
rejected a space in scripted typing. The retained
`vm-run-attempt-1.log` and `vm-run.log` distinguish those attempts.

## Directional capacity evidence

| Case | Historical stock Heltec V4.3 Companion v1.19 result |
| --- | --- |
| Outbound 173, 174, and 176 bytes | Passed independent verification of full command content using `SIGN_DATA`, including the final byte. The signature was a measurement. The short response to a long `APP_START` supplies no independent tail-content proof. |
| Inbound 33 and 173 bytes | Passed exact single-notification delivery. |
| Inbound 174 bytes | Failed. At ATT MTU 176 the native receipt carried 173 bytes. Session rejected the incomplete frame. |
| TX readback at 174 bytes | Unverified. The short read control passed. |
| Installed firmware image hash | Unrecorded for these observations. |

The software bridge can preserve a complete 174-byte fixture when the
whole value reaches root. Full bidirectional BLE-07 remains open and no
signed App or firmware capability follows from synthetic frames. A
future constrained profile would need an independently enforceable
164-byte peer-payload ceiling and its own validation. [2C.4 disposition](phase-2c4-ble-gatt-transport.md#acceptance-disposition) ·
[Exact outbound evidence](phase-2c4-ble-gatt-transport.md#stock-outbound-full-content-verification-with-sign_data) ·
[ATT MTU and TX readback](phase-2c4-ble-gatt-transport.md#negotiated-att-mtu-and-stock-tx-readback)

| Acceptance | Phase 2C.5 software disposition | Remaining evidence |
| --- | --- | --- |
| BLE-07 complete frame capacity | Passed synthetic bridge delivery through 176 bytes. | Historical inbound 174-byte case failed. TX Read at 174 bytes remains unverified. Formal signed-App hardware repeat was not run. |
| BLE-09 admission and follow-on | Passed controlled Prepare, Commit, Check follow-on, mixed refusal, hold and fresh-runtime cases. | Qualify a real endpoint or procedure and repeat through the Device and recording UI. |
| BLE-10 deadlines, bridge and peer loss | Passed focused and real-isolate software gates. | Cross-module and held-operation product coverage continues in 2C.8. |
| BLE-11 Quit | Passed controlled active-connection and scan process barriers, and passive signed Debug/Release guest Quit, all with independent SQLite reopen. | Active BLE Quit in the signed product on real hardware was not run. |

## Handoff

- 2C.6 can use `startDeviceCheck` and its matching Cancel handle with the
  real captured `BleTarget`. Project known preparation refusal, Session
  failure, and cleanup uncertainty separately. A verified Start needs a
  qualifying captured evidence source. [Device runtime interface](../../apps/meshchan_app/lib/runtime/controller.dart)
- 2C.7 can use `startRecordedDiagnostic` and its matching Cancel handle
  with the same admission path. Preserve the existing registration and
  save observations when projecting the recorded outcome. Keep selection
  tokens, path keys, raw identities, names, PINs, and frames out of
  generic errors and default safe exports. [Recording adapter](../../apps/meshchan_app/lib/runtime/recording_adapter.dart)
- 2C.8 retains cross-module and application interaction coverage for
  mixed use, held stages, deadlines, and Quit. 2C.9 retains qualification
  of an actual exclusive procedure or endpoint and the signed App
  BLE/RF, pairing, capacity, and release observations. Historical stock
  174-byte inbound remains a failed hardware case. [Acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix)
