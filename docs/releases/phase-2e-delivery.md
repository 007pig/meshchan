# Phase 2E recovery and handoff

This guide applies to the macOS source through PR #97 and the
[2E.10 integration checks](../validation/phase-2e10-integration-regression.md).
The local verification build still reports 0.1.0-rc.1 (10). Public Build 10
predates this work. No replacement package, tag, release or deployment
accompanies this guide.

## Decide what to do next

| What you see | Next step |
| --- | --- |
| A saved target is pending | Check the device details and confirm TCP explicitly. Refresh USB and click the intended path, or scan and select a current BLE result. Opening a row does not change the last-used pointer. Confirmation can change it. None of these actions starts a Check or recording. |
| Check failed before submission and cleanup finished | With a current selection and no other restrictions, click **Check again**. This creates a fresh request. The optional temporary DNS retry applies to one TCP Check only. It needs a proven temporary failure before dialing. The ordinary combined connector cannot establish that from a generic connection error. |
| Cancel requested or cleanup pending | Wait for the active operation and observers to finish. Stop and switch keeps only the latest proposed destination. Cancel switch drops that proposal. It cannot undo a stop already requested. Confirm the new target and start separately when allowed. |
| Device accepted the Ping but no matching PONG arrived | Keep both facts. Local acceptance leaves peer delivery unknown. A timed-out queue read may already have consumed an item. Do not drain the inbox or repeat the read to infer the result. |
| Send confirmation timed out | Treat the datagram as possibly sent. Review History under the original run ID. Closing a socket, changing the address or switching interfaces cannot identify a late OK or ERR. Wait for trustworthy evidence that execution and reply handling are complete or the new path is independent. A run ID cannot identify a wire reply. |
| BLE reports `commandPathUnverified` | Discovery and selection alone provide no command ownership proof. Check and recording can both stop before connection or registration. The controlled proof provider is confined to tests. |
| The Worker stopped | Keep the window and unsaved edits. Wait for confirmed retirement and use the explicit recovery action once available. Never delete the lock, force another owner to close, or substitute an empty directory. If the original database is unavailable or ownership remains unknown, stop and preserve it for investigation. |

## Check your work after recovery

Compare the saved draft ID, revision and text with the editor. If a Save
committed revision 2 but its reply was lost, later typing can still be dirty
against revision 2. Review differences before explicitly saving revision 3.
Inspect hidden documents and resolve conflicts or missing identities
individually. Check saved presets, settings and the pending connection.
Review uncertain writes in History by the original run ID. An interrupted or
cleanup-unconfirmed archive preserves known facts without proving physical
release or delivery. Reopening offline data cannot authorize device replay.

Finish composing text before Save or Quit. Continue editing keeps the window
open. Revoked retries, destinations and canceled exports stay canceled.
Wait for admitted writes and normal exit before copying the **entire closed
data directory**, including SQLite companion files. Keep a separate backup
before upgrade. A History export contains one applied page of summaries and
cannot restore the database.

Drift schema 2, the storage and default summary formats, radio protocol and
signing policy are unchanged. `meshctl` still requires explicit device
arguments and runs once with its existing output and exit codes. There is
no persistent authorization, background keepalive, automatic device switch
or datagram replay.

## Handoff

- **2E** owns the [acceptance decisions and open checks](../validation/phase-2e10-integration-regression.md#decision).
  Keep any missing software or signed App evidence here until reproduced.
- **[2F hardware and engineering release](phase-2c-delivery.md#handoff)** needs
  named boards and firmware, pairing, real disconnect and recovery, notification
  and TX Read capacity boundaries, an ordinary BLE Check and a separate first
  recording with qualified path evidence, connected Cancel and Quit, History
  and export. Track independent engineering tools separately. Verify packaging
  and installation through the engineering release process with a new build
  number for changed artifacts.
- **[2B deployment](phase-2b-delivery.md#deferred-and-unsupported-workflows)**
  needs live C12 disconnect, O1 running commands, O2 queued replies,
  O3 isolation from Check to diagnostics, O4 manual retry and O5 cross-interface
  ownership. Verify first Finder LAN access from a known initial permission
  state with App attribution. Owned loopback cannot qualify openHop.
- **Phase 3** owns signed content, article chunking, deduplication and
  resumable transfer. No send queue was added.
