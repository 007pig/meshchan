# Phase 2C.7 recorded BLE diagnostics validation

## Source and entry point

Phase 2C.7 starts from `ec575c913f5da15582bf5a91dbbacc821c740a43`
on `codex/phase-2c7-ble-recorded-diagnostics`. GitHub reported that
[PR #75](https://github.com/007pig/meshchan/pull/75) had merged into
`master`. The current remote `master` and the local tracking ref both pointed
to the merge. The second parent was the supplied 2C.6 head
`efbc45ab99c715a2845123271700d6a164567d72`, and the merge tree was identical
to that head. The starting plan, BLE contract, Device handoff, and directional
capacity disposition therefore matched the supplied source cut.

On **Device**, choose **BLE**, scan, wait for the scan to settle, and select a
Companion. **Diagnostics → Run** uses the same current typed selection as
Check. **Start and record** captures the target, operation, preset, overrides,
and content. Check options stay with Check. Preview is a separate offline
resolution. The worker resolves the captured request again before recording.
Navigation, previews, History, and export start no Bluetooth work.

The normal flow is the controller's BLE Prepare and Commit, worker recording
admission, `CoreStorage.record()`, then the production worker proxy, root
broker, and Session. Each admitted attempt has a fresh transport and the
finite task owns the Session inbox. A current selection lets the user ask to
Start. The ordinary App has no qualified command-path provider and shows
`commandPathUnverified` before record registration or opening the selected
Companion. Check, local release, a new scan, and relaunch do not provide
evidence of remote quiescence. Test injection exists only in owned fixtures.

The Diagnostics page displays the connection kind for a BLE selection and
captured attempt. The broadcast name stays on Device. A submitted Start, a
known rejection, an unknown Commit acknowledgment, and an observed matching
attempt have separate presentations. The matching attempt can still report
recorded facts after a lost acknowledgment. Task results, local acceptance,
release, registration, logical save, and final cleanup save remain distinct.
The history shortcut uses the committed run ID. The export path uses the
current applied History selection and publishes the Core-generated summary to
a new UTF-8 JSON file.

## Registration, admission, and release

The [ordering test][ordering] uses a worker isolate, real CoreStorage and
SQLite, the production broker, and a controlled backend. It holds the SQLite
registration transaction while a separate read-only connection sees no row.
The commit callback sees the prepared row through a separate connection. The
lazy factory observes the same committed row before constructing a proxy. The
test relay then holds the actual Open for that runtime and attempt at broker
ingress. Creation and connection counts stay at zero until Open is delivered.
The backend's own connect barrier observes entry with that same registration
still prepared. Cancel settles the same run and the backend retires before
the test verifies final cleanup and worker exit. The same test omits the
provider in its default-policy case and observes no registration, factory,
Open, or connection.

The [admission and save cases][admission] use controllable worker and bridge
barriers. They cover an expired or canceled Prepare, a known Commit rejection,
invalid parameters, a rolled-back registration, cancel after registration
before factory, Open or evidence-cutoff failure after registration, and a
sent Commit whose acknowledgment is lost. A registration failure retains
its failure state, no logical result, no required device cleanup, and
`notAttempted` later saves. Cancel after durable registration can retain a
record with an actual canceled logical outcome before any factory or Open.
The late matching snapshot test preserves the actual run facts after an
unknown acknowledgment. Another case keeps the successful logical result
visible while a held release retains the gate even after cleanup is
quarantined. A real SQLite logical-save failure keeps that in-memory result
and lets the final cleanup save settle independently. A released Check with
an unresolved Companion command continues to block the recorded Start.

## Headless integration and SQLite reopen

The [recorded BLE process gate][process] starts the production Device and
Diagnostics models, controller, worker isolate, proxy, broker, and finite
Session/task path. Its synthetic evidence comes from the existing 2C.6 fixture
worker, bound to the exact runtime, target, path, and one-minute cutoff. The
qualifying branch checks a Companion, waits for actual release, then starts
Ping and Responder explicitly with separate connections. An independent
read-only connection counted 0, 1, and 2 committed rows at native connection
creation, respectively. All three native connect calls and retirements were
observed. The ordinary worker is run separately with the provider omitted and
refuses both recorded starts with `commandPathUnverified` and zero new rows
or connections.

| Software case | Independent peer observation and App result |
| --- | --- |
| BLE-05, App initiates Ping | The peer decoded channel 17, route descriptor 66 and four path bytes, request ID 1, both endpoints, a 16-byte nonce, and all seven binary content bytes including zero and non-text bytes. It sent Pong on receive channel 29 from those decoded values with the endpoints exchanged. The App observed exact content, local write and Companion OK, and a successful application RTT of 5,689 µs in this run. |
| BLE-06, App runs finite Responder | After seeing the first queue read, the peer sent a nonmatching entry, a directed Ping, and a duplicate. It independently decoded the exact Pong on channel 17 with the configured return route and exchanged endpoints, the same request ID and nonce, and all seven binary content bytes. The App recorded one response attempt, one local confirmation, successful last-send facts, and `responseLimit`. |
| Unmatched or missing Pong | An actual local write and Companion OK without a matching Pong end at the response budget with no application RTT. Wrong channel, nonce, endpoints, and final content byte were tested in separate Pong entries. |
| Early matching Pong | An exact Pong arrived while the fixture held the native write. The App preserved the match and exact-content facts, then recorded `sendFailed` with no confirmed local acceptance or successful application RTT. |
| Responder and framing controls | An empty window completed at its duration with zero responses. Unrelated traffic and the repeated request produced no extra response. Both truncated channel-frame directions failed structurally with no successful content match or extra reply. |

During Ping release, the process read the run by ID through History after the
logical save and intermediate cleanup save had committed. The saved core
cleanup was pending and the gate was occupied. After release it read the
final settled row. Export published 2,953 UTF-8 bytes for both runs and left
those bytes intact on an existing-file collision. A separate export captured
the applied settled-state filter, page size one, and nonempty input cursor,
and wrote only the selected continuation row. The test checks the nested v1
allow-list and rejects secret fields and values, including their encoded
forms, in the actual file. It also checks diagnostic projections and persisted
JSON, where profile attribution remains valid. It excludes the profile ID
from both exports. The test-side exclusive publisher uses a same-filesystem
hard link. The separate VM run exercises the actual macOS Save panel and
publisher.

The worker and every fixture connection released on normal Quit. The Flutter
tester process exited successfully before a separate bundled Dart process
reopened the same directory. It verified the stored operation, finite result,
and final cleanup for Ping `8b49584bc556ce7cf79b6d4d30dff135` and Responder
`f53392d5d9d3f99eef01b3e167e7da75`, then compared the exported rows with a
fresh history projection. The default-policy directory independently reopened
with zero runs. The receipt and JSON files are under
`process/ble_recorded_final`. During the earlier all-App run, an independent
privacy query competed with the live SQLite owner and returned
`SQLITE_BUSY`. The process regression now reads raw persisted privacy
fields after normal owner close. The live History observation still uses
the production repository.

## Commands and toolchain

Validation ran on December 5, 2026 using Flutter 3.50.0 at
`/opt/homebrew/share/flutter/bin/flutter`, bundled Dart 3.14.0 at
`/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart`, and stable Python
3.15.2 through `/opt/homebrew/bin/python3`. The process runner resolved Python
to `/opt/homebrew/opt/python@3.15/bin/python3.15`. Locked dependency resolution
left `pubspec.lock` unchanged.

```bash
# Repository root. Use a new directory for each evidence run.
flutter_bin=/opt/homebrew/share/flutter/bin/flutter
dart_bin=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
evidence_dir="$(mktemp -d)"
"$flutter_bin" pub get --enforce-lockfile
"$flutter_bin" analyze --no-pub --fatal-infos
git ls-files -z --cached --others --exclude-standard -- '*.dart' \
  ':!third_party/bluetooth_low_energy_darwin/lib/src/api.g.dart' \
  | xargs -0 "$dart_bin" format --output=none --set-exit-if-changed
git diff --check

(cd apps/meshchan_app && "$flutter_bin" test --no-pub --concurrency=1 --reporter expanded)
for package in meshchan_core meshcore_link; do
  (cd "packages/$package" && "$dart_bin" test --concurrency=1 --reporter expanded) || exit 1
done
for gate in runtime device diagnostic tcp history ble_scan ble_bridge; do
  /opt/homebrew/bin/python3 "apps/meshchan_app/tool/check_${gate}_process.py" \
    --dart "$dart_bin" --evidence-root "$evidence_dir/$gate" || exit 1
done
/opt/homebrew/bin/python3 apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$flutter_bin" --dart "$dart_bin" --evidence-root "$evidence_dir/ble_recorded"
```

| Check | Result |
| --- | --- |
| Locked dependency resolution, fatal-infos workspace analysis, 297 Dart source formats, relative Markdown targets, and diff checks | Passed. |
| App suite, including Diagnostics, BLE admission and command path, History, export, and Quit | 612 passed. |
| Meshchan Core and MeshCore Link suites | 364 and 377 passed, respectively. |
| Existing runtime, Device, diagnostic, loopback TCP, History, BLE scan, and BLE bridge process gates and new recorded BLE gate | Passed. Confirmed independent database reopen where applicable. |

The native adapter source was outside the change and its native-only
regression script was not run.

## Signed macOS VM and separate GUI fixture

Use the [product VM runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
on the configured guest. From `apps/meshchan_app`, build the ordinary App
with `flutter build macos --no-pub --debug` and
`flutter build macos --no-pub --release`. Preserve the two ordinary bundles
in separate directories. Verify both with
`codesign --verify --deep --strict --all-architectures`. Launch each under the
product runner with `--verify-passive-ble` and use
`ble_recorded_scenario.py MODE passive` with the same configuration and evidence
arguments as `host.py`. At the supported 800 by 632 minimum, the guest
checked disabled Start before valid selection, empty History,
retained BLE mode, and normal Save/Quit. Both builds reported zero central
and peripheral allocations at registration, offline ready and before Quit.

For the distinct no-hardware build, create an empty preset fixture with
`dart run tool/ble_recorded_storage.dart seed DIRECTORY`. Build
`flutter build macos --no-pub --debug --target tool/ble_recorded_gui.dart`.
The alternate entry point lives in `tool/` outside the ordinary App. It uses
the production controls, native export, and Quit integration with the synthetic
peer and test worker. Preserve and strict-verify it separately. Launch it
as `DebugDevice` with `--fixture-source DIRECTORY` and run the scenario stages
in order.

1. `select` scans, selects the synthetic Companion, and opens Diagnostics.
2. `ime-preedit` enters real Pinyin from guest keycodes. Review the retained
   original screenshot and focus JSON before `ime-commit --visual-confirmed`.
   The test observed marked `zhong wen` and candidate `中文`. Mouse Start and
   Command-Q deferred during composition. One natural Space committed the
   candidate and the original Latin source was restored.
3. `ping` and `respond` use the actual Start control and verify the corresponding
   result, release, final save, navigation retention, and History shortcut.
4. `export` uses the real Save panel to publish a new file.
5. `quit` uses normal Command-Q and checks that both connections, the worker,
   and the App actually exited or released. Run `host.py finish` to close the
   guest executor. A separate `dart run tool/ble_recorded_storage.dart reopen
   COLLECTED_FIXTURE_DIRECTORY` verifies the closed storage and summary.

Guest run `20261205T160204Z-product-23119` used macOS 27.2.1 (26B131)
and completed with executor status zero. The GUI fixture saved Ping
`c44109fd898824a47b218693fcf5b5e0` and Responder
`37146d0242060166062a4dc07f8b8f06`. The native Save panel produced
`ble-recorded-summaries.json` with the two persisted IDs. The independent
reopen verified the exact operations, logical results, saved final cleanup,
and both exported rows. Collected screenshots and focus records include
`diagnostic-preedit.png`, `diagnostic-deferred-start.png`, `ping-logical.png`,
`respond-history.png`, and `file-published.png` under `vm/DebugDevice`.

The ordinary final bundles repeated the passive checks in guest run
`20261205T162036Z-product-34104`. Both finished normal Quit with resources
released, worker exited, zero pending requests, and zero open receive ports.
An independent read-only SQLite check verified each saved offline draft.
The guest executor exited zero and the SSH control session disconnected.
See `vm-final-passive` for screenshots, accessibility snapshots, and receipts.

The final ordinary bundles and test fixture passed strict signature
verification. The final ordinary bundles also passed the product identity
check for `org.meshchan.meshchan`, `0.1.0-rc.1`, build 10. The incremental
Debug build made directly after the alternate entry point failed strict
verification at `App.framework`. Moving that generated bundle aside and
rebuilding the ordinary Debug bundle restored a valid seal.

| Bundle | Architectures | Executable SHA-256 | Dart artifact SHA-256 |
| --- | --- | --- | --- |
| Ordinary Debug | arm64 | `c985da0e2e493bafe5fd83794ffc1a33998845664e3b173a27675016af96f07e` | `efaa9776c7be48c4db145cdf3e8dcdeeab31a7a8226912be04dd69fa51fa5a81` |
| Ordinary Release | arm64, x86_64 | `5db51fb91fa8b1098432b5c6c6feb9d310e9d0c9b05ed70dfb4d1213c5a56533` | `688c7585c8a92d7cf5ff1ef758b3eafc703c480ed6dea45485ca577903320891` |
| Synthetic BLE GUI fixture | arm64 | `322ac597a8beab16370f4b652c7c910fc96de6f5ebfbfcd1d5fc820e08e54dbf` | `35cf0aab47ad7931f2d4d9705d80164ef12be516106c508a915ed238e13c5162` |

Debug copies identify their `kernel_blob.bin`. Release identifies the compiled
`App.framework/App`. The 168-entry `production-sources.sha256` has SHA-256
`3934e31e18c293d491ebb51996a4600ea2000afa36c044d2812ea7170abc739f`. The
three extra fixture build sources are in `gui-fixture-sources.sha256`, with
SHA-256 `d1d06852f3ab01bf662604d89cc7f4dc58ecb93200122192edefd73bb86f9897`.
The signed bundle artifacts, screenshots, logs, owned SQLite fixtures, and
published summaries are archived under `build/phase-2c7/20261205-recorded-ble`
on the local build volume.

## Hardware scope and handoff

The stock Heltec V4.3 Companion v1.19 result from 2C.4 is unchanged. Outbound
`SIGN_DATA` verified full frames of 173, 174, and 176 bytes. Inbound delivered
full frames of 33 and 173 bytes. At ATT MTU 176, the 174-byte inbound case
delivered 173 bytes and Session rejected the incomplete frame. A 174-byte TX
Read stays unverified. These are directional full-frame lengths. BLE-07
remains open.
[2C.4 capacity disposition](phase-2c4-ble-gatt-transport.md#acceptance-disposition)

2C.8 covers the remaining cross-module exception and lifecycle matrix. Phase
2C.9 owns physical pairing, radio round trips, directional capacity through
the formal signed App, and production command-path procedure qualification.
[Acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix)

[ordering]: ../../apps/meshchan_app/test/ble/ble_recording_order_test.dart
[admission]: ../../apps/meshchan_app/test/ble/ble_start_admission_test.dart
[process]: ../../apps/meshchan_app/tool/check_ble_recorded_process.py
