# Phase 2C macOS BLE source delivery

## What you can do with your build

**Public macOS arm64 Build 10 provides USB Companion access.** If you installed
the GitHub prerelease, use **Device → USB** and follow its engineering guide.
[Build 10 download](https://github.com/007pig/meshchan/releases/tag/v0.1.0-rc.1) ·
[Build 10 engineering guide](rc1-build10-engineering-guide.md)

**The ordinary macOS App built from 2C source offers BLE discovery and
selection.** Launching the App, opening **Device**, and choosing **BLE** are
passive. Choose **Scan** to search for Companion advertisements. macOS may
request Bluetooth access at this point. In the 2C.9 host test, macOS attributed
the request and grant to `org.meshchan.meshchan`, and the next launch reused
the grant. Device pairing is a separate system interaction whose positive and
negative cases still need physical acceptance.
[Ordinary App acceptance matrix](../validation/phase-2c9-ble-hardware-acceptance.md#acceptance-matrix)

1. Wait for the scan to finish or choose **Stop scan**. The latest results
   stay available. Select a device from that list. **Clear selection** lets
   you clear your choice and select again.
2. The selection applies to this App session and the latest valid scan.
   Starting another scan or leaving BLE mode clears the selection. Adapter
   shutdown, permission loss, and a backend reset also invalidate it. Each
   fresh App launch starts with no selected BLE device. Scan and select again
   to restore a selection.
3. Use normal **Quit** to stop an active scan and close the App. The ordinary
   Release test observed the native scan stop, resource release, worker
   and process exit, and a successful independent SQLite integrity check.
   [Scan and selection contract](../protocol/ble-transport.md#discovery-and-selection) ·
   [Quit evidence](../validation/phase-2c9-ble-hardware-acceptance.md#acceptance-matrix)

**Selecting a device gives the App a target for a connection request.**
When the ordinary App lacks current command-path evidence, it shows the
message for the requested action.

- **Check device** shows “Check could not start because Meshchan could not
  verify the Companion command path.”
- **Start and record** shows “Diagnostic could not start because Meshchan
  could not verify the Companion command path (commandPathUnverified).”

Both refusals use the internal code `commandPathUnverified`. Before opening
a connection or registering a recording, the worker requires evidence that
earlier commands have ended, earlier replies are excluded, and other enabled
command clients are controlled. A refused Start has no run to open in History
or include in export. Retry, waiting, rescanning, and relaunching cannot supply
the missing evidence. The 2C.9 ordinary Release observed both refusals and
confirmed zero runs by independently reopening SQLite after the finite
Responder Start was refused.
[Ordinary App receipt](../validation/phase-2c9-ble-host-receipt.json)

The physical discovery and selection scope is one Apple Silicon Mac running
macOS 27.2.1 (26B131) and the advertisement of the selected Heltec V4.3 OLED
board (A). The operator reported stock Companion v1.19.0 OLED BLE. A later
partial readback matched the published v1.19.0 bytes in the sampled ranges.
The ordinary App receipt records the installed image SHA-256, device-reported
firmware version, and initial bond state as unknown. Firmware v1.18.0 from
the original plan and other board, firmware, or Mac combinations still need
their own physical evidence.
[Host target and firmware record](../validation/phase-2c9-ble-hardware-acceptance.md#source-build-and-targets) ·
[Partial readback](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-bench-preparation) ·
[Ordinary App receipt](../validation/phase-2c9-ble-host-receipt.json)

The current-source CLI supports explicit USB or direct TCP. The App also
supports these transports, offline drafts, presets, History, and safe export.
Real direct TCP qualification covers the workflows and controlled openHop
deployment described in the 2B delivery. [2B source delivery](phase-2b-delivery.md) ·
[App guide](../../apps/meshchan_app/README.md)

## Build identities and evidence

| Build or source | Identity and applicable evidence |
| --- | --- |
| Published macOS arm64 Build 10 | Frozen commit `c5cd5021da5e62c60127678b650d970721263296`, bundle `org.meshchan.meshchan`, `local-adhoc` signature, and USB acceptance. Public DMG SHA-256 `0f7232479e33cdfb28862b2253bfdd92aad623f985e4fbe9a89989cab949e4bb`. [Image identity](phase-1e11-release-materials.md#build-10-replacement-candidate) · [Publication record](phase-1e12-publication.md) |
| Phase 2C source delivery | Integration baseline `6f972b0c8d3ac264765447836a4b08c34ed6a6cb` includes [PR #78](https://github.com/007pig/meshchan/pull/78). The ordinary entry point is `apps/meshchan_app/lib/main.dart`. The source identity stays `org.meshchan.meshchan`, product `0.1.0-rc.1`, build `10`. App byte identity and signature come from each build receipt. |
| 2C.9 ordinary signed Release | Clean source `3639c4429d26a4bbec9477d364f4bb86df4f2087`, `org.meshchan.meshchan`, product `0.1.0-rc.1`, build `10`, ad hoc signature. Executable SHA-256 `6eb4214df3bbb8b92424662bd85f97e9b7725d532773ec712fc5432d21e82399`. Dart AOT SHA-256 `1db0fae390f1454e2cf6697909bee4f50286197d48378dbe663e13b426069a9b`. [Ordinary App receipt](../validation/phase-2c9-ble-host-receipt.json) |
| 2C.9 signed engineering App | Separate RF trial entry point staged from `link.dart`, bundle `org.meshchan.ble.channelaudit`, ad hoc signature, base `30748a007850af9a66aa670d4340cdcda4d7ca6f`, source manifest SHA-256 `a24d013a2695a2762b21a21dbac21cbaa9cf0ff1c715d26bdf9b4845306a5e03`. Executable SHA-256 `3db2aaf0bb0de649b2adc855ae2f1de1fee937f9448c964e3dcfb1ee72c1c781`. Dart App SHA-256 `96525109998768e5de754e941a8ff464c975a9e9840c0185f387c34e6cdd4e68`. [Engineering receipt](../validation/phase-2c9-ble-engineering-link-receipt.json) |
| 2C.10 verification products | Test results apply to the actual checkout and test inputs. See the integration record for the tested commit and tree, local signed bundle and synthetic fixture results, and CI evidence status. [2C.10 integration record](../validation/phase-2c10-integration-regression.md) · [Local signed App checks](../validation/phase-2c10-integration-regression.md#signed-macos-vm-checks) |

Use the source, bundle, and artifact digests above to identify a tested build.
The public download and the ordinary BLE Release share the same visible
product version and build number.

## Engineering BLE results and limits

The signed engineering App reached root GATT and Link Session readiness,
received complete `DEVICE_INFO` and `SELF_INFO`, and released the connection.
On the reported A firmware and the tested dual-modem openHop deployment (B),
two zero-hop Direct Ping/Pong trials passed with 16-byte diagnostic content,
55-byte send frames, and 59-byte received frames. The application RTT was
2.190 seconds with A initiating and 3.072 seconds with B initiating. Exact
over-the-air frame counts are unmeasured. Separate receive-stage Cancel and
normal Quit controls both released the engineering App's connection. The
engineering trials generated no ordinary App recording ID.
[Engineering cases](../validation/phase-2c9-ble-hardware-acceptance.md#december-7-engineering-link-and-lifecycle) ·
[Engineering receipt](../validation/phase-2c9-ble-engineering-link-receipt.json)

The historical 2C.4 capacity tool observed complete outbound command frames of
173, 174, and 176 bytes and complete inbound frames of 33 and 173 bytes.
An expected 174-byte inbound notification arrived as 173 bytes at ATT MTU 176
and failed. The 174-byte TX Read remains unverified. Full directional capacity
and the ordinary worker path still need physical acceptance.
[2C.4 capacity disposition](../validation/phase-2c4-ble-gatt-transport.md#acceptance-disposition)

On December 7, 2026, the operator waived the first positive ordinary App
recorded Start to allow 2C.9 to close and 2C.10 to proceed. The marked
`A-PENDING-01` and `A-MIRROR-01` reset controls were skipped. The ordinary
App still needs positive physical Check and recorded Start, along with
pairing and connected lifecycle coverage. The 2C.10 ledger covers the BLE-01
through BLE-12 results and the software checks for recorded diagnostics,
independent SQLite reopen, History, and redacted export.
[Waiver and host acceptance record](../validation/phase-2c9-ble-hardware-acceptance.md#handoff-to-2c10) ·
[2C.10 integration record](../validation/phase-2c10-integration-regression.md)

## Handoff

| Next work | Starting point and evidence needed |
| --- | --- |
| First positive ordinary App Start | Independently observe that earlier commands have settled on A and exclude retained replies. Demonstrate external control of the other enabled command clients. With that evidence, bind a proof to the selected target, scope, and validity period, provide it to the ordinary worker, and sign the build. Verify default refusal without evidence, positive Check with evidence, and a separately admitted first recorded Start after normal Quit and relaunch. Before another RF trial, verify the current B topology and budget for each actual transmit device. [Admission contract](../protocol/ble-transport.md#owners-and-admission) · [2C.9 handoff](../validation/phase-2c9-ble-hardware-acceptance.md#handoff-to-2c10) |
| 2D · Saved connections and migration | The existing selection lives in one App session and `ConnectionProfile` is an operation preset. Design saved connections, cross-launch restoration, unified configuration, and migration from existing SQLite data with checks for drafts, presets, History, and safe export. Restore configuration through fresh discovery, a valid target selection, and current evidence. Exclude scan tokens, admission evidence, and remote quiescence observations from persisted connection data. |
| 2E · Reconnect, retry, and switching | Preserve attempt and generation identity, refusal on absent evidence, and the release gate. Before enabling retry, backoff, in-flight switch, or worker recovery, test whether the original command settled or remains pending, where its delayed reply was routed or discarded, and whether local release was confirmed. Carry unresolved remote work and uncertain local release through each transition. |
| 2F · Physical coverage and engineering release | Qualify additional boards and firmware, including the planned v1.18.0 target, and verify real pairing, both capacity boundaries, remote disconnect, and the ordinary recording lifecycle including connected Cancel, Quit, and History/export. Carry forward 2B's live C12 and O1–O5 deferrals and the unverified first Finder LAN grant as separate items. A changed distributable App requires a new build number and the engineering release workflow. [2B deferred cases](phase-2b-delivery.md#deferred-and-unsupported-workflows) · [Engineering release tooling](../development.md#release-tooling) |

This delivery covers source and validation records. The GitHub Release, tag,
DMG, product version, and signing policy belong to the separate
engineering release workflow. [Signing policy](../../tool/release_signing_policy.json)
