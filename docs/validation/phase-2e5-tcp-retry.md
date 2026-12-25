# Phase 2E.5 · Optional retries within one TCP Check

## Baseline and scope

On December 24, 2026, GitHub reported [PR #92](https://github.com/007pig/meshchan/pull/92)
merged. The clean fetched master at `401c462dc52366d1f6cb9498317ab77ca9746521`
had no tree difference from the final head
`dda4835ae42da47b4f734345894f9a97461cf582`. Work began on
`codex/phase-2e5-tcp-retry`. The two initial Device tests failed at the
missing checkbox after saved TCP confirmation. Neither reached a second
attempt or a cancelable delay on that baseline.

The [counting contract](../releases/phase-2e-plan.md#counting-contract)
and [manual recovery handoff](phase-2e4-manual-recovery.md#handoff-to-2e5)
apply. The [system connector](../protocol/tcp-transport.md) still receives
the original host and port. Its internal DNS count and address attempts
are unknown. Only an explicit resolver can report a temporary lookup
failure before dialing. The private TCP failure constructor ties this
cause to the same evidence object. The first logical result must have
that cause during Open. A later exception or a zero delivery count
cannot establish it.

## Controlled observations

[Device trials](../../apps/meshchan_app/test/tcp_retry_test.dart) used
the actual page, Controller and Worker dispatcher in a separate isolate,
a controlled clock and resolver, a single-address loopback listener and
fresh stores. The test captures each evidence object before retirement.
External requests count Check envelopes only. The table gives cumulative
observations through idle, including advancing the Worker clock beyond
the original budget and replaying saved wake callbacks where applicable.

| Trial | Intents / requests / children | DNS / Open / dial | Delivered / accepted | Submissions |
| --- | --- | --- | --- | --- |
| E01 through confirmation and opt-in | 0 / 0 / 0 | 0 / 0 / 0 | 0 / 0 | 0 |
| R02 default | 1 / 1 / 1 | 1 / 1 / 0 | 0 / 0 | 0 |
| R02 after explicit Check again | 2 / 2 / 2 | 2 / 2 / 1 | 1 / 1 | 2 |
| First success | 1 / 1 / 1 | 1 / 1 / 1 | 1 / 1 | 2 |
| E02, saved and manual | 1 / 1 / 2 | 2 / 2 / 1 | 1 / 1 | 2 |
| Third success | 1 / 1 / 3 | 3 / 3 / 1 | 1 / 1 | 2 |
| Exhausted | 1 / 1 / 3 | 3 / 3 / 0 | 0 / 0 | 0 |
| E03, cancel first wait | 1 / 1 / 1 | 1 / 1 / 0 | 0 / 0 | 0 |
| Cancel second wait | 1 / 1 / 2 | 2 / 2 / 0 | 0 / 0 | 0 |
| R03a, cancel pending lookup | 1 / 1 / 1 | 1 / 1 / 0 | 0 / 0 | 0 |

All successful exchanges had one DEVICE_QUERY followed by one APP_START,
one socket close and EOF. Each child used one factory, one Open and one
Session close request with a separate released lease. Resolver returns
matched calls after settlement. R03a first showed one call, zero returns
and a held lease. No trial registered a diagnostic or submitted a datagram.
Independent reopen found zero History rows and the expected last-used
pointer, including after deletion. The manual recovery pair used different
parent IDs with child 1 each. Retries instead kept one ID and increased
the child number. The page retained the earlier failure time after success.

One timer was active in backoff. At one microsecond before each due time
the child count was unchanged. An early wake rearmed the remainder.
A stale callback after cancellation did not add a timer. The selection
round trip has its own cancelable expiry at the existing cutoff. Waiting
for the Check observer held the original lease. In the five-second DNS
trial, two seconds of cleanup and one second of backoff left two seconds.
Returning at that boundary prevented the dial despite delayed timer delivery.
The [Session cases](../../packages/meshcore_link/test/meshcore_session_deadline_test.dart)
also cover distinct clocks, partial writes and late replies.

[Admission cases](../../apps/meshchan_app/test/device_admission_test.dart)
exercise stale confirmation, missing resource facts, a quarantined lease,
earlier reply risk and attempts to extend permission. Generic connector
failure, refusal, permanent lookup failure and a permanent failure after
a temporary one all ended without a further attempt. The original
[manual R02 and E04 tests](../../apps/meshchan_app/test/manual_recovery_test.dart)
remain separate. No signed release was given a resolver override.

## Handoff to 2E.6

- `RuntimeController.cancelDeviceCheck(handle.key)` cancels the scoped parent.
  Worker command order decides a race with confirmation. Cancel before
  confirmation prevents admission. After admission it cancels that child.
- `RuntimeController.retireCheckRetry` withdraws consent for later children.
  Selection changes invalidate the root token. The Worker also calls
  `_retireSource` on receipt of a matching mutation, replacement or withdrawal.
  Failed writes and Continue editing never restore permission. A child
  already admitted keeps its frozen target. A read-only recovery observation
  cannot grant execution.
- Observe `RuntimeSnapshot.retry` for parent status. A settled child or
  a free gate alone can mean backoff. The Worker waits on `_deviceWork`
  through the entire parent, including actual cleanup. Require the matching
  release facts, the current selection and fresh admission before another
  operation. An unconfirmed release or old command risk remains a hold.
  No switch queue, replay, Worker replacement or offline recovery was added.

## Reproduction and retests

Use the repository root on the project Mac. The host used Flutter 3.50.0
(stable ab2912035e), Dart 3.14.0 on macos_arm64 and
`/opt/homebrew/bin/python3` 3.15.3. The locked resolution stayed unchanged.
Run the [review workflow](../testing.md#review-fixes-and-pre-pr-validation)
with Apple Clang first. Use a fresh directory for each process run.

```bash
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
flutter pub get --enforce-lockfile --offline
dart analyze --fatal-infos
(cd packages/meshcore_link && dart test -r expanded \
  test/{tcp_transport,tcp_session,tcp_loopback,tcp_ownership,meshcore_session_deadline}_test.dart)
(
  cd apps/meshchan_app
  flutter analyze --no-pub --fatal-infos
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{tcp_retry,manual_recovery,recovery_status,device_check,device_dispatcher,device_worker,device_admission,attempt_loopback,device_widget,connection_session,connection_actions,tcp_selection,usb_selection,diagnostics,diagnostic_admission,runtime_timeout,runtime_shutdown,device_quit,diagnostic_quit}_test.dart \
    test/ble/{ble_start_admission,ble_retained_reply}_test.dart
  flutter test --no-pub --concurrency=1 -r expanded \
    test/{saved_connections,tcp_retry,device_admission}_test.dart
  flutter test --no-pub --concurrency=1 -r expanded
)
for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
  (cd "$member" && dart test -r expanded)
done
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
PYTHON=/opt/homebrew/bin/python3
WORK="$(mktemp -d)"
"$PYTHON" -m unittest discover -s tool -p 'check_tcp_process_test.py'
for suite in device tcp diagnostic ble_bridge; do
  "$PYTHON" "apps/meshchan_app/tool/check_${suite}_process.py" \
    --dart "$DART" --evidence-root "$WORK/$suite"
done
(
  cd apps/meshchan_app
  flutter build macos --release --no-pub
  codesign --verify --deep --strict --all-architectures \
    build/macos/Build/Products/Release/Meshchan.app
)
git diff --check
```

The first controlled run passed 24 of 25. Stop cancels the Check. The
test incorrectly expected selection revocation. Test development also
exposed offscreen controls, a new Tab stop and a stale callback before
a rebuild. Separate simultaneous Flutter commands contended for native
assets. Serialized execution passed 409 focused cases. The first full
App run missed Open after editing a manual port because the focused
field was still scrolling. Waiting for the scroll to settle fixed the
pointer test. The next 84 tests passed, including all 29 retry trials,
the saved connection file and admission tests. This run also checked
both IDs and independent dial counts for manual recovery.

## Native GUI evidence

Use the [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
with a new fixture for each launch. The verified macOS 27.2.1 guest used
the existing executor and checked the exact app, arguments and focused
process. A temporary copy of the window helper positioned the window
before sizing it to avoid desktop clipping. The 32-point title bar was
excluded from the 1100 × 850 and 800 × 600 content sizes.

The first ordinary ad hoc Release had App framework SHA-256
`33b6a907df13859aae31ef271db133283d06f54d27017b041db6de08d5142bd8`.
Tab and Space selected the checkbox. Clicking Check against a bound
loopback socket without a listener produced an Open initialization
timeout. An early observation still showed opening. Only after actual
cleanup did Check again become available. The checkbox cleared. Enabling
the listener and navigating through Diagnostics produced no accept.
After a pointer click on Check again the peer accepted once, received
one DEVICE_QUERY, withheld its reply and saw EOF after Cancel check.
The App showed canceled initialization, both cleanups succeeded and
reply ownership remained blocked. No APP_START reached this peer.

Native Pinyin with a natural Space commit produced the intended candidate
in Device and Drafts. The original source was restored. The draft survived
Save, Continue editing and Save on Quit. The shutdown receipt confirmed
release, Worker exit and zero requests and ports. The standalone script
initially failed to load native assets from the temporary build directory.
Running the same independent reader with `dart run` from the App's tool
directory verified revision 2 and the expected text, no History and no
last-used pointer in the closed fixture.

### Ordinary build before review

Incremental Flutter compilation succeeded but deep strict verification
reported modified nested code. The clean build procedure from
[2E.4](phase-2e4-manual-recovery.md#results-and-retests) resolved that
failure. From the App directory run the following in a fresh directory.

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

The clean local-adhoc App framework SHA-256 was
`be4af036719c8f790c9a1fe1b4453321493b7007e504f4918289bf0c5ae8345d`.
Strict checks passed on the clean bundle, its copy at the standard Flutter
output and the guest copy. A second fixture repeated the Open timeout
and cross-page trial at both sizes. No accept occurred before keyboard
activation of Check again. The peer then observed exactly one accept,
one DEVICE_QUERY, one APP_START and EOF. Success and device information
showed the same observation time. After a Diagnostics round trip the
ownership hold remained and the peer reported no other connection.
These observations count accepts while listening. They do not measure
the SDK's internal attempts while the socket had no listener.

Quit during marked draft input left composition intact. After candidate
review and Space, Save, Continue editing and Save on Quit passed again.
The second independent reopen verified the draft text and revision,
empty History and an empty pointer. Both products exited with resources
released, zero outstanding requests and zero receive ports. The guest
executor exited zero and the controller disconnected. The first build
covered Cancel during initialization. Controlled page tests covered
backoff and its cancellation because the ordinary connector cannot
produce the required resolver evidence.

## Initial results and local evidence

The evidence root on this Mac is `$TMPDIR/tmp.KEbczfhGs7`.
The original failing checkbox log is `/private/tmp/meshchan-retry-red.log`.
Use `review/final-wide.png` and `review/final-compact.png` for redacted
visual review. The private runner directory contains isolated fixtures and
full desktop captures. Keep it local.

- Root and Flutter analysis passed with fatal infos. Formatting checked
  23 changed and new Dart files. The lockfile and index were unchanged.
- The pre-review App rerun passed 1,018 tests, with one conditional skip for
  the closed-store widget and no failures. See `final/app.log`. All 83 local
  Markdown references resolved, including anchors. Git whitespace checks
  passed against the merge baseline, for new files and for the empty index.
- The five Link files passed 149 tests. The full Link, Core and CLI suites
  passed 422, 426 and 340 respectively.
- The Python driver passed four tests. Device, TCP including saved selection,
  diagnostic and BLE bridge process suites passed on both runs. The final
  logs and evidence directories are under `final/`.
- No real devices, remote deployment, user store, engineering entry,
  public signing or RF acceptance were used. The optional closed-store
  widget requires separate 2D.8 fixtures. This change did not run that
  product compatibility matrix.

## Review fixes

- Revoking permission while DNS was pending originally allowed one dial
  because the Session replaced the transport's earlier guard. The wired
  wrappers and native transports now compose guards in installation order.
  The controlled connector received zero calls after revocation. A separate
  case confirmed that an allowing guard still leaves the deadline in force.
- A late matching release originally left the retry banner reporting
  unconfirmed cleanup. Both messages now check the live lease, observer
  and Session release facts. The original retry decision remains terminal.
  The Link suite passed 423 tests and the focused App run passed 155.
- Cancel during observer cleanup after a successful second attempt originally
  changed the parent result to canceled. After release, the Worker now preserves
  the recorded success and its original observation time. Unconfirmed release
  still takes priority. The focused App rerun passed 149 tests, including
  the held cleanup case with no extra dial or submission.

## Pre-PR rerun on December 25, 2026

The final review fixes were included in the locked offline run using the
same SDKs and `/opt/homebrew/bin/python3` 3.15.3. Evidence is local to
`$TMPDIR/tmp.lERdKby1jE`. The checks above used a clean Release build
directly to avoid stale nested signatures. Both analyzers passed with
fatal infos. All 26 changed or new Dart files passed the format check.
The App suite passed 1,020 tests with only the conditional closed-store
interop skip. Link passed 423, Core passed 426 and the CLI passed 340.
All four Python tests
and the device, TCP, diagnostic and BLE bridge process suites passed.

The local-adhoc App framework SHA-256 was
`3ee20c83521258dc520687ba6584a3d05e291d1366b431228faa1da7ef2ca679`.
Deep strict verification passed before and after copying. In a fresh
macOS 27.2.1 guest fixture, the checkbox was selected at 1100 × 850.
An Open timeout consumed that selection. After both cleanups succeeded,
the 800 × 600 view showed Check again. The loopback peer accepted nothing
during navigation and accepted one connection after the manual click.
It observed DEVICE_QUERY, APP_START and EOF with no extra connection.
Shutdown released resources, exited the Worker and left zero pending
requests and receive ports. Independent reopen verified empty History,
no saved pointer and no drafts. The executor exited zero. The earlier
Pinyin and Save scenarios were outside this focused guest rerun.
