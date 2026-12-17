# Phase 2D.9 integration regression

December 17, 2026 · [Frozen cases](../releases/phase-2d-plan.md#acceptance-matrix) ·
[Upgrade guide and handoff](../releases/phase-2d-delivery.md)

**Phase 2D is complete within its defined scope.** The signed App upgrade
in the guest, storage interoperability, TCP loopback, software regression
tests and [USB-08 on the host](#host-acceptance) passed.

The ordinary worker passed BLE-08 in software. The conditional refusal
check on physical BLE hardware remains `NOT_RUN` because this run lacked
scan authorization and a designated BLE target. BLE-10 passed as a
[historical review](#historical-review). Phase 2F retains the physical
qualification work, including successful Check and recording in the
ordinary App. These results establish neither remote command completion
nor deployment readiness. No new build was distributed.

[Run ledger and corrections](#run-ledger-and-corrections) ·
[Machine-readable observations](phase-2d9-receipt.json)

## Source and evidence

`gh pr view 87 --json state,headRefOid,mergeCommit` and `git fetch origin master`
confirmed the merge of `16f4f6168e5b1026d6d5b7dd5be08a1f6d69a684`.
Local HEAD and origin/master were both `20dcb1be91bcfd80ddf4143dd420989a43c9d55a`,
tree `50783b3c138931a75143892451332d020b93fc8f`. The checkout was clean
at build start. Work on `phase-2d9-integration-regression` changes tests,
verification tools and documentation only. No product input, generated
schema, lockfile, entitlement, admission rule or default changed.

Private root **W** is `/private/tmp/meshchan-2d9.30idAc` on the test Mac.
Names below are relative to W unless linked to the repository. Keep raw
screenshots, local AX text, synthetic endpoints, fixtures and command logs
private. `status` has group, launcher PID, exit code and elapsed seconds.
`env`, `build`, `tests` and the corresponding `*.log` files retain commands
and output. The [case index](#case-index) uses those groups and the process
tables below. A PASS applies only to the named layer. Uninstrumented
counters are unknown. In particular UI observations cannot count resolver,
factory, serial or native Bluetooth calls.

| Item | Observed |
| --- | --- |
| Host | macOS 27.3 26C62 arm64, Xcode 27.3 27C47, Apple Clang first, Flutter 3.50.0 ab2912035e, Dart 3.14.0, `/opt/homebrew/bin/python3` → `/opt/homebrew/opt/python@3.15/bin/python3.15` 3.15.3 |
| Guest | Identity-checked VirtualMac2,1, macOS 27.2.1 26B131, SIP enabled. Existing signed executor, strict SSH, guest input only |
| Ordinary local Release | `apps/meshchan_app/lib/main.dart`, 0.1.0-rc.1+10, `org.meshchan.meshchan`, arm64 and x86_64, ad hoc signature, no team, empty signed entitlement dictionary. Guest ran arm64 |
| Meshchan executable SHA-256 | `0ae5784ebf9a777fe02749c24d12d5e382c688c0499e721f2705054343d3501c` |
| App.framework/Versions/A/App SHA-256 | `9149118c0d32f63ec365ee58212ab2afa5389b1fc67f73aca3b3ebfc841ba2d4` |
| CLI compilation inputs / executable | `a9f1ea5d83983a6ccb86334c96520721bc4b5d3a6b59bfcea7cc1683e43dded5` / `0ca7c80b4f31dd53369425c2eb057aa1ef65a45d2bc4d24c39f5398f355c6781` |
| CLI bundle lib/ | `liblibserialport_plus.dylib` SHA-256 `b75428ddb91053974c0ec45bf2a0207d4b840dbae711cd62a4e751d8457f9c2c` and `libsqlite3.dylib` SHA-256 `25bcc2da4d154c4bf6d0f516cfc66f257cf13d68a8aad94e45255c446258e5d9` |

`environment.log`, `config.log`, `xcode.log`, `sign.log`, `verify.log`,
`app.log` and `hashes.log` identify the local build. Strict deep
all-architecture signature verification passed before transfer, on every
deployment and again after exit. `deployed.log` and `compare.log` match
the two hashes and each collected database to its guest copy. See
`compat/schema-compatibility.json` for all CLI inputs and library hashes.

## Signed desktop upgrade

Each row used a distinct private `--data-dir`, executable, cwd and logs
under the guest product runner. Arrows below mean a **complete closed
copy**. App and CLI ownership on the same physical directory is covered
separately in [interoperability](#interoperability). The host CLI also
opened the collected copy of C directly. Every App used the normal entry
point. Only C omitted the passive observation flag. Each session has a
`session.json` entry under its group and per-mode AX snapshots, screenshots
and `app.stdout`. `steps` gives action order and host timestamps.

| Session, group/mode | PID | Source → observed after normal Quit | SQLite SHA-256 prefix |
| --- | ---: | --- | --- |
| A · vm/ReleaseDevice | 1569 | Fresh `gui-seeds/app-first/pr79`, v1 → v2, 4 runs, zero saved, null pointer | `c708ba2af2ff` |
| B · vm/Release | 3415 | A → 1 TCP record, matching pointer, 4 runs | `7b8031a33330` |
| C · vm/ReleaseDiscard | 5651 | B plus one CLI-created Ping preset → same selection, 5 runs | `8e8bb67fe225` |
| D · offline/ReleaseDevice | 8856 | C → same ID, name changed, 5 runs | `7a19167fe66c` |
| E · offline/Release | 10455 | Closed `ble/saved-ble-denied-eDaP9C` → same hint and pointer, 0 runs | `aeabe88e4314` |
| F · offline/ReleaseDiscard | 11208 | D → manual copy, two saved rows, original pointer, 5 runs | `87736fe08560` |
| G · delete/Release | 13109 | F → removed spare then selected TCP, zero saved, null pointer, 5 runs | `397fedb3a7d2` |
| H · delete/ReleaseDiscard | 13775 | G → no candidate or selection, 5 runs | `397fedb3a7d2` |
| I · delete/ReleaseDevice | 14306 | `usb` from controlled Refresh and confirmation → same path and pointer, 0 runs | `fea43d9114b1` |

For all nine, Command-Q, OS PID absence, `settled` and `finish` passed.
The last report had `quitPhase=ready`, `owner=released`,
`resourcesReleased=true`, `workerWasSpawned=true`, `workerExited=true`,
`pendingRequests=0`, `receivePorts=0` and null error. The GUI report
does not expose a separate `canExit` value. Each executor exited 0.
The VM helper checked the exact process, bundle, arguments, window and
foreground, with native field focus and selection for typing. All eight
passive sessions reported `registered`, `offlineReady` and `beforeQuit` in
order, each uninitialized, authorization unknown, central and peripheral
allocations both 0. No active scan was included.

1. **A, PASS.** Before launch `sqlite3 -readonly` found v1 and four
   runs. The pristine main file SHA-256 was
   `21e17c3f6bb3b18a260569dc301d4e5b11abd3663be8e7f17523575ebd26f5e8`.
   Drafts displayed the Chinese text, emoji and two lines. History showed
   the Listen and the completed Send with failed cleanup. Profiles listed
   three presets. Device showed no saved connections or selected port.
   See `draft.png`, `history.json`, `profiles.json` and `device.json`.
   H also displayed the original default Send in `settings.json`.
   Independent read-only inspection compared every old column including
   CRLF, revisions, JSON, timestamps, profile references and settings,
   and checked physical version, integrity, foreign keys and singleton
   selection. The old port hint created no configuration.
2. **B, PASS.** Device → Manage connections → New connection → TCP.
   In the Name field Control-Space and physical guest letter keycodes
   produced underlined `zhong wen`. Reviewed original `preedit.png` and
   `preedit-focus.json` before Space. Both PIDs were 3415, source
   SCIM.ITABC, selection [9, 0], first candidate 中文, no obstruction.
   Natural Space committed 中文 at [2, 0]. Restored US and typed a suffix.
   Other owned field pastes did not count as IME input. Save connection →
   Open showed pending. Use this configuration showed the selected saved
   row. See `pending`, `used` and `events-saved`. No accept.
3. **C, PASS.** Copied B to `preset`. Source meshctl added only a Ping
   preset, leaving the Send default intact. Device showed the original
   endpoint pending and Diagnostics requested confirmation. Reapplication
   still produced zero accepts (`events-applied`). Check 1 showed the
   synthetic node, protocol 14, Session closed and both cleanup results
   succeeded. `afterCheck.json` showed four rows. Refresh preset choices,
   select Ping, choose Hex, enter the four fixture bytes, Preview parameters,
   then Start and record. `preview.json` and `result.json` show attempt 1,
   lease 2, local OK, matching Pong, exact bytes, successful round trip,
   committed registration, logical and final cleanup saves. Intermediate
   cleanup writes refer to the same run.
4. **C, PASS.** `events-afterping` shows ready 0/0, Check 1/0, EOF
   1/1, new Ping 2/1, matching reply 2/1, EOF 2/2, complete and exit 0.
   The guest peer required DEVICE_QUERY and APP_START only for Check,
   even with an inbox notification. Ping added read and send opcodes
   10 and 62. The peer validated the channel, IDs, route and bytes,
   echoed nonce and request ID in Pong, delayed OK and waited for client
   EOF twice. The separate worker gate inspected the still-occupied
   interval before OK. No inference about RF.
5. **C → D, PASS.** Opened Diagnostics → History, selected the settled
   Ping and exported all five rows to a new file via the native save sheet
   in C's owned root. `detail.json`, `panel-focus.json`, `destination-focus.json`
   and `exported.json` document the selection, destination and publication.
   The new run `90da77e68edc5000ed16ea48aff0261d` matched SQLite, App,
   AOT CLI list and show, native summary and CLI export. The App detail
   displayed the distinct preset ID. CLI and summary omitted it. The
   original four rows were unchanged. D restored the same ID pending.
6. **D–I, PASS within scope.** At 800 × 720, inspected pending hints,
   compact controls and the long rename. D canceled edit and deletion,
   entered manual mode directly, reopened and confirmed the saved row,
   then renamed it. F changed transport and returned. Both manual forms
   were empty. Typing the same address manually and saving a copy left the
   selection manual. G confirmed the renamed original, deleted the spare
   without losing selection and deleted the selected original. H reopened
   empty. E and I visited Device, editor and Diagnostics with no selected
   row. E offered Scan, I required Refresh. The producers used controlled
   discovery. Selected USB and BLE deletion used software tests only.
   See `pending.png`, `blocked.json`, `editor.png`, D `manual.png` and
   `renamed.png`, F `mode.png` and `copied.json`, G `other.json` and
   `deleted.json`, H `empty.json`.

## Case index

The first table covers all 17 direct cases. A–I refer to the sessions
above. Software evidence uses `flutter.log` with the linked test names,
`gate-*.log` and the dedicated subdirectories. The [USB tests][usb],
[TCP tests][tcp], [saved widgets][saved], [BLE widgets][ble-ui],
[BLE lifetime][life], [BLE admission][admission], [session][session] and
[action tests][actions] exercise actual selection state with controlled
inputs. Device and Diagnostics consume the current target and source.
A saved source binds generation, configuration ID and confirmation request.
A manual target has no saved source. A held commit reply cannot publish
an invalidated choice.

| Case | Result and boundary |
| --- | --- |
| USE-00 | PASS A–I passive navigation and software. Restore only reads local state. No invocation of Refresh, DNS connector, Connect, Scan or authorization on that path. Native allocation counts above. No OS DNS trace. |
| USE-01 | PASS D/F manual TCP, [saved widgets][saved] and [BLE widgets][ble-ui]. Same endpoint and Save as new preserved the prior pointer. USB/BLE temporary choices came from controlled current lists. |
| USB-02 | PASS I plus USB-02 and saved widgets. One controlled enumeration and one committed click produced the seed with zero Opens or recordings. On restart exact path pending, no selected target or enumeration. |
| USB-04 | PASS [USB-04][usb]. Delete the selected row even with a same-path spare. Matching pointer cleared atomically. Normal restart restored neither target, source nor candidate. Native deletion NOT_RUN. |
| USB-08 | PASS on the host with Companion USB v1.19.0-a292187. See [host acceptance](#host-acceptance). |
| TCP-02 | PASS B → C → D. Original host and port pending. Check and Start unavailable for prefill. Reapplication required. |
| TCP-04 | PASS G → H and [TCP tests][tcp]. After selected deletion the list and matching pointer cleared. Reopening yielded no prefill or target. |
| TCP-07 | PASS injected unreachable domain. Save, restore and apply reached zero resolver/connector entries. One connector entry per explicit domain Check. Safe failure, prior successful information and committed selection survived. Gate reusable, zero recordings. |
| TCP-09 | PASS empty-history worker and independent reader below. C is separate supporting GUI evidence. |
| BLE-02 | PASS E and [BLE widgets][ble-ui]. Restored local hint only. No old advertising row, device, token, scan generation, target or command-path evidence carried over. |
| BLE-04 | PASS controlled selected deletion and normal restart in [BLE widgets][ble-ui]. No matching pointer, candidate or target. No extra discovery or connection. Physical deletion NOT_RUN. |
| BLE-07 | PASS [lifetime][life], [widgets][ble-ui] and [admission][admission]. Admitted rescan, mode change, Bluetooth off, authorization loss, adapter reset, missing mapping and session retirement invalidated the old token. Late discovery events could not authorize it. Pointer persisted, zero connections from invalidated tokens. |
| BLE-08 | PASS ordinary worker without evidence on first selection, fresh rescan and new session. Refused before Commit. Current physical control NOT_RUN. |
| BLE-09 | PASS three software processes below. Positive evidence came only from the scoped fixture. |
| BLE-10 | PASS retained hardware review only. See [historical review](#historical-review). |
| RACE-01 | PASS [four widget combinations][actions] and controlled [BLE barriers][admission]. Details below. |
| DATA-01 | PASS [matrix](#interoperability), desktop peer, error and privacy checks. Local forms and private test receipts intentionally retain fixture inputs. |

The remaining 31 cases are grouped by shared evidence. PASS here refers to
the rerun software tests and any named guest observation.

| Cases | Result and specific checks |
| --- | --- |
| USE-02, USE-03 | PASS G, [actions][actions], [BLE lifetime][life] and [repository tests][repo]. Deleting a spare preserved the selection. Failed create, edit, confirm another item and delete last-used each preserved prior rows and pointer on reopen before explicit successful retry. Safe notices. A still-valid published choice can resume after failure. Invalidated choices stay retired. |
| USB-01, USB-03, USB-09 | PASS [USB tests][usb] and [saved widgets][saved]. Local Save alone selected nothing. Two Refresh actions produced two enumerations. Counts of confirmation requests/commits went 1/1 → 2/1 → 2/2. Even a free gate and the same sole row left both actions blocked before click and publication. Through reselection zero factories, Opens or recordings. Subsequent Ping then Check gave two factories, Opens and closes and one recording. |
| USB-05, USB-06, USB-07 | PASS [USB tests][usb]. Missing, changed spelling, failed and superseded lists could not substitute a path. Temporary alternate left storage unchanged. Explicit edit required a fresh list and click. Replayed old success and failure could not replace the new source. |
| TCP-01, TCP-03, TCP-05 | PASS B/C/F and [TCP tests][tcp]. Local saved confirmation wrote the pointer, no early connection. Direct valid manual input selected a target without writing it. |
| TCP-06, TCP-08 | PASS [TCP tests][tcp], [widgets][saved], D/F. Invalid field blocked use and Save. Both ways out of pending showed empty manual fields before typing. |
| BLE-01, BLE-03, BLE-05, BLE-06 | PASS [BLE widgets][ble-ui]. Offline Save created no manager. One explicit Scan per requested list. Wait for completion or Stop and release, then click a current row. Same-name rows remained distinct. Empty rescan offered retry, never a fallback by hint, RSSI or position. Zero connection attempts for selection. |
| RACE-02, RACE-03, RACE-04 | PASS [session][session] and [actions][actions]. Delayed reads, discovery and success/failure replies could not replace newer choices. Worker withdrawal before commit kept the old pointer. Commit first preserved the new pointer across manual withdrawal without publication. |
| RACE-05, RACE-06, RACE-07 | PASS [session][session], [actions][actions] and [BLE withdrawal][withdrawal]. Edit/delete blocked stale use on admission. Root invalidation prevented publication even after worker commit. Held replies through pending or failed mutation required fresh confirmation. Reopen followed actual commit order. |
| RACE-08, RACE-09 | PASS [BLE admission][admission]. Both request kinds, both mutations and three message barriers below. |
| MIG-01, MIG-02, MIG-03 | PASS both schema 1 producers and all opening orders, rollback, retry and real dev.2 rejection below. |
| MIG-04, MIG-05 | PASS offline CLI handoff, missing endpoint refusal and explicit B only, per producer below. |
| DATA-02 | PASS [projection checks][projection], `results/widget.json` and C. Profile attribution stayed local. Five widget reopens checked 13 run appearances. |

## Independent operations

### Empty TCP history

`tcp/saved.stdout.jsonl` and `tcp/inspect-saved.stdout.jsonl` are the
[saved process](../../apps/meshchan_app/tool/saved_tcp_process.dart)
and independent reader. The driver reclaimed its temporary directory.
Real RuntimeController, default worker, default TCP transport and CoreStorage
ran without GUI. Save and Open had no target, source or pointer. Setup
confirmed then quit. A new session restored pending, reapplied and read
the selected pair for each operation. The listener provided the comparison
endpoint. The free-gate checkpoints verified the pointer.

| Checkpoint | Accepts | Client EOF | Committed registrations | History |
| --- | ---: | ---: | ---: | ---: |
| Reapplied | 0 | 0 | 0 | 0 |
| Check 1 released | 1 | 1 | 0 | 0 |
| Ping 1 settled and released | 2 | 2 | 1 | 1 |
| Quit and inspect | 2 | 2 | 1 | 1 |

The first two columns are peer observations. Registration is from committed
worker saves, History from storage. Last row carries forward final peer and
registration counts. The reader found one settled run
`227b6aa45273a2ba4a4ea892d6ff382f`, safe export and `pendingRestore=true`.
[Protocol checks](../../apps/meshchan_app/tool/tcp_process.dart) validated
the initialization-only exchange, new Ping connection, exact matching
reply, occupied gate and absent logical result before local OK, then local
acceptance, successful round trip and cleanup. The manual exercise's six
EOFs and three runs are separate.

### BLE processes

[Saved control tests][ble-ui] compared Prepare with the confirmed source
and resolvable token, valid Check options or previewed Ping and free gate.
Each of the three selection epochs refused both requests with the visible
`commandPathUnverified` reason. Zero downstream Commit, factory, Open,
connection, registration and new run. The software peer counted connections
and observed registrations at creation. Each separate PID prepared a saved
selection, shut down, restored pending, scanned and explicitly selected
again. No positive case inherited a Check from setup.

| Directory under ble/ | PID | Connection attempts | Registered at create | Independent reopen |
| --- | ---: | ---: | --- | --- |
| saved-ble-denied-eDaP9C | 86139 | 0 | [] | 0, ordinary refusal |
| saved-ble-check-k1y109 | 86324 | 1 | [0] | 0, first initialization and cleanup |
| saved-ble-ping-O509RI | 86546 | 1 | [1] | 1, first Ping, exact Pong, settled |

Each `recorded-receipt.json` reported released/exited and zero ports and
pending requests. [reopen-saved](../../apps/meshchan_app/tool/ble_recorded_storage.dart)
and `ble/*-reopen.log` checked the existing file, saved ID digest, hint,
pointer, presets and run set. The Ping summary matched
`e590f9929000d7b1efb11fed4c7db495`. Ordinary software denial, manual
first-start and the full recorded suite have separate evidence roots.

### Admitted work and release

The action fixture initially points to A and explicitly selects B, the
active record for this test. It observes the actual target at a held Check
Open or a held recorded transport close. For each of Check/edit,
Check/delete, Start/edit and Start/delete, the test captures the attempt
ID and verifies the source ID, mutates through Device, checks the immediate
block, then observes the committed state before releasing the barrier.
The attempt and target stay fixed. Each case had one confirmation and
commit, one factory, one Open and one close. Check had zero record calls
and rows. Start had one call and one settled row. Gate or operation release
preceded the last blocked check. After Quit a new Core handle found the
same ID with updated name and pointer, or no B and a null pointer.
The [session tests][session] also cover replacement addresses. The widget
reopen is in-process. `runtime/` provides a separate process handoff.

With [BLE Commit barriers][admission], changing the saved source before
worker acceptance refused the held Commit and released Prepare before
cutoff with zero Opens and registrations. After worker acceptance,
holding both root Commit and Open or only Open retained the captured
mapping until release. Each admitted Check opened once with no run.
Each Start registered before the single Open and sent one Ping. Mutation
blocked further requests through release. [Connection UI polling][poll]
was unchanged from #87. The after-commit manual case explicitly advanced
to one millisecond before deadline. Timeout cases advanced the deadline.

`device/` separately covered delayed Cancel acknowledgment, blocked cleanup,
a directory contender and independent reopen. `diagnostic/` and `recorded/`
covered recording lifecycle and cleanup faults. A result, Cancel reply or
fault-child reclamation alone was never counted as a normal release.

## Interoperability

PASS `core2.log` independently, then `interop.log`, `results/events.jsonl`
and `results/widget.json`. The [matrix](../../tool/check_phase2d_interop.py)
uses fresh AOT and production worker paths. The original manifest SHA-256
is `e586409be766607cb9e5d9a28a39c2fe631597a7806aadcaf45aab5c2f5130d3`.
The verified legacy production input digest is
`1d7a076872c41292fe470203cdcd211ec3be6b21fd648b53194353a40c9ed7ad`.
The compatibility build passed all eight checks. The CLI bundle was
checked against current sources and its whole runtime inventory.

| Producer | Historical source and original run IDs |
| --- | --- |
| dev2 | `e237be5c2fb9e4fd1cf2f2c26717582f34a5e757` · `fc027a74f1334e1f51bcddae3c6642b1` |
| pr79 | `12c644769e2afcdec15f9b1949694031ba19f3eb` · `df19aa0294feca85b11f79038b94f05b`, `d19f94e4ae4229bf668bce22fce7cdd4`, `4a8b93241b801f6440d6d3608a057d43`, `04be720a2442cfcb0c7d2827b55ac9f1` |

The following PIDs identify the first matrix. Each row operated on its
own copy per producer, except that MIG-04 and MIG-05 continued on the
App-first directories. Expected refusals are child statuses. The driver
returned 0.

| Sequence | dev2 | pr79 |
| --- | --- | --- |
| App holds → busy AOT 69 → AOT takeover | 88639 → 88674 → 88675 | 89316 → 89369 → 89370 |
| Controlled runCli holds → busy App → App takeover | 88679 → 88743 → 88784 | 89384 → 89417 → 89483 |
| Uninstrumented AOT first → App | 88808 → 88809 | 89544 → 89545 |
| Before-commit fault → AOT retry → old client 74 | 88873 → 88965 → 88974 | 89596 → 89644 → 89652 |
| App saves A → AOT draft list → pending App | 89064 → 89196 → 89197 | 89736 → 89776 → 89777 |
| Omitted endpoint 64 → explicit B 0 → pending App | 89223 → 89224 → 89232 | 89848 → 89849 → 89857 |

Both contenders reported `data_directory_busy`. The App acquired no
ownership. Normal release allowed the other product to open the existing
directory. Before retry an independent reader found version 1, original
schema objects, columns and rows. Retry migrated to 2 with zero saved
records and one null pointer. The real dev.2 CLI accepted both controls
and rejected both upgrades with `unsupported_database_version`. Main
file, WAL, SHM and journal presence and hashes were unchanged by refusal.
Core validation and historical replay compared old rows and output,
checking UTC microseconds and generation bounds before excluding only
`exportedAt`. Physical schema is 2. CLI JSON/NDJSON and diagnostic
summary versions remain 1.

Each omitted endpoint left both peer counts and run increments at zero.
With the same independent Ping preset and explicit B, accepts A/B were
0/1, Ping/EOF 1/1 and rows changed 1 → 2 and 4 → 5. A remained pending.
[CLI entry tests](../../apps/meshctl/test/saved_target_interop_test.dart)
separately counted zero storage, registration, factory and serial calls
on missing or invalid input, then one storage open, registration and
factory for B. Direct info/watch, ports and port-check retain their
storage-free paths. AOT evidence comes from processes, peers and disk.

Privacy checks compared the five input-backed widget reopens with
1 + 2 + 4 + 5 + 1 = 13 History appearances, including repeated old runs.
The general Flutter run skipped the input-dependent test. The
matrix supplied the databases (widget PID 90071, exit 0 in the first
matrix). [USB failure and retry](../../apps/meshchan_app/test/saved_usb_privacy_test.dart),
write faults, validation failures, transport errors and BLE denials kept
their safe classifications. Checks include local positive controls,
configuration IDs and names, hints, endpoint and port, discovery metadata,
token, evidence, raw payload and route markers. The preset reference is
allowed in `stored_runs.profile_id`, `DiagnosticRun.profileId` and App
**Saved profile ID**. Saved connection references never belong in the
snapshot. [Desktop checks](../../tool/check_phase2d_desktop.py) compared
the two exports and all five CLI details to persisted facts, scanned
the App detail and generic streams and required the App TCP cleanup
scope `not_required` for host subscriptions. CLI TCP retains its distinct
`succeeded` expectation. The native export timestamp was
`2026-12-17T06:15:12.095229Z`, within the observed export action and
publication interval. Test-only receipts and editor captures remain local.

## Host acceptance

**USB-08 PASS, December 17 follow-up.** The original run lacked a
designated path. The operator then specified an exact callout path and
reported flashing official Companion USB 1.19. At checkout `d327a98` the
complete ordinary Release above passed strict all-architecture verification
at `W/usb08/Meshchan.app` with both hashes unchanged. All three launches
used that directory's parent as cwd and the same new private database.
Follow [host setup](../development.md#reusable-macos-gui-fixture-and-input-setup)
and [finite checks](../testing.md#finite-device-checks-1d6). Run once per
session, waiting for normal exit before each independent read.

```bash
cd "$W/usb08"
"$PWD/Meshchan.app/Contents/MacOS/Meshchan" --data-dir="$PWD/fixture"
sqlite3 -readonly fixture/meshchan.sqlite 'PRAGMA quick_check; PRAGMA foreign_key_check; SELECT count(*) FROM stored_connections; SELECT id, name, transport, port_path, id=connection_id FROM stored_connections, stored_selection; SELECT count(*) FROM stored_runs;'
```

Computer Use drove the host Device window. PID 61234 started with no
ports listed. Refresh returned four entries. The operator-designated one
was a USB JTAG/serial debug unit (VID 12346, PID 4097). Manual selection
and **Save manual settings as new** created 0819. Open invalidated the
list. A second Refresh left the target empty until **Use port** on the
exact path. The App showed Selected for this session. Command+Q released
ownership. PID 64624 restored the name and path with no ports listed or
opened and no target. Only after Refresh and another explicit exact click
was Check available. These are UI observations, without native call tracing.

| Check on PID 64624 | Request / initialization / startup | Observation (UTC) |
| --- | --- | --- |
| 1 · normal | 5 s / 15 s / 0 ms | At 09:24:31 the App reported Heltec V4.3 OLED, v1.19.0-a292187, build 03-Dec-2026, protocol code 14 and app target 3. Closed, Cancel false, Session and host observer cleanup succeeded. The short open fell between samples. The next Check acquired the port. |
| 2 · Cancel | 5 s / 90 s / 60000 ms | Initializing, both cleanups pending, FD 16u observed at 09:25:12. Cancel check applied to Check 2. Canceled during initialization, closed, both cleanups succeeded, handle absent at 09:25:27. |
| 3 · normal Quit | 5 s / 90 s / 60000 ms | Reacquired FD 16u at 09:25:40. Still initializing with both cleanups pending immediately before Command+Q. Normal ready shutdown, OS exit 0 and no serial owner before reopening. The shutdown receipt reports aggregate release, without a separate terminal UI result for each cleanup. |

Only the in-session GUI options changed for checks 2 and 3. A parallel
`lsof -nP -a -p "$pid" /dev/cu.…` loop sampled the designated node with
a 250 ms sleep. Its last sample was active before exit. Separate callout
and dial-in handle checks found no owner before PID 67317 or after its
exit. That last launch again showed 0819, the same saved path, no listing,
no target and no enabled Check. It exited via Command+Q.

Each PID exited with status 0, ready, resources released, worker exited,
owner released, zero pending requests and zero receive ports. After each
OS exit the read above returned ok, no foreign key errors, one USB row,
the same ID and matching pointer, and zero runs. All three projections
matched byte for byte. No inbox read, RF test, settings change or firmware
authentication was performed. The private sibling archive `usb08.tar.gz`
(SHA-256 `194091639019691416ae346e58b7654568edaecf83a0672d93f108864174ebb4`)
contains the full bundle, process arguments, logs, port samples, closed
fixture, readbacks and transcribed UI observations.

**Current ordinary BLE hardware NOT_RUN.** No current physical test
target and scan authorization were supplied. Discovery, authorization,
selection, refusal, native Connect and recording on this build remain
unmeasured on hardware. Resume with an authorized identifiable test
device on the host. Verify ordinary evidence is absent, scan explicitly,
select a fresh row and exercise valid Check and previewed Start refusals.
Confirm closure and zero runs independently. No engineering RF, pairing,
reset or command-path proof was enabled.

## Historical review

**BLE-10 PASS for offline review.** Rechecked both committed JSON files
and [the retained hardware archive procedure](phase-2c10-integration-regression.md#offline-verification-of-retained-hardware-evidence).
`archive` and `archive.log` record jq assertions, SHA256SUMS verification,
strict deep signatures, executable and AOT comparisons and byte-identical
regenerated engineering receipt. Both archived bundles are ad hoc signed
universal builds. Neither is the current Release.

- [Ordinary receipt](phase-2c9-ble-host-receipt.json), clean `3639c44`,
  `org.meshchan.meshchan`. Manifest
  `3d829647e512abde77d2f861464dd3abfd24658279c5b08e3ffb44fa6d3c66bb`,
  170 entries, matching tree inventory. Passive startup, active Scan and
  permission, selection, Check and Start denial, and Quit during Scan.
  Independent SQLite checks found zero runs. Native dispatch counts were
  unknown. Retain the earlier invalid preview and nonpassive result after
  deliberate Scan. Positive ordinary Check remains unverified. First
  positive ordinary recorded Start has a historical operator waiver only.
  Independent boot observation is incomplete. `A-PENDING-01` and
  `A-MIRROR-01` remain NOT_RUN.
- [Engineering receipt](phase-2c9-ble-engineering-link-receipt.json),
  `30748a0` plus staged entry, `org.meshchan.ble.channelaudit`. Manifest
  `d830ed7814f7773872a54eb6b363981491ca90a3e0f7cf15bf18becd49924df2`,
  111 entries. Staged source manifest and Darwin subset hashes matched.
  GATT, Session readiness, both short Ping/Pong directions and receive-stage
  Cancel/Quit release apply only to that setup. Retain RF-role failure
  outcomes during cancellation. No ordinary recording ID.
- [Capacity](phase-2c4-ble-gatt-transport.md#acceptance-disposition)
  remains a historical FAIL at ATT MTU 176. Expected inbound 174 bytes,
  received 173. TX Read of 174 bytes remains unconfirmed. Scan, a new
  connection, local release and fixed waits prove no remote disposition.


## Reproduce

Run the following groups from the repository root in Bash. Use new paths.
The groups below consolidate the recorded invocations. The private run
retains separate logs and statuses so a failure in one group did not
discard other evidence.

```bash
set -eu
umask 077
PY=/opt/homebrew/bin/python3
FLUTTER=/opt/homebrew/share/flutter/bin/flutter
DART=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$DART"):/opt/homebrew/share/flutter/bin:/opt/homebrew/bin:$PATH"
W=$(mktemp -d /private/tmp/meshchan-2d9.XXXXXX)
S="$W/samples"
T=apps/meshchan_app/tool
CLI="$W/compat/cli/bundle/bin/meshctl"
git rev-parse HEAD 'HEAD^{tree}'
git status --short
sw_vers
uname -m
xcodebuild -version
xcrun --find clang
"$PY" --version
"$PY" -c 'import sys; print(sys.executable)'
"$FLUTTER" --version
"$DART" --version
shasum -a 256 pubspec.lock > "$W/lock.before"
"$FLUTTER" pub get --enforce-lockfile
shasum -a 256 -c "$W/lock.before"
"$PY" -B tool/check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10
(cd packages/meshchan_core && "$DART" run tool/check_schema.dart)
for member in packages/meshcore_link packages/meshchan_core apps/meshctl; do
  (cd "$member" && "$DART" test --concurrency=1 -r expanded)
done
(cd apps/meshchan_app && "$FLUTTER" test --no-pub --concurrency=1 -r expanded)
"$PY" -B -m unittest discover -s tool -p '*_test.py'
third_party/bluetooth_low_energy_darwin/tool/test_meshchan_ble_native.sh
"$FLUTTER" analyze --no-pub --fatal-infos
"$DART" format --output=none --set-exit-if-changed "$T/desktop_tcp_peer.dart" \
  apps/meshchan_app/test/{connection_actions,usb_selection}_test.dart
```

```bash
for gate in runtime device diagnostic tcp history ble_scan ble_bridge; do
  "$PY" -B "$T/check_${gate}_process.py" --dart "$DART" --evidence-root "$W/$gate"
done
for mode in recorded first-start ble; do
  flags=()
  case "$mode" in
    first-start) flags=(--first-start-sequence) ;;
    ble) flags=(--saved-first-start-sequence) ;;
  esac
  "$PY" -B "$T/check_ble_recorded_process.py" --flutter "$FLUTTER" \
    --dart "$DART" "${flags[@]}" --evidence-root "$W/$mode"
done
"$PY" -B tool/schema1_samples.py generate "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/core"
mkdir "$W/compat"
"$PY" -B tool/check_schema_compatibility.py --build-products --dart "$DART" \
  --build-directory "$W/compat" --expected-version 0.1.0-rc.1
"$PY" -B tool/verify_schema2.py --samples "$S" --copies "$W/core" --dart "$DART" --cli "$CLI"
"$PY" -B tool/check_phase2d_interop.py --samples "$S" --copies "$W/matrix" \
  --dart "$DART" --flutter "$FLUTTER" --cli "$CLI" \
  --legacy-cli-dir "$W/compat/schema-compatibility/dev2-source/apps/meshctl" \
  --ble-evidence "$W/ble" --evidence-root "$W/results"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
"$PY" -B tool/schema1_samples.py copy "$S" --destination "$W/gui-seeds"
(cd apps/meshchan_app && MESHCHAN_USB_RESTORE_FIXTURE="$W/usb" \
  "$FLUTTER" test --no-pub --concurrency=1 -r expanded test/usb_selection_test.dart)
```

```bash
(cd apps/meshchan_app &&
  "$FLUTTER" build macos --no-pub --release --config-only &&
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
    -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$W/derived-release" COMPILER_INDEX_STORE_ENABLE=NO build)
APP="$W/derived-release/Build/Products/Release/Meshchan.app"
codesign --verify --deep --strict --all-architectures "$APP"
codesign -d --verbose=4 --entitlements :- "$APP"
"$PY" -B tool/check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10 --app "$APP"
shasum -a 256 "$APP/Contents/MacOS/Meshchan" "$APP/Contents/Frameworks/App.framework/Versions/A/App"
"$DART" compile exe "$T/desktop_tcp_peer.dart" -o "$W/peer"
```

### Guest sequence and desktop evidence contract

Follow the [product runner](../macos-vm-gui-testing.md#meshchan-product-ui-runner)
with a logged-in, unlocked, identity-checked guest. Use `vm.py connect`
and `check` with private configuration. Keep credentials outside evidence.
Use `host.py --config "$CFG" --evidence "$W/vm" prepare` and its `launch`,
`action`, `settled` and `finish` commands, or the same Product methods.
The retained `ui.py`, `service.py`, `closed.py` and `steps` record the
actual calls. The following actions also work with the public runner.

- For A use `launch ReleaseDevice "$APP" --fixture-source "$W/gui-seeds/app-first/pr79" --verify-passive-ble`.
  Use `action ReleaseDevice nav Diagnostics` then `click History`.
  Quit with `key q command`. Require PID absence and `settled ReleaseDevice`
  before reading or transferring its fixture. Use B and C as in the table.
  Finish after C. Use fresh evidence directories for D–F and G–I.
- Transfer the [standalone peer](../../apps/meshchan_app/tool/desktop_tcp_peer.dart)
  to a new private guest directory outside all App fixtures. Run
  `./peer >events 2>err` there before B. Preserve the exit code separately.
  Use its `endpoint` file as the decimal port with guest `127.0.0.1`.
  Keep the same process through C. Capture the events file before B,
  after B and after reapplication as `events-before`, `events-saved` and
  `events-applied`. Each must still contain only ready. Immediately
  before Check create `allow-check` in the peer directory. Capture
  `events-aftercheck` after the first EOF. Immediately before Start create
  `allow-ping`. Save the final events followed by the decimal exit code
  on its own line as `events-afterping`. Preserve `endpoint` privately.
  Each accept has a 25-minute limit and protocol waits use the TCP
  fixture watchdog. Runner deadline is 30 minutes per group. A timeout,
  extra connection, missing EOF or failed peer invalidates the run.
- Use the exact AX row label for Open, Edit and Delete. Use Scenario.state
  to retain B `pending.json` and `used.json`, C `pending.json`,
  `blocked.json`, `applied.json`, `check.json`, `afterCheck.json`,
  `result.json` and `detail.json` at the named checkpoints. Keep the
  generated `meshchan-summary-*.json` in C's product root. Use the
  reviewed native preedit procedure before any natural Space commit.
- Verify signatures and collect deployment digests independently. Save
  `deployment.json` keyed by A–C mode, each with numeric `pid` and
  `executable`, `aot` and `database` SHA-256 strings. Use only a closed
  database. The offline verifier compares these observations with pinned
  inputs. It cannot itself observe OS exit or check a live signature.
  Disconnect the executor's SSH session after finish.

Create the preset **between B and C** and use `preset` for C's
`--fixture-source`. Keep the default unchanged.

```bash
cp -R "$W/vm/Release/fixture" "$W/preset"
"$DART" run apps/meshctl/bin/meshctl.dart --data-dir "$W/preset" profile create \
  --name=fixture-ping --operation=ping --task-timeout=15 --timeout=7 \
  --send-channel=3 --receive-channel=2 --route-descriptor=0xff \
  --local-id=1 --peer-id=2 --response-timeout=4 --json > "$W/preset.json"
```

After C closes, verify storage independently and collect CLI projections.
Use the pinned hashes recorded before deployment and sample use. For this
run they are in the build and interoperability tables above.

```bash
d="$W/vm/ReleaseDiscard/fixture"
sqlite3 -readonly "$d/meshchan.sqlite" 'PRAGMA user_version; PRAGMA integrity_check; PRAGMA foreign_key_check; SELECT count(*) FROM stored_runs;'
"$CLI" --data-dir "$d" history list --json > "$W/page.json"
for id in $(jq -r '.items[].runId' "$W/page.json"); do
  "$CLI" --data-dir "$d" history show --id "$id" --json > "$W/$id.json"
done
"$CLI" --data-dir "$d" history export > "$W/cli-export.json" 2> "$W/meta.json"
"$PY" -B tool/check_phase2d_desktop.py "$W" --executable-sha256 "$EXE_SHA" \
  --aot-sha256 "$AOT_SHA" --manifest-sha256 "$MANIFEST_SHA"
"$PY" -B tool/schema1_samples.py verify "$S" --dart "$DART"
```

[usb]: ../../apps/meshchan_app/test/usb_selection_test.dart
[tcp]: ../../apps/meshchan_app/test/tcp_selection_test.dart
[saved]: ../../apps/meshchan_app/test/saved_connections_test.dart
[actions]: ../../apps/meshchan_app/test/connection_actions_test.dart
[session]: ../../apps/meshchan_app/test/connection_session_test.dart
[poll]: ../../apps/meshchan_app/test/support/connection_ui.dart
[life]: ../../apps/meshchan_app/test/ble/saved_ble_lifetime_test.dart
[ble-ui]: ../../apps/meshchan_app/test/ble/saved_ble_ui_test.dart
[admission]: ../../apps/meshchan_app/test/ble/saved_ble_admission_test.dart
[withdrawal]: ../../apps/meshchan_app/test/ble/saved_ble_withdrawal_test.dart
[repo]: ../../packages/meshchan_core/test/repositories/connection_repository_test.dart
[projection]: ../../tool/interop_checks.py

## Run ledger and corrections

The [sanitized receipt](phase-2d9-receipt.json) projects the actual
session, peer, TCP, BLE and final matrix files. Its shared shutdown and
passive entries occurred identically in all nine and all eight applicable
sessions respectively. `compare.log` records all nine database digests.
`verify-desktop` retains the pinned command. `history.sh` and
`desktop-history.log` retain each AOT read. The guest peer was compiled
locally with SHA-256
`e4017c5b5b6b275bdcb466b2c38b2edeb8f60564dcd4d7ae36dfa786f26d783f`.
It ran in a separate guest process from the App. Its own negative check
on host loopback accepted one deliberately premature client, sent zero
protocol bytes and exited 1 as required (`early-client.log`, verifier 0).

| Commands or labels in W | Exit and elapsed seconds | Result |
| --- | --- | --- |
| environment, pub, lock, version, schema | 0 each, 9/3/0/1/25 | PASS locked resolution, unchanged lock, product versions, isolated schema regeneration |
| config, xcode, verify, sign, app, hashes | 0 each, 36/131/0/0/0/0 | PASS ordinary Release |
| generate, originals, gui, copies, products, core2 | 0 each, 76/49/0/1/23/94 | PASS fresh samples, copies and independent Core run |
| focused, usb-seed | 0 each, 67/24 | PASS 31 action and 8 USB tests |
| runtime, device, diagnostic, tcp, history, ble_scan, ble_bridge | 0 each, 42/28/46/20/41/8/41 | PASS all seven process drivers |
| recorded, first-start, ble | 0 each, 63/30/30 | PASS ordinary, manual sequence and saved sequence software gates |
| interop, originals2 | 0 each, 163/57 | PASS first matrix and original verification |
| desktop-history, deployed, disconnect | 0 each, 0/3/0 | PASS AOT, post-exit signatures and guest SSH close |
| meshcore_link, meshchan_core, meshctl, flutter | 0 each, 10/159/168/269 | PASS 377, 415, 340, 852. One input-dependent Flutter skip covered in both matrices |
| native, analyze | 0 each, 18/11 | PASS 19 Darwin groups, no analyzer issues |
| final-interop, final-originals | 0 each, 141/37 | PASS fresh `matrix-final` and `results-final` after the projection helper change. Widget PID 11381, exit 0. Original manifest and file hashes unchanged |
| python | 1, 270 | FAIL 2 fixture assumptions out of 909 tests under umask 077. See below |
| python-final | 0, 233 | PASS 909 tests under 077 after both fixture fixes |

The first and final `events.jsonl` SHA-256 digests are
`db3559e5c12ea264d72db01e039c3873e422583cb1c4bc1ec0fa8f6bb2431e17`
and `8d49fb3c363e9c36dfd60971e58fad50441bcda1a7307ce48fe8799c158e8f63`.
The final run repeated the same child refusal codes and 13 projections.
The CLI, two original producers and closed saved BLE inputs were unchanged.
The matrix created its own fresh copies each time.

### Failures and retests

- Initial SSH failed while UTM was stopped. After starting the configured
  guest, the identity and console guard initially refused access. Retrying
  after login completed succeeded (`vmconnect.log`, `vm2.log`, `vm3.log`).
  No host GUI fallback. The executor, App processes and SSH control session
  ended. UTM still reported started after a guest power-down request.
  No forced power-off was used.
- Guest automation first looked for a History navigation tab and a bare
  Open label. Used Diagnostics → History and the full unique AX row label
  after inspecting the snapshots. A host-side peer log path error occurred
  after launch. Reused the ready listener and confirmed zero accepts.
  A placeholder entered as a manual port was rejected locally. The valid
  fixture port enabled the manual Save action. No duplicate Start or Check.
- An initial negative test exposed missing contiguous hex coverage in the
  new desktop marker list. Reused the matrix's compact markers and compiled
  the saved-port pattern. The unmodified outputs passed the stricter
  checks. `negative.log` preserves the failure. `negative4.log` records
  54 passing desktop, interop and VM collection tests including wrong
  build, missing release, modified originals, additional traffic, extra
  recording and nested private data. This was a verifier gap.
- [Release inventory](../../tool/build_release_test.py) and
  [signing transformation](../../tool/release_signing_test.py) originally
  assumed newly created directory and resource permissions. Under 077 the
  intended mutations to 0700 and 0600 changed nothing. Both failed under
  077 and passed under 022 in isolation (`mode-*`, `signmode-*`).
  Explicitly setting the fixture baselines to 0755 and 0644 inside private
  temporary roots preserved both rejection assertions. The same two tests
  passed under both masks (`fixed-both-*.log`). No release policy changed.

### Retention and final checks

The private ignored archive is `build/phase-2d9-20261217-30idAc` on G1.
`desktop.tar.gz` SHA-256
`d8215a8bb7c489c76112ca641be56de3ea617370bfa731a7d9352ef9b18640c4`
passed checksum verification, extraction into a fresh root, strict
App signature verification and the pinned desktop verifier. Extract
`checks.tar.gz` (SHA-256
`c866c242aff22c901d1fe79b8fe98db49d183b1590bdeb74bf22e3be2f344bb1`)
second for final logs and the updated private nine-session comparison.
That script initially called the stricter verifier without the passive
argument. Supplying the expected launch mode per session reproduced
`compare.log` byte for byte. Run from the checkout with Python 3.15.3.
Keep these local archives private. The public receipt excludes raw AX
text, private paths, connection identities, presets and protocol payloads.

All three changed Dart files passed the format check. Relative links,
anchors and Bash syntax passed for the new records and changed entry
points. The two tables match the frozen case sets exactly (17 and 31).
The baseline whitespace check includes new files.
