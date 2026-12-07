# Phase 2C.4 root BLE GATT and full-frame transport

## Acceptance disposition

The root GATT implementation and software validation passed, including the
native tests and signed App passive VM checks. The **174-byte inbound
channel case failed** on the tested Heltec V4.3 with stock Companion v1.19.
[Software validation](#software-validation) ·
[Signed App builds and VM checks](#signed-app-builds-and-passive-vm-run)

| Capacity case | Stock v1.19 result |
| --- | --- |
| Outbound with response, 173, 174, and 176 bytes | Passed exact command-content verification using `SIGN_DATA`, including the final byte. |
| Inbound channel, 33 and 173 bytes | Passed exact single-notification delivery. |
| Inbound channel, 174 bytes | Failed. The notification arrived at 173 bytes at ATT MTU 176, and Session rejected the incomplete frame. |
| TX characteristic readback, 174 bytes | Unverified. The 64-byte control passed, and neither OpenHop diagnostic reached the probe. |

Full bidirectional capacity (BLE-07) remains open. The 173-byte inbound
measurement establishes the observed boundary on this configuration.
Enforcing that limit for an operational profile would also require a way
to constrain independent peers to payloads of at most 164 bytes.
[Inbound evidence](#stock-inbound-long-frame-retries) ·
[ATT MTU and TX readback](#negotiated-att-mtu-and-stock-tx-readback) ·
[Outbound verification](#stock-outbound-full-content-verification-with-sign_data) ·
[2C.5 handoff](#phase-2c5-handoff)

## Source baseline

Work started from a clean `master` at
`0826ccfd640a5b4a460953a21a1ffccd646bcb4d`, the merge of PR #72. The merge
includes the 2C.3 production discovery, scoped explicit selection, and
worker scan lease. Phase 2C.4 uses the locked Darwin derivative and the
existing Link transport and Session interfaces. The engineering capacity
runner uses an isolated root context with one Session and one inbox owner.
The normal App retains passive BLE startup and its existing USB/TCP
business entry points. [2C.3 record](phase-2c3-ble-discovery.md) ·
[BLE transport contract](../protocol/ble-transport.md)

The local host reports arm64 macOS 27.2.1 (26B131), Xcode 27.2 (27B52),
and Flutter 3.50.0 stable (`ab2912035e160d9cad6306df307576da6128ebdb`) at
`/opt/homebrew/share/flutter`, with bundled Dart 3.14.0. Project Python is
`/opt/homebrew/bin/python3`, resolving to
`/opt/homebrew/opt/python@3.15/bin/python3.15` (3.15.2).

## Production root boundary

`BleDiscoveryOwner.bindOwnedHarness` creates a `BleOwnedConnectionScope`
for a root that owns both discovery and its Session. The scope creates a
single-use `BleGattTransport` from the exact selected `BleTarget`. The
current runtime, scan generation, target and cutoff are checked when the
transport acquires the root lease. The lease blocks scan and selection
mutations in the preparation and settlement windows when the backend
has no registered connection resources. Each connection has its own
increasing native generation. Successful close preserves a valid
selection. [Transport](../../apps/meshchan_app/lib/ble/ble_gatt_transport.dart) ·
[Discovery binding](../../apps/meshchan_app/lib/ble/ble_discovery.dart) ·
[Companion transport interface](../../packages/meshcore_link/lib/src/transport/companion_transport.dart)

The transport discovers and binds a unique NUS service and its exact RX
and TX characteristics, checks write-with-response and Notify support,
and confirms the bound TX is notifying. It receives TX data through
notifications. Successful values received during enable count toward the
same 16-frame allowance as pending delivery. Completion of GATT open
precedes frame delivery. Each frame has independently owned bytes and
travels as one GATT value with an inner length of 1–176 bytes. The current
write-with-response maximum and any smaller configured send bound apply
to outbound frames. One logical write can be pending. Operation IDs
correlate native submission and local completion, while Session owns
response matching, generic `DEVICE_QUERY` and `APP_START` initialization,
and command-specific decoding. The backend checks the native stream's
global sequence. The root checks attempt, peripheral, service and TX
provenance and preserves frame order when native control events
interleave. Ordinary connection failures preserve the map. A matching
affirmative mapping-loss fact or adapter invalidation clears it.
[Backend interface](../../apps/meshchan_app/lib/ble/ble_backend.dart) ·
[Session](../../packages/meshcore_link/lib/src/session/meshcore_session.dart)

Close stops ordinary I/O independently of in-progress operations or a
paused consumer. Generation-scoped cleanup is available while create is
pending. Intentional local teardown closes the stream, and an observed
remote disconnect reaches the consumer ahead of its derived write abort.
The cleanup path keeps control observation through a generation-scoped
native `released` terminal or an affirmative no-owner fence and backend
retirement. After 10 seconds,
`releaseObservation` can report `unknown` while `close()` stays pending
and the lease remains held. Local delivery, continuations, timers, and
observers must settle before the root lease is released. Scope retirement
closes the active connection and joins its close with the distinct
discovery settlement.

## Software validation

| Check | Command and result |
| --- | --- |
| Locked dependencies | `flutter pub get --enforce-lockfile` passed. The checkout lockfile stayed byte-identical. Running Flutter's installed SDK needed approval to update its cache outside the workspace. |
| Format and analysis | `dart format --output=none --set-exit-if-changed` passed on all 10 changed Dart files. Workspace `flutter analyze --no-pub --fatal-infos` passed. |
| Focused BLE suite | In `apps/meshchan_app`, `flutter test --no-pub --concurrency=1 --reporter expanded test/ble` passed 139 tests before the capacity tests were added and 147 on the delivery sources. The final count includes 67 new root cases and eight capacity cases. |
| Complete App suite | In `apps/meshchan_app`, `flutter test --no-pub --concurrency=1 --reporter expanded` passed 445 tests on the delivery sources. Earlier runs passed 437 before the capacity tests and 444 before the final clock regression. |
| Shared Link regression | In `packages/meshcore_link`, `dart test --concurrency=1 --reporter expanded` passed 345 tests with the bundled Dart SDK. |
| Native boundary | `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` passed all 10 Swift state and StandardMethodCodec groups. |
| Owned process gates | The runtime, Device, diagnostic, TCP, and BLE scan commands below passed serially with Flutter's bundled Dart and separate private evidence directories. |
| Offline capacity plan | Bundled Dart ran `apps/meshchan_app/tool/ble_capacity/plan.dart` with no arguments, `--help`, and `dry-run`. The two help outputs matched. The generated JSON fixture lengths passed the `jq` checks for 173, 174, and 176 outbound and 33, 173, and 174 inbound. |
| Capacity verifier and owner | In `apps/meshchan_app`, `flutter test --no-pub --concurrency=1 --reporter expanded test/ble/ble_capacity_tool_test.dart` passed 7 tests before the final clock regression. The final BLE suite passed all 8 capacity cases. They exercise the production link through injected native replies, real Session initialization and inbox ownership, close and receipt settlement, rejection of missing, mismatched and split independent evidence, and refusal to send `SYNC_NEXT` after the elapsed work cutoff. |
| Source and documentation | `git diff --check` passed. The validation record, release plan, and harness README passed whitespace, Markdown structure, and 42 local link and anchor checks. The recorded engineering hashes and both delivery plans match the delivery build report. |

```sh
dart=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
for gate in runtime device diagnostic tcp ble_scan; do
  /opt/homebrew/bin/python3 "apps/meshchan_app/tool/check_${gate}_process.py" \
    --dart "$dart" --evidence-root "$validation_dir/$gate"
done
```

The local evidence directory is
`/private/tmp/meshchan-2c4-validation.pcXxrC`. It includes the expanded
test logs, Swift group result, and owned process receipts. Shared
Link, Core, and CLI production code was unchanged.

### Pre-PR revalidation

The final sources passed locked dependency resolution, the workspace Dart
format check (279 files), and `flutter analyze --no-pub --fatal-infos`.
`flutter test --no-pub --concurrency=1 --reporter expanded` passed all 449
App tests. Link's `dart test --concurrency=1 --reporter expanded` passed
all 345 tests with Apple Clang first on the command-local PATH, as documented
in the developer guide. The initial Link invocation selected Homebrew
Clang and failed to link the system library during the serial build hook.
The native BLE script passed its 10 Swift groups. The runtime, Device,
diagnostic, TCP, and BLE scan process gates passed with owned fixtures and
local loopback only. The capacity planner produced identical default and
`--help` output. Its `dry-run` fixtures matched all six expected lengths.

The normal Debug and Release App signatures and the recorded hashes of
their executable and Dart artifacts matched the prior passive VM runs.
The production source manifest matched the final source inputs. The Release
product identity check passed for `0.1.0-rc.1`, build 10. The prior passive
VM receipts were retained for the same bundles, including the independent
SQLite reopens. The pre-PR run log directory is
`/private/tmp/meshchan-2c4-pr.C0Aqey`.

## Signed App builds and passive VM run

### Normal App bundles

In `apps/meshchan_app`, sequential
`flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release` passed. Both normal bundles
passed `codesign --verify --deep --strict --all-architectures`. Their
ad hoc signatures, effective plists, and linkage confirmed
`org.meshchan.meshchan`, short version 0.1.0, build 10, minimum macOS 12.0,
the Bluetooth usage description, and the controlled
`meshchan/ble_backend` channel linked with CoreBluetooth. Debug has JIT,
debugger and network server entitlements. Release has empty entitlements.

| Normal App bundle | Architectures | Executable SHA-256 | Dart program artifact SHA-256 |
| --- | --- | --- | --- |
| Debug | arm64 | `0da56ba4436e525f613dd51dd48f48bc32f36808959bd11cd4e04e2b3f21e011` | `8299d8a1ffa45d741ff8a885909c8041830fb7e4fe43366d57dbd1ff86f8f4dd` |
| Release | x86_64, arm64 | `f6a7276f3bd5b11017d7aa645348b5f107aeb9b7991ac4bd85923ebceba21336` | `fbd62fdaecdc31b97b9616fd92538073e82cb55698cdcf90746f0a2a5132ad37` |

Debug links the native code in `Meshchan.debug.dylib`, SHA-256
`3df1e626ac2396ea9b556714cc51eedeb87f51806e39f21e3739ce032baabc3e`.
Release links it in the main executable. The updated production BLE
inputs and root lockfile are listed in `normal-source-files.sha256`, whose
SHA-256 is `0178bf4a803357661723c3d0a41619b6e0fb577727597e9ade0875b03a29da6f`.
These working-tree bundles are local engineering builds.

### Passive VM run

The VM runner's `vm.py --config "$MESHCHAN_VM_CONFIG" check` identified
the configured `VirtualMac2,1` guest on macOS 27.2.1 (26B131)
and confirmed SIP was enabled. Run `20261204T051012Z-product-17964`
passed for both exact Debug and Release bundles on December 4, 2026.
`host.py prepare` started the owned guest runner. For each mode the
runner used `launch ... --verify-passive-ble`, checked `Storage ready`
with `action ... snapshot`, navigated with `action ... nav Device`,
and sent normal Command-Q with `action ... key q command`.
`host.py settled` independently observed App process exit and verified
the runtime reported root/storage release, actual worker exit, no pending
requests, and no open receive ports. The ordered `registered`,
`offlineReady`, and `beforeQuit` receipts recorded `uninitialized`
Bluetooth state, `unknown` authorization, and zero central and peripheral
allocations for each bundle. The pass covers Device navigation with
passive BLE.

From the host, `sqlite3 -readonly` independently reopened each closed
`fixture/meshchan.sqlite`. `PRAGMA quick_check` returned `ok` and
`PRAGMA user_version` returned `1`. The product runner finished and
disconnected. The retained `verify-vm.sh`, `vm-run.log`, and `vm/`
contain commands, AX and shutdown results, and independent reopen receipts.
[Passive VM recipe](phase-2c2-ble-backend.md#repeat-the-passive-vm-gate)

## Pinned firmware and the two capacity boundaries

The proposed checkpoint is arm64 macOS and a controlled Heltec V4.3 ESP32
running the official Companion Bluetooth v1.18.0 build. The release points
to MeshCore `81dbae592ffad40b4212bc0b37e82b38da08f4bc`. The published
default V4 BLE `.bin` SHA-256 is
`a560ef1e28a5bcb075aa2b1be74f9a1431f378c835aa1d78433075b74c6c8819`.
The corresponding merged image SHA-256 is
`a06596725844249bf7398f17a91ae0c9780db61b5479d519cfcf20f2c50396cc`.
The release also has separate R8 and TFT variants. Confirm the board and
installed asset from device provenance before choosing the target.
[Release tag][firmware-release] · [Published assets][firmware-assets] ·
[Heltec V4 BLE build environment][v4-variant]

The ESP32 build selects PlatformIO espressif32 6.11.0, whose Arduino
framework line is 2.0.17. The source pin for Arduino ESP32 2.0.17 is
`5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2`. MeshCore requests an MTU
equal to its 176-byte frame cap. Observe the actual negotiated MTU on
the target or record it as `unknown`.
[MeshCore ESP32 configuration][build-config] ·
[PlatformIO package configuration][platformio-esp32] ·
[Arduino ESP32 release][arduino-release] ·
[Frame cap][frame-size] · [MTU request and GATT configuration][gatt]

- **Host to Companion.** The pinned Arduino BLE implementation can
  assemble ATT prepared fragments and invoke `onWrite` after Execute.
  MeshCore obtains the characteristic value and enqueues it as one frame.
  A local write completion or a short `SELF_INFO` cannot show whether
  all 168 UTF-8 bytes of the longest fixture's app name reached
  command ingress. The firmware's `APP_START` branch accepts the
  eight-byte prefix and uses the trailing name for a debug message.
  The published V4 BLE build leaves `MESH_DEBUG` disabled.
  [ATT write handling][att-write] · [Firmware RX][firmware-rx] ·
  [APP_START handler][app-start] · [V4 BLE build flags][v4-variant]
- **Companion to host.** The firmware builds channel data with a
  nine-byte prefix and up to 165 bytes of valid RF payload, queues the
  full value, and sends a message-waiting hint. `SYNC_NEXT` dequeues the
  stored frame. If the negotiated MTU is
  176, an ordinary notification has a theoretical value boundary of
  173 bytes. The Arduino implementation warns when the value exceeds
  MTU minus three and then passes the original length to the stack.
  Record the actual returned status and notification contents when
  observable, or mark them unknown where no observation is available.
  [Channel receive handler][channel-receive] · [RF payload bound][group-data-limit] · [SYNC_NEXT handler][sync-next] ·
  [Firmware TX][firmware-tx] · [Arduino notification send][att-notify]

An unmodified target requires an independent observation of the full
value at firmware command ingress or equivalent proof specific to that
binary. The published firmware logging can expose pairing details and
its regular length and opcode lines are insufficient for exact receipts.
Use scoped evidence for owned synthetic traffic. If firmware
instrumentation is necessary, review it separately before building or
flashing it. At firmware command ingress, observe `checkSerialInterface`
after a successful dequeue and before `handleCmdFrame` can modify the
buffer. For inbound receipts, observe
the queued TX value immediately before `setValue` and `notify`, and
capture the stack send status if available. Capture the negotiated MTU
from the established connection and record the targeted operation
ordinal, actual byte count, synthetic bytes, and their SHA-256. Use a
separate diagnostic path with a bounded buffer and visible overflow
failure. Omit pairing details and unrelated values. Retain the source
diff and installed image identity. Report the resulting capacity against
the instrumented build until an
independent observation establishes the same result on the official build.
[Firmware RX][firmware-rx] · [Command ingress][command-ingress] ·
[Firmware TX][firmware-tx]

## Engineering capacity plan and real checkpoint

### Signed engineering bundle

The capacity harness builds the normal Runner and controlled Darwin
plugin with a distinct engineering entry point and bundle ID
`org.meshchan.ble.capacity`. The staging path retains the normal Xcode
product version check, then gives
the finished engineering bundle its own identity and local signature.
The build records the entry point, ad hoc signature and architecture, native
executable and Dart program hashes, source manifest, and Darwin derivative
digest. It builds without launching the native app.
[Capacity harness](../../apps/meshchan_app/tool/ble_capacity/README.md)

The first staging attempt reached the Xcode version gate and failed
because `tool/check_product_version.py` was absent from the source copy.
The corrected build staged the three required version scripts, built the
Release Runner for x86_64 and arm64 with `tool/ble_capacity/main.dart`,
copied the app as `Meshchan BLE Capacity.app`, and signed the engineering
bundle ad hoc. The builder verified the controlled plugin registration,
CoreBluetooth linkage, and strict signature for all architectures.
The delivery build includes the absolute 60-second work cutoff checks.
Its retained inputs and reports are in `engineering-delivery/` under
the evidence directory. `engineering-build.log` records the first failure,
`engineering-final-build.log` records the corrected build, and
`engineering-delivery-build.log` records the delivery build.

| Engineering build identity | SHA-256 |
| --- | --- |
| Native executable | `612478ccee6ac74db13c9d6e96216b73f2a8c3d45d380d74d9fac080f4f46aa9` |
| Dart AOT program | `a057958dee3f249493424bbc4d25e9fbe478a15e122b43ca179a11894dd67eb5` |
| Staged source manifest | `de2599833162efe1db65cadf7312d7ed1b8f47e0514b76bfa56901276ecd0335` |
| Controlled Darwin derivative inputs | `41b4e0e7b24a0abb209cfc707d3a3a98b9d46ca382514d2f1c0ea34c5b54ed1b` |

### Offline plan and execution limits

The plan tool's default, help, and dry-run entry points operate offline.
From the repository root, set `capacity_build`, `capacity_tx`, and
`capacity_rx` to new absolute directories with existing private parents.

```sh
dart=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
planner=apps/meshchan_app/tool/ble_capacity/plan.dart
"$dart" "$planner" --help
"$dart" "$planner" dry-run
/opt/homebrew/bin/python3 apps/meshchan_app/tool/ble_capacity/build.py "$capacity_build"
"$dart" "$planner" prepare "$capacity_tx" tx "$capacity_build/build.json"
"$dart" "$planner" prepare "$capacity_rx" rx "$capacity_build/build.json"
```

The delivery bundle's actual build report produced two offline plans
under `delivery-tx/` and `delivery-rx/` in the evidence directory.
The `check` and `verify` commands rejected the pending preflight
in both directions with exit status 64.

Each direction has an ordered plan with fixture lengths, complete codec
content, and SHA-256. A case has at most one scan, connect, and Session,
with zero target-side RF sends. Each direction has at most three explicit
attempts. Across both directions, the harness ceiling is six target
scans, six target connections, six target Sessions, 15 target commands,
three independent peer RF sends, three target inbox reads, and three
consumed entries. The optional peer CLI path adds at most one peer
Session and three peer commands per inbound case, with no peer inbox
reads and an eight-second task budget. A case allows 10 seconds for
discovery, 15 seconds for operator selection, a
15-second initialization budget, 5 seconds for each request/write,
and at most 12 seconds to observe the inbound peer hint.
The work budget is 60 seconds per case with a separate 10-second release
observation. The harness and root share a monotonic clock. The harness
checks the work cutoff after asynchronous results and before peer-ready,
inbox read, and send dispatch. It passes the capped write cutoff to the
root. Exceeding a work bound stops I/O and begins independent cleanup.

For each outbound case, Session sends one `DEVICE_QUERY` and the selected
codec-generated `APP_START`. The receiver independently observes complete
command ingress, including the tail. For each inbound case, a separate
controlled peer transmits one Flood fixture using the upstream
`DATA_TYPE_DEV` namespace only after Session is ready. The offline
`stimulus` command supplies the codec-built peer command for the
confirmed peer channel index. A single message-waiting hint permits one
`SYNC_NEXT` read by the Session inbox owner. Verify peer payload, actual
firmware emission, and each individual native and root value. Verify
dynamic fields separately from the fixed synthetic payload. A
structurally valid but different payload fails the checkpoint.
[MeshCore channel datagram protocol][datagram-dev-type]

Before any real connect, confirm the target chip, variant, installed
image, known pairing state, and independent receipt source. Record that
all prior device-side command work has settled and old replies cannot
enter the new attempt. Use independently established queue and command
quiescence or a verified isolation procedure. Include each enabled
command interface and, for inbound cases, inspect the owned offline
inbox state without consuming entries. The absence of other host
clients alone gives no queue evidence. An unexpected result or unresolved
submission stops the plan. Confirm the actual release and command
disposition before any later authorized case. A completed private
`preflight.json` is required. After independent preflight and
authorization, run one reviewed case at a time using its plan directory.

```sh
"$dart" "$planner" check "$capacity_tx" tx-173
capacity_executable=$(jq -er .executable "$capacity_build/build.json")
"$capacity_executable" --execute "$capacity_tx" tx-173
# Run verify after collecting the host and independent observer artifacts.
"$dart" "$planner" verify "$capacity_tx" tx-173
```

In the engineering window, explicitly start the scan and select the target
row supported by the physical-target evidence. A later case in a direction
requires verified receipts for each prior case. An exclusive host execution
lease also blocks overlapping capacity processes in the same host account.

### Original capacity preflight

This table records the state before any live case started. The
[acceptance disposition](#acceptance-disposition) reflects the later
stock v1.19 measurements.

| Case | Intended stimulus | Expected complete inner length | Real result |
| --- | --- | ---: | --- |
| `tx-173` | `APP_START`, 165-byte UTF-8 name | 173 | Unrun |
| `tx-174` | `APP_START`, 166-byte UTF-8 name | 174 | Unrun |
| `tx-176` | `APP_START`, 168-byte UTF-8 name | 176 | Unrun |
| `rx-short` | Controlled peer, 24-byte channel data payload | 33 | Unrun |
| `rx-173` | Controlled peer, 164-byte channel data payload | 173 | Unrun |
| `rx-174` | Controlled peer, 165-byte channel data payload | 174 | Unrun |

The operator authorized the generated 2C.4 hardware plans on December 4,
2026. A follow-up preflight rechecked the local arm64 host, verified the
delivery bundle's strict ad hoc signature and native and Dart AOT hashes,
and matched both plans to those hashes. The first outbound and inbound
cases still had only preflight templates. Their offline `check` commands
rejected the missing preflight with exit status 64. Historical board,
pairing, and OpenHop records predate this execution.

After the operator identified the intended Heltec by its display label, a
read-only authenticated OpenHop management check confirmed Repeater
`1.1.5.dev231`, one registration matching the saved TCP Companion alias,
and an active MQTT handler with one enabled LetsMesh broker. A historical
Packet Archive row exposed payload, transmit, and radio attribution fields.
Only its field names were retained. No case-specific Observer event was
available for comparison. The runtime exposes two TCP modems, `local` and
`link`, both reporting 869618000 Hz, 62500 Hz bandwidth, spreading factor 8,
and coding rate 8. The runtime reported `origin_tx=all`, so one originated
Companion command can result in two physical transmissions. The inbound
plan requires a verified single-radio transmit path. The management probe
did not open a Companion TCP session or change the RF configuration.

The operator corrected the Heltec display label, confirmed that this Mac
had never connected to the board, and reported that no complete BLE
command-ingress capture was available. The Mac connection history does
not establish what work may have been submitted through other interfaces.

No live case started during that preflight. The physical target and its
installed image and pairing state, prior command and reply disposition,
and an independent full command-ingress observation point are still
needed for `tx-173`. The inbound plan additionally requires an identified
independent peer, isolated inbox, and firmware notification observation.
Outbound support through 176 bytes and inbound channel support through
174 bytes both remain unqualified. Negotiated MTU, API maxima, success
or failure thresholds, and release of a real capacity attempt remain
unmeasured. An inbound 176-byte claim needs a separate legal response
and its own receipts.

### Operator-reported v1.19 firmware

On December 4, 2026, the operator reported flashing v1.19 on the current
Heltec V4.3. The MeshCore Companion release published on December 3 is
`v1.19.0`, source commit `a2921870ce519bc05db29e1a8aa6d717ba19624c`.
The official ordinary V4 OLED Companion Bluetooth assets have these published
SHA-256 digests. The release also publishes separate R8, TFT, and USB images.
[Release][firmware-release-119] · [Published assets][firmware-assets-119]

| Candidate image | Published SHA-256 |
| --- | --- |
| `heltec_v4_companion_radio_ble-v1.19.0-a292187.bin` | `271faa8fafc075193054697aa982db2592937ec3d4f9c4194bd44aa9e3643c8a` |
| `heltec_v4_companion_radio_ble-v1.19.0-a292187-merged.bin` | `3f2287aa5001b2acf01f7e33e8042920dd8310172c40521747448cc75bd55aa1` |

The external archive contains a verified November 23 USB Device Check for a
Heltec V4.3 OLED with the same reported display label, firmware
`v1.18.0-81dbae5`, and protocol 14. The archived radio text and USB dispatch
record matched their indexed SHA-256 digests. That record identifies the
historical device report. Matching the current flash to a release asset still
requires the flashed filename or digest and its installation record. The
operator's v1.19 report and the published candidate assets are the available
current version evidence. [Historical USB verification](phase-1e12-publication.md#same-image-host-hardware-verification) ·
[Local artifact archive](../development.md#local-build-and-evidence-archive)

Source review of the v1.19.0 OLED BLE build confirms a 176-byte frame limit
and a configured MTU request of that size. The RX callback copies an accepted
value into the receive queue. `APP_START` uses an eight-byte prefix and passes
the name to a mesh-debug log, which is disabled in this build. The TX path
passes the queued value and its length to the notification call. Its BLE debug
log reports a size and opcode. Channel data retains a nine-byte header, so a
165-byte test payload still forms a 174-byte inner frame. These source facts
leave negotiated MTU and exact byte delivery to be measured.
[Frame limit][v119-frame-limit] · [BLE RX and TX][v119-ble-source] ·
[Command and channel handling][v119-companion-source] · [OLED build flags][v119-oled-build]

The v1.19.0 OLED BLE build also includes Wi-Fi. Its Companion TCP interface
starts when Wi-Fi is enabled and an SSID is configured. The preflight for
this build must account for the configured command interfaces when checking
prior work and excluding other producers. The built 2C.4 harness and its
generated qualification plans validate the v1.18.0 target. Qualification for
v1.19 requires a plan and verifier pinned to v1.19, installed image evidence,
and independent full-frame capture. The follow-up below records host
observations on the operator-reported stock image. [Interface initialization][v119-interfaces] ·
[Current preflight validation](../../apps/meshchan_app/tool/ble_capacity/evidence.dart)

### Stock v1.19 host observations on December 4, 2026

The operator authorized a follow-up on the existing stock firmware, with
openHop as the inbound source and a Mac Bluetooth trace for outbound writes.
The operator reported that BLE was unpaired and that BLE and Wi-Fi had no
connected clients. The exact installed image digest and the disposition of
prior device work and pending inbox contents remained unverified at this
preflight.

A signed, scan-only CoreBluetooth inventory on the arm64 macOS 27.2.1
(26B131) host completed two ten-second NUS scans. The first matched the
unprefixed label and found no match. The second allowed the stock firmware's
advertising prefix and found one NUS advertiser, `MeshCore-007-01`. The
Bluetooth adapter was powered on and permission was allowed in both checks.
The process confirmed that scanning stopped and made zero connect calls.
The advertised name supplies discovery evidence. The board and installed
firmware identity remain operator-reported. A bounded lookup for the exact
stock Companion mDNS instance did not resolve on the Mac. The lookup
did not establish whether the board's Wi-Fi interface was enabled.
[Stock advertising and mDNS source][v119-interfaces]

Fresh read-only openHop requests confirmed Repeater `1.1.5.dev231`, the
configured TCP Companion registration, and an enabled LetsMesh broker.
The reported channel inventory included a configured name at peer slot 3.
That endpoint returned the slot and name fields. Historical checks
matched the Heltec's slot 1 and peer slot 3 in memory. Those indices are the
candidate pair for a fresh equality check on the current fixture. The
Repeater still reported `origin_tx=all`, with two TCP modems on the same
869.618 MHz, 62.5 kHz, SF8, CR8 air settings. A single logical send may
transmit on both radios. No case-specific RF packet or Observer receipt
was observed during these requests. [Historical channel audit](phase-1e12-publication.md#same-image-host-hardware-verification)

The Mac did not have PacketLogger or a verified HCI/ATT capture alternative
in the inspected installation and archive paths. Apple's Additional Tools
download page required Apple Account sign-in in the local browser. The
validation needs target-scoped ATT write bytes and the corresponding
response or error, with a record of any prepared writes and Execute Write.
Even a complete ATT trace would leave the firmware command-ingress receipt
open for the stock image. [Apple PacketLogger distribution](https://developer.apple.com/bluetooth/)

The host observation mode uses the production Darwin transport and Session
with one selected fixture. Its preflight accepts an operator-reported
stock v1.19 image and an unknown installed hash. It independently checks
the version returned by `DEVICE_INFO` before sending `APP_START`. The new
schema is ineligible for capacity qualification. The BLE suite passed all
149 tests, including the 10 capacity tests. Targeted Dart analysis passed.
The Release engineering bundle built and passed strict, deep signature verification
for all architectures. It used Flutter 3.50.0, Dart 3.14.0, and Xcode 27.2
(27B52). [Host observation mode](../../apps/meshchan_app/tool/ble_capacity/README.md#stock-v119-host-observations)

| Observation build identity | SHA-256 |
| --- | --- |
| Native executable | `e5413fa0d5c581dd4245eb2000fb47ee2a0780946370f4ea9a73b052a967d782` |
| Dart AOT program | `7de08eb9724e6d3f38b42ef591acf05a05e2ad9df6df8a06e0af4c90169f0fe9` |
| Staged source manifest | `46e59f3509e622687a8bddf05aad2c237d955865067e551001fe0d014481d24d` |

The retained `observation-rx-short` and `observation-tx-173` directories
contain signed-build-bound case plans and templates. Offline `check`
rejected each missing preflight with exit 64. `verify` rejected each
host observation plan with exit 64. The offline fixtures encode complete
outbound lengths of 173, 174, and 176 and inbound channel lengths of 33,
173, and 174. The first build attempt ended when the shell sandbox blocked
Flutter's SDK cache stamp. The subsequent build completed with local
permission for the existing toolchain cache.

At this checkpoint, inbound 33/173/174-byte and outbound 173/174/176-byte
capacity remain unmeasured. There was no target connection, pairing, GATT
write, inbox read, RF submission, or firmware change. The owned preflight
artifacts are under `/private/tmp/meshchan-2c4-stock119.YExYKT`. The
management reads used `/opt/homebrew/bin/python3` 3.15.2.

#### Peer channel readback

At 07:24:57 UTC on December 4, the authenticated `/api/acl_info` response
uniquely matched the selected registered openHop Companion and reported its
TCP writer slot idle immediately before the audit. One direct TCP session
completed `DEVICE_QUERY`, `APP_START`, and `GET_CHANNEL` for peer slot 3.
It reported Companion protocol 14 and returned a configured slot with a
nonempty 16-byte key. The audit cleared its key buffers and retained only
structural metadata. It sent zero application datagrams, inbox read
commands, and configuration writes. TCP cleanup succeeded and the
post-audit management sample again reported an idle writer slot.

Heltec slot 1 remains the candidate for a fresh in-memory comparison. The
peer-only audit confirms slot 3 readback and does not establish a current
key match, RF reception, or stock firmware capacity. The private evidence
directory is `/private/tmp/meshchan-stock119-continue.ue0AG9`. The
management reads used `/opt/homebrew/bin/python3` 3.15.2 and the audit
used the repository Flutter SDK's Dart 3.14.0.

The separate stock channel audit app was built and its arm64 and x86_64
slices passed strict, deep local signature verification. Targeted Dart
analysis passed, and the 16 channel audit software tests passed. The app
pairs the selected Heltec slot 1 readback with openHop slot 3 for an
in-memory comparison. The peer-only preflight made zero Heltec connections
and zero RF submissions. [Stock channel audit](../../apps/meshchan_app/tool/ble_capacity/stock-channel-audit.md)

The operator then confirmed restarting `007-01`. The Mac observed the USB
debug interface re-enumerate at the same port. The first BLE audit read
Heltec slot 1 successfully, then failed while opening the OpenHop TCP
endpoint before sending any command to it. Both owners settled, and an
independent process check confirmed normal Quit. The same signed app,
launched via its documented executable entry point for a separate attempt,
completed both readbacks. Slot 1 and slot 3 returned equal 16-byte keys.
Each endpoint completed one `GET_CHANNEL`, with zero RF submissions,
inbox reads, and configuration writes. The two owners settled and the
audit wiped its owned key buffers. The exact cause of the first launch's
TCP opening failure remained unknown.

The authorized 33-byte short-frame case first reached BLE Session ready.
The native and root observations agreed on the 82-byte `DEVICE_INFO` and
64-byte `SELF_INFO`. CoreBluetooth reported write maxima of 512 bytes with
response and 173 bytes without response. The app's effective send limit
was 176 bytes, and negotiated ATT MTU remained unknown. The manual peer
trigger arrived after its sender admission cutoff, so OpenHop sent zero
packets and the Session issued zero inbox reads. The host timed out and
recorded confirmed local disconnect, root settlement, scan settlement,
and backend detach. The new host-observation readiness receipt binds the
sender to a live, successfully initialized single case with a bounded window.
Its 10 targeted software tests passed. The updated engineering app passed
strict, deep local signature verification. The retry plan `fc6f0af5e7/rx-short`
was prepared under `rx-short-ready.aaa6np`, and macOS was locked before the
scan could start. At that point the retry had no started receipt or sender
submission.

#### Short-frame RF and notification observation

After unlock, attempt `fc6f0af5e7/rx-short` reached BLE Session ready and the
ready receipt admitted one logical OpenHop send. The TCP write completed.
The peer timed out waiting for the Companion `OK`, then confirmed cleanup.
The management API again showed an idle TCP client slot. The packet archive
contained one transmitted group-data candidate in the case window and
attributed the transmission to both `local` and `link`.

The archive detail retained the 41-byte RF packet. Independently, the Mac's
native and root evidence agreed on the SHA-256 of a 44-byte BLE notification.
Using the stock firmware's raw RX log format, the archive packet and the
three-byte log prefix reproduced that full notification digest exactly.
The matching digest was
`e9a5dd5fcb340b540200588b9f8df7a4e69e7b16ce28e615efa2f1aef818b138`.
This establishes that `007-01` received the archived RF packet and
delivered its `0x88` raw RX log through BLE. The original host expected
the `0x83` waiting hint at that position and stopped with
`sessionFailedBeforeHint`. It issued zero `SYNC_NEXT` commands and
confirmed local disconnect and owner settlement. The planned 33-byte
channel response remained unmeasured, and the fixture could still be queued.
[Raw RX log encoding][v119-companion-source]

The stock inbound observation now retains `0x88` diagnostic events, with
their lengths and hashes, during the bounded peer window. Only `0x83`
opens the one `SYNC_NEXT` read. The operator selected a fresh, isolated
inbox and one new logical short-frame send.

#### Stock short-frame pass and 173-byte stop

After the second operator-confirmed restart, the updated signed host passed
all 11 targeted software tests. Inbound attempt
`d28518bfc4/rx-short` then passed the scoped host observation. OpenHop
accepted one logical send and recorded `local` and `link` in its packet
archive. The 41-byte RF packet reproduced the stock `0x88` diagnostic
notification digest. The following `0x83` hint led to one `SYNC_NEXT`.
The resulting `0x1B` notification was 33 bytes at both native and root
boundaries. Each byte agreed across the two boundaries. Its 24-byte
payload matched the peer fixture exactly, with receiver slot 1 and
`DATA_TYPE_DEV`. BLE and TCP cleanup completed. The channel frame's
SHA-256 was `9b66eb8482538e05d266bbbbc6d01f749cf0f66bfd64027459e05389802d2eec`.
The private receipt is under `rx-short-rf-log.CSDS6y`.

The operator authorized the next two sizes in order, with one logical
send per size and a stop on failure. In attempt `17899567c1/rx-173`, the
peer submitted one 164-byte payload and completed its local TCP write.
It timed out waiting for the Companion `OK`. The archive recorded one
candidate group-data transmission in the window, attributed to `local`
and `link`. The target received a `0x83` waiting hint and submitted one
`SYNC_NEXT`. The response was a complete 69-byte `0x11` channel text
notification, with identical native and root digests. Stock firmware
removes the queue head before returning that response. The run therefore
removed one non-fixture entry. The receipt contains its opcode, length,
and SHA-256 only. The host stopped on the unexpected response and recorded
confirmed local release. The peer closed and the management API confirmed
its writer slot idle. The private receipt is under `rx-173.FZn50p`.
[Stock queue and channel response behavior][v119-companion-source]

| Stock v1.19 host case | Result of the initial run |
| --- | --- |
| Inbound 33 bytes | Exact one-notification host delivery, exact 24-byte synthetic payload, and confirmed dual-owner cleanup. |
| Inbound 173 bytes | Stopped on a non-fixture queue entry before measuring a 173-byte frame. |
| Inbound 174 bytes | Unrun after the preceding stop. |

On December 4 the operator confirmed that an isolated RF link and a dedicated
spare were unavailable. The test did not submit another logical OpenHop send
or issue another `SYNC_NEXT`. The waiting hint is shared by ordinary traffic
and the test datagram. The test channel alone cannot isolate the shared inbox.

The observations apply to the stock v1.19 device report and the tested
configuration. The initial evidence directories are under
`/private/tmp/meshchan-stock119-continue.ue0AG9`.

#### Stock inbound long-frame retries

The operator later authorized retrying the two long inbound cases after an
ordinary inbox entry. Each attempt used one fresh logical OpenHop send and
at most one `SYNC_NEXT` in the sole BLE session. The receive queue was shared
with ambient RF traffic. Unrelated text was retained only as opcode, length
and digest. OpenHop still reported a two-radio configuration with
`origin_tx=all`. Each attempt's packet archive records the observed radio set.

The first 173-byte retry, `c200b284b2/rx-173`, sent no RF and read no inbox
entry. The peer CLI's native asset build failed under Homebrew LLVM, and an
ordinary `0x80` advert stopped the old harness. The corrected CLI started
offline with Xcode Clang. The signed observation harness now records valid
stock adverts and path updates without treating them as command responses.
It also lets the one local write and an ordinary queue response settle before
reporting an unrelated entry. All 12 targeted harness tests passed.

The next retry, `b0f23cc731/rx-173`, made one local TCP write and timed out
waiting for OpenHop `OK`. The Heltec's 12-second window ended without a waiting
hint or a queue read. The archive later matched the exact encrypted fixture
on the local radio about 25 seconds after sender startup, after the host window
had closed. Long stock observations then used a finite 60-second peer window
and a 105-second overall work budget. Earlier plans retain their original
limits.

The first extended 173-byte retry, `71c1feb26b/rx-173`, received OpenHop `OK`
and a matching RF archive entry. The Heltec returned one 36-byte ordinary
channel text and both owners released. The next retry,
`ad93642d7a/rx-173`, returned one complete 173-byte `0x1B` notification at
each host boundary. The original host receipt preserves `fixtureMismatch`
because it compared against the current nonce. An independent comparison
reconstructed the entire frame from the earlier fixture `17899567c1/rx-173`
and the stock header layout. It matched both observed SHA-256 digests. The
earlier transmission was independently matched to its archived RF ciphertext.
The 164-byte payload,
receiver slot 1, Flood path and `DATA_TYPE_DEV` all matched. The one-frame
digest was `09d7aa1b6d9a4279efaa9bad831d5ec6d330d51b847ccad73d4c02a6563d0775`.
The local read, disconnect and both test owners settled. This verifies the
173-byte receive capacity on `007-01` with cross-attempt evidence.

The first two 174-byte attempts, `bc61a14823/rx-174` and
`d89e412617/rx-174`, each sent a confirmed 165-byte fixture with an exact
RF archive match. Their one read each returned ordinary channel text of
93 and 47 bytes respectively. BLE and TCP released after both. The third
attempt's selection window expired while the Mac was locked. It created no
connection and made no command writes or peer submissions.

After unlock, nine more hint-qualified reads returned ordinary channel text.
Each associated peer passed the local acceptance and exact RF archive checks.
Three other started attempts issued no read. Two stopped at selection, and one
BLE connection dropped before the waiting hint after a confirmed peer send.
An additional attempt received an explicit OpenHop error `3` (`table full`),
had no exact RF archive match, and issued no read. All test owners released.
The operator elected to sync the ordinary inbox with their usual client before
the next run. The upstream Heltec V4 OLED BLE profile allows 256 queued entries,
so the number of unrelated replies does not establish a receive-length cutoff.
[Stock Heltec V4 OLED BLE build flags](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/variants/heltec_v4/platformio.ini#L202-L214)

After the operator confirmed that sync had finished and the usual client was
disconnected, `ffb779de24/rx-174` returned an ordinary queue entry. The next
attempt, `4bf02a3c8e/rx-174`, completed its `SYNC_NEXT` write and received
one 173-byte `0x1B` notification at both host boundaries. Session rejected
the malformed Companion frame. The independent comparison reproduced the
exact notification digest from an archived earlier 165-byte fixture,
`d89e412617/rx-174`. The nine-byte header still declared 165 payload bytes.
The 164-byte payload prefix matched exactly and the last byte was absent.
The matching OpenHop archive receipt proves the entire 165-byte fixture was
sent. Both the matching older send and the current send received OpenHop
`OK`, with independently matched RF archive entries. The original host
receipt preserves `session:protocol`, and the one-frame digest was
`6e6e6a75a1828d454a1aaf305139ab95c9502a94f3d2d7c052e104eec2273d86`.

Four follow-up attempts read ordinary queue entries and did not add another
measurement of the 174-byte boundary. Across 22 started 174-byte attempts,
16 returned ordinary text, one exposed the one-byte truncation, and five
ended before the inbox read. All 22 released local resources. Native and root
had identical bytes in the truncated case, so the loss was already present
at the native CoreBluetooth observation boundary. Stock ESP32 source sets
the local ATT MTU preference to `MAX_FRAME_SIZE` (176). This is consistent
with the observed 173-byte notification, including the three-byte ATT
header overhead. The original host receipt did not record the negotiated ATT
MTU. The follow-up below recovered the exchange from the Mac's system logs.
[Stock ESP32 BLE setup](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp#L23-L27)

| Stock v1.19 host case | Observed result |
| --- | --- |
| Inbound 33 bytes | Exact one-notification delivery and 24-byte payload match. |
| Inbound 173 bytes | Exact one-notification delivery and 164-byte payload match. |
| Inbound 174 bytes | Failed in the targeted measurement. The frame declared 165 payload bytes and delivered 164. |

The largest complete inbound value observed in this configuration is 173
bytes. Since independent peers can send a 165-byte payload, the existing
setup does not qualify for full channel-frame support. No firmware or radio
configuration was changed in the retries.

Find the private receipts and cross-attempt comparison script at
`build/phase-2c4-stock119-inbound-retries-20261204` through the repository's
[local build symlink](../development.md#local-build-and-evidence-archive).

#### Negotiated ATT MTU and stock TX readback

Mac `bluetoothd` unified logs identify the ATT exchange on the same peripheral
in the successful 173-byte attempt, the truncated 174-byte attempt, and a
fresh short readback control. The Mac requested 527 and the Heltec replied
176 each time. For the failed attempt the offer and response were at
`10:24:38.506` and `10:24:38.567` UTC. By the ATT exchange rule, the effective
MTU is the smaller value, 176. An ATT Handle Value Notification uses one
opcode byte and two handle bytes, leaving 173 bytes for the GATT value.
A 174-byte value in one such notification requires ATT MTU of at least 177.
The system logs corroborate the exchange. No raw HCI capture was obtained.
[Bluetooth ATT specification, sections 3.4.2 and 3.4.7.1](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/Core-61/out/en/host/attribute-protocol--att-.html)

Pinned stock source initializes the ESP32 local MTU to `MAX_FRAME_SIZE` of
176. The Companion writes the entire frame to the TX characteristic and calls
notify. In the upstream ESP-IDF stack, `attp_build_sr_msg` passes the negotiated
size to `attp_build_value_cmd`. That builder subtracts the opcode and handle
and caps the copied value before enqueueing the ATT PDU. This source path is
consistent with the exact prefix seen in Mac native and root receipts. The
specific firmware function was localized by source review and the verified
exchange, with no device-side trace of that invocation. CoreBluetooth's
public application interface does not expose a requested MTU setting that
can raise the peripheral's limit.
[Stock TX queue](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp#L175-L192) ·
[ESP-IDF ATT builder](https://github.com/espressif/esp-idf/blob/v4.4.7/components/bt/host/bluedroid/stack/gatt/att_protocol.c#L267-L310) ·
[Apple CoreBluetooth MTU guidance](https://developer.apple.com/forums/thread/833465)

The stock TX characteristic also allows GATT Read. A Read Response can carry
up to 175 bytes at this MTU, and the stock implementation reads the stored
attribute value. A separate CoreBluetooth probe received the 64-byte
`SELF_INFO` by notification, then read the current value once on the same
connection. The read returned the exact same 64 bytes. The Mac logged the GATT
read request. The control made no RF send or inbox read.
[Stock TX characteristic properties](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp#L38-L45) ·
[ESP32 characteristic read](https://github.com/espressif/arduino-esp32/blob/5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2/libraries/BLE/src/BLECharacteristic.cpp#L341-L391)

Four extended 174-byte channel attempts accepted their matching 165-byte
RF stimuli and each read one ordinary queue entry. The probe did not issue
a GATT Read against those entries. The operator then authorized one
diagnostic without an inbox read, `7fe4a8d7c3/raw-174`. OpenHop returned
error `3`, and the matching archive record reported `TX failed
(deferred)` with `transmitted=false`. The Mac probe timed out with zero inbox
reads and zero GATT Reads. All BLE and sender owners released.

A read of the TX characteristic after a truncated notification remains a
candidate for recovering 174 bytes on stock firmware. A subsequent firmware
notification can overwrite this characteristic before the read, and a
complete 174-byte value via this route remains unverified. The measured stock
support boundary for a single notification is 173 bytes.

Find the private Mac log projection, probe receipts and source at
`build/phase-2c4-stock119-att-20261204` through the repository's
[local build symlink](../development.md#local-build-and-evidence-archive).

In the authorized single retry, `89c6387b5c/raw-174`, the same stock target
completed `DEVICE_QUERY` and `APP_START`. OpenHop's TCP client submitted one
new 170-byte diagnostic payload and received error `3`. The exact-payload
archive match reported `TX failed`, with `transmitted=false` and no recorded
transmit radio. The probe reached its deadline without a matching notification.
It performed zero inbox reads and zero GATT Reads. Mac logs confirmed the
527/176 exchange again and recorded no GATT read request for that session.
The probe observed disconnect and the OpenHop writer returned to idle. The
retry did not exercise the 174-byte readback. Its receipts are under
`raw-174-retry-02` in the same archive, and all 68 files matched `SHA256SUMS`.

#### OpenHop diagnostic transmit failures and modem selection

The December 4 read-only investigation found both exact 170-byte synthetic
packets in the OpenHop archive by matching the full stored packet to the
test fixture. The deployed Repeater reported `1.1.5.dev231` and Core reported
`1.1.4.dev9`. The corresponding Core command maps an unsuccessful send
to Companion error `3`. Both records reached the Repeater transmit
scheduler.

| Repeater record time (UTC) | Attempt | Archived outcome | Initial airtime check in the reviewed Repeater source |
| --- | --- | --- | --- |
| 10:47:21 | `7fe4a8d7c3/raw-174` | `TX failed (deferred)`, `transmitted=0` | No selected egress had sufficient duty-cycle budget. Repeater deferred the send and recorded no successful egress after the wait. |
| 11:01:00 | `89c6387b5c/raw-174` | `TX failed`, `transmitted=0` | At least one selected egress passed the initial airtime check. The scheduled send still ended with no successful egress. |

The archive returned no successful radio or per-egress error detail for
either packet. The retained management log held 300 entries starting at
17:26 UTC. The final per-radio cause, including the result of the duty-cycle
recheck under the transmit lock, remains unknown for both packets.
[Repeater scheduler and results](https://github.com/openhop-dev/openhop_repeater/blob/98444069ee49d21aff1e2a4d67a53ae7c53fecaa/repeater/engine.py#L497-L566) ·
[Repeater per-egress airtime check](https://github.com/openhop-dev/openhop_repeater/blob/98444069ee49d21aff1e2a4d67a53ae7c53fecaa/repeater/engine.py#L2155-L2183) ·
[Core raw command handler](https://github.com/openhop-dev/openhop_core/blob/63f9d305a7de79b3356123c07fe7d2f8d3f1e448/src/openhop_core/companion/frame_server/commands_messaging.py#L739-L773)

The read-only status check showed both TCP modems (`local` and `link`)
connected. The saved and running RF fabric matched. With `origin_tx=all`,
both modems are candidates for an originated packet, with `local` first
as the default. The Companion raw send command has no per-packet modem
selector. A controlled `link`-only test through this Repeater requires
temporarily setting `default_radio=link` and `origin_tx=default`, restarting
to apply the settings, then restoring and restarting after the test. The
operator chose to keep the current configuration. This follow-up made
zero new RF sends, inbox reads, or GATT reads, and made no configuration
or firmware changes. The stock 1.19 result remains a 173-byte single
notification ceiling at ATT MTU 176 and a successful 64-byte TX read
control. Recovery of byte 174 by reading TX remains unverified.
[Repeater origin routing](https://github.com/openhop-dev/openhop_repeater/blob/98444069ee49d21aff1e2a4d67a53ae7c53fecaa/repeater/engine.py#L2385-L2401) ·
[RF fabric configuration](https://docs.openhop.dev/projects/openhop-repeater/config-file/#multi-radio-and-rf-fabric)

The three read-only receipts from Python 3.15.2
(`/opt/homebrew/bin/python3`) are under `modem-routing-20261204` in the same
private archive. The updated SHA-256 manifest covers 71 files.

#### Stock outbound APP_START observations

On December 4 the signed engineering app connected to the stock v1.19 Heltec
V4.3 `007-01` for three ordered cases. Each connection issued one two-byte
`DEVICE_QUERY` and one legal UTF-8 `APP_START` value through the production
root BLE transport. There were no inbox commands or RF submissions.

| APP_START value | Attempt | CoreBluetooth with-response write | Companion notification | Local release |
| --- | --- | --- | --- | --- |
| 173 bytes | `ea8a5d6f9f/tx-173` | Submitted and completed | 64-byte `SELF_INFO` | Confirmed |
| 174 bytes | `5c725fe5b2/tx-174` | Submitted and completed | 64-byte `SELF_INFO` | Confirmed |
| 176 bytes | `f3c8288f8b/tx-176` | Submitted and completed | 64-byte `SELF_INFO` | Confirmed |

Native and root agreed on the lengths and SHA-256 digests of the 82-byte
`DEVICE_INFO` and 64-byte `SELF_INFO` for each case. Each receipt records a
terminal disconnect, settled root and scan owners, and backend detach.
CoreBluetooth reported maximum write values of 512 bytes with response and
173 without response. The production send limit was 176 bytes and the
negotiated ATT MTU remained unknown.

Stock `APP_START` can respond after receiving its eight-byte prefix. The
three `SELF_INFO` responses therefore leave the exact `APP_START` tail
unverified. Apple distributes PacketLogger through Additional Tools for Xcode.
The host did not have a verified capture tool and the Apple download page
required Apple Account sign-in. These runs produced no independent ATT trace.
The private build and host receipts are under `tx-long.6N8O5c` in the evidence
directory above. [Stock APP_START handler](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L988-L1025) ·
[Apple PacketLogger distribution](https://developer.apple.com/bluetooth/)

#### Stock outbound full-content verification with SIGN_DATA

The stock Companion signing commands provided a second way to observe what
reached the firmware. A separately built engineering app reused the same
production root transport. In each connection it issued `DEVICE_QUERY`, a
27-byte `APP_START`, `SIGN_START` (`0x21`), exactly one long `SIGN_DATA`
(`0x22`), and `SIGN_FINISH` (`0x23`). `SIGN_DATA` appends the value after the
opcode to a temporary buffer. `SIGN_FINISH` signs those bytes with the device's
Ed25519 identity and frees the buffer. The fixture used a case nonce and
distinct tail in test-only synthetic data. The test read no private key, sent
no RF packet, and left the device configuration and inbox untouched.
[Stock signing handler](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp#L1675-L1703) ·
[Stock Ed25519 implementation](https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/Identity.cpp#L149-L151)

| SIGN_DATA value | Signed payload | Attempt | Exact signature verification | Last byte omitted or changed |
| --- | --- | --- | --- | --- |
| 173 bytes | 172 bytes | `fda04dc7b8/tx-173` | Passed | Both rejected |
| 174 bytes | 173 bytes | `b733f70750/tx-174` | Passed | Both rejected |
| 176 bytes | 175 bytes | `06661d69d0/tx-176` | Passed | Both rejected |

The five with-response writes completed in each attempt. The one-byte `OK`
and the 65-byte signature notification each agreed between the native and
root boundaries. A separate verifier used the public key in `SELF_INFO` and
OpenSSL 4.1.1 to check the exact fixture and both tail controls. The same key
digest was observed on all three connections. The verifier also passed an
offline check with an ephemeral Ed25519 key. All three native connections
released, their root and scan owners settled, and the engineering processes
exited. The negotiated ATT MTU and ATT packet sequence were unobserved.

This verifies complete outbound Companion command content through 176 bytes
on the tested stock device using `SIGN_DATA`. The original long `APP_START`
values still have host and reply evidence only. The installed-image hash and
independent ATT trace are unavailable, and the formal bidirectional 2C.4
checkpoint remains open. The APP_START-specific qualification tool does not
consume the separate signing receipts.

The private archive at `build/phase-2c4-stock119-outbound-20261204` is
available through the repository's
[local build symlink](../development.md#local-build-and-evidence-archive).
It contains the six host receipts, build identities, signing harness
source, verifier and verification receipts. All 33 files matched
`SHA256SUMS` after copy. The staging build used Flutter 3.50.0,
Dart 3.14.0, and stable Python 3.15.2 at
`/opt/homebrew/opt/python@3.15/bin/python3.15`.

## Phase 2C.5 handoff

The root transport is the adapter for the future App worker broker.
Phase 2C.5 must install the worker gate and root release barrier across
Prepare and Commit, carry the originating Session cutoffs in a comparable
clock across isolates, and connect both business factories to the same
production transport through the proxy. The current seam accepts an
`initializationCutoff` when creating a transport and a root clock cutoff
through `sendFrameBefore`. The shared Session interface has no
transport-deadline arguments, so precise dispatch-point timeout
classification and ordering remain a bridge task. Per-attempt write
evidence from `submission(operation)` is the input
for the command-path admission ledger. Device Check, active BLE Quit, and
the formal worker-path capacity repeat retain their own acceptance gates.
[Phase 2C plan](../releases/phase-2c-plan.md#fixed-implementation-steps) ·
[Deadline contract](../protocol/ble-transport.md#deadlines-and-lifecycle)

[firmware-release]: https://github.com/meshcore-dev/MeshCore/releases/tag/companion-v1.18.0
[firmware-assets]: https://github.com/meshcore-dev/MeshCore/releases/expanded_assets/companion-v1.18.0
[firmware-release-119]: https://github.com/meshcore-dev/MeshCore/releases/tag/companion-v1.19.0
[firmware-assets-119]: https://github.com/meshcore-dev/MeshCore/releases/expanded_assets/companion-v1.19.0
[v119-frame-limit]: https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/BaseSerialInterface.h
[v119-ble-source]: https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/src/helpers/esp32/SerialBLEInterface.cpp
[v119-companion-source]: https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/MyMesh.cpp
[v119-oled-build]: https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/variants/heltec_v4/platformio.ini
[v119-interfaces]: https://github.com/meshcore-dev/MeshCore/blob/a2921870ce519bc05db29e1a8aa6d717ba19624c/examples/companion_radio/main.cpp
[v4-variant]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/variants/heltec_v4/platformio.ini#L193-L217
[build-config]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/platformio.ini#L56-L64
[platformio-esp32]: https://github.com/platformio/platform-espressif32/blob/v6.11.0/platform.json#L81-L86
[arduino-release]: https://github.com/espressif/arduino-esp32/releases/tag/2.0.17
[frame-size]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/BaseSerialInterface.h
[gatt]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/esp32/SerialBLEInterface.cpp#L24-L49
[att-write]: https://github.com/espressif/arduino-esp32/blob/5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2/libraries/BLE/src/BLECharacteristic.cpp#L228-L323
[firmware-rx]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/esp32/SerialBLEInterface.cpp#L106-L120
[command-ingress]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp#L2265-L2274
[app-start]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp#L999-L1011
[channel-receive]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp#L558-L588
[group-data-limit]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/MeshCore.h#L13-L20
[datagram-dev-type]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/docs/companion_protocol.md#registered-data_type-values
[sync-next]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/examples/companion_radio/MyMesh.cpp#L1325-L1333
[firmware-tx]: https://github.com/meshcore-dev/MeshCore/blob/81dbae592ffad40b4212bc0b37e82b38da08f4bc/src/helpers/esp32/SerialBLEInterface.cpp#L181-L201
[att-notify]: https://github.com/espressif/arduino-esp32/blob/5e19e086c43d0fa5e5a596497ff8f11a0a43f6c2/libraries/BLE/src/BLECharacteristic.cpp#L486-L503
