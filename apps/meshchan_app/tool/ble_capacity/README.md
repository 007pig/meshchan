# Engineering BLE capacity checkpoint

The harness uses the App's `DarwinBleBackend`, explicit filtered discovery and
selection, and `BleGattTransport`. A single generic `MeshCoreSession` owns its
transport subscription and any inbox read. The separate engineering app has
no product storage, worker, automatic reconnect, or app startup action. Its
candidate names appear only in the live chooser. Exported evidence contains
synthetic fixtures, safe errors, and structural facts. Unknown notification
contents contribute length and SHA-256 when bounded, without raw export.
[Transport contract](../../../../docs/protocol/ble-transport.md) ·
[Phase 2C.4 validation](../../../../docs/validation/phase-2c4-ble-gatt-transport.md)

## Offline fixtures and native build

From the repository root, with the installed stable Python and Flutter SDK:

```sh
capacity_tool=apps/meshchan_app/tool/ble_capacity
capacity_dart=/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart
capacity_parent=$(mktemp -d /private/tmp/meshchan-2c4.XXXXXX)
"$capacity_dart" "$capacity_tool/plan.dart" --help
"$capacity_dart" "$capacity_tool/plan.dart" dry-run > "$capacity_parent/fixtures.json"
/opt/homebrew/bin/python3 "$capacity_tool/build.py" "$capacity_parent/build"
```

The offline commands do not load Flutter, create a Bluetooth manager, scan,
connect, write, or read the inbox. `dry-run` uses the real Link codecs and
prints SHA-256, full fixture bytes, route structure, and command budgets.
It uses a fixed demonstration run ID. `prepare` allocates a fresh ID that
goes into the real case's stimulus. The host app without arguments, with
`--help`, or with `--dry-run` displays offline status and leaves Bluetooth
passive.

The builder stages tracked source and current untracked source from the
workspace members, Darwin derivative, and required version-gate scripts.
It resolves locked dependencies and builds the real macOS Runner in Release
mode with `tool/ble_capacity/main.dart`. It copies the resulting app to
`Meshchan BLE Capacity.app`, sets the bundle identity `org.meshchan.ble.capacity`,
and ad hoc signs the copied outer bundle while preserving existing entitlements.
The original Runner version checks run against the normal source configuration.
`build.json`, `source-files.sha256`, `signature.txt`, `entitlements.txt`, and
`linkage.txt` record source identity, entrypoint, both the native executable and
AOT application hashes, controlled Darwin channel and CoreBluetooth linkage,
version, and ad hoc signature. The builder does not launch either bundle.

Prepare just the authorized direction. The two directions have independent
result summaries and each can be prepared without performing the other.

```sh
capacity_build="$capacity_parent/build/build.json"
capacity_plan="$capacity_parent/tx"
"$capacity_dart" "$capacity_tool/plan.dart" prepare "$capacity_plan" tx "$capacity_build"
# For a separately authorized inbound pass, use "$capacity_parent/rx" and rx.
```

| Order | Outbound case | APP_START name bytes | Inner bytes |
| --- | --- | ---: | ---: |
| 1 | `tx-173` | 165 | 173 |
| 2 | `tx-174` | 166 | 174 |
| 3 | `tx-176` | 168 | 176 |

| Order | Inbound case | Independent peer payload bytes | Channel inner bytes |
| --- | --- | ---: | ---: |
| 1 | `rx-short` | 24 | 33 |
| 2 | `rx-173` | 164 | 173 |
| 3 | `rx-174` | 165 | 174 |

All outgoing cases send `DEVICE_QUERY` then the case's UTF-8 `APP_START`
through generic Session initialization. The first eight `APP_START` bytes
come from the normal codec. A short `SELF_INFO` supplies a Session response
fact. It does not measure bytes received by the firmware. The inbound
cases use a 61-byte synthetic `APP_START` during initialization. The peer
uses a verified private Flood channel, empty path, and experimental
`DATA_TYPE_DEV` (`0xFFFF`). No route is fabricated to reach a target size.

## Stock v1.19 host observations

For an authorized observation on the existing v1.19 OLED BLE firmware,
build and sign the current engineering app and prepare one selected case.
The host observation has its own plan and receipt schema.
[Read-only channel audit for the stock fixture](stock-channel-audit.md)

```sh
"$capacity_dart" "$capacity_tool/plan.dart" prepare-observation \
  "$capacity_parent/stock-rx-short" rx-short "$capacity_build"
```

Use the case's generated preflight template. Record the operator's firmware
report, board selection and pairing state, and the verified disposition or
isolated start of prior command work. Record the known release asset digest
or leave the installed image digest `unknown`. An inbound run also needs
the isolated inbox, independently reviewed source and channel slots. The
native `DEVICE_INFO` response must identify `v1.19.0` or `v1.19.0-a292187`
before the Session can issue `APP_START`.

Use the `check`, `stimulus` and `--execute` entry points and case budgets
listed below. The host receipt records GATT maxima, command submission and
completion, notification values at the native and root boundaries, and
release. Retain the Mac ATT trace or the case-specific peer send evidence
under the same private case directory. Record any missing device-side
observation alongside the result. The qualification verifier rejects this
schema, and a host observation receipt cannot satisfy an earlier-case gate
in a qualification plan.

During the inbound peer window, stock raw RF log notifications (`0x88`)
contribute their opcode, length, and hash to the bounded receipt. The
message-waiting notification (`0x83`) still controls the single inbox read.

An inbound host observation writes `peer-ready.json` after Session
initialization succeeds. A separately authorized sender can use that receipt
to match the exact attempt and preflight digest and check the remaining send
window before its single submission. The file records when the window opens
and closes. The host still waits for the scoped hint before reading the inbox.

## Required preflight and hardware execution

The qualification checkpoint applies to an owned macOS arm64 host and the independently
identified Heltec V4.3 ESP32-S3 with Companion Bluetooth v1.18.0. Select the
published default OLED BLE image. Use `imageKind: "official"` with the exact
verified app-only or merged image SHA-256. An independently authorized
instrumented variant uses `imageKind: "instrumented"` and records its
source, review, image, and differences. Results are attributed to the
recorded build. An instrumented result does not qualify the official image.

Before each case, verify authorization for this target and exact case, board
and installed image provenance, host and current pairing state. Give the
owned device a non-identifying label. Independently document the physical
means of distinguishing the current scan row. Keep command producers quiet
and prove or independently fence prior device work and delayed output through
connect. For inbound, also prove isolation of the owned inbox, verify the peer
link and both independently assigned channel indices, and coordinate the exact
one peer send. Record separate firmware and peer observation points before
starting. A quiet screen or absence of other clients does not prove that the
previous command, response, or inbox backlog settled. Use an owned fixture
whose existing inbox does not contain user entries. No inbox-clear operation
is part of this plan.

Copy the case's `preflight.template.json` to `preflight.json` and fill each
required field from that review. `*Evidence` fields are concrete evidence
references or checked facts. `pairingState` is `bonded` or `unpaired`.
`firmwareObserver` is the claimed independent ingress or notification capture
source, distinct from `peerObserver` and the host. A preflight file with
unsupported assertions is insufficient. Pairing is controlled by macOS.
Keep PINs, keys, device names, and peripheral identifiers out of the evidence.
The tool checks the file and prior result structure. The operator validates
physical observations and authority.

```sh
capacity_case=tx-173
"$capacity_dart" "$capacity_tool/plan.dart" check "$capacity_plan" "$capacity_case"
capacity_executable=$(jq -er .executable "$capacity_build")
"$capacity_executable" --execute "$capacity_plan" "$capacity_case"
```

Launch only after the hardware authorization and observation points are ready.
The app checks the plan, actual host/bundle code identity, preflight digest,
and all earlier cases in that direction before enabling **Start scan**. The
operator starts one service-filtered scan, waits for its confirmed stop, and
chooses the exact row. Names and signal strengths are chooser hints. The physical
preflight must distinguish the row. The app writes `started.json` exclusively
before Bluetooth access and uses a nonblocking host execution lease. A reused
case, an occupied lease, unexpected content, failed preflight, or unresolved
earlier case stops progression. The process lease excludes other local harness
processes using this host account. It does not establish device-side quiet or
emergency process-death release. For any prior `submitted` or `unknown` write,
prove command disposition independently before another direction, new plan,
rescan, or process. A plan or process boundary cannot clear that obligation.

The outbound case closes after Session's `SELF_INFO`. Arm the independent
firmware ingress observer before connecting and retain one whole `APP_START`
from its command ingress. For inbound, wait until the UI says the independent
peer may send the specific case. Issue one owned peer transmission, then the
target's scoped `0x83` hint allows the sole Session inbox owner to issue one
`SYNC_NEXT`. The Session must return the exact `ChannelDataResponse`; the run
then closes. A stale/duplicate/unexpected notification or unrelated queue entry
stops the case. The host never polls or retries.

An optional peer recipe uses the existing `meshctl` TCP command on an already
verified, expressly authorized owned endpoint. Record the peer's build,
firmware identity, endpoint ownership, and channel configuration in the
preflight and independent capture. Prepare the payload and a fresh owned data
folder before the case starts. `capacity_peer_host` and `capacity_peer_port`
come from the reviewed local topology. The send command runs from the separate
controlled peer environment only when the app presents the peer-send window. It
produces at most one peer Session with one `DEVICE_QUERY`, one `APP_START`, one
`SEND_CHANNEL_DATA`, and no inbox reads. Arm the independent peer capture first.
The CLI's local `OK` alone does not demonstrate RF emission.

```sh
"$capacity_dart" "$capacity_tool/plan.dart" stimulus "$capacity_plan" "$capacity_case" \
  > "$capacity_parent/peer-stimulus.json"
capacity_peer_data=$(mktemp -d /private/tmp/meshchan-2c4-peer.XXXXXX)
capacity_peer_channel=$(jq -er .peerChannelIndex "$capacity_parent/peer-stimulus.json")
capacity_peer_payload=$(jq -er .payload.hex "$capacity_parent/peer-stimulus.json")
```

When the active case presents the peer-send window, issue the exact command
once:

```sh
meshctl --data-dir "$capacity_peer_data" datagram send --json \
  --tcp-host "$capacity_peer_host" --tcp-port "$capacity_peer_port" \
  --task-timeout 8 --init-timeout 5 --timeout 2 \
  --send-channel "$capacity_peer_channel" --route-descriptor 255 --path-hex '' \
  --data-type 65535 --payload-hex "$capacity_peer_payload"
```

The target case has one scan, one connection, one Session, two outbound
commands or three inbound-case commands, zero host RF sends, and at most one
inbound hint-qualified read and one consumed entry. Three outbound cases total
at most six target commands. Three inbound cases total at most nine target
commands, three peer sends, and three target inbox reads/entries. Each scan has
10 seconds and a distinct 10-second release observation. A frozen scan has up
to 15 seconds for manual selection. GATT plus initialization share an
originating 15-second budget with 5-second requests. An inbound case has up to
12 seconds for a peer hint and one 5-second read. A 60-second work ceiling
applies across all phases from the start boundary, so it can expire before an
individual phase limit. Native connection release has a separate 10-second
observation. Cancel, normal Quit, and cooperative SIGINT/SIGTERM begin root
cleanup independently. Once started, Quit waits for actual App-owned release
and the host's attempt to retain its receipt. A release timeout retains the
lease for a possible late settlement and stops this run. Forced process
termination is outside this plan and does not provide a release fact.

New stock host observations for `rx-173` and `rx-174` record a 60-second
peer hint window and a 105-second total work ceiling. The longer window
accounts for observed OpenHop scheduling delays. For stock inbound only, the
observer records RF diagnostics and the known 33-byte advert and path update
notifications as opcode, length and digest. These events do not satisfy the
waiting hint or the inbox reply. A well-formed ordinary text entry settles
the single read and is recorded as a non-fixture result with no text content
in the receipt. An operator-authorized retry uses a distinct case and stimulus
after the previous send, read and owners have settled.

## Independent receipts and verification

Each case directory retains `preflight.json`, `started.json`, and `host.json`.
`host.json` reports command dispatch IDs, native submission and local completion,
root and native order and lengths, paired frame hashes, a Session read result,
API maxima, and separate native/root/scan/backend release facts. Valid owned
channel bytes may appear in the evidence directory. Unknown or unrelated packet
bytes stay private. Host MTU remains `unknown` where CoreBluetooth gives no
negotiated MTU observation.

An independent capture has a separate artifact and a small index. The artifact
must come from the matching observation point approved in preflight. If source
capture requires normalization, retain the original independent native trace
and identify the normalization and trace in `captureProvenance`. Do not fill an
independent capture from the fixture, host frame dump, or CLI stimulus output.
The checker validates identity, numerical facts, counts, order, digests, and
bytes. The retained capture and operator review establish physical provenance.

Copy the identity fields `schema`, `runId`, `caseId`, `attemptId`, `bundleId`,
`executableSha256`, and `dartAppSha256` from `started.json` to each independent
index and artifact. Each index adds `observer`, `source`, `captureFile` (a local
basename), and `captureSha256` (SHA-256 of that artifact file). Each artifact
adds the same `observer` and `source` plus `captureProvenance`. Use a separate
filename and capture for the peer and firmware. A byte fact is `length`, `hex`
(lowercase), and `sha256` (digest of decoded bytes). Use these fields on each
item in the relevant array.

| Index | Source | Required artifact observations |
| --- | --- | --- |
| TX `firmware.json` | `firmwareCommandIngress` | `firmwareBuildSha256`, `negotiatedMtu` (integer or `"unknown"`), and `ingress` with exactly one byte fact and `commandOrdinal: 2` |
| RX `peer.json` | `independentPeerSend` | `sends` with exactly one full observed peer Companion command, `sendOrdinal: 1`, `sendObserved: true` |
| RX `firmware.json` | `firmwareNotifyEmission` | `firmwareBuildSha256`, `negotiatedMtu`, and `emissions` with two byte facts in order, hint then full channel response. Add `emissionOrdinal` 1 and 2 and `notifyApiResult` (`"success"` or `"unknown"`) to each. Evidence of a failed notification API call belongs with the failed attempt. |

Record the actual firmware emission including its dynamic metadata. The
verifier decodes the captured header, requires the reviewed target channel and
Flood route with `0xFFFF`, compares the payload to the independently generated
fixture, and checks exact bytes at firmware, native, and root boundaries.
Independent `sendObserved` must be supported by peer-side emission evidence,
with the captured command showing the physical send's payload. Both outbound
and inbound cases require actual native terminal release and local settlement.
Missing, duplicated, reordered, split, unsupported, or content-mismatched cases
fail. A `late-release.json` can record delayed proof for a stopped attempt and
does not restart it.

```sh
"$capacity_dart" "$capacity_tool/plan.dart" verify "$capacity_plan" "$capacity_case"
```

Verify the current result before starting the next case, and retain failed
receipts. If independent capture requires firmware instrumentation, the
instrumentation and any flash operation require their own authorization.
The official target remains unqualified where the available observation
points do not prove the actual complete value. A verified 174-byte channel
receive establishes that case and does not establish a general 176-byte
inbound limit. A CoreBluetooth maximum and a successful local write remain
separate from Companion acceptance and independent RF evidence.
