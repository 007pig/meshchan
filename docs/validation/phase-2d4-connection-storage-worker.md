# Phase 2D.4 saved connections on the App worker

December 12, 2026. Development started on clean master at
`cc7ba7e1dad26e044b3b2f931ddaef40847dd691` (PR #82). See the
[frozen plan](../releases/phase-2d-plan.md) and
[schema 2 evidence](phase-2d3-schema-migration.md). This step changes
repository wiring, not opening, migration, Drift snapshots or CLI syntax.

## Ownership and ordering

* [CoreStorage.connections](../../packages/meshchan_core/lib/src/repositories/connection_repository.dart)
  uses the existing handle for every operation. Use `save(content, id: ...)`
  for a full update, omit the ID to create, and use `read`, `delete`,
  `list(size: ..., after: ...)`, `lastUsed` and `restore` for direct access.
  An exclusive LocalId cursor continues ascending ID order. Restore reads
  the pointer and the matching row in one transaction. A dangling pointer
  yields no candidate. A missing singleton is corruption.
* **SQLite commit.** The [worker](../../apps/meshchan_app/lib/runtime/connection_worker.dart)
  serializes accepted database work on the existing queue. The confirmation
  carries the worker-local row revision and exact content. Core checks that
  content and updates the pointer in the same transaction. Withdrawal is
  control traffic. Before the final gate it marks the choice withdrawn and
  the transaction rolls back. From gate entry through commit settlement,
  withdrawal waits for the transaction outcome. A successful commit stands
  even if its reply arrives late. There is no compensating write.
* **Publication.** The [session](../../apps/meshchan_app/lib/runtime/connection_session.dart)
  requires a successful matching reply and a current choice. The source
  includes runtime generation, row ID and confirmation request ID. The root
  rechecks the BLE token. An edit or deletion suspends the matching target
  synchronously and withdraws a pending confirmation before dispatch.
  A known write failure can resume a still-valid published choice only.
  A lost reply leaves the result unknown until authoritative reconciliation.
* **Device admission.** Worker receipt fences the matching source before
  queueing SQL. The worker checks source and target at wired admission and
  at both BLE Prepare and Commit. A mutation retires a matching Prepare.
  After admission the attempt owns its captured parameters, target, lease
  and cleanup. The [root broker](../../apps/meshchan_app/lib/ble/ble_root_broker.dart)
  can retain the physical mapping for the exact preflight while removing the
  selectable token. Open still requires ordered Commit, a live mapping,
  matching scope, command-path evidence and valid deadlines. Quit drains
  accepted work before storage close, release acknowledgment and worker exit.

## Product API for 2D.5

Observe `runtime.changes` and read `runtime.connections`. Use `list` and
the latest `page.items` / `page.nextCursor` for the list. A mutation clears
the cached page. Reload it when appropriate. A caller may still receive a
superseded result, so render session state instead of installing old replies.
Use `read(id)` to open a candidate or `restore()` for startup prefill.
`lastUsed()` reads the committed reference independently. Keep saved TCP
content separate from the manual text controllers.

| State or action | Contract |
| --- | --- |
| Create, edit, delete | `save(content)`, `save(content, id: id)`, `delete(id)`. Observe `creating` and `changing(id)`. Handle each returned Future's scoped error. |
| Loading or pending | `phase` and nullable `candidate` supply the form. No execution authority. |
| Explicit use | `confirmTcp()`, `confirmUsb(path)` after Device Refresh, or `confirmBle(row.id)` after a fresh admitted Scan freezes. `confirming` has no target. |
| Confirmed | `target` and `source` are available together. Device Check and Diagnostics Start capture both. `useManual()` withdraws immediately and returns an optional acknowledgment Future. |
| Changing or invalidated | No target. Edits replace the candidate as pending. Deletion clears it. A lost BLE mapping invalidates the choice. |
| Failure or unknown | Inspect `failure`, the thrown `RuntimeFault` and runtime admission. Reconcile from storage after confirmed release when the runtime faults. Do not retry an uncertain write automatically. |

## Evidence

All SQLite files were disposable local fixtures. The tests used real worker
messages with barriers or held replies, controlled transports and BLE peers.

| Cases | Observation |
| --- | --- |
| Core CRUD, USE-03 | [Repository tests](../../packages/meshchan_core/test/repositories/connection_repository_test.dart) covered 51 same-name rows, an off-page restore, stale content, exact text and type replacement, collisions, corruption and close drain. Injected failures after create, update, delete and pointer SQL each rolled back. Reopen retained both original rows and pointer A. |
| Offline, Quit, unknown | [Process check](../../apps/meshchan_app/tool/check_runtime_process.py) observed busy in a competing process. Quit with an outstanding edit preserved the exact edited TCP row, including NUL and Unicode, and the original ID as pointer. The next process restored only that candidate. A dropped successful edit reply yielded requestUnknown. A fresh process saw the committed edit, deleted it and released ownership. The final process found zero rows, null pointer, null target and zero runs. Each normal shutdown reported release and exit with zero pending requests and ports. |
| RACE-01, 02, 05, 07 | [Session tests](../../apps/meshchan_app/test/connection_session_test.dart) held Open or cleanup, replies, forwarded starts and mutation execution. Admitted Check and recorded Ping each opened and closed once, producing zero and one runs respectively. Stale starts produced zero factories, opens or runs. Same-endpoint manual and unrelated saved controls each opened once. Delayed reads, discovery, restore, confirmation and duplicate replies did not replace newer state. A held confirmation never published during edit or deletion, even on failure. |
| RACE-03, 04, 06 | Manual replacement and [BLE invalidation](../../apps/meshchan_app/test/ble/saved_ble_withdrawal_test.dart) before the gate restored A. After commit they restored B. Holding root withdrawal past delivery of the successful reply also restored B. No saved target survived invalidation or reopen. Zero opens or runs. Gate tests also withheld settlement after granting commit and checked success and failure acknowledgments. |
| RACE-08, 09, BLE-08 | [BLE admission](../../apps/meshchan_app/test/ble/saved_ble_admission_test.dart) rejected four stale prepared starts with zero opens or runs, followed by one fresh successful Check each. Eight admitted cases held Commit and Open or Open alone across edit or deletion. Each opened once. Four Checks created zero runs and four Pings saved one run each. With ordinary evidence, eight requests across rescans and restart returned commandPathUnverified with zero connections and registrations. |
| DATA-01 | BLE fixtures checked stored runs and default export for token, discovery and configuration markers. [CLI History tests](../../apps/meshctl/test/business_history_test.dart) checked three saved transports, one controlled Open and Close, one persisted run, list, detail, export and stderr. The independent preset ID remained in the snapshot and stayed out of CLI output. |

Offline cases observed zero serial enumerations, transport factories, BLE
backend calls and runs before explicit discovery or execution. Serial Open,
DNS and socket exclusion were checked at the factory boundary and by tracing
the transport code. No system-wide DNS or Bluetooth instrumentation was used.
No GUI, hardware, migration replay, release build or full 2D.8 privacy and
bidirectional compatibility acceptance is claimed.

## Local checks

Used Flutter 3.50.0, Dart 3.14.0 and `/opt/homebrew/bin/python3` 3.15.3.
All final checks below passed. Run native-asset suites separately.

| Directory | Commands and results |
| --- | --- |
| Root | `flutter pub get --enforce-lockfile`, `flutter analyze --no-pub --fatal-infos`, `dart format --output=none --set-exit-if-changed` on all 33 changed Dart files, `git diff --check` and 12 local links checked |
| packages/meshchan_core | `dart analyze`, `dart run tool/check_schema.dart`, `dart test -r expanded test/saved_connection_test.dart test/repositories test/storage test/history` (323 before the additional async gate case), final repository tests (12), `dart test -r expanded` (414) |
| apps/meshchan_app | `flutter test --no-pub --concurrency=1 -r expanded` with the focused files below (162), then without file arguments (724) |
| apps/meshctl | `dart analyze`, `dart test -r expanded test/business_history_test.dart` (19), `dart test -r expanded` (335) |

From the App directory, repeat the focused tests with

```sh
flutter test --no-pub --concurrency=1 -r expanded \
  test/connection_session_test.dart test/ble/saved_ble_admission_test.dart \
  test/ble/saved_ble_withdrawal_test.dart test/runtime_test.dart \
  test/device_dispatcher_test.dart test/diagnostic_admission_test.dart \
  test/diagnostic_worker_test.dart test/ble/ble_start_admission_test.dart \
  test/ble/ble_recording_order_test.dart test/ble/ble_retained_reply_test.dart \
  test/ble/ble_device_check_runtime_test.dart
```

From the repository root, repeat the process check with

```sh
PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH" \
  /opt/homebrew/bin/python3 apps/meshchan_app/tool/check_runtime_process.py \
  --dart /opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart \
  --evidence-root "$(mktemp -d /private/tmp/meshchan-2d4.XXXXXX)"
```

The first sandboxed CLI attempt encountered loopback bind EPERM, storage
open errors and fixture timeouts. The first process check also encountered
`storage_open_failed` on the existing draft reopen. The cause of those open
errors was not isolated. A full unrestricted CLI rerun passed, and the
redundant failing sandbox run was stopped. The process check passed outside
the sandbox with fresh fixtures. Evidence and database files stay outside Git.

Final process evidence was retained under
`/private/tmp/meshchan-2d4-connection-final`. The ID receipt for the
edited row matched both the pointer and the restored candidate before
deletion (SHA-256 prefix `3ada7bd9b3edcede`). A new run generates a new ID.
