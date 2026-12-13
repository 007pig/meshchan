# Phase 2D.7 saved BLE selection

December 13, 2026. GitHub reported PR #85 merged. Both clean master and
freshly fetched origin/master pointed to
`4c172c1f0a18c0554eaa248ac833f547aa2d4df1`, including `c3b0a21`.
Work continued on `phase-2d7-ble-saved-selection`. The case numbers below
refer to the [2D matrix](../releases/phase-2d-plan.md#acceptance-matrix).

## Baseline and changes

The initial focused command below passed 590 tests (`base`). The original
Python driver test passed (`base-driver`). The existing same-name widget
clicked the second row, restarted and deleted it. Discovery already fenced
late grants, adapter reads and scan events. The saved admission suite covered
refusals through direct runtime calls and the three mutation barriers.
The original process sequence selected a manual row. These checks left gaps
in saved row identity, replay within one scan, offline restoration, visible
refusal, source forwarding and independent saved-run verification.

- [DeviceModel](../../apps/meshchan_app/lib/device/model.dart) and
  [Device](../../apps/meshchan_app/lib/device/view.dart) bind row and Clear
  callbacks to the discovery generation, the scan number and a choice counter.
  Clearing a selection can produce the same empty state as before the click.
  The counter distinguishes those states even when the row object survives.
  The model also rejects a BLE row supplied to a configuration that changed
  type. This last test initially selected TCP. The UI already captured the
  original saved row, so the failing case was a direct model invocation.
- A saved candidate needs its own current scan. A manual user can explicitly
  reselect from a still-valid frozen list. Device now gives the next step
  once, including empty retry and selection after release.
  [Diagnostics](../../apps/meshchan_app/lib/diagnostics/view.dart) distinguishes
  an active scan, stopping, failed release, invalid discovery, frozen rows,
  pending confirmation and a selected target. A selection does not imply
  a live link.
- The [shared session](../../apps/meshchan_app/lib/runtime/connection_session.dart),
  schema 2, CLI, transport, recording, presets, History, export and Quit
  behavior are unchanged. The production worker has no fixture evidence
  provider. The empty-result switch belongs to the test backend only.

## Discovery and publication

The [widget suite](../../apps/meshchan_app/test/ble/saved_ble_ui_test.dart)
uses ConnectionUi, MeshchanApp, real Device and Diagnostics controls and a
worker isolate. [Model tests](../../apps/meshchan_app/test/ble/saved_ble_lifetime_test.dart)
inject individual failures. The
[existing saved widgets](../../apps/meshchan_app/test/saved_connections_test.dart)
also cover normal restart, editing, text composition and deletion.

| Cases and test names or prefixes | Observations |
| --- | --- |
| BLE-01, USE-00 · “restore an off-page hint once without discovery”, “An untouched optional BLE hint retains null and empty string distinctly” | Saving with and without a hint, renaming, listing, opening and navigation preserve local fields, including Unicode, line breaks and outer spaces. Unchanged null and empty hints survive edits. Startup looks up the pointer independently of page one. “USE-00 failed restore” checks the visible read error, unchanged pointer and explicit offline retry. Zero backend calls, serial enumerations, transport factories and runs on the offline path. TCP resolution and socket creation are downstream of the unused factory. |
| BLE-02/03 · “BLE requires explicit discovery and a row click on every launch”, “failed write and held retry publish only after acknowledgment” | Normal Quit and restart restore BLE mode, name and hint. No device, source, advertised row or old token returns. A held successful pointer reply leaves both buttons disabled even though the root has minted a token. The matching reply publishes both values. Selecting alone adds no native connection or recording. |
| BLE-04, USE-02 · “delete only matching candidates and pointers” | Unrelated deletion preserves a selected target. Deleting a pending candidate preserves a different pointer. Deleting the pointer preserves a different candidate. Deleting the selected last-used row clears both. No first-row fallback on restart. |
| BLE-05 · “same-name click maps only row” | Two independent cases click row 1 and row 2. They resolve to fixture peripherals 1 and 2 respectively in the current runtime and scan. Identical hints and advertisements and a repeat RSSI update do not select a row. Replayed row and Clear callbacks cannot undo a replacement or create another confirmation. Four actual choices produce exactly four confirmations and commits. |
| BLE-06 · “empty scan and explicit retry” | Both initially empty and previously selected cases show retry with no current target. The last committed pointer stays unchanged. A subsequent populated scan still requires a click. The tests wait for a changed scan number, scanning, current rows, frozen phase and free gate. Old advertisements and stop events are injected during the new scan. |
| BLE-07 · “late events never restore a saved token”, “requires a fresh saved scan” | Adapter off, denied authorization, reset and lost mapping separately revoke the token. Recovery and late advertisements or stops cannot restore it. Leaving BLE mode, reopening the same ID, opening another, renaming or changing type retires the old choice. A new saved candidate cannot confirm from old rows. |
| USE-01 · “manual selection and offline Save leave the BLE pointer unchanged” | A temporary device has no saved source. A new save leaves it manual. Opening a saved item displaces the token. Only a fresh manual click can reuse a valid row. Restart restores the earlier saved ID pending. |
| USE-03 · “failed BLE confirmation retires the unpublished token”, “BLE mutation” | A failed confirmation allows explicit retry. Known edit and delete failures resume only a previously published valid pair. Loss of the mapping prevents resumption. A lost reply leaves the result unknown. The first test draft attempted a read on this faulted runtime and received requestUnknown. The final test closes it, then independently verifies the committed edit or deletion without retrying the write. |

The [scan runtime suite](../../apps/meshchan_app/test/ble/ble_scan_runtime_test.dart)
includes “Superseded BLE scan grant returns the lease before activation”
and “before a delayed worker grant never starts native work”. Queuing or
refusing a reservation preserves the previous mapping. Only admission
resets it. [Discovery tests](../../apps/meshchan_app/test/ble/ble_discovery_test.dart)
exercise the Companion filter, 10-second budget, 64-row cap, identity merge,
late adapter replies, observer settlement, unconfirmed release and retired
bindings. Worker loss remains a fault even when root resources retire.
The [ledger tests](../../apps/meshchan_app/test/ble/ble_command_path_test.dart)
and [retained replies](../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart)
cover expired or misbound evidence, restarted runtimes, unresolved replies,
shared paths and wired transitions. No timeouts were extended.

## Two separate commits

The pointer transaction determines what will be offered next time.
Only worker acceptance of the matching BLE Commit admits the operation.
See [withdrawal barriers](../../apps/meshchan_app/test/ble/saved_ble_withdrawal_test.dart)
and [admission barriers](../../apps/meshchan_app/test/ble/saved_ble_admission_test.dart).

| Cases and barriers | Result |
| --- | --- |
| RACE-02 · “newer BLE choice survives duplicate reply” | An older success or failure delivered twice after confirming B and deleting A leaves B, its hint, source, mapping, list and pointer intact. Shared “Delayed restore and duplicate replies”, “Opening a different row supersedes late read” and “Loading restore” cover delayed loads and deletion. |
| RACE-03/04 · “Saved BLE withdrawal” beforeCommit and afterCommit | Starting from A, both root mapping loss and manual replacement withdraw B. Before the commit gate A survives. After commit B survives. A delayed reply cannot replace the manual choice or publish the invalid token. Reopen is pending with no target. |
| RACE-06 · delayedWithdrawal | Root invalidation blocks both actions immediately. B commits, Device receives success, then both actions are invoked before withdrawal delivery. Zero worker Prepare messages, record calls, native creations or runs. Reopen points to B. The first instrumented test timed out because an extra lastUsed request overtook the held envelope. The read now follows the withdrawal receipt. |
| RACE-08 · workerCommit | In all four Check/Start × rename/delete combinations the change retires Prepare and frees the gate before cutoff. The old Commit and resubmission return staleRequest. Zero Opens, native attempts, registrations or rows. A fresh explicit selection succeeds with proxy attempt 1. |
| RACE-09 · rootCommitAndOpen and rootOpen | In all eight combinations the accepted attempt retains only its own mapping. The old token stops resolving. Concurrent submission sees deviceBusy and resubmission after release sees staleRequest. Exactly one Open and one retired connection. Check has two initialization writes and zero registrations. Ping registers once before native creation, receives one peer Ping and commits completion and final cleanup. Rename preserves the pointer and delete clears it. |

Counts come from BarrierStorage.record, ordered BleBridgeOpen messages,
the attempt number assigned at proxy creation, CompanionFixtureBackend
and a second SQLite reader. The first successful attempt number excludes
a previous unused proxy in RACE-08. The broker still checks scope, path,
target, mapping, adapter and deadlines at Open. The worker validates the
source, target and evidence at Prepare and Commit.

RACE-01/05/07 reuse [connection actions](../../apps/meshchan_app/test/connection_actions_test.dart)
and [session tests](../../apps/meshchan_app/test/connection_session_test.dart).
“Admitted task keeps the captured target”, “Controller rejects cached starts”,
“Out-of-order start envelope is rejected”, “Committed confirmation arrives
during mutation” and “Held pointer reply cannot publish during mutation”
cover captured work, synchronous suspension, forwarded stale starts and
successful or failed mutations before publication.

## BLE-08 and BLE-09

“Saved BLE controls use a fresh source” checks ordinary refusal on the
first choice, after a rescan and after a new App launch. Each action starts
with a resolvable token, valid Check options or a previewed Ping and a free
gate. The observer compares the complete source (generation, saved ID and
confirmation request ID) and target in each Prepare with the confirmation.
Both visible errors explain the unverified Companion command path.
No Commit reached the worker, so neither the downstream transport factory
nor recording registration could run. The bridge relay observed zero Opens on refusal and attempt 1 on each controlled success. The backend call count stayed at its
post-scan baseline, History stayed empty and the selected pair survived.
The controlled variants exercise the visible successful Check and Ping
results with the same controls.

The [driver](../../apps/meshchan_app/tool/check_ble_recorded_process.py)
keeps the original manual sequence and uses anchored test names for the saved
sequence. Each saved child has its own empty directory. A preparation
runtime uses the ordinary worker and public save, scan and confirmation
APIs without a device operation. It shuts down before the tested runtime
restores the row, checks for an empty selection and an unresolvable old
token, scans and confirms a current row. A separate [Core reader](../../apps/meshchan_app/tool/ble_recorded_storage.dart)
runs after OS process exit. It requires the existing database, seeded preset
IDs, original saved ID digest, exact name and hint, matching pointer, run
IDs and successful persisted outcomes. The reader establishes durable
facts. Startup behavior is checked separately through the App.

The ordinary worker refused Check, Ping and Responder with
`commandPathUnverified`. The two positive cases use test-only evidence
scoped to the current runtime, target, command path and validity period.
Check sent exactly two initialization writes, obtained node information
from the protocol, made no peer task request and confirmed Session cleanup,
observer cleanup, lease release and retirement. The separate Ping process
had no Check. The peer received one Ping. Local acceptance, exact matching
Pong, round trip, completed result, registration, logical save and final
cleanup all passed. History, safe export and independent reopen agreed on
the same single run (ID prefix `8f473a9f` in the final saved sequence). All three fixtures reported release, worker exit,
zero pending requests and zero receive ports. Counts refer to software
fixtures. They are not measurements of physical CoreBluetooth activity.

The [driver tests](../../tool/check_ble_recorded_process_test.py) fail on
a failed child, a private marker, a missing saved verification or a mismatched
reopen. “first-start-reopen” covers a missing file, replacement database
and substituted saved ID with the original presets. The selected ID and
token, name, hint, discovery name, peripheral marker, protocol label and
private payloads are checked against the relevant safe projections.
Test fixtures, receipts and private VM configuration stay outside Git.

## Signed passive guest

The arm64 Debug bundle passed strict deep signature verification on the
host and guest. SHA-256 prefixes were `247373163b6185c2` for the executable
and `db6d0316f4c54dcd` for the kernel. VirtualMac2,1 ran macOS 27.2.1
with SIP enabled. The [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
used run `20261213T072800Z-product-6410` and `--verify-passive-ble`.

1. Debug, PID 6995, opened an isolated copy of the closed first saved
   refusal database. The launch pointer came from explicit controlled
   selection. Device restored the name and hint pending. The editor's
   focused native control and foreground PID matched. Replaced the hint
   with owned text containing outer spaces and an emoji, checked the
   native value and selection [15, 0], saved with Command+S, visited
   Diagnostics, returned and quit with Command+Q.
2. DebugDevice, PID 8474, opened the complete closed first guest fixture
   in a new directory. At 800 × 720, Device showed the changed hint,
   pending status, no selected device, enabled Scan and disabled Check.
   Diagnostics directed the user to Scan and select on Device with Start
   disabled. Reviewed `pending.png` and `diagnostics.png`. Returned to
   Device and quit normally.

Both launches reported uninitialized Bluetooth, unknown authorization and
zero central and peripheral allocations at registered, offlineReady and
beforeQuit. No authorization prompt, Scan or connection occurred. Both
shutdown receipts showed resources released, worker exited, zero pending
requests and zero receive ports. Each independent read-only SQLite check
returned quick_check ok, schema 2, one exact matching BLE row joined to
the pointer and zero runs. The runner exited 0 and SSH disconnected.
No host GUI or active guest discovery was used. This editor and navigation check used owned text. It did not exercise native Pinyin composition.

## Reproduction and receipts

Run in Bash from the repository root. This Mac used the newest installed
stable Python at `/opt/homebrew/bin/python3` (3.15.3), Flutter 3.50.0 and
its Dart SDK 3.14.0. Use a new evidence root and run native builds
sequentially. The local root was `/private/tmp/meshchan-2d7.xDIj8l`.

```bash
set -eu
export PATH="/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
E="$(mktemp -d /private/tmp/meshchan-2d7.XXXXXX)"
python3 --version
flutter --version
"$DART" --version
flutter pub get --enforce-lockfile
(
  cd apps/meshchan_app
  flutter test --no-pub --concurrency=1 -r expanded \
    test/ble/saved_ble_{lifetime,admission,withdrawal,ui}_test.dart
  flutter build macos --no-pub --debug --config-only
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$E/derived" \
    COMPILER_INDEX_STORE_ENABLE=NO build
  codesign --verify --deep --strict --all-architectures "$E/derived/Build/Products/Debug/Meshchan.app"
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{saved_connections,connection_actions,connection_session,device_widget,diagnostics,diagnostic_admission,usb_selection,tcp_selection,device_quit,diagnostic_quit,runtime_shutdown,runtime_timeout}_test.dart test/ble
)
python3 -B -m unittest discover -s tool -p 'check_ble_recorded_process_test.py' -v
for mode in scan bridge; do
  python3 -B "apps/meshchan_app/tool/check_ble_${mode}_process.py" \
    --dart "$DART" --evidence-root "$E/$mode"
done
python3 -B apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$FLUTTER" --dart "$DART" --evidence-root "$E/recorded-final"
python3 -B apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$FLUTTER" --dart "$DART" --first-start-sequence \
  --evidence-root "$E/first-start-final"
python3 -B apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$FLUTTER" --dart "$DART" --saved-first-start-sequence \
  --evidence-root "$E/saved-first-start-final"
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1 -r expanded)
flutter analyze --no-pub --fatal-infos
python3 -B -m unittest discover -s tool -p 'check_tcp_process_test.py' -v
python3 -B apps/meshchan_app/tool/check_tcp_process.py \
  --dart "$DART" --evidence-root "$E/tcp"
PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH" \
  /opt/homebrew/bin/python3 -B apps/meshchan_app/tool/check_runtime_process.py \
  --dart "$DART" --evidence-root "$E/runtime"
git diff --name-only 4c172c1 -- '*.dart' | xargs "$DART" format --output=none --set-exit-if-changed
git diff --check 4c172c1
```

| Saved scenario in saved-first-start-final | PID | Fixture connection attempts | Registered runs at creation | Independently reopened |
| --- | ---: | ---: | --- | --- |
| saved-ble-denied | 67146 | 0 | No creation | 0 |
| saved-ble-check | 68150 | 1 | 0 | 0 |
| saved-ble-ping | 68601 | 1 | 1 | 1 completed Ping |

The manual control (`first-start-final`, PIDs 66507, 66677 and 66959)
also reopened 0, 0 and 1 runs. `scan` passed release and independent
reopen. `bridge` passed normal, denied, worker-loss and root-retired.
`recorded-final` passed round trips, ordinary refusal, cancellation,
disconnect order, save failure and separate worker-loss recovery.
The latter two interruption fixtures do not certify normal shutdown.
Both Python driver tests passed. `build.log`, `derived`, `vm/session.json`,
guest AX and focus JSON, original images, app logs and `reopen.txt` retain
the build and guest checks. The local `drive.py` uses Product and Scenario.
The first guest input used a copy of the earlier `saved-first-start`
denial database. The second used the closed Debug fixture. Both saved IDs
matched the original. `markers` records the additional ID and sentinel
checks across saved receipts, export, logs and guest stdout and stderr.

## Final local checks

- Lockfile enforcement passed. The first combined run of the four saved
  suites passed 55 tests (`new`). The broader focused run passed 624
  (`focused`). Two additional tests cover failed startup restore and
  mode switching. The final widget relay also counts bridge Opens.
  The four final saved suites passed 57 tests (`new-final`).
- The supplemental 800 × 720 Flutter probe (`phase2d7_layout_probe.dart`,
  `layout-top.log`, `frozen.png`, `selected.png`) showed two same-name
  rows, disabled Check before selection, then the second row selected and
  Check available after confirmation. It used a test font. Icon rendering
  and native focus were assessed only in the signed guest.
- The full App suite passed all 846 tests (`full`). Fatal-info analysis
  reported no issues (`analyze`). Eleven changed Dart files passed the
  formatter check. The baseline whitespace check and 24 new local Markdown
  links, including their section anchors, passed.
- Four TCP driver tests and the independent TCP run passed (`tcp-unit.log`,
  `tcp.log` and `tcp/`). The runtime process check passed exclusive access,
  normal release, draft identity, edit during Quit, lost reply, committed
  edit, delete and empty reopen (`runtime.log` and `runtime/`).

## Handoff

Use [MIG-01 through MIG-05 and DATA-01/02](../releases/phase-2d-plan.md#concurrent-actions-migration-and-privacy)
for 2D.8. Start with both old producers and both ownership orders, then
the populated schema-2 App → CLI → App sequence. Check exclusive ownership,
rollback and older-client refusal, explicit CLI endpoint authority, unchanged
connection and pointer, and separate profile attribution. Extend the saved
fixtures and markers to CLI History, exports and errors across versions.
This step checks the new paths only. Full privacy review and integrated
acceptance remain with 2D.8 and 2D.9 respectively.

No physical discovery or positive ordinary hardware Check or Start was
attempted. The [2C.10 hardware limits](phase-2c10-integration-regression.md#first-start-software-sequence-under-the-hardware-skip)
still apply. Independent boot coverage, A-PENDING-01 and A-MIRROR-01
remain unverified. No engineering build or physical qualification is inferred.
