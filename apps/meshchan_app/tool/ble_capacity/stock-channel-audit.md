# Stock channel audit for A slot 1 and B slot 3

This standalone engineering app reads exactly two candidate slots. Endpoint A
is the explicitly selected stock Heltec V4.3 Companion BLE device. Endpoint B
is the independently identified Companion endpoint on an already reviewed,
protected TCP path. The app uses the production Darwin transport and the
shared TCP transport. The comparison can establish that these two slots return
the same 16-byte key. It reports no RF path, usable channel selection, duplicate
slot coverage, or capacity qualification.

## Prepare a private run

Build without launching from the repository root:

```sh
/opt/homebrew/bin/python3 apps/meshchan_app/tool/ble_capacity/build.py \
  --channel-audit /absolute/new-build-directory
```

Create a new mode `0700` evidence directory. Save the private configuration
as a regular mode `0600` JSON file inside that directory. Use concrete evidence
from the authorized endpoints and their state. The address and port below
illustrate a direct local TCP path. Use the actual protected endpoint for B.

```json
{
  "schema": "meshchan-2c4-stock-channel-audit-v1",
  "aSlot": 1,
  "bSlot": 3,
  "bHost": "127.0.0.1",
  "bPort": 12345,
  "authorizationEvidence": "<explicit approval covering one audit at both endpoints>",
  "physicalTargetEvidence": "<physical identification, software and pairing state for A>",
  "freshIsolationEvidence": "<verified clean start and exclusive command interfaces for A and B>",
  "priorCommandDispositionEvidence": "<independent proof of settled earlier commands and replies>",
  "protectedPeerTransportEvidence": "<reviewed endpoint identity and protected TCP path for B>"
}
```

The B transport carries ordinary Companion frames and channel readback on the
wire. Provide a trusted local or independently protected path. Keep passwords,
keys, JWTs, PINs, and full frame contents out of the config and receipts. Check
that competing clients are absent on the configured command interfaces and
that prior work is settled before launching. Preserve separate evidence of the
physical board and any verified fresh startup.

```sh
stock_audit_executable=$(jq -er .executable /absolute/new-build-directory/build.json)
"$stock_audit_executable" --config /absolute/private-evidence/audit.json
```

Loading configuration is passive. Click **Start scan** when the authorized
fixtures are ready, then choose the physical A device's actual scan row. Keep
system pairing input within macOS. The tool records the start boundary
before allocating a Bluetooth manager and uses the same local execution lock as
the capacity harness. Reusing the evidence directory cannot start the same audit
again.

## Bounds and evidence

The app performs one Companion-service scan for up to 10 seconds, waits for its
confirmed stop, then allows up to 15 seconds for the operator's row selection.
The ordinary work cutoff is 60 seconds from the start boundary. Each endpoint
has an independent 20-second work limit, including its 15-second Session
initialization limit and 5-second command limits. A connects before B and its
actual root teardown settles before B can open. It validates the reported
v1.19.0 version in `DEVICE_INFO` before sending `APP_START`. The setup can use
up to four initialization commands and two `GET_CHANNEL` queries in total.
There is no `SYNC_NEXT`, RF send, channel change, configuration write, or
retry. A failed A audit prevents B from opening.

**Cancel**, normal Quit, and cooperative termination signals initiate
teardown. An unconfirmed release observation leaves the app waiting for the
actual close. Successful Quit requires both local roots to settle. The
engineering app writes `stock-channel-audit-started.json` before native work
and `stock-channel-audit-receipt.json` after settlement. The structural report
retains slot numbers, command opcodes and counts, response structure, returned
key equality, and cleanup. It omits target addresses, names, key bytes and
fingerprints, and raw exception text. The audit runner clears its owned key
buffers and writable channel-reply copies. The latter are distinct from the
production BLE transport's read-only snapshots.
