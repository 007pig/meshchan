# Phase 2C.10 integration regression

## Source and disposition

On December 8, 2026, GitHub reported [PR #78](https://github.com/007pig/meshchan/pull/78)
merged into `master`. The remote and local `master` both resolved to
`6f972b0c8d3ac264765447836a4b08c34ed6a6cb`, the actual merge commit.
Its parents are the previous base `3639c4429d26a4bbec9477d364f4bb86df4f2087`
and final PR head `2eff910da6b65738fef607a58c50e3b43f06392a`. The merge
and PR head have identical trees. The worktree was clean when
`codex/phase-2c10-integration` was created from the merge. The tested baseline
tree is `1687e61412f837adb6d8b96148ee84838318fa05`. The initial workspace
software gates and signed App builds used the merged product and test source
while documentation edits were in progress.

The [legacy schema retry](#historical-schema-1-database-interoperability)
and focused Python tests used the changes to
`tool/check_schema_compatibility.py` and `tool/delivery_environment_test.py`.
The AOT consumer and fixture binaries came from the merged product
source. The [first-Start follow-up](#first-start-software-sequence-under-the-hardware-skip)
changed the recorded-process fixture tests, process driver, and SQLite
reopen verifier. Its focused results cover the three-process sequence,
the existing recorded gate, and regressions for database loss and private
markers in subprocess output. The [final pre-PR rerun](#final-pre-pr-software-run)
covers the integrated working-tree test and tool changes. The validation
results come from local runs.

The operator waived the ordinary App's first positive BLE Start on
December 7 for completion of 2C.9. The waiver carries forward to this source
handoff. The ordinary worker still requires scoped admission evidence.
Physical acceptance retains the original build and target limits. The
[delivery statement](../releases/phase-2c-delivery.md) covers user workflows
and the 2D–2F handoff.

## Local software checks

The host used macOS 27.2.1 (26B131), arm64, Flutter stable 3.50.0
(`ab2912035e160d9cad6306df307576da6128ebdb`) and its bundled Dart stable
3.14.0. Python was `/opt/homebrew/bin/python3` 3.15.2, with
`sys.executable` at `/opt/homebrew/opt/python@3.15/bin/python3.15`. Xcode
27.2 (27B52) supplied Apple clang 21.0.0 (`clang-2100.4.1.1`).
`pubspec.lock` SHA-256 was
`95be15849240b38cd2ebcd7611e432e8ba8c3c8d5a92968b3532848439d2b286`
before and after locked resolution. The system directories precede Homebrew
in `PATH` so Dart native asset builds use Xcode's clang.

Fresh evidence lives in `/private/tmp/meshchan-2c10.gOupvu` on the maintainer's
Mac, including recorded commands, logs, status files, and owned fixtures.
The 2C.10 gate results come from local runs. The historical 2C.8 totals
(677 App, 364 Core, 377 Link and 334 CLI) belong to merge
`81cac8f568bc76cca26d044c3dc2ab1d25b5a761`. PR #78's targeted
19-test discovery and 81-test Link results are historical review checks.
[2C.8 software record](phase-2c8-ble-lifecycle.md#final-software-checks-and-retained-evidence)
· [#78 validation](https://github.com/007pig/meshchan/pull/78)

| Check | Local result |
| --- | --- |
| Locked resolution, lock digest, strict analysis | PASS. Lock byte identity held. |
| Workspace Dart formatting | PASS. 301 files, 0 changed. The generated Pigeon file is excluded by the existing gate. |
| App, Core, Link, and CLI sequential suites | PASS. 677, 364, 377, and 334 tests, respectively. |
| Python VM collection tests | PASS. Four tests. |

The local BLE and companion process gates ran separately from the four
workspace suites.

| Gate | Local result and observation |
| --- | --- |
| Darwin native harness | PASS. 19 Swift state and `StandardMethodCodec` groups. |
| Runtime and Device | PASS. Independent reopen and owner-contention checks, with controlled Check, Stop and cleanup paths. |
| Diagnostic and direct TCP | PASS. Five owned diagnostic scenarios. The loopback TCP gate observed six client EOFs, normal owner and worker exit, and three independently reopened runs. |
| History | PASS. Three owned process cases, including independent reopen and export checks. |
| BLE scan | PASS. The owned scan gate observed worker exit and independent reopen. |
| BLE bridge | PASS. Four cases covering normal, denied, worker loss, and root retirement. Normal and denied fixtures independently reopened with one and zero runs, respectively. |
| BLE recorded | PASS. 13 main cases and two isolated worker-loss processes. Independent reopen verified the successful, denied, canceled, disconnected, save-failure, and interrupted fixtures. |

### Admission, timing, and storage observations

- The App suite ran `ordinary worker rejects selected BLE before any
  recording or native connection` from
  [the recorded process tests](../../apps/meshchan_app/test/ble/ble_recorded_process_test.dart).
  Both Ping and Responder hit `commandPathUnverified`, the gate freed,
  History stayed empty, and there were zero native connection attempts.
  The paired
  [ordering tests](../../apps/meshchan_app/test/ble/ble_recording_order_test.dart)
  separately instrumented registration, factory construction, and Open.
  With evidence, the prepared row was durable before factory construction
  and the broker received Open before native connection creation. Without
  evidence, the instrumented path observed none of those steps.
- The [Device Check runtime tests](../../apps/meshchan_app/test/ble/ble_device_check_runtime_test.dart)
  exercised the two protocol replies, finite readiness, affirmative release,
  and a canceled retry. They also fenced an in-flight subscription before an
  initialization write. The
  [retained-reply worker tests](../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart)
  use a synthetic Companion queue held outside the App runtime. After local
  release, a matching fresh scoped proof can admit a distinct attempt.
  Reselection, a new runtime, a retired approval, an expired lease, and
  switching shared or unknown USB/TCP/BLE paths leave the hold in force.
- The [GATT tests](../../apps/meshchan_app/test/ble/ble_gatt_transport_test.dart)
  and [worker proxy tests](../../apps/meshchan_app/test/ble/ble_worker_proxy_test.dart)
  exercised retired attempts, early replies, distinct notification sequences,
  service invalidation and release evidence. The 17th queued frame faults
  while Close remains available. The forced timer orders in these tests and the
  Link suite keep the original absolute cutoff and one terminal result. The
  [admission tests](../../apps/meshchan_app/test/ble/ble_start_admission_test.dart)
  exercise a Prepare reply at the cutoff before its timer runs, Cancel on a
  silent Prepare, and late or lost Commit acknowledgments.
- The recorded gate reopened three synthetic Pings and one Responder in
  the positive fixture and zero runs in the default-denied fixture. The
  driver checked exact synthetic run IDs in History and compared bounded
  redacted export with the independent projection. The normal fault fixture
  reopened an offline draft and five runs, including canceled Ping and
  Responder, disconnect, and two successes. The two Quit orderings reopened
  distinct outcomes (`canceled` and `sendFailed` with `disconnected`)
  with successful Core cleanup.
- Both worker-loss processes observed isolate exit without a normal storage
  release report. Independent startup recovery preserved the prepared or
  settled run identity and changed only its uncertain teardown to
  `unconfirmedAfterExit`. The logical-save-failure case confirmed cleanup
  independently. Its durable row remained prepared until startup recovery,
  which retained the recorded cleanup success. Logical outcome, resource
  release, and persistence each have their own receipts.

### Reproduce the local software checks

Run from the repository root with a new private evidence directory.
The wrapper records each command or function name, captures combined output
and retains the exit code while continuing independent checks. Review every
status file and re-run a failed check in a new evidence directory after
addressing its cause.

```bash
set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin
umask 077
flutter_bin=/opt/homebrew/share/flutter/bin/flutter
dart_bin=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
python_bin=/opt/homebrew/bin/python3
evidence_dir="$(mktemp -d /private/tmp/meshchan-2c10.XXXXXX)"

run() {
  local name=$1 status=0
  shift
  { printf '%q ' "$@"; printf '\n'; } > "$evidence_dir/$name.command"
  "$@" > "$evidence_dir/$name.log" 2>&1 || status=$?
  printf '%s\n' "$status" > "$evidence_dir/$name.status"
}
source_state() {
  git rev-parse HEAD 'HEAD^{tree}'
  git status --porcelain=v1 --untracked-files=all
  git diff HEAD -- '*.dart' '*.py' '*.swift' '*.sh' '*.yaml' '*.lock' \
    '*.plist' '*.entitlements' '*.xcconfig' '*.pbxproj'
}
toolchain() {
  sw_vers
  uname -m
  "$flutter_bin" --version
  "$dart_bin" --version
  "$python_bin" --version
  "$python_bin" -c 'import sys; print(sys.executable)'
  xcodebuild -version
  xcrun --find clang
  xcrun clang --version
}
format_gate() {
  git ls-files -z --cached --others --exclude-standard -- '*.dart' \
    ':!third_party/bluetooth_low_energy_darwin/lib/src/api.g.dart' |
    xargs -0 "$dart_bin" format --output=none --set-exit-if-changed
}
in_member() { local dir=$1; shift; (cd "$dir" && "$@"); }

run source-before source_state
run toolchain toolchain
run lock-before shasum -a 256 pubspec.lock
cp "$evidence_dir/lock-before.log" "$evidence_dir/lock.before"
run pub-get "$flutter_bin" pub get --enforce-lockfile
run lock-after shasum -a 256 -c "$evidence_dir/lock.before"
run analyze "$flutter_bin" analyze --no-pub --fatal-infos
run format format_gate
run native third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh
run app in_member apps/meshchan_app "$flutter_bin" test --no-pub --concurrency=1 --reporter expanded
for member in packages/meshchan_core packages/meshcore_link apps/meshctl; do
  run "${member##*/}" in_member "$member" "$dart_bin" test --concurrency=1 --reporter expanded
done
run python-vm "$python_bin" -m unittest discover -s tool -p macos_vm_collection_test.py

for gate in runtime device diagnostic tcp history ble_scan ble_bridge; do
  run "process-$gate" "$python_bin" "apps/meshchan_app/tool/check_${gate}_process.py" \
    --dart "$dart_bin" --evidence-root "$evidence_dir/$gate"
done
run process-ble-recorded "$python_bin" apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$flutter_bin" --dart "$dart_bin" --evidence-root "$evidence_dir/ble_recorded"
run source-after source_state
```

### Historical schema-1 database interoperability

The additional [legacy compatibility gate](../../tool/check_schema_compatibility.py)
initially failed while compiling the dev.2 producer. Its overlay used the
current fixture's `ConnectionTarget` and `UsbSerialTarget`, which dev.2
does not define. The corrected verifier overlays only the two development
files from the compatible 1D.11 commit
`d70585f3b913967f3d4d98d0930486f88b678183`. The producer still uses the
archived dev.2 production source at
`e237be5c2fb9e4fd1cf2f2c26717582f34a5e757`.

The clean retry passed eight checks. The current AOT fixture and CLI
preserved all old rows in drafts, profiles, settings and runs, added three
`0.1.0-rc.1` runs and a draft, verified nonempty History and redacted
export, and preserved the recognized SQLite files for rejected future and
corrupt databases. The built CLI help for `info` and `datagram ping`
listed USB `--port` and explicit direct TCP `--tcp-host` / `--tcp-port`.
The two focused Python suites passed 11 and 6 tests, respectively. The
initial failure and successful retry have separate logs and exit files.
The successful receipt is in `legacy-retry.ffwccY/schema-compatibility.json`
under the local evidence directory.

```bash
legacy="$(mktemp -d "$evidence_dir/legacy.XXXXXX")"
(cd apps/meshctl && "$dart_bin" build cli --target=bin/meshctl.dart --output="$legacy/cli")
(cd apps/meshctl && "$dart_bin" build cli --target=tool/datagram_acceptance.dart --output="$legacy/acceptance")
"$legacy/cli/bundle/bin/meshctl" info --help
"$legacy/cli/bundle/bin/meshctl" datagram ping --help
"$python_bin" tool/check_schema_compatibility.py --dart "$dart_bin" \
  --build-directory "$legacy" --expected-version 0.1.0-rc.1
"$python_bin" -m unittest discover -s tool -p delivery_environment_test.py
"$python_bin" -m unittest discover -s tool -p regression_1d10_test.py
```

## Signed macOS VM checks

The configured UTM guest was stopped on the first SSH check, which timed
out. Starting the guest restored the identity-checked SSH connection.
Guest run `20261208T062420Z-product-827` on macOS 27.2.1 (26B131)
passed the ordinary Debug and Release passive cases and the distinct
synthetic recorded lifecycle case.

All three deployed App bundles passed
`codesign --verify --deep --strict --all-architectures` and the product
identity checker. Each uses ad hoc signing, `org.meshchan.meshchan`,
product version `0.1.0-rc.1`, short bundle version `0.1.0`, and build
`10`. The synthetic target is distinguished by its entry point, kernel
and `meshchan.ble.lifecycle.gui.2c8` receipt. The test guest also verified
the copied signatures before launch.

| Local App | Architectures | Executable SHA-256 | Dart artifact SHA-256 |
| --- | --- | --- | --- |
| Ordinary Debug | arm64 | `0de2f78a6eff1186eadc82a6f7128bb0fcdfa3b175c7144769f170f9e951ad16` | Kernel `0e7438e650d465a62f2070bb4628b45e2459e8999213be6fda6460c257c5f8d5` |
| Ordinary Release | x86_64, arm64 | `6eb4214df3bbb8b92424662bd85f97e9b7725d532773ec712fc5432d21e82399` | AOT `1db0fae390f1454e2cf6697909bee4f50286197d48378dbe663e13b426069a9b` |
| Synthetic Debug, verified copy | arm64 | `d5b1f24224da3e7ccccedbd7d5cfd58348e5f475a4ede313a4a85ea42a284b47` | Kernel `e3239e2d463d0b6fd732c4b6e1b4c6aa453c005c85548cebcf215fd9b263bfa4` |

The two ordinary Release digests above were measured from this round's
local bundle. They match the corresponding archived 2C.9 files. The
bundle verified and run in this round has its own build and VM receipts.
The physical observations below belong to the archived run.

- **Ordinary Debug and Release PASS.** Registration, offline readiness
  and pre-Quit each reported zero central and zero peripheral allocations.
  The scenarios navigated Device, Diagnostics, and empty History while
  retaining BLE mode. The Start accessibility state was unverified.
  Visual review at the original 800 by 632 logical window size confirmed
  the button was present and disabled. Both runs observed released
  resources, actual worker and App exits, zero pending requests and ports,
  and independent SQLite `quick_check=ok`. Each database had schema 1,
  the exact saved offline draft with revision 1, and zero recorded runs.
- **Synthetic recorded lifecycle PASS.** The fixture registered a Ping
  before holding subscription. Cancel settled it. On the second attempt,
  Continue editing preserved the occupied gate, dirty draft and uncanceled
  Ping. Normal Quit with Save committed the exact draft before worker
  shutdown. A live read-only check verified the save before opening the
  held native release gate. Both attempts canceled with zero native writes
  and committed registration, logical result and final cleanup. The guest
  observed worker and App exit, and a separate Dart process reopened the
  exact draft and both canceled Pings with successful cleanup and closed
  storage. The executor exited 0 and the SSH control connection closed.
  UTM still reported the guest powered on after the graceful shutdown
  request. The test process and executor had already exited.

The first incremental synthetic bundle failed outer signature verification
with a modified nested `App.framework`. The nested framework itself
passed strict verification. The retry copied the fixture bundle to a
separate evidence path and renewed the outer ad hoc signature, preserving
effective entitlements and the synthetic kernel. Strict verification and
identity then passed. The first seed invocation also exposed a missing
owned directory. Creating an empty directory before seeding resolved it.
The earlier logs and artifacts are retained with the successful results.
[Historical 2C.8 VM observations](phase-2c8-ble-lifecycle.md#signed-macos-vm)

Use the [2C.8 reproduction steps](phase-2c8-ble-lifecycle.md#reproduction-and-toolchain),
the [2C.7 passive scenario](phase-2c7-ble-recorded-diagnostics.md#signed-macos-vm-and-separate-gui-fixture),
and the [identity-checked VM runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner).
Build sequentially and retain a complete copy of each ordinary bundle before
building the alternate Debug entry point. Verify each copied bundle before
deployment.

```bash
(cd apps/meshchan_app && "$flutter_bin" build macos --no-pub --debug)
# Copy the complete ordinary Debug bundle to a new evidence path.
(cd apps/meshchan_app && "$flutter_bin" build macos --no-pub --release)
# Copy the complete ordinary Release bundle to a new evidence path.
(cd apps/meshchan_app && "$flutter_bin" build macos --no-pub --debug \
  --target tool/ble_recorded_gui.dart)
# Copy the complete synthetic Debug bundle to its own evidence path.
for variant in Debug Release; do
  app="$evidence_dir/bundles/$variant/Meshchan.app"
  codesign --verify --deep --strict --all-architectures "$app" || exit 1
  "$python_bin" tool/check_product_version.py \
    --expected-version 0.1.0-rc.1 --app-build 10 --app "$app" || exit 1
done
```

Verify the synthetic bundle in the same shell you will use for the VM
commands. If strict verification fails, the recovery below checks the
nested framework and renews the outer signature on a separate copy. It
selects the recovered copy only after strict verification passes.

```bash
synthetic_app="$evidence_dir/bundles/DebugDevice/Meshchan.app"
if ! codesign --verify --deep --strict --all-architectures "$synthetic_app"; then
  recovered_app="$evidence_dir/bundles/DebugDevice-resigned/Meshchan.app"
  mkdir -p "$(dirname "$recovered_app")" &&
    ditto "$synthetic_app" "$recovered_app" &&
    codesign --verify --deep --strict --all-architectures \
      "$recovered_app/Contents/Frameworks/App.framework" &&
    codesign --force --sign - --timestamp=none \
      --preserve-metadata=entitlements,flags,runtime "$recovered_app" &&
    codesign --verify --deep --strict --all-architectures "$recovered_app" || exit 1
  synthetic_app="$recovered_app"
fi
"$python_bin" tool/check_product_version.py \
  --expected-version 0.1.0-rc.1 --app-build 10 --app "$synthetic_app" || exit 1
```

Continue with the private configuration for the existing guest. The
passive scenario checks the window, navigation and normal Save/Quit.
Review each original `ble-unselected.png` when the Start control's
accessibility state is unverified. For each closed ordinary fixture,
use a separate read-only SQLite process to verify `quick_check`, schema
`1`, the exact offline draft, and zero recorded runs.

```bash
config="$HOME/.config/meshchan-vm/config.json"
vm_evidence="$evidence_dir/vm"
product() {
  "$python_bin" apps/meshchan_app/tool/macos_vm/host.py \
    --config "$config" --evidence "$vm_evidence" "$@"
}
scenario() {
  "$python_bin" apps/meshchan_app/tool/macos_vm/ble_recorded_scenario.py \
    --config "$config" --evidence "$vm_evidence" "$@"
}
storage() {
  (cd apps/meshchan_app && "$dart_bin" run tool/ble_lifecycle_gui_storage.dart "$@")
}
product prepare
for variant in Debug Release; do
  product launch "$variant" "$evidence_dir/bundles/$variant/Meshchan.app" \
    --verify-passive-ble
  scenario "$variant" passive
  product settled "$variant"
  /usr/bin/sqlite3 -readonly "$vm_evidence/$variant/fixture/meshchan.sqlite" \
    'PRAGMA quick_check; PRAGMA user_version; SELECT title, body, revision FROM stored_drafts; SELECT count(*) FROM stored_runs;'
done
mkdir "$evidence_dir/synthetic-seed"
storage seed "$evidence_dir/synthetic-seed"
product launch DebugDevice "$synthetic_app" \
  --fixture-source "$evidence_dir/synthetic-seed"
scenario DebugDevice lifecycle
product settled DebugDevice
storage reopen "$vm_evidence/DebugDevice/fixture"
product finish
"$python_bin" .agents/skills/macos-vm-gui-testing/scripts/vm.py --config "$config" disconnect
```

## Offline verification of retained hardware evidence

The two public receipts have independent build identities and case
dispositions. They are byte-identical to their versions at the final #78
head. This round parsed both with `jq -e`, checked the available G1 archives
offline, and compared the retained artifacts against each receipt.
No new physical observations were made.

| Receipt | Archive and manifest | Offline result |
| --- | --- | --- |
| [Ordinary App](phase-2c9-ble-host-receipt.json) | `build/phase-2c9-ble-host-20261206`, manifest SHA-256 `3d829647e512abde77d2f861464dd3abfd24658279c5b08e3ffb44fa6d3c66bb` | PASS. 170 manifest entries. The retained Release passed strict signature verification. Executable, Dart AOT and Git tree inventory digests matched. |
| [Engineering App](phase-2c9-ble-engineering-link-receipt.json) | `build/phase-2c9-ble-link-20261207`, manifest SHA-256 `d830ed7814f7773872a54eb6b363981491ca90a3e0f7cf15bf18becd49924df2` | PASS. 111 manifest entries. The separate Channel Audit App passed strict signature verification. Executable, Dart AOT, staged source manifest and Darwin source digests matched. Regenerated JSON matched the published bytes. |

Both archived bundles are ad hoc signed, universal arm64/x86_64, and carry
bundle short version `0.1.0` and build `10`. The ordinary bundle is
`org.meshchan.meshchan`, product `0.1.0-rc.1`, built from clean
`3639c4429d26a4bbec9477d364f4bb86df4f2087` (tree
`1aee4896e7fdce1755177f3d33c519bb5c0c5e0c`). The engineering bundle is
`org.meshchan.ble.channelaudit`, from `30748a007850af9a66aa670d4340cdcda4d7ca6f`
plus the staged entry point and manifest. The ordinary hardware run
executed on Apple Silicon. See the [build identity table](../releases/phase-2c-delivery.md)
and public `build` fields for the individual binary digests.

The public receipt SHA-256 values are
`56fffd76671dc4eb0e23cdfe7aa83534ea1263d0dca6d2695088b14c47385d58`
(ordinary) and
`c546f8c65cd7878a8711d2b870737e0bab90ad19f4de54a07e77851f08fedd35`
(engineering). A JSON `null` in the ordinary receipt leaves the image
digest, bond state, physical RF/capacity observations and
live dispatch counters unknown where applicable. A `false` records a
negative assertion or a flag such as unqualified admission or unmeasured
physical frame counts. The zero recording count is an actual independent
SQLite observation. In the scan-Quit case, the earlier `invalid_input`
preview and the false pre-Quit passive assertion after deliberate Scan are
retained alongside successful closure. The engineering lifecycle controls
retain the RF role's failure outcome alongside successful receive-stage
cancellation, no submissions, and affirmative release.

On the maintainer Mac, use the [G1 archive lookup and method](phase-2c9-ble-hardware-acceptance.md#reproduce-the-host-controls)
and [engineering reproduction](phase-2c9-ble-hardware-acceptance.md#reproduce-the-engineering-cases).
Run from the repository root with the Python and evidence variables above.
This excerpt covers the manifest, signature and byte comparison checks.

```bash
ordinary="$PWD/build/phase-2c9-ble-host-20261206"
engineering="$PWD/build/phase-2c9-ble-link-20261207"
(cd "$ordinary" && shasum -a 256 --check --status SHA256SUMS)
(cd "$engineering" && shasum -a 256 --check --status SHA256SUMS)
codesign --verify --deep --strict --all-architectures "$ordinary/Meshchan.app"
codesign --verify --deep --strict --all-architectures \
  "$engineering/build/Meshchan BLE Channel Audit.app"
"$python_bin" "$engineering/project-receipt.py" "$engineering" \
  > "$evidence_dir/engineering-projection.json"
cmp -s "$evidence_dir/engineering-projection.json" \
  docs/validation/phase-2c9-ble-engineering-link-receipt.json
```

The current archive review recorded 15 successful checks with per-command
logs and exit codes in `/private/tmp/meshchan-2c10-archive.80v1Z2`.
The original radio observations remain attributed to [2C.9][host] and
[2C.4][capacity].

## First-Start readiness follow-up

A separate offline follow-up on the same product tree rechecked the private
reset-bench and continuity preparation referenced by the
[2C.9 first-Start decision](phase-2c9-ble-hardware-acceptance.md#first-start-decision).
The two `shasum -a 256 --check SHA256SUMS` runs passed for 66 and 12 files,
respectively. The console replay reproduced six allowed events, comparing
the projection after removing wall-clock and monotonic observation times.
The original byte comparison differed in those time fields. The boot
projector recognized a synthetic ROM boot and preserved continuity gaps
on EOF, empty input, and overlong framing. Offline `tcpdump -nn -r` with
the archived filter retained one fixture packet in each direction.
All three Tcl mocks passed. Each used one initialization and one resume.
The simulated read failure and unobserved resume both produced
`SESSION_INCOMPLETE`.

The fresh App run passed 96 tests from
`ble_command_path_test.dart`, `ble_start_admission_test.dart`,
`ble_recording_order_test.dart`, `ble_retained_reply_test.dart`, and
`ble_device_check_runtime_test.dart` with
`flutter test --no-pub --concurrency=1 --reporter expanded`.
The recorded process gate passed again, with zero recordings after
ordinary-worker refusal and four after controlled admission. The retained
reply tests prove the software hold across reselection, release, relaunch,
and shared interface changes while the fixture's old reply stays queued.
The replay and test commands, logs, and exit status files are in the new
local evidence directory `/private/tmp/meshchan-2c10-admission.JXR4jo`.

**Physical readiness remains blocked.** The historical identity receipt
has five matching partial samples and a returned debugger resume.
`newBoardResetObserved` and `independentPostResumeObservation` are null,
`engineeringCasesArmed` and `resetReady` are false, and the complete
installed image was outside the readback. A reset-status flag during
initialization does not time the reset. `A-PENDING-01` and
`A-MIRROR-01` remain unrun. The first independent observation still
needed is a continuous boot capture on the selected A that can identify
the ordinary boot across the intended reset. Run each marked control only
with independent observation of pending work or a retained mirror and
external exclusion of other enabled command clients through relaunch
and first write. The ordinary worker still has no qualified evidence
provider or positive physical Start.

### First-Start software sequence under the hardware skip

On December 8 the operator confirmed the independent receive-only hardware
was unavailable and asked to continue the remaining workflow assuming the
physical prerequisites succeed. That assumption applies to this software
sequence. Independent boot coverage, `A-PENDING-01`, `A-MIRROR-01`, and
positive ordinary physical Check and Start retain their unrun or blocked
dispositions.

The [recorded process driver](../../apps/meshchan_app/tool/check_ble_recorded_process.py)
ran three sequential fixture processes on the same product tree with
separate owned directories. The two positive stages use the existing
test-only evidence provider, which scopes the evidence to the current
runtime, target, and path. The default control uses the ordinary worker
entry point without that provider. Each process settled its worker and
resources, exited, and was followed by a separate SQLite reopen.

| Stage | Result and independent reopen |
| --- | --- |
| Ordinary worker, evidence absent | PASS. Check, recorded Ping, and recorded Responder returned `commandPathUnverified` before a connection. Reopened with zero runs. |
| Controlled first Check | PASS. Both initialization replies settled Check and the connection released. No recording existed at native creation or after independent reopen. |
| Controlled first recorded Ping in a new process | PASS. Recorded Start used its own admission without a prior Check. The peer verified the Ping, and the task verified its matching Pong. Registration preceded native creation. Logical result and final cleanup saves committed. History and redacted export showed the same single run, and the independent reopen checked its successful result, cleanup, and published projection. |

The tested working-tree changes for this follow-up are the
[fixture cases](../../apps/meshchan_app/test/ble/ble_recorded_process_test.dart)
and their driver. The local receipt, per-stage logs and independent reopen
results are under `/private/tmp/meshchan-2c10-first-start.Yl7l6S`.

```bash
evidence_dir="$(mktemp -d /private/tmp/meshchan-2c10-first-start.XXXXXX)"
/opt/homebrew/bin/python3 apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter /opt/homebrew/share/flutter/bin/flutter \
  --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  --first-start-sequence --evidence-root "$evidence_dir/first-start"
```

The reopen review found that the original verifier could create a fresh
database when the fixture file was missing. Both zero-run stages then
returned success from the new empty History. The repaired verifier requires
an existing regular SQLite file before opening it. The current headless
receipts record the exact seeded Ping and Responder preset IDs. Reopen
checks those IDs, names, and operations before validating History. Older
zero-run receipts can still be checked using the known preset names and
operations.

The focused regression verifies both a missing database and a valid
replacement database seeded with the same preset names and different IDs.
The missing-file case leaves the path absent. Retained default-refusal and
first-Check receipts were also rechecked against intact copies and against
copies with only the receipt present. The repaired first-Start sequence
passed with zero, zero, and one recordings. The existing recorded process
gate and strict Flutter analysis also passed. The before-and-after
evidence is under `/private/tmp/meshchan-reopen-review.QGnBWz`.

The log review reproduced a false pass when the first-Check subprocess
emitted a private fixture marker. The recorded driver now applies its
case-insensitive marker check to the combined stdout and stderr of every
successful child. A focused Python regression injected a marker into
each first-Start stage and verified that the gate withheld its success
receipt. The three-process sequence and existing recorded gate both passed
with the shared check enabled. Local logs and statuses are under
`/private/tmp/meshchan-2c10-log-review.l7fcie`.

## BLE-01 through BLE-12 acceptance ledger

Rows follow the [original acceptance matrix](../releases/phase-2c-plan.md#acceptance-matrix)
and the [transport contract](../protocol/ble-transport.md). **Local** identifies
a new 2C.10 software run. **Archive** identifies verification of retained
artifacts and public receipts. **Historical** attributes an observation to
its original run. Line items for related software and physical outcomes
retain their own statuses.

| Item and original requirement | Entry point, build, and evidence | Result and supported observation | Gap and next condition |
| --- | --- | --- | --- |
| BLE-01 · Passive startup/navigation and explicit first Scan | Historical ordinary Release from `3639c442`, [host receipt][ordinary]. Local App scan runtime tests and signed VM checks. | PASS for passive ordinary startup and navigation with zero central/peripheral allocations. Explicit Scan provoked the macOS Bluetooth authorization request, which the host recorded as granted. | Actual prompt interaction was unobserved. Capture initial per-App macOS privacy state and actual system interactions in a new authorization case. |
| BLE-02 · Discovery, stop/deadline, select and invalidate | Historical ordinary Release [host scan matrix][host]. Local discovery and runtime tests and BLE scan process. | PASS for discovery of A, manual Stop, timeout freezing, clear/reselect and a new process starting with no selection. Controlled software exercised stale generation, coalescing, state errors and cap behavior. | PARTIAL physical coverage. Deliberate empty scan, adapter off, denied consent, repeated callbacks and full 64-row list remain UNRUN on hardware. Use controlled physical cases with observed stop/observer-release and stale-selection rejection. |
| BLE-03a · macOS Bluetooth permission | Historical ordinary Release [host receipt][ordinary]. | PASS for the observed grant following explicit Scan. Scope is the ordinary App's host privacy permission. | Prompt click, denial and retry under known initial TCC state remain open. |
| BLE-03b · System pair, bond reuse, reject/cancel and timeout | Local GATT/Device Check tests with a controlled native backend, [2C.6][check]. The historical engineering session reached ready. | PASS for software held GATT setup, authentication-error, deadline, Cancel and release paths. System pairing is UNRUN. Initial bond state and any system pairing interaction are unknown. | Start from independently known unpaired and paired states. Observe first prompt, reuse and cancel/reject without saving a PIN. |
| BLE-04a · Finite Check, GATT/Session readiness and close | Local BLE bridge process and Device Check runtime tests. Historical separate signed [engineering App][engineering]. | PASS for controlled finite Check with both protocol replies, no inbox work or recording, and proved release. Engineering reached root GATT and Link Session ready, received full `DEVICE_INFO` and `SELF_INFO`, and released. | Correlate ordered Check, no inbox read and release using an ordinary App with eligible evidence on a known idle target. |
| BLE-04b · Ordinary Device Check | Historical [ordinary Release][ordinary], local ordinary worker refusal. | PASS for expected `commandPathUnverified` refusal. Positive ordinary Check remains BLOCKED by admission evidence. | Independently prove prior command disposition, exclusion of retained replies and external control of other clients before provisioning scoped evidence. |
| BLE-05 · A sends recorded Ping | Local recorded process with a correlated synthetic peer. Historical independent [engineering A Ping → B Pong][engineering]. | Software PASS for registration, exact reply and saved RTT. Short physical RF PASS for engineering, with 2.190 s application RTT at A. Ordinary recorded RF BLOCKED. | Obtain a positively admitted ordinary Start, corroborate the independent peer's exact Ping/Pong, and reopen the saved ordinary run. |
| BLE-06 · A replies to peer Ping and records | Local recorded process with a synthetic peer. Historical independent [engineering B Ping → A Pong][engineering]. | Software PASS for matching response and saved local confirmation. Short physical RF PASS for engineering, with 3.072 s application RTT at B. Ordinary recorded RF BLOCKED. | After ordinary admission, require Responder readiness, exact independent peer receipt, settlement, and ordinary run ID. |
| BLE-07a · Directional capacity and invalid frames | Historical [2C.4 engineering capacity harness][capacity]. Local GATT and bridge structural checks. | PASS for content-corroborated 173/174/176-byte writes and 33/173-byte notifications on the historical target. Controlled software verifies limits and rejects malformed/oversize input. | Full path PARTIAL. Requalify exact outbound and inbound boundary content through ordinary native/root/worker on a scoped eligible target. |
| BLE-07b · 174-byte inbound and TX Read | Historical [2C.4 engineering capacity harness][capacity]. 2C.9 exercised shorter frames. | FAIL for an expected 174-byte notification received as 173 bytes at ATT MTU 176. TX Read at 174 bytes remains unconfirmed. | Observe exact TX notification and Read content independently with identified firmware, then compare native/root/worker delivery. |
| BLE-08 · Cancel, failed Connect, and disconnect | Local GATT and bridge tests and recorded process. Historical [engineering receive-stage controls][engineering]. | PASS for deterministic connect/subscription/write/receive and failure/close paths, with local release and remote command outcome recorded separately. Engineering Cancel during receive released cleanly with zero application submissions. | PARTIAL physical coverage. Connect/subscription/write Cancel, controlled connect failure, real remote disconnect and ordinary connected Cancel lack physical evidence. Use separately observable phase and independent device outcomes. |
| BLE-09a · Admission and refusal side effects | Local admission and recording-order tests and default-denied recorded process. Historical ordinary Check and limited Responder Start. | PASS for `commandPathUnverified` and zero independently reopened recordings in both software and ordinary hardware cases. The fixture proves no registration, factory or Open effects for its denied path. Hardware call counters are unmeasured. | First positive ordinary Start is **OPERATOR WAIVER**, unverified. A-PENDING-01 and A-MIRROR-01 are operator-skipped and UNRUN. Resume on independent A-side proof and external client exclusion. |
| BLE-09b · Follow-on, relaunch and interface changes | Local retained-reply worker/broker fixtures and admission tests, [case map][lifecycle]. | Software PASS for explicit successors with matching fresh evidence and confirmed release. Retained replies survive reselection and relaunch. Known-shared and unknown path cases block both directions, including after a successful operation with a mirror. | Physical positive follow-ons, relaunch and mixed-interface admission remain unqualified. Require fresh evidence for the selected destination through submission and enforce exclusive access across interfaces and processes. |
| BLE-10 · Deadline order, message correlation, faults and owner release | Local Swift harness, GATT and worker proxy tests, Link deadline tests, recorded process with worker loss, [case map][lifecycle]. | Software PASS covers early valid response, late/retired callbacks, duplicate/gap fault, same payload with distinct sequences, service invalidation, bounded credits, both deadline orders and missing release. Worker-loss cases quarantine uncertain release and test independent recovery. | Recovery automation needs affirmative settlement or a proven isolation boundary. Carry the attempt and generation correlation into 2E. |
| BLE-11a · Quit during active Scan | Historical [ordinary Release][ordinary]. Local scan process. | PASS for ordinary native scan stop, owner/worker/App exit, and independent reopen with `quick_check=ok` and zero runs. | Keep negative passive assertion after intentional Scan as a distinct check. |
| BLE-11b · Quit during Prepare, active connection and dirty draft | Local admission, Quit, and recorded process checks. Signed VM checks above. Historical [2C.8 signed fixture][lifecycle] and [engineering receive-stage Quit][engineering]. | Software PASS for Prepare fencing, Save/Continue editing and release barriers. Engineering receive-stage Quit canceled, released and exited. | Ordinary connected recorded Quit is BLOCKED by admission. Physical Prepare and dirty-draft branches are UNRUN. Capture actual native release, worker/App exits and independent SQLite reopen for each eligible case. |
| BLE-12a · Recorded History, safe export and independent storage reopen | Local recorded and History process gates. Historical [ordinary refusal][ordinary]. | Synthetic run IDs correlate durable History and bounded redacted export. Ordinary default refusal independently reopened with zero recordings. | No ordinary physical BLE run ID exists. Obtain an ordinary recorded result and verify its task, cleanup, saves and safe projections after independent reopen. |
| BLE-12b · USB, explicit direct TCP and offline behavior | Local workspace suites and owned process fixtures. Historical [2B delivery and deployment][tcp]. | Software checks exercise USB startup/transport fixtures, direct TCP loopback, offline drafts, presets, schema-1 storage, version refusal and exit. Product CLI parses USB and TCP. Link's default factory test expects synchronous `UnsupportedCompanionTransportException` for `BleTarget`. | Current USB/TCP checks use software fixtures. The historical 2B deployment qualification and C12, O1–O5 and Finder LAN deferrals retain their individual scope. |

The engineering RF evidence in BLE-05/06 applies to operator-reported Heltec
V4.3 OLED stock v1.19.0 BLE on A and the recorded B openHop deployment with
two transmit modems. Both cases used zero-hop Direct routing, 16 diagnostic
bytes, 55-byte send frames and 59-byte receive frames with exact peer
verification. The receipt counts application submissions and leaves
physical frame counts unmeasured. There is no ordinary recorded run ID.
The planned v1.18.0 image and other boards/firmware require their own
observations. [Engineering case details][engineering]

## Final pre-PR software run

The final local rerun used HEAD `6f972b0c8d3ac264765447836a4b08c34ed6a6cb`
with the proposed test and verifier changes in the working tree. Locked
resolution preserved the lockfile. Strict Flutter analysis, formatting
of 301 Dart files, the 19-group Darwin harness, and the four Python VM
collection tests passed. The sequential App, Core, Link, and CLI suites
passed 680, 364, 377, and 334 tests, respectively. All eight independent
process gates and the three-process first-Start sequence passed. The three
focused Python suites passed 18 tests in total. The legacy SQLite verifier
passed eight checks using the retained AOT consumers from the same
product source.

The retained ordinary Debug, ordinary Release, and recovered synthetic
VM bundles passed another strict signature and product identity check.
Their GUI outcomes come from the earlier guest run recorded above.
The fresh software evidence, working-tree test and tool digests, and
per-command logs and statuses are under
`/private/tmp/meshchan-2c10-pre-pr.v60OwA`.

## Final documentation checks

`git diff --check 6f972b0c8d3ac264765447836a4b08c34ed6a6cb` passed.
Both new Markdown files also passed the no-index whitespace check.
The Markdown review checked 72 local link or anchor occurrences, syntax
for seven shell blocks, column counts in ten tables, and coverage of all
12 original BLE IDs.

[host]: phase-2c9-ble-hardware-acceptance.md#acceptance-matrix
[ordinary]: phase-2c9-ble-host-receipt.json
[engineering]: phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle
[capacity]: phase-2c4-ble-gatt-transport.md#acceptance-disposition
[check]: phase-2c6-ble-device-check.md
[lifecycle]: phase-2c8-ble-lifecycle.md
[tcp]: ../releases/phase-2b-delivery.md#controlled-deployment-qualification
