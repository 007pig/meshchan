# Phase 2D.2 saved connections and schema 1 samples

## Scope and model

On December 12, 2026, work started from clean master at
`455e7450d34d2168bfd038378181db0135f623ad` (PR #80). The
[frozen plan](../releases/phase-2d-plan.md) assigns **sample preparation
only** for MIG-01 and MIG-02 to this step.

The [Core model](../../packages/meshchan_core/lib/src/models/saved_connection.dart)
separates editable content, a saved record with an opaque local ID, and the
nullable last-used reference. Sealed content and final subtypes restrict each
constructor to its own fields. The model accepts no runtime BLE objects,
scan metadata, or tokens. The optional hint is user text. All strings pass
Unicode validation. Temporary Link USB and TCP values check syntax and are
discarded. Link argument failures become safe Core invalid-input errors.
The only dependencies are Core values, validation, errors and two public
Link constructors. The [public API tests](../../packages/meshchan_core/test/saved_connection_test.dart)
use an absent path and reserved addresses without storage, discovery,
authorization, DNS or connection setup.

Save, read, list and prefill leave the reference unchanged. Replace keeps
the ID and swaps the complete content. Every edit requires reconfirmation.
Lookup uses only the referenced ID and returns at most a pending candidate.
The host supplies a saved source to `afterConfirmedUse` only after explicit
saved TCP application, an exact path click in the latest valid USB Refresh,
or a current scan row click while using that BLE candidate. Manual use passes
null even for identical values. Incomplete discovery and Check results never
request a write. The worker's commit order determines the persisted value.
A committed ID cannot revive an invalidated selection. Deleting a matching
record proposes clearing the reference. Operation presets, port hints and
default preset settings remain independent.

## Reproduce from the repository root

Use a checkout containing all three archived commits below. The
[sample tool](../../tool/schema1_samples.py) uses the existing
[compatibility helpers](../../tool/check_schema_compatibility.py) without
running their mixed-version consumer. Supply new paths for generation and
copying. The parent must exist. Generation includes validation. Verification
replays the archived readers independently against the retained baselines.

```sh
py=/opt/homebrew/bin/python3
dart=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
work="$(mktemp -d /private/tmp/meshchan-2d2.XXXXXX)"
"$py" tool/schema1_samples.py generate "$work/samples" --dart "$dart"
"$py" tool/schema1_samples.py verify "$work/samples" --dart "$dart"
"$py" tool/schema1_samples.py copy "$work/samples" --destination "$work/copies"
```

The recorded evidence root is `/private/tmp/meshchan-2d2-samples`.
The six verified working directories are under `/private/tmp/meshchan-2d2-copies`.
For fresh copies of the recorded originals, run the following command with
an unused destination. Open only the resulting `{app-first,cli-first,rollback}/{dev2,pr79}`
directories. Keep the evidence tree outside product data directories.

```sh
/opt/homebrew/bin/python3 tool/schema1_samples.py copy /private/tmp/meshchan-2d2-samples --destination /private/tmp/meshchan-2d3-new
```

Each producer uses a fresh `git archive` tree, root-level
`dart pub get --enforce-lockfile`, and its own `apps/meshctl` directory.

- dev2 uses `e237be5c2fb9e4fd1cf2f2c26717582f34a5e757` with only
  `tool/datagram_acceptance.dart` and
  `test/support/datagram_acceptance_scenarios.dart` under that CLI directory
  overlaid from `d70585f3b913967f3d4d98d0930486f88b678183` for the path-based
  factory.
- pr79 uses `12c644769e2afcdec15f9b1949694031ba19f3eb` unchanged.
  Its additional regular probe includes bounded listen and a deliberate
  cleanup failure. That failure is a recorded diagnostic fact. The probe
  settled the run and successfully closed storage.

Both legacy probes created the exact draft `legacy 中文😀\r\nbody` (CRLF),
a default send preset, settings and a synthetic serial recording. Each
same-generation CLI created a separate send preset with the exact hint
`/synthetic/dev2` or `/synthetic/pr79`. All five runs link to real presets.
For DATA-02, PR #79 listen run `cea408a17c76b6568c67c03d207c62ed` refers
to preset `c540f94380816acfe6c209c3bfb46f01`. Regeneration changes IDs and
times. Use the matching manifest and rows for each generation.

## Recorded checks

| Original under the evidence root | Actual appVersion | Drafts | Profiles | Settings | Runs | SHA-256 of meshchan.sqlite |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| dev2/original | 0.1.0-dev.2 | 1 | 2 | 1 | 1 | `6ee09692a952df8da9458064697af039930c7a65bfce1dd9f75b9eed6b041f8f` |
| pr79/original | 0.1.0-rc.1 | 1 | 3 | 1 | 4 | `eef46c66723c45ed8f12bc4830f81ef148d0c680db7cbe547df08d92fe1c7b81` |

`manifest.json` SHA-256 was
`ed435e021b898c39b281073b9cd410dff2c9c119ee87c2e1aeec3a316abeb1c3`.
It records file and harness hashes, commands, run IDs and toolchains.
Neither closed original had a WAL, SHM or rollback journal. Full copies
preserved the recognized SQLite digests. Independent read-only checks
confirmed version 1, integrity, foreign keys, settled runs below the
1,000-row limit, and identical schema and rows after History reopen.
Original hashes matched again after replay and copying.

Each producer directory includes three comparison files.

- `database.json` holds ordered schema definitions, column names and complete
  private rows including raw JSON text. Keep it as controlled test data.
- `history.json` records default first-page queries, list order and each
  CLI detail envelope. All run IDs, versions and recording times matched.
- `export.json` contains raw CLI stdout. The separate metadata reported
  normal close. Replay validates the version 1 envelope and UTC microsecond
  export time, then compares every other field with JSON types preserved.
  CLI History and export excluded preset IDs, names, hints, serial and
  route paths and payload markers.

The Mac used the Dart executable above (3.14.0 stable, macos_arm64),
`/opt/homebrew/bin/python3` (3.15.3, resolved executable
`/opt/homebrew/opt/python@3.15/bin/python3.15`) and SQLite 3.55.0.
The following checks passed, along with local Markdown link resolution
and `git diff --check`. The initial sandbox run blocked a regression
test child process. The unrestricted rerun passed all 23 Python tests.

```sh
(cd packages/meshchan_core && "$dart" format --output=none --set-exit-if-changed lib/meshchan_core.dart lib/src/models/saved_connection.dart test/saved_connection_test.dart)
(cd packages/meshchan_core && "$dart" analyze)
(cd packages/meshchan_core && "$dart" test test/saved_connection_test.dart test/values_test.dart test/history/export_test.dart test/repositories/profile_settings_test.dart) # 61
(cd packages/meshchan_core && "$dart" test) # 369
(cd packages/meshchan_core && "$dart" run tool/check_schema.dart)
(cd tool && "$py" -m unittest schema1_samples_test delivery_environment_test regression_1d10_test)
```

The production schema and snapshot remain at version 1. Migration, rollback,
reopen and atomic deletion belong to 2D.3. Storage CRUD, worker ordering and
RACE checks continue in 2D.4 and later steps. UI, hardware, shared ownership
in both orders and old-client refusal remain outside this evidence.
