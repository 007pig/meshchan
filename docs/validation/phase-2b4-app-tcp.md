# Phase 2B.4 macOS App TCP integration and validation

## Source and scope

PR [#65](https://github.com/007pig/meshchan/pull/65) was merged on November 29,
2026. Its head, `65f6c38c43badba7bf888385ce095d75dff03c26`, was an ancestor of
both the local `master` and its `origin/master` reference at
`1185ea58729dcf4cd932f6976cd3a634ebcd3da3`. A read-only
`git ls-remote --refs origin refs/heads/master` confirmed the same GitHub tip.
The initial worktree was clean. The 2B.4 changes use
`codex/phase-2b4-app-tcp` from that merge commit.

Device owns the session-local USB path or raw TCP Host and Port. Both Starts
capture the current typed target and their own input. TCP readiness is
independent of USB metadata and Diagnostic readiness is independent of the
preceding Check. The worker admits USB and TCP through the existing shared
gate and the two default factories. The App USB completion policy stays in the
USB branch. TCP writes the fixed query/start pair. The worker owns the socket,
transport, and session.

Check associates UTC information and separate cleanup observations with the
captured target. Diagnostics associates the captured target with the attempt
ID, including the previous-result fallback after an unknown Start. Device can
show the exact endpoint. Diagnostics shows the TCP kind and attempt ID. The
normal operation, History, and export projections keep their existing fields.

Recording still resolves parameters on the DB queue and supplies Core a lazy
transport factory. Cancel acknowledges intent. Successful cleanup and App
observer settlement authorize gate release. Normal Quit requires actual
storage release, the worker release acknowledgment, and observed worker exit.
The controller can stop observing before those facts arrive without undoing
the shutdown intent. A later Quit can observe the authoritative result.

## Tools and evidence

The host was macOS 27.2.1 (26B131), arm64, with Apple Clang 21.0.0
(`clang-2100.4.1.1`) and Xcode 27.2 (27B52). The existing stable Flutter
3.50.0 SDK at `/opt/homebrew/share/flutter` reported framework
`ab2912035e160d9cad6306df307576da6128ebdb` and engine
`371f77202a73e8dff57a8b3bff75bca55c090aee`. Bundled Dart at
`/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart` reported 3.14.0
stable, `macos_arm64`. `/opt/homebrew/bin/python3` reported Python 3.15.2 and
resolved to `/opt/homebrew/opt/python@3.15/bin/python3.15` at runtime.
Evidence from this run is under `/private/tmp/meshchan-2b4`, with the default
TCP process's final receipts under `/private/tmp/meshchan-2b4-default-tcp-final`.

### Focused and production-worker checks

The first focused runtime pass exposed two stale path-only test assertions.
After updating them, the 11-file runtime run passed all 88 tests. The
`runtime-tests.jsonl` report records raw admission, bidirectional gate and
Refresh exclusion, TCP registration and cancellation, Check cleanup, and
late shutdown reconciliation. The focused widget run exposed a test fixture's
asynchronous completion crossing Flutter's fake clock. After correcting the
fixture, all 38 focused widget tests passed (`ui-final.jsonl`). The TCP Port regression
checks actual text entry with trailing LF, since a single-line Flutter input
filters that character before model validation.

From the repository root:

```sh
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
PY3=/opt/homebrew/bin/python3
EVIDENCE=$(mktemp -d /private/tmp/meshchan-2b4.XXXXXX)

(cd apps/meshchan_app && "$FLUTTER" test --no-pub --concurrency=1 --reporter expanded \
  test/device_check_test.dart test/device_dispatcher_test.dart test/device_worker_test.dart \
  test/device_quit_test.dart test/diagnostic_admission_test.dart test/diagnostic_worker_test.dart \
  test/diagnostic_quit_test.dart test/recording_adapter_test.dart test/recording_worker_test.dart \
  test/runtime_shutdown_test.dart test/runtime_timeout_test.dart)
(cd apps/meshchan_app && "$FLUTTER" test --no-pub --concurrency=1 --reporter expanded --timeout 30s \
  test/device_widget_test.dart test/diagnostics_test.dart test/desktop_test.dart)
"$PY3" apps/meshchan_app/tool/check_tcp_process.py --dart "$DART" \
  --evidence-root "$EVIDENCE/default-tcp"
```

The default TCP process check required local permission to bind
`127.0.0.1:0`. The initial sandboxed bind returned EPERM. The authorized run
used the real `RuntimeController`, worker, default Check and Diagnostic
factories, and `CoreStorage`. Its owned peers observed:

- A finite Check with one DEVICE_QUERY and one APP_START, with no inbox reads.
- A rejected initialization with a safe fault, followed by gate release and
  retention of the previous successful information and captured target.
- One recorded Ping with exact PONG and delayed local OK, and one Ping whose
  response budget expired while acceptance was pending and the request and
  task budgets still had time remaining.
- A finite Responder that read a synthetic inbox PING, sent its corresponding
  PONG, observed local acceptance, and reached its response limit.
- Shutdown while a final Check was waiting for initialization. All six
  fixture-held peers observed client EOF. The shutdown result reported
  `resourcesReleased: true`, `workerExited: true`, `pendingRequests: 0`, and
  `receivePorts: 0`.

`exercise.stdout.jsonl` records the attempt and run IDs, reasons, and release
facts. `inspect.stdout.jsonl` records the independent SQLite reopen, settled
History results for the three run IDs, and safe export without the endpoint.
Both stderr streams were empty. The Python driver drains both streams while
the child runs and applies a watchdog only to its owned test processes.

### TCP process driver review follow-up

The driver accepts the known Dart build-hook progress banner when it appears
on either stream, including when it prefixes the JSON receipt. Raw evidence
is preserved, and unexpected stderr still fails the gate. After the
independent reopen, the exported run IDs and logical reasons must match the
reopened History rows. The existing endpoint exclusion checks still apply.

```sh
"$PY3" -B -m unittest discover -s tool -p 'check_tcp_process_test.py' -v
"$PY3" -B apps/meshchan_app/tool/check_tcp_process.py --dart "$DART" \
  --evidence-root "$EVIDENCE/default-tcp-review"
```

All three focused driver tests passed with Python 3.15.2. They cover the
banner, unexpected stderr, and reordered, missing, duplicate, or mismatched
export rows. The production TCP process check passed again with six client
EOFs, confirmed worker release and exit, and three matching History and export
rows. The follow-up receipts are under `tcp-review.67uAoE/` in the main
evidence directory. The focused test log is `tcp-review-tests.log`.

Before opening the PR, the full Python tool suite ran again with the three
new driver regressions and passed all 753 tests. Workspace analysis, the
format check across 249 Dart files, and the Markdown checks also passed. The
App source and macOS project diff still matched the signed Release build's
recorded source patch byte for byte. The rerun logs are `pre-pr-python.log`,
`pre-pr-analysis.log`, and `pre-pr-format.log`.

```sh
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin "$PY3" -B -m unittest discover -s tool -p '*_test.py'
"$FLUTTER" analyze --no-pub --fatal-infos
git ls-files -z --cached --others --exclude-standard -- '*.dart' | \
  xargs -0 "$DART" format --output=none --set-exit-if-changed
```

### Workspace regression commands

The `final-regression.sh` evidence driver ran these gates sequentially, saving
each command, output, and exit status under `final/`. Flutter and the Dart
test runner also wrote JSON event reports. The SDK and build configuration
remained the same across the run.

```sh
export PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH"
"$FLUTTER" pub get --offline --enforce-lockfile
"$PY3" tool/check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10
git ls-files -z --cached --others --exclude-standard -- '*.dart' | \
  xargs -0 "$DART" format --output=none --set-exit-if-changed
"$FLUTTER" analyze --no-pub --fatal-infos
(cd apps/meshchan_app && "$FLUTTER" test --no-pub --concurrency=1 --reporter expanded)
(cd packages/meshcore_link && "$DART" test --concurrency=1 --reporter expanded)
(cd packages/meshchan_core && "$DART" test --concurrency=1 --reporter expanded)
(cd apps/meshctl && "$DART" test --concurrency=1 --reporter expanded)
(cd packages/meshchan_core && "$DART" run tool/check_schema.dart)
"$PY3" -m unittest discover -s tool -p '*_test.py'
for check in runtime device diagnostic history; do
  "$PY3" "apps/meshchan_app/tool/check_${check}_process.py" \
    --dart "$DART" --evidence-root "$EVIDENCE/$check-process"
done
git diff --check
```

| Gate | Current run |
| --- | --- |
| Locked offline resolution, identity, formatting, and workspace analysis | Passed. Release identity uses `0.1.0-rc.1+10`. |
| Full App tests | Passed, 296 tests. Includes desktop navigation, offline drafts and profiles, privacy, and lifecycle regression. |
| Link regression | Passed, 345 tests. |
| Core regression | Passed, 364 tests. |
| CLI regression | Passed, 326 tests, including USB entry points and production TCP loopback. |
| SQLite schema and generated helpers | Passed. Production schema remains 1. |
| Python tool regression | Passed, 750 tests. |
| Existing App process checks | Runtime, Device, Diagnostic, and History all passed using owned SQLite fixtures. The healthy flows released and reopened storage. The Device fault fixture carried a TCP target into its simulated unconfirmed close. |
| Markdown and patch | Seven affected Markdown files passed UTF-8, LF, final newline, fence, table header, and 400 local link checks. Tracked and new file whitespace checks passed. |

### Private development probe

The private BLE worker bridge now correlates initialization to the assigned
Check ID. Eight generator tests from `tool/prepare_ble_probe_test.py` passed.
The offline Dart `tool/check_worker_cooperation.dart` runner passed all six
bridge scenarios against the current App runtime. The staged template copy
mapped package imports to equivalent relative imports and linked the current
runtime. The input inventory and results are `probe-bridge-input-sha256.txt`,
`probe-python.log`, and `probe-bridge-process.log`. This check used synthetic
transports. The historical pinned archive for a complete signed development
probe was unavailable. The native BLE probe and real peripherals were outside
the App TCP run.

### Signed Release build

Configure and build from the existing workspace. The local run used a fresh
external Xcode derived-data directory:

```sh
(cd apps/meshchan_app && "$FLUTTER" build macos --release --no-pub --config-only)
/usr/bin/xcodebuild -workspace "$PWD/apps/meshchan_app/macos/Runner.xcworkspace" \
  -scheme Runner -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$EVIDENCE/Derived" -parallel-testing-enabled NO build
APP="$EVIDENCE/Derived/Build/Products/Release/Meshchan.app"
/usr/bin/codesign --verify --deep --strict --all-architectures --verbose=2 "$APP"
/usr/bin/codesign -d --verbose=4 --entitlements :- "$APP"
```

The complete build passed strict all-architecture signature verification with
the local ad hoc signature for `org.meshchan.meshchan`. The bundle is build
10 and identifies the existing product version `0.1.0-rc.1`. The effective
entitlements plist is an empty dictionary. The Runner, App AOT, Flutter engine,
SQLite, and serial framework each contain arm64 and x86_64. The manifest
resolves the two native assets through embedded `@rpath` frameworks on both
architectures. The guest runs arm64. The local source patch for the built App
matches the current App `lib` and `macos` diff byte for byte.

The build driver is `vm/build-release.sh`. Logs, effective entitlements,
native asset manifest, Mach-O inventory, artifact hashes, and source patch
are under `vm/release.jDYyCw`. The ad hoc signature's CDHash reported on the
build host was `ef80d563e1661014bdefe9dcfcaef842e4ac03fd`.

### Signed Release in the macOS guest

The configured virtual Mac received the complete signed bundle and an owned
offline fixture with a PING profile. It ran the unmodified Release executable
with the ordinary `--data-dir` override. The [VM product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
verified the guest, app, and focus before native input. A separately launched
guest IPv4 loopback server used an OS-assigned port. The form stages connected
to that same guest-local listener only when explicitly requested.

The device form opened with USB and no selected port or metadata. The runner
exercised both modes, invalid Host and Port recovery, offline Profiles, and
navigation. Narrow-window captures at 800 × 640 show the validation messages,
IPv6 brackets, and a long DNS host. The guest peer accepted no connections
during these form actions. Release Check sent exactly DEVICE_QUERY and
APP_START, then the owned peer received EOF. Device displayed historical
information and independent session and observer cleanup success. After the
current Host changed to `::1`, the historical information kept its original
captured IPv4 source and local observation time.

The guest kept the same Device selection for a recorded Ping. The server
accepted a fresh connection, supplied a synthetic exact PONG, delayed local
OK, and observed EOF after `[22, 1, 10, 62]`. Diagnostics showed local
acceptance, the matching PONG, and the attempt's TCP kind and ID. The
endpoint was absent. The GUI opened the saved run in History and wrote a
safe export through the native save panel.

Real Pinyin on the guest Host and Port fields preserved the marked value and focus
through mode, navigation, Settings, and Command-Q actions. Check was disabled
with the invalid marked input. The widget tests also exercise Check with
otherwise valid composing text. Diagnostic content used the enabled Start
button during native Pinyin composition and admitted no connection. Natural
Space committed the reviewed candidate and the prior U.S. input source was
restored. Original screenshots and matching AX focus records were reviewed
before committing. The guest key helper rejected a literal ASCII space during
separate fixture text entry. SSH snapshot and focus calls had transient
timeouts. The runner resumed from confirmed focus and admission state and
used `guest-ping` for the fixture text. The Pinyin steps used physical key
events. The App log also recorded an InputMethodKit wake-up warning during
the run. The reviewed composition and natural commit checks passed.

A held Check was canceled from USB mode after a TCP Start. The App kept its
captured TCP attempt, showed USB Refresh unavailable during the active work,
and applied Cancel to the held Check. The owned peer observed only DEVICE_QUERY
and then client EOF. A subsequent Check opened its own fresh connection.

The fourth connection was held in initialization during native Quit with a
dirty Draft. **Continue editing** preserved the draft body and the live Check.
A second Quit chose **Save**. The held peer observed client EOF, the App
exited, and the product runner retained the following facts in
`vm/product/Release/app.stdout`:

| Release fact | Observed value |
| --- | --- |
| `resourcesReleased` and `workerExited` | `true` and `true` |
| Owner | `released` |
| `pendingRequests` and `receivePorts` | `0` and `0` |
| Product and fixture exit status | `0` and `0` |

The runner collected the closed fixture only after App exit. An independent
read verified the exact saved Draft with revision 1, one settled Ping with
successful cleanup, and the same run ID in safe export. SQLite reported
`user_version=1` and `quick_check=ok`. The evidence includes
`vm/reopen-draft.json`, `vm/reopen-history.json`, `vm/reopen-safe-export.json`,
and `vm/sqlite-reopen.txt`. Guest automation and its owned peer finished.

The bundle, screenshots, accessibility state, and focus observations are
indexed under `vm/product/Release/`. `01-device-usb-default.png` through
`06-check-historical-target.png` cover the form and Check. `07-ping-result.png`
and `08-history-ping.png` capture the recorded operation and History.
`09-check-in-use.png` through `11-cancel-released.png` capture the occupied
gate and Cancel. `12-quit-active-continue.png` and `13-quit-active-save.png`
show the two dirty-draft decisions. The independent wire observations are
in `vm/peer.jsonl`. `vm/commands.txt` lists the exact guest stages and recovery
commands for the local `vm/workflow.py` driver. `vm/acceptance.json` is the
structured guest result. Its SHA-256 is
`7c23cc3045730399e8850211fa0849a39be56a18d6da3315e85424e35b55a271`.

## Deployment limits

Local process and guest fixtures use synthetic protocol responses and inbox
entries. Real openHop service/build qualification, shared inbox across
interfaces, remote reply ownership, and RF remain pending in the
[first deployment ledger](phase-2b1-tcp-contract.md#first-deployment-qualification).
Local EOF and resource release do not establish remote quiescence or the
safety of retry or replacement. Production BLE, saved connection targets,
migration, and reconnect policy remain outside 2B.4.
