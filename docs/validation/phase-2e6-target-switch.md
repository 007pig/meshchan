# Phase 2E.6 target switching

On December 25, 2026, the initial working tree was clean. After fetching,
local master and origin/master both pointed to
`4f3ad2ddb560a4c1d28a2dfa6b985f9dc66cef23`, the merge of PR #93.
The working branch was `phase-2e6-target-switch`. The
[admission and counting contract](../releases/phase-2e-plan.md#counting-contract),
[retry handoff](phase-2e5-tcp-retry.md#handoff-to-2e6) and
[selection rules](../releases/phase-2d-delivery.md#choose-a-connection-for-this-session)
apply. All inputs were temporary local fixtures. No physical device or radio
was used.

## Reproduction and behavior

Before implementation, both the pending-acknowledgment [widget test](../../apps/meshchan_app/test/device_widget_test.dart)
and the [Worker loopback test](../../apps/meshchan_app/test/attempt_loopback_test.dart)
expected one “Stop and switch…” control and found zero. The latter had
already observed success with the socket close blocked. The existing
selection controls were correctly unavailable.

Both pages now observe one [session switch](../../apps/meshchan_app/lib/device/target_switch.dart).
The dialog holds a draft and reads a separate page with Worker revisions.
A confirmed switch consumes the original scoped stop callback once.
Replacement and withdrawal advance the version, even between two choices
of the same row. The [connection session](../../apps/meshchan_app/lib/runtime/connection_session.dart)
checks the load token, ID, revision and pending edits before installing a
fresh pending row. It tracks outstanding confirmation receipts across
withdrawal. The switch itself never issues ConfirmConnection. Only a
subsequent explicit action can obtain execution admission.

## E05 measurements

The widget used one Worker isolate and one seeded directory per trial.
Command-port markers sampled the counters while the socket and observer
were independently held. A, B and C each had a distinct owned listener.
The resolver was explicit. Production system connector DNS counts are
unknown. List reads and Cancel messages are excluded from device requests.

| Barrier | Measured result |
| --- | --- |
| R03b | Check A had one user intent, Worker request, child, factory, Open, lookup, dial, delivery and accept. The peer saw DEVICE_QUERY then APP_START. Close requests/completions were 1/0. |
| First B, then C | One scoped Cancel A. No more close requests, device requests, discoveries or confirmations. The pointer remained A. The independent trial changed the destination from Diagnostics and returned to Device. |
| R03c | Socket closes reached 1/1. Observer cancellation was still blocked and the lease was held. Replacing C with B and then C again added no close or access. |
| Observer and lease released | A kept its original target, success and observation times. After navigation and clock advancement only C was pending. No source was confirmed. |
| Explicit C confirmation | Two confirmations total including A. The pointer became C. The access counts were still A's alone. |
| Independent evidence, new Check | A had request/lease 1/1. C had 2/2. A stale UI action, old release messages and rejected Cancel A left C waiting for its own replies. C added one each of intent, request, child, factory, Open, lookup, dial, delivery and accept, two initialization submissions and one completed close. |
| Ordinary ownership rules | Two direct Worker probes for C (Check and recorded Start) failed before admission. Zero additional children, factories, connections or registrations. The controlled proof is confined to tests. |

Across these trials B had zero device requests and no downstream activity.
All Checks had zero datagrams, registrations, logical saves, cleanup saves
and new History IDs. Independent Core reopen after shutdown found empty
History. Quitting before confirmation restored A pending on a fresh launch
with zero device intents. Dismissing a draft, expiring the dialog on natural
completion and withdrawing a confirmed switch preserved A's pointer. The
lookup interruption observed one lookup and no dial after late resolution.
The query interruption stopped after DEVICE_QUERY with no APP_START.

## Ordering and persistence

- [Selection races](../../apps/meshchan_app/test/connection_session_test.dart)
  held the first read across B → C → B, delivered duplicate success or a
  late failure, and exercised cancellation, Quit, deletion, edit, edit back
  and read failure. Different saved IDs shared an endpoint. Only the newest
  valid version could install a row. A USB Refresh reply contributed one
  enumeration and no transport. Its list was discarded.
- [Retry](../../apps/meshchan_app/test/tcp_retry_test.dart) stopped in both
  waits, during root verification and after admission of child two.
  [BLE](../../apps/meshchan_app/test/ble/saved_ble_admission_test.dart) crossed
  four message barriers for manual and saved Check and Responder. Before
  Commit there was no child, Open or registration. After admission the
  controlled proxy saw one Open, no native connection and a single record
  only for Responder. [Scan](../../apps/meshchan_app/test/ble/ble_scan_runtime_test.dart)
  withheld a grant and separately delayed native release. A retired grant
  did not activate the backend. A frozen row could not authorize reuse.
- [R07c](../../apps/meshchan_app/test/diagnostic_admission_test.dart) switched
  after registration and before transport creation. Ping and finite Responder
  each had one request, child, committed registration and logical save,
  two cleanup commits and one reopened original ID. Factories, Opens,
  protocol submissions and datagrams were all zero.
- [E04](../../apps/meshchan_app/test/manual_recovery_test.dart) switched
  during a held save after Ping timed out. One original request and child
  produced one factory, Open and delivery, four submissions, one datagram,
  one registration, one logical save, three cleanup saves and one History
  ID. The late reply did not revise the result or time.
- [Quit](../../apps/meshchan_app/test/device_quit_test.dart) during successful
  Check cleanup discarded the pending destination for Save, Discard and
  Continue editing. The original observation time survived. Independent
  reopen found one draft only after Save and no History.

## Reproduction environment

Local evidence is under `$TMPDIR/tmp.PtOGmgnD81`. The SDK was Flutter
3.50.0 stable (ab2912035e), Dart 3.14.0 on macOS arm64, and
`/opt/homebrew/bin/python3` 3.15.3. The Apple tools preceded Homebrew
in PATH. The workspace lockfile was enforced offline.

## Signed guest trial

The previous ignored macOS build directory was moved aside before running
`flutter build macos --release --no-pub` in the App. The new 51.2 MB bundle
reported an ad hoc signature and passed
`codesign --verify --deep --strict --all-architectures` before and after the
copy. The executable and App.framework in the running fixture matched the
host by SHA-256.

| File | SHA-256 |
| --- | --- |
| Meshchan | `4dbaaa6029a445174652c82f6f7d35c8add5bbf886ee335719e6d3897131b79d` |
| App.framework/Versions/A/App | `9b196ba267a1d1cc9cf45e983043ff24f4a5cbec55cdfa924c571b7a9d3af9ba` |

The [guest product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
verified the owned fixture, executable, foreground and input owner on
macOS 27.2.1. The test helper repositioned the window to fit above the Dock.
No product code or signature was changed for the guest.

1. With 1100 × 850 content, explicitly confirm A, set both timeouts to
   300 seconds and click Check. An owned guest listener held DEVICE_QUERY.
   Inspect the active control and B confirmation. Escape dismissed the draft
   and returned focus to the request field with its value intact. A remained
   active. No second connection or EOF occurred.
2. With 800 × 600 content, navigate to Diagnostics, inspect the same switch
   entry, return to Device and scroll. Inspect the manual and saved choices.
   Select C and click Stop and switch. The listener saw EOF on A without
   APP_START. Device displayed the original canceled Check and successful
   session and observer cleanup. C appeared pending. After explicit confirmation,
   Device and Diagnostics still displayed the ownership warning and blocked
   Check and Start. The final peer log had one A accept, one DEVICE_QUERY,
   one EOF and no B or C accepts. This guest trial did not hold socket close
   or simulate independent ownership. The controlled trials above exercised
   post-stop replacement and withdrawal.
3. In Drafts, review the original Pinyin preedit image and native focus facts.
   Save, navigation and Quit deferred with the marked input intact. A natural
   Space committed the selected candidate. The original input source was
   restored and verified by actual Latin input. Save, Quit and Continue
   editing, then Quit and Save succeeded. The shutdown receipt reported
   resources released, Worker exited, zero pending requests and zero receive
   ports. Reopening the closed copy via Core verified three saved configurations,
   pointer C, no History and one revision-two draft with the expected text.
   The peer stopped and the executor exited zero. The VM connection was closed.

Local evidence includes `e05gui/events.txt`, `closed`, `vmstatus` and the
`e05gui/Release` captures named `wide`, `reviewB`, `diagnostic`, `compact`,
`compactList`, `reviewC`, `stopped`, `pendingC`, `confirmed` and `related`.
Only owned loopback endpoints and synthetic inputs were used.

## Validation notes

The first diagnostic widget run stalled on an acknowledgment created
outside the widget clock. A later fresh-launch probe created a controller
outside the real asynchronous zone. Both focused runs were stopped and
the fixtures corrected. A revision mismatch test waited for a runtime event
after a model-only rejection. Observing the model fixed that timeout.
The initial analyzer found three missing control-flow braces. All of these
checks subsequently passed. No timeout or signature requirement was relaxed.

The 27-file focused run passed 557 tests. Five more cases covered saved
USB and BLE destinations, a displaced confirmation with a held receipt,
scan quarantine and Worker loss. The first complete run had 1,071 passes,
one conditional skip and one failure. The new quarantine test looked for
an unconfirmed-release notice on the switch. The Worker projects a
quarantined scan as a fault. This retires the destination and leaves the
shared resource warning visible. The corrected test checks the fault,
shared warning, missing destination and denied access. A wrong generation
kept quarantine in force. Matching late release returned the runtime to
ready without applying the destination. An unreported Worker exit left
ownership unknown and preserved form text. The focused rerun of both
extended files passed all 96 tests.

The final complete App rerun passed 1,072 tests with zero failures in
five minutes. The conditional closed-store interop widget test skipped
because its separate input directories and expectations were absent.
The E05 closed-directory checks ran independently and passed.

The locked offline dependency check and both fatal-info analyzers passed.
Link passed 423 tests, Core 426 and meshctl 340. All four Python unit tests
and the device, TCP, diagnostic and BLE bridge process suites passed.
Format verification covered all 22 changed or new Dart files. The 18 new
relative links and anchors resolved and the baseline diff passed the
whitespace check. The signed guest build used the same product sources.
Subsequent changes were confined to tests and documentation.

### Commands

From the repository root, run the [pre-PR checks](../testing.md#review-fixes-and-pre-pr-validation)
with a new evidence directory and a clean macOS build directory. Keep
Flutter invocations sequential. The Release build ran before the longer
test suites so the guest could use the verified bundle during regression.

```bash
set -eu
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
PYTHON=/opt/homebrew/bin/python3
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
WORK="$(mktemp -d)"
"$DART" --version
"$PYTHON" --version
flutter pub get --enforce-lockfile --offline
dart analyze --fatal-infos
(
  cd apps/meshchan_app
  flutter analyze --no-pub --fatal-infos
  flutter build macos --release --no-pub
  codesign --verify --deep --strict --all-architectures \
    build/macos/Build/Products/Release/Meshchan.app
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{connection_session,connection_actions,saved_connections,tcp_selection,usb_selection}_test.dart \
    test/{tcp_retry,manual_recovery,recovery_status,attempt_loopback,device_admission}_test.dart \
    test/{device_check,device_worker,device_widget,diagnostics,diagnostic_admission}_test.dart \
    test/{device_quit,diagnostic_quit,runtime_timeout,runtime_shutdown}_test.dart \
    test/ble/{saved_ble_admission,saved_ble_withdrawal,saved_ble_lifetime,saved_ble_ui}_test.dart \
    test/ble/{ble_start_admission,ble_retained_reply,ble_scan_runtime,ble_scan_dispatcher}_test.dart
  flutter test --no-pub --concurrency=1 -r expanded
)
for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
  (cd "$member" && dart test -r expanded)
done
"$PYTHON" -m unittest discover -s tool -p 'check_tcp_process_test.py'
for suite in device tcp diagnostic ble_bridge; do
  "$PYTHON" "apps/meshchan_app/tool/check_${suite}_process.py" \
    --dart "$DART" --evidence-root "$WORK/$suite"
done
git diff --name-only 4f3ad2d -- '*.dart' | xargs dart format --output=none --set-exit-if-changed
git diff --check 4f3ad2d
```

## Handoff to 2E.7

Reuse the parent retry state, gate and matching lease, Check release and
gate release, diagnostic resource and persistence observations, BLE broker
idle notification, discovery ownership and scoped Prepare retirement.
[RuntimeController.switchReleased](../../apps/meshchan_app/lib/runtime/controller.dart)
reports the local side only. Recovery evidence and Worker admission remain
independent. A fault or exit drops switch intent. Loss of a Worker alone
cannot settle an unreported database commit, establish native release,
prove that a remote command stopped or authorize a new owner. Keep these
outcomes unknown until reconciled. This step does not implement replacement,
replay or offline recovery.
