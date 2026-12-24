# Phase 2E.4 manual recovery

## Scope and baseline

On December 24, 2026, GitHub reported [PR #91](https://github.com/007pig/meshchan/pull/91)
merged with head `f5113f0132a02e9dfbef5fb806f6c6f367100d7f`. The clean
checkout and freshly fetched origin/master both pointed to
`ca0da5d5d4a44d1942767ae6ce1a13166ad863af`. The branch
`codex/phase-2e4-manual-recovery` starts there. The changes cover the Flutter
App's Device, Diagnostics, History link and runtime, software fixtures and
tests, the App README and this record. No package, schema, wire format, CLI,
signing policy or product version changed.

The [plan](../releases/phase-2e-plan.md), [attempt evidence](phase-2e2-attempts.md)
and [admission handoff](phase-2e3-admission.md) define the counters below.
A is the original operation. B requires a separate explicit action.
The [new widget tests](../../apps/meshchan_app/test/manual_recovery_test.dart)
ran against the original pages before the product edits. R02 had no
**Check again** after a page round trip and one minute of widget time.
E04 returned true for both canCheck and canStart after switching pages.
The failing assertions stopped before B. The baseline Worker already
refused related requests.

## What the UI knows

The Worker publishes unconditional restrictions, cleanup holds and a
destination-specific BLE restriction for wired targets. When a qualified
provider exists, an observation can refine ownership for the current choice.
It uses the same read-only evaluation as admission without updating
lastAdmission, pruning the ledger, preparing BLE, acquiring a lease or
creating an intent. Worker checks at execution still apply. The two
operations share retained risks. Check options and diagnostic inputs,
start state and request identities stay separate.

The controller matches runtime, snapshot sequence and observation ID with
the local source, target and selection version. It charges the round trip
against the remaining Worker duration. Equality expires the observation
even if the timer is late. Owner changes can publish a new sequence.
The timer updates availability only. A refusal leaves the last real
operation visible. Check information keeps its own observation time.
Registered diagnostics use the logical observation time from Core. If
registration fails or is refused, the first receipt of that outcome supplies
the UTC preparation failure time. Later save and cleanup events preserve it.

## R02 and E04

Each widget trial used one real Worker isolate, one temporary directory,
an explicitly confirmed saved TCP choice, a controlled resolver, a real
owned loopback listener and counted registration calls. A command-port
marker sampled the Worker after UI actions. The tests closed the runtime
and independently reopened the database to check IDs and the saved pointer.
The window started at 1100 × 850 and shrank to 800 × 600 for recovery.

R02 expected one child for each click group and zero work between them.
The observed deltas were as follows.

| Phase | UI intents / Worker requests | Children / DNS / Open / delivery / accept | Protocol submissions / datagrams | Registration / new History IDs |
| --- | --- | --- | --- | --- |
| A, temporary lookup failure in Open | 1/1 | 1/1/1/0/0 | 0/0 | 0/0 |
| Page round trip and one minute before clicking | 0/0 | 0/0/0/0/0 | 0/0 | 0/0 |
| B, double tap on Check again | 1/1 | 1/1/1/1/1 | 2/0 | 0/0 |
| After B, navigation and another minute | 0/0 | 0/0/0/0/0 | 0/0 | 0/0 |

A had a released lease, Session and observer. B used a different ID and
observation time, sent DEVICE_QUERY then APP_START, displayed the returned
information and closed. The ownership warning remained and Start was
unavailable. The reopened History was empty. Only the explicit resolver
reports a temporary lookup failure. The system connector can report an
Open failure without identifying DNS.

E04 expected no successor effects while a previous send could still
receive a reply. A observed requestTimeout waiting for acceptance. It had
one child, factory, DNS call, Open, delivery and accept, four submissions,
one datagram and no resend. Local resources were released. A stale
callback, page switches, repeated taps and fresh confirmation produced
zero B intents and zero B Worker requests. Editing the form and opening
the original run remained possible.

The [Worker matrix](../../apps/meshchan_app/test/attempt_loopback_test.dart)
also submitted B directly in eight trials, crossing queued or generated
after close, OK or ERR, Check or Start. Each direct refusal reached
the Worker. At the barriers before B, after refusal and after releasing
A's reply, totals were unchanged for children, factories, DNS, Open,
delivery, accepts, submissions, datagrams and registration. The USB
alternative added no access. The old reply could not complete B or change
A's result or first observation time.

| E04 effect | Registration calls | Committed registrations | Logical saves | Cleanup saves | New History IDs |
| --- | ---: | ---: | ---: | ---: | ---: |
| A per trial | 1 | 1 | 1 | 3 | 1 |
| B increment | 0 | 0 | 0 | 0 | 0 |

Two intermediate cleanup commits and one final commit updated the original
ID. Independent reopen found that single row. The unsubmitted, quiescent
and independent controls required a new request. With isolated listeners
B remained pending through A's old OK until its own reply arrived. A
subsequent related C was refused.

## Other software controls

| Scenario | Expected boundary and observed result |
| --- | --- |
| E01, R01 | Restore, confirmation, form edits and preview did not start a device operation. The ordinary TCP process completed a Check, observed one EOF, refused Ping and kept History empty. The separate controlled process reported six client EOFs and three runs. Its saved-choice control reported two accepts and one run. |
| R03, R04 | Held lookup, late transfer, socket close and observer cancellation prevented both successors. Wrong-lease proof retained quarantine. Matching release removed only the local hold. Expired evidence still prevented both operations. |
| R05a | Holding the device query or app start stopped initialization after one or two submissions respectively. Neither trial registered a run. |
| R05b, R05c, R06 | Real loopback result text distinguished the unresolved second queue read after acceptance (5 submissions, 1 datagram), acceptance timeout (4/1) and acceptance without a matching PONG (4/1). Each had one original run. No automatic follow-up read or send occurred. |
| USB, TCP, E06 | Manual and saved selection tests covered stale lists, a sole path returning, temporary USB use, edited and deleted choices, stale confirmations and TCP input preservation. The controller test discarded old A→B→A observations, expired at equality with the timer still pending and created zero device intents. |
| BLE | Controlled discovery with ordinary missing proof refused explicit Check and Start with commandPathUnverified before Commit, native connect, write or registration. A separate qualified fixture admitted one native attempt per operation with zero runs for Check and one for Ping. Mapping, permission changes and retained replies were tested with software backends. |
| R07 | For Ping and Responder separately a post-registration factory failure retained the form and one original ID. An edited, explicit Start added one ID with new parameters and no Check. Admission tests covered rejection before insert, cancellation after registration with zero factories, and irreversible Stop. Loopback Responder controls observed zero and two replies. |
| Interaction | Widget tests exercised stale callbacks, composition, Tab focus, keyboard and pointer submission, cancellation and quit decisions. The blocked state left the form and History accessible. |

## Reproduction

The Mac used Apple Clang first, Flutter 3.50.0, bundled Dart 3.14.0
and the latest installed stable Homebrew Python 3.15.3 at
`/opt/homebrew/bin/python3`. The normal macOS Release build uses the
unchanged source identity `0.1.0-rc.1+10` and local ad hoc signing.
The public binary was never used. Run from the repository root.

```bash
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
flutter pub get --enforce-lockfile --offline
dart analyze --fatal-infos
(
  cd apps/meshchan_app
  flutter analyze --no-pub --fatal-infos
  flutter test --no-pub --concurrency=1 -r expanded \
    test/device_widget_test.dart test/diagnostics_test.dart \
    test/connection_session_test.dart test/connection_actions_test.dart \
    test/tcp_selection_test.dart test/usb_selection_test.dart \
    test/saved_usb_privacy_test.dart test/ble/saved_ble_ui_test.dart \
    test/ble/ble_start_admission_test.dart test/ble/ble_retained_reply_test.dart \
    test/device_admission_test.dart test/diagnostic_admission_test.dart \
    test/attempt_loopback_test.dart test/runtime_timeout_test.dart \
    test/device_quit_test.dart test/diagnostic_quit_test.dart \
    test/manual_recovery_test.dart test/recovery_status_test.dart \
    test/diagnostic_worker_test.dart test/ble/ble_recorded_process_test.dart
  flutter test --no-pub --concurrency=1 -r expanded
  flutter build macos --release --no-pub
  codesign --verify --deep --strict --all-architectures build/macos/Build/Products/Release/Meshchan.app
)
(cd packages/meshcore_link && dart test -r expanded)
(cd packages/meshchan_core && dart test -r expanded)
(cd apps/meshctl && dart test -r expanded)
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
PYTHON=/opt/homebrew/bin/python3
WORK="$(mktemp -d)"
"$PYTHON" -m unittest discover -s tool -p 'check_tcp_process_test.py'
for suite in device tcp diagnostic ble_bridge; do
  "$PYTHON" "apps/meshchan_app/tool/check_${suite}_process.py" \
    --dart "$DART" --evidence-root "$WORK/$suite"
done
git diff --check
```

## Results and retests

- Root and App analysis passed with fatal infos. The initial lints concerned
  braces and a null-aware collection element. Formatting passed on all 25
  changed and new Dart files with
  `dart format --output=none --set-exit-if-changed`.
- Homebrew LLVM initially failed to link the native hook. With Apple Clang
  first, Link passed 412 and Core passed 426. One CLI subprocess failed to
  open its isolated store before its readiness marker. The complete CLI
  rerun passed 340. No CLI source was changed.
- The first focused run exposed an outdated assertion that a refusal hid
  the previous Check, immediate eligibility assertions before controlled
  evidence arrived, and two stale compilations while files were changing.
  The tests now wait for the state event and retain access counters. The
  expanded focus run passed 358. Two more R05a widget cases were then added.
  The Device, cross-page and controller subset passed 26.
- The first full run caught a discrepancy with the new R04 assertion.
  A matching late receipt cleared quarantine but the original Check still
  reported an unreleased gate. The Worker now publishes the correction
  for that lease. The targeted rerun passed 91, including both cross-page
  tests. The wrong lease changed neither the state version nor the original
  observation time.
- The final full App rerun passed 955 tests with zero failures. The
  closed-store interoperability widget test skipped because its separate
  INTEROP_DIR and INTEROP_EXPECTED inputs were absent.
- All 41 local links in the two affected documents resolved, including
  their anchors. Git whitespace checks passed against the merge baseline
  and for new files. The index was empty. The working tree contained 24
  tracked edits and three new files (two tests and this record).
- The Python driver passed four tests. Device passed blocked cleanup,
  delayed acknowledgment with cancellation, owner contention and reopen.
  TCP passed both entry points. Diagnostic passed five cases and BLE bridge
  passed normal, denied, worker loss and root retirement. All four process
  suites passed again after the late receipt change. Final process evidence
  is local to `/private/tmp/meshchan-2e4-1798100006018/final`.
- Incremental Release verification reported a modified nested App framework
  after the last source change. A fresh derived directory produced an ad hoc
  Release bundle that passed deep strict verification before and after
  copying to the standard build output. The App framework executable SHA-256
  was `bf6de33ee18008c37ab12dbe612f479e417824086d508310508deceb51d08ab9`.
  Reproduce the clean build from the App directory with the PATH above.

```bash
ROOT="$(mktemp -d)"
flutter build macos --release --no-pub --config-only
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$ROOT/Derived" -parallel-testing-enabled NO build
APP="$ROOT/Derived/Build/Products/Release/Meshchan.app"
codesign --verify --deep --strict --all-architectures "$APP"
codesign -dv "$APP"
```

## Software renders and initial guest failure

A temporary Flutter test rendering of the two cross-page scenarios used a
local Arial font in place of the test font. At 800 × 600 the ownership
warning wrapped to two lines above the disabled Start. Preview remained
available. At 1100 × 850 the acceptance warning fit on one line. The
Check action and DNS result were legible at minimum width. The cropped
software renders are in the evidence root above, one level above `final`,
as `R02.png`, `R02-feedback.png`, `E04.png`, `R02-wide.png` and
`E04-wide.png`. They do not establish native text layout or input behavior.

The [guest procedure](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
initially timed out over SSH. After starting the existing UTM guest,
`vm.py check` and `host.py prepare` failed the session guard. The VirtualMac
and expected UUID checks passed. The console account did not match the
configured test account. The App was never launched in the guest. The
controller disconnected and the guest was suspended after an orderly
shutdown request left it running.

## Native macOS acceptance on December 24, 2026

After resume, SSH and guest identity checks passed again. The login window
owned the console (`/dev/console` belonged to root). The user signed in to
the configured test account and unlocked the desktop. The same guard then
passed without changing the configured identity or permissions.

The guest ran macOS 27.2.1. The controller used
`/opt/homebrew/bin/python3` 3.15.3 and the ordinary local-adhoc Release
bundle identified above. Deep strict signature checks passed on both Macs.
Each launch used only an isolated data directory. The runner's Release,
ReleaseDevice and ReleaseDiscard labels separated fixtures for the same
executable. No host GUI fallback, real hardware, external endpoint, user
database, RF operation or public release was used.

To repeat, follow the linked product runner procedure with a fresh evidence
directory for each group. Run `vm.py check`, then `host.py prepare` and
`host.py launch` for each product as described in the guide. Check the
foreground process, window, input source and field selection before typing.
Use the diagnostic scenarios in `scenario.py` and the controller's window
actions for the loopback trials. Quit each app normally, run `host.py finish`
once per group and reopen the closed copies with CoreStorage. The private
local evidence directory is
`/private/tmp/meshchan-2e4-1798100006018/native-1798101744805`.
It contains the loopback peer sources, the temporary Dart reopen helper,
receipts, reopen logs and guest captures. Only the cropped views listed
below are intended for visual review.

### Input, layout and Save

- At a 1000 × 720 window and the minimum 800 × 632 frame (800 × 600
  content), scrolling exposed the controls and results. The reply ownership
  warning wrapped to two and three lines respectively, above the disabled
  Start button. Preview remained accessible. See `diagnostics-normal.png`
  and `diagnostics-min.png`.
- Checked the Device defaults, invalid input and page navigation. In
  Diagnostics, real Pinyin letter keys produced marked text. The original
  candidate panel and focus evidence showed the intended first candidate
  and matching foreground and focused process. Operation, content mode,
  navigation, Start and Quit deferred during composition. The accessibility
  helper could not press a disabled Start, so a window-relative pointer
  press tested that case. Space committed the expected two characters.
  The original keyboard source was restored. The text survived a page round
  trip and operation change.
- A deliberately incomplete preview returned `invalid_input`. Continue
  editing and then Save on Quit worked. The receipt retained the preview
  error. Independent reopen verified the exact saved draft at revision 1,
  zero History rows and an empty last-used connection pointer.

### Native TCP Check and Cancel

The two negative controls used guest loopback without a listener. Both
failed in Open before protocol submission. Check again became available
after local release. Neither control establishes a specific DNS failure
or system error number. The injected R02 counters above remain separate.

| Setup and explicit action | Observed peer traffic | Result after navigation and Quit |
| --- | --- | --- |
| Bound socket without listen, then enable listen at the same address | No connection during navigation or scrolling. Tab then Space on Check again produced one accept, one DEVICE_QUERY, one APP_START and EOF. | Check succeeded with a fresh observation. A pointer press on disabled Start and a History round trip added no connection. History stayed empty. |
| Unused port, then bind and listen at the same address | One accept after clicking Check again. Withhold the first query reply and click Cancel check. One DEVICE_QUERY, zero APP_START, zero datagrams and EOF. | Cancel applied during initialization. Session and observer cleanup succeeded. Related Check and Start stayed blocked across pages. History stayed empty. |

Both closed stores had zero drafts and no last-used pointer. Review
`open-outcome.png`, `retry.png`, `check-success.png`, `open-refused.png`,
`cancel-min.png` and `cancel-result.png`. A successful Check alone cannot
establish exclusive ownership of a future reply.

### Native PING and E04

The second group under `ping/` used separate copies of closed stores with
a default PING profile and empty History. The first peer incorrectly
applied an APP_START assertion to a queue read and disconnected. Reopen
confirmed one disconnected trial. This trial is excluded from E04. The
corrected peer checked the startup name only for APP_START, answered the
queue read and withheld send confirmation. No product code changed.

| Request / reply / task budget in seconds | UI and independent reopen | Cropped view |
| --- | --- | --- |
| 5 / 2 / 10 | Unknown acceptance. The response deadline expired first. One PING with responseTimeout at 08:53:50.875561 UTC. | `ping/E04-result.png` |
| 1 / 4 / 10 | Possible acceptance with confirmation timeout. Diagnostics, the linked History detail and the single reopened PING agreed at 08:55:50.286179 UTC. The send failure was requestTimeout. | `ping/E04-request-result.png` |

Each corrected trial produced one connection, one query, one startup,
one queue read, one datagram and EOF. Local cleanup finished. Pressing
disabled Start and revisiting Device and Diagnostics left the restrictions
and original observation intact. No second connection or additional row
appeared. Internal registration and Worker counts come from the instrumented
tests above.

All six app processes exited normally with quitPhase ready, resources
released, Worker exited, zero pending requests and zero receive ports.
Both guest runners returned exit code 0. The controller disconnected.

## Review follow-up on qualified BLE isolation

The read-only assessment rejected all isolation evidence before preflight.
Two ledger tests reproduced the refusal for an independently isolated
selection and the missing evidence cutoff. The Worker now retains the
source selection with each uncertain write in memory. For a known source
path, qualified isolation evidence for a different selection can enable
an explicit preflight request until the earliest required proof expires.
The original hold survives observation and an independent Open. A pending
write, an ambiguous source path or the original selection cannot use this
exception. A grant resolving to the same or an ambiguous path still fails.

After the fix, 155 tests passed in the eight suites below. Targeted Dart
analysis and formatting passed. The native runs above preceded this fix.
The ordinary Release app has no qualified isolation provider.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/ble/ble_command_path_test.dart test/ble/ble_start_admission_test.dart \
  test/ble/ble_retained_reply_test.dart test/ble/ble_recorded_process_test.dart \
  test/recovery_status_test.dart test/device_admission_test.dart \
  test/diagnostic_admission_test.dart test/manual_recovery_test.dart
```

## Review follow-up on skipped cleanup saves

The R07 widget test reproduced an incorrect intermediate label after a
skipped registration. Core reports an unattempted cleanup save with
`finalCleanup` set to false. Diagnostics now shows `Cleanup: not attempted`
and reserves the intermediate label for attempted, non-final saves. The
widget tests also checked an intermediate commit and a failed final save.
All 63 tests in the following rerun passed, along with targeted Dart
analysis. The earlier native runs preceded this text correction.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/diagnostics_test.dart test/diagnostic_admission_test.dart \
  test/recording_adapter_test.dart test/diagnostic_worker_test.dart \
  test/manual_recovery_test.dart
```

## Review follow-up on send ERR and registration time

Three regression cases failed before the fix. The loopback peer returned
ERR while PING awaited send confirmation. Link recorded the rejection,
but the UI showed only unknown acceptance. The summary now reports the
observed ERR when the session failure matches the dispatched send opcode.
Acceptance remains uncertain. The observation establishes no RF delivery.
The trial verified one datagram and one original History row after reopen.

A failed registration transaction and cancellation before insert both
left Core's logical time empty. The adapter now captures the first failed
or skipped registration receipt once. The initial snapshot carrying that
receipt, settled snapshot and retained attempt agreed on the UTC time in
both tests. Core's logical timestamp stayed empty.

The seven suites below passed 128 tests. A subsequent negative control
in diagnostics_test.dart passed separately and confirmed that a queue read
ERR does not produce a send ERR message. Targeted analysis and formatting
passed. The earlier native runs preceded these changes.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/attempt_loopback_test.dart test/diagnostic_admission_test.dart \
  test/diagnostics_test.dart test/recording_adapter_test.dart \
  test/diagnostic_worker_test.dart test/manual_recovery_test.dart \
  test/device_admission_test.dart
```

## Review follow-up on late BLE release and Worker exit

Before the fix, the first free-gate snapshot after a delayed BLE release
still reported stopApplied false for both StopRuntime and CancelOperation.
Settling the quarantined lease published that snapshot synchronously.
The Worker now marks Stop applied after Check finishes and before settling
the lease. Both variants preserved the original timeout and its observation
time. The control without a stop request kept stopApplied false.

A Diagnostics widget test reproduced the separate Worker exit issue by
publishing an unfinished PING followed by an exit snapshot. While the Worker
was active, missing receipts were pending. After exit, Diagnostics retained
the registered run and logical result, marked missing result and cleanup
receipts unknown, and reported local release as unconfirmed. The UI no
longer asks the user to wait for the exited Worker.

All 197 tests in the ten suites below passed. Targeted Dart analysis,
formatting and whitespace checks passed. These checks used controlled
software fixtures. The earlier native runs preceded these changes.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/ble/ble_start_admission_test.dart test/diagnostics_test.dart \
  test/device_widget_test.dart test/device_admission_test.dart \
  test/diagnostic_admission_test.dart test/device_quit_test.dart \
  test/diagnostic_quit_test.dart test/runtime_shutdown_test.dart \
  test/runtime_timeout_test.dart test/manual_recovery_test.dart
```

## Review follow-up on R05a initialization timeouts

The controlled USB transport recorded SELF_INFO with the final DEVICE_QUERY
reply withheld. The reverse control received the query reply without
SELF_INFO. Both reached requestTimeout under APP_START because the session
requires both the expected reply and completion of the transport write.
The Device page now names the timed-out initialization step without
claiming which reply was missing.

The four USB and TCP widget cases for DEVICE_QUERY and APP_START failed
the new wording assertions before the fix. Afterward, all 56 tests in the
six suites below passed. The widget cases preserved the observation time,
cleanup status and blocked Check action. Targeted analysis, formatting and
whitespace checks passed. This follow-up used software fixtures only.
The earlier native runs preceded this wording change.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/usb_initialization_transport_test.dart test/device_widget_test.dart \
  test/device_worker_test.dart test/usb_selection_test.dart \
  test/tcp_selection_test.dart test/manual_recovery_test.dart
```

## Review follow-up on wired Check status after Worker exit

Four widget cases reproduced a stale wait message when the Worker exited
during USB or TCP opening or initialization. The Device page now reports
an unknown Check result after exit if no outcome was observed. It also
stops waiting for the first status after admission and stops promising
updates for a lost acknowledgment. Observed success and initialization
timeouts remain visible. Exit alone supplies neither a result timestamp
nor proof of cleanup.

All 103 tests in the eight suites below passed. Targeted analysis,
formatting and whitespace checks passed. The exit cases used simulated
runtime snapshots. The earlier native runs preceded this change.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/device_widget_test.dart test/device_worker_test.dart \
  test/device_quit_test.dart test/runtime_shutdown_test.dart \
  test/runtime_timeout_test.dart test/ble/ble_device_check_runtime_test.dart \
  test/usb_initialization_transport_test.dart test/manual_recovery_test.dart
```

## Review follow-up on an OK before write completion

The TCP session test confirmed that a matching OK can arrive before a
local write completes and the command can still time out. Three App
formatter tests initially showed only the generic send failure for an
early OK followed by a request timeout, transport failure or device ERR.
Diagnostics now reports the OK, unconfirmed local write and unknown device
acceptance, and directs the user to the original run in History. It also
reports a subsequent ERR when the failure matches the send opcode.

The two Link suites passed 33 tests and the four App suites passed 64.
Targeted analysis, formatting and whitespace checks passed. This follow-up
used software fixtures and did not repeat native GUI acceptance.

```bash
(cd packages/meshcore_link && dart test -r expanded --concurrency=1 \
  test/tcp_session_test.dart test/meshcore_session_commands_test.dart)
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1 -r expanded \
  test/diagnostics_test.dart test/attempt_loopback_test.dart \
  test/diagnostic_worker_test.dart test/manual_recovery_test.dart)
```

## Review follow-up on write completion at the deadline

A controlled Link clock delivered OK one microsecond before the request
cutoff and completed the local write exactly at the cutoff. The command
timed out with both observations recorded and its disposition unresolved.
The App regression initially showed only the generic send failure for
these facts. Diagnostics now reports the matching OK and local write
completion separately, keeps device acceptance unknown and points to the
original History run. The missing-write case retains its own warning.

The three Link suites passed 86 tests and the four App suites passed 65.
Targeted analysis, formatting and whitespace checks passed. The earlier
native GUI runs preceded this change.

```bash
(cd packages/meshcore_link && dart test -r expanded --concurrency=1 \
  test/meshcore_session_deadline_test.dart test/tcp_session_test.dart \
  test/meshcore_session_commands_test.dart)
(cd apps/meshchan_app && flutter test --no-pub --concurrency=1 -r expanded \
  test/diagnostics_test.dart test/attempt_loopback_test.dart \
  test/diagnostic_worker_test.dart test/manual_recovery_test.dart)
```

## Final pre-PR validation

After the review fixes, both analyzers passed with fatal infos. The
full App run passed 972 tests. The closed-store interoperability widget
was skipped without its separate driver inputs. Link passed 413 tests,
Core passed 426 and CLI passed 340. The Python driver passed four tests
with `/opt/homebrew/bin/python3` (3.15.3). Device, TCP, Diagnostics and
BLE bridge process suites passed.
All 31 changed Dart files passed formatting. The 41 local links in the
two changed documents resolved and the staged whitespace check passed.

A fresh Xcode derived directory produced an ad hoc Release that passed
deep strict signature verification. The App framework executable SHA-256
was `48e0217d502e3520da5ab0720d45ff5281004156a04b8d0d4d84b3435f29572b`.
The ordinary app ran in the same macOS VM with a fresh copy of the closed
E04 preset. The peer observed one connection, one query, one startup,
one queue read, one send and EOF. Device and Diagnostics retained the
restriction across navigation. The History link opened the original run.
At 800 × 600 content size the confirmation timeout and disabled Start
were visible. A pointer press on Start produced no further connection.

Normal Quit released resources and the Worker exited with zero pending
requests and receive ports. Independent CoreStorage reopen confirmed one
PING with a send requestTimeout at 18:11:24.908356 UTC, matching the UI.
The guest executor returned zero and the controller disconnected. The
earlier Pinyin, Save and Cancel trials were not repeated in this smoke test.
Logs and the cropped `gui/result.png` are local to
`/private/tmp/meshchan-pr-1798135634600`.

## Handoff to 2E.5

Reuse the Worker evaluation, selection fencing, earliest cutoff and
explicit temporary lookup evidence. The UI observation grants no permission.
A future opt-in TCP Check retry would need a single parent intent and budget,
fresh validation and a proven unsubmitted, fully released child. Generic
Open failure, late or unknown cleanup, unresolved initialization, an
uncertain send or read, and a missing PONG confer no retry authority.
BLE preflight must confirm a distinct, known destination path before
isolation can support Commit and Open. Only affirmative quiescence can
clear the original hold. The ordinary Worker has no qualified wired proof provider.
No automatic retry, switch, resend, new persistent state or Worker
replacement is included.
