# Phase 2D.8 storage interoperability and privacy

December 13, 2026 on macOS arm64. GitHub reported PR #86 merged. The
clean checkout and freshly fetched master both pointed to
`d3f963cd259e59735d0fac2dc6c46c590b0666fb`, including `f858088`. The branch
`phase-2d8-storage-interop` adds verification tools, tests and records.
Use `git diff --stat d3f963c` for the delta. No product change was needed.
The command syntax, wire protocol, exit codes, versioned schema snapshots,
CLI envelope version 1 and diagnostic summary format 1 are unchanged.

## Evidence and controls

The [frozen cases](../releases/phase-2d-plan.md#concurrent-actions-migration-and-privacy)
extend [2D.3](phase-2d3-schema-migration.md) and
[2D.7](phase-2d7-ble-saved-selection.md#handoff).
The two order labels in [the Core driver](../../tool/verify_schema2.py)
both open through a Core peer. This run kept that six-copy test, including
the partial fault, separate from the [product driver](../../tool/check_phase2d_interop.py).
The latter records ordered process starts and exits, absolute directories,
PIDs, readiness, shutdown, counts and snapshot digests in `events.jsonl`.
All fixture paths below are private. Keep databases, generated expectations,
archived source, output and logs outside Git.

- Local root `/private/tmp/meshchan-2d8.d9nhe7`. The retained originals at
  `/private/tmp/meshchan-2d2-samples` passed locked historical replay.
  Manifest SHA-256 was `ed435e021b898c39b281073b9cd410dff2c9c119ee87c2e1aeec3a316abeb1c3`.
- dev2 used `e237be5c2fb9e4fd1cf2f2c26717582f34a5e757` (0.1.0-dev.2).
  Only `apps/meshctl/tool/datagram_acceptance.dart` and
  `apps/meshctl/test/support/datagram_acceptance_scenarios.dart` came
  from `d70585f3b913967f3d4d98d0930486f88b678183`. PR #79 used the unmodified
  archive of `12c644769e2afcdec15f9b1949694031ba19f3eb` (0.1.0-rc.1).
  Both were physical version 1. The current AOT CLI also reports 0.1.0-rc.1
  and opens version 2. The compatibility report and product digest identify
  this consumer independently of its version string.
- Draft, profile, settings and settled run counts were 1/2/1/1 and 1/3/1/4.
  Each comparison used the producer's own manifest, database, History and
  export files. The draft retained its actual CRLF, Unicode and revision.
  The default Send preset retained a null hint. The other Send hint matched
  the producer-specific synthetic path byte for byte. Neither chose a device.
  There were no residual runs to recover or prune. The PR #79 Listen and
  deliberate failed Core cleanup remained visible as historical facts.
- `validated.log`, `core/` and `compat/schema-compatibility.json` cover
  both Core orders, rollback, fresh creation, reopen, dev.2 acceptance,
  future-version and corrupt-file refusals. The product driver independently
  checked every original column, raw JSON string, timestamp, ID, reference,
  null and row, fresh schema definitions, integrity, foreign keys, empty
  connections and the single null pointer before adding any data.

## Reproduce

Run from the root with Bash. The installed stable tools were Python 3.15.3
(`sys.executable` resolved to `/opt/homebrew/opt/python@3.15/bin/python3.15`),
Flutter 3.50.0 and its Dart 3.14.0. Use Apple Clang first in this shell.
The initial LLVM 18 native hook failed to link the System library. No
global tool or dependency settings changed. Allow local process locks and
IPv4 loopback binding. Use fresh destinations on every run.
Run compatibility with `--build-products` in a fresh directory. It captures
the product input hashes before building both bundles and checks them
after each build and again after validation. The matrix checks the
`productBuild` record against the current inputs, the supplied CLI digest
and the relative paths and SHA-256 digests of all files in the bundle's
`lib/` directory before copying samples and again after the widget checks.
Regenerate reports that lack the runtime library inventory, including
reports from prebuilt bundles.
Keep the pinned dev.2 and harness commits available locally. The driver
compares the production inputs under the supplied legacy archive with a
fresh extraction. It resolves locked dependencies in that fresh tree and
uses its CLI for the schema 1 controls and schema 2 refusals. This prevents
cached package mappings in the supplied archive from redirecting imports.

```bash
set -eu
PY=/opt/homebrew/bin/python3
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
export PATH="/usr/bin:/bin:$(dirname "$DART"):/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
W="$(mktemp -d /private/tmp/meshchan-2d8.XXXXXX)"
S=/private/tmp/meshchan-2d2-samples
CLI="$W/compat/cli/bundle/bin/meshctl"
"$PY" --version
"$FLUTTER" --version
"$DART" --version
"$FLUTTER" pub get --enforce-lockfile
if [ ! -f "$S/manifest.json" ]; then
  S="$W/samples"
  "$PY" -B tool/schema1_samples.py generate "$S" --dart "$DART"
fi
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/core"
mkdir "$W/compat"
"$PY" -B tool/check_schema_compatibility.py --build-products --dart "$DART" --build-directory "$W/compat" --expected-version 0.1.0-rc.1
"$PY" -B tool/verify_schema2.py --samples "$S" --copies "$W/core" --dart "$DART" --cli "$CLI"
"$PY" -B apps/meshchan_app/tool/check_ble_recorded_process.py --flutter "$FLUTTER" --dart "$DART" --saved-first-start-sequence --evidence-root "$W/ble"
"$PY" -B tool/check_phase2d_interop.py \
  --samples "$S" \
  --copies "$W/matrix" \
  --dart "$DART" \
  --flutter "$FLUTTER" \
  --cli "$CLI" \
  --legacy-cli-dir "$W/compat/schema-compatibility/dev2-source/apps/meshctl" \
  --ble-evidence "$W/ble" \
  --evidence-root "$W/results"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B -m unittest discover -s tool -p '*_test.py'
(cd packages/meshchan_core; "$DART" run tool/check_schema.dart; "$DART" test -r expanded)
(cd apps/meshctl; "$DART" test -r expanded)
(cd apps/meshchan_app; "$FLUTTER" test --no-pub --concurrency=1 -r expanded)
"$FLUTTER" analyze --no-pub --fatal-infos
"$PY" -B apps/meshchan_app/tool/check_tcp_process.py --dart "$DART" --evidence-root "$W/tcp"
"$PY" -B apps/meshchan_app/tool/check_runtime_process.py --dart "$DART" --evidence-root "$W/runtime"
git diff --name-only d3f963c -- '*.dart' | xargs "$DART" format --output=none --set-exit-if-changed
git diff --check d3f963c
```

## Ownership and rollback

The [App peer](../../apps/meshchan_app/tool/interop.dart) runs
`RuntimeController` with its default worker. Its private ready reply follows
restore, list, pointer, draft, settings, profile and History detail reads.
The [CLI peer](../../apps/meshctl/tool/held_draft_list.dart) calls `runCli`
and holds the same successful `CoreStorage.open` result until stdin release.
It reports readiness on stderr and leaves stdout to the draft command.
The first harness attempt omitted the process signal subscription. It reported
host cleanup as `not_required` and failed the strict check. The peer now
uses the product signal source. No product pause or lock simulation was used.

The following PIDs are from `results3/events.jsonl` and directories under
`matrix3`. Each contender exited before release. The coordinator waited for
the owner to exit before its next SQLite read. Successors opened the exact
same directory. All successful owners and successors exited 0.

| Case | Source | First opener and migrator | Contender | New process after release | Result |
| --- | --- | --- | --- | --- | --- |
| MIG-01 | dev2 | App 35894 | AOT 35961, exit 69 | AOT 35962 | Pass |
| MIG-01 | pr79 | App 36345 | AOT 36374, exit 69 | AOT 36375 | Pass |
| MIG-02 | dev2 | held CLI 35966 | App 35981, busy | App 36009 | Pass |
| MIG-02 | pr79 | held CLI 36382 | App 36408, busy | App 36499 | Pass |
| MIG-02 direct | dev2 | AOT 36035 | No hold | App 36036 | Pass |
| MIG-02 direct | pr79 | AOT 37843 | No hold | App 37853 | Pass |

AOT busy meant `failure.code=data_directory_busy`. The App asserted busy,
owner `none`, closed admission and no candidate, target or source. Its
fixture exited 0 after checking the expected refusal. Normal App Quit
confirmed `canExit`, resource release, worker exit, released ownership and
zero pending requests and ports. CLI reads confirmed completed maintenance,
closed storage and successful host cleanup. No migration or contention
attempt added a run. Replays matched each historical list and show, including
order and types. Export stdout matched every recorded field after checking
the UTC microsecond generation time within the call interval. Stderr carried
separate metadata. The historical failed cleanup did not affect those closes.

### MIG-03

The [Core peer](../../packages/meshchan_core/tool/schema2_peer.dart) checked
version 2, both new tables, no connections and a null pointer in the same
transaction at `beforeUpgradeCommit`. The injected failure yielded
`storageOpenFailed`, confirmed cleanup and a successful lock reacquisition.
The independent coordinator used SQLite `mode=ro` before retry, with no
restoration or repair. Both controls also read schema 1 with the archived
dev.2 CLI. After AOT retry, replay and close, only that old CLI ran between
the two file inventories.

| Source | Before retry, logical snapshot | Successful retry | Old-client refusal, byte comparison |
| --- | --- | --- | --- |
| dev2 | v1, all definitions, columns and rows equal | v2, one run | Exit 74, main SHA-256 unchanged, no WAL, SHM or journal on either side |
| pr79 | v1, all definitions, columns and rows equal | v2, four runs | Exit 74, main SHA-256 unchanged, no WAL, SHM or journal on either side |

Integrity was `ok` with no foreign key violations. Both refusals reported
source `open`, code `unsupported_database_version`, cleanupUnconfirmed false,
no business success and the same classified error on stderr. The ownership
marker is outside the SQLite inventory. A fresh current CLI reopened both
directories. The event file records the complete per-suffix digests and
absence values for each pair.

## Endpoint authority and recording

Each MIG-04/05 sequence used the same populated App-first directory throughout.
AOT created exactly one independent Ping preset before the baseline. The Send
default stayed unchanged. Two live listeners bound different IPv4 loopback
ports before Save. Save and read left the pointer and target empty. Only
explicit TCP confirmation committed A and published the matching source.
After normal Quit the full saved row and pointer matched. Draft listing,
History inspection, export and pending restoration preserved every row.

| Case | Producer | CLI outcome | Accepted A / B | Ping / EOF | Runs before → after | App after reopen |
| --- | --- | --- | --- | --- | --- | --- |
| MIG-04 | dev2 | Draft list 0 | 0 / 0 | 0 / 0 | 1 → 1 | Pending A |
| MIG-04 | pr79 | Draft list 0 | 0 / 0 | 0 / 0 | 4 → 4 | Pending A |
| MIG-05 omitted | dev2 | 64 | 0 / 0 | 0 / 0 | 1 → 1 | A unchanged on disk |
| MIG-05 omitted | pr79 | 64 | 0 / 0 | 0 / 0 | 4 → 4 | A unchanged on disk |
| MIG-05 explicit B | dev2 | Recorded Ping 0 | 0 / 1 | 1 / 1 | 1 → 2 | Pending A |
| MIG-05 explicit B | pr79 | Recorded Ping 0 | 0 / 1 | 1 / 1 | 4 → 5 | Pending A |

Omission produced empty stdout and the exact Select a connection usage
diagnostic. The second invocation added only the two TCP flags. The peer
validated both initialization frames, the inbox read, channel, sender and
target test IDs, request ID, nonce length and content. It returned the
correlated Pong and local OK and required client EOF. Matching Pong, exact
content, round trip, local OK and device acceptance were all true. Each
final JSON matched the recorded run, cleanup and commit. There was one
settled addition linked to the Ping preset and no other row difference.
The last reopen had no target or source and produced no additional traffic.

The [runCli tests](../../apps/meshctl/test/saved_target_interop_test.dart)
separately counted storage, registration, factory and serial calls. Missing,
mixed, incomplete, duplicate and invalid endpoints stopped before all four.
The explicit case opened storage once, registered once and supplied only B
to one factory. Business SQL observation found no saved-record or pointer
lookup. History read runs without querying presets. These counters come from
injection. AOT observations are command streams, exits, persisted rows and
the two live listeners.

## Privacy and write failures

| Case | Boundary exercised | Expected and observed |
| --- | --- | --- |
| DATA-01 | Core saved input validation and physical rows, App and CLI USB/TCP opening failures, BLE admission and write errors | Invalid input retained only its code. Each saved transport populated only its allowed columns. Transport and opening remained visible. Private exception data, saved values, endpoint details, content and discovery markers stayed out of diagnostics. |
| DATA-02 | All historical runs, both new CLI Pings and the saved App BLE Ping | Run IDs matched SQLite, decoded App details, CLI list/show and bounded export. The original profile reference survived. No saved connection ID or pointer appeared in any run or History projection. |
| USE-03 | Post-write faults on create, edit, confirm another record and delete last-used | All four transactions rolled back. Full rows and pointer matched before retry and on a new handle. Explicit retry committed and survived another reopen. Successful last-used deletion cleared the pointer in the same transaction. No failure added a run. |

The [real-store widget test](../../apps/meshchan_app/test/interop_test.dart)
loads two empty-selection migrated stores, both populated stores and the
saved BLE Ping store. It checks the Device list, draft editor, preset names,
default ID, limit and every decoded run's profile against independent row
expectations. It renders `HistoryDetail` after closing the session and
requires **Saved profile ID**, Run ID, operation, time, effective settings,
state, outcome, cleanup and recovery labels. The ID in that profile field
is allowed in `stored_runs.profile_id`, `DiagnosticRun.profileId` and the
local detail. CLI History and default export omit the field and value.
Profile management returns its own ID. The saved ID belongs to the local
saved record, selection, candidate and confirmed source. The run ID remains
the cross-projection key. All three differed for the saved BLE Ping.

The closed `ble/` fixtures for denied, Check and first Ping had three
distinct process IDs. Ordinary admission refused Check and Start with
`commandPathUnverified`. Controlled Check and Ping each created one software
connection. Recorded increments were 0, 0 and 1. The independent
`reopen-saved` verifier matched the saved ID digest, original hint, pointer,
preset mapping and published summary. The BLE tests exercise same-name
rows, RSSI, row position, generation, peripheral scope, token, command-path
evidence and private protocol bytes. A hint never supplied a selection.
The [USB worker test](../../apps/meshchan_app/test/saved_usb_privacy_test.dart)
used a synthetic refreshed path and confirmed source. Its classified opening
failure and successful explicit retry produced two settled results on a
separate fixture. It checked the raw rows, export and rendered details.

The [repository tests](../../packages/meshchan_core/test/repositories/connection_repository_test.dart)
observe uncommitted changes before injecting a private error. The
[App action tests](../../apps/meshchan_app/test/connection_actions_test.dart)
check the safe retry notices, committed list, pointer, pending confirmation,
zero transport and recording effects and restoration of a still-valid
published choice. The saved BLE lifetime tests keep invalidated choices
retired. The private fixture channel and local editors intentionally carry
values excluded from generic output. Structural comparisons and recursive
checks include keys, decoded JSON in SQLite strings, escaped values and
arrays. Numeric fields are checked in context to avoid timestamp collisions.
The [negative controls](../../tool/check_phase2d_interop_test.py) reject
wrong producers, reused or missing files, links, wrong busy and release
facts, rollback residue, sidecar additions, removals and rewrites, changed
saved rows and pointers, extra traffic or runs, missing exports, mismatched
profiles and nested leaks.

## Regression and handoff

The final product run (`run3.log`, `matrix3/`, `results3/events.jsonl`)
passed all five widget reopens with zero device calls and unchanged stored
rows. The driver logged 110 process exits, 104 successful and exactly two
each with the expected 64, 69 and 74. To audit the ordering and the two
file comparisons, run these queries against that event file.

```bash
EVENTS=/private/tmp/meshchan-2d8.d9nhe7/results3/events.jsonl
jq -c 'select(.event == "start" or .event == "ready" or .event == "exit")' "$EVENTS"
jq -c 'select(.event == "read-only before retry" or .event == "unsupported_database_version")' "$EVENTS"
jq -c 'select(.event == "observed TCP" or .event == "verified explicit Ping")' "$EVENTS"
```

The final independent historical verification passed (`reverify.log`).
The original manifest and all recorded file hashes remained unchanged.

The Python suite passed all 869 tests, including the ten new negative
controls (`python-final.log`). Local documentation links, anchors, Bash
syntax, recorded PIDs, ownership ordering and baseline whitespace passed
independent checks. The full Core suite passed 415 tests after the schema
consistency check.
The full CLI suite passed 339. The regular Flutter run passed 847 with
one conditional skip for `interop_test.dart`. The driver supplies those
inputs separately and requires an executed test. Fatal-info analysis
reported no issues. All seven changed Dart files passed the format check.
See `core.log`, `cli.log`, `app.log` and `analyze.log`. After adding the
process callback to History replay, the standalone path also passed on
all six closed Core stores (`core-replay.log`).

The TCP and runtime regressions passed (`tcp.log` and `runtime.log`).
The separate saved TCP Check and recorded Start saw two connections,
two client EOFs, one run and pending restoration. Runtime exercised busy,
Quit, draft identity, lost reply, edit and delete. The new offline widget
observer counts serial enumeration and both transport factories before
resolution or opening, plus native BLE calls. These are fixture counters.
No system-wide DNS, serial or Bluetooth tracing was performed.

For 2D.9 repeat the commands above with new copies and retain the ordered
receipts. This is software evidence only. No desktop GUI, host USB, physical
BLE, packaging or Release run was part of this test-only change. Integrated
acceptance, real host USB enumeration, finite Check, Cancel, Quit with
active hardware and independent reopen remain with 2D.9. Positive ordinary
BLE hardware Check and recorded Start, independent boot coverage,
`A-PENDING-01` and `A-MIRROR-01` remain unverified. See the
[2D.7 handoff](phase-2d7-ble-saved-selection.md#handoff).

## Review follow-up

The original driver accepted stale compilation inputs, a substituted CLI
and extra fields in a successful draft list. The compatibility check now
records the executable digest and checks it again after use. The matrix
requires matching inputs and executable bytes. Draft list checks compare
the entire response, including maintenance. Mutation tests reject an added
saved ID, host or nested pointer without printing the injected value.

Using `/opt/homebrew/bin/python3` 3.15.3, the following 39 tests passed
with process observation available.

```bash
(cd tool && /opt/homebrew/bin/python3 -B -m unittest check_phase2d_interop_test \
  delivery_environment_test candidate_common_test regression_1d10_test)
```

The follow-up reused copies of the original AOT bundles and the closed BLE
fixtures. All eight compatibility checks and the complete two-producer
matrix passed on fresh copies, including five widget reopens. The driver
rejected both the old report without a digest and a different AOT executable.
See `/private/tmp/meshchan-2d8-review.E4uDvz` for `unit-host.log`,
`compat.log`, `run.log` and `results/events.jsonl`.

## Legacy source and BLE privacy follow-up

Before this fix, edits to temporary copies of the dev.2 entry point and
Core passed the archive check. The new comparison rejected independent
changes to the CLI, Core and link library before dependency resolution.
The event log now records the pinned commit and a digest of its production
input inventory. The two test overlays remain separate from that inventory.

The previous scanner also accepted the BLE Ping content and route as
integer arrays, directly and inside JSON strings. Both now share the same
marker definitions as the hexadecimal checks. The first run exposed a
false positive in the local operation presets. The scanner now validates
the exact seeded route in the BLE presets' local parameters before scanning
the other fields. The same bytes elsewhere, including in an unrelated
parameter or a run's nested JSON, still fail without printing the bytes.

The following 41 tests passed under Python 3.15.3.

```bash
(cd tool && /opt/homebrew/bin/python3 -B -m unittest check_phase2d_interop_test \
  schema1_samples_test candidate_common_test delivery_environment_test)
```

The rerun used fresh copies with the previous compatibility build and
closed BLE fixtures. Both producers, both first owners, rollback, old
client refusal, TCP, BLE and all five widget reopens passed. Independent
historical verification of the originals also passed. Local evidence is
under `/private/tmp/meshchan-2d8-audit.mTdQdn` in `mutations.log`,
`unit2.log`, `run2.log`, `results2/events.jsonl` and `verify.log`.

## Build provenance and diagnostic privacy follow-up

The matrix now checks JSON embedded in expanded Flutter output and scans
BLE logs for hexadecimal payloads and routes. Refusal and Check also scan
persisted business rows even when History is empty.

All 51 tests passed with `/opt/homebrew/bin/python3` 3.15.3 using the
previous unit command with `regression_1d10_test` added. A fresh
`--build-products` run passed all eight compatibility checks. The matrix
used fresh copies of both producers and reused the closed BLE fixtures
from `/private/tmp/meshchan-2d8.d9nhe7/ble`. All migration orders, TCP,
BLE and five widget reopens passed. The original hashes stayed unchanged.
Local evidence is under `/private/tmp/meshchan-2d8-review3.ds6reS` in
`unit.log`, `build.log`, `compat/schema-compatibility.json`, `run.log`
and `results/events.jsonl`.
