# Phase 2A Step 9 integration regression

## Source and toolchain

Validation started on November 28, 2026, on a clean `master` checkout at
`79a7820ee369c843d19eec4e42f119cb59f723af`, tree
`bc39ba43f79f470925f6e29da7c41ba0cef55015`. The local tracking ref and the
GitHub branch API agreed. PR #59 was merged with head
`af3abca27386a9592dbc9f454c711ac66e120a38` and merge commit
`defaf674c7414beff79c5da7e61a304a31f1617d`, both ancestors of the starting
checkout. They share tree `87a1fc1173d94ccfd0da4945cd6f9a4239a470ca`.
The difference from that tree consists of `.claude/skills`, `.gitignore`,
`AGENTS.md`, and `CLAUDE.md` from PR #60. The ignore additions cover local
agent metadata and do not change the CI tracked-file set or package inputs.
[PR #59](https://github.com/007pig/meshchan/pull/59)

The Step 8 validation snapshot is `b25ea98c0b9872c44078397201499a2fd8926621`,
tree `28e115b6daafa5211b370316a0cf1330eefe7cca`. Its diff to the PR #59 head
is limited to the App README, the connection architecture, the Step 8
ledger, and the BLE probe README. Product code, test and process harnesses,
generation and build scripts, probe Dart templates and native patches,
workspace manifests and locks, and CI inputs are byte-identical to the
Step 9 starting checkout. The final Step 9 patch adds this ledger and
updates the architecture handoff. The harness used for the new handoff is
retained with the evidence. It is external to the workspace and build inputs.
[Step 8 validation](phase-2a8-app-connection-targets.md)

Local commands used macOS 27.2.1 (26B131) on arm64, installed Flutter 3.50.0
stable (framework `ab2912035e160d9cad6306df307576da6128ebdb`), and its bundled
Dart 3.14.0 from `/opt/homebrew/share/flutter`. Xcode reported 27.2 (27B52)
and Apple Clang reported 21.0.0 (`clang-2100.4.1.1`). The Python launcher
`/opt/homebrew/bin/python3` reported 3.15.2 and resolved to
`/opt/homebrew/opt/python@3.15/bin/python3.15`. Local native commands put
`/usr/bin` first on their command PATH. The App is `0.1.0-rc.1+10` and the
CLI is `0.1.0-rc.1`. The database schema is 1 and the signing policy is
`local-adhoc`. [Signing policy](../../tool/release_signing_policy.json)

The local evidence root is `/private/tmp/meshchan-2a9-validation.62s4nn`.
Paths below are relative to that root unless stated otherwise.
`local-baseline.log`, `baseline-git-blobs.txt`, and
`initial-worktree.diff` identify the exact inputs. The initial patch and
untracked-file list are empty. The root lock SHA-256 is
`e25ed2f37c339206d8587e42e00a0b901bb37874554813840e2025b03bbf847c`.
`reused-originals.sha256` identifies the local Step 7 and 8 receipts at
their original paths, and `prior-evidence/` retains copies of the logs and
receipts cited below. The final `evidence.sha256` identifies the retained
Step 9 logs, drivers, receipts, and manifests. The fixture databases,
downloaded CI evidence, and build products remain outside Git.

## Evidence matrix

`NEW_PASS` records a Step 9 execution. `REUSED_PASS` records a verified,
applicable earlier execution. `FAIL`, `BLOCKED`, and `NOT_RUN` denote
failed, unavailable, and unexecuted checks respectively. The coverage
column identifies the evidence and its limits.

| Check | Result | Coverage and primary evidence |
| --- | --- | --- |
| Connection target and factory | REUSED_PASS | Linux `link_tests` and Step 8 `link-full.log`. Value validation, safe summaries, exact USB path, isolate round trip, independent unopened USB transports, and synchronous typed TCP/BLE rejection. |
| CLI typed session and datagram | REUSED_PASS | Linux `cli_tests` and `link_tests`. Explicit `--port`, info/watch, four datagram operations in both recording modes, parse/open/record order, and output/exit priorities. Serial framing is exercised through synthetic byte I/O. |
| App typed Check, Ping, and Responder | REUSED_PASS | Linux and macOS `flutter_tests`, plus Step 8 `app-targeted.log`. Exact target through model, controller, request and worker, attempt-local display under delayed acknowledgment, admission ordering, actual release, and Quit. |
| Four workspace members | REUSED_PASS | PR #59 push logs. App 282 on each runner, `meshchan_core` 364, `meshctl` 290, `meshcore_link` 264 on Linux. |
| Locked dependencies and source identity | NEW_PASS | `locked-resolution.log` and `source-identity.log`, both exit 0. Workflow `locked_dependencies` and `candidate_identity` remain independent earlier evidence. |
| Generation and schema | REUSED_PASS | Linux `generate_database`, `schema_snapshot`, and `tracked_generated`. Schema 1 matched and the tracked generated diff was empty. |
| Format and analysis | REUSED_PASS | Linux `format` checked all 236 tracked Dart files and changed zero. `analyze` passed with fatal infos. |
| Runtime and Draft subprocess checks | REUSED_PASS | Both jobs' `runtime_process` and `draft_process`. Exclusive ownership, exact text on reopen, product CRUD and lost committed-write recovery, frozen retry, and safe close. |
| Profile subprocess check | REUSED_PASS | Both jobs' `profile_process`. Four typed profiles/settings/resolver, contention, independent reopen, and lost-write recovery. |
| Device subprocess check | REUSED_PASS | Both jobs' `device_process`, plus Step 8 device receipts. Blocked cleanup, delayed ACK cancellation, contention, reopen, and a separate intentional failed-release quarantine case. |
| Diagnostic and History subprocess checks | REUSED_PASS | Both jobs' `diagnostic_process` (five modes) and `history_process` (three scenarios), plus Step 8 receipts. Recording and saved History, actual close and reopen, safe export, fault and recovery. |
| Python engineering suite | REUSED_PASS | Linux `python_tests`, 748 discovered, 730 passed and 18 skipped. |
| Linux x64 CLI builds and smoke | REUSED_PASS | Linux `native_cli`, `serial_probe`, `datagram_probe`, and `cli_smoke`. Three builds, 105 process checks, synthetic datagram source/AOT and real SQLite through product source/AOT/relocation. |
| Local macOS arm64 CLI builds and smoke | NEW_PASS | Three bundle builds and 101 process checks. See `macos-{cli,observation,datagram}-build.log`, `macos-cli-smoke.log`, `cli-smoke/process-checks.json`, and full bundle inventories. |
| macOS Debug/Release builds and compiled App runtime | REUSED_PASS | macOS CI `macos_build`, `release_plist`, `macos_runtime`, and `macos_sqlite`, plus Step 8 local build logs and per-process Release receipts. |
| macOS host XCTest | REUSED_PASS | macOS `xctest`, 22 arm64 tests and zero failures. |
| Local App identity and ad hoc signatures | NEW_PASS | `identities/app-{Debug,Release,Relocated}.log` and full inventories. Retained Release and the historical relocated App match. |
| App source runtime and macOS AOT CLI ownership and handoff | NEW_PASS | `handoff/handoff.json` and separate stdout/stderr for each process. Exact text and revision 1 → 2, normal exit, and independent read-only SQLite schema check. |
| Private BLE probe software | REUSED_PASS | Step 8 source receipt and generated host logs. Current source and template recheck, 56 prior software tests and six worker cooperation scenarios. |
| Documentation and final diff | NEW_PASS | `document-check.log` and `final-input-check.log`. |
| Interactive GUI handoff, physical devices, and distribution | NOT_RUN | GUI re-display, VM/host interactive acceptance, USB driver or device timing, TCP/BLE hardware, RF, and packaging/distribution are outside this run. Earlier device evidence retains its original scope. |

## Migration contract coverage

- `connection_target_test.dart`, `connection_target_isolate_test.dart`, and
  `companion_transport_factory_test.dart` cover target validation and
  kind-only summaries, value transfer, exact USB spelling, and fresh,
  unopened transport creation. The default factory rejects TCP and BLE
  synchronously with the typed kind and never opens a device when composed.
  [Target model](../../packages/meshcore_link/lib/src/connection_target.dart)
  · [Factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)
- CLI keeps `appCompletionQueries: false`, the original explicit port in
  its target, and direct native metadata work in `ports`/`port-check`.
  Business datagrams resolve storage and options before calling the factory.
  Recording retains the captured zero-argument factory until registration
  commits. `session_serial_cli_test.dart` exercises CLI serial codec
  framing, close-before-info output, and watch. `datagram_cli_test.dart`,
  `business_datagram_test.dart`, `datagram_storage_signals_test.dart`, and
  `datagram_failure_priority_test.dart` cover datagram admission, recording,
  output, and exit order. [CLI call paths](../architecture/companion-connections.md#cli)
- App creates separate Check and Diagnostic factories inside the worker with
  `appCompletionQueries: true`. The typed request carries the frozen
  selection. Raw Check tests stopped state before validating the Check input.
  Raw Diagnostic validates attempt, USB target, and Ping/Responder input
  before recording admission checks stopped state. The controller retains
  the pending-Start diagnostic latch. Rejected input cannot acquire a lease
  or call the factory, resolver, or recording. App
  `device_check_test.dart`, `device_dispatcher_test.dart`,
  `diagnostic_admission_test.dart`, and `diagnostic_worker_test.dart`
  cover these boundaries and selection/ACK races.
  [App handoff](../architecture/companion-connections.md#step-8-app-handoff)
- `usb_initialization_transport_test.dart` and `meshcore_session_test.dart`
  cover bounded Heltec handling, zero default delay, deadlines, one reader,
  one pending request and the bounded inbox. App
  `device_quit_test.dart`, `diagnostic_quit_test.dart`, and
  `runtime_shutdown_test.dart` distinguish information, logical completion,
  Cancel ACK, observer settlement, release, and worker exit. Failure or
  unknown release keeps the gate quarantined and can veto normal Quit.
  Core `recording_test.dart`, `ownership_test.dart`, and the App and core
  export tests cover ownership and projection. Connection targets stay out
  of effective parameters, the schema, safe errors, and Diagnostic,
  Operation, History, and export records. The preset port hint remains an
  input hint. [Transport policy](../architecture/companion-connections.md#usb-initialization-policy)

## CI source mapping

All three runs completed successfully at attempt 1. The table identifies both
jobs and their downloaded artifact IDs. In each case the actual checkout tree
was `87a1fc1173d94ccfd0da4945cd6f9a4239a470ca`.

| Run | Actual checkout | Linux job / artifact | macOS job / artifact |
| --- | --- | --- | --- |
| [PR head push 45863320304](https://github.com/007pig/meshchan/actions/runs/45863320304) | `af3abca27386a9592dbc9f454c711ac66e120a38` | `140059679628` / `15140656064` | `140059679070` / `15138914911` |
| [PR 45863374412](https://github.com/007pig/meshchan/actions/runs/45863374412) | `89436cb9fbf5324599d3c9718d325006bd297e72` at `refs/pull/59/merge` | `140059868206` / `15140441638` | `140059867838` / `15139862558` |
| [Merged master push 45872776516](https://github.com/007pig/meshchan/actions/runs/45872776516) | `defaf674c7414beff79c5da7e61a304a31f1617d` | `140092165047` / `15144571583` | `140092164634` / `15144032331` |

The PR run's API `head_sha` is the PR head. The job reports identify the
synthetic merge, and `ci/pr-checkout.json` independently identifies its tree
and parents, `9d2f1286dff17e0e5ef35e4812708902c5980348` and the PR head.
`ci/verification.json` records all six archive digests checked against
GitHub artifact metadata. The repository's `verify_job_zip` verified each
archive's report, workflow bytes, successful step exits, log sizes, and
log SHA-256 values. Each Linux report covers 24 step logs and each macOS
report covers 15. Job IDs, attempt, event, ref, runner, and actual checkout
agree with the saved API and job evidence. The workflow hash is
`e54f054cc79b9118d63caefbf239065948b066456c8de905a87c0afff74756ad` and the
capture script hash is
`3fec89adf14fa2cc68de30d4e3b1e69d144d167bb9d9225470a381d7587add22`.
[CI workflow](../../.github/workflows/ci.yml) ·
[Evidence capture and verifier](../../tool/ci_evidence.py)

The PR head artifacts are the primary CI references. The Linux job
`check` ran on Ubuntu 26.04.1 x86_64, and `macos-app` ran on macOS 15.8.2
arm64 with Xcode 16.4 and Apple Clang 17.0.0. Both used Flutter 3.50.0,
bundled Dart 3.14.0, and Python 3.15.2. Commands and working directories
come from the archived workflow. The Linux root was
`/home/runner/work/meshchan/meshchan` and the macOS root was
`/Users/runner/work/meshchan/meshchan`. The Linux generation and schema
commands ran from `packages/meshchan_core`, then the root checked the five
tracked files and diff across the generated directories. The tracked set
is `lib/src/storage/database.g.dart`,
`test/support/dependency_probe_database.g.dart`,
`drift_schemas/drift_schema_v1.json`, and
`test/storage/generated/{schema.dart,schema_v1.dart}`, all under
`packages/meshchan_core`. CI emitted a Windows toolchain discovery notice
during schema checking. The Linux step still exited 0 and reported that
schema 1 and its generated helpers matched.

The archives contain `report.json`, `workflow.yml`, and `logs.tar.gz`.
Their build and smoke results describe CI executions. Final App and CLI
binaries and their content digests are outside those archives.

## App and CLI handoff on one database

The new run used the production `RuntimeController` and spawned worker
entered through `runtime_process.dart`, and the locally built AOT
`macos-cli/bundle/bin/meshctl`. The driver `handoff.py` ran from the
checkout root. Each child used the local `handoff/` directory as its cwd and
the absolute fixture `handoff/fixture-55y80cfg`. The full commands, absolute
paths, environment, exit codes, and parsed JSON are in `handoff/handoff.json`.
[App runtime entry](../../apps/meshchan_app/tool/runtime_process.dart)

To reproduce the handoff, run the retained driver from the validated
checkout with the installed SDK and the retained macOS CLI bundle. The
driver creates a fixture and saves the logs and receipt in a fresh directory.

```sh
(
  meshchan_root=$(git rev-parse --show-toplevel) || exit
  meshchan_evidence=/private/tmp/meshchan-2a9-validation.62s4nn
  meshchan_replay=$(mktemp -d /private/tmp/meshchan-2a9-handoff-replay.XXXXXX) || exit
  /opt/homebrew/bin/python3 "$meshchan_evidence/handoff.py" "$meshchan_root" \
    "$meshchan_evidence/macos-cli/bundle/bin/meshctl" "$meshchan_replay"
)
```

The driver starts `runtime_process.dart hold` and waits for the ready report.
While the holder waits on stdin, it runs the contending `draft show` with the
reported ID. It then sends the holder the close line and waits for process
exit. Subsequent children run `draft show`, `draft update --expected-revision
<observed revision> --body-file <UTF-8 file>`, `runtime_process.dart read`,
and a final `draft show`. The driver prints the path to the new
`handoff.json` on success. The observations below come from the original
Step 9 run. The review follow-up reran the documented command successfully
with a fresh fixture. Its receipt is
`/private/tmp/meshchan-2a9-handoff-replay.8snIPa/handoff.json`.

| Observation | Actual result |
| --- | --- |
| App hold and owner contention | The worker reported `ready`, owner `held`, and draft `5b525625788673c50b85eea34d7cd6a1`. While it was alive, the real CLI returned OS and JSON exit 69, `operationSucceeded: false`, and `failure.code: data_directory_busy` at storage open. The App PID was still live and the lock inode and owner marker were unchanged. |
| First App close | After the stdin close line, exit 0 with `released: true`, `exited: true`, `ports: 0`, and `pending: 0`. The driver waited for OS exit before reopening. |
| CLI original read | Same draft ID and title `Runtime 中文 🛰️`, revision 1, and 30 UTF-8 bytes. The exact source fixture body was `"First\r\n第二行 🙂\nLast\rEnd"`. Both timestamps were `2026-11-28T21:36:08.278627Z`. |
| CLI update | Passed the observed revision to `--expected-revision`. It committed revision 2 with the same ID, title and creation time, and updated time `2026-11-28T21:36:09.049063Z`. The exact body was `"  交接 🛰️\r\n第 2 行\n末行\r结束  \t\n"`, 45 UTF-8 bytes. |
| App reopen and final CLI read | The App reader acquired ownership, read the exact updated ID, revision and body, and shut down with the same four close counters and exit 0. The final CLI show matched the full updated draft. All three successful CLI accesses returned exit 0 and `storageClose: {"state":"closed","error":null}`. |
| SQLite schema and process cleanup | After all six children exited, a separately opened read-only SQLite connection (3.54.1 from Python) returned `PRAGMA user_version = 1` and closed. The driver continuously captured both streams, bounded readiness and each child exit at 120 seconds, and observed no process group requiring cleanup signals. |

The JSON body comparisons preserve leading and trailing whitespace and
distinct CR, LF, and CRLF sequences. Native hook progress is filtered before
decoding runtime status. CLI envelopes were decoded and checked separately
from the App reports and SQLite schema. The fixture was created through the
App worker and modified through the CLI. The handoff covers source runtime
and AOT interoperability. The compiled App verification below covers the
separate fixed fixture, whose reader expects the original content and closed
receipt. GUI redisplay of the CLI edit was not exercised.
[Compiled App fixture contract](../../apps/meshchan_app/lib/runtime/verification.dart)

## Native builds and product identity

### macOS CLI

The Step 7 build logs and 101-entry smoke ledger are still available at
`apps/meshctl/build/phase-2a7-evidence/`. Each recorded process exit matches
the expected exit. The record gives a working-tree baseline on
`e764f272c9be4192a63b4672403fa9379ce5e48b`. The resulting Step 7 migration was
committed as `62c417eb845bae9d3407383c0fcf01052fdd0b80` (tree
`720ea92c0cbd889192d02ebfce7925d6dc36720b`)
and merged in PR #58. The Git comparison to Step 9 shows unchanged CLI,
core, link, smoke script, and lock inputs. The original ledger does not
record a dirty input manifest or executable and asset hashes. Step 9
built all three macOS bundles from the recorded clean input so the handoff
and smoke can be tied to the same complete, identified product bundle.
The retained Step 7 product executable has a different current SHA-256
from the new build, even though the two native library hashes match.
[Step 7 validation](phase-2a7-cli-connection-targets.md#local-results)

| Cwd relative to the repository | Dart command and target | Output under the evidence root |
| --- | --- | --- |
| `apps/meshctl` | `dart build cli --target=lib/src/meshctl.dart` | `macos-cli/bundle` |
| `packages/meshcore_link` | `dart build cli --target=example/serial_transport_check.dart` | `macos-observation/bundle` |
| `apps/meshctl` | `dart build cli --target=tool/datagram_acceptance.dart` | `macos-datagram/bundle` |

Each build used `--output` pointing to its parent directory in local
evidence. The builds were serial. The full argv, cwd, PATH and exit codes
are in the build logs. `file` identifies the executables and all libraries
as Mach-O arm64. Each bundle includes `lib/liblibserialport_plus.dylib`
(SHA-256 `6a3fbe15228b7e860b0cd9ec3fd8a60b55f0e40fbbe2ef3b5cef0f3a7ea4a56d`).
The product and datagram bundles also include `lib/libsqlite3.dylib`
(`25bcc2da4d154c4bf6d0f516cfc66f257cf13d68a8aad94e45255c446258e5d9`).

| Executable | SHA-256 | Full bundle inventory |
| --- | --- | --- |
| `bin/meshctl` | `3eea13f40dbde985dd749cc1acfe61efd36876193c45d9d7621694f76f5bd7b1` | `identities/cli.json` |
| `bin/serial_transport_check` | `40b909cee1467588c26f0af101c547d31e7b52ab07e72d92ef2bfbf61a8ce956` | `identities/observation.json` |
| `bin/datagram_acceptance` | `bd3f934f112780b4ca33d847dbae819df40fabee1db867a7b387979f17f14637` | `identities/datagram.json` |

The root smoke invocation used `python3 tool/smoke_cli.py` with bundled
`--dart`, explicit `--expected-version 0.1.0-rc.1`, the three complete
bundles and `--evidence-directory <evidence>/cli-smoke`. It exited 0 with
101 process checks passed. The Linux-specific enumeration case was
inapplicable. Product CLI coverage includes source, AOT, and whole-bundle
relocation, a closed stdout
pipe, real SQLite writes and separate process reopen, and safe History
exports. The observation bundle covers no-device usage and error paths.
The acceptance bundle covers five synthetic datagram scenarios at both
source and AOT entry points. Relocation applies to the product CLI.
[Smoke entry point](../../tool/smoke_cli.py)

### macOS App

The Step 8 local builds apply at their recorded snapshot. The original
`macos-debug.log`, `macos-release.log`, and signature logs are at
`/private/tmp/meshchan-2a8-validation.G2ce9S`. Its Release
`macos-runtime/runtime-processes.json` records actual argv, cwd, output,
and exit code 0 separately for original write, original read, and
whole-App relocated read. All three passed at `0.1.0-rc.1+10` with the
same draft ID, revision, and timestamps. They confirmed resource release,
spawned worker exit, zero pending requests and zero receive ports. The
`signature.json` exit for the relocated App was 0. `startup-quit.json`
records exit 0 with release, owner `none`, and no worker spawned.
`ready-quit.json` records exit 0, owner `released`, and actual spawned
worker exit. Both Quit receipts report zero remaining ports and requests.
macOS CI corroborates the build and native runtime scope and has separate
XCTest and SQLite write/reopen logs.
[Step 8 App results](phase-2a8-app-connection-targets.md#local-results)
· [Native runtime checker](../../apps/meshchan_app/tool/check_macos_runtime.py)

The local bundle paths are the workspace's
`apps/meshchan_app/build/macos/Build/Products/{Debug,Release}/Meshchan.app`
and the retained Step 8 `macos-runtime/Meshchan.app` relocation. Step 9
rechecked actual plist identity and
`codesign --verify --deep --strict --all-architectures` on all three,
then confirmed `Signature=adhoc` with `codesign --display --verbose=4`.
The Release and retained relocation match across all relative files and
symlink targets. The verified App ID is `org.meshchan.meshchan`,
short version `0.1.0`, build `10`, and product version `0.1.0-rc.1`.
The Debug Runner is arm64 and the Release Runner is universal
(x86_64 and arm64). The runtime execution evidence is arm64.

| Inspected bundle | SHA-256 of full inventory | Dart payload SHA-256 |
| --- | --- | --- |
| Debug | `430c8916adaecbfe26c1c1d2de832b24b424eb05276d91c17ccef90f1f5e9e6f` | `a050c715301babb782d7e8b84237c165aeed100d8b2dfcd6161c279e39461e68` for `App.framework/Versions/A/Resources/flutter_assets/kernel_blob.bin` |
| Release and retained relocation | `a6d5e357e557cf177a74576d4f7ed56bee0bb3179b8f3a5a0705d4ae97089424` | `c2ef8ff601303f766c52c96b35ad5a7a15a846bce517467594d571b2a05c19e7` for `App.framework/Versions/A/App` (AOT) |

The current inventories cover the Runner, Flutter assets, framework code,
code resources, symlinks, embedded serial and SQLite native assets, and
the Dart payload. The local file digests were taken on Step 9 and the
build and execution receipts retain their original Step 8 dates. The
standalone CLI smoke and App Bundle checks use their own entry points
and signing conventions.

## Private BLE probe software

The retained source receipt is
`/private/tmp/meshchan-2a8-probe.Rk2Ehj/probe/evidence/probe-source.json`
with SHA-256
`cbd48c72d74988d171641a809f5614cbf129a693b5bd4922433d34ca1858780a`.
Its Git source is `b25ea98c0b9872c44078397201499a2fd8926621`. Step 9
rechecked the source Git blobs and vendored bytes for seven runtime
files, 23 link files, and 36 core files, including the workspace manifest
transforms. The seven runtime files cover the relative imports and
exports in that subset. All 25 overlay hashes, including the four typed
Dart templates, match the current worktree and retained host files.
At generation time, the reported probe input status listed only the
probe README. The generator hash is
`5f73235f9a9785d6a3a013a6b035969a53378e11595c6bc2713c3a1198c253ff`
and the private lock hash is
`fe0e61684b5a1db153d9bae43205c95c9be29738c3db0a8fc517a7d620a84497`.
[Probe generator](../../tool/prepare_ble_probe.py)
· [Probe cooperation](../../tool/ble_probe/README.md#worker-cooperation)

`probe-receipt-recheck.log` and `probe-software-verification.json` record
the verification. The pinned Darwin 6.2.1 archive and its original inventory,
both patch files (workspace and receipt copies), all 30 patched native
files, and the generated macOS/plugin input inventory matched. The private
package config, graph, locked versions, vendor roots, and two SQLite hook
libraries also matched. The receipt contains the generator's actual argv
and cwd for installed Flutter, and the Step 8 ledger gives the complete
preparation and host verification commands. The host tests ran on macOS
arm64 with the same Flutter, Dart, and Python versions recorded above.

The original `logs/` contains format (27 files, zero changes), analysis
(zero issues), Flutter tests (56 passed), and six successful cooperation
process scenarios. Storage drain confirmed reopening and release. Withheld
ACK reconciled, withheld release quarantined and vetoed Quit, and worker
loss during open, write, and close each confirmed one root-side close with
worker exit and unconfirmed normal Quit. The probe passes its private
selection token through the typed Check seam into the injected worker
proxy factory. The root owns BLE and the worker owns the session and
storage. This is the synthetic/backend evidence for the migrated probe.

## Failure history and handoff

- Step 7's initial analyzer caught a test callback declaration. Its final
  analyzer, targeted and full CLI tests, and 101-process smoke followed the
  fix. Step 8's first targeted App run had 128 passes and seven admission
  harness failures from synchronous snapshot reentrancy. After the harness
  fix in `b25ea98`, it reported 14 admission tests, 135 targeted tests,
  and 282 full App tests passed. These failures and reruns remain in the
  original logs. The CI test suite results here cover the corrected inputs.
- The Step 8 probe's initial preparation could not write Flutter SDK
  cache stamps. The authorized offline preparation into a new directory
  and its subsequent logs are retained. During Step 9 the initial
  sandboxed Flutter version check hit the same cache write boundary.
  The authorized installed SDK invocation and locked resolution succeeded.
  Initial GitHub API connection errors cleared on retry. The first Markdown
  check counted a shell comment inside a fenced example as a heading. The
  corrected checker passed both documents and retained the initial log. No SDK,
  dependency lock, version, or schema changes were made during validation.
- Earlier real BLE evidence retains the Step 3 first pairing attempt's
  request timeout and the separately authorized successful paired
  query/start and release. Step 4 retains the historical successful
  physical Case A, normal Quit, and independent SQLite reopen. Same-process
  real follow-on, controlled physical disconnect and other fault cases,
  boundary payloads including the 174-byte channel frame, and compatibility
  with other hardware or firmware remain open. Step 9 ran software checks
  with no new physical USB, BLE, TCP, or RF acceptance.
  [Step 3 scenario ledger](phase-2a3-ble-host.md#real-ble-scenario-ledger)
  · [Step 4 real scenarios](phase-2a4-ble-worker.md#real-ble-scenarios)
- Step 10 can carry forward the verified source mapping, this matrix,
  the local artifact inventories, and the handoff and probe receipts.
  Preserve the distinction between CI execution and identified local
  products, the `local-adhoc` signing policy, and the historical hardware
  scope. Phase 2B takes the TCP framing, initialization and adapter
  contracts. Phase 2C takes the production BLE bridge and the outstanding
  physical scenarios. Saved connection configuration remains 2D, and
  broader hardware and engineering release acceptance remains 2F.
  [Phase and step handoffs](../architecture/companion-connections.md#phase-and-step-handoffs)
