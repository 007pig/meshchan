# Manual runtime recovery (2E.8)

December 27, 2026. The working tree started at
[449a702](https://github.com/007pig/meshchan/commit/449a7023dc740e6a5e30ee65a2e7d2647ade32a1)
on master, including [PR #95](https://github.com/007pig/meshchan/pull/95).
See the [barrier](../releases/phase-2e-plan.md#worker-and-directory-barrier),
[counting contract](../releases/phase-2e-plan.md#counting-contract),
[previous handoff](phase-2e7-worker-retirement.md#handoff-to-2e8) and
[user workflow](../../apps/meshchan_app/README.md#manual-runtime-recovery-2e8).

## Release and replacement

The application observes the current controller's retirement on every change.
A terminal fault schedules its shared shutdown outside the synchronous broadcast.
Only the user can request a replacement. A single attempt drains accepted
output, checks the original launch permission and path, then holds the candidate
through exclusive open and offline reads. Core compares directory and file
identities when available and runs its existing recovery before publication.
The old documents stay visible until the final edit capture. Quit during an
attempt is vetoed. A failed candidate is retired before another click is eligible.
Normal Quit closes the newest owner even when the displayed documents are older.

### R08 and E07

- In `runtime_shutdown_test.dart`, a controlled isolate exits before any
  Shutdown. The owner is unknown. Two disabled taps, rebuilds, two simulated
  minutes, navigation and Continue editing leave the input intact, zero open
  ports and zero creations beyond the source. There is no matching receipt
  to wait for. Ordinary recovery may remain unavailable indefinitely.
- In the exit-first case the observer sees the original Shutdown request.
  The isolate exits with one event port left. Wrong generation, wrong request
  and contradictory resource facts leave recovery blocked and the fixture
  empty. The matching synthetic report closes the remaining port. Only the
  explicit, coalesced request opens the first real database in this fixture.
  The old owner facts here are simulated. The delayed-exit tests separately
  hold exit after a report and exercise the final port notification.
- In `draft_worker_test.dart`, the dispatcher and Core are real. The harness
  holds the reply after a revision-1 update commits, injects a host observation
  failure and delays delivery of the shutdown result. The original generation
  records one open, update, shutdown, release report and acknowledgment each,
  zero device requests and one draft review. Late duplicate delivery cannot
  resolve the edit. The original owner closes before the next open.
- At both content sizes the pending status is reachable above the editor.
  A click and concurrent calls share one attempt. A stale source request fails.
  Quit is refused during startup. The user edits again while startup is gated.
  The same ID now has revision 2 matching the submitted copy. The latest local
  Chinese text, trailing spaces and newline remain dirty. Only a separate
  desktop Save advances revision 2 to 3. Another fault and button click in
  the same window retain revision 3. Two Quit calls share one result. A new
  independent Core reader verifies that ID, exact text, revision 3 and zero runs.

### Resource counts

The following sequences are independent. Counts exclude fixture preparation,
the independent verification reader and the external contender. The port
column counts controller receive ports. The passive observer is measured on
a shared fake BLE backend in `runtime_recovery_test.dart`.

| Sequence and checkpoint | Controllers created | Live Workers | App owners | Ports | Active passive observers | New work |
| --- | ---: | ---: | --- | ---: | ---: | --- |
| R08 after exit | 1 | 0 | unknown | 0 | unknown | 0 replacements |
| E07 exit before report | 1 | 0 | unknown | 1 | unknown | 0 replacements |
| E07 complete before click | 1 | 0 | 0 by controlled report | 0 | 0 after retirement | 0 replacements |
| Real draft after click | 2 | 1 | 1 | 3 | unknown | 1 reopen, 0 saves |
| Real draft after explicit Save and second recovery | 3 | 1 | 1 | 3 on the ready path | unknown | 1 user save, 1 reopen |
| Retry fixture after first recovery | 2 | 1 | 1 | 3 on the ready path | 1 | 9 reads or candidate restores |
| Four failed requests after separate Check | 3 through 6 | 0 after each retirement | 0 after each retirement | 0 | 0 after retirement | 0 automatic retries |
| Two more explicit successful requests | 7 then 8 | 1 | 1 | 3 | 1 | 0 additional peers |
| Retry fixture after final Quit | 8 | 0 | 0 | 0 | 0 | 1 exit report total |

In the retry fixture the app creates eight controllers, seven Workers and
five successful Core opens, including the initial open and the failed read.
The peak live Worker and app owner counts are one by the enforced retirement
barrier. Before each creation the predecessor is replaceable with zero ports.
The passive listener starts and cancels eight times, peaks at one and makes
zero native calls. Bridge ports return to zero. Individual widget subscription
totals and transient bridge peaks are unknown. Rebinding is checked by
single-action behavior and disposal, without a global subscription counter.

The first replacement receives exactly one offline summary, draft list,
profile list, settings read, connection list, History query, maintenance
status, last-used read and candidate restore. No enumeration, device start,
business mutation or diagnostic registration appears. History stays empty.
The saved TCP choice is pending with no target. Neither recovery nor a fresh
confirmation creates a peer. Only the subsequent Check creates one owned
loopback peer, which observes two initialization messages and EOF. There
are zero additional peers across the remaining attempts. Recovery issues
zero protocol or datagram requests. Independent low-level DNS, connection
factory, byte-write and radio counts are unknown.

The wired restriction survives a legitimate competing Core owner, spawn
rejection, a moved database (no replacement file created), and a forced
first offline read error after open. Each consumes one explicit request.
Removing the contender has no effect until another request. The next two
successful generations retain the restriction and pending choice. A separate
offline draft save succeeds. Two final Quit requests produce one report.

## Writes and History

`recovered_draft_test.dart` uses controlled repositories for cross-page
identity, conflicts, absent rows, missing create IDs, review failures and
explicit resolutions. A matching title or body cannot identify a new row.
`recovered_forms_test.dart` uses eleven real storage cases. The isolate
intercepts a request before dispatch in the no-commit case and suppresses
post-dispatch replies for the other cases. The checks cover preset changes,
defaults, settings restoration, conflicts, connection edits and confirmation.
A restored last-used reference grants no session authority. Submitted copies
and local edits stay in memory. A match establishes the current value only.

`recovered_history_test.dart` seeds four real rows and closes the fixture
owner normally. A controlled source supplies five missing receipts covering
registration, logical result, cleanup, maintenance and deletion. Two real
Worker opens independently exercise Core recovery and retention. Both
query all four rows and preserve full IDs, result facts and timestamps.
The table abbreviates the 32-digit fixture IDs to their final digit.

| ID | Before open | First open | Second open |
| --- | --- | --- | --- |
| 1 | prepared | recoveredArchived, interrupted, both scopes unconfirmedAfterExit | Same recovery time and reason |
| 2 | settled, canceled, one Core cleanup failure, host pending | recoveredArchived, cleanupUnconfirmed, canceled and Core failure retained, host unconfirmedAfterExit | Same recovery time and reason |
| 3 | settled, terminal cleanup | Still settled, no recovery time | Unchanged |
| 4 | previously archived | Original recovery time retained | Unchanged |
| 5 | absent | Missing, deletion unproven | Still absent |

The first open changes two rows and adds none. The second archives zero.
The detail lookup uses the original ID outside the first page. The old
cursor is discarded and the unapplied filter text survives. Prior maintenance
warnings remain visible. The test makes no claim about physical cleanup or
remote delivery. The Core suite also covers batch interruption and retry.

## Separate output and command checks

Two additional cases in `runtime_recovery_test.dart` derive an inherited
handoff from controlled Prepare and Commit envelopes. Each uses real Workers
and a real summary query with a fake panel and gated file writer. After writer
admission, a terminal fault retires the Worker. While the writer is blocked,
recovery creates zero candidates and Quit is refused. Releasing it yields
one write, one publication, one cleanup and one replacement. Only the Commit
case inherits the ownership restriction. The ordinary BLE admission and
bridge suites separately check the unverified command path. No product proof
provider or hardware was used.

## Ordinary macOS build and desktop

Flutter 3.50.0 (ab2912035e), Dart 3.14.0 and
`/opt/homebrew/bin/python3` 3.15.3. The clean local-adhoc Release is
0.1.0-rc.1+10, schema 2, arm64 and x86_64. The previous macOS build output
was moved aside. `flutter build macos --release --no-pub` and
`codesign --verify --deep --strict --all-architectures` passed.

| Component | SHA-256 |
| --- | --- |
| Launcher | `4ed25c6752a35e9078025b751049e8c86287c154d4cf43e27371434b0ed2318a` |
| App.framework executable | `914623972b98e362990a78c91513c73aecabb2b38468819446cce332c2259196` |

The previous default SSH route failed. The operator reconnected the named
clean guest using its previously verified configuration. A dedicated test
key then supported fresh noninteractive connections and a verified UTM
suspend, resume and reconnect. Cold boot through a locked login was untested.
See [automatic startup](../macos-vm-gui-testing.md#automatic-start-and-reconnect).

On macOS 27.2.1 with SIP enabled, the existing signed executor drove the
ordinary app in an owned fixture. A temporary layout helper positioned the
owned window above the Dock. A failed focus guard stopped initial input until
reactivation and a fresh focus check. Device and Drafts screenshots showed
1100 × 850 and 800 × 600 content inside 1100 × 882 and 800 × 632 frames.
At the narrow size lower Device controls scroll and Drafts stacks the list
above the editor. Device defaults, invalid values and navigation were checked
without Refresh. Native Simplified Pinyin preedit and candidates were visible
in both draft fields. Navigation, Save and Quit respected composition.
Space committed input and the input source returned to ABC.

Command-S saved revision 1. Continue editing canceled a dirty Quit.
Undo and a later dirty Quit with Save produced revision 2. Read-only SQLite
verification found a healthy schema-2 store, one exact draft at revision 2
and zero runs. Reopening a closed copy verified revision 2 before Command-Q.
Both launches ended with owner released, Worker exited, zero pending requests
and receive ports, no reported error or warning, runner exit 0 and no active
runner lock. The VM was disconnected and suspended. Native testing covered
ordinary use. In-process faults and receipt ordering used the controlled tests.

## Validation and reruns

See [runtime testing](../testing.md#application-runtime-1d3). All Dart and
Flutter test groups used `--concurrency=1 -r expanded`. Flutter tests used
`--no-pub`. No test assertion or deadline was relaxed.

- Offline locked dependency resolution and both fatal-info analyzers passed.
  The Dart formatting check covered 33 changed files.
- The initial Flutter focus run had 770 passes and one duplicate exit report
  failure. Caching the accepted Quit fixed the duplicate. The R08 test now
  waits for the shared close outcome before teardown. A narrow-window check
  also prompted moving the pending status above the blockers. The affected
  group passed 73 tests on rerun. The final expanded focus run passed
  all 774 tests, including the additional output cases.
- Full App suite passed 1,173 with one skipped external interop fixture.
  The two additional export cases passed afterward alongside the retry test.
- Core focus initially had three open failures and stalled during a close
  check while process tests were active. The cause was undetermined.
  The isolated rerun passed 33. Full Link passed 423 and Core passed 426.
  CLI initially passed 339 with a 30-second competitor timeout and a late
  exit-code mismatch. The same serial command in isolation passed all 340.
- The shell initially selected Python 3.9.6, which lacked APIs used by the
  checks. With the explicit 3.15.3 interpreter, all four TCP checker tests
  and all ten process suites passed (runtime, draft, profile, history, device,
  TCP, diagnostics, BLE scan, bridge and recorded). The VM tooling passed
  15 checks including native host refusal, plus four collection tests.

## Review follow-up

Three regressions were reproduced before the fixes. A failed publication or
staging cleanup warning disappeared after replacement. A lost TCP confirmation
left a present-tense message after a later confirmation changed the pointer.
A failed page read disabled Retry while checking an uncertain create.

The gated output cases now verify the settled result remains available to
History while the new coordinator has no active job. The pointer test drops
the original request before commit, reopens real storage, confirms a new
choice and checks the earlier observation's generation and request. The
widget test injects an uncertain editor state and one failed page read.
Retry and Previous work with the edit intact and Save still blocked.

The focused serial Flutter run passed all 189 tests across runtime recovery,
forms, connection actions, saved connections, export, History, recovered
History, device Quit, draft Worker and runtime shutdown. Flutter analysis
with fatal infos passed. The full suite and VM results above predate these
review fixes.

### Failed verification and maintenance warnings

Before the second review fixes, two transient ID lookup failures incorrectly
allowed publication and a separate failed candidate lost its maintenance
warning. Three regression cases reproduced those failures.

For both a preset and a saved connection, the Worker committed an update in
an isolated store and the test withheld its reply. The first replacement
received a controlled storage read error on the ID lookup. It retired with
zero ports and preserved the original documents. After another edit and
a second explicit request, the replacement verified the submitted baseline
and original request identity. The later edit retained its trailing spaces
and remained dirty. A confirmed missing record still follows review.

The exclusive retry test used a real Core owner with a controlled maintenance
report before the first offline read failed. The report represented one
failure with two committed deletions. The fixture did not delete real rows.
The next two successful generations each retained one prior warning for
that failed generation, with the original error and deletion count. Their
own unacknowledged failure counts remained zero.

The three targeted cases passed after the fixes. The expanded serial run
passed all 284 tests in 13 files, including the previous review group plus
profiles, History Worker and connection session tests. Flutter analysis with
fatal infos passed. This follow-up did not repeat the full matrix or VM run.

### Returning to a recovered draft and dismissing the export panel

Three widget cases in `recovery_navigation_test.dart` reproduced the
third review findings. Before the fix, returning from Device or Diagnostics
prompted for a hidden draft before showing its review controls. A separate
test delivered the matching panel dismissal after all retirement events
and found the recovery button still disabled.

The navigation cases use real Workers and isolated Core storage. Between
retirement and the next click, a separate owner updates the selected draft
from revision 1 to 2 or deletes it, then closes. At 1100 × 850 and 800 × 600,
respectively, returning to Drafts preserves the original text. The user can
open and cancel the stored revision or new copy dialog. Save remains blocked
and leaving Drafts still requires a decision.

The History case injects `nativeSheetChanged` through the desktop dispatcher.
An older dismissal leaves the button disabled. The matching dismissal
enables it after retirement without creating a Worker. One click creates
one replacement. The native panel itself is outside this widget test.

The first failing test stalled in teardown and was interrupted. Shutdown
now runs while the widget test can still process isolate events. All three
cases failed as expected before the product fixes. The final serial Flutter
run passed 314 tests across 15 files. Fatal-info analysis passed. This review
follow-up did not repeat the VM run or full test matrix.

### Hidden documents at Quit and conflicts behind Offline preview

Four widget cases reproduced the fourth review findings. Two native Quit
requests through the desktop dispatcher reached shutdown without a decision
on the preserved draft. Two other cases returned to preview with no visible
review action. The tests used real Workers and isolated Core storage. A
separate owner changed or removed records between retirement and recovery.

- Enter Profiles and settings after recovery on Device or Diagnostics.
  With a changed draft, save the visible settings first. With a deleted
  draft, leave the visible editor clean. Both paths prompt for the hidden
  draft. Continue editing cancels Quit, restores admission and retains the
  original text. The settings change stays committed. The test waits for
  the dialog to close and the canceled Quit refresh to finish before
  navigating to Drafts and exercising the review controls.
- Recover from Offline preview after deleting the selected preset or
  changing the settings history limit from 1000 to 700. The relevant
  editor shows Review stored data. Cancel retains the unresolved state.
  Explicitly discarding local edits adopts the changed settings or clears
  the missing preset. The preview input retains its trailing spaces.
- Two controller tests prepare dirty draft and settings editors together.
  Both prompt orders use separate Save permissions. Concurrent Quit calls
  share one attempt. A separate Core reader verifies one saved draft and
  the new settings value after shutdown.

All 410 tests across 19 files passed with serial Flutter execution. Fatal-info
analysis passed. These checks used the actual Flutter pages with controlled
host callbacks. The VM and full test matrix were not rerun for this follow-up.

### Discard before recovery

Two draft tests and three real storage tests reproduced the same problem.
After a lost reply, Discard restored the previous values locally. Recovery
then treated those values as new edits against the verified submission.
The form cases cover saving a preset, saving settings and restoring defaults.

A Flutter widget test holds the Worker reply after a draft update commits,
then leaves Drafts for Device, chooses Discard and recovers. Quit completes
without another edit decision. An independent Core reader sees the submitted
body at revision 2. The companion case retains a newer edit and saves it at
revision 3. Controller tests also cover retrying a failed read and typing
the original value again after Discard, before publication.

All 416 tests across 19 files passed in a serial Flutter run. Flutter
analysis with fatal infos passed. The full suite and macOS VM checks
predate this follow-up.

### Consecutive missing replies and connection warnings

Three regression cases failed before the fixes in the sixth review.
The tests use isolated Core storage and suppress Worker replies after commit.

- Save a preset or settings, recover the matching values, then lose the
  reply to Delete or Restore defaults. Choose Discard before recovering
  again. The review identifies the second runtime. The deleted preset is
  absent and its default reference is cleared. Restored settings show no
  default and a history limit of 1000 without another edit decision.
- Create a TCP connection and choose Discard to leave Device after losing
  the reply. The recovered navigation coordinator allows departure from
  Drafts without repeating the warning. Both saved rows remain available
  for inspection. The missing ID still blocks writes. The companion case
  with the form open still requires a departure decision.

All 296 tests across 12 files passed in a serial Flutter run, including
the 20 recovered form cases. Flutter analysis with fatal infos passed.
The full suite and macOS VM checks predate these fixes.

### Restore without Discard and read-only preset inspection

Before the fixes, the real Worker test read a stored limit of 1000 but
displayed 700 after a lost Restore reply. The widget test could not open
either of two saved ping presets named Radio.

- Recover directly from Restore without choosing Discard. Verified defaults
  clear the default preset and show 1000 without a Quit decision. An edit
  made before publication, even back to 700, remains unsaved. Separate
  controller cases check an incomplete input present before Restore with
  both changed and unchanged storage.
- Inspect both same-name rows after a lost create. Check each ID, hint and
  response timeout, close the dialog and verify the newer local edit,
  unresolved outcome and blocked Save. Inspection uses the loaded catalog
  and never selects a new editing baseline.
- Reviewed the Flutter list and dialog at 800 × 600 with a local test font.
  Both rows fit in the inspection list. The dialog keeps Close visible.

All 180 tests across 10 files passed in a serial Flutter run. Flutter
analysis with fatal infos passed. The full suite and macOS VM checks
predate this follow-up.

### First launch after rejected Worker creation

Two tests in `runtime_recovery_test.dart` exercise the normal launch's
`RuntimeRecoveryFactory` with isolated directories, a passive BLE backend
and a rejected initial spawn. Before the fix, the empty-directory case
returned `spawnFailed` again before it could launch a replacement.

- Start without a data directory. After retirement confirms no Worker was
  created, explicitly recover. A real Worker opens the first database and
  reports its identity. Retire that Worker, move the database aside and
  retry. The open fails without creating a replacement file.
- Start with a database created by Core. Move it aside after the rejected
  spawn, before any Worker can report its identity. Two recovery attempts
  fail and the database path stays empty.

All 123 tests across 10 files passed in a serial Flutter run. Flutter
analysis with fatal infos passed. The full suite and macOS VM checks
predate this follow-up.

### Database substitution and interrupted conflict review

Before these fixes the rejected-spawn test accepted a byte-for-byte copy
of the original database. Two editor tests displayed 700 after a second
recovery instead of the verified limits of 357 and 1000.

- Observe the original directory and file identities before Worker creation.
  Exercise missing files, a copy, an empty substitute and the original file
  in a different directory across successive retries. The copy stays
  unchanged and the empty file stays empty. Restoring both original objects
  permits recovery. A Core ownership test also checks the observed identity
  against an open handle and exercises rejection under the ownership lock.
- Lose a Save reply and choose Discard, or lose a Restore defaults reply.
  Read a conflicting limit of 800 before another fault interrupts review.
  The next recovery adopts the verified submission without a Quit prompt.
  Editing the form and returning it to 700 before publication retains that
  intentional edit.

All 169 Flutter tests across 10 files and 59 Core tests across ownership,
preflight and database passed serially. Core analysis and Flutter analysis
with fatal infos passed. The first Core build hook failed to link System
using Homebrew LLVM. Selecting Xcode Clang via the test process PATH
resolved it. The full suite and macOS VM checks predate these fixes.

### Initial Worker storage fault

The Flutter widget test in `runtime_recovery_test.dart` opens an isolated
Core database and places a directory at its journal path to make preflight
fail. Before the fix, the Worker reported `storage_open_failed` but the
controller had no retirement fault. No shutdown or recovery followed.

The test now checks the original code in the window, Worker exit and zero
open ports before clicking **Recover runtime**. The first retry encounters
the same obstruction and retires with the same error. After removing the
fixture, the second click opens the original database and shows **Storage
ready**. The test uses the production recovery factory and a passive BLE
backend. The scan test checks that a temporary quarantine leaves the
retirement fault unset until matching release evidence restores readiness.

The first regression run exposed a loss of the Worker's explicit no-owner
observation for corrupt and unsupported databases. The controller now
preserves that fact while still requiring shutdown proof. After changing
the test listener to avoid a cleanup stall, the focused test and all 265
tests across 16 files passed. Flutter analysis with fatal infos passed.
The full suite and macOS VM checks predate this follow-up.

### First launch with a failed preflight

The initial Worker test now runs with both an existing database and an
empty directory. Before the fix, the empty case reached the first retry
but the factory rejected the absent database before starting a Worker.

Core records absence under the directory lock. It clears that observation
before invoking the executor factory and withholds it if cleanup is
unconfirmed. The recovery factory can retain an existing first-launch
permission on this evidence. It cannot grant that permission to a previously
opened store.

- Leave the invalid journal directory in place through one explicit retry.
  Both Workers report the original storage error and retire. The empty
  directory still has no database. Remove the obstruction and retry again.
  The empty case creates the first database and the seeded case retains
  its original identity. Both show **Storage ready**.
- Core tests distinguish preflight failures on a new and an existing store.
  A failed executor factory and a failure after the first SQL CREATE both
  withhold the pre-creation observation.

All 125 Flutter tests across 10 files and 61 Core tests across preflight,
database and ownership passed serially. Both static analyses passed.
The full suite and macOS VM checks predate this follow-up.

### Interrupted first creation and file substitution

Before the fix, two Flutter cases accepted a zero-byte substitute and an
unrelated valid database after a simulated first-open failure. The Worker
fixture uses an isolated Core store, closes it and reports a failed open
instead of returning the handle. Four cases now exercise those substitutes
with and without an identity in the failure report.

- Two successive recovery attempts reject each substitute and leave its
  bytes unchanged. Restoring the original nonempty file permits recovery
  only with the original identity. Without that identity, recovery stops
  before another Worker starts.
- The Core database test injects an error after the first real SQL CREATE.
  It checks the failed-open identity against the original file and verifies
  that an empty substitute remains empty. The transaction rollback and
  normal reopen checks still run.
- Core rechecks the empty-path requirement under the directory lock for
  first-creation retries. A newly present database fails that check before
  SQLite opens it. An executor failure that leaves no file reports no
  identity.

All 129 Flutter tests across 10 files and 62 Core tests across preflight,
database and ownership passed serially. Both static analyses passed.
The full suite and macOS VM checks predate this follow-up.

### Directory replacement before first creation

Before the fix, two Flutter regression cases created a database in a
replacement directory after a rejected spawn or a Worker preflight error.
Both now reject the replacement without writing any files, reject a missing
directory without recreating it and succeed after the original returns.

Core preflight reports the original directory identity on a confirmed
failure before first creation. A separate Core test retargets a symbolic
link and verifies the new target stays empty. Removing the link also blocks
creation. Restoring it permits setup in the original directory.

All 131 Flutter tests across 10 files and 63 Core tests across preflight,
database and ownership passed serially. Both static analyses passed.
The full suite and macOS VM checks predate this follow-up.

### Directory contention on launch and during first creation

Two widget cases reproduced the failures before the fix. At launch the
busy Worker reported no retirement fault. After a rejected spawn and a
busy retry, the next attempt reported a spawn failure even when the lock
was free.

The regression cases hold the real directory lock in a temporary directory.
They exercise initial contention with and without a database, and a rejected
initial spawn followed by contention. They check the visible **Directory in
use** status, Worker exit, explicit retry while busy and successful recovery
after release. The seeded case compares the reopened store identity.
Core also checks that a competing open through an alias reports the same
directory identity before it reaches SQLite.

All 134 Flutter tests across 10 files and 63 Core tests across preflight,
database and ownership passed serially. After a lint-only update to test
cleanup, the 16 runtime recovery tests passed again. Both static analyses
passed. The full suite and macOS VM checks predate this follow-up.

### First launch when the ownership file cannot open

Before the fix, two new widget cases failed because the Worker did not
report that database creation had never started. One placed a directory at
the lock path. The other removed write access to a temporary directory.
Both now retry while blocked, confirm no database appeared, correct the
obstruction and reach **Storage ready** through explicit recovery. The
permission case ran as a non-root user and skips under root.

A Core regression verifies that a failed lock open releases its reservation,
rejects a replacement directory without writing to it and succeeds when the
original returns. All 136 Flutter tests across 10 files and 64 Core tests
across preflight, database and ownership passed. After removing a redundant
null check, four targeted Core tests passed again. Both static analyses
passed. The full suite and macOS VM checks predate this follow-up.

### Storage reports after a startup timeout

Three regression cases failed before the fix. Two explicit retries stopped
before spawn and History lost a warning from a replacement Worker.

- A controlled Worker delays the open result until the host reports a
  timeout. One case triggers a real journal preflight failure. Another
  simulates an interrupted first open after creating and closing a real
  store. Both preserve the timeout and recover after release. The latter
  verifies the reopened file identity.
- A replacement opens a seeded store after both startup and shutdown
  deadlines. Its storage fixture reports a maintenance failure only at
  close. The final release report preserves the warning and the count of
  three committed deletions under the failed generation. The next runtime
  has no current warning.

All 154 Flutter tests across 13 runtime, recovery, desktop and History
test files passed serially. Flutter analysis passed with fatal infos.
The full suite and macOS VM checks predate this follow-up.

### Reused inodes and VM readiness deadlines

In an isolated Linux x86-64 container, five successive nonempty SQLite
files created at the same path after unlink had the same device and inode.
All five had distinct birth timestamps. A Python 3.13 container probe read
those fields through libc and compared device and inode with stat. Compile
checks verified the field offsets against Linux and Darwin system headers.
The Dart tests ran on macOS arm64. The Core regression checks an ordinary
write and close, unlink and recreation, and a simulated inode collision
using the new allocation with the old birth metadata. It verifies that a
rejected reopen leaves replacement bytes unchanged.

The VM checks used /opt/homebrew/bin/python3 (3.15.3). Both timeout tests
failed before the fix. All 18 tooling checks passed with the native guards
built in a temporary directory, including delayed readiness, deadline
exhaustion and refusal of a failed guest guard after a timeout. The existing
clean guest started from stopped, passed key-based up and check with an
unlocked console, then disconnected and reached paused. No product job or
guest input was issued.

All 65 Core storage tests and 139 Flutter tests across 10 files passed.
After consolidating timestamp decoding and handling zero timestamps,
eight targeted Core tests passed again. Both static analyses passed.
Full product GUI and hardware checks were outside this follow-up.

## Final pre-PR validation

The final source was checked against master at `449a702` on macOS arm64.
The bundled Dart SDK was 3.14.0. Project Python checks used
`/opt/homebrew/bin/python3` 3.15.3.

- `flutter pub get --offline --enforce-lockfile`, `dart analyze --fatal-infos`
  and `flutter analyze --no-pub --fatal-infos` at the root and in the App
  passed. The formatting check covered all 42 changed Dart files.
- Serial expanded tests passed for Core (433), Link (423), CLI (340)
  and App (1,221). The App skipped one external interoperability case
  because `INTEROP_DIR` and `INTEROP_EXPECTED` were unset. The focused
  ownership and recording group passed 36 tests. The focused Flutter
  group including the new recovery files passed 820 tests.
- All four TCP checker unit tests and all ten App process checks passed.
  The first TCP and recorded BLE invocations stopped during argument
  parsing. The reruns supplied the required evidence root for TCP and
  the Flutter executable for recorded BLE. No test deadline changed.
- The previous macOS build output was moved aside before running
  `flutter build macos --release --no-pub`. The ad hoc universal app
  passed `codesign --verify --deep --strict --all-architectures` on the
  host and guest. Launcher SHA-256 was
  `54eb8e4eab5c1ae4873aa837f12138db90afad255f1bf07805cf3413aa75f446`.
  App.framework executable SHA-256 was
  `376d715a9373891accbd7a9bf45b59fc0efc293b96a11e934d72823d2939cb68`.

The configured macOS 27.2.1 guest resumed without a password prompt.
The existing executor used a temporary window placement action in the
guest driver. Device and Drafts were inspected at 1100 × 850 and 800 × 600
content sizes. Tab reached the next device field and scrolling exposed
saved connections. With native Simplified Pinyin active in the draft body,
Save, navigation and Quit preserved composition. After reviewing the
candidate and native focus, Space committed the text and ABC was restored.
Command-S saved the draft. A dirty Quit followed by Continue editing,
Undo, another edit and Quit with Save produced revision 2.

A read-only check after exit confirmed schema 2, a successful quick check,
one exact draft at revision 2 and zero runs. A second launch opened a closed
copy, displayed the same revision and matched the focused body. Command-Q
closed it. Both sessions reported release and Worker exit, no errors or
maintenance failures, zero pending requests and zero receive ports. The
runner exited with code 0, cleared its lock and the guest was disconnected
and suspended. The ordinary app exercised offline UI. In-window failure
injection and late reports remained controlled tests.

## Handoff to 2E.9

Keep operation status, cancellation, Quit and History consistent across
replacements. Exercise additional native menu and sheet races with stale
dialogs, repeated operation numbers and delayed callbacks. Extend per-role
subscription counters and lower transport instrumentation. Keep separate
evidence for remote command exposure, local release and persistent outcomes.
A Worker lost before Shutdown, an unconfirmed close or a missing original
store can still prevent recovery. No lock probing or automatic business
retry is available. End-to-end physical BLE loss, real USB, RF, deployment,
packaging and release acceptance were outside this run.
