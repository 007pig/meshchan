# Phase 2C.2 macOS BLE backend

**Passive VM gate passed.** Signed Debug and Release builds passed offline
startup, Device navigation, and normal Quit in the configured VirtualMac.
The subsequent native notification fix passed focused regression tests.

## Source baseline

[PR #70](https://github.com/007pig/meshchan/pull/70) merged into `master`
at `3d44dec99d467d16e23903973f62b7147cdf0dec`. GitHub reported the
reviewed head `7f0b4565a5fa93a1ca1a1d6629e1083c9421fd7b`, and
`git merge-base --is-ancestor` confirmed that commit in the clean
starting checkout. The changes here are relative to the merge. The
[2C.1 contract](../protocol/ble-transport.md) and its
[historical evidence](phase-2c1-ble-contract.md) are the implementation baseline.

## Root and native ownership

- The [normal App root](../../apps/meshchan_app/lib/main.dart) constructs
  `DarwinBleBackend`. Construction installs a Dart message handler. Plugin
  registration creates wrapper state and installs channel handlers. Passive
  `snapshot()` reads cached state and allocation counters. Explicit
  `activate()` is the point that can allocate a production central manager.
  The normal start and Quit paths require no Bluetooth resources.
- [BleBackend and BleConnection](../../apps/meshchan_app/lib/ble/ble_backend.dart)
  provide adapter/authorization changes, scan start/stop and discovery,
  unopened attempts, connect/cancel, GATT discovery, actual notify state,
  per-type maximum write length, with-response write completion, submission
  observations, and retirement. The
  [Dart adapter](../../apps/meshchan_app/lib/ble/darwin_ble_backend.dart)
  treats native envelopes as versioned data, copies bytes, and reduces
  platform exceptions to specific public error categories. The
  [Dart fake and tests](../../apps/meshchan_app/test/ble/) give the owner
  controllable completion, errors, prior generations and missing evidence.
- The [Darwin derivative](../../third_party/bluetooth_low_energy_darwin/)
  keeps the upstream Pigeon API and adds the dedicated production
  `meshchan/ble_backend` method channel. Swift and Dart validate the
  arguments and events of the version 1 contract. Generations, instance
  handles, write operation IDs and event sequence use signed 64-bit platform
  channel integers. Swift serializes the CoreBluetooth callbacks and channel
  operations on the main queue.
- A scan has its own native callback source. On replacement the old
  observation is fenced and the new native manager gets its own generation.
  Stop distinguishes the request from observed `isScanning == false` and
  the fence on further discovery delivery. Peripheral handles are scoped to
  the scan. Native GATT events carry the connection generation, peripheral
  instance, and relevant service and characteristic instances before Flutter
  enqueue. The peripheral delegate carries an immutable connection source.
- The product path receives data through subscriptions. Actual notify state
  comes from the characteristic. Notification errors include the
  optional value, including absent bytes. Repeated notifications remain
  separate events. Unsolicited notify loss, service invalidation and adapter
  or authorization loss reach the owner. Native state prevents further
  I/O after fatal GATT events until the owner closes the attempt.
- Terminal connect failure or disconnect clears the native link binding and
  emits the terminal observation before failing pending connect, discovery,
  notify, and write operations. Cancel can cross pending ordinary work.
  A connect that wins a cancellation race is canceled at that boundary, and
  repeated close requests share the same attempt. Adapter loss can settle
  pending operations while release remains unknown. Rediscovery after
  retirement binds fresh handles, including when CoreBluetooth reuses
  object instances.
- A write becomes `submitted` when the production radio calls
  `CBPeripheral.writeValue`. `notSubmitted` records a fenced native
  rejection. Missing native evidence remains `unknown`. Submission
  evidence survives the callback result and attempt retirement. A cancel
  method response can report `pending` or `unknown`. Only native evidence
  advances connection release to `released`. A timeout leaves the observed
  release state unchanged.

## Dependencies and source materials

The [App manifest](../../apps/meshchan_app/pubspec.yaml) pins the Pub façade
and platform interface at 6.2.1. The
[workspace override](../../pubspec.yaml) resolves Darwin 6.2.1 from
`third_party/bluetooth_low_energy_darwin`. The [lock](../../pubspec.lock)
also selects Android, Linux, and Windows federated packages at 6.2.1, with
`bluez` 0.8.3, `dbus` 0.7.15, `xml` 7.1.0, `petitparser` 7.1.0,
and `plugin_platform_interface` 2.1.8. The lock adds only these ten
entries. Targeted `flutter pub downgrade petitparser` preserved the
workspace's existing Dart 3.13 floor using the reviewed probe version.
The [shared factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)
continues to throw its typed unsupported result for BLE. The Flutter and
BLE additions are in the App dependency graph.

The source audit used the original
[Pub archive](https://pub.dev/api/archives/bluetooth_low_energy_darwin-6.2.1.tar.gz)
with SHA-256 `63243add2f57ad201f09d42878a31bad6e5b93291c6ae3c36de24b5213178a0d`.
The separately recorded upstream source commit is
[`b97633b24405ace7dea0f0b30a08c0599aece19e`](https://github.com/yanshouwang/bluetooth_low_energy/tree/b97633b24405ace7dea0f0b30a08c0599aece19e).
The [vendored source record](../../third_party/bluetooth_low_energy_darwin/MESHCHAN_SOURCE.md)
identifies each production change. The upstream MIT license, Pigeon schema,
and both generated channel files match the verified archive byte for byte.
Meshchan maintains the modifications in the vendored package. The
[materials collector](../../tool/release_materials.py) binds the controlled
path and content to build inputs and includes the pristine verified archive,
the derivative source, and the notices in corresponding materials.
Historical locks select their historical materials path.

The [probe observation patch](../../tool/ble_probe/darwin-observation.patch)
informed passive allocation counters, original native source and notification
state. The [probe lifecycle patch](../../tool/ble_probe/darwin-lifecycle.patch)
informed terminal settlement and fresh GATT binding. Production sends these
facts through its ordered owner channel, including errors without bytes.
Probe receipt matching, fixture lengths, protocol command allowlists and
test-window criteria remain in the historical harness. The production
channel uses safe error categories. The vendored upstream logger emits
operation labels, and process-wide logging retains its existing behavior.

## Native configuration and validation

The App declares a US English Bluetooth purpose string in its
[native plist](../../apps/meshchan_app/macos/Runner/Info.plist). The system
owns permission and PIN entry. Product version `0.1.0-rc.1+10` is the
existing source identity. The local engineering builds identify their
actual executables with SHA-256.

| Check | Result |
| --- | --- |
| Tools | Flutter 3.50.0 stable (`ab2912035e160d9cad6306df307576da6128ebdb`) from `/opt/homebrew/share/flutter/bin/flutter` with bundled Dart 3.14.0, `/opt/homebrew/bin/python3` 3.15.2, and Xcode 27.2 (27B52) on arm64 macOS 27.2.1 (26B131). |
| Locked dependencies | `flutter pub get --enforce-lockfile` passed in the checkout and in an independent source copy with an initially empty `PUB_CACHE`. The lock stayed byte-identical and the clean package configuration resolved Darwin within that copy. `dart pub deps --json` confirmed that the shared packages and CLI have no Flutter or BLE dependency path. |
| Format and analysis | `dart format --output=none --set-exit-if-changed` with the CI file selection and `flutter analyze --no-pub --fatal-infos` passed. The generated Pigeon Dart file keeps the original formatting. The derivative's Dart analysis also passed. |
| Native boundary | `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` passed six groups. It uses the actual Swift state, Flutter method channel and StandardMethodCodec with an injected radio and messenger. It covers passive registration, scan fences, old sources and rebinding, exact bytes and empty-value errors, actual notify state, invalidation and adapter loss, terminal ordering, write submission and completion, and unknown release. |
| App and shared code | In `apps/meshchan_app`, `flutter test --no-pub --concurrency=1 --reporter expanded` passed 306 tests, including nine BLE channel tests. `dart test --reporter expanded` passed 345 Link and 334 CLI tests. Core passed 364 tests with `dart test --concurrency=1 --reporter expanded`. The first Core run had one independent recovery subprocess report `storage_open_failed`. The exact case passed when rerun alone and in the full serial run. |
| App entry points | With the bundled Dart path, `python3 apps/meshchan_app/tool/check_runtime_process.py --dart ...`, `check_device_process.py --dart ...`, and `check_tcp_process.py --dart ...` passed. They exercised exclusive fixture ownership, cancellation and release, independent reopen, and the production default TCP factory over owned loopback. |
| Release materials and VM runner | `python3 -m unittest discover -s tool -p '*_test.py'` passed 839 tests. Focused materials tests passed 56, including original archive and license verification and modified input binding. The post-change VM collection suite passed three. A smoke check against the actual lock and package configuration collected all 35 derivative files, bound 15 native compilation inputs, and verified the original archive and one license declaration through the production collector. Full release-candidate material binding and packaging are outside this run. |
| Source audit | `git diff --check` passed. A standalone staged copy checked the full patch, including new files, with `git diff --cached --check`. The updated documents' 151 local links resolved. |
| Debug and Release | From the resolved independent source copy, sequential `flutter build macos --no-pub --debug` and `flutter build macos --no-pub --release` passed. Both bundles passed `codesign --verify --deep --strict --all-architectures`. |
| Passive launch in the VM | The December 2 run stopped at the locked console. The [December 3 passive VM acceptance](#december-3-passive-vm-acceptance) validated both signed builds after login. |

Both bundles have `CFBundleIdentifier=org.meshchan.meshchan`,
`CFBundleShortVersionString=0.1.0`, `CFBundleVersion=10`, and
deployment target 12.0 in the effective plist and Mach-O. The effective
`NSBluetoothAlwaysUsageDescription` reads “Meshchan uses Bluetooth to find
nearby MeshCore Companion devices and connect to the device you select.”
The [generated macOS registrant](../../apps/meshchan_app/macos/Flutter/GeneratedPluginRegistrant.swift)
calls the Darwin plugin, and both compiled binaries include the plugin,
the production channel and CoreBluetooth symbols. Both bundles use ad hoc
signatures with no Team ID. The entitlements retain the unsandboxed
configuration.

| Bundle | Architectures and signed entitlements | Executable SHA-256 |
| --- | --- | --- |
| Debug | arm64 with JIT, network server, and Xcode's debugger entitlement | `71f7681d57842257931efd7862cbe76a9b217b6396586dea8781507fd174663e` |
| Release | arm64 and x86_64 with empty entitlements | `9ad1537435272476c875831b89e4c9a63668483973ac24bc3d561c315ab15fcb` |

Debug puts the plugin in `Meshchan.debug.dylib`, which is linked by the
launcher and has SHA-256
`4a7ac45726a94a1cd6b6f73c56d91c6ec50dfe0d5bfbf87c6649d9eed5ddbd02`.
Release links it in the main executable. The signed bundles, configuration
receipts, and logs from this run are in the local ignored
`apps/meshchan_app/build/phase-2c2/` evidence directory.

### December 3 review fixes

- The release builder accepts Flutter's exact generated Darwin Swift package
  link and records it in the configuration snapshot alongside the lock-selected
  compilation input. The regression checks reject substitution by a directory,
  redirection to another package, a symlinked target directory, and any
  unrelated generated link.
- A submitted but unobserved scan can settle after definitive adapter loss
  when the native radio reports that it is no longer scanning. A transitional
  reset still keeps the stop pending, and a later scan gets a new callback
  source.
- The native notify fast path records the actual characteristic state. An
  unsolicited disable after a successful fast-path enable closes the write
  gate and preserves the rejected write's `notSubmitted` fact.

Using `/opt/homebrew/bin/python3` 3.15.2,
`PYTHONPATH=tool python3 -B -m unittest build_release_test release_materials_test`
passed 192 tests. The Swift state and channel harness reproduced both native
failures and passed all six groups after the fixes. In a fresh source copy,
Flutter 3.50.0 passed locked resolution and
`flutter --no-version-check build macos --release --no-pub --config-only`.
The builder captured the actual generated link and the lock-selected manifest
in its configuration and compilation evidence.

The vendored Dart `discoverGATT()` path now passes each characteristic's
handle to descriptor discovery, matching the pinned archive. The
[Pigeon regression test](../../third_party/bluetooth_low_energy_darwin/test/central_manager_impl_test.dart)
modeled the native lookup's `illegalArgument` response to a service handle
and verified that two distinct characteristics receive their respective
descriptors after the fix. From `apps/meshchan_app`,
`flutter test --no-pub --concurrency=1 --reporter expanded ../../third_party/bluetooth_low_energy_darwin/test/central_manager_impl_test.dart test/ble`
passed all 10 tests.

A create with a missing or malformed reply retains its generation-scoped
`cleanupForConnection()` handle and keeps new acquisition and detach blocked.
A versioned native rejection identifies the generation it refused before
arming. If no attempt reached the native gate, retirement fences that
generation against a later create before confirming release. If an attempt
was armed, cleanup waits for native release and retirement. A delayed success
after cleanup has begun cannot publish the connection.

If a native scan becomes active after Stop raced its pending start, the
backend sends one follow-up Stop and waits for an affirmative stopped
observation. The original scan remains fenced against discovery during
cleanup, and duplicate observations and Stop requests leave the follow-up
bounded.

Both failures reproduced with the injected fixtures before the fixes.
The updated Swift harness passed all six groups. From `apps/meshchan_app`,
`flutter test --no-pub --concurrency=1 --reporter expanded test/ble ../../third_party/bluetooth_low_energy_darwin/test/central_manager_impl_test.dart`
passed all 13 tests, including malformed and withheld create replies and
confirmed native rejection. Focused Dart analysis and formatting passed.

The Dart adapter faults on a gap in the native event sequence and suppresses
further notifications for connections affected by the gap. It continues to
process terminal and write submission evidence, including a terminal event
at the gap itself. The next connection has a fresh notification stream.
Darwin also retires a notification binding when a local disable is confirmed,
including an already-off characteristic. A delayed value error from that
binding is discarded. Errors following unsolicited subscription loss remain
visible to the owner.

The gap and delayed-error cases reproduced before the fixes. The updated
Flutter BLE and descriptor suite passed all 15 tests, and the Swift harness
passed all seven state and channel groups. Focused Dart analysis, formatting,
and diff whitespace checks passed.

Malformed and duplicate native messages also fault notification delivery for
the current connection. Dart preserves validated terminal and write
submission evidence across the fault. The Flutter fixtures reproduced later
notification delivery after a malformed payload, a mismatched peripheral,
and a duplicate sequence. After the fix, the BLE and descriptor suite
passed all 18 tests, including cleanup in each ordering.

Release recipe 58 now runs the pinned Flutter SDK's Dart plugin registrant
generator before App compilation. It keeps the registrant in configuration
evidence and rechecks the exact file reported by the App compiler depfile.
An independent Release build produced a real App kernel depfile listing the
registrant, and the compiler-input verifier matched its SHA-256 to the
prebuild snapshot. The build and materials regression suites passed 194
tests, including absent, changed, and aliased registrants and a changed
archived copy.

The local release build then failed the existing Mach-O path audit. Flutter
3.50 embeds an absolute `file:` URI for the generated Dart plugin registrant
in the App AOT binary. The same URI pattern was found in the December 2
Release bundle.

Recipe 59 temporarily adds the generated registrant's source directory to
the workspace package config for Xcode compilation. The original workspace
config is restored after Xcode exits. The locked package graph and the
native-hook cache stay at their workspace paths. Both slices of the
engineering Release App contain
`package:meshchan_generated_plugins/dart_plugin_registrant.dart`. The
standalone Mach-O path check passed for the AOT binary, and the native-hook
validator matched the App and CLI's bundled libserialport and SQLite
sections to the current hook outputs. In an isolated checkout,
`tool/build_release.py build --allow-dirty` and the independent
`tool/build_release.py check` both passed with version
`0.1.0-rc.1+10`. The unmodified product path audit passed for all
five App and three CLI Mach-O binaries. Code signatures, loaders, native
asset provenance, and the CLI SQLite probe also passed. All 196 Release
builder and materials unit tests passed with
`/opt/homebrew/bin/python3` (3.15.2). This engineering run did not
perform strict materials collection or the passive VM gate.

### December 3 passive VM acceptance

Run `20261203T092007Z-product-5510` used freshly built Debug and recipe 59
engineering Release Apps from the reviewed working tree, version
`0.1.0-rc.1+10`. The builds ran in that order in an isolated checkout with
locked dependencies. Effective Bluetooth usage text, native plugin and
channel symbols, deployment target, architectures, and ad hoc signatures
passed inspection. The Release product audit passed. The product runner
verified each bundle's signature again inside the VirtualMac before launch.

| Bundle | Executable SHA-256 | VM result |
| --- | --- | --- |
| Debug arm64 | `5c707a1f0e0cfd0db9c1ec03cfefa0198387f01debd6faeddccf7c85bfce68d0` | PASS |
| Release arm64 and x86_64 | `edc58b25f171940873569913f6d5d357f00ad63c2cedf45eb150cad1bde1f510` | PASS |

Both Apps reported `uninitialized`, authorization `unknown`, and zero
central and peripheral manager allocations at registration, offline
readiness, and before Quit. The runner confirmed `Storage ready` and
opened Device without listing or opening ports. Normal Command-Q closed
both processes with released resources, worker exit, zero pending
requests, and zero receive ports. Independent read-only SQLite checks on
the collected fixtures returned `ok`. The production CLI also reopened
copies of both closed fixtures, read settings, and closed storage. The
guest runner exited 0 and the host disconnected.

The local evidence is in
`apps/meshchan_app/build/phase-2c2/passive-vm.uY57Mb/`. It includes
`passive-vm-results.json`, `effective-bundles.jsonl`, the Release audit,
the guest startup and Device screenshots, and the fixture reopen logs.
The VM gate covers offline startup and shutdown on the bundles listed above.

### Native notification cutoff review follow-up

The Swift state and StandardMethodCodec harness reproduced delivery of a
successful value after a native notification error, a missing native value,
service invalidation, and local close. These callbacks had valid bindings and
consecutive sequence numbers, so Dart's event-sequence checks did not stop
them. The native handler now delivers successful values only while the
attempt is connected, usable, and the adapter is available. Bound error
observations and terminal release evidence still reach Dart.
[Native notification handler](../../third_party/bluetooth_low_energy_darwin/darwin/bluetooth_low_energy_darwin/Sources/bluetooth_low_energy_darwin/MeshchanBleState.swift#L443)

The unsubscribe fixture also reproduced a delayed error reaching the owner
between a new enable request and its confirmation. A retired binding now
stays retired until CoreBluetooth reports that the characteristic is notifying.
An already-notifying value can establish the binding before enable confirmation.
The fixture checks callback-confirmed and already-off disable, early and
confirmed value delivery, and successful writes after re-enable.

The fixture also reproduced a value callback reporting notifications off
while a local disable was still awaiting its state callback. The native
handler now discards those value callbacks and waits for the state callback
to settle the disable. The fixture verifies that the same connection can
still write and subscribe again, and that an unsolicited off-state callback
still reaches the owner and stops successful delivery.
[Unsubscribe regression](../../third_party/bluetooth_low_energy_darwin/tool/meshchan_ble_native_test.swift#L540)

All eight Swift state and channel groups and all 18 Flutter BLE and
descriptor tests passed. The focused run used an injected radio and did
not exercise hardware.

### Repeat the passive VM gate

Log in and unlock the configured guest. Run the
[product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
against each freshly compiled and signed bundle, from the repository root.
Use the existing private VM configuration and a fresh evidence root.

```sh
product() {
  /opt/homebrew/bin/python3 apps/meshchan_app/tool/macos_vm/host.py \
    --config "$MESHCHAN_VM_CONFIG" --evidence "$MESHCHAN_VM_EVIDENCE" "$@"
}
app_builds="$PWD/apps/meshchan_app/build/macos/Build/Products"
product prepare
product launch Debug "$app_builds/Debug/Meshchan.app" --verify-passive-ble
product action Debug snapshot
# Wait for Storage ready before continuing.
product action Debug nav Device
product action Debug key q command
# Wait for the process to exit before reading the shutdown receipt.
product settled Debug
product launch Release "$app_builds/Release/Meshchan.app" --verify-passive-ble
product action Release snapshot
# Wait for Storage ready before continuing.
product action Release nav Device
product action Release key q command
# Wait for the process to exit before reading the shutdown receipt.
product settled Release
product finish
/opt/homebrew/bin/python3 .agents/skills/macos-vm-gui-testing/scripts/vm.py \
  --config "$MESHCHAN_VM_CONFIG" disconnect
```

The option observes the real channel during normal root setup, after
the production runtime reaches offline readiness, and after normal
storage and worker shutdown before native Quit. The runner requires
ordered observations with state `uninitialized`, authorization
`unknown`, and both manager counters equal to zero at every stage.
It also verifies the exact signed App and the owned process arguments,
and requires normal Quit with resource release, worker exit, no pending
requests, and no open receive ports. Independently reopen each captured
`fixture/meshchan.sqlite` after Quit. The future BLE mode switch has its
own 2C.3 acceptance.

## Handoff and limits

2C.3 can listen to `events` before using `activate()`, `startScan()`,
and `stopScan()`. Keep a selected peripheral with its original scan
generation. Stop facts cover native discovery and its generation fence.
The root owner will still retire its own subscription, list, token and
gate reservation. Permission or adapter loss invalidates the future
selection mapping. Return to a new scan if the backend mapping is lost.

2C.4 owns the complete GATT open sequence, unambiguous Companion
characteristic selection, frame transport, and observed directional
capacity. 2C.5 owns the root/worker bridge, Prepare/Commit,
command-path admission, Session deadline ordering, and Quit integration
after active BLE work is available. The Device and Diagnostics entry
points still admit only the existing USB/TCP workflow.

Actual BLE scan, connection, pairing, device operations, RF and firmware
testing are outside this software run. The signed VM gate covers offline
application behavior in that environment. Host Bluetooth authorization and system PIN behavior,
the actual adapter and device path, and the 176-byte write/174-byte
receive boundaries remain for controlled device validation.
