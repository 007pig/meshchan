# Phase 2D saved connections plan

## 2D.1 scope and reviewed baseline

Reviewed `007pig/meshchan` on `master` at
`12c644769e2afcdec15f9b1949694031ba19f3eb`, the December 8, 2026 merge of
PR #79. The worktree was clean at review. This step freezes behavior, field
ownership, and expected results. The model, SQLite migration, App UI, CLI
compatibility work, fixtures, and hardware validation begin in 2D.2 and later.
Implementers may choose the table names, Dart type names, control labels, and
migration code within this contract.

2C handed saved connection configuration, cross-launch restoration, shared
storage migration, and privacy verification to 2D. 2E owns automatic
reconnection, retry and backoff, in-flight switching, and worker recovery. That
work carries forward attempt identity, release barriers, and unresolved remote
command or reply state. 2F owns formal distribution and further physical
qualification, including pairing, additional boards and firmware, full capacity
boundaries, real disconnects, and the ordinary App recording lifecycle. The 2B
deployment deferrals also retain their individual scope.
[2C delivery handoff](phase-2c-delivery.md#handoff)

### Behavior at the baseline

| Area | Behavior at the reviewed commit |
| --- | --- |
| Shared selection | The application-session `DeviceModel` is created by `DraftQuitCoordinator` and shared with `DiagnosticsModel`. USB uses an exact path from a current successful Refresh. In TCP mode, `DeviceModel.selectedTarget` returns `tcpInput.target` directly, so valid form text already supplies a target. `selectMode` preserves the TCP Host and Port text when leaving TCP. BLE uses the current target from the root discovery binding. [Session owner][session-owner] · [Device model][device-model] |
| Check and Start | `DeviceModel.check` passes `selectedTarget` to `startDeviceCheck`. `DiagnosticsModel.startDiagnostic` reads the same getter and passes the captured target and parameter request to `startRecordedDiagnostic`. The controller sends the request to the worker. The worker holds one device gate for discovery and execution. Finite Check initializes and releases without recording. A recorded Start registers the run and checks cancellation before the transport factory is invoked. [Connection architecture][connections] · [Diagnostics model][diagnostics-model] · [Controller][controller] · [Worker][worker] · [Recording][recording] |
| BLE selection and admission | The root discovery binding mints `BleTarget.selectionId` for a current candidate. The root broker resolves it against the current binding and scan and validates its scope before native access. For both explicit Check and recorded Start, the worker requires scoped command-path evidence during BLE Prepare and again at Commit. The open and command path retain the existing checks through use. [Discovery contract][discovery-contract] · [Discovery binding][discovery] · [Root broker][broker] · [Worker admission][admission] · [Command-path ledger][ledger] |
| Storage | `databaseSchemaVersion` is 1. The schema contains drafts, operation presets, settings, and diagnostic runs. `ConnectionProfile` supplies operation parameters, and its `portHint` is stored text. Schema preflight recognizes the current structure and rejects a future version before writable open. [Schema][schema] · [Database][database] · [Preflight][preflight] · [Preset model][preset] |

### BLE evidence carried forward from 2C

| Evidence source | Recorded disposition |
| --- | --- |
| Ordinary signed macOS App | 2C observed passive launch and Device navigation, explicit Scan and a macOS authorization grant, discovery and selection, and normal Quit during Scan. It observed `commandPathUnverified` for Check and a finite Responder Start, with zero recordings on independent reopen. Physical native connection counters for the refusals were unmeasured. Positive physical ordinary Check remains blocked on evidence. The 2C operator waiver covers the first positive ordinary recorded Start, which remains unverified. `A-PENDING-01` and `A-MIRROR-01` were skipped and remain unrun. [Ordinary App receipt](../validation/phase-2c9-ble-host-receipt.json) · [2C ledger][ble-ledger] · [First-Start decision](../validation/phase-2c9-ble-hardware-acceptance.md#first-start-decision) |
| Controlled software | The ordinary worker with no provider refused Check, Ping, and Responder with zero connection or recording effects. Separate processes with a test-only scoped evidence provider admitted a finite first Check and a first recorded Ping without a prior Check. Independent reopens found zero, zero, and one runs across the three stages. [2C.10 first-Start sequence][first-start-sequence] |
| Separate engineering builds | The signed engineering App reached GATT and Session readiness, received both initialization replies, completed short Ping/Pong trials in both directions, and recorded receive-stage Cancel and Quit release. The evidence applies to the recorded board, firmware, and peer setup and yields no ordinary App run ID. The 2C.4 capacity harness observed an expected 174-byte inbound notification arrive as 173 bytes at ATT MTU 176. That case failed, and the 174-byte TX Read remains unconfirmed. [Engineering trials](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) · [Capacity disposition](../validation/phase-2c4-ble-gatt-transport.md#acceptance-disposition) |

## 2D state and user actions

The following are 2D requirements. A saved connection supplies local input. A
candidate must pass the transport's explicit confirmation step before it can
supply `selectedTarget`. Check and Start then apply their own runtime admission.

| State | Established and owned by | Lifetime | What it allows |
| --- | --- | --- | --- |
| Saved configuration | The user saves a named record in Device. The App worker commits it through CoreStorage. | Survives normal Quit and restart until explicitly edited or deleted. | List, edit, rename, delete, or load as a candidate. |
| Current candidate | Device loads a saved item when the user opens it or resolves the last-used pointer at launch. | Session-local. Replaced on loading another candidate, changing away from its mode, or choosing temporary manual use. Deletion clears it. An edit of its record reloads the committed values as an unconfirmed candidate. | Show saved values, validate locally, and offer the appropriate confirmation. Opening the saved list alone leaves the current selection alone. |
| Confirmed target | Device accepts the user's explicit application or current discovery choice. The BLE root discovery binding issues the token used by the broker. | Session-local, including across page navigation while valid. Clears on replacement, leaving its mode, deletion or a committed edit of its source record, transport invalidation, or session retirement. Quit and a new process start with no target. | Supply the single `selectedTarget` read by both Device Check and Diagnostics. Selection can succeed independently of Check and of admission evidence. |
| Executing request | Explicit Check or Start captures the then-valid typed target and options. The worker owns admission and execution. | Immutable for that attempt through settlement. An edit or deletion can clear the UI's reference for the next request while the active attempt keeps its captured target. | Run only the admitted operation and its Cancel, cleanup, and save paths. Existing exclusion, cleanup, and Quit barriers still apply. |

### Transport-specific confirmation

| Transport | Fields saved locally | How the user confirms a target in this session | Missing, invalid, or changed input |
| --- | --- | --- | --- |
| USB | Local configuration ID, user name, USB type, and the exact serial path last explicitly saved. Use the existing nonblank, NUL-free path rule. | Show the saved path as a hint. The user explicitly chooses Refresh, then clicks the exact saved path in the latest successful, valid list for this candidate. Require the click even when the path is the only result or the only match. A new accepted Refresh supersedes the older list for this saved candidate and requires a new click. | Explain a missing path, failed enumeration, or stale list and clear the affected selection. A superseded or failed list cannot authorize Check or Start. The user may pick a different valid path as temporary manual use. Replacing the saved path requires an explicit Save and a separate confirmation of the updated candidate from a fresh Refresh. Late results cannot change a newer selection. [Target validation][targets] |
| TCP | Local configuration ID, user name, TCP type, and validated host and port. | Restore the saved host spelling and port in the form. The user chooses **Use this configuration** or an equivalent explicit action to apply the validated endpoint locally. A valid restored form remains pending and supplies no target before that action. | Show invalid host or port errors locally. Use existing `TcpTarget` rules for ASCII DNS names, IPv4, or bare IPv6 without a zone ID, and a decimal port in 1–65535. A syntactically valid unreachable endpoint can be saved and selected. Only explicit Check or Start can test reachability. Keep the existing separate direct manual form path, where valid manual input supplies a target. [Target validation][targets] · [Baseline form][device-model] |
| BLE | Local configuration ID, user name, BLE type, and an optional user-written recognition hint, such as “Heltec by the study window.” | Enter BLE mode and display the hint. The user explicitly chooses Scan, then clicks a device row from the latest valid frozen list. The existing root binding and broker path provides a fresh session token. | Show a retry for an empty list and show separate selectable rows for duplicate names. A new admitted Scan, leaving BLE mode, adapter shutdown, permission loss, backend reset, a lost mapping, or session retirement invalidates the relevant choice under 2C rules. A stale list requires fresh discovery. An advertised name, RSSI, old row position, or user hint supplies zero selection authority. [Discovery contract][discovery-contract] · [Device view][device-view] |

### Saving, using, and deleting

- Allow create, edit, rename, and delete in the saved connection list. Save
  validates and commits only the local record. Saving from a manual target
  leaves it manual. Opening or restoring a saved candidate displaces a
  previous selection in the Device form and leaves the new candidate pending.
- Keep saved TCP prefill in saved-candidate state until explicit application.
  Edits to the saved endpoint go through the configuration editor and Save.
  Keep saved Host and Port values separate from the manual TCP form. Editing
  or abandoning a candidate, switching away from TCP and back, or explicitly
  entering manual mode must never transfer those values to manual input. On
  return to manual TCP, show only values previously entered in the manual
  form during this session, or empty fields if there were none. A reopened
  saved candidate supplies a target only after explicit application.
- Maintain a separate nullable **last explicitly used configuration ID**. Set
  it only when the user applies a valid saved TCP endpoint, selects the exact
  saved USB path in the fresh list, or selects a current BLE row while
  explicitly using that saved BLE candidate. A temporary manual use, opening a
  page, Save, startup prefill, an unfinished Refresh or Scan, or Check/Start
  completion leaves the pointer at its previous committed value. A confirmed
  saved use updates it even if no Check is requested or a later Check fails.
- Publish a saved-use confirmation after its local pointer write succeeds and
  the target is still valid for the current candidate. On a write failure,
  report a safe local failure, retain the last committed record and pointer,
  and leave an uncommitted confirmation pending. A failed write cannot bring
  back an invalidated selection. An in-progress form may retain its unsaved
  text for retry. The record list and restore logic continue to read committed
  data.
- The worker orders the pointer transaction's commit against withdrawal of
  the matching pending confirmation. A user replacement or root-side
  invalidation withdraws the confirmation for its current session and
  selection. If the worker accepts that withdrawal before the transaction
  commits, cancel the pointer update and retain the prior ID. If the
  transaction commits first, retain the newly committed ID. Give the worker
  an acknowledged ordering point for the withdrawal and serialize it with
  the transaction outcome. A local UI change, a queued cross-isolate message,
  or a delayed write reply does not establish that order. For example, a BLE
  invalidation observed by the root before SQLite commits may reach the
  worker after commit. In that case the pointer keeps the newly committed ID.
- For execution, Device and the BLE root withdraw the superseded or invalid
  choice as soon as they observe the change. Check and Start must honor that
  withdrawal immediately, including while its message is queued or the write
  reply is outstanding. A late reply cannot restore target authority. Before
  publishing a BLE target from a successful saved-use reply, Device must
  confirm that the captured token still resolves as the current root
  selection, even if the worker has yet to process the withdrawal. The
  durable pointer still serves only to prefill a candidate on the next launch.
  [Worker ownership](../architecture/flutter-host.md#worker-ownership-and-control) ·
  [BLE discovery binding][discovery]
- After normal Quit and reopen, resolve the pointer to the saved record and
  display its mode and fields as a candidate. The confirmed target starts
  empty for all three transports. With a null or missing reference, show no
  restored candidate. Follow the normal Quit drain and release contract for
  already admitted storage and device work. [Normal Quit](../architecture/flutter-host.md#normal-quit-and-desktop-behavior)
- Delete the record and clear a matching pointer in one transaction. Deleting
  another record leaves the pointer alone. Successful deletion clears any
  candidate and future target sourced from that record. A successful edit,
  including a rename or type change, keeps the ID and any matching pointer.
  If the current candidate or target came from that record, display the
  updated values as pending and require the transport's confirmation again.
- Permit local record edits and deletes while a task runs, subject to normal
  storage admission. When the App accepts an edit or delete of a record,
  suspend any confirmed target from that record and withdraw any matching
  confirmation still awaiting publication before dispatching the storage
  request. A held saved-use reply cannot publish the old target, even if its
  pointer write already committed. Order the withdrawal against any pending
  pointer write by the same worker rule above. A committed pointer survives
  an edit. A successful delete clears it atomically if it names that record.
- Check and Start must honor the suspension even if Device still displays
  the old details. At worker admission, order any already forwarded Check or
  Start against the mutation. If the mutation comes first, reject the stale
  saved selection before opening or registering a run, including while the
  commit reply is held. An attempt admitted first keeps its immutable target,
  lease, and cleanup rules. The worker must distinguish the affected saved
  reference from a manual selection at the same endpoint.
- For BLE, validate the saved source at Prepare and again at Commit for both
  Check and Start. Prepare reserves the lease. Worker acceptance of Commit
  admits the operation. If the worker orders a matching edit or delete first,
  retire the uncommitted Prepare, settle its lease, and refuse any late
  matching Commit before transport creation, Open, or recording registration.
  [BLE Prepare and Commit][ble-bridge] · [Worker admission][admission]
- If worker acceptance of BLE Commit comes first, an edit or delete
  withdraws the saved selection for future requests while the admitted
  attempt retains the root mapping needed by its captured token. This
  applies from worker admission, including while its Commit notification is
  still in transit to the root, before root Open or native connection
  creation. Keep that mapping available only to the matching admitted attempt
  through settlement. After a successful mutation, retire the superseded
  selection when release is confirmed and before any new request can use it.
  Keep the existing root checks for token scope, transport invalidation,
  command-path evidence, deadlines, and release.
  [Root broker][broker] · [Discovery contract][discovery-contract]
- On a successful edit or delete, keep the old target unavailable for new
  requests and update the candidate as described above. On a confirmed write
  failure, restore a previously published target only if its source and
  selection are still current and valid. A withdrawn pending confirmation
  requires a fresh explicit confirmation. For an unknown outcome, keep the
  old target suspended until the worker's authoritative state is reconciled.
- Order local mutations and fence asynchronous startup loads, record reads,
  confirmations, and discovery completions by the initiating session,
  candidate, and request or discovery generation as applicable. A completion
  from superseded work may report its own result, and it must leave the newer
  target, current list and status, and newer committed pointer intact. A stale
  write response cannot roll the pointer back or publish a target whose
  candidate was replaced. A delayed read must not restore a record that was
  already edited or deleted.
  All new Check and Start requests read only the selection valid at invocation.

### Offline actions and runtime admission

Launch, opening the saved list, saving, restoring, and applying a local
configuration may use local storage and validation. They must make zero
serial enumeration, DNS lookup, socket connection, BLE manager creation,
scan, or Bluetooth authorization calls. Explicit Refresh and Scan are the
discovery entry points. Scan may acquire the BLE manager and trigger system
authorization. Selection from the returned list is local. Explicit Check or
Start may open a transport only after existing admission.

For a valid selected BLE target with no current command-path evidence, the
ordinary App must report `commandPathUnverified` for both Check and Start.
Require zero connection attempts and zero new recordings for refused Start,
including zero registrations. Rescan, relaunch, and possession of a valid
selection token supply no evidence. Keep the 2C device gate, root discovery
and connection leases, worker checks, and actual release barriers, including
the wired-path checks for potentially shared command paths. Current evidence
must meet the existing scope and validity rules for command-path quiescence
or a qualified isolation boundary. For a potentially shared path, establish
earlier command disposition, exclusion of retained replies, and control of
other enabled clients. Observing local disconnect alone leaves remote command
disposition unresolved.
[Owners and admission][owners] · [Worker admission][admission] · [Command-path ledger][ledger]

## Field and output boundaries

In the matrix, “Excluded” means that the value is outside that destination's
allowlist. “Session only” covers memory held by the App, worker, or native
owner for the current runtime. Persisted configuration can be read into a
session. It provides only the input stated in the matrix.

| Field | Local Device UI | SQLite | Current session | History snapshot | Default safe export | Generic errors and logs |
| --- | --- | --- | --- | --- | --- | --- |
| Saved configuration ID | Internal row key for the saved list and editor. | New configuration record, local ID. | Candidate and source reference. | Excluded. | Excluded. | Excluded. |
| User-assigned configuration name | Saved list and configuration editor. | New configuration record. | Local label. | Excluded. | Excluded. | Excluded. |
| Saved transport type | Saved list, editor, and restored Device mode. | New configuration record. | Mode and target construction after confirmation. | No saved type field. | No saved type field. | Existing category-only summaries may still use the runtime target's type. |
| Exact USB path | Saved editor and recovery hint. Current paths also appear in the USB Refresh list. | New USB configuration record, exact saved path. | Compare with current rows and use the explicitly selected path. | Excluded. | Excluded. | Excluded. |
| TCP host and port | Saved editor, restored form, or separate manual form. | New TCP configuration record, host and port. | Validate pending values and use the confirmed or manual endpoint. | Excluded. | Excluded. | Excluded. |
| User-written BLE recognition hint | Saved editor and restored BLE candidate. | Optional field on the new BLE configuration record. | Local display only. | Excluded. | Excluded. | Excluded. |
| Last explicitly used configuration ID | Locates the restored candidate. The raw pointer is internal. | Separate nullable selection pointer. | Startup lookup and committed use bookkeeping. | Excluded. | Excluded. | Excluded. |
| Advertised BLE name, RSSI, and row position | Temporary discovery list and its session-local selection label. | Session only. | Display and disambiguation within the current list. | Excluded. | Excluded. | Excluded. |
| BLE peripheral identifier | No raw identifier in the editor or discovery rows. | Session only. | Root-local discovery identity and mapping. | Excluded. | Excluded. | Excluded. |
| BLE selection token | Selection status only. | Session only. | Opaque target reference scoped to the current runtime and scan. | Excluded. | Excluded. | Excluded. |
| BLE scan generation | A local scan label may identify the current discovery view. | Session only. | Scope callbacks, candidates, and selection. | Excluded. | Excluded. | Excluded. |
| BLE native objects | No raw object in Device. | Session only. | Retained by the root or native owner under its lifecycle rules. | Excluded. | Excluded. | Excluded. |
| Command-path admission evidence, including path keys | Safe admission outcome only. | Session only. | Scoped admission assessment and enforcement at execution. | Excluded. | Excluded. | Safe classified reason only. |
| Observation that a remote command has ended | No raw proof in Device. Show existing safe operation or cleanup outcomes where applicable. | Session only. | Use scoped observations to evaluate unresolved work and retained replies. Local release is tracked separately. | Existing projected outcome facts only. | Existing projected outcome facts only. | Safe classified reason only. |
| Existing `ConnectionProfile` ID | Operation preset editor and Diagnostics. | Existing operation preset and optional run reference. | Identify the preset used for parameter resolution. | The snapshot retains `profileId`. App History details display it as **Saved profile ID** when present. CLI History omits it. | Excluded. | Excluded. |
| Existing preset name and operation parameters | Operation preset editor and Diagnostics. | Existing operation preset. | Resolve operation, channels, route, timeouts, and other existing parameters. | Safe effective fields only. The preset name is excluded. | Safe effective fields only. | Existing safe classified reasons only. |
| Existing `ConnectionProfile.portHint` | Existing preset text where exposed. | Existing `stored_profiles.port_hint` value preserved exactly. | Preset text with no target authority. | Excluded. | Excluded. | Excluded. |
| Existing `AppSettings.defaultProfileId` | Existing default operation-preset preference. | Existing settings reference to an operation preset. | Resolve default preset independently of saved-connection restoration. | No copy of the setting. | Excluded. | Excluded. |

Preserve the current History allowlist. `projectConfiguration` projects safe
effective parameters such as operation, budgets, channels, route descriptor
and path length, and content lengths. `DiagnosticRun` and its codec carry run
identity, timestamps, state, result, cleanup, recovery facts, and the optional
operation-preset reference. App `HistoryDetail` calls `configurationFacts` to
display the run's recorded `profileId`. CLI `historyFields` omits this ID
from both list and detail output. Default safe export uses
`encodeDiagnosticExport` through `exportSummary` and omits the preset ID
from its bounded envelope. None of these projections
may join, copy, or serialize saved connection fields. Preserve an existing
transport category where its projection already allows it, such as
`ConnectionTarget.safeSummary` for runtime diagnostics. The current History and
export encoders have no transport-type field. Error and log outputs continue to
use safe codes and phase information, with raw target details kept in the
local views that need them.
[Recording projection][projection] · [Run model][run-model] · [Codec][codec] ·
[App History][app-history] · [App detail fields][app-detail] · [CLI History][cli-history] ·
[Export repository][export-repo] · [Export allowlist tests][export-test] ·
[Target summary][targets] · [BLE data rules][ble-data]

## Schema 1 to 2 compatibility

- 2D will add a real transactional schema 1 → 2 upgrade. Under the existing
  exclusive data-directory lock, recognize the old structure and commit the
  schema changes and SQLite version as one unit. A failed migration must
  leave the original schema-1 version, schema objects, and business rows
  intact. To verify rollback, inject a failure after the migration has applied
  its schema changes and written the new version inside the transaction, before
  commit. Once the failed opener releases ownership, inspect the existing
  file read-only before any retry. Reopening schema 2 must preserve committed
  records without rerunning the upgrade. Preserve the immutable version-1
  schema snapshot and add a version-2 snapshot.
- A migrated database starts with an empty saved connection list and null
  last-used pointer. Preserve existing drafts, operation presets, settings,
  and History, including IDs, values, timestamps, revisions, and the default
  preset reference. Preserve `portHint` verbatim. It supplies neither a new
  connection record nor authority to select a target. Keep the two references
  independent in both storage and use.
- Exercise both schema-1 generations on independent owned copies in each
  order. First, the newer App opens the old database and migrates, then exits
  with normal Quit and confirmed release before the newer CLI takes ownership.
  In reverse, the newer CLI opens and migrates first, closes normally, and the
  newer App reopens the same directory. Check contention before release,
  stable reopen after release, and old rows and projections before and after.
  A schema-1 client must refuse the migrated database with the existing
  `unsupportedDatabaseVersion` result (`unsupported_database_version` in
  CLI output) and preserve the original database and SQLite sidecars. Keep
  the existing preflight rejection and recovery rules.
- Also exercise sequential ownership of a populated schema-2 database.
  After the App saves and explicitly uses a connection, Quit normally, run an
  offline business command with the newer CLI on the same directory, and
  reopen the App after the CLI closes. Compare the saved record and the
  last-used pointer before and after the CLI open. The next App session
  restores only the pending candidate, with zero discovery or connection
  calls.
- In the populated schema-2 fixture, exercise the CLI transport entry point
  as well as offline reads. An otherwise valid recorded datagram invocation
  with no endpoint flags must return the existing usage error without
  device I/O or recording registration. An invocation with an explicit
  endpoint different from the App's saved endpoint must use only the explicit
  endpoint. Both invocations preserve the saved record and last-used pointer.
- Use an actual historical dev.2 schema-1 producer and a populated schema-1
  sample produced from the reviewed PR #79 source. Each sample must include
  drafts, presets, settings, and recorded History, with documented producer
  identity and expected old rows and projections. Use settled runs and seed
  below the history limit to keep recovery and retention effects out of the
  migration comparison. The historical verifier currently checks
  schema 1 before and after a same-schema consumer run and uses a version
  marker for its future-version rejection case. The new compatibility gate
  must exercise a real migration and real schema-2 consumers.
  [Compatibility verifier][compat-verifier] · [2C.10 historical run][compat-record]
- The physical version can advance to `databaseSchemaVersion = 2` and
  `PRAGMA user_version = 2`. CLI JSON/NDJSON `schemaVersion`, the diagnostic
  `diagnosticSummaryFormatVersion`, and the default safe export envelope keep
  their existing version and field contracts. The CLI continues to select
  targets using explicit USB `--port` or TCP `--tcp-host` and `--tcp-port`.
  Named connection management belongs to the App. CLI opens the shared
  storage through CoreStorage without applying the App's last-used pointer.
  [Core version contracts](../../packages/meshchan_core/README.md#schema-baseline-and-reproducibility) ·
  [Storage open][storage] · [Ownership][ownership] · [CLI input][cli-input]

## Acceptance matrix

All rows below specify expected results for later validation. In the state
column, **target** means the value available to a new Check or Start and
**pointer** means the committed last explicitly used configuration ID.
Local I/O means the storage reads and writes needed for the action under the
existing directory owner. Every refusal row must check the visible reason
and side effects as well as the state. Qualify hardware-free cases with owned
fixtures and use the established App GUI and real hardware routes where
applicable. [Repository validation guide](../testing.md#review-fixes-and-pre-pr-validation)

### Save, reopen, use, and delete

| Case and precondition | User action | Expected visible result | Target and pointer | Allowed I/O | Verification step |
| --- | --- | --- | --- | --- | --- |
| USE-00 · Fresh launch with a saved pointer, repeated for each transport | Open Device and the saved list and navigate away without using an item. | The candidate and list are readable offline. | Target empty. Pointer unchanged. | Local reads only. Count zero serial enumeration, DNS lookup, socket connection, BLE manager creation, Scan, and Bluetooth authorization calls. | 2D.5–2D.7, 2D.9 |
| USB-01 · No saved item and no target | Save a named USB configuration with an exact path. | The list shows the saved name and editor path. | Target empty. Pointer unchanged. | Local write only. | 2D.5, 2D.6 |
| USB-02 · USB configuration was last explicitly used | Quit normally and reopen. | The saved name and path appear as a candidate with a Refresh action. | Target empty. Pointer still refers to USB. | Local open and read only, plus normal Quit drain. Zero enumeration. | 2D.6, 2D.9 |
| USB-03 · Restored path exists, including a list of exactly one matching device | Choose Refresh, wait for the valid list, then click the exact path. | The row is offered after Refresh. The user sees the confirmed choice only after the click. | Empty until click and successful local commit. Then exact USB target, pointer set to this ID. | Explicit enumeration, then local pointer write. Zero opens or recordings. | 2D.6 |
| USB-04 · USB is the last-used item and currently selected | Delete it, then Quit normally and reopen. | The item and its selection disappear. Nothing is restored. | Target suspended before dispatch and cleared on success. Pointer clears in the delete transaction. | Local delete and pointer clear in one transaction, followed by local reopen. | 2D.3, 2D.5, 2D.9 |
| TCP-01 · No saved item and no target | Save a valid named endpoint. | Host and port appear in the saved item. | Target empty. Pointer unchanged. | Local validation and write only. | 2D.5, 2D.6 |
| TCP-02 · TCP configuration was last explicitly used | Quit normally and reopen, then visit Device and Diagnostics. | Device shows the original host and port pending confirmation. Diagnostics indicates that a target is needed. | Target empty despite valid text. Pointer still refers to TCP. | Local open and read only, plus normal Quit drain. Zero DNS or connection calls. | 2D.6, 2D.9 |
| TCP-03 · Valid restored endpoint is pending | Choose Use this configuration, then wait before choosing Check. | The endpoint becomes the current selection. Reachability is still unknown. | Exact validated TCP target. Pointer set to this ID before any Check result. | Local validation and pointer write. Zero DNS and socket connections until explicit Check or Start. | 2D.6 |
| TCP-04 · TCP is the last-used item and currently selected | Delete it and reopen after normal Quit. | The item and its prefill disappear. | Target suspended before dispatch and cleared on success. Pointer clears in the delete transaction. | Local writes and reopen only. | 2D.3, 2D.5, 2D.9 |
| BLE-01 · No saved item or discovery | Save a named BLE configuration with a hint. | The name and user hint appear in the saved list or editor. | Target empty. Pointer unchanged. | Local write only. Zero manager creation, Scan, or authorization. | 2D.5, 2D.7 |
| BLE-02 · Last-used BLE had a valid token before Quit | Quit normally and reopen. | BLE mode shows the saved hint and offers Scan. The old device row and token are absent. | Target empty. Pointer still refers to BLE. | Local open and read only, plus normal Quit drain. Zero manager creation or Scan on reopen. | 2D.7, 2D.9 |
| BLE-03 · BLE saved candidate awaits confirmation | Scan explicitly, wait for the valid frozen list, then click a current row. | The chosen row is selected in Device. | New session token after the click and local commit. Pointer set to this ID regardless of later admission. | Explicit discovery may create the manager and request authorization. Selection and pointer update are local, with zero connections or recordings. | 2D.7 |
| BLE-04 · BLE is the last-used item and currently selected | Delete it and reopen after normal Quit. | The saved item, hint, and current selection clear. Nothing is restored. | Target suspended before dispatch and cleared on success. Pointer clears in the delete transaction. | Local writes and reopen, with normal lifecycle release for existing resources. Zero new discovery or connections. | 2D.3, 2D.5, 2D.7, 2D.9 |
| USE-01 · The pointer names another saved connection | Temporarily select USB or BLE from a valid list, or enter a valid manual TCP endpoint. Save a new named item from the form if desired. | The current session can use the manual target. An optional save adds a record. | Target stays manual, and the pointer keeps its previous value across reopen. | Only explicit Refresh or Scan may discover. Local Save is allowed. Check or Start has its own admission. | 2D.5–2D.7, 2D.9 |
| USE-02 · Another saved item is selected and last used | Open the list, delete a different item, and leave the list. | Only the other item disappears. | Current target and pointer stay intact. | Local reads and delete only. | 2D.5 |
| USE-03 · A last committed record and pointer exist | Inject a local write failure during create or edit Save, saved-use confirmation, and last-used deletion in separate attempts. Then reopen. | The App shows a safe write failure and offers a retry. The committed list and restored record agree with the prior state. A failed confirmation stays pending. | No failed write changes the pointer or publishes a new saved target. After a confirmed edit or delete failure, a previously published target can resume if still current and valid. Previously invalidated targets stay cleared. | Local write attempts and reopen only. Zero device I/O caused by the failed writes. | 2D.3–2D.5, 2D.8 |

### Discovery, reachability, and BLE admission

| Case and precondition | User action | Expected visible result | Target and pointer | Allowed I/O | Verification step |
| --- | --- | --- | --- | --- | --- |
| USB-05 · Saved path is absent, or a previously selected path disappears | Refresh successfully. Optionally click another current row. | Explain that the saved path is missing. An alternate row may be used manually. Only a separate Save updates the stored path. | Clear the invalid target. Alternate target is manual. Pointer is unchanged until an explicit saved use. | Explicit enumeration only, apart from optional local Save. | 2D.6 |
| USB-06 · Previously selected path has a failed or stale enumeration | Refresh and receive a failure, or invalidate the list before a row can be used. Attempt Check or Start. | Show the failure or stale reason and offer Refresh. An old row cannot be selected. | Invalid target clears. Pointer stays at its last committed value. | Explicit enumeration may fail. Zero opens or recordings from the invalid choice. | 2D.6 |
| USB-07 · An old enumeration is pending and a newer list has a confirmed choice | Deliver the old success or failure after the new selection. | The current result, choice, and status stay visible. | New target and pointer stay intact. | Only the earlier explicit enumeration completions. Zero extra I/O. | 2D.6 |
| USB-08 · Host Mac with real USB/serial hardware and an owned data directory. A saved USB configuration was last explicitly used before normal Quit. | Relaunch the App, explicitly Refresh native ports, and click the exact saved path. Run finite Device Check to completion. In separate checks on the explicitly confirmed target, Cancel during active work and invoke normal Quit during active work. Independently reopen the data directory after Quit. | The completed Check reports device information and confirmed close. The Cancel case proves resource release. The Quit case proves resource release, worker and App exit, and independent reopen. Record actual observed outcomes for each attempt. | Target stays empty until the path is clicked. Each admitted Check uses that exact path. Pointer retains the saved ID. Reopen restores the candidate with no confirmed target. | Explicit native enumeration and admitted Check opens, initialization, and cleanup. Zero recordings. Use host Computer Use for GUI actions and observe release and storage independently. [Host USB validation](../testing.md#finite-device-checks-1d6) | 2D.9 |
| USB-09 · A saved USB target has already been confirmed and is last used | Refresh again. Hold the enumeration, then complete it successfully with the same exact path. Try Check and Start while it is pending and again after the device gate is free. Click the path in the new list. | The old selection clears on Refresh. The successful list offers the same path for a new click. Check and Start stay unavailable before that click, even after enumeration settles. | Target empty from accepted Refresh through the successful result. After the new click and local confirmation, the exact path is the target again. The pointer remains the same ID throughout. | Explicit enumeration. Zero pointer writes before the click and zero Opens or recordings from Refresh or reselection. | 2D.6 |
| TCP-05 · Manual TCP form is active | Type a valid host and port directly. | The existing manual flow exposes a usable target without saved-item confirmation. | Valid manual target. Pointer unchanged. | Local validation. Zero DNS and connection calls before Check or Start. | 2D.6 |
| TCP-06 · Form has invalid host or port | Try Save or apply, then try Check or Start with that input. | Show a local validation reason. | No target from the invalid form and no pointer or record write. | Local validation only. Zero DNS, connections, or recordings. | 2D.5, 2D.6 |
| TCP-07 · Syntactically valid endpoint is unreachable | Save, apply, observe counters, then explicitly Check. | Save and apply succeed. Only Check reports the resolver or transport failure in safe terms. | Target becomes eligible after apply. Pointer records the selection independently of reachability. | Zero DNS and connection calls before Check. Only the explicit admitted Check may attempt DNS or connection. Check creates zero recordings. | 2D.6, 2D.9 |
| TCP-08 · A valid saved TCP endpoint is pending and the session has no manual TCP input | Without applying it, switch to another transport, return to TCP, and enter manual mode. Repeat by entering manual mode directly from a pending saved item. After observing the empty form, type a different valid endpoint manually. | Manual Host and Port are empty before typing. Check and Start become available for the typed endpoint subject to normal admission. | No target from the saved prefill, then the typed manual target. The last-used pointer stays unchanged. | Local state changes and validation only. Zero DNS, connections, or recordings before explicit Check or Start. | 2D.5, 2D.6 |
| TCP-09 · The App has restored a pending saved TCP endpoint for an owned loopback peer, with no prior runs in the fixture | Explicitly apply the saved configuration and verify zero pre-execution connections. Use Device Check, wait for release, then Start a recorded Ping from Diagnostics through the production App controller and worker. Quit normally after settlement and independently reopen storage. | The exact saved peer observes finite Check initialization and client EOF. On a fresh connection, it verifies the Ping and returns a matching Pong. The App reports the recorded result and confirmed cleanup. Check leaves zero runs. The independent reopen finds exactly the one settled Ping run. | Target empty until explicit application. Both requests capture the exact saved host and port. The pointer records that configuration independently of the results. Reopen has no confirmed target. | Local apply, then one admitted loopback connection per explicit operation to the saved endpoint only. The peer observes both closes. Zero recording registrations from Check and one from Start. [Production App TCP fixture](../validation/phase-2b4-app-tcp.md#focused-and-production-worker-checks) | 2D.6, 2D.9 |
| BLE-05 · Two current rows share one advertised name | Scan, then explicitly pick either row. Repeat in a fresh case and pick the other row. | Both rows are selectable and distinguishable in the temporary list. | Token resolves only to the clicked row. A saved-use click sets the pointer. Neither name nor hint selects a row. | Explicit discovery, local selection and pointer write. Zero connection attempts. | 2D.7 |
| BLE-06 · A candidate has no matching result, including after a prior selection | Explicitly rescan and complete with zero results. | Show an empty result and retry. The old row cannot be picked. | Target empty. Prior committed pointer remains. | Explicit discovery and release only. | 2D.7 |
| BLE-07 · A valid BLE target exists | Run each invalidation separately: admitted rescan, switch mode, adapter off, permission loss, backend reset or mapping loss, and session retirement. Deliver a late callback from the old scan. | Indicate the applicable status or request fresh discovery. No late row or token becomes current. | Old BLE target unavailable for future requests. Pointer stays at its last committed value. | Only explicit Scan initiates new discovery. Existing cleanup may run. No new connection from the invalid token. | 2D.7, 2D.9 |
| BLE-08 · Ordinary App, valid selected token, no current command-path evidence | Explicitly Check and Start in separate attempts. Repeat after rescanning and after relaunch with fresh selection. | Both attempts report `commandPathUnverified`. History gains no recording. | Valid selection and committed pointer can remain after refusal. Restart requires fresh selection. | Count zero connections, zero Start registrations and zero new runs, including after independent reopen. Worker preflight and local reads are allowed. | 2D.4, 2D.7, 2D.9 |
| BLE-09 · Controlled backend and scoped test evidence | Run first finite Check, then in a separate fresh process run first recorded Ping with no prior Check. | The controlled Check settles and releases. The admitted Ping settles with a correlated result and a saved run. | Each process requires a fresh confirmed target and uses current scoped evidence. The pointer records the saved use only. | Admitted fixture connections. Check creates zero runs. Verify registration before native creation for Start and one independently reopened run after release. | 2D.7, 2D.9 |
| BLE-10 · Retained engineering records and ordinary hardware ledger | Review the recorded engineering readiness, RF, Cancel, and Quit evidence and compare it with the ordinary App's evidence. | Report the engineering evidence under its build. Preserve the first positive ordinary Start waiver, the unrun reset controls, the 174-byte inbound failure, and unconfirmed 174-byte TX Read. | Archive review changes neither target nor pointer and grants no admission. | Read retained evidence. Any new qualified hardware trial is separately recorded with its build and scope. | 2D.9, physical follow-up in 2F |

### Concurrent actions, migration, and privacy

| Case and precondition | User action | Expected visible result | Target and pointer | Allowed I/O | Verification step |
| --- | --- | --- | --- | --- | --- |
| RACE-01 · An admitted task is running with a saved source | Edit or rename the source, then in a separate case delete it while a task is running. | The edit displays a pending updated candidate. The delete removes the candidate. The running task retains its original target, settlement, and cleanup. | Suspend the target for new requests before dispatch and clear it on success. Edit preserves the pointer. Deleting the pointed-to record clears it atomically. | Local transactions and the original task's I/O only. Zero extra opens or task switches. | 2D.4, 2D.5, 2D.9 |
| RACE-02 · An old restore, saved-record read, discovery completion, or saved-use reply is delayed | Confirm a newer target and let the old result arrive. Test stale success and failure. | The newer fields, status, and selection stay visible. A deleted item cannot reappear. | New target and newer committed pointer stay intact. | Only work initiated by the original requests. Returning results cause zero additional device I/O. | 2D.4–2D.7 |
| RACE-03 · One saved item is last used and a different saved-use transaction is held before commit | Switch to a valid manual target that writes no pointer. In a separate case, invalidate the selected BLE row at the root and hold its withdrawal message until the worker reaches the commit boundary. In both cases let the worker accept withdrawal before allowing commit. Quit normally and reopen. | The manual selection or BLE invalidation remains visible after the write settles. Reopen restores the previously last-used item as pending. | Manual target or empty after BLE invalidation. The worker cancels the pending pointer update. Reopen has no confirmed target. | Local coordination, transaction settlement, and reopen after selection or invalidation. Zero connection or recording effects. | 2D.4–2D.7 |
| RACE-04 · A different saved-use write has committed and its reply is held | Switch to a valid manual target that writes no pointer. In a separate case, invalidate the selected BLE row. Deliver the delayed reply, Quit normally, and reopen. | The manual selection or BLE invalidation remains visible after the reply. Reopen restores the item from the successful commit as pending. | Manual target or empty after BLE invalidation. Pointer retains the newly committed ID. Reopen has no confirmed target. | Local reply handling and reopen only after selection or invalidation. Zero connection or recording effects. | 2D.4–2D.7 |
| RACE-05 · Device gate is free and the current target came from a saved item | Edit the selected record, and in a separate case delete it. Hold the successful commit reply. Invoke Check and Start during the hold. For each entry point also test an already forwarded request for the old selection that reaches admission after the worker orders the mutation first. | Check and Start are unavailable for that target while the reply is held. The worker rejects each stale request. After the reply, the edit shows a pending candidate and the delete clears it. | The old target is suspended before dispatch and never becomes usable again after a successful mutation. Edit preserves the pointer. Deletion clears it if it names that record. | Local mutation and admission checks only. Zero opens, registrations, or recordings for the old target. | 2D.4, 2D.5 |
| RACE-06 · A BLE saved-use transaction is held before commit and the root can invalidate its selected row | Invalidate at the root and observe local invalidation while withholding the worker-bound withdrawal. Let the pointer commit and deliver the successful saved-use reply to Device first. After Device processes it, try Check and Start while withdrawal is still queued. Then deliver withdrawal, Quit normally, and reopen. | Device reports the invalidation immediately. Processing the successful reply leaves Check and Start unavailable for the invalid selection before the worker receives withdrawal. Reopen shows the saved candidate referenced by the successful commit. | No current target as soon as the root invalidates it. The pointer retains the newly committed ID because the worker ordered commit before withdrawal. Reopen has no confirmed target or token. | Local coordination, transaction settlement, and reopen. Zero opens, registrations, or recordings. | 2D.4, 2D.7 |
| RACE-07 · A saved-use pointer write committed and its reply is held before the target is published | Accept an edit or delete of that record and pause the mutation before commit. Deliver the earlier saved-use reply and invoke Check and Start before resuming the mutation. Repeat with a confirmed mutation failure. | The held saved-use reply gives no usable target. Successful edit shows the updated candidate pending confirmation. Successful delete removes it. A failed mutation shows a safe failure and requires fresh confirmation of the candidate. | Target remains empty. The committed pointer survives edit or failure and clears atomically on successful deletion. | Local writes and replies only. Zero transport creations, opens, registrations, or recordings. | 2D.4, 2D.5 |
| RACE-08 · A confirmed saved BLE target with controlled, current command-path evidence | Separately for Check and Start, let Prepare succeed and hold its matching Commit before worker delivery. Commit a saved-source edit or delete on the worker, then deliver the held BLE Commit. Keep the fixture clock before the cutoff and scoped evidence current. | The worker refuses the stale Commit for the changed source and settles the Prepare lease before the cutoff. After settlement and fresh selection, a separate explicit request can use the free gate under ordinary admission. | The Prepare never becomes admitted. The edit leaves its ID as the pointer and requires fresh confirmation. Deletion clears the matching pointer. | Local mutation and BLE preflight retirement only for the refused request. Zero factory calls, Opens, or recording registrations. | 2D.4, 2D.7 |
| RACE-09 · Controlled evidence is current and the worker has accepted BLE Commit for a saved target. The fixture withholds the worker-to-root Commit notification and Open. The root has observed Prepare only. | Separately for Check and recorded Start, commit an edit or delete of the saved source while both messages are held. Verify that new requests cannot use the old selection. Deliver root-bound Commit and then Open in order before the cutoffs. Repeat with Commit delivered to the root before the mutation and only Open held. Check again after device release. | In both cases the admitted Check finishes and closes. The controlled recorded Start settles and saves one run with confirmed cleanup. Once the gate is free, the old selection still cannot be used. | New requests lose the target when the App accepts the edit or delete. The matching admitted attempt keeps the captured token mapping from worker acceptance through settlement, including before root receives Commit. Edit preserves the pointer and requires fresh confirmation. Delete clears a matching pointer. | Local mutation plus the admitted task's original Open, execution, and release. Check creates zero runs. Start registers once before Open. Zero extra Opens or registrations from new requests using the old selection. | 2D.4, 2D.7 |
| MIG-01 · Owned old database from each of the two schema-1 producers | Open in the newer App, attempt a CLI open while App owns it, then Quit normally and reopen with the newer CLI. | The App shows an empty saved list and existing data. The contender reports the usual busy outcome. The CLI opens after release and sees the expected old data. | No restored target or pointer. | Transactional local migration and sequential SQLite ownership. Zero discovery or connection. | 2D.2, 2D.3, 2D.8 |
| MIG-02 · Independent copies of both schema-1 samples | Open in the newer CLI, attempt an App open while CLI owns it, then close CLI normally and open with the newer App. | The CLI reads existing data, the App contender receives busy, and the later App shows the same old data and an empty saved list. | No restored target or pointer. No named-config authority in the CLI. | Transactional local migration and sequential SQLite ownership. Zero discovery or connection. | 2D.2, 2D.3, 2D.8 |
| MIG-03 · An owned copy from each schema-1 producer, with its version, schema objects, old rows, and safe output captured | Inject a failure after schema changes and the version write, before commit. After ownership release, independently inspect the existing file read-only before retrying. Retry the upgrade, then try the schema-1 client. | Before retry, `PRAGMA user_version` is 1 and the schema object inventory, definitions, and old rows match the baseline. Successful retry preserves old rows and History/export fields, accounting for export generation time. The old client returns the existing unsupported-version result. The database and recognized sidecars remain byte-identical across that rejection. | New records absent and pointer null on successful migration. No target. | Local migration, read-only inspection, and safe reads only. Zero device I/O. | 2D.3, 2D.8 |
| MIG-04 · An owned migrated schema-2 database is open in the newer App | Save and explicitly apply a valid named TCP configuration locally. Quit normally and capture the committed record and pointer. Run the newer CLI's `draft list --json` against the same directory, wait for normal close, and compare the stored values independently. Reopen the App. | CLI reads the existing drafts successfully. The saved ID, name, type, host, port, and pointer match their pre-CLI values. The App displays that record as a pending candidate. | CLI uses no target from the pointer. The App reopens with no confirmed target. Pointer retains the App's last explicitly used ID. | Sequential local SQLite ownership and offline business reads. Zero serial enumeration, DNS lookups, socket connections, BLE manager creation, scans, or Bluetooth authorization calls. | 2D.8 |
| MIG-05 · The populated schema-2 directory from MIG-04 after normal App Quit, with separate owned loopback endpoints for the saved and explicit TCP targets | With the same `--data-dir`, run the newer CLI's `datagram ping --record --json` with otherwise valid operation inputs and omit all endpoint flags. Repeat with explicit `--tcp-host` and `--tcp-port` for the different controlled peer. After both CLI processes exit, independently inspect storage and reopen the App. | The first invocation reports the existing usage error and exits 64. The second matches the controlled peer's Pong and saves one run with normal cleanup. The saved record and pointer still match their pre-CLI values. The App restores the pending candidate. | First invocation has no target. Second uses exactly the CLI endpoint. App reopens with no confirmed target and the same last-used ID. | First invocation has zero device I/O, factory calls, or recording registrations. Second permits local SQLite recording and one connection to the explicit peer, with zero connection attempts to the saved endpoint. App restoration uses local reads only. | 2D.8 |
| DATA-01 · Fixtures have unique markers for configuration IDs, names, USB path, TCP host and port, BLE hint, and advertised name, plus known preset and run IDs | Select and exercise admitted controlled operations, export History, and provoke safe validation, transport, write, and admission failures. Compare persisted snapshots, App and CLI History, exports, and generic error/log output. | Configuration markers appear only in authorized local fields. BLE runtime internals and discovery values stay out of durable rows and generic output. Existing preset and run semantics, classified reasons, and safe output keys are preserved. | Only explicitly confirmed saved use changes the pointer. Reading History, exporting, and reporting errors do not select a target. | Local inspection and bounded export. Transport I/O only for explicitly requested, admitted fixture operations. | 2D.4, 2D.8, 2D.9 |
| DATA-02 · A migrated run has a known preset ID. A new controlled run uses a preset and a saved connection with distinct IDs. | For each run, compare the stored snapshot and App History details with CLI History list and detail output and the default safe export. | The snapshot retains the original preset ID and App details show it as **Saved profile ID**. CLI History and safe export omit the preset ID. The saved connection ID is absent from both snapshots and all three outputs. | Inspection preserves the pointer and supplies no target. | Sequential local reads and bounded export only. Zero device I/O. | 2D.8 |

### 2D.1 walk-through of three counterexamples

| Situation | Can Check or Start proceed? | Next user action and side effects |
| --- | --- | --- |
| USB Refresh found exactly one matching path. | Both remain unavailable before a click. A one-row list supplies no confirmed target. | The user clicks the exact path. That confirmation can write the pointer, with zero opens or recordings. A later explicit admitted Check may open and never records. A later explicit admitted Start may record and open under the usual worker order. |
| A valid TCP address has just been restored. | Both remain unavailable for that candidate until explicit application. | The user applies the configuration. The App validates and writes the pointer locally, with zero DNS calls, connections, or recordings. Only a subsequent explicit admitted Check or Start can begin network work, and only Start can create a recording. |
| A current BLE row is selected and the ordinary App has no current evidence. | The target can be passed to Check or Start by an explicit action. Both must refuse admission as `commandPathUnverified`. | The user may request Check or Start and see the refusal. Neither request can connect or create a run in this state. A positive operation requires a qualified evidence source and a new explicit request. Scan and reselection still supply only a target. |

## Implementation and validation handoff

| Step | Work and evidence to deliver |
| --- | --- |
| 2D.2 · Model and fixtures | Define the saved-connection and last-used pointer model from the field matrix. Produce the two populated schema-1 samples from historical dev.2 and the reviewed PR #79 source, with producer identity, old rows, and expected safe projections. |
| 2D.3 · Migration and reopen | Implement the transactional 1 → 2 migration, versioned schema checks, rollback and reopen. Verify record deletion and matching pointer clear as one transaction. |
| 2D.4 · CoreStorage and worker | Add local storage operations and worker request handling. Verify saved-use commit and withdrawal ordering, edit/delete fencing of pending publication and admission, immutable attempt targets, stale-result handling, and safe classifications. |
| 2D.5 · Device page | Implement local list, candidate, Save, Use, rename, and Delete interactions. Verify offline behavior, committed failure handling, and future-target reference clearing. |
| 2D.6 · USB and TCP | Implement and verify exact fresh USB selection, including repeat Refresh with the same path, TCP candidate confirmation and existing manual entry, discovery races, and zero pre-execution DNS and socket calls. Verify successful App Check and recorded Ping to the confirmed saved TCP endpoint. |
| 2D.7 · BLE | Implement and verify hint-only restore, explicit Scan and current token selection, invalidation, ordinary-worker denial, and controlled admission with scoped evidence. Verify both orders of saved-source mutation and worker Commit, including retired Prepare release and preservation of an admitted attempt while root Commit or Open is delayed. |
| 2D.8 · Old databases, shared ownership, and privacy | Run both migration orders on both source generations and the populated schema-2 App → CLI → App sequence. Verify CLI endpoint authority, ownership and older-client refusal, compare old rows, saved records, pointer, and safe projections, and check marker exclusions. |
| 2D.9 · End-to-end acceptance and handoff | Run the applicable App, CLI, GUI, and hardware rows, including the host USB restore and execution case. Record actual I/O counts, normal Quit and independent reopen, and evidence by build. Carry forward the outstanding BLE evidence, give reconnect and recovery work to 2E, and give formal distribution to 2F. |

[session-owner]: ../../apps/meshchan_app/lib/drafts/quit_coordinator.dart
[device-model]: ../../apps/meshchan_app/lib/device/model.dart
[device-view]: ../../apps/meshchan_app/lib/device/view.dart
[connections]: ../architecture/companion-connections.md#macos-app
[diagnostics-model]: ../../apps/meshchan_app/lib/diagnostics/model.dart
[controller]: ../../apps/meshchan_app/lib/runtime/controller.dart
[worker]: ../../apps/meshchan_app/lib/runtime/worker.dart
[recording]: ../../packages/meshchan_core/lib/src/recording/recording.dart
[owners]: ../protocol/ble-transport.md#owners-and-admission
[discovery-contract]: ../protocol/ble-transport.md#discovery-and-selection
[ble-bridge]: ../protocol/ble-transport.md#root-and-worker-bridge
[discovery]: ../../apps/meshchan_app/lib/ble/ble_discovery.dart
[broker]: ../../apps/meshchan_app/lib/ble/ble_root_broker.dart
[admission]: ../../apps/meshchan_app/lib/runtime/ble_start_admission.dart
[ledger]: ../../apps/meshchan_app/lib/runtime/ble_command_path.dart
[ble-data]: ../protocol/ble-transport.md#app-outcomes-and-data
[ble-ledger]: ../validation/phase-2c10-integration-regression.md#ble-01-through-ble-12-acceptance-ledger
[first-start-sequence]: ../validation/phase-2c10-integration-regression.md#first-start-software-sequence-under-the-hardware-skip
[targets]: ../../packages/meshcore_link/lib/src/connection_target.dart
[schema]: ../../packages/meshchan_core/lib/src/storage/schema.drift
[database]: ../../packages/meshchan_core/lib/src/storage/database.dart
[preflight]: ../../packages/meshchan_core/lib/src/storage/preflight.dart
[preset]: ../../packages/meshchan_core/lib/src/models/connection_profile.dart
[projection]: ../../packages/meshchan_core/lib/src/recording/projection.dart
[run-model]: ../../packages/meshchan_core/lib/src/models/diagnostic_run.dart
[codec]: ../../packages/meshchan_core/lib/src/storage/codec.dart
[app-history]: ../../apps/meshchan_app/lib/history/view.dart
[app-detail]: ../../apps/meshchan_app/lib/diagnostics/outcomes.dart
[cli-history]: ../../apps/meshctl/lib/src/business_projection.dart
[export-repo]: ../../packages/meshchan_core/lib/src/history/history_repository.dart
[export-test]: ../../packages/meshchan_core/test/history/export_test.dart
[compat-verifier]: ../../tool/check_schema_compatibility.py
[compat-record]: ../validation/phase-2c10-integration-regression.md#historical-schema-1-database-interoperability
[storage]: ../../packages/meshchan_core/lib/src/storage/storage.dart
[ownership]: ../../packages/meshchan_core/lib/src/storage/ownership.dart
[cli-input]: ../../apps/meshctl/lib/src/business_input.dart
