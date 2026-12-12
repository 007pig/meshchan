# Phase 2D.3 SQLite migration and independent reopen

On December 12, 2026, GitHub reported PR #81 merged at
`b5c4d61bd33a2bce9378a003f12edaa0c92cd8f6`. The clean local and remote
master matched. Work started on `phase-2d3-schema-migration` there.
See the [frozen plan](../releases/phase-2d-plan.md) and
[2D.2 producer record](phase-2d2-saved-connections.md).

## Evidence and comparisons

The existing originals passed the archived-reader verification before changes
to the compatibility code and again after the final run. The SHA-256 of
`manifest.json` was `ed435e021b898c39b281073b9cd410dff2c9c119ee87c2e1aeec3a316abeb1c3`.
Both originals had no WAL, shared memory or rollback journal. Counts below
are drafts, profiles, settings and runs, in that order.

| Producer and commit | Original SQLite SHA-256 | Initial | After upgrade, retry and reopen |
| --- | --- | --- | --- |
| dev2, 0.1.0-dev.2, `e237be5c2fb9e4fd1cf2f2c26717582f34a5e757` | `6ee09692a952df8da9458064697af039930c7a65bfce1dd9f75b9eed6b041f8f` | v1, 1/2/1/1 | v2, 1/2/1/1 |
| pr79, 0.1.0-rc.1, `12c644769e2afcdec15f9b1949694031ba19f3eb` | `eef46c66723c45ed8f12bc4830f81ef148d0c680db7cbe547df08d92fe1c7b81` | v1, 1/3/1/4 | v2, 1/3/1/4 |

The [verification driver](../../tool/verify_schema2.py) ran the
[Core peer](../../packages/meshchan_core/tool/schema2_peer.dart) in separate
processes. Each generation used unused, digest-checked copies for normal
upgrade (`app-first`), failure after the first new table (`cli-first`) and
failure immediately before commit (`rollback`). Copy labels describe fixture
allocation only. Empty directories and object-free v0 files produced the same
v2 schema as all six migrations, including SQL definitions. After each close
and independent reopen, read-only checks found integrity `ok`, no FK violations,
zero saved connections and one selection row `(1, NULL)`. Fresh settings were empty.

For MIG-03 the hook queried the active Drift transaction. The early fault saw
version 1 and only the new connection table. The late fault saw version 2,
both new tables, no connections and the initialized null selection. Both
raised the expected open failure with confirmed cleanup. The failed opener
reacquired and released directory ownership in the same process. Before
any retry, Python checked that the original file existed and used `mode=ro`
to compare version 1, every ordered schema object and SQL definition, column
names and every original value to `database.json`. All four failures restored
the baseline, with integrity `ok`, no FK violations and no v2 objects.
Each same-file retry and subsequent independent reopen succeeded.

All six paths replayed the recorded History list, every show and the safe
export with the current AOT CLI. Ordered arrays and JSON scalar types matched
`history.json` and `export.json`. Each UTC microsecond `exportedAt` fell inside
the command interval. The legacy row checks preserved IDs, timestamps,
revision, raw JSON, Unicode and CRLF, default references, exact port hints and
all five settled profile links. The pr79 listen run and terminal cleanup
failure remained intact. The CLI and diagnostic formats remain version 1.

## Connection and failure boundaries

The fresh file and both normal upgrades exercised USB, TCP and BLE through
the internal database after baseline comparisons. Strict reads preserved the
USB path, mixed-case host with trailing dot, ports 1 and 65535, and distinct
null, empty and populated BLE hints. User text included NUL and Unicode.
Replacing content retained the ID and pointer and cleared stale fields.
A missing target failed the FK check. Deleting another ID left selection
intact. For each transport, deletion cleared the pointer inside the transaction,
rollback restored both across close and reopen, and commit removed both on
reopen. Failed creates, edits and confirmation writes preserved prior state.
Legacy rows still matched after these exercises.

The [file tests](../../packages/meshchan_core/test/storage/schema2_test.dart)
separate SQLite constraint failures from corrupt aliased rows. A v1 fixture
with summary format 2 failed recovery with `storage_read_failed`. Inspection
showed a committed v2, the null singleton and the original prepared state.
The [preflight tests](../../packages/meshchan_core/test/storage/preflight_test.dart)
checked zero executor creations and unchanged file presence and bytes on
rejection, including WAL-only future version 3 and a real hot journal.
Committed supported WAL data survived open. The compatibility run also
verified three additional AOT recordings and rejected v3 and corrupt files
with exit 74 and unchanged SQLite file sets.

### Archived reader rejection

After successful retry, the archived dev2 CLI (0.1.0-dev.2, commit above)
ran `dart run bin/meshctl.dart --data-dir "$work/copies/rollback/$name" draft list --json`
from the compatibility archive's `dev2-source/apps/meshctl`. Both attempts
returned 74, `unsupported_database_version` at open and
`cleanupUnconfirmed: false`. Before and after each attempt all three sidecars
were absent. The SHA-256 values below are identical before and after rejection.

| Migrated file | SHA-256 |
| --- | --- |
| dev2 | `7febd970dcdcf05666b1bb911706cfaf1ee0c36d7a9865202bcad380a697e4c7` |
| pr79 | `8a1c5d470bcbd2daf9e0622b934dc4e94132ba437e9f4d56b6ffa9c18557cec6` |

## Reproduce

Used macOS arm64, stable Dart 3.14.0 and Python 3.15.3 at the paths below.
The retained local run used `/private/tmp/meshchan-2d3.rdup6X/final`.
Keep SQLite files, archived source and private row baselines outside Git.
Use fresh paths for each run. Regeneration produces different IDs and hashes.

```sh
set -eu
py=/opt/homebrew/bin/python3
dart=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
export PATH="$(dirname "$dart"):/opt/homebrew/bin:$PATH"
work="$(mktemp -d /private/tmp/meshchan-2d3.XXXXXX)"
samples=/private/tmp/meshchan-2d2-samples
if [ ! -f "$samples/manifest.json" ]; then
  samples="$work/samples"
  "$py" tool/schema1_samples.py generate "$samples" --dart "$dart"
fi
"$py" tool/schema1_samples.py verify "$samples" --dart "$dart"
"$py" tool/schema1_samples.py copy "$samples" --destination "$work/copies"
dart pub get --enforce-lockfile
(
  cd packages/meshchan_core
  dart run build_runner build
  dart run drift_dev schema dump lib/src/storage/database.dart "$work/drift_schema_v2.json"
  cmp "$work/drift_schema_v2.json" drift_schemas/drift_schema_v2.json
  dart run drift_dev schema generate drift_schemas test/storage/generated
  dart run tool/check_schema.dart
  dart analyze
  dart test -r expanded test/storage test/saved_connection_test.dart
  dart test -r expanded
)
mkdir "$work/compatibility"
(
  cd apps/meshctl
  dart build cli --target=bin/meshctl.dart --output="$work/compatibility/cli"
  dart build cli --target=tool/datagram_acceptance.dart --output="$work/compatibility/acceptance"
  dart test -r expanded
)
"$py" tool/check_schema_compatibility.py --dart "$dart" \
  --build-directory "$work/compatibility" --expected-version 0.1.0-rc.1
"$py" tool/verify_schema2.py --samples "$samples" --copies "$work/copies" \
  --dart "$dart" --cli "$work/compatibility/cli/bundle/bin/meshctl"
"$py" tool/schema1_samples.py verify "$samples" --dart "$dart"
(cd apps/meshchan_app && flutter test --no-pub -r expanded test/runtime_test.dart test/diagnostic_worker_test.dart)
"$py" -m unittest discover -s tool -p '*_test.py'
```

## Local checks and limits

- Locked resolution, build_runner, schema dump, both generations of helpers
  and the isolated schema check passed. The v1 snapshot and helper stayed
  byte-identical to master. The v1 snapshot SHA-256 is
  `bb879b9d73e2bbfe569d006c6343817643237c23bff566bb1e18dd6b387def8b`.
  The final v2 snapshot SHA-256 is
  `a9366bf762fc22d6e18a73a469c6ec538857f7f9b5ab5e082452dadcce85e98d`.
- Core analysis and workspace `flutter analyze --no-pub --fatal-infos` passed.
  The initial storage/model run passed 70 tests. After adding Unicode host
  whitespace rejection and failed-create coverage, the seven schema tests
  and all 402 Core tests passed, including ownership, recovery and close errors.
- Both AOT bundles built from current 0.1.0-rc.1 source. All eight compatibility
  checks passed. The report's product input hashes matched the final sources.
- Python passed 857 tests. A sandboxed child initially returned BLOCKED in a
  tool regression. The focused rerun and full suite passed outside the sandbox.
  The current VM and TCP acceptance checks expect v2. The frozen Beta build 5
  and RC build 8 installation projection still requires v1.
- Workflow YAML, local Markdown file targets, tracked schema artifacts,
  generated diffs and `git diff --check` passed. A whole-directory format
  probe flagged five ignored local build outputs and the upstream Darwin
  binding. The CI tracked-file format command excluded these and passed all
  306 files. No third-party or retained build output was reformatted.
- All 334 CLI tests and 19 App runtime and diagnostic worker tests passed.

This covers the storage portion of USB-04, TCP-04, BLE-04 and USE-03.
Public CRUD, worker selection races, Device UI and transport confirmation
remain for 2D.4 through 2D.7. Real App/CLI ownership in both orders, populated
selection isolation and the complete privacy matrix remain for 2D.8.
No live hardware, VM GUI, installation, remote CI or artifact restoration
acceptance was run.
