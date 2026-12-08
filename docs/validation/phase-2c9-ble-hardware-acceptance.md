# Phase 2C.9 signed macOS App BLE hardware acceptance

**2C.9 is complete under the operator's December 7 waiver of first positive
Start verification.** The ordinary Release App found A, refused Device
Check and recorded Start by default, and quit during a native scan.
Independent SQLite reopen found zero recordings. A separately signed
engineering App then reached a ready BLE Session, completed both short RF
round trips, and released an active connection on Cancel and normal Quit.
The first positive ordinary Start and its production evidence source
remain unverified. Pairing, the ordinary connected workflows, and full
directional capacity retain their individual dispositions below.
[Host receipt](phase-2c9-ble-host-receipt.json) ·
[Engineering receipt](phase-2c9-ble-engineering-link-receipt.json) ·
[Acceptance matrix](#acceptance-matrix) · [2C.10 handoff](#handoff-to-2c10)

## Source, build, and targets

GitHub reports [PR #77](https://github.com/007pig/meshchan/pull/77) merged
at 23:11:32 UTC on December 5. Its final head was
`2ccdf253bf5fe986e24bd9b6551238f2b420e78c`. Both parents matched the
expected base and head. The merge tree matched the PR head, and the remote
`master` tip matched the merge commit
`3639c4429d26a4bbec9477d364f4bb86df4f2087`. The branch
`codex/phase-2c9-ble-hardware-acceptance` started there with a clean worktree.
The source input receipt is the recursive Git tree inventory, which binds
each tracked object and mode, including symlinks. The workspace lockfile
matched byte for byte before and after resolution.

| Field | Verified value |
| --- | --- |
| Build and normal entry point | Fresh `flutter build macos --no-pub --release`, from the App directory, with the ordinary `lib/main.dart`. The built bundle was `apps/meshchan_app/build/macos/Build/Products/Release/Meshchan.app`. |
| Version and identity | `org.meshchan.meshchan`, product `0.1.0-rc.1`, macOS short version `0.1.0`, build `10`. |
| Signature | Ad hoc, no TeamIdentifier, actual entitlements dictionary empty. Strict deep signature verification passed for arm64 and x86_64. The Bluetooth purpose string reads “Meshchan uses Bluetooth to find nearby MeshCore Companion devices and connect to the device you select.” |
| Runtime and SDK | arm64 host, macOS 27.2.1 (26B131), Xcode 27.2 (27B52), Flutter 3.50.0 stable (`ab2912035e`), bundled Dart 3.14.0, Python 3.15.2 via `/opt/homebrew/bin/python3`. |
| Recursive Git tree inventory SHA-256 | `66108c0a485dede45bb25eb0f60cd4613358afb757f3d994afa73a58498b86a4` |
| Root lockfile SHA-256 | `95be15849240b38cd2ebcd7611e432e8ba8c3c8d5a92968b3532848439d2b286` |
| Native executable SHA-256 | `6eb4214df3bbb8b92424662bd85f97e9b7725d532773ec712fc5432d21e82399` |
| Dart AOT framework SHA-256 | `1db0fae390f1454e2cf6697909bee4f50286197d48378dbe663e13b426069a9b` |

The operator selected the previous 2C.4 A and B endpoints for this batch.
A's product scan found the matching advertisement. The Heltec V4.3 OLED
board and stock v1.19 BLE variant retain the operator-reported provenance
from 2C.4. In the follow-up, the operator identified the exact public
installer asset and reported that A's TCP interface was enabled. The
download matched the standalone v1.19.0 candidate digest below. The
installed-image digest and bond state remain unobserved. B is the previous
openHop deployment. B did not participate in the December 6 ordinary App
controls. The December 7 engineering batch freshly verified slots A 1 and
B 3, equal returned channel keys, radio settings, zero-hop Direct in both
directions, and the two B transmit radios.
[2C.4 target history](phase-2c4-ble-gatt-transport.md#stock-v119-host-observations-on-december-4-2026)
· [openHop acceptance](../openhop-acceptance.md)

Public asset metadata was checked against both release tags. These are
published candidates. The original plan specified the official v1.18.0
Bluetooth image. The later operator report identified v1.19 OLED BLE.

| Official OLED BLE release | Standalone binary SHA-256 | Merged binary SHA-256 |
| --- | --- | --- |
| [Companion v1.18.0](https://github.com/meshcore-dev/MeshCore/releases/tag/companion-v1.18.0) | `a560ef1e28a5bcb075aa2b1be74f9a1431f378c835aa1d78433075b74c6c8819` | `a06596725844249bf7398f17a91ae0c9780db61b5479d519cfcf20f2c50396cc` |
| [Companion v1.19.0](https://github.com/meshcore-dev/MeshCore/releases/tag/companion-v1.19.0) | `271faa8fafc075193054697aa982db2592937ec3d4f9c4194bd44aa9e3643c8a` | `3f2287aa5001b2acf01f7e33e8042920dd8310172c40521747448cc75bd55aa1` |

## Reproduce the host controls

Use the recorded source and toolchain. The root `build` symlink on this
host resolves to `/Volumes/G1/BuildArtifacts/meshchan/build`. The App's
Flutter build uses its own `apps/meshchan_app/build` directory. Run the
build commands below from the repository root.

```sh
set -e
export PATH=/opt/homebrew/share/flutter/bin:/usr/bin:/bin:/opt/homebrew/bin
flutter_bin=/opt/homebrew/share/flutter/bin/flutter
dart_bin=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
python_bin=/opt/homebrew/bin/python3

"$flutter_bin" pub get --enforce-lockfile
"$flutter_bin" analyze --no-pub --fatal-infos
"$dart_bin" apps/meshchan_app/tool/ble_capacity/plan.dart dry-run
"$dart_bin" run apps/meshctl/tool/openhop_peer.dart --help
(cd apps/meshchan_app && "$flutter_bin" build macos --no-pub --release)

app="$PWD/apps/meshchan_app/build/macos/Build/Products/Release/Meshchan.app"
codesign --verify --deep --strict --all-architectures "$app"
codesign --display --entitlements - "$app"
"$python_bin" tool/check_product_version.py \
  --expected-version 0.1.0-rc.1 --app-build 10 --app "$app"
shasum -a 256 "$app/Contents/MacOS/Meshchan" \
  "$app/Contents/Frameworks/App.framework/Versions/A/App"
```

Use an owned, canonical, absolute data directory for each process. Before
launch, confirm the absence of another Meshchan instance and prepare a
fresh evidence directory.

```sh
umask 077
evidence=$(mktemp -d /private/tmp/meshchan-2c9.XXXXXXXX)
mkdir "$evidence/data"
```

For **START-DENIED-01**, seed the saved Responder preset in that empty data
directory before launching the App. Use the retained `seed-negative.dart`
from the host evidence archive. Run the copy from the Core workspace member
with the Dart SDK and PATH above so Dart resolves the workspace packages
and builds the SQLite native asset. The seed receipt supplies the preset ID
and records zero prior runs.

```sh
(
  set -e
  seed_dir=$(mktemp -d "$PWD/packages/meshchan_core/.meshchan-2c9-seed.XXXXXXXX")
  trap 'rm -f "$seed_dir/seed-negative.dart"; rmdir "$seed_dir"' EXIT
  cp "$PWD/build/phase-2c9-ble-host-20261206/seed-negative.dart" "$seed_dir/"
  cd packages/meshchan_core
  "$dart_bin" run "$seed_dir/seed-negative.dart" "$evidence/data" > "$evidence/seed.json"
)
```

Launch the ordinary product UI through Launch Services and capture stdout
and stderr.

```sh
open -n -W -a "$app" --stdout "$evidence/app.stdout" \
  --stderr "$evidence/app.stderr" --args "--data-dir=$evidence/data" \
  --meshchan-ble-passive-check
```

Record the exact PID and executable/arguments from a separate terminal.
The passive flag publishes allocation snapshots and uses the ordinary
worker. Use separate launches and separate owned state for each group.

1. **PASSIVE-01.** Launch to Storage ready, navigate to Device, switch to
   BLE, leave Scan untouched, and use normal Quit. Inspect the `registered`,
   `offlineReady`, and `beforeQuit` receipts for zero central and peripheral
   allocations. Record clock verification and the normal shutdown receipt.
2. **SCAN-01 and CHECK-DENIED-01.** For the BLE-01 first-prompt case,
   establish and record that macOS has no prior Bluetooth decision for the
   exact signed bundle before Scan. Use a clean macOS test context or an
   operator-authorized reset of this App's Bluetooth consent. A fresh
   `--data-dir` isolates App storage only. Start Scan after authorizing
   observation of A. Correlate the first request, system prompt, and grant
   with the App's identity. Preserve the grant in the same macOS context
   for the relaunch control. If the run starts with an existing grant,
   record discovery and warm authorization separately from first-prompt
   coverage.

   Wait for the bounded timeout and select A's matching row.
   Click **Check device** once. Confirm the command-path refusal
   and absence of an accepted operation in the UI. Correlate any native
   and worker counter deltas to the attempted Check. Scan can already own
   a central manager.
3. **SCAN-STOP-01 and SCAN-QUIT-01.** Start a fresh scan while A is selected.
   The former selection clears. Click **Stop scan** while scanning, compare
   the settled list, and correlate the native stop. Start once more, confirm
   the page visibly says scanning, and use normal Quit before the deadline.
4. **START-DENIED-01.** Launch with the seeded owned directory. The saved
   Responder preset used send and receive slot 1, zero-hop Direct,
   distinct nonzero test IDs, request/initialization/task
   budgets of 2/4/8 seconds, a two-second listen window, 16 entries, and at
   most one response if admitted. It serves only as a syntactically valid
   negative control. On **Diagnostics**, open the operation selector
   (initially **PING**) and choose **Finite Responder**. Use
   **Refresh preset choices**, select **2C.9 denial control**, and click
   **Preview parameters**. After a successful preview, scan again, clear
   and reselect A, then choose **Start and record** once. Confirm
   `commandPathUnverified` and an empty History page. No peer process
   participates.
5. After Quit, require `meshchan.shutdown.1d3` with resources released,
   worker exited, owner released, and zero pending requests/receive ports.
   Check that the exact PID is gone, then run the read-only SQLite check
   below from a different process.

   ```sh
   sqlite3 -readonly -json "$evidence/data/meshchan.sqlite" \
     'SELECT (SELECT quick_check FROM pragma_quick_check) AS quick_check,
             (SELECT count(*) FROM stored_runs) AS stored_runs,
             (SELECT count(*) FROM stored_drafts) AS stored_drafts;'
   ```

For TCC, correlate `kTCCServiceBluetoothAlways` in `tccd` with the exact
App PID, bundle ID and executable path. For scan timing, correlate
`bluetoothd` start/stop events on the same per-scan App session. Preserve
raw logs privately and publish the time, operation, and target alias.
With the passive flag a pre-Quit snapshot after a scan reports
`passed:false` because its zero-allocation predicate is specific to a
passive run. The individual counters remain useful.

## Acceptance matrix

The ordinary App rows use the Release bundle above. Times are UTC.
The [structured receipt](phase-2c9-ble-host-receipt.json) provides the scan
and process timings, shutdown fields, and evidence references. The
[engineering follow-up](#december-7-engineering-link-and-lifecycle) supplies
the connected root and RF evidence referenced below.

| Row / case | Disposition | Observation or dependency |
| --- | --- | --- |
| BLE-01 · PASSIVE-01 | PASS | Storage ready, Device, and BLE navigation preceded normal Quit. All three snapshots showed 0 central and 0 peripheral allocations. The OS later attributed the Bluetooth request from explicit Scan to this bundle and executable. |
| BLE-01 · SCAN-01 permission | PASS | First observed Bluetooth TCC request at 06:14:44.131, prompting at 06:14:44.147, followed by authorization allowed and creation of a bundle-ID entry. The prompt click/operator was outside the App accessibility capture. The fresh process later used the stored consent. This establishes TCC for this executable and Launch Services launch. |
| BLE-01 · denied, off, deliberately absent | NOT RUN | The adapter was powered on and permission was allowed after the prompt. The empty list followed a brief manual Stop with A's availability unknown during that window. |
| BLE-02 · SCAN-01 timeout/discovery | PASS for observed discovery and cutoff | One matching row appeared at freeze. The stop occurred about 10.04 seconds after UI Scan, including authorization. The subsequent warm scan stopped after about 10.04 seconds from UI Scan. The native scan requested duplicates, and the UI retained one matching row. Delivery of repeated callbacks for A and saturation at 64 entries were unobserved on the host. The budget and cap are fixed in the [discovery owner](../../apps/meshchan_app/lib/ble/ble_discovery.dart). |
| BLE-02 · SCAN-STOP-01 and reselection | PASS | New Scan cleared the old selection immediately. Explicit Stop reached `bluetoothd`, the result was empty, and Scan became available again. Fresh process started with no selected device. Its completed scan supported selection, clear, and explicit reselection of A. |
| BLE-02 / BLE-09 · CHECK-DENIED-01 and START-DENIED-01 | PASS for refusal and empty storage, partial for dispatch observations | Check displayed the command-path refusal at 06:15:04.119. Start used a successful finite Responder preview and displayed `commandPathUnverified` on the view refreshed after the 06:19:18.759 click. The latter run had zero persisted rows in any recording state and one surviving preset after exit. The App supplied manager totals and the system log supplied scan events. Live per-Start factory, Open, and native connect counts remain unverified. The software fixture independently checked zero native calls after Scan and an absent attempt. |
| BLE-03 · first pairing, bond reuse, denial/cancel/authentication | NOT RUN | The engineering connection reached GATT on the existing system state. Initial bond state and pairing transitions were unobserved, and the ordinary App TCC prompt was privacy consent. |
| BLE-04 · finite Check and GATT/Session readiness | ENGINEERING PASS · ordinary Check BLOCKED | CoreBluetooth reached the NUS write-with-response and TX Notify path. Complete DEVICE_INFO and SELF_INFO reached Link, and the root released. Ordinary Device Check still refuses without evidence. |
| BLE-05 · A Ping / B Pong | ENGINEERING PASS · ordinary recorded run BLOCKED | Exact short Ping and Pong at opposite peers, both local writes and Companion OKs, and application RTT of 2.190 s. No ordinary recorded run ID. |
| BLE-06 · B Ping / A Responder | ENGINEERING PASS · ordinary recorded run BLOCKED | A's initial inbox read settled before B's Ping. Both peers matched the exact request and reply, and B measured 3.072 s. No ordinary recorded run ID. |
| BLE-07 · complete outbound 173/174/176 | NOT RUN in this batch | Short zero-hop RF proved 55-byte writes only. A long-frame test needs a separate fixture and authorization, exact independent tail verification, and ordinary admission for the product-path claim. Historical signing and software oversize/pre-write guards remain available. |
| BLE-07 · short inbound, 173, 174 | ENGINEERING PASS at 59 bytes · full retest NOT RUN | The engineering Session validated the full 59-byte received frames. The 130-byte and 131-byte content cases remain prepared offline. Historical stock 174-to-173 truncation remains a FAIL in 2C.4. Ordinary worker capacity remains unverified. |
| BLE-08 · active Cancel and remote disconnect | ENGINEERING PASS for receive-stage Cancel · other phases NOT RUN | Cancel after A's initial inbox read stopped the live receiver and released BLE with zero sends. Connect-, subscribe-, and write-stage Cancel, remote disconnect, and ordinary connected Cancel remain unverified. |
| BLE-09 · no evidence after restart | PASS for observed default refusal | The second process had a fresh runtime and empty selection, scanned and selected A again, and refused recorded Start. The software regression covers stale evidence reuse and scoped first-write expiry. |
| BLE-09 · A-PENDING-01 and A-MIRROR-01 reset controls | NOT RUN · skipped at operator request | Independent boot capture is unavailable for this batch. The prepared controls remain offline. [Skip disposition](#operator-disposition-for-the-reset-controls) |
| BLE-09 · first positive Start, same-process follow-on, post-Quit and mixed-interface admission | FIRST POSITIVE START WAIVED FOR STEP COMPLETION · product support unverified | The production path still requires the scoped procedure and evidence source below. The reset controls and the remaining ordinary connected variants were not run. |
| BLE-10 · controlled deadline, callback, and worker-loss exceptions | Software evidence | Use the [2C.8 lifecycle record](phase-2c8-ble-lifecycle.md). The focused software cases also ran against the current source. |
| BLE-11 · Scan Quit and closed SQLite | PASS | Normal Quit while native Scan was still active. The OS logged the scan stop at 06:16:48.793. Shutdown reported release, worker exit, no outstanding requests/receive ports, and the exact PID was absent. Independent SQLite open gave `quick_check=ok`, zero runs, zero drafts. A prior incomplete parameter preview left `invalid_input` as the last App request error. |
| BLE-11 · Prepare / dirty-draft decision during live work | NOT RUN | The refusal settled before an observable Prepare-Quit window. The physical dirty-draft Continue/Save/Discard cases were unobserved. |
| BLE-11 · connected/active diagnostic Quit | ENGINEERING PASS in active receive · ordinary recorded Quit BLOCKED | A completed a task-owned inbox read before normal Quit. The task canceled, BLE released, and the exact App PID was absent. The engineering build has no recording to reopen. |
| BLE-12 · physical History, redacted export, exact-run reopen | BLOCKED | Zero rows independently confirmed the refusal. No real run IDs exist for History read, v1 redaction, export, or post-Quit comparison. Software and historical USB/TCP/offline coverage retain their own receipts. |

## First-Start decision

The production controller spawns `runtimeWorkerEntry`, which constructs
`WorkerDispatcher` without `bleEvidence`. An explicit BLE selection can
authorize root preflight metadata. The worker asks the command-path ledger
for evidence during Prepare and again at Commit. In a fresh runtime the
ledger has no verified path, so the first Start retires in Prepare before
the Session, recording registration, factory invocation, and Open dispatch
in the source path.
[Worker](../../apps/meshchan_app/lib/runtime/worker.dart) ·
[Prepare and Commit](../../apps/meshchan_app/lib/runtime/ble_start_admission.dart) ·
[Contract](../protocol/ble-transport.md#deadlines-and-lifecycle)

The official v1.19 OLED BLE configuration builds BLE and optional Wi-Fi,
with USB Companion command registration under a separate build flag.
BLE can accept a phone client and the Wi-Fi command interface
starts if enabled and configured. The shared upstream dispatcher polls
enabled interfaces for commands and attempts to mirror writes to each
enabled interface. Current connected TCP and BLE clients on A have not
been independently inventoried.
[OLED BLE build flags](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/variants/heltec_v4/platformio.ini#L202-L233) ·
[Interface registration](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/main.cpp#L212-L271) ·
[Shared dispatcher](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/MultiSerialInterface.h#L145-L199)

### Stock v1.19 observation limits

The source audit used the reported OLED BLE installer
`heltec_v4_companion_radio_ble-v1.19.0-a292187.bin`, pinned source
`a2921870ce519bc05db29e1a8aa6d717ba19624c`, and the retained 2C.9
host receipts. The 1,705,264-byte installer download matched the release
SHA-256. Current TCP enablement is operator-reported. The audit used no
live Companion commands, resets, configuration changes, inbox reads, or
RF. The Mac route and neighbor table showed an on-link path to the
operator-supplied address. That cached metadata leaves the live listener
and other clients unverified. A TCP handshake to test availability could
replace a live client. The source findings define the observation limits
below.

| Candidate observation | Scope and limitation |
| --- | --- |
| BLE disconnect or resumed advertising | The disconnect callback sets a connection flag and schedules advertising. The polling loop can service a queued notification or return a queued RX command before it reaches the branch that clears local BLE buffers. The dispatcher can then execute that command. Local BLE buffer clearing leaves the shared handler and alternate interface state outside the observation. |
| TCP disconnect or new connection | The client replacement path resets the receive header. It leaves the transmit queue intact and services queued output once the active client is connected. With A's TCP enabled, the firmware permits an earlier mirrored response to be delivered to a replacement TCP client. This is a source finding. Whether a retained response existed on A during the host run is unknown. |
| `GET_STATS CORE`, `hasPendingWork()`, or an empty-looking display | Core stats report the mesh packet manager's outbound count. The internal pending-work predicate adds a deferred contacts save. They omit the BLE RX/TX queues, TCP reply queue and active contact iterator. The iterator can generate later replies without taking a new command. |
| A successful query, `SYNC_NEXT`, or GATT TX Read | `DEVICE_INFO` and `SELF_INFO` are ordinary shared-path replies. `SYNC_NEXT` consumes the application inbox. TX Read returns the characteristic value, leaving queue state and command disposition unobserved. |
| Stock USB console | The official board config enables native USB CDC, and the OLED BLE build emits BLE debug logs through `Serial`. They can corroborate disconnect handling and lengths/opcodes for some dequeued RX/TX frames. Successful RX enqueue, handler completion, reply identity and TCP queue depth have no complete record in those logs. BLE pairing debug output may contain the pairing code. Keep the capture private and retain only allowed fields. |

[BLE queue and disconnect ordering](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp#L100-L136) ·
[BLE polling and buffer clear](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp#L194-L245) ·
[TCP client replacement and queue](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/wifi/SerialWifiInterface.cpp#L55-L99) ·
[Core stats](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L1905-L1918) ·
[Handler, iterator and pending-work predicate](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L2567-L2618) ·
[Board USB configuration](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/boards/heltec_v4.json#L1-L28)

### Minimum bench setup for a stock first-Start procedure

A verified ordinary board reset with enforced command-client exclusion
is a candidate. The pinned startup code creates empty BLE and TCP
transport queues and initializes the shared iterator, pending requests,
and in-memory inbox. Boot loads persistent identity, preferences, contacts,
and channels separately. This establishes the source initialization
behavior. Reset qualification still requires direct evidence on A about
the old command and mirror, the new boot, and the absence of re-entry
through other clients. An instant of zero connected clients leaves
exclusivity across App relaunch unproven.
[Shared state initialization](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L887-L898) ·
[BLE static queue](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.h#L54-L68) ·
[Wi-Fi constructor](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/wifi/SerialWifiInterface.h#L25-L45)

1. Use A's existing USB-C data cable and built-in debug console for the
   first capture attempt. Match the physical board and boot epoch before
   attributing any observation. Configure passive logging with no console
   commands or modem-control resets. If the built-in console loses the
   boot epoch, use a receive-only, 3.3 V-compatible UART monitor on the
   board's verified ROM log output, or an equivalent independent boot
   capture. An ESP32-S3 reset-reason/boot-mode line can establish the reset
   and boot mode. USB re-enumeration alone leaves the reset kind unknown.
   [ESP32-S3 console and buffering](https://docs.espressif.com/projects/esp-idf/en/stable/esp32s3/api-guides/usb-serial-jtag-console.html) ·
   [ESP32-S3 boot log](https://docs.espressif.com/projects/esptool/en/latest/esp32s3/advanced-topics/boot-mode-selection.html#boot-log)
2. Before the measured reset, arrange persistent network isolation for
   A's Companion TCP listener or authorize a temporary Wi-Fi disable
   followed by a normal boot applying that setting. Exclude phone and
   background BLE clients throughout. Keep B idle for the no-RF controls.
   The observed on-link route makes same-segment clients relevant to
   any network isolation. Enforce the control at the AP or VLAN boundary
   that covers those clients.
   For an isolated BLE qualification, enforce these restrictions before
   the measured boot and maintain them through App Quit, relaunch and
   the first native write. Mixed-use qualification requires separate
   evidence for each direction.
3. Use a bounded engineering client and an independent observer for two
   controls. Mark a benign getter with the firmware's reflected CLI
   prefix so old and new replies are distinguishable. Use a no-key getter
   such as `get wifi.enabled`. First prove a marked request is pending
   or executing before retirement. Then separately prove that a completed
   marked request has a copy queued for the other interface. Stock console
   lines lack the necessary identity and queue state. Use an independently
   decoded, target-scoped BLE trace and a passive capture of the exact
   TCP stream for egress, plus device-side evidence for pending execution
   and queued but unflushed replies. An approved read-only device trace
   must expose ingress, handler disposition, and relevant queue state.
   If a stock-image debugger is the only observer, it needs matching
   symbols. The public v1.19.0 release lists two matching binaries.
   An ELF or symbol map for the installed image has not been established.
   Any halt used to create a control must be labeled as
   engineering evidence and kept out of the ordinary timing claim.
   A separate instrumented reference board can help qualify observations
   but cannot certify A by itself.
   [Reflected prefix](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L1107-L1120) ·
   [Prefix and getter](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L2070-L2078) ·
   [Wi-Fi enabled getter](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L2197-L2208)
4. Ask the operator to perform a normal hardware reset only after
   capture, known positive controls, and isolation are in place. The
   operator must also approve loss of any volatile unread inbox entries
   from the reset. The proof needs the exact boot boundary, observable
   settlement or invalidation of the old work and its mirror, and a fresh marked
   response on the intended path. A stale marker at the replacement
   destination fails the procedure. A silent trace without an affirmative
   pending or mirror control leaves the corresponding claim unverified.
5. Once the procedure passes, provide its captured receipt to the
   ordinary worker with runtime, target, path, purpose, real observation
   time, and expiration valid through the first native write. A
   destination-only isolation proof leaves source-path holds in place.
   Rebuild and sign the ordinary App. Repeat default denial with evidence
   absent, then run the first positive **Check device** in a fresh launch
   with evidence for that Check.
6. After normal Quit and confirmed release, launch the same signed App
   again for the first positive **Start and record**. Use a fresh owned
   data directory, a separately authorized finite preset and a fresh Scan
   and selection. Repeat the qualified observation for this launch and
   supply evidence for the new runtime, target and path through the first
   native write. Use the recorded diagnostic's own Prepare and Commit
   scope. Verify Session initialization, terminal task result, confirmed
   release and final save. Read the resulting run by ID in History, then
   verify the same saved run and cleanup in an independent SQLite reopen
   after Quit.
   The proof paths and first positive recorded Start remain unverified for
   A under this batch's waiver.
   [Bridge scopes](../../apps/meshchan_app/lib/ble/ble_bridge_protocol.dart) ·
   [Recording and reopen evidence](phase-2c7-ble-recorded-diagnostics.md#headless-integration-and-sqlite-reopen)

The private follow-up archive is `build/phase-2c9-a-stock-audit-20261206`.
It retains the public asset, pinned supplemental source, and verified
asset and source hashes alongside the operator-supplied endpoint and
local route metadata.

### December 7 bench preparation

The host registry associated A's console with the Espressif USB
Serial/JTAG device. A separate enumerated serial device stayed outside
the bench. The operator approved temporary Wi-Fi disable and loss of
volatile unread entries from a deliberate reset, and agreed to exclude
other BLE clients. The reset remains an operator action after the
pre-reset control is positively observed.

The private bench contains two sets of distinct marked getter inputs,
a console projector, and a TCP filter tested against an offline packet
fixture. The console projector retained synthetic ROM boot and BLE
queue-related events and omitted pairing text. The TCP filter retained
both relevant directions and excluded unrelated ports and endpoints.
These checks qualify the prepared tools on software inputs. The Mac's
live BPF path still requires capture permission or an independent
capture point with equivalent coverage. A Linux capture process in an
isolated container observed both directions of a synthetic loopback
exchange with the container network disabled. Its coverage of a live
A-side TCP test connection remains unverified.

The exact v1.19.0 CI artifact, ID `15707004878`, contains two BIN files.
The standalone BIN matched the documented asset hash. Its build job
created an ELF during linking and uploaded the BIN outputs. Vendor
Apple Silicon OpenOCD and GDB archives matched the published SHA-256
digests and their offline version commands passed. OpenOCD then observed
both ESP32-S3 TAP IDs through A's built-in USB/JTAG interface with CPU
targets and debug network ports excluded. This scan observed the debug
chain.
[Stock build job](https://github.com/meshcore-dev/MeshCore/actions/runs/47077290689/job/144152205859)

Two offline builds used the pinned firmware source, PlatformIO 6.2.0,
and the 31 dependency versions recorded in the release build. The first
build embedded the container home directory in 25 package paths and
produced a different segment layout. Matching the CI path resolved the
layout discrepancy. The second build had identical executable segment
bytes and load addresses. Its 41 differing loaded data bytes were the
32-byte application descriptor ELF SHA-256 and nine bytes across build
date/time strings. Both image checksums and appended digests validated.
GDB resolved the command handler, BLE queues, and TCP transmit queue
symbols offline. This yields a layout-verified debugging candidate for
the public release.

After the operator excluded other BLE clients and approved a brief CPU
halt, the debugger read A's 176-byte application descriptor and four
64-byte executable samples at the shared command handler and BLE/TCP
queue routines. All five matched the official BIN byte for byte. The
capture executed a successful resume and shut down. The retrieved bytes
bind those observations to the expected stock image. Full installed
partition readback and live queue observation remain open.

OpenOCD reported reset status during the initial poll. Its source reads
and clears latched reset flags and retrieves the stored cause. This log
by itself leaves the timing of the flagged reset unverified. Automatic
approval denied a separate post-resume debug connection because its
initialization could repeat a stop or reset before the planned point.
The operator reported that the OLED stayed dark with no visible change.
That observation leaves both a fresh boot and post-resume execution
unverified. Both marked controls remain unarmed, and the bench issued no
operator reset cue.
[Xtensa reset-status polling](https://github.com/espressif/openocd-esp32/blob/v0.12.0-esp32-20260831/src/target/xtensa/xtensa.c#L2366-L2416) ·
[Reset-cause read and resume](https://github.com/espressif/openocd-esp32/blob/v0.12.0-esp32-20260831/src/target/espressif/esp_xtensa.c#L233-L278)

The private bench directory is `build/phase-2c9-a-reset-bench-20261207`.
Use its `runbook.md` for the two separate pre-reset observation gates.

### Continuous boot observation preflight

The operator confirmed the board's built-in USB-C is the only available
connection. The host still reported the same Espressif registry entry.
The native CDC and JTAG interfaces share the USB controller. Espressif
documents CDC line-state combinations that can reset the chip. This
preflight left the CDC port closed and its first-open and last-close
behavior on this Mac unverified. USB registry continuity alone leaves
the chip boot epoch unknown.

The private continuity bundle includes a bounded boot-log projector and
a one-initialization JTAG script. The projector passed synthetic split
boot-line, PIN redaction, input loss, and framing checks. The debugger
script's dry runs verified one resume after both an ordinary sample and
a failed read. An unverified post-resume state failed the dry run.
Its read list is limited to five field ranges confirmed against the
candidate ELF. The debugger script and boot capture remain unarmed on A.

Use an independent receive-only observation if the native CDC attach
and continuous coverage cannot be qualified. A 3.3 V-compatible UART
receiver or logic analyzer can monitor the verified board revision's
ROM log output and ground with the debugger USB cable left in place.
Verify that this board actually emits the 115200 baud ROM reset and
boot-mode output there. Preserve any observation gap. After that path
is ready, separately establish the marked pending and mirrored-reply
controls before issuing their respective reset cues.
[ESP32-S3 USB Serial/JTAG chapter](https://documentation.espressif.com/esp32-s3_technical_reference_manual_en.pdf#page=1248) ·
[Reset and boot-mode logs](https://docs.espressif.com/projects/esptool/en/latest/esp32s3/advanced-topics/boot-mode-selection.html#boot-log)

The prepared scripts and dry-run receipts are under
`build/phase-2c9-a-continuity-20261207`.

### Operator disposition for the reset controls

On December 7, 2026, the operator asked to skip the A-side reset
qualification for this batch because a separate receive-only observer
was unavailable in the near term. Record both `A-PENDING-01` and
`A-MIRROR-01` as `NOT RUN`. The two marked commands remained offline,
and no planned board reset was invoked. Retain the stock image
comparison, USB/JTAG observations, and offline capture dry runs as
preparation evidence. A future run can reopen the controls when it
has qualified continuous boot observation and an independent path
for observing the marked pending command and retained reply.

## December 7 engineering link and lifecycle

The operator approved a maximum of one Ping and one Pong submission per
endpoint, zero retries, both B modem outputs, and exclusive inbox access.
The operator waived the first positive ordinary Start for this step
because independent A boot observation was unavailable. The engineering
tools used a separate bundle and task-owned directories. A connected
from the host through the production root GATT and Darwin transport to
the Heltec V4.3 OLED stock v1.19.0 BLE Companion. A separate Dart process
connected over the selected direct TCP link to B, whose two modems were
the independent RF endpoint. The ordinary worker, recording pipeline,
and database did not participate. [Engineering receipt](phase-2c9-ble-engineering-link-receipt.json)

The first zero-send audit initialized A, read its slot 1 and released the
BLE owner. Opening direct TCP to B from the audit App failed. A bare
host TCP handshake reached the same endpoint. A second audit used a
one-shot loopback relay to the same B endpoint, initialized both
Companions at protocol version 14, and confirmed equal 16-byte readback
keys for A slot 1 and B slot 3. Both owners settled. The audits issued no
inbox reads, configuration writes or application sends. The cause of
the direct App-side TCP open failure remains unverified. The RF peer
process used direct TCP independently of the relay.

Both Companions reported 869.618 MHz, 62.5 kHz bandwidth, SF8 and CR8 in
each RF case. Management readback confirmed matching settings and
connected `local` and `link` B modems, with `origin_tx=all` and
`repeat_on_ingress=true`. Both sides used a zero-hop Direct route.
Each case used fresh test IDs, a fresh nonce and 16 bytes of random
content. The receiver finished its initial task-owned inbox read before
the initiator dispatched. Each sender submitted one 55-byte Companion
command, completed the write and observed Companion OK. Each receiver
validated a complete 59-byte datagram with the expected slot, request
ID, endpoint IDs, nonce and content.

| Case | Receiver ready (UTC) | Ping dispatch (UTC) | Exact Pong received (UTC) | Application RTT | Result |
| --- | --- | --- | --- | --- | --- |
| A Ping → B Pong | 13:52:20.559404 | 13:53:04.826391 | 13:53:06.925922 | 2.190 s at A | PASS |
| B Ping → A Pong | 13:53:59.458221 | 13:53:59.559887 | 13:54:02.627921 | 3.072 s at B | PASS |

Both Link sessions cleaned up in each case. The A engineering App used
normal Quit after each round trip, and both independent B processes
exited with status 0. Encrypted-payload matching in the openHop archive
correlated all four datagrams to the fresh cases. For B's Pong and B's
Ping, the matching transmitted row recorded both `local` and `link`.
This establishes archive-attributed B egress. Exact physical frame counts
were unmeasured.

Two later A-only launches used distinct receiver fixtures with no B
process. In each launch, the task completed its first inbox read before
either explicit **Cancel** or normal **Quit**. It terminated as
`canceled` in the receiving stage, with successful cleanup and BLE
owner settlement. The OS confirmed each exact App PID absent after
Quit. Both controls made zero application submissions. Connect-stage
Cancel, remote disconnect and ordinary App connected shutdown still
lack physical evidence.

### Reproduce the engineering cases

The [structured receipt](phase-2c9-ble-engineering-link-receipt.json)
binds the signed bundle to its source and transport hashes. Private
evidence is under `build/phase-2c9-ble-link-20261207` on this Mac.
The manifest covers 111 regular files and passed an independent
`shasum -c SHA256SUMS`. Strict signature verification passed for the
retained engineering bundle. The archive includes the staged entrypoint,
shared engineering fixture, independent peer source, signed build,
both audit receipts, radio and endpoint receipts, process results,
the redacted packet correlation, and the receipt-generation script.

1. Use the source base and Python/Dart versions in the receipt. Verify
   the signed engineering bundle and manifest. To rebuild, copy the
   archived `build-link.py` and `link.dart` to a new private work
   directory and run the archived builder from the repository root.
   The builder replaces the stock audit entrypoint in the staged source
   with the RF trial while retaining the engineering bundle name and ID.
   The ordinary App entrypoint is outside that build.
2. Before RF, use the separate
   [stock channel audit build and private configuration](../../apps/meshchan_app/tool/ble_capacity/stock-channel-audit.md#prepare-a-private-run)
   to compare A slot 1 and B slot 3. Use `build.py --channel-audit` in
   its own build directory. Follow the audit runbook for current operator
   authorization, independently established prior command and reply
   settlement, exclusive command interfaces, and an identified B endpoint
   on a protected TCP path. Verify that the audit receipt confirms equal
   returned keys and both owners settled. The December 7 one-shot relay
   and missing first-Start proof are specific to the recorded engineering
   run.
3. Before each RF case, confirm current authorization, exclusive interfaces
   and inboxes, a finite RF budget covering the fixture and physical egress,
   and B's modem state and radio settings. To generate fresh stimuli, copy
   the retained `prepare.py` into a new mode `0700` work directory.
   Create a new `audit/config.json` there as a mode `0600` file using the
   stock audit configuration as a template. Fill it with the current
   authorization, target identification, isolation, prior command and reply
   disposition, and protected peer transport evidence. Set `bHost` and
   `bPort` to the verified direct B peer endpoint for the RF process.
   The one-shot relay endpoint belongs to the separate audit run.
   Run `"$python_bin" "$rf_work/prepare.py"` with `rf_work` set to this
   directory. The script creates `a-ping` and `b-ping`, each with
   `config.json` and `trial.json`. It copies the current input fields
   and substitutes fixed authorization and transport descriptions.
   Replace those two descriptions in each generated `config.json` with
   the actual current evidence. Before launch, check that each case has
   the current isolation and prior-command evidence, that its role is
   correct, and that both generated files specify the same verified direct
   B endpoint.
4. Use a fresh A engineering App process for each case. Pass
   `--config <absolute-case-dir>/config.json` through Launch Services.
   Run the retained `b.dart` using the repository's Dart package
   configuration and the matching `trial.json`. In the first case,
   B listens first. In the reverse case, B gates its send on A's
   initial read. Select the reviewed A advertisement in the engineering
   window and compare both event streams, one-send markers and
   terminal receipts. Use normal Quit and independent process checks.
5. Correlate openHop archive records against the fresh payloads without
   exporting the channel key. The retained archive scripts show the
   management query and encrypted-payload comparison.

### Reproduce A-only Cancel and connected Quit

Use separate mode `0700` `cancel` and `connected-quit` directories and
fresh A engineering App launches. Follow the retained lifecycle
`config.json` files for the schema and fill in the current authorization
and A-side evidence. Keep B's peer process stopped throughout both cases.
Save both JSON files as mode `0600`. In each `trial.json`, set `aPings: false`,
two distinct nonzero uint32 IDs in `aId` and `bId`, and fresh 16-byte
values encoded in Base64 as `nonce` and `content`. The bundle selects
A as Responder in these directories. The archived `prepare.py` generates
the RF pair of cases.

Record A's exact App PID and wait for `receiver_initial_read_complete`
in `A.events.jsonl`. In the first case, click **Cancel** while the receiver
is active, observe settlement, and use normal Quit. In the second, use
normal Quit while the receiver is active. Check from a separate process
that the recorded PID exited in each case.

Expect `audit.status: FAIL` in `engineering-link-receipt.json` and
`success: false` in the terminal event. Those fields describe the
harness's RF-role result, which requires a completed task and a confirmed
send. For either lifecycle case, require the initial read followed by a
terminal event with `reason: canceled`, `stage: receiving`,
`sendAttempted: false`, and `cleanup: succeeded`. Require no
`A.send-owned` marker, `bluetoothOwnerSettled: true` in the engineering
receipt, and exact-PID exit after Quit. The
[structured receipt](phase-2c9-ble-engineering-link-receipt.json) uses
these lifecycle criteria for its PASS verdicts.

## Capacity and RF reproduction

For an ordinary Release retest, qualify admission first. Privately verify
the B endpoint, radio, independent observer, channel-key equality, air
settings, both routes, sole inbox ownership, ready signal, time window,
and physical RF budget.
The initial candidate batch is one A Ping with one B reply and one B Ping
with one A reply, each with a finite receiver ready first, and zero retries.
Capacity cases have separate budgets. Count application submissions,
Companion OK and independent peer observations separately. Record the
actual egress attribution. The December 6 ordinary Release run exercised
discovery and default refusal. It ran no RF cases. The
[December 7 engineering batch](#december-7-engineering-link-and-lifecycle)
completed both short round trips.

Use fresh case IDs, distinct nonzero test IDs, the initiating runtime's
fresh 16-byte nonce, and independently matched content. For B-initiated
cases the private sheet includes offline nonce and content fixtures. A's
normal diagnostic runtime generates its own nonce. Inspect the full
Companion inner length. A 34-byte diagnostic header plus 130/131 bytes of
content produces 173/174 bytes inbound including the 9-byte framing header.
Outbound is 5 plus actual path bytes plus application payload. Only if the
agreed path actually contains six bytes do 128/129/131-byte content cases
produce 173/174/176-byte writes. Validate the full outbound content and
tail at firmware ingress or an independent equivalent boundary. Use the
min of 176, the current with-response maximum, and any smaller qualified
limit before I/O. For inbound, match the exact fresh RF content, the
message-waiting/SYNC_NEXT flow, native notification, root, worker and
Session observations. The prepared short diagnostic has a 55-byte inbound
frame. The historical 33-byte raw control is a distinct case.
[Framing contract](../protocol/channel-datagrams.md) ·
[BLE capacity contract](../protocol/ble-transport.md#complete-frame-capacity)

2C.4 measured outbound 173/174/176-byte exact content using an engineering
signing command. It measured complete inbound 33/173 and an inbound
174-byte frame truncated to 173 at ATT MTU 176. The missing last byte and
Session format rejection are retained as a failed 2C.4 measurement. The
174-byte TX Read remains unverified. The December 6 ordinary Release run
produced no GATT length, MTU, first-write, or exact content measurement.
The December 7 engineering round trips measured 55-byte writes and 59-byte
received frames. Any future 164-byte application payload support statement
requires enforcement across all applicable senders.
[2C.4 capacity disposition](phase-2c4-ble-gatt-transport.md#acceptance-disposition)

## Software controls and retained evidence

Locked resolution, strict workspace analysis, capacity dry-run, peer
help, ordinary Release build, strict signature check, and product-version
check passed. The first sandboxed Flutter invocation stopped at a write
denial for the installed SDK cache stamp. The verified build subsequently
ran with access to the existing SDK cache. The build-input inventory used
the Git tree because the tracked skills symlink targets a directory.

The focused admission, ledger, Device Check, recorded process, and GATT
Flutter suite passed 228 tests. The standalone recorded BLE process driver
passed, including synthetic default denial, independent normal reopen, and
interrupted-worker recovery. Run the commands below from the repository
root with the toolchain PATH above to repeat those controls.

```sh
(cd apps/meshchan_app && "$flutter_bin" test --no-pub --concurrency=1 \
  --reporter expanded test/ble/ble_start_admission_test.dart \
  test/ble/ble_command_path_test.dart test/ble/ble_device_check_runtime_test.dart \
  test/ble/ble_recorded_process_test.dart test/ble/ble_gatt_transport_test.dart)
"$python_bin" apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$flutter_bin" --dart "$dart_bin" \
  --evidence-root "$evidence/software-recorded-process"
```

Private evidence is under `build/phase-2c9-ble-host-20261206` on this
maintainer's Mac. It contains the private plan and test vectors, exact
bundle copy, source tree and toolchain receipts, case-indexed host
observations and exact PID records, original App and system logs, owned
SQLite results, and software logs. All 170 retained regular files matched
`SHA256SUMS` (manifest SHA-256
`3d829647e512abde77d2f861464dd3abfd24658279c5b08e3ffb44fa6d3c66bb`).
Strict signature verification passed for the archived App bundle. The
[public JSON](phase-2c9-ble-host-receipt.json) includes the case-aligned
projection and omits the private device and network identifiers.

## Handoff to 2C.10

2C.10 can proceed under the documented first positive Start waiver. The
ordinary Release support statement covers passive startup, explicit
discovery and selection, default refusal, and normal Quit during Scan.
The exact engineering build and topology support short bidirectional
RF, ready root GATT/Link and receive-stage Cancel and Quit. Pairing,
ordinary connected Device Check and diagnostics, recorded RF History and
export, and ordinary connected Quit remain outside the support claim.
The historical capacity evidence remains attached to its specific
firmware and engineering build.

The smallest remaining prerequisite for a connected support claim is an
independent A-side observation of command settlement and stale-reply
exclusion, alongside external control of the enabled command producers.
The [operator-skipped reset controls](#operator-disposition-for-the-reset-controls)
leave that prerequisite open.
Then wire that scoped evidence to the ordinary worker. Repeat default
denial, positive Check and the separately admitted first recorded Start
after relaunch on the newly signed bundle.
[First-Start qualification](#minimum-bench-setup-for-a-stock-first-start-procedure)
For RF repeats, obtain a fresh B topology and physical egress budget.
Keep the 174-byte failed measurement in the release acceptance ledger and
carry the missing physical observations forward.
