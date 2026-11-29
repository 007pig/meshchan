# Phase 2B.3 product CLI TCP integration

## Baseline and scope

The November 29, 2026 run started from an unmodified `master` tracking
`origin/master` at `6183a63978ddb411106c09579293096812070a26` in
`007pig/meshchan`. GitHub showed PR #64 merged at that commit, and
`git ls-remote origin refs/heads/master` returned the same SHA. The checkout
includes the 2B.2 implementation at `92a4197765cec5b25d902826a85a8932608a9cd3`.
This run covers the 2B.3 worktree changes on that base. [PR #64](https://github.com/007pig/meshchan/pull/64)

The CLI now selects USB or TCP explicitly for `info`, `watch`, and the four
finite datagram leaves. The selector checks option presence, preserves the
USB path or TCP host spelling, and validates the entire TCP port string
before admission. The default Link factory creates the transport. The CLI
retains the existing Session, finite task, Core recording, and cleanup
owners. `ports` and `port-check` are serial diagnostics.

Info and Watch ready project the exact USB path or a typed TCP connection.
Info success waits for actual cleanup. Watch duration starts at ready, and
Watch has no inbox consumer. TCP datagram results, failure projections,
diagnostics, History, and safe export carry no target fields. The CLI and
SQLite schemas both remain at version 1. [CLI interface](../cli.md#connection-selection) ·
[TCP contract](../protocol/tcp-transport.md#product-cli-contract)

## Verification boundaries

- Parameter tests exercise six dispatch paths and both datagram constructors.
  Spies observe storage selection, storage open, transport creation, signal
  registration, and serial diagnostics before an invocation can admit work.
  Session tests compare USB and TCP snapshots and gate transport and signal
  cleanup independently. [Connection tests](../../apps/meshctl/test/connection_cli_test.dart) ·
  [Session tests](../../apps/meshctl/test/session_cli_test.dart)
- Recorded and unrecorded tests exercise each datagram leaf with both USB and
  TCP values. Controlled boundaries cover explicit/default profile resolution,
  registration failure and cancellation during commit, held transport release,
  SQLite reopen, real signal-source cancellation after database close, and
  independent save, cleanup, output, and maintenance facts. The recorded mode
  uses actual SQLite and the production Core admission path. [Business tests](../../apps/meshctl/test/business_datagram_test.dart) ·
  [Signal tests](../../apps/meshctl/test/datagram_storage_signals_test.dart) ·
  [Failure precedence tests](../../apps/meshctl/test/datagram_failure_priority_test.dart)
- The CLI loopback suite drives the default factory with an owned IPv4 listener.
  It checks query/start, Watch ready and duration, finite sends and inbox reads,
  delayed OK plus exact PONG, response expiry with a held FIFO read or an
  outstanding OK, responder PONG, safe initialization failures, and peer-side
  EOF on a single connection. The delayed OK case observes both inbox entries
  before releasing OK. The negative cases withhold OK or the earlier read
  until the response clock expires. [Loopback tests](../../apps/meshctl/test/tcp_cli_loopback_test.dart)
- The Python smoke drives the actual product entry points on owned sockets.
  It checks the fixed host frames, peer-side EOF while the peer is still owned,
  and the number of connections. The signal cases send SIGINT or SIGTERM after
  accept and DEVICE_QUERY while the peer is withholding DEVICE_INFO. The
  relocated recording case uses a separate SQLite directory, then matches the
  run across product History and safe export. [Smoke runner](../../tool/smoke_cli.py) ·
  [TCP process cases](../../tool/smoke_cli_tcp.py)

## Environment and reproduction

The host was macOS 27.2.1 (26B131), arm64, with Apple Clang 21.0.0
(`clang-2100.4.1.1`). Flutter 3.50.0 stable reported framework
`ab2912035e160d9cad6306df307576da6128ebdb` and engine
`371f77202a73e8dff57a8b3bff75bca55c090aee`. The same installed SDK supplied Dart
3.14.0. Python was stable 3.15.2 at `/opt/homebrew/bin/python3`. Dependency
resolution uses the single root lockfile. Validation used approved local
execution for system-assigned loopback ports because the default sandbox
refused `127.0.0.1:0` binds and Flutter launcher cache writes.

Use these paths for the recorded commands, with a new evidence directory on
each run. The case-specific database and bundle paths must belong to the run.

```sh
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
PY3=/opt/homebrew/bin/python3
EVIDENCE=$(mktemp -d /tmp/meshchan-2b3.XXXXXX)

"$FLUTTER" pub get --offline --enforce-lockfile
"$PY3" tool/check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10
(cd apps/meshctl && "$DART" test --concurrency=1 --reporter expanded)
(cd packages/meshcore_link && "$DART" test --concurrency=1 --reporter expanded)
(cd packages/meshchan_core && "$DART" test --concurrency=1 --reporter expanded)
(cd packages/meshchan_core && "$DART" run tool/check_schema.dart)
"$FLUTTER" analyze --no-pub --fatal-infos
git ls-files -z --cached --others --exclude-standard -- '*.dart' | \
  xargs -0 "$DART" format --output=none --set-exit-if-changed

(cd apps/meshctl && "$DART" build cli --target=lib/src/meshctl.dart \
  --output="$EVIDENCE/native/cli")
(cd packages/meshcore_link && "$DART" build cli --target=example/serial_transport_check.dart \
  --output="$EVIDENCE/native/observation")
(cd apps/meshctl && "$DART" build cli --target=tool/datagram_acceptance.dart \
  --output="$EVIDENCE/native/acceptance")
"$PY3" tool/smoke_cli.py --expected-version 0.1.0-rc.1 --dart "$DART" \
  --cli-bundle "$EVIDENCE/native/cli/bundle" \
  --observation-bundle "$EVIDENCE/native/observation/bundle" \
  --datagram-acceptance-bundle "$EVIDENCE/native/acceptance/bundle" \
  --evidence-directory "$EVIDENCE/process"
"$PY3" -m unittest discover -s tool -p '*_test.py'
git diff --check
```

## Results

The local evidence directory is `/tmp/opencode/meshchan-2b3.xTG0lT/`.
The saved `run-final.sh` records the final command lines, including the
targeted test paths and JSON reporters. `final-status.tsv` records exit
statuses for the sequential final run. An early macOS Gatekeeper prompt held
the installed `dartaotruntime` at startup. Source process checks and direct
source-runner checks proceeded while the prompt was pending. The installed
compiler subsequently resumed, and the final run used the standard Dart
test and build commands.

| Gate | Result and evidence |
| --- | --- |
| Locked resolution and product identity | Passed. `locked.log` and `identity.log`. Root lockfile, product version `0.1.0-rc.1`, and App build 10 retained. |
| Focused CLI regressions | Passed, 202 tests, including 12 default-factory TCP loopback cases. `final-targeted.log` and `final-targeted.ndjson`. |
| Full CLI | Passed, 326 tests, including real process signal tests and development peer compatibility. `final-cli.log` and `final-cli.ndjson`. |
| Full Link | Passed, 345 tests. `final-link.log` and `final-link.ndjson`. |
| Full Core | Passed, 364 tests. `final-core.log` and `final-core.ndjson`. |
| SQLite schema and static checks | Schema 1 and generated helpers passed. Flutter analysis reported no issues. Dart format checked 246 files with zero changes. `final-schema.log`, `final-analyze.log`, and `format.log`. |
| Native builds | Three fresh `dart build cli` commands passed for product, serial observation, and synthetic datagram acceptance. `final-native-*.log` and `native-bundle-sha256.txt`. |
| Product process smoke | Passed, 124 checks on macOS. The 13 owned TCP attempts each accepted one connection and observed client EOF. `smoke.log` and `process/process-checks.json`. |
| Python tools | Full suite passed, 749 tests. The three directly affected suites passed again after the smoke fixture correction, with 21 tests. `final-python.log` and `rerun-*.log`. |
| Documentation and source files | Passed Markdown fences, tables, and local links, plus UTF-8, LF, final newlines, and diff whitespace. `source-validation.log`. |

Both `dart run bin/meshctl.dart` and the native product executable initialized
over TCP and completed a finite send after the peer's OK. Each entry point
also returned 130 and 143 for actual signals during initialization wait, 69
for peer disconnect, and 74 for failed final stdout. The relocated executable
ran with the complete bundle and an external working directory. Its recorded
TCP send committed registration, logical, and cleanup saves. Separate product
History and safe export invocations reopened the same SQLite directory and
verified the same settled run through their address-free schemas.

The first smoke attempt used timeout rejection cases without a connection
selection. The corrected cases supply an explicit path to isolate budget
validation. The successful rerun used the same final binaries. The existing
Linux-only enumeration checks were inapplicable on this macOS host. Remote
CI and other platforms were outside this local run.

### Review follow-up

The TCP parser now retains every occurrence of both connection options and
requires exactly one of each. The six-command regression matrix and both
datagram constructors cover an invalid value followed by a valid duplicate,
valid duplicates, and a trailing comma. Before the fix, the six command
spies reported unexpected transport construction or data directory selection.
The TCP smoke runner now captures both child streams throughout the exchange.
A child that writes 1 MiB to each stream before announcing readiness timed
out with the old runner and completed with both captures after the fix.

Review logs are in `/tmp/opencode/meshchan-2b3-review.aG6B8K/`. The same Flutter
3.50.0 SDK and its bundled Dart 3.14.0 were used. Python 3.15.2 ran from
`/opt/homebrew/bin/python3`.

- The affected CLI, session, business, TCP loopback, and development peer
  test files passed all 165 tests. `dart-after.log` and `dart-after.ndjson`.
- The delivery environment and version suites passed all 15 Python tests.
  `python-delivery.log` and `python-version.log`.
- A fresh product bundle built successfully. Four actual native invocations
  rejected duplicate TCP options with exit 64 and empty stdout. The workspace
  analyzer reported no issues, and format and diff checks passed.
  `native-cli.log`, `native-duplicate.log`, `analyze.log`, and `format.log`.
- The shared smoke passed all 124 checks with the fresh product bundle and
  the previously built serial observation and synthetic datagram acceptance
  bundles. All 13 owned TCP attempts observed client EOF with one connection
  each. Source and AOT SIGINT/SIGTERM, disconnect, and broken stdout checks
  passed, along with relocated TCP recording, History, and safe export.
  `smoke.log` and `process/process-checks.json`.

### Pre-PR validation

The final reviewed source was validated on the same macOS arm64 host using
Flutter 3.50.0, its bundled Dart 3.14.0, and Python 3.15.2 from
`/opt/homebrew/bin/python3`. The sequential runner, exit statuses, and logs
are under `/tmp/opencode/meshchan-2b3-pr.I6aJZf/` in `run-pre-pr.sh`,
`status.tsv`, and the named gate logs.

- Locked offline dependency resolution and the product identity check passed.
- Full CLI, Link, and Core suites passed 326, 345, and 364 tests. Each ran with
  `dart test --concurrency=1 --reporter expanded` in its member directory.
- Schema 1 and generated helpers, workspace analysis, and Dart format passed.
- Fresh native builds passed for the product CLI, serial observation, and
  synthetic datagram acceptance. The shared smoke passed 124 checks using
  those three complete bundles, including relocation and 13 owned TCP
  attempts with one connection and client EOF each.
- The full Python tool suite passed 750 tests with
  `python3 -m unittest discover -s tool -p '*_test.py'`.
- Markdown, local links, UTF-8, LF, final newlines, and diff whitespace passed.
  `source-validation.log`.

## Handoff

App TCP work covers explicit selection and local display, worker-owned
attempts, admission and release, Cancel, normal Quit, and recorded and
offline regressions. The controlled deployment still needs the exact
openHop service, ownership and shared inbox evidence, and live RF on the
qualified topology. Owned loopback and synthetic protocol responses only
establish the local software behavior. They cannot establish remote
quiescence or reply ownership after a local close. The
[first deployment ledger](phase-2b1-tcp-contract.md#first-deployment-qualification)
retains its pending cases. GUI, signing and release, real USB, and real
openHop/RF operation are outside this CLI step.
