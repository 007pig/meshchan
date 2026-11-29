# Phase 2A source and architecture delivery

**Phase 2A source and architecture delivery is complete within the documented
scope.** It delivers typed connection targets, a synchronous transport factory,
and internal migration of the existing App and CLI USB entry points. The
private BLE probe established limited feasibility on a selected paired target
and informed the root-isolate and worker ownership decision. Step 9 records the
integration regression and build evidence. Product device access remains USB
only. Full BLE capacity, physical recovery, and broader device coverage still
need validation. This delivery consists of source, architecture, and evidence
references. [Companion architecture](../architecture/companion-connections.md) ·
[Integration regression](../validation/phase-2a9-integration-regression.md)

## Source, validation, and publication identities

| Identity | Source and scope |
| --- | --- |
| Step 10 documentation baseline | On November 29, 2026, the index and worktree were clean, including untracked files. Local `master`, `origin/master`, and GitHub's default branch `master` pointed to `568851b55bafd2132f3852e988c224d7d0d76e59`. This merge includes PR #61 head `7b4ecd2c1953bd84f7c818b6b5086944c8ab5010` as its second parent. Both have tree `09c7a232657d09f5ec9ad38974368b74566042e1`. PR #61 updated the architecture and added the Step 9 ledger. The Step 10 diff adds this record and updates the README, developer guide, connection architecture, and transport baseline. [PR #61](https://github.com/007pig/meshchan/pull/61) |
| Step 9 local validation input | The clean November 28 starting checkout was `79a7820ee369c843d19eec4e42f119cb59f723af`, tree `bc39ba43f79f470925f6e29da7c41ba0cef55015`. It supplied the fresh macOS CLI builds and App source worker used in the same-database handoff. The local App bundles and native runtime results came from Step 8. Step 9 inspected the retained bundles and signatures. [Source and toolchain](../validation/phase-2a9-integration-regression.md#source-and-toolchain) |
| Step 8 snapshot and PR #59 CI | Step 8 used `b25ea98c0b9872c44078397201499a2fd8926621`, tree `28e115b6daafa5211b370316a0cf1330eefe7cca`. Four documentation paths differ from PR #59 head `af3abca27386a9592dbc9f454c711ac66e120a38`. That head, its merge `defaf674c7414beff79c5da7e61a304a31f1617d`, and the three actual PR #59 CI checkout trees map to tree `87a1fc1173d94ccfd0da4945cd6f9a4239a470ca`. The intervening PR #60 added agent guidance, a skills symlink, and local ignore rules. Step 9 established identical product, test, build, dependency, and CI inputs across the applicable sources. PR #61 then changed only two Markdown paths. [Step 8 snapshot](../validation/phase-2a8-app-connection-targets.md#source-and-toolchain) · [CI source mapping](../validation/phase-2a9-integration-regression.md#ci-source-mapping) |
| Published Build 10 | The README download is the November 23 macOS arm64 engineering prerelease built from frozen source `c5cd5021da5e62c60127678b650d970721263296`. It predates the 2A source changes. Current source still identifies as App `0.1.0-rc.1+10`, CLI `0.1.0-rc.1`, and database schema `1`. [README download](../../README.md) · [Build 10 publication](phase-1e12-publication.md) |

The ongoing macOS signing profile is `local-adhoc`. Developer ID Application,
notarization, and stapling require an explicit decision to change policy,
including at Beta, MVP, or a later engineering release. Step 10 is a
documentation handoff with no new tag, package, or publication action.
[Signing configuration](../../tool/release_signing_policy.json)

## Step completion index

| Step | Delivered | Authority |
| --- | --- | --- |
| 1 | Scope, source and historical baselines, and phase split. | [Connection baseline](../validation/phase-2a-connections.md) |
| 2 | Pinned USB/TCP/BLE protocols and candidate backends, acceptance targets, and risks. | [Step 2 review](../validation/phase-2a2-protocol-backends.md) · [Transport baseline](../architecture/companion-transport-baseline.md) |
| 3 | Standalone macOS BLE host probe. The first query timed out, and the paired retest passed finite query/start and release. | [BLE host ledger](../validation/phase-2a3-ble-host.md#real-ble-scenario-ledger) |
| 4 | Adopted root native ownership and worker proxy direction. Earlier signed real Case A and later review-fix software and guest fake-backend evidence have separate build identities. | [BLE worker ledger](../validation/phase-2a4-ble-worker.md) · [Execution location decision](../validation/phase-2a4-ble-worker.md#execution-location-decision) |
| 5 | Public pure Dart USB, TCP, and BLE target values. | [Connection targets](../validation/phase-2a5-connection-targets.md) |
| 6 | Public synchronous factory for fresh unopened transports and typed unsupported errors. | [Transport factory](../validation/phase-2a6-transport-factory.md) |
| 7 | Internal migration of existing CLI USB session and datagram entry points. | [CLI call paths and validation](../validation/phase-2a7-cli-connection-targets.md) |
| 8 | App Check and recorded Ping/Responder typed requests and worker-local factories. | [App call paths and validation](../validation/phase-2a8-app-connection-targets.md) |
| 9 | Integration evidence mapping, macOS CLI builds and smoke, shared database handoff, App identity and signature checks, and probe source verification. | [Integration evidence matrix](../validation/phase-2a9-integration-regression.md#evidence-matrix) |
| 10 | Source and architecture delivery, synchronized current status, and 2B through 2F handoff. | [Step 10 checks](#step-10-documentation-checks) |

## Current product capabilities

| Capability | Current source |
| --- | --- |
| USB, TCP, and BLE targets | All three are pure Dart values. Construction establishes static input validity. |
| Default USB factory | Uses the existing USB initialization wrapper. Each call returns an independent unopened transport. |
| Default TCP and BLE factory | Both variants synchronously throw `UnsupportedCompanionTransportException` carrying only the kind. Production adapters are pending. |
| CLI | Explicit USB `--port` for the existing Companion session and datagram product commands. `ports` and `port-check` remain native serial diagnostics. |
| macOS App | Check and Diagnostic send typed targets to the worker, whose product admission accepts USB only. |
| BLE probe | Standalone private verification project with limited physical feasibility and synthetic lifecycle evidence. Its bridge and tokens are private. |
| Saved selection and recovery | `ConnectionProfile` supplies operation parameters. Saved connections, schema migration, and broader recovery, reconnect, and switching remain later work. |

## Public and host contracts

- `package:meshcore_link/meshcore_link.dart` exposes `ConnectionTarget`,
  `CompanionTransportKind`, `UsbSerialTarget(portPath: …)`, `TcpTarget(host: …,
  port: …)`, and `BleTarget(selectionId: …)`. USB accepts a nonblank, NUL-free
  path verbatim, including surrounding spaces. TCP accepts ASCII DNS or
  eligible bare IP literals and a separate port in `1..65535`, under the
  existing static rules. BLE preserves an opaque host-scoped selection with
  no authentication or promise of permanence. Construction performs no
  discovery, DNS, platform, storage, or device I/O and conveys no connection
  state or persistence format. Equality compares variant and exact fields.
  Safe summaries expose only the kind. Shared-code isolates can exchange
  these values. Native objects and factory resources stay with their owners.
  [Public API](../../packages/meshcore_link/lib/meshcore_link.dart) ·
  [Target rules](../architecture/companion-connections.md#connection-targets)
- `CompanionTransportFactory` is a synchronous `CompanionTransport
  Function(ConnectionTarget)`. `createCompanionTransportFactory` requires an
  explicit `appCompletionQueries` policy. Each supported call creates a
  fresh unopened instance, including for equal targets. The USB builder
  still reads its trace environment setting at construction. Device
  acquisition occurs on open. Admission, lease, session, storage, and retry
  policy belong to their callers and owners. USB-specific initialization stays
  in the USB adapter. [Factory contract](../architecture/companion-connections.md#step-6-factory-handoff)
- The CLI parses the explicit `--port` into a USB target and uses
  `appCompletionQueries: false`. Business datagrams parse the invocation,
  open storage, and resolve parameters before admitting device work. For recorded
  operations Core commits registration and checks cancellation before
  calling the zero-argument closure that captures the target. CLI `info`
  emits its initialized snapshot after confirmed close.
  [CLI call paths](../architecture/companion-connections.md#cli)
- The App freezes the selection at Start and carries the typed target from
  model to controller, request, and worker. Check and Diagnostic use separate
  worker-local factories with `appCompletionQueries: true`. After envelope
  validation, raw Check tests stopped admission before input validation. Raw
  Diagnostic validates input before checking stopped admission in recording.
  The controller preserves pending-Start latch precedence. The applicable
  input boundaries reject TCP/BLE. Diagnostic associates the original USB
  path with its local attempt ID through selection changes and delayed or
  missing acknowledgment. Check can publish device information before
  cleanup. [Step 8 call path and lifecycle](../validation/phase-2a8-app-connection-targets.md#connection-path-and-lifecycle)
- `ConnectionProfile` is an operation preset. An optional `portHint` grants
  no selection authority. The Core recording seam stays a zero-argument
  transport closure. Effective parameters, the database schema, safe faults,
  and safe `DiagnosticConfiguration`, Operation, History, and export
  projections exclude the target. Local display may use the explicit path.
  [Persistence and safe data](../architecture/companion-connections.md#behavior-to-preserve)
- An attempt owns a fresh transport and session. Preserve subscribe before
  open, one reader, one pending request, bounded FIFO, exclusive inbox
  lease, and the existing initialization and task deadlines. Local write,
  device acceptance, RF and application round trip, and confirmed cleanup
  have distinct evidence. Logical result, saves, observer settlement,
  physical release, and worker exit are independently observed. Cancel ACK
  confirms intent. Unknown release keeps ownership quarantined. Normal Quit
  requires affirmative release and actual exit of a spawned worker.
  [Session and transport](../architecture/companion-connections.md#shared-transport-and-session) ·
  [Quit contract](../architecture/flutter-host.md#normal-quit-and-desktop-behavior)

The adopted BLE direction gives the Flutter root isolate the plugin, GATT,
unsolicited native callbacks and event provenance, and physical connection
and release. The worker owns the proxy, session, inbox lease, device gate,
storage, and recording. A future factory can construct the worker-local proxy
synchronously. Its asynchronous `open()` can ask the root to validate the
selection and obtain the connection. Steps 3 and 4 support this decision for
the recorded scenarios. Production broker and bridge contracts, including
stale selection and generation checks, permissions, and backend integration
belong to 2C. [Execution location decision](../validation/phase-2a4-ble-worker.md#execution-location-decision)

## Inherited verification and evidence access

The [Step 9 matrix](../validation/phase-2a9-integration-regression.md#evidence-matrix)
is the authoritative integration ledger. `NEW_PASS` denotes work performed in
Step 9, `REUSED_PASS` denotes applicable earlier results, and `NOT_RUN` denotes
checks outside that run. The Step 10 readings below are document and receipt
checks.

| Area | Execution and evidence | Step 10 check and retained limit |
| --- | --- | --- |
| Workspace regression and Linux CLI | Step 9 verified six PR #59 CI archives and reused results for typed migration, four workspace members, locked inputs, generation/schema, format/analysis, six process families, Python, Linux CLI, and macOS App/XCTest. Python reported 748 discovered, 730 passed, and 18 skipped. Linux x64 CLI smoke covered 105 checks. | Matched source diffs and read the retained CI verification receipt. The CI archives contain `report.json`, `workflow.yml`, and `logs.tar.gz`. Final product binaries and content hashes are outside those archives. [CI mapping](../validation/phase-2a9-integration-regression.md#ci-source-mapping) |
| Local macOS CLI | Step 9 ran locked resolution and identity checks and built three fresh arm64 bundles for product CLI, serial observation, and datagram acceptance. Its 101-process smoke included whole-bundle product CLI relocation. | Checked the CLI manifest and smoke receipt. Observation covered no-device usage and datagram acceptance used synthetic I/O. Physical serial and RF are outside these results. [Native CLI evidence](../validation/phase-2a9-integration-regression.md#macos-cli) |
| macOS App | Step 8 built Debug and Release and ran the compiled Release with owned native fixtures, including relocation. Applicable CI corroborates the build and runtime scope. Step 9 rechecked identity, full inventories, and strict all-architecture ad hoc signatures on Debug, Release, and the retained relocation. | Checked retained inventories and signature receipts. Debug has a Flutter assets kernel payload and Release has an AOT payload. The Release Runner contains arm64 and x86_64 slices. Runtime evidence covers arm64. [App evidence](../validation/phase-2a9-integration-regression.md#macos-app) |
| Shared SQLite handoff | In Step 9 the App production source controller and worker held an owned fixture while the macOS AOT CLI returned `data_directory_busy` and exit `69`. After normal release, the CLI read and wrote exact Unicode and newline sequences, moving revision `1` to `2`. The App read back the update and exited. Independent read-only SQLite reported `user_version = 1`. | Checked the handoff receipt and driver digests and reviewed the recorded outcomes. GUI redisplay is untested. CLI JSON `schemaVersion` describes the output envelope. The database result comes from the SQLite query. [Handoff run and replay](../validation/phase-2a9-integration-regression.md#app-and-cli-handoff-on-one-database) |
| Private BLE probe | Step 8 ran 56 software tests and six worker cooperation scenarios. Step 9 rechecked the actual Git source, vendor bytes, templates, private lock, Darwin archive and patches, and software receipts. | Checked the verification receipt and its six scenarios. Its scope is software and the fake backend. [Probe verification](../validation/phase-2a9-integration-regression.md#private-ble-probe-software) |
| Historical BLE hardware | Step 3 retained its initial query timeout and the separately authorized paired query/start and release. Step 4's earlier signed probe passed real Case A, normal Quit, and independent SQLite reopen. The final review-fix build has software and guest fake-backend results. | Reviewed the original scenario and release boundaries. Hardware outcomes apply to the recorded builds and target. Same-process follow-on, controlled disconnect, pending-connect cancel, unavailable targets, capacity, and broader compatibility remain open. [Step 3 scenarios](../validation/phase-2a3-ble-host.md#real-ble-scenario-ledger) · [Step 4 scenarios](../validation/phase-2a4-ble-worker.md#real-ble-scenarios) · [Final review-fix checks](../validation/phase-2a4-ble-worker.md#pre-pr-validation) |

As supplemental CI evidence, PR #61's November 29 run `46232650099`, attempt
`1`, succeeded. Step 10 checked both `check` and `macos-app` job logs. Both
checked out `ee533390c4e154d7f4049a3c943d4b6c7727af07` from
`refs/pull/61/merge`. GitHub's commit API returned the same tree as the PR
head and merged `master` above. The run API's `head_sha` identifies the PR
head. This review used job logs and API metadata. The PR #61 artifact archives
were outside the verification. [PR #61 CI run](https://github.com/007pig/meshchan/actions/runs/46232650099)

The temporary Step 9 evidence root `/private/tmp/meshchan-2a9-validation.62s4nn`
was readable during Step 10. Its `evidence.sha256` digest was
`7ea088164940591af7bfec15b335fb8f170d460a3ed432791d80f4232b9fd77f`.
Selected CI, CLI, handoff, App, and probe records matched entries in that
manifest. `prior-evidence/` retains copies of earlier receipts. The original
Step 9 ledger pins the bundle and payload digests and records the earlier
failures, fixes, and reruns. The temporary root and its retained products can
expire independently of Git. [Local evidence index](../validation/phase-2a9-integration-regression.md#source-and-toolchain) ·
[Failure history](../validation/phase-2a9-integration-regression.md#failure-history-and-handoff)

The handoff replay requires the retained external `handoff.py`, the identified
complete macOS arm64 CLI bundle, the validated checkout with locked project
inputs and installed SDK, the recorded Python launcher, and a fresh owned
fixture directory. The driver and bundles are outside the repository. The
Step 9 receipts record the original run and a separate successful replay.
[Replay command and prerequisites](../validation/phase-2a9-integration-regression.md#app-and-cli-handoff-on-one-database)

Step 9 did not add interactive GUI, physical USB/BLE/TCP, RF, or distribution
acceptance. The historical USB and openHop records retain their original
device, build, and scenario scope. Step 10 reused that evidence with its
original limits. [Compatibility inventory](../architecture/companion-connections.md#compatibility-inventory)

## Handoff to 2B through 2F

**Next is 2B production TCP for the CLI and macOS App.**

| Phase | Entry points and work to decide or verify | Current limit |
| --- | --- | --- |
| 2B · Production TCP | Start with `TcpTarget`, the synchronous factory, and the existing framing and session contracts. Define a socket adapter with incremental framing, actual local write completion, EOF/truncated-frame errors, late-open cleanup, and verified initialization. Extend CLI selection and App admission and display. Qualify the deployed service build, plaintext binding/access controls, single-client and shared-inbox behavior, exclusive command ownership across enabled interfaces, and binary channel and bridge sender capability. Keep USB-specific initialization in USB. [Target and adapter seam](../architecture/companion-connections.md#tcp-and-ble-adapter-handoff) · [TCP qualification](../architecture/companion-transport-baseline.md#initial-acceptance-targets) | `info` or query success covers initialization only. The source-only openHop TCP/WS paths are development references. REST preflight, JWT, and WebSocket are outside the product TCP handoff. |
| 2C · Production macOS App BLE | Start with the adopted root broker and worker proxy split. Define the bridge message contract, selection scope/generation and stale checks, late callback isolation, and correlation of ready, write, and close. Decide permissions, pairing, plugin dependencies, and the disposition of the private Darwin patch. Validate real same-process follow-on, controlled disconnect, pending-connect Cancel, Bluetooth off and absent targets, maximum writes, and complete notifications. [BLE ownership decision](../validation/phase-2a4-ble-worker.md#execution-location-decision) · [Transport capacity](../architecture/companion-transport-baseline.md#capacity-by-layer) | Private probe scope is limited to recorded builds, scenarios, and hardware. |
| 2D · Saved connections and migration | Start with the operation preset and explicit target boundary. Define a stable saved connection representation and unified interaction, then implement and test a schema migration with historical data preservation. [Persistence contract](../architecture/companion-connections.md#behavior-to-preserve) | Schema `1` stores operation presets. `portHint` grants no selection authority. |
| 2E · Recovery and switching | Start with actual release, gate, and generation boundaries. Define same-process recovery/reconnect, explicit switching, late callback handling, service reset, worker loss and unknown-release behavior. Each production adapter must already meet basic close and admission requirements in 2B or 2C. [Lifecycle contract](../architecture/companion-connections.md#behavior-to-preserve) | Earlier explicit USB reselect and probe lifecycle results cover specific scenarios. General reconnection and switching remain open. |
| 2F · Real devices and engineering release | Expand the matrix by actual hardware, firmware, deployed service build, and RF topology. Verify binary channel, Direct and RF, capacity, historical data, Cancel, Quit, and physical release. Carry `local-adhoc` into the engineering release and tie device and platform support statements to measured results. [Acceptance targets](../architecture/companion-transport-baseline.md#initial-acceptance-targets) · [Signing configuration](../../tool/release_signing_policy.json) | Existing Build 10 acceptance and Step 9 software evidence each apply to their recorded inputs and coverage. |

- **TCP reply ownership (2B and 2F).** The pinned openHop Core source can
  route delayed OK/ERR to the replacement client's reply queue. Actual
  deployment behavior remains unverified. Verify isolation from old replies
  on openHop and native Wi-Fi, Ethernet, and serial bridges. Until isolation
  is demonstrated, leave replacement/reconnect unqualified and affected
  command results unconfirmed. [TCP source risk and qualification](../architecture/companion-transport-baseline.md#initial-acceptance-targets)
- **BLE capacity and physical recovery (2C, 2E, and 2F).** CoreBluetooth's
  reported maximum write, the 176-byte inner-frame limit, and effective
  notification capacity measure different boundaries. A legal 174-byte
  channel-receive frame remains at risk. Short query/start results cover
  their measured lengths. Full frames, physical same-process reconnect,
  and wider device support need their own evidence. Require device protocol
  evidence of reassembly before relying on application-layer fragmentation.
  [Frame lengths and risks](../architecture/companion-transport-baseline.md#capacity-by-layer)

## Step 10 documentation checks

- Verified the initial branch, HEAD, tree, clean index/worktree, and evidence
  source diffs with `git status`, `git rev-parse`, `git show`,
  `git merge-base --is-ancestor`, and `git diff`. Used `gh pr view`, `gh api`,
  and `gh run view --log` for the existing PR, branch, and CI checkout facts.
- Cross-checked the public exports and factory, App Start dispatch and
  attempt display, CLI session and recorded/unrecorded datagram paths, and
  the version, schema, signing, and Build 10 references. Used `shasum -a 256`
  and `shasum -a 256 -c` for the manifest and nine selected Step 9 files and
  `jq` to read the relevant receipts.
- Checked the five affected Markdown files for UTF-8, LF, final newline,
  whitespace, heading hierarchy, tables, code fences, relative paths, and
  heading anchors with `/opt/homebrew/bin/python3` (3.15.2, resolved
  executable `/opt/homebrew/opt/python@3.15/bin/python3.15`). Reviewed the
  tracked diff, empty staged diff, and new file with `git diff --check`,
  `git diff --cached --check`, and a separate `git diff --no-index --check`
  against `/dev/null` for this file. All five paths are documentation.
- Dependency resolution, product suites and process matrices, builds,
  probe runs, interactive GUI, physical devices/RF, and distribution checks
  remain at their recorded scope. The documentation-only change required
  no new execution of those checks or changes to product, dependency,
  schema, version, CI, or signing inputs. [Pre-PR guidance](../testing.md#review-fixes-and-pre-pr-validation)
