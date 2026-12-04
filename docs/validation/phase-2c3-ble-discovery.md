# Phase 2C.3 BLE discovery and explicit selection

## Source and scope

The checkout started clean on `master` at
`a58ebfa70f67dc50bc1bb314f436dc8a98cbc718`, the merge of PR #71. The
[2C.2 record](phase-2c2-ble-backend.md) covers the original Darwin backend.
This step covers the production App root, Device model, worker reservation,
and the bounded Darwin discovery path. The Flutter façade and platform
interface stay at the locked 6.2.1 baseline with the controlled Darwin
derivative described in its [source record](../../third_party/bluetooth_low_energy_darwin/MESHCHAN_SOURCE.md).

The Device model supports an internal BLE mode. The visible Device selector
continues to offer USB and TCP. `DeviceModel.bleTarget` carries the current
explicit choice while `selectedTarget` projects a target that can run Check
or a recorded diagnostic. The worker and shared default factories continue
to admit only the implemented USB and TCP business paths. Full BLE controls
are scheduled for 2C.6.

## Admission, deadlines, and release

The [App root](../../apps/meshchan_app/lib/main.dart) creates the Darwin
backend and a [BLE discovery owner](../../apps/meshchan_app/lib/ble/ble_discovery.dart).
The owner binds a passive observer to the runtime. Only a granted, still
current Scan can activate Bluetooth. `RuntimeController.startBleScan()`
captures the monotonic cutoff immediately after its synchronous admission
checks. The ten-second budget includes the wait for the worker grant,
activation, authorization, readiness, native start, and discovery. Events
and continuations check the same cutoff, including when a timer wake is late.
Asynchronous adapter reads are fenced by the revision of the latest adapter
event and the order of applied reads.

The [worker](../../apps/meshchan_app/lib/runtime/worker.dart) acquires the
shared `DeviceGate` and installs its complete `_deviceWork` barrier before
sending `BleScanGranted`. The [controller](../../apps/meshchan_app/lib/runtime/controller.dart)
matches the grant to the pending request and checks the runtime, cutoff,
and host freeze. `BleDiscoveryBinding.admit()` is the synchronous root
acceptance point. It checks root resource ownership and clears the old
mapping and selection before publishing the new scan. A canceled or stale
grant settles only its own unused reservation. A resource conflict with
unconfirmed release keeps device admission blocked.

Stop closes discovery immediately, cancels the work timer, and proceeds
independently of pending method replies. Before native submission, retired
continuations cannot submit the scan. After submission, the matching native
generation needs affirmative stopped and observer-settled evidence from a
reply or terminal event. Native explicitly fences a not-yet-received
generation only when it can establish an idle radio state. A generic
`invalidHandle` remains insufficient release evidence. The first Stop starts
the independent ten-second release observation. If it expires, the worker
holds the matching gate in quarantine and retains the work barrier. Later
positive evidence can settle that same reservation. A late reply cannot
reopen discovery or affect another lease.

A healthy scan with its installed barrier allows offline operations and the
existing draft, profile, and settings decision workflow. An open decision
freezes new admission. Cancel Quit leaves an admitted scan on its original
cutoff. Once Save succeeds or Discard is confirmed, shutdown records intent,
retires the mapping, and initiates root Stop before worker close waits on the
scan barrier. Successful Quit requires root release and observer retirement,
the worker and SQLite release acknowledgement, and actual worker exit.
The controller retains its separate 30-second default Quit observation.
Flutter and AppKit exit requests share the same coordinator and detach the
Darwin channel only after these facts and export settlement are known. Host
failure or worker loss retires root discovery and starts cleanup. Worker
exit alone leaves SQLite ownership unconfirmed.

## Candidate retention and the 2C.4 handoff

Only the Companion/NUS service `6E400001-B5A3-F393-E0A9-E50E24DCCA9E`
is scanned. The production CoreBluetooth peer index applies the 64-identity
limit before allocating handles and retaining peripheral objects. Swift
state independently bounds its candidate set. The root keeps at most 64
rows, publishes immutable snapshots, and coalesces updates. An existing row
can update at capacity. Rows have stable identities within one scan and
name and RSSI are local display values. A normal stop keeps the current
mapping and reports a frozen list, including an empty one.

`DeviceModel.selectBle(candidateId)` is the explicit token mint. Repeating
the same choice rotates the token. Clear, leaving BLE mode, a newly admitted
scan, adapter or authorization loss, reset, mapping loss, backend fault, and
runtime retirement invalidate the applicable choice. A normal connection
attempt close leaves a still-valid mapping usable. Row IDs and tokens are
distinct; neither names nor RSSI participate in identity checks. Candidate
data and selection tokens stay at the App root and out of runtime messages,
storage, diagnostics, and safe export.

For 2C.4, use `RuntimeController.resolveBleSelection(BleTarget)` to obtain a
root-local `BleSelectionScope` containing the runtime generation, scan
generation, and native peripheral handle. A null result means the target is
invalid. Successful lookup requires a valid mapping and confirmed scan
release at the root. The worker gate separately settles the matching
reservation. Before opening a connection, acquire the attempt's worker
lease, check current runtime and root exclusivity, and revalidate the mapping
with the same token. `RuntimeController.invalidateBleMapping(scope)` can
apply positive evidence of loss for that scope. It cannot revoke a newer
scan. A valid lookup establishes discovery scope only. GATT, pairing, frame
capacity, device authentication, and Session readiness have their own gates.

The deterministic seams are an injected `BleBackend`, monotonic
`BleDiscoveryClock`, production Darwin channel with an isolated messenger,
and the real RuntimeController/WorkerDispatcher and owned SQLite fixtures.

## Software validation

The host was arm64 macOS 27.2.1 (26B131), with Xcode 27.2 (27B52).
The Homebrew SDK was Flutter 3.50.0 stable
(`ab2912035e160d9cad6306df307576da6128ebdb`), with bundled Dart 3.14.0.
Python was `/opt/homebrew/bin/python3` 3.15.2. The commands below use the
installed toolchain and the repository's existing lockfile.

| Check | Command and result |
| --- | --- |
| Locked dependencies | `/opt/homebrew/share/flutter/bin/flutter pub get --enforce-lockfile` passed from the workspace root. The root lock and manifests stayed byte-identical. |
| Format and analysis | `dart format --output=none --set-exit-if-changed` passed for all 18 changed Dart files. `flutter analyze --no-pub --fatal-infos` passed from the workspace root. |
| BLE App coverage | `flutter test --no-pub --concurrency=1 --reporter expanded test/ble` passed 61 tests from `apps/meshchan_app`, including 19 root discovery tests. The production channel fake covers caps, sequencing, readiness, stop races, release quarantine, and token validity. The isolate tests exercise the real worker and SQLite with the full draft/Profile/Settings Save, Discard, and Cancel matrix. |
| App regressions | `flutter test --no-pub --concurrency=1 --reporter expanded` passed all 358 tests. The focused run of `device_widget_test.dart`, `diagnostic_worker_test.dart`, `device_quit_test.dart`, `runtime_shutdown_test.dart`, `runtime_timeout_test.dart`, and `host_bootstrap_test.dart` passed 41 tests. A follow-up run of `runtime_shutdown_test.dart` passed all four cases after the final deadline fix. |
| Native boundary | `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` passed 10 groups with the actual Swift state, codec, and production peer index. It covers the candidate cap, old radio generations, conditional stop fencing, and preexisting notification cutoff tests. |
| BLE lifecycle process | `python3 apps/meshchan_app/tool/check_ble_scan_process.py --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart` passed. The owner observed the held gate and SQLite before stop settlement, then actual worker exit and closed client ports. A separate process reopened the fixture and verified exact draft text, ID, and revision. |
| Existing process gates | `check_runtime_process.py`, `check_device_process.py`, `check_diagnostic_process.py`, and `check_tcp_process.py` in `apps/meshchan_app/tool` passed serially with the same `--dart` path and separate `--evidence-root` directories. They exercised ordinary offline ownership, Device Check and diagnostic lifetimes, and the default TCP factories on owned loopback. |

These software fixtures exercise the application, isolate, storage, and
channel boundaries without real advertising, Bluetooth permission prompts,
pairing, or RF.

An initial full run found that the model change had blocked explicit USB
metadata refresh in TCP mode. The existing behavior was restored. The
diagnostic target test now verifies that an in-flight lease blocks reselection
and that selection works after release. A subsequent run found a race between
the worker-exit timeout and the timer that clears pending requests. The exit
timeout now records the same terminal fault before returning. The full-suite
result above includes those fixes.

## Signed App builds and passive VM run

The inputs for these builds are recorded in `source-files.sha256`, with
SHA-256 `b5e6a9f7733a56872a859e957f9973066e0754557290cda572e63534c0ec6a42`.
The manifest lists changed production, test, and tool files against the
base commit above. The builds use product version `0.1.0-rc.1+10`.

From `apps/meshchan_app`, `flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release` passed in that order. Both complete
bundles passed `codesign --verify --deep --strict --all-architectures` on the
host and in the guest. The version check, effective plist, and Mach-O load
commands confirmed `org.meshchan.meshchan`, build `10`, short version `0.1.0`,
minimum macOS `12.0`, the Bluetooth usage description, and the production
backend channel and CoreBluetooth linkage. Both bundles have ad hoc
signatures. These are engineering builds from the working tree.

| Bundle | Architectures | Executable SHA-256 |
| --- | --- | --- |
| Debug | arm64 | `e76d0a3657638f6723c3888551a68b450d1f85e6889c488b468ccf03f48b5e9d` |
| Release | arm64, x86_64 | `f91b5b66007b8b14de525769f8b94e9d82d54be56d03f2cd5f05cf87215070f7` |

Debug links the production plugin in `Meshchan.debug.dylib`, SHA-256
`b0b3a4c9b2bd498d36786ed80e87946d8194f30bc4f33aa5171dd63de55d2f5d`.
Release links it in the main executable.

On December 3, 2026, the configured arm64 guest completed run
`20261203T194103Z-product-8648` with both exact bundles. The
[product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
used `launch ... --verify-passive-ble`, verified `Storage ready`, navigated
to Device, and observed that it had not listed or opened ports. The guest
sent normal Command-Q for each owned fixture. The `registered`,
`offlineReady`, and `beforeQuit` receipts each showed `uninitialized`,
authorization `unknown`, and zero central and peripheral allocations.
Each exit had root and SQLite release, actual worker exit, no pending
requests or receive ports, and an independently observed app process exit.
Host-side `sqlite3 -readonly` separately reopened both collected fixtures.
`PRAGMA quick_check` returned `ok` and `PRAGMA user_version` returned `1`.
The product CLI also opened copies of both fixtures with `settings show
--json` and closed them successfully.
The guest runner exited with status `0` and disconnected.

Local evidence is under
`apps/meshchan_app/build/phase-2c3/evidence.6hxhB9/`. It includes the source
hash manifest, signed bundle inspection, serial test logs, native and
process results, VM AX snapshots and Device screenshots, and the shutdown,
allocation, and independent reopen receipts.
`git diff --check`, whitespace checks for new files, and 15 changed local
links and anchors passed.

## Scan quarantine review follow-up

Two regressions reproduced before the fix. Canceling a dirty-draft Quit
during scan quarantine left the decision active after late release. An
offline error from an already-admitted request could also leave the runtime
faulted after the scan lease settled. The worker now allows the matching
decision to end while the quarantined lease still blocks admission. It
projects the scan fault from that lease and keeps request errors independent.

`flutter analyze --no-pub --fatal-infos` passed from the workspace root.
From `apps/meshchan_app`, the following serial run passed all 139 tests,
including both regressions:

```sh
flutter test --no-pub --concurrency=1 --reporter expanded \
  test/ble test/device_dispatcher_test.dart test/device_quit_test.dart \
  test/diagnostic_quit_test.dart test/runtime_test.dart \
  test/runtime_shutdown_test.dart test/runtime_timeout_test.dart test/export_test.dart
```

The signed bundle hashes and VM receipts above identify the earlier
working-tree build. A fresh full App suite, signed build, and VM run are
deferred to pre-PR validation for this follow-up.

## Quit admission and scan cancellation review follow-up

Two additional races reproduced before the fix. If the worker quarantined
the scan before granting a Quit decision, its rejection left the host's
provisional decision active even after scan release. A stale cancellation
could also discard a newer scan while its grant was in transit. The
controller now clears the matching provisional decision on an authoritative
worker rejection and retains the freeze when the outcome is unknown. A scan
stop from the worker applies only to the matching request after worker lease
validation, including when the grant is still in transit.

Workspace analysis and Dart formatting passed. The following run from
`apps/meshchan_app` passed all 199 tests, including the two reproduced races,
unknown decision outcomes, and cancellation with a matching delayed grant:

```sh
flutter test --no-pub --concurrency=1 --reporter expanded \
  test/ble test/device_dispatcher_test.dart test/device_quit_test.dart \
  test/diagnostic_quit_test.dart test/runtime_test.dart \
  test/runtime_shutdown_test.dart test/runtime_timeout_test.dart test/export_test.dart \
  test/draft_departure_regression_test.dart test/profiles_test.dart
```

## Unavailable RSSI review follow-up

The macOS SDK documents `127` as CoreBluetooth's unavailable RSSI sentinel.
The native state and codec regression reproduced a repeat advertisement
publishing `127` after a measured reading. The native peer now represents the
sentinel as missing. The Dart regression confirms that the omitted field
updates the original candidate row without changing its identity.

The native harness passed all 10 groups, and `flutter test --no-pub
--concurrency=1 --reporter expanded test/ble` passed all 67 tests from
`apps/meshchan_app`. Workspace analysis and format checks also passed.

## Quit started during scan quarantine

Before the fix, late native release could reopen ordinary admission while a
Quit prompt that started during scan quarantine was still open. The Quit
coordinator now reserves a document decision in this recoverable scan state.
That decision holds ordinary admission closed across release. A matching
final save can use healthy SQLite while the scan gate is still quarantined.
Shutdown continues to wait for confirmed scan release. Continue Editing
ends the decision and lets the remaining resource gates determine admission.

The [same serial test selection](#quit-admission-and-scan-cancellation-review-follow-up)
passed all 203 tests. The new cases cover late release during the prompt,
Continue Editing, and saving draft, profile, and settings edits before scan
release. Workspace analysis, Dart formatting, and `git diff --check` passed.

## History export recovery and native scan fence review follow-up

Both regressions reproduced before the fix. Scan quarantine now cancels
pre-writer export work and blocks new export jobs until the worker admits
ordinary work again. The late-release regression confirms that a new export
writes and publishes a summary after recovery. Terminal faults and explicit
shutdown still stop export admission permanently.

A native stop fence for a newer missing start now retires the previous scan's
candidates and radio peer handles. Native connection admission requires a
candidate from the latest generation. The harness covers rejection of the old
peer, rejection of the delayed start, and callback source rotation on the
next scan.

The native harness passed all 10 groups. From `apps/meshchan_app`, the
following run passed all 119 tests. Workspace analysis, Dart formatting,
and `git diff --check` also passed.

```sh
flutter test --no-pub --concurrency=1 --reporter expanded \
  test/ble test/export_test.dart test/history_test.dart \
  test/history_worker_test.dart test/device_quit_test.dart
```

## Passive BLE startup failure review follow-up

With a passive production BLE binding, the rejected-spawn regression
reproduced `cleanupUnconfirmed` while its listener cancellation was pending.
The runtime now reports native ownership separately from the pending local
cancellation. Shutdown still requires observer retirement, as verified
with a bootstrap failure whose passive listener cleanup is deliberately held.
The regression fixtures made no native BLE requests.

Workspace analysis, Dart formatting, and `git diff --check` passed.
The following run from `apps/meshchan_app` passed all 101 tests:

```sh
flutter test --no-pub --concurrency=1 --reporter expanded \
  test/runtime_shutdown_test.dart test/runtime_test.dart \
  test/runtime_timeout_test.dart test/host_bootstrap_test.dart test/ble
```

## Final pre-PR validation

The December 3, 2026 run used the locked Flutter 3.50.0 stable SDK and bundled
Dart 3.14.0, Python 3.15.2, and Xcode 27.2. The recorded source manifest has
SHA-256 `18597fda91450e42ef807a02397bc5b2ee5639a9e9ebf7eeb725dd5c9c6c734d`.
It covers the changed App and Darwin code, tests, and tools after all review
fixes. Local evidence is under `apps/meshchan_app/build/phase-2c3/pre-pr.yKd2Ia/`.

| Check | Result |
| --- | --- |
| Dependencies, formatting, and analysis | `flutter pub get --enforce-lockfile`, strict Dart formatting for all 20 changed Dart files, and `flutter analyze --no-pub --fatal-infos` passed. The lockfile stayed byte-identical. |
| Native boundary | `third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh` passed all 10 Swift state and StandardMethodCodec groups. |
| Complete App suite | `flutter test --no-pub --concurrency=1 --reporter expanded` passed all 370 tests from `apps/meshchan_app`. |
| Owned process gates | The runtime, Device, diagnostic, TCP, and BLE scan `check_*_process.py` scripts passed serially with Flutter's bundled Dart and separate evidence roots. |
| Signed App builds | `flutter build macos --no-pub --debug` and `flutter build macos --no-pub --release` passed in order from `apps/meshchan_app`. Both engineering bundles passed strict signature verification, version and deployment target checks, and CoreBluetooth linkage inspection. |

| Bundle | Architectures | Executable SHA-256 | Dart program artifact SHA-256 |
| --- | --- | --- | --- |
| Debug | arm64 | `89d8f29021d894fd7b6959c571aeee8c5758af0b716084a17c8f3f121f5c85af` | `e9b785f91757db24b689ae65bf0c19fb3bc25f38e91238059e1d3322de0f7847` |
| Release | arm64, x86_64 | `c950e9992855ab9fb9101fa022751ebf00752281d8485a02bf1809837511c918` | `01db9b3c1e277e5b9f0aa3bba9502a673351c9cec464beb07cd0101c4919f526` |

The arm64 guest completed product run `20261203T212033Z-product-11919` with
both exact bundles. For both builds, the runner observed offline readiness,
Device navigation, and normal Command-Q. At registration, offline readiness,
and before Quit, both Bluetooth manager allocation counters were zero. Each
shutdown reported resource release and actual worker exit, with zero pending
requests and receive ports. Independent `sqlite3 -readonly` checks returned
`ok` with schema version `1`, and the product CLI reopened both copied
fixtures. The guest runner exited with status `0` and disconnected.

## Remaining acceptance

The passive VM run covers offline startup, Device navigation, and normal
Quit on the signed bundles above. The internal BLE mode is exercised by
the production-model tests. Visible BLE mode switching, active scanning,
and active-scan Quit on a real adapter remain open for the product UI and
authorized hardware gates. Real macOS TCC states, system pairing, connection
and transfer capacity, and active-connection Quit remain open. The
[acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix) retains
these subitems under their respective steps.

Separate full Link, Core, and CLI suites were deferred because the patch
changes the App and its controlled native derivative. Workspace analysis,
the full App suite, and the owned process gates cover the affected callers.
