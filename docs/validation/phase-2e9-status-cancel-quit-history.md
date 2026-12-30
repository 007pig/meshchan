# Phase 2E.9 operation status, cancellation, Quit and History

## Baseline and boundaries

On December 29, 2026 the clean local master and freshly fetched origin/master
both resolved to `44c6565cf5516749f6c277fdbd6badad47872ecd`, including #96
head `3950a47f10f1bdd493007dcdaf348ec04b6f2160`. Work continued on
`phase-2e9-status-cancel-quit-history`. See the [counting contract](../releases/phase-2e-plan.md#counting-contract)
and [recovery handoff](phase-2e8-runtime-recovery.md#handoff-to-2e9).
This is an engineering run of 0.1.0-rc.1+10, schema 2. All data directories
belong to tests. No user store, physical device, deployment or RF was used.

## Reproduction and corrections

The first added assertion in `device_widget_test.dart` retained the real
Cancel check button before A's rejection. Invoking it during B's admission
produced cancellations **[1, 2]** instead of **[1]** at line 687 before
the fix. The Check callback now captures the parent handle and runtime key.
The diagnostic callback captures its own handle. Stop scan uses the host
reservation before a native scan number exists. The scope survives navigation
and selection changes but expires on replacement. A stale cancellation
failure cannot attach to another handle.

The owned-loopback independent E05 trial invokes the saved Cancel A and
switch confirmation during C's DEVICE_QUERY. It also deliberately sends a
stale controller request, accounting for the second cancellation envelope.
C still waits for and accepts its own initialization replies. The UI callbacks
add no request. The related-path trials retain their hold after local release.
Queued and late OK and ERR are separate cases. R05a, R05b, R05c and R06
distinguish initialization, queue-read and send timeouts from confirmed
acceptance without a matching PONG. A responder with zero replies remains a
valid finite result.

## Concurrent Quit and independent storage verification

[quit_matrix_test.dart](../../apps/meshchan_app/test/quit_matrix_test.dart)
uses a real isolate, dispatcher, controller, recovery, coordinator and Flutter
dialog. Two HostPlatformDispatch calls and one lifecycle request share each
decision. The first harness run returned three vetoes and stalled in teardown.
After moving inbound requests to the real event loop, targeting the dialog's
own Save and guarding teardown, the isolated backoff case and all 20 cases
passed. The interrupted fixture had no release receipt and was left unopened.
Its durable outcome is unknown.

Each row below ran twice in new directories, once confirming immediately
and once continuing before a new Quit. The initial draft and run sets were
empty. One request and one child were observed in every trial. Each Continue
left zero shutdown intents and reports. Every final Quit produced one intent,
one Worker shutdown envelope and one release callback. Repeating Quit did
not increment them. The owner was released, the Worker exited and pending
requests, client ports and active test timers were zero. No replacement
was allowed. Counts are cumulative through shutdown. The additional device
starts attributable to the decision were zero in every case.

| Barrier | After Continue | Immediate confirmation | Opens / submissions / datagrams | New IDs |
| --- | --- | --- | --- | --- |
| TCP Check delay | Advance two minutes, no wakeup. A rolled-back Save retained the draft until a later Save. | Retry revoked | 1 / 0 / 0, one resolver call and zero deliveries | 0 |
| Ping after acceptance | Peer releases the queued PONG during the decision, original result completed | Original result canceled, peer drops late reply after close, acceptance retained | 1 / 5 / 1 | 1 |
| Check transport close | Original cleanup continues | Hold release until Stop is observed | 1 / 2 / 0 | 0 |
| Check observer cancel | Gate remains occupied | Wait for cancellation completion | 1 / 2 / 0 | 0 |
| Check with pending switch | Manual USB replaced by manual TCP, both discarded, original stop stands | No destination installed, one scoped Check cancel | 1 / 2 / 0 | 0 |
| Parameter resolution | Finish original Ping | Cancel before registration | 1 / 5 / 1 or 0 / 0 / 0 respectively | 1 or 0 |
| Registration before commit | Finish original Ping | Commit once, canceled before factory, no open | 1 / 5 / 1 or 0 / 0 / 0 respectively | 1 |
| Logical save, final cleanup save, maintenance read | Three separate trials finish their original work | Stop waits for the blocked transaction or read | 1 / 5 / 1 each | 1 each |

Each opened scripted transport closed once. Backoff used a real TCP transport
with a controlled temporary resolver failure and one close request. Native
socket close is N/A there. Other matrix transports were scripted, so server
accepts are N/A. Each Check observer received and completed one cancellation.
Each recorded case counted one record invocation, one INSERT and one commit.
Logical and final cleanup receipts were committed. The initial five rows saved
one draft at revision 1. In the remaining rows immediate confirmation discarded
the edit and the Continue branch eventually saved it. The exact body was
`Draft  \n测试  \n` with literal spaces and LF characters.

After normal closure, read-only SQLite checks compared the draft ID, revision,
body, empty last-used pointer and full run ID. Each run was already settled
with the exact encoded logical and cleanup summaries and no recovery timestamp.
Two subsequent independent Core opens verified the same data. The first
exclusive recovery therefore could not conceal a missing final save.

## Additional checkpoints

- E03 in `tcp_retry_test.dart` clicks Cancel check during the first delay.
  One Worker child, lookup, factory and open, no transfer or accept, no
  protocol submission, registration or new History ID. One active wakeup
  at the barrier, none after cancellation. Advancing beyond the budget
  produces no further firing or scheduling. The ordinary combined system
  connector still cannot establish temporary DNS failure.
- R03a holds DNS. R03b and R03c in `attempt_loopback_test.dart` hold
  RawSocket close and Check observer cancellation separately. One resolver,
  open, transfer and accept, two submissions, zero datagrams. The peer
  confirms EOF. Close requested/completed and observer requested/completed
  progress from 1/0 and 0/0 to 1/1 and 1/0 and finally 1/1 and 1/1.
  The original observation time stays fixed. Late proof with an obsolete
  lease cannot release a newer lease. R04 and the independent E05 control
  retain the distinction between local release and remote authorization.
- R07a invalidated selections and R07d starts after irreversible Stop are
  refused before access. Default BLE Prepare (R07b) returns
  `commandPathUnverified` for Check and recorded Start. The separate
  controlled grant in `ble_recording_order_test.dart` verifies one committed
  ID before connection creation. In the R07c Ping and Responder switches
  the committed ID survives cancellation with zero factory calls.
- `connection_actions_test.dart` tests both decisions while the original
  picker is open and again with the destination read reply held. It invokes
  the stale confirmation and delivers duplicate read replies. All four
  closed databases retain A as last used with zero drafts or runs after
  Discard. The A, B and C loopback scenario separately verifies explicit
  confirmation and independent access to C.
- A reentrant command refresh during Profiles initialization initially
  attempted to rebuild an ancestor during layout. Deferring this notification
  until the end of the frame fixed the regression. Waiting on an already
  settled export also delayed entry into the connection decision. The
  coordinator now waits only when pre-writer work exists. The 13-case
  targeted rerun passed, including live composition during connection Save.
- `export_test.dart` covers summary, panel, staging, admitted writer,
  publication and cleanup. The old panel's matching close can clear its
  outstanding sheet after handoff. Its late open or close cannot displace
  a newer sheet. The two-generation trial counted two panel opens, two
  cancellations and zero publications. A separate admitted output remains
  owned after runtime shutdown. The History view keeps the inherited
  result distinct from a current job.
- `recovery_navigation_test.dart`, `recovered_forms_test.dart`,
  `recovered_draft_test.dart` and `recovered_history_test.dart` exercise
  hidden editor conflicts, lost receipts, draft/settings Save permits and
  History reconciliation. R08 without matching proof leaves ownership
  and unread History changes unknown. In E07 the first replacement restores
  only a pending candidate, makes nine offline requests, and has no peer
  before explicit confirmation and a separate Check. A subsequent real
  Check produces one peer. Repeated recovery after that Check retains
  command ownership restrictions, including across failed candidates.
  Final independent History is empty.
- Core's four-operation export test recursively inspects parsed JSON
  keys and string values, with sensitive sentinels in profile metadata,
  path and content fixtures. It checks allowed fields and retains null,
  false and zero. These fixture strings exercise omission and leakage,
  not a live BLE or serial session.

### Subscription accounting

Values below are created / peak / cancel requested / completed / remaining.
The fixture delays actual cancellation completion separately from removal.

| Role and test | At barrier | After release |
| --- | --- | --- |
| Device and Diagnostics runtime listeners, each of three simulated generations | 2 / 2 / 2 / 0 / 2 | 2 / 2 / 2 / 2 / 0 |
| Four document listeners plus the navigation listener in desktop tests | 5 / 5 / 1 / 0 / 5 at unmount, then 5 / 5 / 5 / 0 / 5 | 5 / 5 / 5 / 5 / 0 |
| Recording cleanup stream | 1 / 1 / 1 / 0 / 1 | 1 / 1 / 1 / 1 / 0 |
| Recording save stream | 1 / 1 / 1 / 0 / 1 | 1 / 1 / 1 / 1 / 0 |
| BLE passive discovery plus GATT event observer during Worker loss | 2 / 2 / 1 / 0 / 2 | 2 / 2 / 2 / 2 / 0 |

Profiles notifications forwarded once per mounted command probe and zero
times after disposal. The independent recovery fixture starts and retires
eight passive listeners, peak one. In the BLE bridge test the two root
receive ports reach zero before GATT cancellation finishes. The gated
backend observes transport cancellation before passive cancellation.
The failed passive control observes one request, zero successful completions
and a blocked replacement. Counts for internal Worker proxy subscriptions
and individual Flutter framework listeners remain unknown. Controller
receive ports are counted separately from bridge ports.

## Native host and ordinary guest

The host used Flutter 3.50.0 (ab2912035e), Dart 3.14.0 and
`/opt/homebrew/bin/python3` 3.15.3 with Apple Clang first. The external Debug
build used the Runner workspace and TestAction with
`MESHCHAN_TEST_HOST=disabled-owner-v1`. The app and test bundle were under
the new Derived/Build/Products/Debug directory. TEST_HOST ended in
`Meshchan.app/Contents/MacOS/Meshchan`. The generated xctestrun resolved
the same product and injected the disabled-owner variable. Test execution
started only after inspecting these settings. All 22 RunnerTests passed.

From apps/meshchan_app, with W set to a new absolute directory under
/private/tmp, the commands were as follows. The recorded xctestrun name
is specific to this SDK and architecture.

```bash
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
flutter build macos --debug --no-pub --config-only
xc=(xcodebuild -workspace "$PWD/macos/Runner.xcworkspace" -scheme Runner
    -configuration Debug -destination 'platform=macOS,arch=arm64'
    -derivedDataPath "$W/Derived" -parallel-testing-enabled NO)
"${xc[@]}" -showBuildSettings
"${xc[@]}" build-for-testing
xcodebuild -project macos/Runner.xcodeproj -target RunnerTests -configuration Debug \
  SYMROOT="$W/Derived/Build/Products" -showBuildSettings
run="$W/Derived/Build/Products/Runner_macosx27.3-arm64.xctestrun"
plutil -p "$run"
# Verify the external product and disabled owner before continuing.
(cd "$W" && xcodebuild -xctestrun "$run" -destination 'platform=macOS,arch=arm64' \
  -parallel-testing-enabled NO -resultBundlePath "$W/Runner.xcresult" test-without-building)
```

The previous macOS build was moved aside before
`flutter build macos --release --no-pub`. Universal arm64 and x86_64,
local-adhoc, deep strict verification before and after transfer. The ordinary
Release launcher SHA-256 was
`67dc274ae6b761e2f10dd1f4ffff75e3dcb1a5756c366cd31d75f31ee567be6c`.
App.framework was
`994a1716bdff58144203f5895e70f07a79a64d071c0288dafd218dc9e65e1fb8`.

The [clean guest procedure](../macos-vm-gui-testing.md#automatic-start-and-reconnect)
initially timed out waiting for an address or SSH. Check and a fresh up/check
succeeded on macOS 27.2.1 with SIP enabled. The guest clock showed December
27. Host dates identify this run. The signed executor launched the ordinary
entry twice, with only an owned `--data-dir`. It verified process identity,
arguments, foreground and focus. A temporary guest-only copy of the layout
driver moved the window above the Dock when the wide height was constrained.
The two measured outer sizes were 800 × 632 and 1100 × 882. Device,
Diagnostics and History were inspected at both sizes. Tab moved focus and
scrolling exposed lower controls and long History text. No Refresh of USB
or native radio scan was requested. In-flight operation layouts used widgets.

The native Save panel opened from empty History. Escape left the summary
generated, writer unadmitted and file unpublished. Command+comma opened
Settings. The guest's Simplified Pinyin source showed underlined
`zhong wen` and first candidate 中文. The body, focus PID and selection
[9, 0] survived Save, navigation and Quit. Each retained image and focused
field was reviewed before Space. Command+S saved the committed text. ABC
input appended `abc`. Continue editing, Undo, a fresh edit, main-window
Close and Escape preserved the intended draft and selection [5, 0].
Command+Q and Save closed normally. SQLite quick_check returned ok, schema
2, one draft titled `vmrelease`, revision 2, body `中文abc`, zero runs.
An independent launch on a closed copy showed revision 2 and the same
focused body. File → Close Window closed it. Read-only inspection verified
the same full ID and body. Both launches emitted one shutdown report each,
owner released, Worker exited, zero requests and ports, zero maintenance
failures. Executor exit was zero, its lock absent. The guest was disconnected
and suspended. Successful publication and cleanup failures used isolated
tests, not the guest's default Save location.

## Regression commands and handoff to 2E.10

Run these blocks serially in Bash from the repository root. The commands
below stop on failure for reproduction. During this investigation the
groups were allowed to continue so that other failures could be detected.
The [shorter group](../testing.md#application-runtime-1d3) includes the
socket progress and observer probes.

```bash
(
  set -eu
  export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
  flutter pub get --enforce-lockfile --offline
  dart analyze --fatal-infos
  (
    cd apps/meshchan_app
    flutter analyze --no-pub --fatal-infos
    flutter test --no-pub --concurrency=1 -r expanded \
      test/activity_test.dart test/quit_matrix_test.dart test/{app,desktop,host_bootstrap,runtime,runtime_shutdown,runtime_timeout,runtime_verification}_test.dart \
      test/{runtime_recovery,recovery_navigation,recovered_draft,recovered_forms,recovered_history}_test.dart \
      test/{device_widget,device_check,device_worker,diagnostics,diagnostic_worker}_test.dart \
      test/{draft_worker,draft_editor,draft_widget,draft_departure_regression,profiles}_test.dart \
      test/{history,history_worker,export,recording_adapter,recording_worker}_test.dart \
      test/{connection_session,connection_actions,saved_connections,device_quit,diagnostic_quit}_test.dart \
      test/{tcp_retry,manual_recovery,attempt_loopback,device_admission,diagnostic_admission,recovery_status}_test.dart \
      test/ble/{ble_discovery,darwin_ble_backend,ble_scan_runtime,ble_device_check_runtime}_test.dart \
      test/ble/{ble_start_admission,ble_worker_proxy,ble_retained_reply,ble_recording_order,saved_ble_admission}_test.dart
    flutter test --no-pub --concurrency=1 -r expanded
  )
  (cd packages/meshchan_core && dart test --concurrency=1 -r expanded \
    test/storage/ownership_test.dart test/recording/{recording,projection,recovery,run_store}_test.dart \
    test/history/{history,recording_history,retention,export}_test.dart)
  for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
    (cd "$member" && dart test --concurrency=1 -r expanded)
  done
  git diff --check
)
(
  set -eu
  export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
  FLUTTER=/opt/homebrew/share/flutter/bin/flutter
  DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
  PYTHON=/opt/homebrew/bin/python3
  "$DART" --version
  "$PYTHON" --version
  WORK="$(mktemp -d)"
  printf 'Evidence directory %s\n' "$WORK"
  "$PYTHON" -m unittest discover -s tool -p 'check_tcp_process_test.py'
  for suite in runtime draft profile history device tcp diagnostic ble_scan ble_bridge; do
    "$PYTHON" "apps/meshchan_app/tool/check_${suite}_process.py" \
      --dart "$DART" --evidence-root "$WORK/$suite"
  done
  "$PYTHON" apps/meshchan_app/tool/check_ble_recorded_process.py \
    --flutter "$FLUTTER" --dart "$DART" --evidence-root "$WORK/ble_recorded"
  (
    cd apps/meshchan_app
    "$FLUTTER" build macos --release --no-pub
    codesign --verify --deep --strict --all-architectures \
      build/macos/Build/Products/Release/Meshchan.app
  )
)
```

The offline lockfile resolution and both fatal-info analyzers passed.
The focused Flutter group passed 971 tests. The full suite passed 1,253
with one skip. The external closed-copy renderer in `interop_test.dart`
needs INTEROP_DIR and INTEROP_EXPECTED from the
[separate interoperability run](phase-2d8-storage-interop-privacy.md#reproduce).
The link suite passed 423 tests and meshctl passed 340.

The initial focused and full Core runs had one failure each. The new
redaction assertion treated the allowed failure domain value `host` as
an endpoint key. The test now checks the exact domain, rejects sensitive
field names and searches parsed keys and string values for embedded
sentinels. No production serialization changed.
The single export test, focused Core group (148) and full Core suite
(433) all passed on rerun. Both analyzers passed again. Formatting all
40 changed Dart files in check mode found no differences.

All four Python harness tests and all ten process suites passed. In the
TCP process suite, three Checks and three recorded diagnostics produced
six client EOF observations and three independently reread IDs. The saved
target control restored a pending choice. Its one Check and one diagnostic
produced two accepts, two client EOF observations and one reread ID.
Both reported release, Worker exit and zero pending requests and ports.
These are separate multi-operation totals. The second Release build warned
about stale Debug output paths outside its build root. Deep strict codesign
verification passed for all architectures. Both binary hashes matched the
guest build above.

### Owned loopback counts

After adding the test-only RawSocket counters, the focused
`attempt_loopback_test.dart` and `ble/ble_gatt_transport_test.dart` run
passed 173 tests. A second full Flutter run with `MESHCHAN_TEST_COUNTS=1`
passed 1,253 with the same single interoperability skip. All 20 socket
count lines matched the focused run. The following are observations per
trial. Writes count
each socket call, including short writes. Progress sums returned bytes and
matches independently parsed frames including three framing bytes each.
A different schedule may split a write. Datagrams are included in submissions.

| A | Write calls / bytes | Submissions / datagrams | Send OK / ERR / matching PONG | New IDs |
| --- | --- | --- | --- | --- |
| Lookup fails | 0 / 0 | 0 / 0 | N/A | 0 |
| Check succeeds | 2 / 24 | 2 / 0 | N/A | 0 |
| R05a query timeout | 1 / 5 | 1 / 0 | N/A | 0 |
| R05a application start timeout | 2 / 24 | 2 / 0 | N/A | 0 |
| R05b read timeout | 5 / 78 | 5 / 1 | 1 / 0 / 0 | 1 |
| E04 and R05c send timeout | 4 / 74 | 4 / 1 | 0 / 0 / 0 by termination | 1 |
| Explicit send rejection control | 4 / 74 | 4 / 1 | 0 / 1 / 0 | 1 |
| R06 accepted without PONG | 4 / 74 | 4 / 1 | 1 / 0 / 0 | 1 |
| Quiet Responder | 3 / 28 | 3 / 0 | N/A | 1 |
| Two-response control | 6 / 116 | 6 / 2 | 2 / 0 / N/A | 1 |

Every trial issued one child, lookup, factory call and open. Except for
lookup failure, there was one delivery, one accept, one socket close
request, one completion and peer EOF. For each timeout the blocked B
was tested separately as Check and Start. Its incremental accepts, writes
and registrations were zero. In the eight send-timeout trials, the fixture
queued one OK or ERR before closure or generated it later. The attempted
redirection to B discarded that reply. The terminal observation stayed
fixed. Each A had one committed registration, one logical save, two
intermediate cleanup saves and one final cleanup save under the same ID.
No socket counter measures RF or determines whether the remote command
was executed.

### Remaining integration work

Reuse the Quit matrix, the E05 independent path and the E07 candidate
failure controls alongside the closed-copy interoperability run. The ordinary
guest covered offline decisions and composition. It did not reproduce the
controlled Worker failures, DNS classification, blocked sockets or staged
transactions. The command tests capture scope when Dart receives a command.
They do not measure delay between AppKit sending a string and Dart receiving
it. Reused operation numbers across three generations were exercised with
controlled models. The real recovery and native tests ran separately.
Individual internal proxy subscriptions, remote execution after a timeout
and RF counts remain unknown. Hardware, external deployment and release
qualification are outside this run.

## Review follow-up on Check attribution

The widget regression reproduced a completed TCP retry message above
Previous Check while a Ping awaited admission. Device now places retained
retry and cancellation messages with the previous Check. A refused request
without a child has its own heading and request ID when available.
The regression checks both window sizes through Ping admission and cleanup.
The focused follow-up passed 101 tests, formatting and Flutter analysis.
The full suites and guest results above preceded this presentation fix.

```bash
cd apps/meshchan_app
flutter test --no-pub --concurrency=1 -r expanded \
  test/{activity,device_widget,diagnostics,tcp_retry}_test.dart
```

### Pre-PR verification on December 30, 2026

After the attribution fix, locked offline resolution and both fatal-info
analyzers passed. The full Flutter suite with `MESHCHAN_TEST_COUNTS=1`
passed 1,253 tests with the same external interoperability skip. All 20
TCP observations matched the focused run. The incremental Release failed
deep strict signature verification for App.framework. After moving the
macOS build directory aside, a clean `flutter build macos --release --no-pub`
passed `codesign --verify --deep --strict --all-architectures` with the
existing ad hoc signature. The earlier guest and RunnerTests results
apply to the build before the presentation fix.
