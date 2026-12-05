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
settles. A candidate row displays its scan-local device number, sanitized
advertisement name, and RSSI in dBm when available. The selected-device summary
includes the device number and the app-session scan number. Choose a row or
use **Clear selection** explicitly.

**Check device** captures the selected token and validated options once per
request. It also captures the selection's display label for the Device page.
Defaults are 5 seconds per request, 15 seconds for initialization, and zero
startup delay. The Device model retains the handle across page
navigation. **Cancel check** uses that handle even while Start acknowledgment
is pending. The UI displays the latest request or the matching attempt, its
logical result, and separate cleanup status. Successfully read Companion
information retains its captured source label and original local observation
time across changes in selection, new scans, subsequent failed or canceled
checks, and navigation.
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
| Another runtime request times out during Prepare | Show that Bluetooth preparation was interrupted and the Check could not start. Retain the unrelated timeout as the runtime fault. |
| Commit acknowledgment lost or interrupted by a runtime fault | Show that admission is unknown until a matching Check snapshot confirms the start. Then show the observed result and release evidence. |
| Incompatible GATT, explicit authentication or authorization error, transport I/O failure, unexpected disconnect | Project a bounded reason and the phase when the source provides it. macOS owns any pairing prompt. The UI provides a Cancel option during initialization. |
| Request timeout, initialization deadline, or malformed Companion response | Preserve the Session result, with its stage and command information when present. |
| Result known while resources are held | Retain the result and continue showing the Session, observer, bridge, and gate cleanup progress. A release observation deadline can yield uncertainty while close continues. Matching positive evidence can subsequently resolve it. |
| Runtime faults with an unfinished Check | Show that the result is unknown through bridge retirement and settlement, including teardown before Session creation. Preserve any result already observed and continue projecting cleanup from its own evidence. The app header identifies the Session phase as last observed. Confirm receipt of Cancel only for a matching user request. |
| Matching bridge/Session/observer release and worker lease settlement | Publish the per-attempt release fact. A new Start still passes the current admission checks. |

The projection carries allow-listed BLE reasons and phases. Sanitized discovery
names stay in the local Device page's peer labels. Node names appear in the
historical information view. Selection tokens, command-path keys, peripheral
identities, PINs, and frames stay out of generic status and error text. Device
Check preserves the existing SQLite schema, profiles, and cross-launch storage
behavior.

## Local validation

The App, process, and signed VM checks below cover commit
`82f2116039557e80fbeb8971e6f94b745578d9e7`. The review follow-up section
records the checks performed on subsequent working-tree changes.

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

**Passed** with local engineering Debug and Release builds from
`82f2116039557e80fbeb8971e6f94b745578d9e7` and owned SQLite fixtures. All
146 entries in the retained production source manifest match that commit.
From `apps/meshchan_app`,
`flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release` succeeded and both bundles passed
`codesign --verify --deep --strict --all-architectures`. The built version
check reported `org.meshchan.meshchan`, product `0.1.0-rc.1`, build 10,
minimum macOS 12.0, and a Bluetooth usage description. Debug was arm64;
Release was universal. A preliminary incremental Debug bundle failed strict
outer-seal verification. Rebuilding the generated bundle from frozen
sources passed strict verification. The source manifest SHA-256 for these builds is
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

### Review follow-up validation

These runs cover successive local edits after
`82f2116039557e80fbeb8971e6f94b745578d9e7`.

| Follow-up | Evidence |
| --- | --- |
| Focus, Cancel acknowledgment, request deadline wording, and disconnect phase | 97 focused App tests and 67 shared Session tests passed, including Tab focus and the accessibility focus action for Check and Cancel. A signed Debug VM smoke run closed normally and reopened the SQLite fixture independently. Its native AX query returned the Meshchan group after Tab on both the existing USB path and the changed controls, leaving native button focus unverified. Logs and receipts are in `/private/tmp/meshchan-2c6-review-fixes`. |
| Authenticated disconnect, notification-state loss, and bundled SQLite fixture | 187 focused App tests passed. The owned bridge process gate passed all four modes and the independent SQLite reopen. Flutter analysis passed and locked dependency resolution left the lockfile unchanged. Logs are in `/private/tmp/meshchan-2c6-review-2`. |
| Subscription loss reported by a value callback | The new real-worker regression reproduced the generic I/O result before the fix. After the fix, all 188 focused App tests, Flutter analysis, and all four owned BLE bridge process cases with independent SQLite reopen passed. Both callback forms report subscription loss, discard any accompanying value, and release the device gate. |
| Darwin callback without bytes and receive-queue overflow | The new regressions reproduced the protocol error at both the Swift codec and Dart channel boundaries. After the fix, 19 Darwin state and codec groups, 200 focused App tests, all four owned BLE bridge process cases with independent SQLite reopen, Flutter analysis, formatting, and `git diff --check` passed. An off-state callback without bytes reports subscription loss, explicit native errors keep their classification, and a queue full of complete notifications reports receive overflow. |
| Peer authorization and disconnect phase | The new regressions reproduced the merged native error and the missing Session phase. After the fix, 19 Darwin state and codec groups, 203 focused App tests, all four owned BLE bridge process cases with independent SQLite reopen, Flutter analysis, formatting, and `git diff --check` passed. The native codec and real-worker tests preserve peer authorization failures during subscription and writes. The widget tests distinguish peer denial, pairing errors, and macOS app permission, and show Companion initialization when that is the known phase of a disconnect. |
| Candidate labels and incoming frame length | 199 focused App tests, all four owned BLE bridge process cases with independent SQLite reopen, Flutter analysis, formatting, and `git diff --check` passed. The compact Device widget test selects two peers with equal names and RSSI by their distinct visible and accessible labels and verifies each selection summary. Root broker tests confirm empty and oversized notifications carry the receive stage and complete release. The Device result test checks separate messages for incoming frame length and outbound capacity. |
| Check source labels and passive Quit launch guard | 213 focused App tests, all four owned BLE bridge process cases with independent SQLite reopen, Flutter analysis, formatting, and `git diff --check` passed. A real-worker widget test verifies source labels through reselection, a failed Check, a rescan, and a later success. A stubbed runner confirms both passive stages require `--verify-passive-ble` before guest UI actions. |
| Check result after a runtime fault | A widget test with the real runtime reproduced a stale connecting message while notification setup was held. After the fix, 214 focused App tests passed, including the unknown result and preservation of an observed success. All four owned BLE bridge process cases passed, including worker loss, as did Flutter analysis, formatting, and `git diff --check`. |
| Bridge retirement and app header after a fault | The full app-shell regression reproduced the loss of the unknown result after worker settlement. After the fix, it verifies the result before and after cleanup and the last observed Session phase on Device and Drafts. Root and worker tests distinguish an interrupted bridge from actual adapter unavailability. All 313 focused App tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |
| Fault during Check admission | The held-Commit fixture reproduced a false start rejection after the worker completed initialization. The regression verifies unknown admission until the matching success snapshot arrives, followed by independent cleanup. A held-Prepare fault prevents a Check from starting. All 332 focused App tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |
| Fault teardown and Check cancellation | The regressions reproduced a false Cancel acknowledgment after bridge retirement and a false canceled result for teardown before Session creation. They verify the unknown result, independent cleanup, and preservation of an earlier genuine cancellation. All 344 focused App tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |
| Unrelated timeout during Prepare | The held-Prepare regression reproduced an unknown start banner after a separate status request timed out. It verifies the definitive refusal, preservation of the runtime fault, and zero connection attempts after the delayed Prepare reply. A lost Commit reply still yields an unknown start. All 345 focused App tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |
| USB and TCP Check acknowledgment interrupted by a fault | Both wired regressions reproduced a false start refusal alongside an observed Check result. They verify the unknown acknowledgment, preservation of the result, and late cleanup. A Check still queued at the fault retains its original rejection. All 366 focused App and runtime tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |
| Check expires before worker dispatch | The startup timeout regression reproduced `requestUnknown` for a Check that stayed queued before the worker handshake. It verifies a definitive pre-dispatch timeout for the Check, the original timeout on the runtime snapshot, and that no worker was spawned. All 367 focused App and runtime tests and all four owned BLE bridge process cases passed, as did Flutter analysis, formatting, and `git diff --check`. |

The value callback follow-up logs are in `/private/tmp/meshchan-2c6-review-3`.
The tested App and Link diff against `82f2116` is `review-source.patch`,
SHA-256 `a4716be6bb17a3fc3710cdc66582cff30bea829697e1fb02f2036b657c382392`.
The Darwin callback and overflow follow-up logs are in
`/private/tmp/meshchan-2c6-review-4`. Its tested source patch is
`review-source.patch`, SHA-256
`44d2837bc48bf1e5054e33732168fbe9053e475f9037241f15a70ea2a15cd450`.
The peer authorization and disconnect phase follow-up logs are in
`/private/tmp/meshchan-2c6-review-5`. Its tested source patch is
`review-source.patch`, SHA-256
`857d182c4dc0afec3a2fcb73357b50fc735ae61b7129eb95bd3d50cb0768bcda`.
The candidate-label and frame-length follow-up logs are in
`/private/tmp/meshchan-2c6-review-6`. Its tested source patch is
`review-source.patch`, SHA-256
`5fea294804d5aeeb157a624a17bbee4f4e416a6fecb733e7893e9fd12f817d6f`.
The Check source label and passive Quit guard follow-up logs are in
`/private/tmp/meshchan-2c6-review-7`. Its tested source patch is
`review-source.patch`, SHA-256
`26a31ce5fca00d9375aadd41e728de52648e108a9fb39828bd1befb1c9a2e74f`.
The runtime-fault follow-up logs are in `/private/tmp/meshchan-2c6-review-8`.
Its tested source patch is `review-source.patch`, SHA-256
`1f8c01978cd8cb85f7362fdfd2cb057a3c0e2e5c55d74302646d661ba96f8767`.
The bridge retirement and app header follow-up logs are in
`/private/tmp/meshchan-2c6-review-9`. Its tested source patch is
`review-source.patch`, SHA-256
`4e4482f5cf40a4ef2592dd915078d595529557cf0846490d203264066dad8e21`.
The Check admission fault follow-up logs are in
`/private/tmp/meshchan-2c6-review-10`. Its tested source patch is
`review-source.patch`, SHA-256
`bac3e9f025a4a031145d3e2b56e44366f32cc7b60128fadf5e3e379cc620181f`.
The Check cancellation follow-up logs are in `/private/tmp/meshchan-2c6-review-11`.
Its tested source patch is `review-source.patch`, SHA-256
`e55457c9f17225a7183c2508e7cb7a260955562d79a14aa133ce664be0175933`.
The interrupted Prepare follow-up logs are in `/private/tmp/meshchan-2c6-review-12`.
Its tested source patch is `review-source.patch`, SHA-256
`6d537d5d3d8bfe99391b1e56a5ac77fb0123af600f7b9c484b14440592406c03`.
The wired Check acknowledgment follow-up logs are in
`/private/tmp/meshchan-2c6-review-13`. Its tested source patch is
`review-source.patch`, SHA-256
`324702a4b05933410c5b1ef9328536e6aa28983e3e87ef6206e0232fa1a99a1e`.
The queued Check timeout follow-up logs are in `/private/tmp/meshchan-2c6-review-14`.
Its tested source patch is `review-source.patch`, SHA-256
`11346f635870c09fb69e2bb727b4c9d7297cf716b19b83ddf24409f118404296`.
The signed Debug and Release results above apply to the original commit.

### Final pre-PR validation

The final reviewed changes passed locked dependency resolution and workspace
analysis with Flutter 3.50.0 (`ab2912035e`), Dart 3.14.0, and Homebrew Python
3.15.2. The root lockfile stayed unchanged.

| Check | Result |
| --- | --- |
| `flutter test --no-pub --concurrency=1 --reporter expanded` in `apps/meshchan_app` | 591 tests passed. |
| `dart test --concurrency=1 --reporter expanded` in `packages/meshcore_link` | 377 tests passed. |
| Owned Runtime, Device, Diagnostics, TCP, BLE scan, and BLE bridge process gates | All six passed, including independent SQLite reopen. |
| `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` | 19 groups passed. |
| `.agents/skills/macos-vm-gui-testing/scripts/check_tooling.py` with Homebrew Python | 11 tests passed. The optional helper-build test was skipped in this offline invocation. |
| `flutter analyze --no-pub --fatal-infos`, CI Dart format check, added relative Markdown link targets, and `git diff --check` | Passed. |
| `flutter build macos --no-pub --debug` and `flutter build macos --no-pub --release` | Both passed strict signature and product identity verification. |

Signed Debug and Release passed `ble-passive` and `ble-passive-quit` in UTM run
`20261205T120347Z-product-17517`. At 800 by 632, both showed Scan enabled and
Stop scan, Check device, and Cancel check disabled before selection. All passive
receipts recorded zero central and peripheral allocations. Both Save/Quit runs
observed resource release, worker exit, no pending requests, and no open
runtime receive ports. Independent read-only SQLite checks returned `ok`,
schema 1, and the expected draft. The guest executor exited with status zero.

| Mode | Signed App executable SHA-256 |
| --- | --- |
| Debug | `81cc4c3e380c96a46adf34466eb163d9e2ea2645cfa94d94210454ba82b72fe2` |
| Release | `3fc99e35964fd9999b24c3af430d3067d7f222e395d716271fef64c8299c8bf4` |

Logs and VM receipts are retained in `/private/tmp/meshchan-2c6-pr`.
The 146-entry `production-sources.sha256` manifest has SHA-256
`4979b96e7cd1b6947e9b8fc4a5bb01ea24835b68fb572c26533c5800c528324f`.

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
