# Phase 2D saved connections and data upgrade

**Phase 2D is complete within its defined scope as of December 17, 2026.**
This checkout adds saved USB, TCP
and BLE configurations to the macOS App. The public [Build 10](../../README.md)
was built from `c5cd502` and predates these changes. Both can display
`0.1.0-rc.1+10`. Check the source or distribution record before upgrading.
The local signed build used for [acceptance](../validation/phase-2d9-integration-regression.md)
has no public release, installer or tag.

## Before opening an existing directory

1. Quit the App normally and let any CLI command finish. Only one owner
   can use the directory. If you see `data_directory_busy`, wait for that
   process to close.
2. Keep a backup of the **entire closed directory**, including SQLite
   sidecars. Keep the backup separate from your working copy. A History
   export contains selected summaries and cannot restore the database.
3. Opening storage with the new App or a storage-using CLI command upgrades
   schema 1 to 2. This preserves drafts, line endings, presets, defaults,
   settings and recorded results, including unsuccessful cleanup. The saved
   list starts empty. A preset's port hint stays with the preset.
4. A schema 1 client cannot open the upgraded directory. To use the older
   client, open a separate copy of the pre-upgrade backup. Changes made
   since the backup will be absent from that copy.

## Choose a connection for this session

On **Device**, choose **Manage connections** → **New connection**. Choose
a type, give it a name, enter the details and choose **Save connection**.
Choose **Open** on the row. At this point it still needs confirmation.

| Type | What comes back after Quit | How to confirm |
| --- | --- | --- |
| USB | Name and exact serial path | Choose **Refresh**, wait for the list and click that path even if it is the only one. Repeat after every refresh. A matching path cannot authenticate a board. |
| TCP | Name, original host spelling and port | Choose **Use this configuration**. This saves the choice locally. Reachability is tested only when you request an operation. |
| BLE | Name and optional recognition hint | Choose **Scan**. Wait for completion or **Stop scan** and release, then click the current device row. Scan again after leaving the mode or losing the selection. Duplicate names can represent different devices. |

The last saved configuration you explicitly confirmed comes back pending.
No connection opens at launch. **Check device** briefly initializes the
device and closes it. Check adds no History record. For a recorded Ping,
choose a Ping preset in **Diagnostics**, enter content, preview the
parameters and choose **Start and record**. Review the result, saves and
cleanup separately in Diagnostics. Open **History** there to inspect the
saved run or export one page to a new file.

The ordinary BLE worker needs current evidence that the Companion command
path is safe to use. Discovery and selection alone cannot supply it. Without
that evidence Check and Start report `commandPathUnverified` before
connecting or recording. Repeated scans, waiting and restarting cannot
establish that a remote command has ended.

- Choose **Use manual input** for a temporary target. Type the TCP endpoint
  yourself or use a current USB or BLE list. If the USB path is missing,
  **Use temporarily** lets you choose another path. Saving a copy of a
  manual setting leaves the session manual and preserves your previous
  last-used reference.
- **Edit** and save to rename a configuration or replace a path. Confirm
  again even after a name-only change. **Delete** removes the matching
  choice and last-used reference. Removing another item leaves your
  selection alone. An admitted operation keeps its original target until
  cleanup. Wait for release before starting another operation.
- [meshctl](../cli.md) still requires its own explicit device arguments.
  Operation presets control parameters. They do not select a device.
  Local connection details and BLE discovery data stay out of run snapshots
  and summaries. The App shows the saved preset ID in run details. CLI
  History and default export omit that ID. Treat summaries as private.

## Acceptance and handoff

[USB-08 passed](../validation/phase-2d9-integration-regression.md#host-acceptance)
on a Heltec V4.3 OLED reporting v1.19.0-a292187. After restart the App
required explicit port confirmation. Check, active Cancel and active Quit
preserved the saved selection and added no recordings.

The ordinary BLE worker refused Check and Start as expected in software.
The conditional hardware refusal check remains `NOT_RUN` for this build.
It requires scan authorization and an identifiable test device. The
[historical BLE review](../validation/phase-2d9-integration-regression.md#historical-review)
preserves the earlier hardware limits. Successful BLE Check and recording
in the ordinary App remain unverified on hardware.

| Owner | Work and evidence required |
| --- | --- |
| 2E runtime | Design reconnect, retry with backoff, in-flight switching and worker recovery. Keep generation and attempt identity through Prepare, Commit, cancellation and release. Separate current selection, admission and the captured target. Preserve an admitted mapping through cleanup. Confirm observer, transport, gate and owner release independently. Establish remote command disposition and attribution or discard of late replies before admitting replacements. |
| 2F release and hardware | Give changed distributables a new build number and follow the [engineering release workflow](../development.md#release-tooling). Cover more boards and firmware, pairing, actual disconnect, notification and TX Read boundaries, and ordinary BLE Check and first recorded Start with qualified evidence. Verify connected Cancel, Quit, recovery, History and export. Keep the [2C limits](phase-2c-delivery.md#handoff) and historical waiver scoped to their original trials. |

### Separate 2B deployment work

The [2B deployment owner](phase-2b-delivery.md#deferred-and-unsupported-workflows)
still needs a controlled live C12 disconnect, O1 running-command ownership,
O2 queued-reply disposition, O3 Check-to-Diagnostic isolation, O4 manual
retry and O5 cross-interface ownership. First LAN access from Finder needs
its own initial permission state and App attribution. Guest loopback and
local release do not establish any of these results.
