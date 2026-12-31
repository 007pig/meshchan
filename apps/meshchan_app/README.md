# Meshchan macOS host

This Flutter workspace member provides Drafts, Device, and Diagnostics navigation.
Draft editing, device checks, recorded diagnostics and persisted history are
connected through public core APIs. Normal launch creates one application runtime and one long-lived worker owning one
`CoreStorage`. It reads settings and one bounded draft page without device I/O.
Navigation, rebuilds, focus and minimization do not reopen storage or recover again.
The public core packages and CLI remain pure Dart. The application uses the same
root Pub lockfile; do not resolve a separate member lockfile.

The published Build 10 provides USB Companion access and comes from frozen
commit `c5cd5021da5e62c60127678b650d970721263296`. Its guide covers co-located
installation, normal macOS approvals, Quit, and backup. [Engineering guide](https://github.com/007pig/meshchan/releases/download/v0.1.0-rc.1/rc1-build10-engineering-guide.md) ·
[Download Build 10](https://github.com/007pig/meshchan/releases/tag/v0.1.0-rc.1)

Current source keeps `0.1.0-rc.1+10` and adds direct TCP to Device Check and
recorded Ping/Responder, along with explicit BLE discovery and selection.
[Phase 2B source delivery](../../docs/releases/phase-2b-delivery.md) ·
[BLE support by build](../../docs/releases/phase-2c-delivery.md)

The [release handoff](../../docs/releases/phase-1e11-release-materials.md#build-10-replacement-candidate)
identifies the frozen candidate and the scope of its VM acceptance.
See the [1E.12 validation record](../../docs/validation/phase-1e12-publication.md)
for Build 10 acceptance and public-download evidence.
The [Build 9 user guide](../../docs/releases/rc1-engineering-guide.md) and
[hardware record](../../docs/validation/phase-1e10-hardware-acceptance.md)
apply to the original Build 9 image. See the
[version input contract](../../docs/development.md#product-version-and-native-identity-1e2)
for the source build identity.
The historical complete `0.1.0-beta.1+5` Release has
[local finite beta acceptance with documented limits](../../docs/validation/phase-1d11-rf-matrix-completion.md).
Real USB/RF, physical fault/recovery, Cancel and active Quit were tested on the
host; remaining hardware-free UI/export ran in the existing macOS VM using the
same inventoried app. Follow `AGENTS.md`: VM first for UI without real USB,
host Computer Use only for real USB/serial steps. Intermittent initialization
and the retained input/timing limitations are not hidden by that acceptance.

## Runtime startup and shutdown (1D.3)

Normal startup resolves Foundation's CLI compatibility target,
`~/Library/Application Support/meshchan`, in the main isolate. Override it only
at startup with `--data-dir=/absolute/path`. The override takes precedence and
avoids the directory-facts call. Empty/relative/NUL/dot-segment paths, duplicate
options, unknown options and conflicting modes fail pure validation before resource
startup. The three documented Cocoa options require unique `YES`/`NO` pairs.
There is no fallback directory, automatic repair, retry, restart or device selection.
Opening the default directory performs real core recovery/maintenance. Use owned
fixtures for development; do not open an existing user's database to test access.

`runtime/controller.dart` belongs to the application, not a page. Its typed
generation/request-ID bridge calls `runtime/worker.dart`; core handles and native
resources stay there. The status area remains visible across all three pages:
Opening, Storage ready, Directory in use, Stopping, Closing, Closed and controlled
faults. Initial query failure retains the already-open owner and its safe error.
Offline reads default to 20 drafts, allow 1..50 and return an explicit cursor;
separate pages are not one database snapshot. Text is copied into immutable local
DTOs and is never automatically logged or exported.

Window close, menu Quit, Command+Q and Flutter's cancellable exit callback share
`shutdown()`. After resource bootstrap, AppKit retains the original termination
request with `terminateLater` and receives a reply only after Dart's conclusion.
This also preserves logout/restart/shutdown requests instead of canceling them
and starting an unrelated app quit. Failed release replies false and keeps the
window available. Before the first rasterized frame, neither the worker nor the
finite probe can start: both wait for native bootstrap authorization. A system
termination before that grant can exit immediately without abandoning an owner.
The explicit startup-quit acceptance path waits for Dart's handler, saves stop
intent and opens the resource-free barrier without starting a worker.
Shutdown pauses admission, applies stop, drains accepted work and recording
settlement, waits for requested maintenance, closes core once, then reports
release, receives an acknowledgement and ends the worker. Main permits exit only
after both release and `onExit`. Concurrent/repeated calls share one close process
and its current cached outcome. An earlier unknown outcome remains immutable;
late confirmed release plus actual exit automatically dispose client ports and
let later quit requests observe a verified outcome without another close request.
Widget dispose only removes UI observers. Save/maintenance errors do not invent a live connection;
unknown cleanup/close or worker loss remains a visible fault and vetoes quit.
Forced termination/crashes cannot guarantee saves or cleanup.

One device gate covers USB Refresh and both USB and TCP operations. The worker
creates each transport and session. The device gate acquires synchronously
before parameter reads. Cancellation and logical completion leave it held.
Final core/host/aggregate cleanup must all be `succeeded`/`notRequired`, and
adapter observation must be sound, before release.
`done` repairs missed broadcast events; final core unpin/drain still belongs to
`CoreStorage.close()`. Pending cleanup holds the gate. Failed or unknown
release keeps it quarantined.
The 1D.3 checkpoint exposed no product start-record or metadata button;
1D.6 adds the explicit metadata and finite-check flow described below. Test-only
worker entries construct fake transports inside the worker and use the same
dispatcher, gate, adapter and shutdown implementation.

Request deadlines mean **result unknown**. They finish pending client requests,
pause new work and never resend, kill, reopen, replace the worker or infer release.
The first shutdown exchange remains available to an existing worker after such a
fault. It gets its own bounded observation; an earlier request/startup deadline
does not settle that new observation. If Hello is late, the same shutdown ID and
intent are retained until its port arrives, even after the shutdown observation
itself expires. Only one shutdown envelope is sent, and ordinary requests remain
faulted while actual drain/close continues.
Late responses cannot finish a request twice or replace newer query/runtime facts.
Open `cleanupUnconfirmed` and close `closeUnconfirmed` keep unknown ownership.
Rejected isolate creation is resource-free: no worker or `onExit` is invented,
the owner remains none, client ports close, and normal quit is permitted. A worker
that was successfully created and later crashes still requires release proof.
The whole directory remains exclusive, including CLI reads while the GUI owns it.

### Worker loss and retirement (2E.7)

Keep a copy of unsaved text when the runtime reports a fault. A missing
Save response leaves the submitted version unresolved even if you have
since edited the document. The last visible query and device results may
be stale. The status area reports missing confirmations and pending writes.
Do not delete the lock file. See [manual runtime recovery](#manual-runtime-recovery-2e8).

The application retains one [controller](lib/runtime/controller.dart)
across navigation. A terminal fault fences ordinary work, retires retry
consent and BLE preparation, and settles callers once. A host observation
failure initiates stop and native retirement. A request deadline leaves the
first formal shutdown available with its own deadline. A pending spawn
requires a definitive result even if the caller has already timed out.
An unexpected exit without a sent Shutdown leaves ownership unknown.
No other directory is opened.

Read [RuntimeRetirement](lib/runtime/retirement.dart) from
`controller.retirement` after the last notification or port closure.

- `canReplace` covers local settlement for one generation. Check
  `blockers` for pending creation, Worker exit, storage, device, Bluetooth
  and client cleanup. A free gate still requires clear Check and diagnostic
  cleanup holds. A closed status event alone cannot establish release.
  Normal Quit also requires the editor decision and output drain.
- `pendingWrites` lists identities for later verification, including
  recording registration and the two saves. Intermediate cleanup saves
  leave the final save pending. A maintenance action stays pending after
  acceptance until its matching terminal observation. Use the write kind
  with the operation ID because different actions can share an ID.
  Even when `writersSettled` is true, a missing reply or an observation
  failure may hide a commit. Never replay these requests.
- Carry `commands` into `inheritedCommands` for any future generation.
  The [command handoff](lib/runtime/command_handoff.dart) conservatively
  restricts all potentially shared command and reply paths after a wired
  start or BLE Commit was sent. Even a rejected or successful start can
  leave that cross-generation restriction. Renaming, rescanning, waiting
  and closing storage provide no remote proof. Same-generation Check,
  manual recovery and target switch rules continue to apply.

See the [retirement validation record](../../docs/validation/phase-2e7-worker-retirement.md).

### Manual runtime recovery (2E.8)

After a terminal controller or Worker fault, keep a copy of your text. Meshchan requests
shutdown of the failed Worker while keeping the window and editors open.
**Release unconfirmed** lists outstanding resources. An unexpected exit before
the shutdown request leaves no matching receipt. Recovery can remain disabled
indefinitely, even with no open communication ports.

Finish composing text and choose **Recover runtime** once local release is
confirmed. Waiting, navigating and refocusing never start a replacement.
The app drains accepted exports, reopens the original store exclusively and
rereads offline data. If you request Quit during recovery, wait for the
attempt to finish and request Quit again.

If you see **Directory in use** at launch or during recovery, close the
other app or CLI using that directory. Once **Recover runtime** is enabled,
choose it to retry. You can retry even if setup had not yet created a
database. If a database appears while you wait, recovery leaves it alone
when it cannot verify that it is the original.

If the Worker starts but cannot open storage, the window keeps the original
error code visible while the Worker shuts down. After correcting the cause,
choose **Recover runtime** when release is confirmed. A temporary Bluetooth
scan cleanup warning can clear in place when the scan releases its resources.

On first launch, **Recover runtime** can finish setup in the original
directory if the Worker never started or Core confirmed that storage
checks failed before database creation began. For example, if Meshchan
could not create its lock file because the directory was read-only, restore
write access and retry. Leave any existing lock file in place.

Once Meshchan has seen the directory, recovery requires that same directory
even if it was empty.
A replacement directory or a link pointing elsewhere will block setup.
If a database was already present, recovery also checks its file identity,
even if the first Worker never started.
The identity check includes filesystem creation time so that deleting a
database and reusing its inode with a different creation time blocks recovery.
If the filesystem cannot supply creation metadata, a normal launch remains
available but recovery cannot verify that store.
Return the original directory and file to their original location before
retrying.

If setup fails after database creation starts, recovery requires the
original file identity recorded before Core released the directory lock.
When that identity is unavailable or the file is empty, the in-app retry
stops without initializing another database.

A startup timeout stays visible even if the Worker later reports how far
it got. Once release is confirmed, **Recover runtime** uses that report
to check the original directory or database. A late report never starts
a retry automatically.

If a preset or saved connection cannot be read by ID, the attempt stops
and your form stays open. After release is confirmed, choose **Recover
runtime** again to retry the read. A confirmed missing record still goes
through review. History keeps unacknowledged maintenance warnings from
failed attempts under their original runtime numbers, including warnings
that first arrive when a Worker finishes closing. Acknowledgment only
affects the current runtime.

If a draft changed or disappeared while you were on Device or Diagnostics,
return to **Drafts** to review it. The original text stays available until
you resolve the conflict or explicitly discard it. If an export panel is
closing, the recovery button checks availability again when it closes.

Quit checks unresolved edits even on other pages. After handling a visible
edit, you may see a separate prompt for a hidden draft. Choose **Continue
editing** to cancel Quit, then open **Drafts** to review the text. An earlier
Save remains committed. If recovery detects a preset or settings conflict
while you are in **Offline preview**, it opens the affected editor so you
can choose **Review stored data**. The preview retains your input.

If you choose **Discard** after a lost reply, the editor may temporarily
show the previous draft, preset or settings. When recovery verifies the
submitted values, it loads them without prompting you to save the previous
values on Quit. Any edits you make after Discard take precedence. If another
runtime fault interrupts conflict review, the next recovery still honors
your earlier Discard or Restore defaults decision unless you edited the form.

A matching stored revision can establish a new draft baseline while later
edits stay unsaved. Inspect a conflict before choosing **Reload** or **Keep
local edits**. For presets, settings and connections choose **Review stored
data**. Check the list before allowing a new copy when a create returned no
ID. For presets, select a row marked **Inspect** to compare its ID, port
hint and parameters without replacing your local edits. A match describes
current storage and cannot prove which transaction committed.

If **Restore defaults** loses its reply, recovery loads the verified defaults
unless you edited the settings after requesting the restore. If storage
still shows the previous non-default settings, your form stays intact.
History separates missing receipts from interrupted runs archived by Core.
Recovery never repeats a business write.

History keeps the last settled export result visible until the next export,
including publication failures and staging cleanup warnings. Last-used
connection reviews describe what was observed at recovery for the indicated
generation and request. A later confirmation can change the current choice.
If you choose **Discard** to leave Device after a connection save loses
its reply, you can return to Device after recovery without acknowledging
the same warning again. Open **Review stored data** to check the result.
While checking for a possible duplicate connection, you can retry a failed
list page without resolving the write or enabling Save.

You can edit, preview, review History and export offline. Recheck manual TCP
input or choose **Use this configuration** for a saved TCP candidate. Refresh
USB or scan Bluetooth and select a fresh row before device use. Earlier wired
starts or Bluetooth commits can leave all device commands blocked across
recoveries even after local cleanup. A new selection cannot clear that risk.
See the [recovery checks](../../docs/validation/phase-2e8-runtime-recovery.md).

## Isolated verification modes

Normal, 1D.2 probe, 1D.3 runtime verification and native XCTest host modes are
mutually exclusive. The scheme's TestAction sets
`MESHCHAN_TEST_HOST=disabled-owner-v1` without inheriting LaunchAction arguments.
Swift detects the test host and adds the isolated Dart mode **before creating the
Flutter engine**. Missing/invalid test configuration fails closed; neither XCTest
`setUp` nor a late Widget pump is responsible for isolation. Normal Run/Release
does not inherit this setting. Widget tests inject `AppRuntime` without resources.

`--meshchan-runtime=write|read --data-dir=/canonical/parent/meshchan-1d3-name`
uses the production entry, controller and long-lived worker. Write requires a new
fixture and commits fixed Unicode/emoji/mixed-line-ending text through the bridge.
Read requires the prior closed receipt and an existing regular, nonempty database;
these preflight checks precede receipt invalidation and worker creation, so an
empty/missing database is rejected without initializing a replacement. Both modes compare exact
ID/revision/timestamps/text, serve multiple correlated reads and confirm close/exit.
An incomplete receipt never authorizes another read. `--runtime-exit` requests
normal AppKit quit after the report; it does not call `exit()`. Inspect the JSON
`passed` field as well as process exit. `--meshchan-runtime=hold` requires an explicit
fixture path and shows the ordinary runtime UI until normal quit. It does not write
fixture data or enumerate devices. There is no arbitrary execution/transport hook.
`quit-starting` and `hold-startup` are explicit fixture-only acceptance modes: a
resource-free directory-resolution barrier holds startup until the ordinary quit
coordinator saves stop intent. The first requests AppKit quit immediately; the
second keeps the ordinary pages available for a bounded manual responsiveness
check. They do not fabricate an open handle or inject a transport. A never-spawned
worker is reported separately from an actual `onExit` observation.
`--meshchan-runtime=quit-ready --data-dir=/canonical/parent/meshchan-1d3-name`
requests native quit with a live, ready owner. It exercises AppKit's pending
termination reply and the same Dart drain/close/exit barrier, unlike write/read
whose verification report already includes close. The bounded macOS checker runs
both `quit-starting` and `quit-ready`; neither accepts `--runtime-exit`.

```bash
# Run sequentially, with an Apple-Clang-first command environment on this Mac.
python3 apps/meshchan_app/tool/check_runtime_process.py --dart "$(command -v dart)"
python3 apps/meshchan_app/tool/check_macos_runtime.py \
  --app apps/meshchan_app/build/macos/Build/Products/Release/Meshchan.app
```

On this Mac invoke `/opt/homebrew/bin/python3` (3.15.2), including when the
command PATH starts with `/usr/bin`. The process gate verifies independent-owner
contention, committed exact-text continuity and reopen. The macOS gate copies the
complete app outside checkout and runs from another cwd. Neither enumerates ports.
See the [1D.3 record](../../docs/validation/phase-1d3-runtime.md) for actual results,
source inputs, failures, signatures and evidence boundaries.

## Offline drafts (1D.4)

Launch the normal app with an explicitly owned `--data-dir` during development.
Drafts work without a device. New creates an empty local buffer; only Save or
Command+S creates a stored record. An all-empty draft is valid. Select a row by
ID to read its committed version, edit Title/Body, then explicitly save. Delete
asks for confirmation and removes the record only after a revision-checked commit.
A new local draft is discarded locally; it never sends a fake delete.

The list loads 20 records at a time (app bound 1–50). Refresh replaces the cursor
chain. Load more deduplicates IDs; separate pages are not one database snapshot.
The loaded count is not a total. Saving/deleting refreshes the first page without
replacing editor text. A refresh error is separate from a confirmed commit.

Save snapshots the current text and confirmed revision. You can keep typing
while it runs; newer text remains unsaved. Repeated Save coalesces with that one
write. A returned create ID becomes the target of subsequent updates. Exact text,
including empty strings, whitespace, title newlines, CR/LF/CRLF, emoji, combining
characters and U+FFFD, is preserved. Body UTF-8 bytes counts the current body,
without a radio packet cap. The persistence boundary rejects unpaired UTF-16.
While either field has valid noncollapsed composing text, Save asks you to finish
composition. Routine refresh/status/save results never reset controller values.
Default selection, clipboard and Undo/Redo remain Flutter text editing actions.
Undo history belongs to one document session: switching drafts, New, Discard and
confirmed Reload start fresh history. Ordinary saves preserve that history.

A conflict retains local text and the last confirmed revision. View stored version
reads for inspection only; the explicit Reload choice replaces local edits and
adopts that version. Continue editing never silently changes expectedRevision.
Missing records and controlled failures remain visible with the local buffer.
An unknown save/delete may already have committed: no automatic retry, content
matching, new owner, or reconciliation runs in that faulted session. Safe resource
release does not turn an unknown write into success. Use manual recovery to
inspect records in the next session without closing the window.

Switching drafts, New, leaving Drafts, window close and Command+Q protect local
edits with Save / Discard / Continue editing. Accepted writes settle before a
Discard; it cannot undo a commit. Unknown writes require an explicit warning
acknowledgment. A failed Save, unfinished composition or newer edit cancels
departure. Both exit sources share one application decision and final Save.
With active composition, departure is deferred before opening a dialog or pausing
admission; finish or cancel the candidate text, then try again. Outside mouse
clicks keep field focus until the action checks the current input. If a pending
write becomes unknown while the ordinary leave dialog is open, Discard shows a
second unknown-result warning and requires its explicit acknowledgment.
During quit, ordinary admission is paused; one document-scoped, single-use final
save can enter the same worker queue. Only an accepted departure initiates
irreversible runtime shutdown, then releases bootstrap, drains/closes and waits
for worker exit. Cancel resumes admission only after healthy worker confirmation.

Run the product process gate separately from the historical fixed-fixture probe:

```bash
python3 apps/meshchan_app/tool/check_draft_process.py --dart "$(command -v dart)"
```

This gate uses `fixtureWrites: false`, production CRUD, real SQLite, independent
owner/contender/reopen processes and a test-side production-dispatcher send boundary
that drops a committed create reply. It proves frozen retry and exactly one record
in a new process after safe close. It does not simulate a disk failure or RF.
See the [1D.4 record](../../docs/validation/phase-1d4-drafts.md) for actual evidence.

Actual Debug/Release editor, Pinyin/Command+S, dirty navigation/quit and relocated
Release product persistence were verified in the [GUI follow-up record](../../docs/validation/phase-1d4-drafts.md#november-13-gui-follow-up-after-ide-permission-restart).
For manual acceptance, foreground the exact bundle through LaunchServices with
an explicit owned directory and retain `open -W` until normal exit. Multiple
retained bundles share the Bundle ID; select by full path. A process existing in
the background is not evidence of an interactable window. Native UI automation
also needs an available trusted control surface and Flutter accessibility semantics;
verify that native input changed the product state and committed exact text.

## Build and run

Use the existing Flutter SDK (locally `/opt/homebrew/share/flutter`, 3.50.0 with
bundled Dart 3.14.0), with Apple Clang selected for native hooks:

```bash
export PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH"
# From the repository root:
flutter pub get --enforce-lockfile
flutter analyze --no-pub --fatal-infos
(cd apps/meshchan_app && flutter test --no-pub)
cd apps/meshchan_app
MESHCHAN_WORKSPACE="$PWD/macos/Runner.xcworkspace"
MESHCHAN_BUILD_ROOT="$(mktemp -d /private/tmp/meshchan-build.XXXXXX)"
flutter build macos --debug --no-pub --config-only
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$MESHCHAN_BUILD_ROOT/Derived" -parallel-testing-enabled NO build-for-testing
# Inspect TARGET_BUILD_DIR, TEST_HOST and the generated .xctestrun first.
# Confirm MESHCHAN_TEST_HOST=disabled-owner-v1 before engine bootstrap.
(cd "$MESHCHAN_BUILD_ROOT" && xcodebuild -workspace "$MESHCHAN_WORKSPACE" \
  -scheme Runner -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$MESHCHAN_BUILD_ROOT/Derived" -parallel-testing-enabled NO test-without-building)
flutter build macos --release --no-pub --config-only
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$MESHCHAN_BUILD_ROOT/Derived" -parallel-testing-enabled NO build
codesign --verify --deep --strict --all-architectures "$MESHCHAN_BUILD_ROOT/Derived/Build/Products/Release/Meshchan.app"
MESHCHAN_DEV_DIRECTORY="$(mktemp -d /private/tmp/meshchan-app.XXXXXX)"
open -n "$MESHCHAN_BUILD_ROOT/Derived/Build/Products/Release/Meshchan.app" \
  --args --data-dir="$MESHCHAN_DEV_DIRECTORY"
```

Only macOS platform files are generated. The minimum target is macOS 12.0.
The product is `Meshchan`, Bundle identifier `org.meshchan.meshchan`. The package
version is `0.1.0-rc.1+10`. Tracked `Configs/Version.xcconfig` supplies Apple's
numeric `0.1.0` / `10` and the full `MeshchanProductVersion`. The standard About
panel displays `0.1.0-rc.1` and build `10`. Native preflight rejects conflicting
Flutter inputs; actual plist and compiled runtime are checked separately.
The previous build 3 observed short version was `0.1.0.1`, build `3`; its Dart
build defines retained `0.1.0-beta.1` and `3`. Build 4 was independently observed
as short version `0.1.0.1`, build `4`, with Flutter definitions `0.1.0-beta.1` / `4`.
The fresh build 5 was independently checked as short version `0.1.0.1`, build
`5`, with Flutter definitions `0.1.0-beta.1` / `5`. Its
[GUI/delayed-OK continuation](../../docs/validation/phase-1d11-build5-gui-delay.md)
retains a successful finite Check and a subsequent recording initialization
failure; it does not establish reliable USB initialization or an RF round trip.
The [beta record](../../docs/validation/phase-1d11-hardware-beta.md) separates
candidate preparation from acceptance. Development signing is ad hoc, with no
Developer ID/notarization.

A local incremental Release build once failed the outer bundle's nested-code
seal while its individual frameworks still verified. Preserve a failing generated
`.app`, rebuild into a new bundle at the normal products path, and repeat the
signature check before using that artifact as evidence. The final fresh local
bundle and its relocated copy passed. Do not hand-edit or re-sign SDK/cache
libraries to hide a failure; see the platform record for the retained result.


## Explicit finite platform verification

The **same** normal app/entrypoint, in debug or release, accepts these developer
arguments. The runner explicitly forwards them to Dart. No assertion drives a
critical check. The options are absent during normal startup.

The Cocoa boolean option pairs `-NSDocumentRevisionsDebugMode`,
`-NSTreatUnknownArgumentsAsOpen`, and `-ApplePersistenceIgnoreState`, each with
`YES` or `NO`, are filtered before probe validation. These are supplied by
ordinary Xcode launches and the native test host.
Other unknown arguments and malformed or duplicate probe options still fail
before resource access. Native `RunnerTests` also execute in the renamed
`Meshchan.app` host and verify that it hosts a Flutter view controller.

- `--meshchan-probe=write`: require a new fixture, create one fixed Unicode/emoji/
  mixed-newline draft through public `CoreStorage`, await maintenance and actual
  close, reopen its existing database, compare exact persisted facts, then close.
- `--meshchan-probe=read`: require an existing nonempty database and this probe's
  completed receipt; compare the original ID, revision, text, byte length and
  timestamps from another application process. Never create a replacement file
  when the fixture/receipt is missing or incomplete.
- `--fixture=/absolute/canonical/parent/meshchan-1d2-unique-name`: dedicated fixture
  only. The parent must already exist and resolve without symbolic links. Write
  refuses existing destinations. Read refuses directory/database/receipt links.
- `--enumerate-serial`: optionally call public `SerialPorts.listPorts()` **once**
  on macOS after SQLite has closed successfully. Output only count/warning count.
  This reviews metadata, never selects/opens/checks a port, creates a transport,
  initializes a session, reads data, or sends commands/RF. Do not use this option
  in automated tests or CI. Existing platform guards remain unchanged.
- `--probe-exit`: emit a JSON result to stdout and exit `0` only after successful
  comparisons and confirmed closes; invalid arguments exit `64`, runtime failures
  exit `1`. Without it, the developer window displays the result and stays open.
  A failure/exit is not evidence of confirmed resource release.

For a hardware-free local release persistence check:

```bash
# From apps/meshchan_app, after building:
MESHCHAN_PROBE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/meshchan-probe.XXXXXX")"
MESHCHAN_PROBE_ROOT="$(cd "$MESHCHAN_PROBE_ROOT" && pwd -P)"
MESHCHAN_FIXTURE="$MESHCHAN_PROBE_ROOT/meshchan-1d2-sqlite"
MESHCHAN_APP="$PWD/build/macos/Build/Products/Release/Meshchan.app"
"$MESHCHAN_APP/Contents/MacOS/Meshchan" --meshchan-probe=write \
  --fixture="$MESHCHAN_FIXTURE" --probe-exit
"$MESHCHAN_APP/Contents/MacOS/Meshchan" --meshchan-probe=read \
  --fixture="$MESHCHAN_FIXTURE" --probe-exit
# Copy the entire app; run the new process from a different cwd.
ditto "$MESHCHAN_APP" "$MESHCHAN_PROBE_ROOT/Meshchan.app"
(cd "$MESHCHAN_PROBE_ROOT" && ./Meshchan.app/Contents/MacOS/Meshchan \
  --meshchan-probe=read --fixture="$MESHCHAN_FIXTURE" --probe-exit)
```

One temporary worker owns all SQLite/native resources for the entire fixed flow;
only sendable result maps cross isolates. Close and maintenance failures remain
in the result and prevent reopening. The receipt is marked `closed` only after
all successful closes. Read invalidates the previous receipt before opening and
restores it only after confirmed close. Failed fixtures are retained; the probe never
removes locks, force-unlocks, deletes directories, or touches a user database.
Reusing an explicit completed receipt is bounded fixture verification, not an
arbitrary database import or user-data recovery feature.

## Directory and Sandbox decision

The template enabled App Sandbox in both entitlement files. Its actual runtime
HOME/Application Support resolved into `~/Library/Containers/org.meshchan.meshchan/Data`;
an external fixture failed. This host deliberately omits App Sandbox in
Debug/Profile and Release to retain the adopted CLI directory target
`~/Library/Application Support/meshchan` and future direct POSIX serial access.
Debug/Profile retain the template JIT/network-server development entitlements;
Release has no requested entitlements. No USB entitlement is claimed sufficient.
This is a host architecture decision, not a system permission change. App Store
Sandbox/security-scoped authorization and public distribution require later
review. See the [contract update](../../docs/architecture/flutter-host.md#1d2-implementation-note).

A small runner method channel reports Foundation support/home paths, bundle
identity, and executable location. Normal runtime consumes its directory target;
the historical probe also reports those facts. Fixture access does not establish
existing user-library continuity. Runtime bootstrap, ownership and fault handling
are implemented in 1D.3; directory switching and persistent user-selected
authorization remain deferred. No directory plugin or CocoaPods dependency is needed.

See the [platform record](../../docs/validation/phase-1d2-platform.md) for actual
artifacts, commands, hashes, results and limits. The ordinary worker, typed bridge,
gate, adapter and basic quit barrier are 1D.3. Business pages remain 1D.4–1D.8;
full desktop quit interactions remain 1D.9.

## Profiles, settings, and offline preview (1D.5)

Open **Profiles and settings** beside the three main destinations. Profiles loads
20 records per page (app bounds 1–50) and uses core UpdatedCursor ordering; loaded
count is not a total or a shared cross-page snapshot. Select by full ID, including
duplicate names. New is local until Save preset or Command+S. All send, listen,
ping and respond fields are editable, including budgets, applicable channels,
route descriptor/path, data type/filter, endpoint labels, duration and limits.
Changing operation requires confirmation, retains name/hint/budgets and resets
operation fields. Required fields without core defaults start empty. Payload and
PING content belong only to an invocation. Port hints are optional reference text
and never select or authorize hardware. Name/hint text is preserved exactly.

Settings has exactly one global default profile ID and diagnostic history limit
(1–100000). Empty default ID clears the reference. The bounded list is a selector;
an existing default outside it remains represented by its ID. Save replaces both
fields. Restore defaults explicitly restores no default and 1000, without deleting
presets or drafts. Lower limits, including restoring 1000, may cause core to clean
eligible old history. Commit success and retained maintenance warnings are separate;
the host never acknowledges sticky warnings automatically. Deleting a profile
clears its matching default atomically through core, preserving the history limit.
Refresh failure cannot reverse a confirmed commit.

Offline preview uses saved presets, with an independently selected operation.
**Use settings default** sends null profile ID; it does not bypass the default.
An explicit ID goes directly to the resolver, without requiring a settings read.
Each Override checkbox controls presence independently from the raw input. Turning
it off makes that field absent. Route descriptor/path merge independently; empty
hex path explicitly clears it. Listen supports inherit, all types, and type zero.
Content supports Not provided, exact UTF-8 Text, or arbitrary Hex; empty Text/Hex
means explicitly zero bytes. Protocol integers accept decimal or 0x/0X hex;
budgets/durations/limits accept decimal integers. Hex bytes require even-length
ASCII hex with no prefix/separators. Invalid explicit input never becomes absent.

Click **Preview parameters** to call the public core resolver through the unique
worker. The result includes the actual profile ID and all effective fields;
content is shown only as a byte count. This is a local execution input, not a safe
history snapshot, and is never logged wholesale. Inputs or storage mutations
invalidate old results. Changing selection keeps explicit overrides, updates the
inherited display, and never changes operation. Preview does not save, read Draft
content, enumerate ports, acquire a device lease, connect, transmit, or record.

Profiles and Settings share one persistent editing session and the application's
Draft navigation/quit coordinator. Save snapshots A while continued typing B
remains dirty. Complete replacements have no revision or timestamp CAS. Both
normal exit entrances share one decision and shutdown. Paused ordinary requests
are rejected on host and worker; one final Save is scoped by decision, target,
session and ID, including a just-confirmed create ID. Delete/Restore/Preview do
not receive that permission. Unknown writes freeze retries and retain uncertainty
independently of later release; a late unknown requires another explicit warning.
Live composition defers Save, modal actions, navigation and quit before admission
changes. Session/type replacement resets EditableText Undo; ordinary saves keep
controllers, selection and history. Command+S has no save target in Preview.

The fixture-only process gate is:

```bash
python3 apps/meshchan_app/tool/check_profile_process.py --dart "$(command -v dart)"
```

See [the 1D.5 validation record](../../docs/validation/phase-1d5-profiles-settings.md)
for actual software/platform evidence and remaining acceptance limits.

## macOS GUI validation environment

For repeatable manual/native GUI acceptance, copy the complete app and create an
owned fixture under `/private/tmp`; use that external cwd and stdout/stderr paths
as well as explicit `--data-dir` on every launch. A checkout's `build/` path under
Documents is still protected Documents access and triggered repeated permission
prompts in 1D.5. The [developer setup and launch example](../../docs/development.md#reusable-macos-gui-fixture-and-input-setup)
avoids that test dependency without changing product defaults or security settings.

On the current test Mac Command+Space switches input sources; Control+Space
opens Raycast. The user also configured Caps Lock to switch Pinyin/ABC. The
reusable personal skill is `$macos-pinyin-input`. Verify actual keyboard-focus
ownership after switching, including launcher overlays.
Selecting the Pinyin input-source ID alone can still leave Latin input; verify
actual marked text and candidates, using the existing shortcut if needed. Restore
the user's latest intended mode and do not change keyboard preferences. See the
[testing preflight](../../docs/testing.md#native-gui-preflight-storage-location-and-pinyinabc).

## Saved connections (2D.5)

This feature is in current source. The public Build 10 predates it.
Back up the whole closed data directory before the first schema 2 open.
See the [upgrade and connection guide](../../docs/releases/phase-2d-delivery.md)
and [signed desktop results](../../docs/validation/phase-2d9-integration-regression.md).

On **Device**, choose **Manage connections** → **New connection**. Choose
USB, TCP or BLE, enter a name and the local details, then choose **Save
connection**. A BLE recognition hint is optional. To copy an existing manual
USB selection or valid TCP endpoint, choose **Save manual settings as new**.
Saving leaves a manual selection manual.

Choose **Open** on a saved row to replace the current choice with a pending
configuration. Confirm it for this session using the appropriate action.

- For TCP, choose **Use this configuration**. This records your choice
  locally. Reachability stays unknown until you run a device operation.
  Returning to manual TCP shows only what you typed in this session.
- For USB, choose **Refresh** and click the exact matching path. Choose
  again after every refresh, even if the same port is the only result.
  If the saved path is missing, **Use temporarily** selects just that
  alternate port as manual input. The saved path and launch reference
  stay unchanged. To replace the path, use **Edit** and **Save**, open
  the updated item if needed, refresh and click the new path.
- For BLE, the saved name and optional recognition hint are local reminders.
  Choose **Scan**. Wait for the scan to finish or choose **Stop scan** and
  wait for release. Click a device in the completed list, even if only one
  appeared. Device numbers distinguish rows within this scan only. Each
  admitted rescan clears the previous selection, including an empty rescan.
  Selection does not connect or verify the Companion command path. Without
  current evidence, both Check and recorded Start are refused. See the
  [saved BLE checks](../../docs/testing.md#saved-ble-selection-2d7).

Only **Check device**, **Check again** or **Start and record** requests a connection. Quit
and reopen to see the last explicitly confirmed configuration awaiting
confirmation again. **Use manual input** returns to temporary input without
changing that reference. **Edit** requires fresh confirmation when you save
changes to the current choice, even a rename. **Delete** clears any matching
choice and launch reference. An operation already underway keeps its original
target through cleanup.

## Operation status, cancellation and Quit (2E.9)

Device and Diagnostics follow the same request across page changes. Read the
runtime number together with the operation name and number. A retry belongs
to the original Check. Each admitted attempt has its own device lease. An
acknowledgment can arrive before an observation. Until the matching observation
arrives, treat earlier information as historical. The observation time on
Device stays with the original target even if a later Check fails.

Use Device to inspect the captured endpoint. The current form and a pending
switch describe possible future work. Editing the form, opening History or
returning to the same spelling does not retarget an operation. Review restored
TCP inputs and refresh USB or scan for BLE again when prompted.

- **Cancel check** applies to the whole Check, including a retry wait.
  **Stop scan** applies to one scan reservation. A USB enumeration already
  in progress must return before its result can be discarded.
- **Cancel** on Diagnostics asks the captured Ping or finite Responder to
  stop. A submitted send may still reach the Companion. Local write progress,
  Companion acceptance, a matching PONG and a verified round trip are separate
  observations. An unknown acknowledgment is a reason to check the original
  record before considering a new request.
- A logical result can appear before local cleanup finishes. Wait for the
  device and observers to release. A possible late remote reply can still
  block the next request. A completed local close cannot resolve that risk.
- Check **Registration**, **Logical** and **Cleanup** independently. An
  intermediate cleanup save can precede the final save. A failed save leaves
  the observed result visible for this session. Use **Read this run from
  history** or **Read the previous run from history** to fetch that exact
  ID. Without an ID, review History manually. A missing row alone cannot
  establish whether an earlier transaction committed.

Finish composing text before requesting Quit. Closing the main window,
Command+Q and system Quit share one decision. Review each unsaved document,
including edits on hidden pages. Escape or **Continue editing** keeps the
window open. Uncanceled work can finish under its original deadline. A
withdrawn retry, pending destination or canceled export stays withdrawn.
After confirmation, wait for the Worker, directory and any admitted output
to finish. If release remains unconfirmed, a later Quit can check for late
evidence. Do not remove the directory lock.

See the [recovery guide](../../docs/releases/phase-2e-delivery.md),
[integration results](../../docs/validation/phase-2e10-integration-regression.md)
and [earlier controlled trials](../../docs/validation/phase-2e9-status-cancel-quit-history.md).

## Stop and switch targets (2E.6)

Editing a saved connection leaves an admitted operation on its original
target. **Open** and **Use manual input** change your selection when the
controls are available. Changing the selection during a retry wait ends
permission for further retries. Browsing the switch dialog changes nothing.

On **Device** or **Diagnostics**, choose **Stop and switch…** during a Check,
Ping, finite Responder or BLE scan. Pick a saved connection or a manual
connection type. Review the current operation and destination.

- **Dismiss** or Escape leaves the operation running with its existing
  permissions. To stop without choosing a destination, use **Cancel check**,
  **Cancel** or **Stop scan**.
- **Stop and switch** asks the original operation to stop. A command already
  sent cannot be recalled. While cleanup finishes, **Change destination**
  replaces the pending choice. **Cancel switch** drops that choice. The
  stop request still stands and retries stay canceled. During USB enumeration,
  **Switch after Refresh…** waits for Refresh to finish and discards its list.
- After release, review the destination on **Device**. Confirm saved TCP
  with **Use this configuration**. For USB or BLE, run **Refresh** or **Scan**
  and choose a current row as described above. For manual TCP, check your
  session inputs. Switching alone never changes the last-used reference.

Only a separate **Check device** or **Start and record** requests access.
The ordinary App may still block both actions if a previous reply could
arrive, even after a successful Check or an address change. BLE also needs
current command-path evidence. The original operation keeps its result,
cleanup and any recorded History. Quit discards a pending switch.

See the [switching and cleanup trials](../../docs/validation/phase-2e6-target-switch.md).

## Optional TCP Check retries (2E.5)

On Device, **Retry temporary DNS failures for this check** starts unchecked.
Checking the box makes no connection. **Check device** or **Check again**
uses the choice once. Changing the target clears it. Saved connections,
preferences and History never store this choice.

The ordinary system connector resolves and connects in one call. It cannot
confirm a temporary lookup failure before dialing, so even with the box
checked it makes only one attempt. A connector with an explicit resolver
can qualify only when that resolver reports a temporary failure before
dialing, no command was submitted and cleanup is complete.

The Worker waits one second after the first qualifying failure and two
seconds after the second. All three attempts share the initialization
timeout (15 seconds by default), including cleanup, waits and startup
delays. Device keeps earlier failures and their times. **Cancel check**
also works during a wait. Local cleanup may continue after cancellation.
Changing the selection or starting a Quit decision withdraws further
retries. Continuing to edit does not restart them. USB, BLE, diagnostics
and the CLI keep their existing behavior.

See the [controlled trials and ordinary App checks](../../docs/validation/phase-2e5-tcp-retry.md).

## Manual recovery (2E.4)

Device keeps the last successful observation and its time. A later failure
or refusal has its own status. A refusal before admission never opens a
connection. Check the current selection before acting on an older result.

- **TCP** keeps your spelling, port and Check options. After a temporary
  lookup failure with no command sent and all resources released, choose
  **Check again** for one fresh Check. The default is one attempt.
  If a saved choice changed, confirm it with **Use this configuration** or
  return to **Use manual input**.
- **USB** requires a current path. If the list expired or the port
  disappeared, choose **Refresh** and click the exact path again. **Use
  temporarily** keeps the saved path unchanged. A timeout alone does not
  establish that a device was unplugged.
- **BLE** requires Bluetooth permission and a selection from the current
  scan. Restore permission in macOS if necessary. After a mapping expires,
  choose **Scan** and click a result. A new scan cannot establish command
  ownership. The ordinary App declines an unverified command path before
  connecting, writing or registering a run.

Local cleanup and reply ownership are separate. The ordinary Worker has
no qualified provider for exclusive wired replies. Even after both TCP
initialization replies or successful USB compatibility queries, another
related Check, Ping or Responder can remain blocked in the same runtime.
Changing an address, selecting another interface or waiting cannot prove
the old command has stopped. Discovery remains available when its own
resources and permissions allow it.

**Check again** creates no History entry. Diagnostics keeps the form when
you visit Device. Review the current target and parameters, optionally use
**Preview parameters**, then choose **Start and record** only when available.
Each admitted Start can register one new run without a preliminary Check.
After a send confirmation timeout, review the original run in History.
The device might have accepted the send. Even a confirmed send does not
prove that a peer received it. The App never resends automatically.

See the [manual recovery evidence](../../docs/validation/phase-2e4-manual-recovery.md).

## Explicit finite device checks (1D.6)

With no saved choice to restore, Device defaults to **USB**. Click **Refresh** to list local USB port metadata,
then select an exact path from the fresh list. Each new refresh clears the
manual selection too. The worker runs public
`SerialPorts.listPorts()` under a short device lease. Empty results, per-item
warnings, failed refresh, and stale metadata have separate presentations.

For a direct TCP connection, select **TCP** and enter **Host** and **Port**.
Host accepts ASCII DNS, IPv4, and bare IPv6. Port requires decimal digits and a
value from 1 to 65535. Host spelling and unfinished input are preserved. TCP
requires no USB Refresh. Startup, form edits, mode changes, navigation, and
presets perform no device I/O. Selection stays in the current App session and
requires explicit action. A path or endpoint supplies connection input without
establishing device identity.

For BLE, select **BLE** on Device, choose **Scan**, wait for the scan to finish
or choose **Stop scan**, and select a Companion from the results. The selection
belongs to this App session and scan. Device Check and Diagnostics use the
selected Companion. Both require current command-path evidence before opening
a connection. The ordinary App currently declines those requests with
`commandPathUnverified`. Any subsequent BLE attempt still requires current
evidence about prior commands and replies.
[User steps and tested build scope](../../docs/releases/phase-2c-delivery.md#what-you-can-do-with-your-build) ·
[BLE transport contract](../../docs/protocol/ble-transport.md#root-and-worker-bridge)

Use a controlled endpoint with exclusive access and known server quiescence
before each attempt. A TCP Check can finish locally while the server still
owns work. The [direct TCP guide](../../docs/protocol/tcp-transport.md#macos-app-contract)
and [deployment scope](../../docs/releases/phase-2b-delivery.md#controlled-deployment-qualification)
describe the required boundary and the limits of first LAN access evidence.

The session-local options default to request **5 seconds**, initialization
**15 seconds**, startup **0 milliseconds**. Request/initialization accept decimal
integers 1–86400; startup accepts 0–86399999 and must be strictly less than the
initialization budget in milliseconds. Raw invalid input is retained. Check
freezes the selected USB, TCP, or BLE target together with the options.
Edits and selection changes affect only the next check.
These values are neither profile fields nor settings and require no final Save.

Each admitted Check constructs a fresh `MeshCoreSession` and opens the
worker-owned transport once after subscribing to session events. The session requests
DEVICE_QUERY (app target 3) and APP_START (`Meshchan`). TCP sends this pair
once. The App's USB transport adds a completion query after each command.
On macOS, the shared USB transport
recognizes Heltec V4.3 OLED by its USB VID/PID and a decoded DEVICE_INFO. It
can synchronize past a bounded startup prefix and advance after a single
valid DEVICE_INFO. It completes initialization after SELF_INFO and a
following DEVICE_INFO. The installed CLI uses the same compatibility path,
with one initial query. Existing request and initialization deadlines apply.
Set `MESHCHAN_USB_INITIALIZATION_TRACE=1` in the process environment to write
startup counts and failure categories as JSON to stderr.
Port opening and configuration can reset some boards, and initialization
changes device-side session state. Check uses no inbox reads, PING, RF
configuration, diagnostic recording, or retries.

Start acknowledges admission quickly. Cancel targets that check's host ID and
acknowledges intent separately from worker application and resource release.
Synchronous native calls cannot be immediately preempted. Cancellation does not
stop offline CRUD. After complete information is observed, it is published with
a fixed UTC time and captured source target, followed immediately by close. The
result can appear while cleanup is pending. Device displays the exact source
path or TCP endpoint, local time with a timezone, signed dBm, kHz frequency,
Hz bandwidth, and raw protocol/coding-rate/mode codes. No public key, BLE PIN or frame crosses the app
bridge. Last successful information remains historical after close or a later
failure; selection, current/last attempt and history are independent.

**Not connected** requires confirmed resource settlement. Initialization failure,
session cleanup and host observer cleanup are separate facts. Pending close keeps
the device gate occupied, while healthy offline work remains usable. Failed or
unconfirmed cleanup quarantines the gate and vetoes normal quit. Navigation owns
no resource lifetime. Dirty Draft/Profile/Settings quit Save and Continue can use
the narrowly scoped database-only exception during a healthy tracked check;
second device actions remain blocked. Genuine Stop/Shutdown is irreversible by
Resume. Both native and Flutter Quit retain the existing shared close barrier.

Hardware-free entry points and current evidence are documented in
[testing](../../docs/testing.md#finite-device-checks-1d6) and the
[1D.6 validation record](../../docs/validation/phase-1d6-device-check.md).

The unlocked November 14 follow-up verified the final Debug/Release GUI, actual
Pinyin, navigation, scoped USB cancel and dirty native quit using owned fixtures.
It also fixed Device outside-tap composition preservation. Release obtained
complete information twice on the explicitly selected USB path and closed
normally; Debug's observed checks failed initialization but cleaned up normally.
These distinct outcomes and the 159-test/11-XCTest final receipts are retained in
the [validation follow-up](../../docs/validation/phase-1d6-device-check.md#unlocked-gui-and-explicitly-selected-usb-follow-up).

## Recorded diagnostics (1D.7)

Diagnostics supports one explicit PING or finite Responder at a time. Select
a fresh USB path, a valid TCP target, or a BLE Companion on Device. In
**Diagnostics → Run**, choose the operation, saved/default preset,
presence-sensitive overrides, and PING content when applicable. No successful
device check is required. Preview resolves saved parameters without accessing hardware. Click
**Start and record** to capture the parameter request and the current typed
target. Device Check options apply only to Check. For an admitted Start, the
worker resolves again, freezes the effective parameters, and calls public
`CoreStorage.record()`. Core commits registration and checks cancellation
before invoking the worker's factory for that target.
The current source records `0.1.0-rc.1+10`, using the source identity checked
against manifests and raw native build inputs, including direct Dart processes.
Historical runs retain their original app/build version.

USB diagnostics use the same App USB initialization wrapper as Check, a
compatibility sequence introduced in Beta build 4 and retained in RC build 8.
After initialization normal commands pass through once without additional
queries. The historical Beta validation records preserve their tested cuts and
outcomes. See the [host hardware workflow](../../docs/testing.md#finite-device-checks-1d6)
for current checks. TCP diagnostics use the shared direct TCP adapter without
USB completion queries. Diagnostics displays the TCP kind and captured attempt
ID. The endpoint stays in Device and its Check information, outside recorded
parameters, History, and safe export.

BLE diagnostics display the connection kind and captured attempt ID. Discovery
names stay on Device. Without qualified command-path evidence, BLE Start
returns `commandPathUnverified` before record registration or connection.
History and one-page redacted export remain available offline.
[BLE support by build](../../docs/releases/phase-2c-delivery.md) ·
[2C.7 validation record](../../docs/validation/phase-2c7-ble-recorded-diagnostics.md)

Finite receive operations can consume the Companion's shared inbox, including
entries outside the diagnostic's filter. Establish sole inbox access for the
attempt. Read task, acceptance, cleanup, and persistence results independently.

Cancel requests cancellation of that attempt only. It does not pause offline
editing, retract transmission or release the device gate. Navigation retains the
form and current/latest session result. Dirty quit uses the existing single
coordinator: Continue keeps the finite task, while Save/Discard precede the
irreversible shutdown and complete recording/observer/storage/worker barriers.

Task facts, nullable send/reception details, successful application RTT, first
matching PONG elapsed time, Responder counters and last-send facts appear
independently from core/host/app observer cleanup, registration/logical/cleanup
saves, coordination faults and known history maintenance. Missing is not false
or zero. Local confirmation does not prove peer receipt; a completed Responder
with zero responses is valid but establishes no round trip. Save failure does not
retry RF or erase in-memory results. Unconfirmed cleanup quarantines device work.

The current/latest snapshot remains session memory, separate from the persisted
History page described below. See the
[implementation and validation record](../../docs/validation/phase-1d7-recorded-diagnostics.md)
and [2B.4 TCP validation](../../docs/validation/phase-2b4-app-tcp.md).

### Diagnostic history and one-page export (1D.8)

Open **Diagnostics → History** without selecting a device. Apply operation,
record-state and strict UTC registration-time filters; empty bounds are open.
UTC input is `YYYY-MM-DDTHH:mm:ss[.ffffff]Z`, with an inclusive lower and
exclusive upper bound. Page sizes use the public 1–200 range (default 50).
Previous/Next retain seek cursors, Refresh page repeats the current selection,
and First page resets continuation. Counts describe only this page.

Select a run to read its persisted `DiagnosticRun`, including four operation
configurations/results and independent cleanup/recovery facts. The current
session's **Read this run from history** also performs a repository read.
Missing records remain identified; the app never substitutes another row or
reconstructs a session snapshot. Delete selected record freezes the confirmed
ID and reports success only after core commit. Active pins and ineligible
records can return `conflict`; failed terminal cleanup is not proof of release.

History displays latest and sticky maintenance reports separately, including
committed deletions, deferred eligible excess pins, nullable limit and errors.
Refresh status reads current worker memory without retry/acknowledgment.
Run maintenance uses global Settings retention, with a fast accepted action
and separately observed completion. Acknowledge failures is explicit and rejects
an unseen newer failure revision; these reports are handle-lifetime memory.

**Export one page of redacted summaries** captures the applied filter, page
size and the page's input cursor, and makes a fresh bounded core selection.
It can differ from the displayed rows. A native macOS Save panel requires a new
file name. The main isolate writes core JSON UTF-8 bytes unchanged to owned
same-directory staging, flushes/closes, then uses `renamex_np(RENAME_EXCL)`.
Existing files/directories/symlinks and unsupported exclusive publication fail
without replacement or fallback. Published-file success and staging cleanup
warnings remain separate. This summary omits profile IDs and execution inputs;
it is neither anonymous data nor a restorable database backup.

Export survives navigation. Before writer admission Cancel/Quit cancels output
while observing accepted generation/pre-IO; after admission Quit waits for
write, publication and cleanup. Runtime release and worker exit alone cannot
permit exit while host output is pending. Continue editing never restarts a
canceled export. No device enumeration, preset resolution or transport is needed.

## Desktop commands and window size (1D.9)

File → Save / Command+S saves the current draft, profile, settings or saved
connection form. Outside the connection editor, Device has no Save action.
Diagnostics, History and Offline
preview have no Save action. Meshchan → Settings… / Command+comma runs the
current unsaved-edit decision and opens Settings. A modal dialog, native Save
sheet, live text composition or closed runtime admission prevents background
commands. Finish composition naturally before retrying a business action.

File → Close Window / Command+W follows the current AppKit window. Closing the
main window, Quit and Command+Q use the same application quit coordinator;
Continue editing cancels a dirty decision. Escape also continues editing. Edit
commands retain the current text responder and its undo history. Hide, minimize,
zoom, full screen and resize do not stop work or replace the storage owner.
The initial and minimum supported content size is 800×600 logical points; larger
windows preserve the same editing session across the Draft layout breakpoint.

Acceptance evidence and remaining platform cases are tracked in
[the desktop validation record](../../docs/validation/phase-1d9-desktop-behavior.md).
