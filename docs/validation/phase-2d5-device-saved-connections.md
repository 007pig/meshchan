# Phase 2D.5 saved connections on Device

December 12, 2026. Clean master baseline
`f16173a71aed69a2639342201fa0f00296c972e7` (PR #83).
See the [plan](../releases/phase-2d-plan.md), [worker contract](phase-2d4-connection-storage-worker.md)
and [user steps](../../apps/meshchan_app/README.md#saved-connections-2d5).

## Selection and persistence

**Device → Manage connections** scrolls to the local list. New and Edit use
separate text controllers. The list reads three rows per page and seeks a new
ID using exclusive cursors. Opening a row replaces the current choice.
Only **Use this configuration** for TCP, a fresh exact USB path click or a
current frozen BLE row click can publish a saved source. A connection edit
suspends the matching choice, then requires confirmation again on success.
Deleting the source clears that choice. Manual input stays separate.

The shared coordinator resolves pending connection edits before pausing
ordinary admission for the existing Quit decision. Startup requests restore
once alongside draft loading. An empty restore enters manual mode under the
session's existing load token. A deleted choice cannot reactivate old manual
input. No schema, transport protocol, recording format or preset changes.

## Automated evidence

Both [widget workflows](../../apps/meshchan_app/test/saved_connections_test.dart)
and [controlled actions](../../apps/meshchan_app/test/connection_actions_test.dart)
drive the App with a RuntimeController, an isolate running WorkerDispatcher
and temporary SQLite. The [shared worker fixture](../../apps/meshchan_app/test/support/connection_worker.dart)
can stop a transaction or retain a reply independently of the UI.

| Plan rows | Observations |
| --- | --- |
| USE-00/01/02, USB/TCP/BLE-01 and -04 | Empty launch, three types, duplicate names, off-page restore, type replacement, canceled and committed edits, manual copy, unrelated and matching deletion, separate pointer and candidate, normal Quit and independent reopen. The rename kept the ID. USB and BLE required new explicit discovery and a click after restart. |
| TCP-06/08, desktop | Both routes back to manual TCP preserved only typed values. Invalid hosts, signs, newlines and out-of-range ports produced no writes. Covered exact spaces, multiline Unicode, emoji, null and empty hints, Tab, mouse, marked text, Save, navigation and canceled Quit. The full 440 × 720 App test exposed a wide navigation header and a Diagnostics button row. The compact rail and wrapping buttons fixed both. |
| USE-03 | Held create, edit, confirmation and deletion, rejected each and retried. A failed list reload after commit required only a read retry. A lost edit reply timed out as unknown. Reopening after release found the committed rename. Checked classified notices against private markers. |
| RACE-01/05/07 | Retained mutation replies blocked both next actions. A confirmed but unpublished choice never became executable during edit or deletion, including failure. A controlled Check held at Open and recorded Ping held at Close kept their own targets. Each had one factory, Open and Close, with zero and one stored runs respectively. |
| RACE-02/03/04 | Delayed restore, list, Open and duplicate replies did not supersede newer actions. Manual withdrawal before the confirmation gate kept the old pointer. After commit it kept the new pointer. Neither published a target. |

The three-launch offline workflow counted one restore per launch, 1/0/1
explicit row reads and 7/1/0 writes including confirmation. Each launch had
zero enumerations, transport factories, Opens, Closes, BLE backend calls and
stored runs. Explicit Refresh, Scan and a fixture Check provided positive
controls. No Start entered the offline worker. No registration path was
invoked. DNS and sockets are downstream of transport creation, with local
syntax checks in [Link](../../packages/meshcore_link/lib/src/connection_target.dart).
These are dispatch and factory observations, without system-wide tracing.

## macOS guest

Used the [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
with the existing VirtualMac2,1 guest, macOS 27.2.1, SIP enabled, and
`DebugDevice --verify-passive-ble`. Each prepare used a fresh directory
under ignored `build/phase-2d5/`. B and C used the complete closed fixture
from the preceding run via `--fixture-source`. Each normal Command+Q was
followed by settled, finish and independent `sqlite3 -readonly` inspection.
See each session.json and DebugDevice/reopen.txt, original screenshots,
focus records and app.stdout outside Git.

| Run | Guest PID | Result |
| --- | --- | --- |
| A | 4169 | Created USB, BLE and TCP, opened and applied TCP, deleted USB without displacing TCP, canceled Quit during rename, saved and quit without applying again. Two rows remained. The pointer matched Lab renamed, Lab.Invalid. port 4242. |
| B | 8483 | Restored the pending TCP with exact spelling. Device and Diagnostics showed disabled Check and Start in screenshots. Canceled deletion, then confirmed it. Only BLE remained and the pointer was null. |
| C | 10082 | Manual input, no selected port and no candidate on launch. Opening the retained BLE row showed the hint Study window, pending with no selected device. Pointer still null. |

All three reported release and worker exit, zero pending requests and receive
ports, quick_check ok and zero runs. The BLE row ID matched across all copies.
At registration, offline ready and before Quit both manager allocation counts
were zero and authorization remained unknown. No permission dialog appeared.
No Refresh, Scan, Check or Start was used. Fixture markers were absent from
App stdout and stderr. Native window geometry clamped the 440 request to
800 × 720. Inspected that layout and 1200-wide screenshots. The smaller
440 × 720 measurement is from Widget tests.

For A, guest keycodes produced underlined `zhong wen` in the BLE name.
Reviewed the preedit image and focus JSON before Space. Both PIDs were
4169, SCIM.ITABC was active, selection was [9, 0] and 中文 was first.
Natural Space committed 中文 with selection [2, 0]. Restored the US input
source. The committed name survived all three closed database checks.

## Builds and reruns

Used Flutter 3.50.0, Dart 3.14.0, and `/opt/homebrew/bin/python3` 3.15.3.
The source and Debug app were 0.1.0-rc.1+10. The first
`flutter build macos --no-pub --debug` stalled in clang-stat-cache.
Stopped that build and ran the Runner scheme with fresh derived data.
All deployed bundles passed deep strict verification for all architectures
on the host and guest.

| Runs | Executable SHA-256 prefix | Kernel SHA-256 prefix | Scope |
| --- | --- | --- | --- |
| A | b747d158d1e90ab3 | db4a816b26b00cbe | First successful Debug build |
| B, C | d7c80f07fbcb6c3c | a6236f8d765346ba | Diagnostics wrapping fix. The incremental outer signature was stale. Verified App.framework, renewed the outer ad hoc signature on a separate copy and verified again. |

A draft regression caught missing marked-text feedback. Restored the original
draft Save dispatch and kept the Device composition check local to Device.
An early suite also stalled in teardown after a successful Quit. That test
process was interrupted. The fixture now skips awaiting an already closed
runtime a second time outside the Widget clock. Only clean reruns count.

## Final verification

Rebuilt after the draft fix in a fresh directory. All three final runs
used the same verified executable (SHA-256 prefix `799794ea3b5765a2`,
kernel `01c4b3254e46d9c1`). The first run repeated real Pinyin input.
Command+Q during preedit retained the focused marked text and first
candidate. Reviewed both screenshots and matching PID 10990 before Space.
The renamed TCP was saved with Command+S after canceling a dirty Quit.
The Widget suite also held a save during Quit, both from the editor and
from the Quit dialog, and checked the same ID and final name after release.
Delayed list and Open failures were tested alongside delayed successes.

Reproduce from the root with Flutter on PATH. Use a new derived data
directory and process evidence directory on each run.

```sh
flutter pub get --enforce-lockfile
(
  cd apps/meshchan_app
  flutter test --no-pub --concurrency=1 -r expanded \
    test/saved_connections_test.dart test/connection_actions_test.dart
  flutter test --no-pub --concurrency=1 -r expanded \
    test/app_test.dart test/device_widget_test.dart test/connection_session_test.dart \
    test/runtime_test.dart test/diagnostics_test.dart test/diagnostic_admission_test.dart \
    test/ble/ble_scan_runtime_test.dart test/ble/saved_ble_admission_test.dart \
    test/ble/saved_ble_withdrawal_test.dart test/profiles_test.dart \
    test/draft_departure_regression_test.dart
  flutter build macos --no-pub --debug --config-only
  derived="$(mktemp -d /private/tmp/meshchan-2d5-build.XXXXXX)"
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    COMPILER_INDEX_STORE_ENABLE=NO build
  codesign --verify --deep --strict --all-architectures "$derived/Build/Products/Debug/Meshchan.app"
  flutter test --no-pub --concurrency=1 -r expanded
)
flutter analyze --no-pub --fatal-infos
PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH" \
  /opt/homebrew/bin/python3 apps/meshchan_app/tool/check_runtime_process.py \
  --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  --evidence-root "$(mktemp -d /private/tmp/meshchan-2d5.XXXXXX)"
git diff --check
```

Final results under `build/phase-2d5/` (ignored):

- `final-A`, `final-B`, `final-C` (PIDs 10990, 14209, 15504) repeated the
  table above. Each release and exit receipt passed, with zero pending
  requests and receive ports. All nine passive samples had zero allocations
  and unknown authorization. Independent read-only checks returned 2/1/1
  rows, matching TCP/null/null selection, an unchanged BLE ID and 0/0/0 runs.
  The VM exposes the pointer only after close. The Widget test checks TCP ID
  equality directly across rename.
- `widgets-final.log` 31 passed, `focused-final.log` 235 passed,
  `suite-final.log` 791 passed. Locked dependency resolution, fatal-info
  analysis, Debug build, strict signature and product version checks passed.
  `dart format --output=none --set-exit-if-changed` passed on 15 Dart files.
  Checked the changed Markdown links and Git whitespace.
- `process.log` passed with fresh fixtures in
  `/private/tmp/meshchan-2d5-process-20261212`. Verified busy ownership,
  draft text, Quit during edit, lost reply, committed identity and content,
  deletion and empty reopen.

2D.6 still owns repeated discovery races and actual App Check and recorded
Ping to controlled TCP. 2D.7 owns the full BLE mapping, invalidation and
admission matrix. No physical hardware, Release distribution, cross-version
replay or full privacy acceptance was attempted here.
