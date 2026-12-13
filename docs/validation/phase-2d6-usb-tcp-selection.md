# Phase 2D.6 USB selection and saved TCP execution

December 13, 2026. Clean master and fetched origin/master both pointed to
`5369c3ab6e6a2003e6978c8ed9af233e5b84cfe1`, the merge of PR #84
(head `9136159f8fd2da712d0e12e3bf53713d3176762d`). Development branch
`phase-2d6-usb-tcp-selection`. See the [matrix](../releases/phase-2d-plan.md),
[worker ordering](phase-2d4-connection-storage-worker.md),
[previous UI evidence](phase-2d5-device-saved-connections.md) and
[operator steps](../../apps/meshchan_app/README.md#saved-connections-2d5).

## Selection lifetime

The first six focused files in the baseline run (saved connections, actions,
session, Device widget, Diagnostics and Check) passed 138 tests. They already
covered direct Refresh, application restart and manual TCP separation. New red
tests reproduced a stale menu choosing a port and a stale saved button starting
confirmation when the next enumeration returned the same path.

[Device](../../apps/meshchan_app/lib/device/model.dart) now captures the list
number in each UI callback. The local number identifies the displayed results.
The session's USB refresh number advances on admission through either runtime
entry point, even when caller numbers repeat. The discovery number changes on
candidate replacement or withdrawal, including reopening the same ID. Old
metadata can remain visible. A new success must match all three scopes.
Only the latest local request clears its busy flag. The runtime still
serializes device requests. Session confirmation separately checks the
enumerated exact saved path and publishes only the current reply.

A failed or repeated refresh also clears a manual selection. An alternate
from a missing-path list crosses into manual mode alone, with its original
spelling and no source. Edit and Save keep the ID. Reusing the saved row
requires a new list and click. Both Check and Start capture the current
target and source together. A local confirmation can commit the pointer
and still lose publication rights. There is no automatic conversion of a
stale saved request into a manual operation.

### Controlled USB evidence

[USB widgets and worker](../../apps/meshchan_app/test/usb_selection_test.dart)
use real local storage with controlled enumeration, confirmation replies and
transports. The [barrier](../../apps/meshchan_app/test/support/connection_barrier.dart)
counts successful Core confirmations separately from confirmation requests
and counts calls to Core recording. Worker History supplies the row count.

| USB-09 stage | Lists | Confirmation requests / commits | Choice | Pointer | Factories / Opens / Closes | Record calls / rows |
| --- | ---: | --- | --- | --- | --- | --- |
| First click published | 1 | 1 / 1 | S1 | A | 0 / 0 / 0 | 0 / 0 |
| Next Refresh reply held | 2 | 1 / 1 | None | A | 0 / 0 / 0 | 0 / 0 |
| Same sole path, gate free | 2 | 1 / 1 | None | A | 0 / 0 / 0 | 0 / 0 |
| New click committed, reply held | 2 | 2 / 2 | None | A | 0 / 0 / 0 | 0 / 0 |
| New reply published | 2 | 2 / 2 | S2 | A | 0 / 0 / 0 | 0 / 0 |
| Explicit recorded Ping then Check | 2 | 2 / 2 | S2 | A | 2 / 2 / 2 | 1 / 1 |

The source request number changed. Both cached S1 starts failed with the gate
free before and after the new click. Both positive starts carried S2. Ping
ran first to test independence from Check.

| Matrix | Test and observation |
| --- | --- |
| USB-01–03, USE-00 | [Saved widgets](../../apps/meshchan_app/test/saved_connections_test.dart), “USB requires explicit discovery and a row click on every launch” and “Offline USB, BLE and TCP survive a rename and two normal restarts”. Save and pending restore did no enumeration. USB-09 checked both callers through the held reply. |
| USB-04 | “USB-04 deleting the selected path never restores another matching row” retained a same-path spare after normal Quit. Pointer, candidate, target and source were empty. |
| USB-05/06 | USB-05 and USB-06 widgets covered empty, case-only and whitespace differences, invalid paths, stale alternate buttons, manual selection, edit, failure and retry. [Device widgets](../../apps/meshchan_app/test/device_widget_test.dart) cover an open menu across Refresh. [Diagnostics](../../apps/meshchan_app/test/diagnostics_test.dart) now explicitly rejects Start after recovery until reselection. |
| USB-07, RACE-02 | Reopened the same ID while a reply was held, delivered the superseded success or failure, then replayed its envelope after the new selection and synchronized with worker reads. The list, errors, source, pointer and counts stayed current. No concurrent enumeration was enabled. |
| USB-09 | Also ran “Refresh withdraws a committed USB choice before its reply” and the session tests “Raw Refresh withdraws a saved USB choice before the reply”, “Failed raw Refresh cannot reuse the previous USB list” and “Direct Refresh supersedes manual USB metadata even with the same request generation”. |
| USB-08 | Deferred to 2D.9. No native USB access. |

## TCP offline and failure evidence

[TCP widgets](../../apps/meshchan_app/test/tcp_selection_test.dart) use
ConnectionUi and WorkerDispatcher. A marker on the worker channel orders each
sample after preceding events. At startup, restore, Save, Open, explicit
application, navigation and manual validation, both factories, Open and the
combined resolve/connect connector each had zero invocations. Save and
confirmation had their own events. The sample domain was `Lab.Invalid.`.

The [default factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)
constructs an unopened [TcpTransport](../../packages/meshcore_link/lib/src/transport/tcp_transport.dart).
Only Open invokes the connector that normally enters RawSocket.startConnect.
The controlled connector replaces that boundary. Zero App DNS and connection
attempts before execution follow from the observed counts and this path.
There was no separate OS DNS trace. No public lookup was needed.

| Matrix | Test and observation |
| --- | --- |
| TCP-01–03, USE-00 | “TCP restore and apply stay offline and both buttons forward the restored source” checked the exact pending endpoint after normal Quit, both disabled actions and the actual Check and Ping envelopes including attempt IDs. The recorded action used a fixture transport after a failed Check. |
| TCP-04/05/07 | “A failed saved Check preserves earlier information and the same manual endpoint has no source” reached the injected connector once per explicit domain Check. The safe transport failure retained the previous successful target and current pointer. Release allowed reuse. Zero recordings. A matching manual address had no source. Reapplication changed the source. Delete and restart cleared the prefill and both manual fields. |
| TCP-06 | “TCP fields keep invalid text and agree on exact endpoint syntax offline” tested both forms, DNS spelling, IPv4, bare IPv6, ports 1 and 65535, invalid hosts, whitespace, brackets, zone IDs, signs, line breaks, non-ASCII digits and range errors. No writes or starts from invalid input. |
| TCP-08 | “Manual TCP has independent input before and after Open and Save” in saved widgets checked both direct manual use and switching away and back with empty and typed fields. The new form test also canceled an unrelated edit. |

## TCP-09 production worker

The [driver](../../apps/meshchan_app/tool/check_tcp_process.py) retained
the original six client EOFs and three runs in its first fixture.
[Saved execution](../../apps/meshchan_app/tool/saved_tcp_process.dart) used
a second empty directory and one owned IPv4 loopback listener on an OS-assigned
port. A first App runtime saved, read and confirmed A, then shut down.
The next runtime restored the same ID and exact endpoint as pending with no
source or target. After explicit confirmation both calls read the current
session target and source. The listener supplied the comparison value.
The Dart process used the default worker, both default factories and CoreStorage.
The Flutter caller evidence above is a separate test.

| Checkpoint | Accepts | Client EOFs | Committed registrations | History rows |
| --- | ---: | ---: | ---: | ---: |
| Setup, restart and application | 0 | 0 | 0 | 0 |
| Check released | 1 | 1 | 0 | 0 |
| Ping settled and released | 2 | 2 | 1 | 1 |
| Quit and independent reopen | 2 | 2 | 1 | 1 |

The peer kept sockets open through client EOF. Check attempt 1 sent only
DEVICE_QUERY and APP_START despite inbox notification. Its information
matched A. Session and observer cleanup succeeded and the gate was free.
Ping attempt 1 used a fresh connection. The peer checked the payload, nonce,
request identity and endpoints. With matching PONG but local OK withheld,
the operation remained active. After OK, acceptance, matching PONG, round trip
and completed reason agreed. Registration, logical and cleanup saves committed,
Core and observer completion and actual release were checked. Registration
counts here use worker save facts and History. The USB fixture additionally
instruments the Core call.

Run `df49d7d2d332472624739baaa333781e` was the sole settled Ping in the
independent reader. Cleanup succeeded. Safe export agreed on ID and result
and excluded connection fields, saved ID, name and loopback host. Each runtime
required canExit, resource release, worker exit, released ownership, zero
pending requests and zero receive ports. The listener closed after Quit.
The last row carries the final peer counts forward. The new process checked
storage, closed it, then started another App session and verified the same
pointer and pending candidate without a target or source.

## Shared regression coverage and handoff

The [actions](../../apps/meshchan_app/test/connection_actions_test.dart) and
[session](../../apps/meshchan_app/test/connection_session_test.dart) suites
exercise the following ordering boundaries.

| Matrix | Test names or parameterized test prefixes |
| --- | --- |
| USE-01/02 | “A copied manual USB port stays manual and Check opens the fixture once”, “Deleting the candidate and deleting the pointer use distinct IDs” in saved widgets, plus USB-05 and TCP-05. |
| USE-03 | “A rejected create keeps input and a committed retry survives list failure”, “Confirmation failure allows retry and cannot publish early”, “Known failure restores a published choice until retry”, “A lost edit reply stays unknown until an independent reopen”. |
| RACE-01 | “Admitted task keeps the captured target through a local change”, “Admitted check keeps its original target across mutation”, “A saved diagnostic retains the original target through cleanup”. |
| RACE-02 | “Opening a different row supersedes late read”, “Manual withdrawal wins over late restore replies”, USB-07 and “A delayed enumeration cannot authorize a replacement USB candidate”. |
| RACE-03/04 | “Manual replacement orders withdrawal before commit”, “Withdrawal after the commit gate awaits actual settlement”, “Manual withdrawal wins over late before commit replies” and the held USB confirmation. |
| RACE-05 | “Out-of-order start envelope is rejected”, “Controller rejects cached starts during and after mutation”, “Reject cached start until edit failure arrives”. |
| RACE-07 | “Committed confirmation arrives during mutation”, “Held pointer reply cannot publish during mutation”, including failed edit and delete. |

2D.7 inherits the same ConnectionSession, discovery invalidation and worker
admission rules. The new list callback checks are USB-specific. BLE still
needs the full fresh scan, frozen row, token retirement, command-path evidence,
withdrawal, Prepare/Commit and cleanup matrix including RACE-06/08/09.
Cross-version sharing and the full privacy audit remain with 2D.8.

## Reproduction

Run in Bash from the repository root with Flutter 3.50.0, its Dart 3.14.0
and `/opt/homebrew/bin/python3` 3.15.3 (latest installed stable version).
Use an unused evidence directory. Keep temporary databases and raw receipts
out of Git.

```bash
set -eu
export PATH="/opt/homebrew/bin:$PATH"
PY3=/opt/homebrew/bin/python3
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
E="$(mktemp -d /private/tmp/meshchan-2d6.XXXXXX)"
flutter pub get --enforce-lockfile
(
  cd apps/meshchan_app
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{usb_selection,tcp_selection,saved_connections,connection_actions,connection_session}_test.dart \
    test/{device_widget,diagnostics,device_check,device_dispatcher,device_worker}_test.dart \
    test/{diagnostic_admission,diagnostic_worker,recording_adapter,recording_worker}_test.dart \
    test/{device_quit,diagnostic_quit,runtime_shutdown,runtime_timeout}_test.dart
  flutter build macos --no-pub --debug --config-only
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$E/derived" \
    COMPILER_INDEX_STORE_ENABLE=NO build
  codesign --verify --deep --strict --all-architectures "$E/derived/Build/Products/Debug/Meshchan.app"
)
"$PY3" -B -m unittest discover -s tool -p 'check_tcp_process_test.py' -v
"$PY3" -B apps/meshchan_app/tool/check_tcp_process.py \
  --dart "$DART" --evidence-root "$E/default-tcp-final"
PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH" \
  "$PY3" -B apps/meshchan_app/tool/check_runtime_process.py \
  --dart "$DART" --evidence-root "$E/runtime"
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1 -r expanded)
flutter analyze --no-pub --fatal-infos
git diff --name-only 5369c3a -- '*.dart' | xargs "$DART" format --output=none --set-exit-if-changed
git diff --check 5369c3a
```

Local evidence under `/private/tmp/meshchan-2d6.ySGxa8/`:

- `base`, `red`, `usb-red`, `menu`, `usb-final`, `tcp-widget`. The two
  original callback regressions reproduced before the fix. All seven USB
  and three TCP selection tests passed. The wider first pass in `focused`
  caught the old assumption that a failed manual Refresh followed by a
  successful retry could silently restore the port. The Diagnostics test
  now checks rejection, then selects the exact path before testing startup.
- `tcp-unit.log` passed four driver tests. `default-tcp-final.json` and
  `default-tcp-final/` contain the aggregate and four process receipts.
  `runtime.log` and `runtime/` passed busy ownership, edit during Quit,
  lost reply, committed content, deletion and empty reopen checks.
- `build.log` and `derived/` contain the arm64 Debug build. Deep strict
  signature verification passed. Executable SHA-256 prefix
  `734c83ccff7b11e0`, kernel `d61b2abc614c1cc0`.
  `layout.png` and `layout2.log` capture an 800 × 720 Flutter test surface
  with two temporary choices and disabled Check. Selecting the second enabled
  Check. This supplemental probe used a test font. It does not validate
  native icons, focus or layout.
- `focused-final` passed 235 tests across 18 files. `full` passed all 810 App tests. `analyze` reported no issues with
  fatal infos. Lockfile enforcement, all 11 changed Dart file format checks,
  local Markdown link paths and the baseline whitespace check passed.

### Signed macOS guest follow-up

The initial guest identity and console guard exited 1. After the user
unlocked the guest, the [VM controller](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
passed its check on VirtualMac2,1, macOS 27.2.1, SIP enabled. The product
runner used the same signed Debug bundle from commit `230cb26` in isolated
guest directories with `--verify-passive-ble`. Each launch verified the
bundle on both machines. Evidence is under `vm/` in the directory above,
including `session.json`, native focus records, AX snapshots, original PNGs,
app logs and each closed fixture's `reopen.txt`. The local `drive.py` helper
calls Product and Scenario. The guest run was `20261213T064842Z-product-937`.

- **DebugDevice, PID 1038.** Created a USB row on an empty launch. Reviewed
  the original preedit image and focus JSON before using Space. The name
  field showed underlined `zhong wen` with 中文 first and no obstruction.
  Both PIDs matched 1038, SCIM.ITABC was active and selection was [9, 0].
  Space committed 中文 with selection [2, 0]. Switched back to US and
  verified actual letter input. Command+S preserved the USB path including
  both outer spaces. Open showed the pending row, Refresh, no selection and
  disabled Check. Saved and opened TCP, explicitly applied it, then visited
  Diagnostics and returned. Both actions became available. Reviewed
  `usb-pending.png`, `applied.png` and `diag-applied.png` at 800 × 720.
- **Debug, PID 3862.** Launched with the complete closed first fixture via
  `--fixture-source`. Device restored `Lab.Invalid.` port 4242 pending with
  disabled Check. Diagnostics directed the user to confirm on Device and
  disabled Start. See `restore.png` and `diagnostics.png`. Direct manual
  use showed two empty native fields. Entering `127.0.0.1` port 65535
  enabled Check and showed manual selection on both pages. Opening the
  saved row and returning to manual preserved only the typed values.
  Quit with this manual target left both rows and the TCP pointer unchanged.
- **DebugDiscard, PID 5226.** Repeated the closed-fixture launch from
  Debug. The pending saved row returned. Switching to USB and back to TCP
  showed empty Host and Port in native focus observations. Opening and
  applying the saved row enabled Start in Diagnostics (`reapplied.png`).

All three Command+Q exits passed `settled` and `finish` with resources
released, worker exited, zero pending requests and zero receive ports.
Independent `sqlite3 -readonly` queries after each exit returned identical
rows and IDs, the same TCP pointer, `quick_check` ok and zero runs.
Passive BLE checks reported zero central and peripheral allocations at
registration, offline readiness and before Quit. The runner finished and
SSH disconnected. There was no host GUI fallback.

The guest exercised offline controls only. It did not issue native Refresh,
Scan, Check or Start. USB list selection remains covered by the controlled
worker and widgets. TCP-09 ran separately on the development Mac through the
App worker. No guest network measurement is inferred from the screenshots.
