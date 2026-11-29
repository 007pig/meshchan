# Phase 2B.2 TCP transport implementation and validation

## Source and environment

The November 29, 2026 run started from a clean `master` worktree tracking
`origin/master` in `007pig/meshchan`. The source base was
`a07c9d23bc57f72f00a17c93ceb38a178500f426`, the merge of PR #63 at
`647bffafbbc130fa3421ba648cb308ad83047121`. Both commits are ancestors of the
starting HEAD. The run exercised the 2B.2 worktree changes over that HEAD.
[PR #63](https://github.com/007pig/meshchan/pull/63) ·
[Frozen contract handoff](phase-2b1-tcp-contract.md#handoff-to-2b2)

The host was macOS 27.2.1 (26B131), arm64, with Apple Clang 21.0.0
(`clang-2100.4.1.1`) selected on the command-local PATH. Flutter 3.50.0 stable
at `/opt/homebrew/share/flutter` reported framework `ab2912035e160d9cad6306df307576da6128ebdb`
and engine `371f77202a73e8dff57a8b3bff75bca55c090aee`. Tests used its bundled
Dart 3.14.0 at `/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart`.
Python checks used `/opt/homebrew/bin/python3`, stable 3.15.2. Locked resolution
used the existing cache. The default command sandbox rejected an IPv4 loopback
bind with `EPERM` and prevented the Flutter launcher writing its startup
cache. The approved validation run used IPv4 loopback and system-assigned
ports. Test peers, input, and inbox entries were owned fixtures.

## Adapter and factory

- The synchronous default factory now returns a fresh, unopened adapter for
  every `TcpTarget`, including equal targets. Its signature and barrel exports
  are unchanged. The existing USB builder receives the exact path and the
  configured `appCompletionQueries` policy. BLE keeps its typed synchronous
  refusal. [Factory](../../packages/meshcore_link/lib/src/transport/companion_transport_factory.dart)
- `TcpTransport` requires a subscriber and invokes `RawSocket.startConnect`
  once with the verbatim host and separate port. The attempt observes both the
  connector and socket Futures, including errors during handoff. Cancel settles
  logical open promptly. A late connection task is canceled and still observed.
  A late socket remains with the old attempt and is closed without a reader.
  [Adapter](../../packages/meshcore_link/lib/src/transport/tcp_transport.dart)
- The native reader stays unpaused. A per-attempt serial decoder emits complete
  frames into an asynchronous single-subscription stream. The write path copies
  and encodes first, attempts a nonblocking write, and advances by the accepted
  count. Short or zero writes rearm one-shot readiness. The send Future succeeds
  after all encoded bytes have been accepted by `RawSocket.write`.
- Inbound termination disables further I/O and starts release. It separately
  publishes prior frames and then the inbound error and done, or clean done. A
  stalled send and sends submitted during that interval wait for notification
  delivery or an explicit owner close, pause, or cancel. The native release
  Future is shared and waits for connector ownership and every transferred
  socket's `RawSocket.close()` and installed reader cancellation. Cleanup faults
  are recorded separately. An unresolved connector or release Future keeps
  cleanup pending, and a cleanup error reports unconfirmed release.

Session, reception, and task production code reuse the existing contracts.
The default startup delay is zero, the request budget is five seconds, and
the initialization budget is 15 seconds, including open. Finite tasks retain
their own earlier deadline and monotonic checks. PING retains its response
clock from before send submission. [TCP contract](../protocol/tcp-transport.md) ·
[Session](../../packages/meshcore_link/lib/src/session/meshcore_session.dart) ·
[Finite tasks](../protocol/diagnostic-tasks.md)

## Controlled I/O and loopback evidence

| Group | Observations |
| --- | --- |
| Factory and open | Factory instances and streams are independent. Controlled I/O counts zero acquisition before open, one exact `(host, port)` call, and a reader before successful open. The actual refusal path uses the non-listening client port of a held IPv4 loopback connection and checks the safe `transport` result at `opening`. USB delegation, wrapper lifecycle, initialization policy, and BLE refusal remain covered. |
| Framing and writes | Controlled input splits markers, headers, and bodies, coalesces frames, and mutates source buffers after reads. It checks 1/176-byte content, 179-byte envelopes, 1024/1025 noise, invalid lengths 0 and 177, partial EOF, read faults, EOF fallbacks, and one terminal outcome. Controlled writes count exact offsets and accepted bytes across partial and zero returns, reject invalid content and overlap before I/O, and check the copied buffer and one-shot readiness. Loopback independently decodes host wire bytes on the server. |
| Stop and actual release | Tests hold the connector task, a transferred socket, native close, and reader cancellation independently. They inject refused and late errors, task-cancel failure, readiness-disable failure, socket-close failure, and reader-cancel failure. They verify continued cleanup, shared close identity, and prompt logical settlement. Pause, cancel, and reentrant close exercise delivery with held native settlement. A local stop with partial input produces no synthetic truncation. |
| Session ordering | A partial send receives a single input chunk containing `MSG_WAITING`, a matching OK, an invalid outer length, and a later frame. Session observes the push and records the matching OK before classifying the framing fault. The command facts show that local write acceptance was incomplete. A stalled zero write with clean EOF yields `disconnected`. Adapter tests observe frames, error, done, and stalled and racing send settlement, with zero additional writes. A prior write failure or local stop keeps its own cause, and Session retains a separate cleanup failure. |
| Session, reception, and tasks | Controlled tests check both reply/write arrival orders, the first matching initialization response, competing timer callback order, deadlines without progress resets, and a finite budget expiring during open. The actual default factory and loopback exercise query/start, bounded FIFO, asynchronous push, matching ERR, malformed inner protocol, clean EOF, exact binary send, 174-byte channel receive, and reception lease exclusion until a dispatched read settles. Finite Ping covers delayed OK, exact PONG, response timeout while acceptance is pending, and cancellation. Responder covers an exact PONG, OK, and its response bound. Both fixtures count one connection or command dispatch per attempt. |

Actual TCP tests await the adapter or Session close and separately observe EOF
on the peer's owned socket. Fixture disposal cannot satisfy that peer assertion.
The socket close Future, subscription cancellation, local write acceptance,
Session or task result, and peer observation are independent evidence. A test
watchdog only detects a stalled test. Loopback Ping exercises its clock through
the existing monotonic `elapsed` seam while using real TCP I/O. Controlled
Session tests exercise actual Dart timer callback ordering with `fake_async`.
Native write backpressure, cleanup
failures, and delayed connector ownership are exercised with the controlled
facade. The acquired-socket guarantee covers the transfers observed by the
adapter. The SDK owns address candidates it never transfers.

[Factory tests](../../packages/meshcore_link/test/companion_transport_factory_test.dart) ·
[Adapter tests](../../packages/meshcore_link/test/tcp_transport_test.dart) ·
[Session race tests](../../packages/meshcore_link/test/tcp_session_test.dart) ·
[Loopback tests](../../packages/meshcore_link/test/tcp_loopback_test.dart)

## Reply ownership fixtures

The 23 ownership cases use ordinary Companion frames. Fixture instrumentation
records command dispatch, reply generation, enqueue, destination, observed
disconnect, local release, and synthetic inbox consumption. An unassociated
frame provides an ordered delivery fence where a test needs to show that B
remains pending. The ownership label stays in the fixture's audit events.

| Scenario | Positive control | Negative control |
| --- | --- | --- |
| Old request still running | A's generation happens after B is pending. A's OK or ERR stays bound to retired A. The fixture also holds B at each initialization reply. | Routing through the current client lets A's OK complete B or A's ERR reject B's send or initialization. The genuine B response is still held. |
| Old reply already queued | A's reply enters A's queue before replacement and is discarded with that writer. | Moving the queued reply to B delivers a foreign frame during initialization or a B command. An unassociated observation still records failed isolation. |
| Check then Diagnostic | Check finishes query/start and closes with independent peer EOF and remote quiescence. New B owns its initialization and binary operations. | A deferred Check `SELF_INFO` can satisfy B's startup before B's real reply despite completed Check cleanup. |
| Retry after A times out or is canceled | An external fixture gate waits for independently verified remote quiescence, or the endpoint binds late replies to A. | Local release alone admits B while A's work can still complete. A's OK can satisfy B. |
| Cross-interface inbox activity | Independent inboxes preserve B's entry while B holds its local receive lease. | Another simulated interface consumes the shared entry. B's local lease cannot protect the remote queue. |
| Late local events | A owns delayed connector/socket cleanup and stale readiness, timer, and subscription events. B's Session and socket are independent. | A deliberately premature fixture admission can produce a correct B result while A's release remains unconfirmed. |

The negative-control verdict is `unconfirmed` when server-side attribution or
release evidence fails. A raw Session success or rejection on that path is
the expected type-matching behavior. It cannot establish reply ownership, and
local close cannot establish that deferred remote work has ended.
[Fixture cases](../../packages/meshcore_link/test/tcp_ownership_test.dart) ·
[Fixture instrumentation](../../packages/meshcore_link/test/support/tcp_ownership_fixture.dart) ·
[Qualification rules](../protocol/tcp-transport.md#reply-ownership-and-acceptance-scenarios)

## Review and reproduced failures

The independent read-only review checked connector handoff and late Future
observation, write readiness and offsets, read and cancellation reentry, and
native versus public release barriers. The bundled VM's `_NativeSocket.write`
can return zero and schedule a `SocketException` with the operation message
`Write failed` on the native event stream. The adapter now recognizes that
specific SDK write error during a pending write and settles it through the
write Future. Generic socket errors retain the input termination path. The
tests use the SDK-shaped event and a lookalike generic error. The adapter test
verifies that the SDK-shaped fault reaches send before stream done, with no
public frame-stream error. Safe errors omit endpoint, native exception text,
and frame bytes. The SDK's mapped socket Future also has an immediate error
observer through connector handoff.

A temporary mutation settled the interrupted send immediately on inbound
termination and disabled the SDK write discriminator. Four focused tests
failed as expected. Session lost the matching fact for the second completed
response, clean EOF became `transport`, the native write fault became `read`,
and the raw adapter delivered send-abort between frames one and two. The
original source was restored before final validation. The first synthetic
run also exposed a test-harness interaction with the SDK's shared no-op
cancellation Future under `fake_async`. The native facade fixture now returns
an observed cancellation Future in its own zone. Session tests that need to
observe the SDK's public observer cancellation cross one event turn
without advancing virtual budgets.

## Commands and evidence

The validation logs and machine-readable test output are saved locally under
`/tmp/opencode/meshchan-2b2-final/`. The temporary regression mutation has its
own `/tmp/opencode/meshchan-2b2-negative-mutation.log`.

Commands below use `DART`, `FLUTTER`, and `PY3` for the absolute installed
tool paths recorded above, and `EVIDENCE` for the local evidence directory.
Test and native build commands ran sequentially. The saved `run-validation.sh`
has the complete argument list and `status.tsv` records exit codes. The saved
`run-link-review.sh` includes the added write ordering assertion, source-bound
refusal fixture, and equal-target factory check. It also reruns Link analysis
and the workspace format gate.

| Working directory | Command | Outcome and evidence |
| --- | --- | --- |
| Repository root | `$FLUTTER pub get --offline --enforce-lockfile` and `$PY3 tool/check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10` | Passed. `locked.log` and `identity.log`. |
| `packages/meshcore_link` | `$DART test --concurrency=1 --reporter expanded --file-reporter json:$EVIDENCE/focused-final.ndjson test/companion_transport_factory_test.dart test/tcp_transport_test.dart test/tcp_session_test.dart test/tcp_loopback_test.dart test/tcp_ownership_test.dart` | Passed, 86 tests, including 11 owned loopback tests and 23 ownership tests. `focused-final.log` and `focused-final.ndjson`. |
| `packages/meshcore_link` | `$DART test --concurrency=1 --reporter expanded --file-reporter json:$EVIDENCE/link-final.ndjson` and `$DART analyze --fatal-infos` | Passed, 344 tests and zero analyzer findings. `link-final.log`, `link-final.ndjson`, and `link-final-analyze.log`. |
| `apps/meshctl` | `$DART test --concurrency=1 --reporter expanded --file-reporter json:$EVIDENCE/cli.ndjson` | Passed, 290 tests. `cli.log` and `cli.ndjson`. |
| `packages/meshchan_core` | `$DART test --concurrency=1 --reporter expanded --file-reporter json:$EVIDENCE/core.ndjson` | Passed, 364 tests. `core.log` and `core.ndjson`. |
| `apps/meshchan_app` | `$FLUTTER test --no-pub --concurrency=1 --machine` | Passed, 282 tests. `app.log`. |
| Repository root | `$PY3 apps/meshchan_app/tool/check_device_process.py --dart "$DART"` and `$PY3 apps/meshchan_app/tool/check_diagnostic_process.py --dart "$DART"` | Passed, four device and five diagnostic process cases. `device-process.log` and `diagnostic-process.log`. |
| Repository root | `$FLUTTER analyze --no-pub --fatal-infos` and `git ls-files -z --cached --others --exclude-standard -- '*.dart' \| xargs -0 "$DART" format --output=none --set-exit-if-changed` | Passed, zero analyzer findings and 244 formatted inputs with zero changes. The format set includes new files. `analyze.log` and `format.log`. |
| `packages/meshchan_core` and repository root | `$DART run tool/check_schema.dart` and `$PY3 -m unittest discover -s tool -p '*_test.py'` | Passed, schema 1 and generated helpers match, and all 748 Python tests passed. `schema.log` and `python.log`. |
| `apps/meshctl` and `packages/meshcore_link` | `$DART build cli --target=lib/src/meshctl.dart --output=$EVIDENCE/native/cli` and `$DART build cli --target=tool/datagram_acceptance.dart --output=$EVIDENCE/native/datagram` in CLI. `$DART build cli --target=example/serial_transport_check.dart --output=$EVIDENCE/native/serial` in Link. | All three builds passed. `native-cli.log`, `native-serial-probe.log`, and `native-datagram-probe.log`. |
| Repository root | `$PY3 tool/smoke_cli.py --expected-version 0.1.0-rc.1 --dart "$DART"` with the three temporary bundles | Passed, 101 process checks. Source and AOT exercised five datagram scenarios. Source, AOT, and relocated CLI checks committed and reopened owned SQLite data. `cli-smoke.log` and `native-bundle-sha256.txt`. |
| Repository root | `git diff --check`, `git diff --cached --check`, `git diff --no-index --check /dev/null <new-file>` and the Python source check | Passed. Whitespace, UTF-8, LF, and final newlines for all 15 changed and new files. Markdown tables and fences and 338 local links or anchors across five documents. `source-validation.log`. |

The regression uses source code and isolated native CLI smoke bundles. Signed
macOS product builds, installer and distribution verification, remote CI, VM
GUI, real USB, production Companion access, and live RF were outside this run.

### Ownership fixture teardown follow-up

The ownership fixture previously waited for all Session close Futures before
disposing its listener and peers. When release stayed pending, the test body
could time out while teardown waited for the same Future. The fixture now
limits the Session wait and still attempts endpoint disposal in `finally`,
with a separate teardown timeout. The ownership tests also bound their
separately registered reception and controlled Session teardown waits.

The new regression holds a Session release Future pending, triggers the
fixture's teardown timeout, and confirms that the connected client sees EOF
and the pending accept ends. The fixture peer records disposal as a failure
to observe client EOF. The first run with the old teardown behavior ran out
the regression's outer watchdog. With the fix, `dart test --concurrency=1
--reporter expanded test/tcp_ownership_test.dart` from `packages/meshcore_link`
passed all 24 tests. Targeted `dart analyze --fatal-infos`, format, and source
checks passed. This follow-up exercised the test fixture on owned loopback.
Logs are in `/tmp/opencode/meshchan-2b2-review-fix/`.

## Handoff

- CLI target parsing and dispatcher wiring follow the frozen TCP interface
  contract. Host verification includes cancellation, safe output, USB
  compatibility, all datagram leaves, and recording before transport creation.
- App target selection, admission, and local result display remain USB-only.
  Add the worker-owned TCP attempt, exercise held connector and cleanup
  through Cancel and normal Quit, and verify that the product gate waits or
  quarantines appropriately. Check stale acknowledgments, frozen target,
  both transport directions of the gate, and recording and History regressions.
- Qualify the exact controlled openHop service, build, ownership policy, inbox
  and RF path in a separately authorized test window. The existing ledger
  still records pending real deployment verification. The first deployment
  requires a literal IP or verified single-address resolution, or separate
  evidence for overlapping candidates. GUI, signed product, and live RF
  acceptance belong to those later steps.
  [First deployment ledger](phase-2b1-tcp-contract.md#first-deployment-qualification)
