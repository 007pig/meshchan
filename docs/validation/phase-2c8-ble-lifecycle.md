# Phase 2C.8 BLE lifecycle validation

## Source and scope

GitHub reported PR #76 merged
with final head `f80f3492e01a33befefa995c2b583d1b49678602`. The remote and
local `master` both resolved to merge commit
`81cac8f568bc76cca26d044c3dc2ab1d25b5a761`. The worktree was clean before
creating `codex/phase-2c8-ble-lifecycle` from that commit. [PR #76](https://github.com/007pig/meshchan/pull/76)

The acceptance target is the production control path on software fixtures.
It uses the native adapter's callback contract, the root broker, worker proxy,
real worker isolate, Link Session, recorded diagnostics, Core history and
SQLite, and the App's normal Quit coordinator. The ordinary App still refuses
first BLE Start with `commandPathUnverified` before recording or connection.
Successful fixture paths supply scoped, time-bounded evidence. The observed
paths followed the contract, so the changes are confined to tests, fixtures,
and validation documentation. The software acceptance covers [BLE-08 through BLE-12](../releases/phase-2c-plan.md#acceptance-matrix)
under the [BLE lifecycle contract](../protocol/ble-transport.md#deadlines-and-lifecycle).

## BLE-08 · Cancel and device failure

| Injection and order | Expected and observed | Evidence boundary |
| --- | --- | --- |
| Selected peer with native connect failure, incompatible discovery, subscription authorization failure, or independent disconnect | Check returns the correlated failure and phase, with no information or false success. Recorded connect and subscription failures leave one registered run with a failed task and separately settled cleanup. | `maps … from the real broker and proves release` in [Device Check runtime tests][check] and `selected Ping records … failure without a write` in [recorded lifecycle cases][recorded]. Check creates zero rows. The recorded cases inspect the exact row after the owners settle. |
| Cancel during connect or subscription | The active attempt stops before the next stage. Close starts while ordinary I/O is held. A late native connection is canceled under the same owner. No initialization write is sent. | `Cancel fences held native connect before GATT discovery` in [Device Check runtime tests][check], `close safely fences a withheld … reply` in [GATT tests][gatt], and `Cancel fences held … before any initialization write` in [recorded lifecycle cases][recorded]. The signed synthetic GUI exercises Cancel against a registered Ping at held subscription. |
| Cancel a queued Ping or an already submitted Ping with its write completion held | The exact attempt acknowledges Cancel. A repeated Cancel adds no work. The queued native write remains fenced and the release reports that it was unsubmitted. The submitted command retains its submission fact and blocks unsafe follow-on admission. | `Cancel fences a queued Ping write before native submission` in [recorded lifecycle cases][recorded] and `Cancel fences the same command with … submission evidence` in [retained-reply tests][retained]. Native write and release receipts stay independent of logical and persistence events. |
| Cancel before a related write abort, or deliver an independent disconnect before Cancel | The first ordering saves `canceled`. The reverse ordering preserves the original failure. A ready Responder canceled while awaiting its inbox sends no additional reply. | `Cancel and remote disconnect keep their first known logical result` in [recorded lifecycle cases][recorded] and the normal [bridge process][bridge-process]. Run identity, logical save, final cleanup save and gate are checked independently. |

## BLE-09 · Explicit retry and retained replies

| Injection and order | Expected and observed | Evidence boundary |
| --- | --- | --- |
| Same-process Check → Check, released Check → recording, Cancel → fresh explicit Start | Matching evidence and confirmed release allow a distinct attempt. Rescan and a new token cannot bypass unresolved work for the same peer. USB metadata Refresh remains available according to its gate and preserves evidence. | `both protocol replies precede Check success, followed by independent release and a canceled retry` in [Device Check runtime tests][check], [retained-reply tests][retained], and the normal [bridge process][bridge-process]. |
| Old accepted work persists across local release and normal Quit | A synthetic Companion keeps an actual deliverable reply outside the old runtime. A retired runtime's approval and an expired current-runtime lease approval cannot open a new connection. A fresh scoped quiescence observation and explicit Start permit only the new operation's reply. | `retained Companion reply survives reselection and normal Quit` in [retained-reply tests][retained]. Both runtimes use real workers, root brokers and owned SQLite. The queue stays populated during the refused Starts and a distinct reply identifies the successor. |
| Silent Prepare, Cancel, Stop, worker expiry, and expiry concurrent with host observation | A scoped preparation lease retires without Open or worker restart. Replayed approval cannot authorize a successor. Exact-cutoff replies are expired even before timer delivery. Host-first and worker-first expiry both permit an explicit retry after the gate is observed free. | `Cancel retires … Prepare with root silent`, `Stop retires … Prepare with root silent`, and `an approval delivered at the cutoff expires before its Timer` in [Start admission tests][admission]. `earlier host cutoff remains recoverable` in [retained-reply tests][retained] caps preparation at the host deadline. |
| Sent Commit, Commit at the cutoff, and lost ACK | Timely Commit transfers the original lease once. At/after the cutoff the worker returns a correlated refusal. A missing ACK after dispatch stays unknown when a matching late attempt or persistence fact is observed. | `Commit transfers one lease and its old Timer cannot revoke it`, `Commit … the cutoff retires its lease`, and `host fault after BLE Diagnostic Commit preserves uncertainty and matching late facts` in [Start admission tests][admission]. `lost Commit reply is unknown even when a matching late release proves cleanup` in [Device Check runtime tests][check]. |
| BLE and USB/TCP switches with retained pending replies or mirrors | Shared or unidentified endpoints require matching quiescence or isolation before registration or factory creation. A qualified unrelated endpoint leaves the original hold intact. A later BLE submission invalidates old destination evidence, and a time limit applies through first actual submission. | `usb … cannot inherit queued replies across interfaces` and the matching `tcp …` cases in [retained-reply tests][retained], plus [command-path tests][command] and [Start admission tests][admission]. The test endpoint queues replies independently of App connections. Real cross-process access exclusion belongs to 2C.9. |

## BLE-10 · Deadline order, message identity, and owner release

| Injection and order | Expected and observed | Evidence boundary |
| --- | --- | --- |
| Retired native callbacks and old attempt Ready, Frame, WriteResult, Terminal, Release arrive around current traffic | Stale callbacks stay scoped to the retired attempt. Current identical payloads with distinct sequences both arrive. A duplicate sequence, skipped frame number, or wrong result request ID faults the active stream. Service invalidation and notification loss close it. | `retired attempt data and release cannot settle the next attempt`, the sequence and wrong-result-ID cases in [proxy tests][proxy], and the [GATT][gatt], [Darwin][darwin] and Swift native harness cases. |
| Notify-enable staged frames, root mailbox and unconsumed worker frames | Ready precedes delivery. All three stages share 16 credits with at most 176 bytes each (2,816 bytes). The 17th frame faults while Close stays available. A paused or canceled subscriber cannot keep the owner open. Close overtaking Open fences it, and duplicate Close replays the release fact after one native cancel. | `Ready orders frames and root shares 16 credits with the mailbox`, `the seventeenth pre-ready value faults and bypasses the full queue`, and `Close can overtake Open and replay a no-submission fence` in [GATT tests][gatt]. [Proxy tests][proxy] exercise consumer acknowledgment and pause independently. |
| Native Open or initialization write pending, bridge expiry before or after Session timer | One public terminal result. The original Open cutoff crosses the native channel. Writes carry the minimum of request and initialization cutoffs. The total initialization cutoff wins ties. Late success and close fallout cannot change the result. | [GATT tests][gatt], group `Darwin channel through worker Session`, and [Link deadline tests][link]. These cases advance a shared monotonic now and deliver bridge and Session timers separately. |
| Write completed, `ERR` at cutoff before its timer, and earlier independent failure | The cutoff classifies the late `ERR` as the applicable timeout. An early independent failure remains a failure. Decoder and terminal events during startup delay use the effective absolute cutoff. | `matched ERR after local WriteResult` and `startup delay … initialization cutoff` in [GATT tests][gatt], and the [Link deadline tests][link]. |
| `DEVICE_QUERY` or `APP_START` completes before the initialization cutoff, its continuation runs at cutoff | A late query continuation sends no `APP_START`. A late final continuation produces one `initializationTimeout` and no Ready. The on-time continuation succeeds. Early semantic replies still depend on the independent local write result for task success. | [GATT tests][gatt], [Link deadline tests][link], and [recorded process test][recorded-test]. A matching early Pong followed by local write failure produces no successful RTT. |
| Hold release beyond the 10-second observation, inject old proof, then deliver actual matching proof. Separately fail retirement | The provisional result is `unknown` with actual Close still pending. A mismatched proof has no effect. Matching proof settles only the current owner. Terminal release failure is preserved and keeps the root isolated. | [GATT tests][gatt], [proxy tests][proxy], and `BLE Check timeout remains stable across unknown and late release` in [Start admission tests][admission], which also observes the worker gate move from `quarantined` to `free`. |
| Actual worker exit with native resources held, and root retirement with the worker still alive | Worker loss causes root cleanup without a worker Close. Native retirement and worker exit are affirmative. The storage release report is absent and Quit fails. In the reverse direction, the held Check ends with one write and no device information, the worker and storage settle, and a second process reopens the fixture. | `worker-loss` and `root-retired` in [bridge process][bridge-process]. The first fixture driver exit is an expected negative result. |

## BLE-11 · Draft decisions, Quit, and reopen

| Injection and order | Expected and observed | Evidence boundary |
| --- | --- | --- |
| Draft decision freezes controller before prepared reply, or freezes worker before in-flight Commit | Host sends no late Commit. Worker gives a correlated refusal with no recording or Open. Veto retires the old preparation. A fresh explicit Start is required. Work accepted before the freeze can continue. | `host draft freeze ignores late … Prepared until explicit Start` and `worker freeze refuses in-flight … Commit and preserves admitted work` in [Start admission tests][admission]. Both cover Check and recording. |
| Continue editing during Scan or accepted recording | The original activity continues without teardown or an added Start. Save waits for a successful SQLite commit before shutdown. Discard follows normal shutdown. | `healthy scan + dirty … + quit …` in [scan runtime tests][scan]. `quit settles pending create then saves B once with its returned identity` in [draft editor tests][draft-editor] holds the final Save reply and checks that host shutdown has not started. The signed fixture follow-up below samples the committed row before the worker handles shutdown. |
| Confirm Quit with active Check, Scan, or recording, with root disconnect after worker cancellation | Cancellation and native release are separate. Normal exit waits for both, for the worker and storage receipt, and for an accepted export writer if one is active. The paired active Ping cases retain the exact `canceled` or `sendFailed`/`disconnected` result according to which event settled first. | [Device Check runtime tests][check], [scan runtime tests][scan], `active Ping preserves the first outcome` in [recorded lifecycle cases][recorded], normal [bridge process][bridge-process], and [export tests][export]. |
| Hold native release past controller Quit observation | `Quit observation expires with a held BLE release and later verifies the same shutdown` fires the observation timer with a held write and live worker. `canExit`, resource release, and actual worker exit are all false. A subsequent observation after matching release can verify exit without a second Close. The original unknown result stays false. | [Device Check runtime tests][check]. The independent worker-loss cases report `workerExited=true`, `resourcesReleased=false`, and `canExit=false`. [Bridge process][bridge-process] and [recorded worker-loss cases][recorded]. |
| Reopen normally closed and intentionally interrupted directories | Normal reopen matches original run IDs, operation, logical and cleanup facts, and exact saved draft where applicable. Interrupted rows become `recoveredArchived`, with `interrupted` for prepared and `cleanupUnconfirmed` for settled. Only unconfirmed or pending core cleanup transitions to `unconfirmedAfterExit`. The confirmed host `notRequired` fact is preserved. | [Recorded process][recorded-driver], [bridge process][bridge-process], and GUI receipts below. Interrupted reopen verifies recovery after the fixture process has ended. |

## BLE-12 · History, export, and existing entry points

| Case | Expected and observed | Evidence boundary |
| --- | --- | --- |
| Refused or canceled recording, logical fact before teardown, and failed saves | Refusal before registration adds zero rows. After registration, the product History API reads the exact run while live. Logical, cleanup and save observations can advance independently. A failed save does not replay work or add a second record. | `ordinary worker rejects selected BLE before any recording or native connection` in [recorded process test][recorded-test], `logical save failure preserves release and leaves one prepared row` in [recorded lifecycle cases][recorded], and [recording order tests][order]. |
| Actual published file after faults | UTF-8 v1 projection preserves the requested filter, page size and input cursor, safe IDs, and nullable facts. Selection and path identifiers, tokens, peripheral UUID, broadcast and protocol names, PIN, nonce, and original content or frames are absent. | `Cancel and remote disconnect keep their first known logical result` in [recorded lifecycle cases][recorded], `reopen-lifecycle` in the [recorded driver][recorded-driver], and [Core export tests][core-export]. The published file and persisted rows have separate checks. |
| Existing USB/TCP and offline paths | Exercise finite Check and recorded operations, metadata Refresh, draft Save/Quit, preview, History, export, and runtime fault admission. Ordinary Debug and Release pass passive navigation with zero manager allocations. | Workspace suites, process gates and signed VM below. Hardware-free USB tests use owned fake endpoints and TCP uses loopback. |

## Signed macOS VM

In guest run `20261205T205041Z-product-56160` (macOS 27.2.1, build `26B131`,
`VirtualMac2,1`), the distinct Debug fixture `meshchan.ble.lifecycle.gui.2c8`
started two real recorded Pings through Diagnostics and held native notification
subscription on each. The fixture build uses the same canonical bundle-sibling
data directory check and the existing [symlink negative controls][gui-path].
The lifecycle seed adds an owned profile and marker to this distinct fixture. Ordinary runs use the product entry point.

1. The enabled **Cancel** control stayed visible during the first registered
   run. Cancel released the first connection with zero native writes. The
   `recordingSettled` receipt recorded attempt 1 and run
   `c8073bca3d9ba3572634cc680ba982a4` with logical `canceled` and committed
   registration, logical, and final cleanup saves.
2. With attempt 2 and run `b74529aa202f8a7942e9aa5103694da7` held at the same
   phase, Command-Q displayed the dirty-draft prompt. **Continue editing**
   retained the focused draft body. The resume receipt retained that run,
   `cancelRequested=false`, `logical=null`, and an occupied gate with no
   native cancel or new attempt.
3. Command-Q and **Save** applied cancellation to attempt 2. At the release
   barrier the window showed **Stopping**, **Owner: held**, and **Saved**.
   The independent read-only SQLite query saw the exact title, body, and
   revision 1 while the App process was still alive. The fixture accepted its
   release marker only after that check. The second release also had zero
   native writes.
4. The host observed the App PID gone and collected the complete fixture.
   The App reported two released connections, actual worker exit, no pending
   requests, and no open receive ports. A separate Dart process reopened the
   exact draft and both `canceled` Ping rows with successful persisted cleanup,
   then released its storage owner.

The original `vm-final/DebugDevice` evidence includes `active-cancel-control.png`,
`active-quit-choice.png`, `active-quit-veto.png`, `active-release-held.png`,
focus JSON, `draft-committed-before-release.txt`, structured fixture facts,
and the closed SQLite fixture. Controlled Session tests exercise the absolute
deadlines independently of this GUI checkpoint, which observes attempt
identity, gate state, and held release. The first independent Dart reopen selected the
host's Homebrew LLVM 18 and failed to link `libserialport_plus` against the
current Xcode SDK. Repeating with system Xcode clang passed. Both logs are
retained.

Ordinary arm64 Debug and universal Release ran in guest executor session
`20261205T203353Z-product-48804`. The three passive reports for each run measured zero central
and zero peripheral allocations during registration, offline readiness, and
before Quit. The runner navigated through Device, Diagnostics, and empty
History and retained the BLE mode. Accessibility could not establish the
disabled Start state. Visual review of each original 800 by 632 window found
Start visible and disabled. Both runs released the owner and actually exited
the worker and App. Independent read-only SQLite checks found schema 1 and
the exact saved offline draft `BLE VM fixture` / `Saved during normal Quit`.
The guest executor returned zero and the SSH control session disconnected.

Strict bundle verification and the product identity checker passed for the
ordinary Debug, ordinary Release, and synthetic Debug bundles. Each reports
`org.meshchan.meshchan`, `0.1.0-rc.1`, and build 10. The alternate entry point
identifies itself by its `meshchan.ble.lifecycle.gui.2c8` receipt and separate
kernel hash. See `bundle-artifacts.sha256` and the `identity-*.log` files for
the executable and Dart artifact identity of each build. The 170-entry
`production-sources.sha256` has SHA-256
`4bdd1ab8f60095ee3488d6a445d67aec7dff4e42e1b12bf804e4927e6ead0da7`.
The final fixture inputs are also recorded in `lifecycle-fixture-sources.sha256`.

### Save-before-teardown review follow-up

The original active VM run read SQLite after the worker applied cancellation
and while native release was held. It established that the draft was saved
before native release. The fixture now also takes a read-only SQLite snapshot
synchronously before the worker handles its first Stop or Shutdown message.
The driver checks the exact title, body, and revision from this earlier
snapshot before allowing native release. The draft editor regression holds
the final Save reply after the decision. At the actual host shutdown call,
it verifies that the editor has already applied the returned draft revision.

Guest run `20261205T213117Z-product-58871` passed with a separately built and
strictly verified signed Debug fixture. `draft-before-worker-shutdown.json`
captured the exact committed draft at revision 1 before worker request 15.
The driver then observed cancellation with native release still held,
released the connection, and verified normal worker and App exit. An
independent process reopened the draft and both canceled Pings with final
cleanup saved. The follow-up passed 110 targeted tests and strict analysis.
The local evidence is in `build/phase-2c8/20261205-quit-save-review`.

A separate test-only negative control queued shutdown before the final Save
reply reached the editor. The original shutdown-count checks passed. The
shutdown-entry check observed revision 1 (`A`) and failed against the expected
revision 2 (`B`). With the production coordinator, 120 targeted tests and strict
analysis passed. See `build/phase-2c8/20261205-quit-save-order-review`.

A local contention check reproduced the immediate SQLite error with the
original pre-release read. The current two-second busy timeout allowed a
transient lock to clear before the driver verified the exact row and created
the release marker. A persistent lock and a mismatched draft both withheld
release. The updated focused App command passed 448 tests. See
`build/phase-2c8/20261205-sqlite-checkpoint-review`.

## Reproduction and toolchain

Homebrew Flutter 3.50.0 (`ab2912035e160d9cad6306df307576da6128ebdb`) used
its bundled Dart 3.14.0 at
`/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart`. The project ran
with `/opt/homebrew/bin/python3` 3.15.2, resolving to
`/opt/homebrew/opt/python@3.15/bin/python3.15`. The successful Dart native
asset commands used Apple clang 21.0.0 from Xcode. Locked resolution left
`pubspec.lock` byte-for-byte unchanged.

```bash
# Repository root. Use a fresh directory for each evidence run.
set -e
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin
flutter_bin=/opt/homebrew/share/flutter/bin/flutter
dart_bin=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
python_bin=/opt/homebrew/bin/python3
evidence_dir="$(mktemp -d)"

"$flutter_bin" pub get --enforce-lockfile
"$flutter_bin" analyze --no-pub --fatal-infos
git ls-files -z --cached --others --exclude-standard -- '*.dart' \
  ':!third_party/bluetooth_low_energy_darwin/lib/src/api.g.dart' \
  | xargs -0 "$dart_bin" format --output=none --set-exit-if-changed
git diff --check 81cac8f
third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh

(cd apps/meshchan_app && "$flutter_bin" test --no-pub --concurrency=1 --reporter expanded)
for member in packages/meshchan_core packages/meshcore_link apps/meshctl; do
  (cd "$member" && "$dart_bin" test --concurrency=1 --reporter expanded)
done
"$python_bin" -m unittest discover -s tool -p 'macos_vm_collection_test.py'
"$python_bin" -m py_compile apps/meshchan_app/tool/check_ble_bridge_process.py \
  apps/meshchan_app/tool/check_ble_recorded_process.py \
  apps/meshchan_app/tool/macos_vm/ble_recorded_scenario.py

for gate in runtime device diagnostic tcp history ble_scan ble_bridge; do
  "$python_bin" "apps/meshchan_app/tool/check_${gate}_process.py" \
    --dart "$dart_bin" --evidence-root "$evidence_dir/$gate"
done
"$python_bin" apps/meshchan_app/tool/check_ble_recorded_process.py \
  --flutter "$flutter_bin" --dart "$dart_bin" --evidence-root "$evidence_dir/ble_recorded"
```

The [2C.8 testing entry](../testing.md#ble-cross-module-lifecycle-2c8) lists
the focused tests and new active GUI scenario. The signed passive builds use
`flutter build macos --no-pub --debug` and `--release` from `apps/meshchan_app`.
The signed synthetic Debug build uses `--target tool/ble_recorded_gui.dart`.
Run all three through `codesign --verify --deep --strict --all-architectures`
and the product identity checker before guest deployment. Use the same
identity-checked configuration for `host.py` and `ble_recorded_scenario.py`.

## Final software checks and retained evidence

| Check | Result |
| --- | --- |
| Locked dependencies, strict analysis, Dart formatting, relative Markdown links, and diff checks | Passed. The format gate checked 301 Dart files. |
| Darwin native harness | 19 state and `StandardMethodCodec` groups passed. |
| Sequential App, Core, Link, and CLI suites | 677, 364, 377, and 334 tests passed, respectively. |
| Python VM harness and changed Python entry points | Four unit tests passed. All three changed drivers compiled. |
| Runtime, Device, diagnostic, loopback TCP, History, BLE scan, BLE bridge, and recorded BLE process gates | All eight passed. The recorded driver ran 13 main cases and two isolated worker-loss processes. |

The recorded process kept the 2C.7 positive reopen (three Pings and one
Responder) and zero-run default refusal. The normal fault fixture reopened
the exact saved draft and five runs, including a canceled Ping, a disconnected
Ping, a canceled Responder, and two successful Pings. Its two UTF-8 files
matched the independent History projections. The filtered continuation used
a nonempty cursor to skip the intervening Responder and publish one failed
Ping, with another Ping available on the next page.

The paired Quit processes reopened run `78b951336892543b6ee9d6ff6d185977`
as `canceled` and run `a5fbe344d33d5cf547aa2cc710b826c2` as `sendFailed`
with `disconnected`. Both show successful core cleanup and no recovery.
The prepared and settled worker-loss processes exited without an affirmative
storage release report. The later recovery process preserved each exact row
and moved only the unconfirmed or pending core cleanup to
`unconfirmedAfterExit`. The logical-save-failure fixture closed normally
after one Ping with confirmed cleanup and a failed logical save. Its durable
row was still prepared and startup recovery preserved confirmed cleanup.

The local archive is `build/phase-2c8/20261205-lifecycle`. The `final/`
directory contains the per-gate logs and owned process fixtures. The `vm/`
and `vm-final/` directories retain passive and active screenshots, focus and
exit receipts, and closed owned databases. `bundles/` retains the signed
build artifacts with their manifest. No distribution or hardware run was
performed.

## Handoff to 2C.9

**BLE-07 remains open.** The 2C.4 stock Heltec V4.3 Companion v1.19 result
established complete 176-byte outbound frames and 173-byte complete inbound
frames. A 174-byte inbound frame delivered 173 bytes at ATT MTU 176. A 174-byte
TX Read is still unverified. Repeat directional capacity through the formal
signed App with independently corroborated complete content.
[2C.4 capacity disposition](phase-2c4-ble-gatt-transport.md#acceptance-disposition)

2C.9 owns first pairing and bond reuse, real BLE Cancel/Quit, independent RF
Ping/Responder, and a production procedure that excludes other command clients
and proves quiescence or reply isolation across interfaces and App lifetimes.
The fixture's scoped evidence does not confer production admission.

[admission]: ../../apps/meshchan_app/test/ble/ble_start_admission_test.dart
[bridge-process]: ../../apps/meshchan_app/tool/check_ble_bridge_process.py
[check]: ../../apps/meshchan_app/test/ble/ble_device_check_runtime_test.dart
[command]: ../../apps/meshchan_app/test/ble/ble_command_path_test.dart
[core-export]: ../../packages/meshchan_core/test/history/export_test.dart
[darwin]: ../../apps/meshchan_app/test/ble/darwin_ble_backend_test.dart
[draft-editor]: ../../apps/meshchan_app/test/draft_editor_test.dart
[export]: ../../apps/meshchan_app/test/export_test.dart
[gatt]: ../../apps/meshchan_app/test/ble/ble_gatt_transport_test.dart
[gui-path]: ../../apps/meshchan_app/test/ble/ble_recorded_gui_test.dart
[link]: ../../packages/meshcore_link/test/meshcore_session_deadline_test.dart
[order]: ../../apps/meshchan_app/test/ble/ble_recording_order_test.dart
[proxy]: ../../apps/meshchan_app/test/ble/ble_worker_proxy_test.dart
[recorded]: ../../apps/meshchan_app/test/ble/ble_recorded_lifecycle_cases.dart
[recorded-driver]: ../../apps/meshchan_app/tool/check_ble_recorded_process.py
[recorded-test]: ../../apps/meshchan_app/test/ble/ble_recorded_process_test.dart
[retained]: ../../apps/meshchan_app/test/ble/ble_retained_reply_test.dart
[scan]: ../../apps/meshchan_app/test/ble/ble_scan_runtime_test.dart
