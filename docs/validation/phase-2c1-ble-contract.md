# Phase 2C.1 BLE contract source review and validation

## Reviewed checkout

On December 2, 2026, the initial checkout was clean `master` at
`b5bf2b302c68ce2ee82658e8b08baea97cb209d4`, matching the local
`origin/master` reference. The configured remote is
`https://github.com/007pig/meshchan.git`. The merge is PR #69, with parents
`a9bd8bf20e51810c7d0c32c3cb2dc12e06c4bb8a` (PR #68, 2B.6 integration)
and `3d9d6c7f00536abb47177f2582c8060d7aa902f7` (2B plan reconciliation).
There was no preexisting 2C plan or dedicated BLE transport contract. Root
agent guidance and contribution, development, and testing rules were checked.
No nested `AGENTS.md` applied to the changed docs.

[Agent guidance](../../AGENTS.md) · [Contributing](../../CONTRIBUTING.md) ·
[Development](../development.md#companion-connection-development) ·
[Documentation validation policy](../testing.md#review-fixes-and-pre-pr-validation) ·
[2B reconciliation](phase-2b-original-plan-reconciliation.md)

## Product source correspondence

| Reviewed source | Implemented at this checkout and contract follow-up |
| --- | --- |
| [Target](../../packages/meshcore_link/lib/src/connection_target.dart), [transport](../../packages/meshcore_link/lib/src/transport/companion_transport.dart), [factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart) | `BleTarget` exists as a value wrapper. Syntax validation conveys no lifetime or native mapping. The synchronous default factory supports USB/TCP and throws typed unsupported for BLE. 2C adds the App-bound selection resolver and fresh proxy. |
| [Session](../../packages/meshcore_link/lib/src/session/meshcore_session.dart), [Companion messages](../../packages/meshcore_link/lib/src/protocol/companion_messages.dart), [diagnostic task protocol](../protocol/diagnostic-tasks.md) | The listener precedes open. BLE can reuse the generic query/start and single-inbox model. Initialization spans connect and both commands. Dispatch completion requires the local write plus the matching reply, in either order. The frame and channel bounds apply before any BLE qualification. |
| [App protocol](../../apps/meshchan_app/lib/runtime/protocol.dart), [controller](../../apps/meshchan_app/lib/runtime/controller.dart), [worker](../../apps/meshchan_app/lib/runtime/worker.dart), [host bootstrap](../../apps/meshchan_app/lib/host_bootstrap.dart) | Runtime admission allows USB/TCP. The worker's separate Check and diagnostic factories default to USB/TCP with App USB completion policy. The product still needs a BLE bootstrap endpoint and root owner. One worker gate covers Refresh/Check/diagnostics. Stop, release report, root acknowledgment, and observed worker exit are already distinct. The plan adds a healthy tracked scan reservation and a root release barrier. |
| [Device model](../../apps/meshchan_app/lib/device/model.dart), [Device view](../../apps/meshchan_app/lib/device/view.dart), [Check](../../apps/meshchan_app/lib/runtime/device_check.dart), [Device protocol](../../apps/meshchan_app/lib/runtime/device_protocol.dart), [diagnostics model](../../apps/meshchan_app/lib/diagnostics/model.dart), [diagnostics view](../../apps/meshchan_app/lib/diagnostics/view.dart), [diagnostic outcomes](../../apps/meshchan_app/lib/diagnostics/outcomes.dart) | USB and TCP capture explicit targets. A Start owns its snapshot. Check can publish information before close and has independent cleanup. Diagnostic result UI already projects operation, cleanup and save. 2C adds BLE discovery/selection and safe host guidance. |
| [Recording adapter](../../apps/meshchan_app/lib/runtime/recording_adapter.dart), [recording](../../packages/meshchan_core/lib/src/recording/recording.dart), [core storage](../../packages/meshchan_core/lib/src/storage/storage.dart), [owner lock](../../packages/meshchan_core/lib/src/storage/ownership.dart), [projection](../../packages/meshchan_core/lib/src/recording/projection.dart), [export codec](../../packages/meshchan_core/lib/src/storage/codec.dart), [App History](../../apps/meshchan_app/lib/history/diagnostics_panel.dart) | Registration commits and then cancellation is checked before invoking the transport closure. Device, storage, and recording owners have separate cleanup. Export projects allow-listed facts. BLE must preserve this ordering and add no identity material to the default projection. |
| [App manifest](../../apps/meshchan_app/pubspec.yaml), [workspace lock](../../pubspec.lock), [Info.plist](../../apps/meshchan_app/macos/Runner/Info.plist), [Xcode project](../../apps/meshchan_app/macos/Runner.xcodeproj/project.pbxproj), [Debug/Profile entitlements](../../apps/meshchan_app/macos/Runner/DebugProfile.entitlements), [Release entitlements](../../apps/meshchan_app/macos/Runner/Release.entitlements), [local signing policy](../releases/phase-1e6-signing.md) | The product has no BLE dependency or Bluetooth purpose string. Debug/Profile declares JIT and server network capability. Release entitlements are empty. Source does not establish effective configuration of a future signed BLE App. 2C.2 verifies it using the current local signing route. |

## Fixed sources

The review used the [Companion architecture](../architecture/companion-connections.md),
[transport and backend baseline](../architecture/companion-transport-baseline.md),
and [2A source delivery](../releases/phase-2a-delivery.md), along with these
specific inputs.

| Area | Source and provenance |
| --- | --- |
| Companion frames, channel and GATT | Companion v1.18.0 at `81dbae592ffad40b4212bc0b37e82b38da08f4bc`, including [ESP32 BLE](https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/esp32/SerialBLEInterface.cpp), [frame bound](https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/BaseSerialInterface.h), [command and inbox handlers](https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp), and [shared interface router](https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/MultiSerialInterface.h). [Arduino ESP32 2.0.17 BLE characteristic code](https://github.com/espressif/arduino-esp32/blob/5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2/libraries/BLE/src/BLECharacteristic.cpp) is the comparator for Prepare/Execute and notification behavior. |
| Backend | Probe modules `bluetooth_low_energy`, `bluetooth_low_energy_platform_interface` and the patched Darwin derivative of `bluetooth_low_energy_darwin` all report 6.2.1. The private lock also lists Android, Linux and Windows federated packages at 6.2.1. Reviewed upstream is `b97633b24405ace7dea0f0b30a08c0599aece19e`. The recorded unmodified Darwin archive SHA-256 is `63243add2f57ad201f09d42878a31bad6e5b93291c6ae3c36de24b5213178a0d`. [Pinned source and modules](https://github.com/yanshouwang/bluetooth_low_energy/tree/b97633b24405ace7dea0f0b30a08c0599aece19e) · [2A archive ledger](phase-2a2-protocol-backends.md#ble-release-archives) |
| Probe files | [README](../../tool/ble_probe/README.md), [manifest](../../tool/ble_probe/pubspec.yaml.template), [lock](../../tool/ble_probe/pubspec.lock), [backend interface](../../tool/ble_probe/lib/src/backend.dart.txt), [Darwin adapter](../../tool/ble_probe/lib/src/darwin_backend.dart.txt), [probe transport](../../tool/ble_probe/lib/src/probe_transport.dart.txt), [worker bridge](../../tool/ble_probe/lib/src/worker_bridge.dart.txt), [worker proxy](../../tool/ble_probe/lib/src/worker_proxy.dart.txt), [tests](../../tool/ble_probe/test). Local hashes matched the prior ledger: lock `fe0e61684b5a1db153d9bae43205c95c9be29738c3db0a8fc517a7d620a84497`, [observation patch](../../tool/ble_probe/darwin-observation.patch) `fe94ab58c23b51cd7176d4ca0f479bb4aa6e5fb852bcff8dfb142fe29389410c`, [lifecycle patch](../../tool/ble_probe/darwin-lifecycle.patch) `9979dedcc6e32508ea286646df763042db03d7ab793c8f318563879e2eb642fe`. |
| Official platform references | [Apple nonblocking cancellation](https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/cancelperipheralconnection(_:)) and [disconnect delegate](https://developer.apple.com/documentation/corebluetooth/cbcentralmanagerdelegate/centralmanager(_:diddisconnectperipheral:error:)) for local release and delegate lifetime, [Apple usage declaration](https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription), and [Flutter channel threading](https://docs.flutter.dev/platform-integration/platform-channels#channels-and-platform-threading). |

## Inherited evidence

- **2A.3 host prototype.** The signed observation-only probe (Runner SHA-256
  `4635adad6e532392125005981732fbda18ef297c565e57090dd44c7e647343bc`) on the
  operator-identified Heltec V4.3 official Companion Bluetooth v1.18.0 image
  observed a notify-enable success during first pairing. The 2-byte query
  timed out around five seconds without a successful write or notification.
  The operator reported completing the PIN flow, with unsynchronized prompt
  timing. A fresh process after the authorized board restart, with known bond
  and exclusive idle command access, passed short query/start and release.
  The paired run wrote 2 and 26 inner bytes and received 82 and 64 inner
  bytes. The 512 with-response and 173 without-response write values were
  CoreBluetooth API reports. [2A.3 host ledger](phase-2a3-ble-host.md#real-ble-scenario-ledger)
- **2A.4 worker prototype.** Earlier signed dual-patch Case A (Runner SHA-256
  `fa541d36516b23fa525dccc96d8d4a4105197e17d7a8cc12f20f823168378455`) on the
  operator-identified paired Heltec V4.3 image used 2- and 16-byte writes
  and 82- and 64-byte notifications. It proved native/root/worker association
  for query/start and actual release, then real Command-Q, worker/process exit
  and independent SQLite reopen. Same-process real follow-on was unrun.
  The later review-fixed signed guest Runner (`2b0f3883ef569157e54a967c96d9696058dbfeea4156f9ef16893ebc9536905e`)
  used synthetic BLE. These results establish the ownership direction
  and limited feasibility for the named private builds.
  [2A.4 worker ledger](phase-2a4-ble-worker.md#real-ble-scenarios)
- **2B source handoff.** Keep explicit target capture, both worker factories,
  shared gate and session ownership, recording and safe projections, and
  controlled reply ownership from its direct TCP implementation. C12 and
  several openHop O cases, unresolved initial Finder LAN/TCC attribution, and
  receipt qualification gaps remain as recorded. The 2B deployment limit does
  not gate the start of BLE implementation. The published Build 10 precedes
  the reviewed 2A/2B source and is the USB artifact.
  [2B delivery](../releases/phase-2b-delivery.md) ·
  [Deployment reconciliation](phase-2b-original-plan-reconciliation.md#original-step-9-deployment-qualification)

## Decisions and rationale

| Decision | Basis and alternative considered |
| --- | --- |
| Keep the adopted root/worker split with lazy native acquisition. | Native events, discovery and the App connection share a root owner. The worker already centralizes Session, inbox, recording and SQLite. A second Session in the root would duplicate ownership. The 2A.4 split supplies concrete feasibility without requiring a product dependency on its private bridge. |
| Keep session-local selection and distinct scan, attempt, native and write identities. | A scan identity filters discovery and a native identity fences callbacks. Neither proves which interface caused a device reply. A bare UUID or advertised name cannot supply a valid selection or command ownership. The Session remains responsible for protocol association. |
| Use an audited 6.2.1 Darwin derivative and one complete unwrapped value per frame. | Unpatched callbacks lack the needed provenance and pending connect/cancel settlement. The probe patches isolate part of that behavior and mix in independent test receipts. Reuse supported behaviors and keep the acceptance receipts out of the production data path. Reusing the serial envelope or inventing chunks can change the values interpreted by firmware. |
| Qualify both directions in 2C.4 and through the formal App. | The pinned ESP32 MTU request of 176 can leave 173 usable bytes in one ordinary notification, below a legal 174-byte channel frame. A small successful request and an advertised write maximum cannot settle this discrepancy. |
| Treat cancellation, actual close, and release observation independently. | Connect/cancel can race and a timed-out client can still have native work. Close needs its own path and proof. An observation timeout retains ownership isolation. The existing worker shutdown also requires actual worker exit and storage release. |

The initial 10-second Scan and release observation windows follow the probe
defaults. The contract sets 64 scan candidates and 16 in-flight frames as
bounded starting values for implementation and verification. Session and
controller budgets follow current source. See the [normative contract](../protocol/ble-transport.md)
and [acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix).

## Open verification

| Question | Existing evidence and missing verification | Owner and impact |
| --- | --- | --- |
| Does the controlled Darwin derivative work in the signed product? | 6.2.1 source and two historical patches define the starting behaviors. Verify production compile/registration, permissions configuration, actual signature/entitlements, passive startup, callback errors and settlement, and logging. | 2C.2. Gates integration of that backend. 2C.2 implementation can begin now. |
| What complete lengths work on the named Mac/firmware? | Codec bounds and firmware MTU establish the directional risk. Measure real 176-byte legal writes and 174-byte channel receive with exact content and stated ingress/notification evidence, then repeat cross-isolate in the signed App. | 2C.4 and 2C.9. Required for full target support. A written bounded limitation can guide later integration. |
| What does initial pairing or a failed attempt do? | One prior first-pair query timed out, followed by paired short success. Establish first completion, bond reuse, genuine permission and adapter states, prompt cancellation/timeout if observable, controlled disconnect and active Cancel. | 2C.4, 2C.8–2C.9. Gates corresponding real hardware claims. |
| Can real Check or diagnostics run again and Quit cleanly? | A historical worker probe released one paired Check. Fakes can force early/late events, stalled cleanup, service invalidation and worker loss. Run formal same-process follow-on, active Quit and independent SQLite reopen on owned data. | 2C.8–2C.9. Gates corresponding lifecycle claims. |
| Can both real task directions and safe projections be demonstrated? | The project has controlled openHop/RF and owned product fixtures from earlier transport work. Confirm the topology and observed firmware independently before two exact App/peer exchanges, release, save and export checks. | 2C.7–2C.10. Gates recorded BLE task claims. |

## 2C.1 checks performed

Run context was the repository root. The verified Python invocation was
`/opt/homebrew/bin/python3`, resolving to
`/opt/homebrew/opt/python@3.15/bin/python3.15` (3.15.2). The installed
SDK at `/opt/homebrew/share/flutter` supplied Dart 3.14.0 stable for the
read-only version check. Toolchain and dependencies were not updated.

| Check | Result |
| --- | --- |
| `git status --short --branch`, `git rev-parse --show-toplevel HEAD`, `git rev-parse origin/master`, `git remote -v`, `git log -8 --oneline` | Read the baseline and confirmed clean initial checkout, actual commit, local tracking ref, and configured remote. |
| `/opt/homebrew/bin/python3 -VV`, Python `sys.executable` inspection, and `/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart --version` | Passed toolchain identification. |
| `shasum -a 256 tool/ble_probe/{pubspec.lock,darwin-observation.patch,darwin-lifecycle.patch}` | All three local digests matched the 2A.4 record. |
| Local `rg`/source reads and upstream reference review, followed by independent contract and plan review | Checked current-versus-planned behavior, owners, GATT, capacity, fault ordering, release, stages, and acceptance. Incorporated review fixes for scan admission during Quit, deadline handoff, bridge credit and release correlation, and directional evidence. |
| `git diff --check` and `git diff --no-index --check /dev/null <new-file>` for each of the three new documents | No whitespace errors. The no-index comparisons report the new-file differences. |
| `/opt/homebrew/bin/python3 /tmp/meshchan-2c1-docs.iM1ip6/check.py` | Temporary doc check passed on six files. Verified UTF-8, LF, final newline, trailing whitespace, Markdown headings and fences, 17 tables, and 95 added local destinations including 13 anchors. Verified the ten ordered step IDs and 12 pending acceptance IDs. |
| `git status --short --branch`, `git diff HEAD --` and `git diff --no-index -- /dev/null <new-file>` for each new file | Reviewed the complete six-file diff, including the three new documents. Only Markdown changed. Source, manifests, locks, native configuration, schema, version and release assets are outside the diff. |

No product build, software test suite, GUI/VM run, signing run, BLE scan,
pairing, connection, USB/TCP device operation, RF, deployment, or firmware
activity was executed. Historical checks above retain their earlier provenance.

## Follow-up review

Source review confirmed that `MeshCoreSession` handles generic transport
errors separately from its request and initialization timers. The BLE
contract now specifies a typed deadline handoff so bridge expiry and
expiry-triggered close preserve the same logical outcome in either event
order. The plan also adds a deterministic admission case for a queued
Companion reply that could arrive through a fresh native connection after
the previous connection released.
[Deadline contract](../protocol/ble-transport.md#deadlines-and-lifecycle) ·
[Deterministic cases](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The two existing Session unit suites passed all 35 cases using the bundled
Dart and the cached package resolution. The new BLE fixtures remain assigned
to 2C.5 and 2C.8. The follow-up changes documentation only.
`git diff --check` and the new-file whitespace checks passed. An inline
Python 3.15.2 check verified Markdown, local links and anchors, and stable
step and acceptance IDs in the three deliverables.

```sh
cd packages/meshcore_link
/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  --packages=../../.dart_tool/package_config.json \
  /Users/xiaoyu/.pub-cache/hosted/pub.dev/test-1.32.0/bin/test.dart \
  --reporter expanded test/meshcore_session_test.dart test/meshcore_session_commands_test.dart
```

### Quit, late replies, and submission review

The current Quit coordinator resolves the draft decision before shutdown, and
the worker records cancellation in its stop handler. The BLE contract now
preserves that order when native cleanup completes ahead of the worker's
logical result. Current Session handling can settle a pending command on
Companion `ERR` without waiting for the timer or for write completion. The
BLE handoff therefore checks the absolute cutoff before accepting any
associated reply. The worker's current dispatch flag precedes transport I/O,
so the BLE close receipt now carries separate native submission evidence.
Preflight checks the resulting command-path hold across reselection.
[Quit coordinator](../../apps/meshchan_app/lib/drafts/quit_coordinator.dart) ·
[Session implementation](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)

The Session command above passed all 35 cases again. The two existing App
Quit suites passed all 30 cases using the cached Flutter tool. The ordinary
Flutter wrapper and the first cached-tool invocation were blocked by sandbox
restrictions on the SDK cache. The scoped retry below ran with access to
the cache lock. Markdown structure, local links and anchors, whitespace,
and step and acceptance IDs passed the static checks. The new BLE fixtures
remain pending in 2C.5 and 2C.8.

```sh
cd apps/meshchan_app
/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  /opt/homebrew/share/flutter/bin/cache/flutter_tools.snapshot \
  --no-version-check test --no-pub --concurrency=1 --reporter expanded \
  test/device_quit_test.dart test/diagnostic_quit_test.dart
```

### Relaunch admission and preflight identity review

The shared Companion command path can deliver a delayed reply on a new
connection, and retiring the App runtime discards its in-memory hold.
The contract now treats the first Start on each path in a fresh runtime as
unverified until independent evidence establishes quiescence or reply
isolation. For controlled use, operator confirmation refers to a qualified
procedure. It remains scoped to the current runtime. Start preflight now
uses the runtime, gate lease, and preflight ID. Open allocates the attempt ID
and consumes the matching preflight.
[Bridge scope](../protocol/ble-transport.md#root-and-worker-bridge) ·
[BLE-09 relaunch case](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The Session command above passed all 35 existing cases. Whitespace, Markdown,
local links and anchors, and stable acceptance IDs passed static checks.
The relaunch and stale-preflight fixtures remain pending, along with device
qualification of the first-Start procedure in 2C.9.

### Cross-transport admission and initialization deadline review

The worker's shared gate covers both Check and recorded diagnostics. It
serializes the App's work but cannot retire a Companion reply shared across
interfaces. The contract now invalidates affected BLE verification before
either USB or TCP factory runs. Independence needs qualified deployment
evidence. The Session source also defers the final `APP_START` transition to
a microtask. The BLE contract places the initialization commit at the ready
transition and requires a total-cutoff check inside the continuation.
BLE-09 and BLE-10 specify deterministic coverage for both changes.
[Shared firmware command path](../architecture/companion-transport-baseline.md#pinned-firmware-differences) ·
[Session implementation](../../packages/meshcore_link/lib/src/session/meshcore_session.dart) ·
[Acceptance cases](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The Session command above passed all 35 existing cases. The App dispatcher
and diagnostic admission suites passed all 19 existing cases with the
cached Flutter runner. Whitespace, Markdown, local links and anchors, and
stable acceptance IDs passed static checks. The new BLE fixtures remain
pending in 2C.5 and 2C.8.

```sh
cd apps/meshchan_app
/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  /opt/homebrew/share/flutter/bin/cache/flutter_tools.snapshot \
  --no-version-check test --no-pub --concurrency=1 --reporter expanded \
  test/device_dispatcher_test.dart test/diagnostic_admission_test.dart
```

### USB and TCP admission after unresolved BLE

The firmware can forward a Companion reply across interfaces after local
release. Session associates an `ERR` with a pending command and can match an
`OK` to a pending send without knowing which interface issued the command.
The contract now applies the BLE hold at the worker's USB and TCP Start
boundary for shared or unknown targets. Qualified independent targets can
proceed while the hold remains. Controlled mixed use across App lifetimes
requires an independently enforced endpoint restriction.
[Firmware routing](../architecture/companion-transport-baseline.md#pinned-firmware-differences) ·
[Session implementation](../../packages/meshcore_link/lib/src/session/meshcore_session.dart) ·
[BLE-09 acceptance](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The existing Session and App admission commands above passed 35 and 19
cases, respectively. Whitespace, Markdown, local links and anchors, and
stable acceptance IDs passed static checks. The new reverse-order BLE-09
fixture and any claimed mixed-use deployment control remain pending.

### Mirrored replies and Start preflight review

The pinned firmware can forward a reply to multiple interfaces, and the
reviewed native Wi-Fi path can retain queued replies across client changes.
Receiving a reply on BLE proves that command's BLE-side disposition.
The contract now separately verifies the selected USB or TCP destination
after BLE work, including successful Check. BLE-09 models a retained
mirror after normal completion and requires fresh evidence after later
BLE submissions.
[Firmware routing](../architecture/companion-transport-baseline.md#pinned-firmware-differences)

The host request timer does not settle a worker lease. Start preflight now
has a worker-owned cutoff of five seconds initially, capped by the
originating Start deadline. Expiry, Cancel, and Stop retire the read-only
preflight locally. BLE-09 covers silent and late approvals without a
recording, factory call, or connection.
[Bridge preflight](../protocol/ble-transport.md#root-and-worker-bridge) ·
[BLE-09 acceptance](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The existing Session and App admission commands above passed 35 and 19
cases, respectively. Whitespace, Markdown, local links and anchors, and
stable acceptance IDs passed the static checks. The new BLE fixtures remain
pending in 2C.5 and 2C.8.

### Controller preflight deadline review

The current controller request timer calls `_fail(requestUnknown)` and
clears pending requests. A worker expiry reply can arrive after this timer
even when the preflight did no device work and its lease was released.
The BLE contract now separates read-only Prepare from Commit. Either
pre-Commit timeout ordering produces a recoverable Start failure, while a
sent Commit retains the existing unknown-outcome classification if its
reply is missing. BLE-09 covers both orderings, the next explicit Start,
and the lost-Commit-reply control.
[Controller request handling](../../apps/meshchan_app/lib/runtime/controller.dart) ·
[BLE-09 acceptance](../releases/phase-2c-plan.md#deterministic-follow-on-and-deadline-cases)

The existing controller, dispatcher, and diagnostic admission suites passed
all 32 cases with the cached Flutter runner. Whitespace, Markdown, local
links and anchors, and stable acceptance IDs passed the static checks. The
BLE-specific fixture remains pending in 2C.5 and 2C.8.

```sh
cd apps/meshchan_app
/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  /opt/homebrew/share/flutter/bin/cache/flutter_tools.snapshot \
  --no-version-check test --no-pub --concurrency=1 --reporter expanded \
  test/runtime_test.dart test/device_dispatcher_test.dart test/diagnostic_admission_test.dart
```

### Draft decision and BLE Commit review

The controller freezes ordinary admission before awaiting
`BeginDraftDecision`. The worker pauses its own admission when it
accepts that decision. BLE Start now rechecks those boundaries before
sending and accepting Commit. The freeze retires uncommitted Prepare
locally. A sent Commit retains its normal reply handling, and an attempt
accepted before the freeze remains governed by the existing Quit policy.
The acceptance plan covers both sides of the freeze and an explicit
Start after confirmed resume.
[Controller](../../apps/meshchan_app/lib/runtime/controller.dart) ·
[Worker](../../apps/meshchan_app/lib/runtime/worker.dart) ·
[Deterministic Quit case](../releases/phase-2c-plan.md#deterministic-quit-case)

The existing controller, Device Check Quit, and recorded diagnostic Quit
suites passed all 43 cases with the cached Flutter runner. Whitespace,
Markdown, local links and anchors, and stable acceptance IDs passed
static checks. The new BLE fixture remains pending in 2C.5 and 2C.8.

```sh
cd apps/meshchan_app
/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  /opt/homebrew/share/flutter/bin/cache/flutter_tools.snapshot \
  --no-version-check test --no-pub --concurrency=1 --reporter expanded \
  test/runtime_test.dart test/device_quit_test.dart test/diagnostic_quit_test.dart
```
