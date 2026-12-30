# Phase 2E.10 ordinary macOS guest trials

## Build and evidence

Host date December 30, 2026. The guest clock read December 27. The
[main record](phase-2e10-integration-regression.md) identifies the source.
The ten policy-signed launches used the same ordinary Release executable
and only an owned `--data-dir`. The two SHA-256 values matched the host
after every transfer. Deep, strict, all-architecture verification ran
before transfer and in the guest before launch.

| Binary | SHA-256 |
| --- | --- |
| Meshchan | `54e497924fd2bf4a6a860d87a126c359e7c6c7bc6d41e8411c164009bf260d03` |
| App.framework/Versions/A/App | `9a52518f8ec1df73fa8c2c903e32977bc473e9596a081811c7334393b15a3f18` |

Follow [startup](../macos-vm-gui-testing.md#automatic-start-and-reconnect)
and the [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
with `/opt/homebrew/bin/python3` 3.15.3. The first up timed out on
readiness. Check and a fresh up/check succeeded on macOS 27.2.1, SIP
enabled, console unlocked. The signed executor ran a temporary helper
copy with a window-position adjustment. The helper verified executable,
PID, arguments and foreground, and checked input ownership. The original
Xcode signature was used once for an empty fixture and a normal Quit before
the hardened policy signature was ready. That launch is excluded below.

Private evidence names below refer to the current run's `vm` directory.
See `actions.log`, `session.json`, per-launch hash files, AX snapshots,
screenshots, peer events and shutdown output. The private controller
extended the runner's fixture names. Each trial started in a distinct
directory. No fixture changed underneath an open owner.

## Guest TCP results

For each TCP fixture, copy a closed, empty schema 2 directory. Seed three
saved TCP configurations A, B and C for distinct guest-only loopback
sockets, pointer A, a default Ping profile and retention 1,000. Use
request, reply and task budgets of 1, 5 and 12 seconds for Ping, channel
3, a zero-byte route path and three bytes of text. Restore A pending, then choose
**Use this configuration**. The private C peer independently decoded
length-prefixed commands and recorded accepts and EOF through Quit.
It could bind without listening, withhold the query reply or complete the
two initialization exchanges using the
[fixture layout](../../apps/meshchan_app/tool/tcp_fixture.dart).
It answered the first queue read as empty and withheld send confirmation.
Bytes below include framing. A listening peer does not count DNS calls,
socket attempts that never reached accept, or internal Worker admissions.

| Fixture and expected boundary | Observation and evidence | Result |
| --- | --- | --- |
| Retry, allow a manual Check only after failed Open and release | Enable temporary DNS retry, Check with a bound non-listening socket, navigate and wait for Check again. Opening timed out at the 15-second initialization budget. The UI showed attempt 1 of 3, both cleanups succeeded, option reset. Enable listening and verify zero accepts. Click Check again. Check 2 succeeded, one accept, query and startup (24 bytes), one EOF, zero datagrams and runs. See optin, actual, beforeagain, successfinal. | PASS |
| Switch, keep A through dismissal and stop | Hold A's query with both Check budgets at 300 seconds. Dismiss B review with Escape. Focus returned with 300 intact, one accept, one query, no EOF. Review C at compact size, Stop and switch. A had cancel applied, both cleanups succeeded and one EOF. C was pending, then explicitly selected. Both pages warned of unresolved ownership. Final traffic stayed at A's one query (5 bytes), no B or C accepts, no run. Pointer C persisted. See reviewB, stillactive, reviewC, pendingC, confirmedC, blocked. | PASS |
| Cancel, stop directly at the held query | Press Cancel check after the peer logged the query. One accept, one query (5 bytes), one EOF, no run. Canceled during initialization, both cleanups succeeded, related diagnostics blocked. See active, canceled, blocked. | PASS |
| Ping, passive navigation followed by an explicit first recording | Confirmation, History, retry opt-in and Preview left the listening peer at zero accepts. Missing content gave invalid_input, retained as the last request error at Quit. Supplying text produced a valid preview. Start and record gave one accept, query, startup, one read and one datagram (73 bytes total), one EOF. No local OK or PONG. A single settled sendFailed run retained requestTimeout, successful cleanup and no recovery date. The UI listed registration, logical, two intermediate cleanup commits and one final cleanup commit. See validpreview, result, detail, related, retained. | PASS |
| Ownership, a released Check followed by Ping on the same runtime | With retry enabled, a two-second initialization budget expired during Open. Wait for release and enable listening. Start Ping independently. Runtime 1 showed Ping 1 on lease 2, separate from the labeled failed Check 1. The previous attempt's budget message remained under Previous Check on Device. One accept, four commands including one datagram (73 bytes), one EOF and one settled requestTimeout send failure. See released, submitted, active, compact, previous. | PASS |

In the exploratory **Again** launch the listener was enabled while Check 1
was still opening. That Check succeeded (one accept, two commands, 24
bytes, EOF, no run). The button lookup failed because Check again was
unavailable. The independent Retry trial above waited for the actual
terminal state. An early poll there and another in Ownership also preceded
release. Both continued on the same owner without repeating the action.
No temporary DNS classification follows from these guest observations.

## Desktop, export and storage

- **PASS, Desktop and Reopen.** Review the original draft preedit image
  and focus JSON, then each deferred Save, navigation and Quit image and
  focus record before committing. Simplified Pinyin showed marked
  `zhong wen` and first candidate 中文. The candidate panel partly covered
  the line after the warning shifted it. Matching foreground and field
  PIDs, composition, candidate and selection [9, 0] persisted. Space
  committed 中文. Command+S saved. Restored ABC input appended `abc`.
  Continue editing and Undo returned to 中文. Append again, close the
  window and press Escape. The body and selection [5, 0] survived.
  Command+Q and Save persisted revision 2. A new launch on a closed copy
  displayed the same revision and focused body 中文abc. Command+comma
  opened Settings. Both copies had the same full draft ID and zero runs.
- **PASS, layout and attribution.** Frames measured 800 × 632 and
  1100 × 882 for 600 and 850 points of content height. Inspect Ping
  outcome, compact, compactdetail2 and widedetail, plus Switch reviewB,
  reviewC and confirmedC. Scrolling exposed long detail and the related
  action warning wrapped above the disabled Start. The wide Ownership
  capture caught registered Ping awaiting its result and the compact
  capture showed the finished Ping. The exact admission and held-cleanup
  instants at both sizes require the widget tests. The guest did not
  measure AppKit delivery latency.
- **PASS, Ping export.** Read this run from history retrieved the same
  full ID and logical time (16:19:41.337982 UTC). A prior empty page
  snapshot remained separate from that detail. Escape in the native Save
  panel left job 1 generated, writer unadmitted and unpublished. Use
  Go to Folder to select the empty owned working directory, verify the
  selected directory and save with a fresh name. Job 2 reported admitted
  and published. Refresh showed the row. The single JSON run preserved
  the original ID, end time, false acceptance flag, zero duplicates and
  null RTT. See panel, canceled, chosen, published, refreshed and the
  private output. The initial incomplete preview did not create a run.
- **PASS, dev2 and pr79.** Launch on separate complete schema 1 app-first
  copies. Browse Device and History and Quit. Read-only SQLite after exit
  found schema 2 and quick_check ok. All original rows compared equal,
  including IDs and exact text. In source order, draft counts were 1/1,
  profiles 2/3, settings 1/1 and runs 1/4. Both had zero connections and
  a null pointer. See legacy.log and each historywide capture.

Each policy launch emitted exactly one ready report, released owner,
exited Worker, zero pending requests, receive ports and maintenance
failures. The controller checked OS exit before collecting closed files.
All six peer jobs logged completion. The executor exited zero, active lock
absent. The controller disconnected and the initially paused guest was
suspended again. These trials observed no remote execution or RF state.

## Independent checks

**PASS.** For Desktop, Ping, Switch, Again, Retry, Cancel and Reopen,
the private checker first read the closed SQLite database in read-only
mode. It checked integrity, schema, complete IDs, exact draft revisions
and text, saved rows, settings, last-used pointer and run set as applicable.
It then made a complete copy and launched two successive independent
CoreStorage readers on that copy, closing each before the next. Both
matched the expected draft rows, connection IDs, pointer and run IDs.
Both generated the same run summaries as the native export in Ping,
including the full result and cleanup. All other six histories were empty.
See the seven PASS entries in `vmread.log` and per-fixture expected and
Core JSON files. An initial direct Dart invocation lacked SQLite native
assets and a mapping flag was unsupported. The successful reader used
`dart run` inside the App package. The publication also passed a recursive
field allowlist and the interop privacy scan. The negative control
distinguished a prohibited host key from a valid host failure-domain value.

The separate Ownership trial also passed closed SQLite inspection and two
successive Core reads. See `ownership.log` and the two Ownership Core
JSON files. The extra Ping belongs only to that trial.
