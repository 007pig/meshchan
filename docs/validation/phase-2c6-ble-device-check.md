# Phase 2C.6 Device BLE Check validation

## Source and product entry

Phase 2C.6 starts at `master`
`4dc5821fc54c520e5b667c5659c44b42b92da667`, the merge of [PR #74][pr74] at
`35a30f1125f1f5abf2193444b7eb07e78598d26d`. GitHub reported **MERGED** and the
remote `master` ref matched the merge commit at the start of this work.
The branch is `codex/phase-2c6-ble-device-check`. The base includes the 2C.5
bridge, so the branch diff is the Device Check step.

Open **Device**, then choose **BLE** from the connection menu. **Scan** starts a
10-second discovery window for the Companion service and collects up to 64
candidates. **Stop scan** is available while waiting to start or actively
scanning. The app waits for stop and observer settlement before the matching
reservation releases the gate. The completed scan can be empty, and an
admitted new scan replaces the previous list and selection. A canceled or
refused reservation preserves the previous list and selection while ownership
settles. A candidate row displays its sanitized advertisement name and RSSI
in dBm when available. Choose a row or use **Clear selection** explicitly.

**Check device** captures the selected token and validated options once per
request. Defaults are 5 seconds per request, 15 seconds for initialization,
and zero startup delay. The Device model retains the handle across page
navigation. **Cancel check** uses that handle even while Start acknowledgment
is pending. The UI displays the latest request or the matching attempt, its
logical result, and separate cleanup status. Successfully read Companion
information retains its source and original local observation time across
changes in selection, subsequent failed or canceled checks, and navigation.
The Diagnostics entry points continue to accept USB and TCP targets.

## Admission, results, and release

The default worker has no qualified production command-path evidence provider.
A Check on a valid BLE selection can reach Prepare and show the
`commandPathUnverified` refusal. This admission path ends before Commit,
Session creation, native create/connect, or recording. Rescanning and
restarting produce fresh scope and selection identities. The same
command-path evidence requirement applies on each Start.

The owned fixture injects scoped `BlePathQuiescence` in the worker and a
controllable root backend. The normal Device model, RuntimeController,
WorkerDispatcher, root broker, proxy, and MeshCore Session execute together.
The fixture holds notification enable and confirms zero initialization writes
until subscription is acknowledged. It then completes the matching
`DEVICE_QUERY` and `APP_START` replies separately. Information appears only
after both, with an observation timestamp and BLE source. The fixture accepts
exactly the two initialization commands and checks for zero recorded runs.

| Observed fact | Device feedback and ownership |
| --- | --- |
| Adapter off, permission denied or restricted, unavailable, or empty scan | Show the discovery reason and the applicable scan or macOS Bluetooth action. |
| Unavailable selection or command path, expired Prepare, Cancel before Commit | Show the known refusal or cancellation with its observation time. Allow a new explicit request after the gate opens. |
| Commit acknowledgment lost | Keep the request outcome unknown while displaying any matching Session, information, and release evidence that arrives later. |
| Incompatible GATT, explicit authentication or authorization error, transport I/O failure, unexpected disconnect | Project a bounded reason and the phase when the source provides it. macOS owns any pairing prompt. The UI provides a Cancel option during initialization. |
| Request timeout, initialization deadline, or malformed Companion response | Preserve the Session result, with its stage and command information when present. |
| Result known while resources are held | Retain the result and continue showing the Session, observer, bridge, and gate cleanup progress. A release observation deadline can yield uncertainty while close continues. Matching positive evidence can subsequently resolve it. |
| Matching bridge/Session/observer release and worker lease settlement | Publish the per-attempt release fact. A new Start still passes the current admission checks. |

The projection carries allow-listed BLE reasons and phases. Discovery names
stay in the discovery list and node names in the historical information
view. Selection tokens, command-path keys, peripheral identities, PINs, and
frames stay out of generic status and error text. Device Check preserves the
existing SQLite schema, profiles, and cross-launch storage behavior.

## Local validation

The toolchain is Homebrew Flutter 3.50.0 stable (`ab2912035e`), its bundled
Dart 3.14.0, and `/opt/homebrew/opt/python@3.15/bin/python3.15` (3.15.2).
The command-local PATH keeps the installed Flutter SDK and selects Apple
Clang. `flutter pub get --enforce-lockfile` passed and the root lockfile
remained unchanged.

### App and process checks

The focused checks and full App suite use the locked workspace and owned
fixtures. From `apps/meshchan_app`, the focused command was:

```bash
flutter test --no-pub --concurrency=1 --reporter expanded test/ble \
  test/device_widget_test.dart test/device_check_test.dart \
  test/device_dispatcher_test.dart test/device_worker_test.dart \
  test/device_quit_test.dart test/diagnostics_test.dart \
  test/diagnostic_admission_test.dart test/diagnostic_quit_test.dart
```

The visible UI tests cover passive BLE entry, explicit Scan, list
deduplication and capacity, selection and clear, Stop pending release,
empty results, adapter and permission failures, and the default Check
refusal. They also cover cancel and result projections during navigation,
disabled recording from a BLE selection, and disabled action semantics.
The [real-worker Device model tests][device-tests] exercise confirmed
subscription before writes, two matching initialization replies, live
information during held close, historical information after a second
attempt, stale row/token rejection, Cancel, and Quit across a held native
connection. They control reply and release ordering through completers and
exercise known Prepare timeout separately from a lost Commit acknowledgment.
The proxy and worker tests use controlled cutoffs for unknown and late
matching release. The Session request timeout runs against an unanswered
fixture request.

The first focused run identified two fixture assertions that needed correction.
Worker snapshots cross an isolate by value, and an independent disconnect
keeps its Session stage without being attributed to a particular GATT write.
The next focused run passed 353 tests and identified one widget test that
left an extra test semantics handle active. The harness now uses the default
widget semantics handle.

| Check | Final result |
| --- | --- |
| `flutter test --no-pub --concurrency=1 --reporter expanded` from `apps/meshchan_app` | **Passed**, 562 tests. Includes the affected BLE, Device, recorded Diagnostics, and Quit regressions. |
| `flutter analyze --no-pub --fatal-infos` from the workspace root | **Passed**, zero issues. |
| `git ls-files -z --cached --others --exclude-standard -- '*.dart' ':!third_party/bluetooth_low_energy_darwin/lib/src/api.g.dart' \| xargs -0 dart format --output=none --set-exit-if-changed` | **Passed**, 292 files, zero changes. The literal all-tracked check reported the unchanged upstream-generated binding. The CI pathspec excludes that binding. |
| `git diff --check` | **Passed**. |
| `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` | **Passed**, 19 Darwin BLE state and codec groups. |
| `/opt/homebrew/bin/python3 .agents/skills/macos-vm-gui-testing/scripts/check_tooling.py` | **Passed**, 11 offline tests. The optional native guard test requiring the TextEdit helper build directory was skipped. |

The six owned process gates passed using the command below from the
repository root. Each writes to a new evidence directory and uses a separate
fixture database. The retained root is `/private/tmp/meshchan-2c6.VnrJ3L`.

```bash
evidence=$(mktemp -d /private/tmp/meshchan-2c6.XXXXXX)
for gate in runtime device diagnostic tcp ble_scan ble_bridge; do
  /opt/homebrew/bin/python3 "apps/meshchan_app/tool/check_${gate}_process.py" \
    --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
    --evidence-root "${evidence}/final-process-${gate}"
done
```

| Gate | Passed evidence |
| --- | --- |
| Runtime | Refused a concurrent owner, observed release and worker exit, and independently reopened the owned draft. |
| Device | Held cleanup, delayed acknowledgment and matching Cancel, concurrent owner refusal, and independent reopen. |
| Diagnostics | Five owned recording cases with registration, cancellation, and cleanup outcomes. |
| TCP | Three Check and three recorded attempts, six independent peer EOFs, active Quit, worker exit, and independent reopen. |
| BLE scan | Held scan release during Quit, actual worker exit, and independent reopen. |
| BLE bridge | Normal, unverified, worker-loss, and root-retired cases. The default refusal opened zero connections. Independent History read found zero recordings for refusal. The normal case covered wired refusal, fresh Check, credit overflow, active Quit, and independent History/draft reads. |

### Signed macOS VM

**Passed** with local engineering Debug and Release builds of the final App
sources and owned SQLite fixtures. From `apps/meshchan_app`,
`flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release` succeeded and both bundles passed
`codesign --verify --deep --strict --all-architectures`. The built version
check reported `org.meshchan.meshchan`, product `0.1.0-rc.1`, build 10,
minimum macOS 12.0, and a Bluetooth usage description. Debug was arm64;
Release was universal. A preliminary incremental Debug bundle failed strict
outer-seal verification. Rebuilding the generated bundle from frozen
sources passed strict verification. The final source manifest SHA-256 is
`c4ebda9937b2d72514a32f063d16b648dbdcafc7c4437b6b35b976163e323183`.

The configured UTM guest ran macOS 27.2.1 (26B131) with SIP enabled.
Product runner `20261205T084037Z-product-4618` exercised **Device → BLE** with
`--verify-passive-ble` in both modes. The operator selected BLE in the
visible menu, navigated to Drafts and back, and reviewed the normal and minimum
window layouts. The 800 by 632 window showed Scan, Stop scan, all three
Check options, Check device, and Cancel check. The guest AX tree reported
the enabled Scan button. It omitted the three disabled controls from its
named nodes, so screenshots confirm their visible presentation and the
Flutter test confirms their labels, disabled state, and absence of tap
actions.

The `registered`, `offlineReady`, and `beforeQuit` receipts recorded zero
central and peripheral allocations, `uninitialized` Bluetooth state, and
unknown authorization. The native scan path requires a central, so zero
central allocations across passive entry, mode changes, and navigation
establish that no native scan ran. Both engines verified the shared
root/worker clock domain. Active radio and Check scenarios used the controlled
fixtures described above.

In both modes, the dirty draft Quit dialog returned to editing, then Save
completed during a second normal Quit. The runner observed actual App and
worker exit, storage and root release, zero pending requests, and zero open
runtime receive ports. Independent read-only SQLite checks returned
`quick_check=ok`, schema 1, and the exact saved title and body.

| Mode | Signed App executable SHA-256 |
| --- | --- |
| Debug | `3fa94ef5482d61e900404abf896b27f30b2b75810bc7124e193bbe78cf1d34e4` |
| Release | `af182e6929a386db1fe8f7b8d4704487d12766a42c0ee66d6290cfeb8da8deda` |

Retained build and VM receipts are under
`apps/meshchan_app/build/phase-2c6/vm-final.X94dkJ`, including
`production-sources.sha256`, `session.json`, the Debug and Release screenshots
and AX output, `ble-sqlite-reopen.txt`, and signature and version reports.
`guest-artifacts.json` confirms matching host and guest executable and Dart
artifact hashes and the guest runner's zero exit status.

## Hardware scope and handoff

No real BLE, RF, pairing, firmware, or publishing operation ran in this
step. On the stock Heltec V4.3 Companion v1.19 used in 2C.4, outbound content
was verified through 176 bytes. Inbound delivered 173 complete bytes. The
174-byte notification case delivered only 173 bytes and failed. A
174-byte TX Read remains unverified. BLE-07 remains open after the synthetic
full-frame 2C.5 tests and this finite Check.
[Directional measurements](phase-2c4-ble-gatt-transport.md#acceptance-disposition)

2C.7 covers recorded BLE Ping and Responder, History, and safe export.
2C.8 covers the complete cross-module fault matrix. 2C.9 qualifies the
actual command-path procedure, signed App behavior on the controlled host,
pairing, capacity, and physical-device behavior.
[Acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix)

[pr74]: https://github.com/007pig/meshchan/pull/74
[device-tests]: ../../apps/meshchan_app/test/ble/ble_device_check_runtime_test.dart
