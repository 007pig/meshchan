# Meshchan Darwin BLE derivative

This directory contains Meshchan's controlled derivative of
`bluetooth_low_energy_darwin` 6.2.1. The workspace path override uses the
sources in this directory.

- Pristine pub.dev release archive:
  `https://pub.dev/api/archives/bluetooth_low_energy_darwin-6.2.1.tar.gz`.
- SHA-256:
  `63243add2f57ad201f09d42878a31bad6e5b93291c6ae3c36de24b5213178a0d`.
- Upstream source reviewed for the dependency baseline:
  [yanshouwang/bluetooth_low_energy at b97633b24405ace7dea0f0b30a08c0599aece19e](https://github.com/yanshouwang/bluetooth_low_energy/tree/b97633b24405ace7dea0f0b30a08c0599aece19e).
  The pub.dev archive, verified by the digest above before extraction, is the
  exact byte baseline for this derivative. The commit identifies the reviewed
  source lineage.
- [Upstream MIT license and copyright notice](LICENSE). Meshchan additions
  and modifications follow the [project GPL-3.0-only license](../../LICENSE)
  and [project copyright notice](../../COPYRIGHT).

To compare the controlled derivative with the verified source, save the
versioned archive locally, check its SHA-256, extract it into an empty
directory, and compare that directory with this package. The original
source and the derivative are separate release-material inputs.

## Changes from the archived release

- `pubspec.yaml` omits the upstream workspace resolution marker. Meshchan
  resolves the derivative from a root path override. The local analyzer
  options exclude the retained upstream Pigeon generator input and output.
  Git whitespace attributes preserve the archive's whitespace in the
  individually listed upstream files.
- `MeshchanBleChannel.swift`, `MeshchanBleState.swift`, and
  `MeshchanBleCoreBluetooth.swift` provide the App-facing native operations,
  ordered production events, passive counters, and connection settlement.
  The existing Pigeon schemas and generated sources retain their release
  bytes. The separately versioned StandardMethodCodec method channel is
  implemented in both Swift and the App's Dart adapter.
  Its optional discovery peer identity stays on the App root. The root uses
  it only for equality across scans and sends an opaque command-path key
  to the worker. Distinct identifiers alone supply no evidence of command
  path independence.
- The plugin registers the App channel alongside the upstream APIs. Both
  legacy manager factories retain their lazy initialization and increment
  the same counters as the production App's explicit central acquisition.
  The App channel owns its own central lifecycle and exposes no read,
  peripheral mode, or restoration API.
- The legacy Dart wrappers log static operation names and failure categories.
  Native legacy delegates project Bluetooth errors into safe categories
  before passing them to the upstream Pigeon completion machinery.
- Headless Swift fixtures use the production state and channel with an
  injected radio and binary messenger. They allocate no CoreBluetooth
  managers and perform no device operations.

## Production ownership

The App's explicit activation creates a central manager on the platform main
queue. A fresh manager callback source is bound to each later scan generation
after the prior scan's observer gate and native scan settle. This preserves
the source boundary even if CoreBluetooth delivers an old discovery after
a new scan is started. Normal stop retains peer handles for the latest scan.
The radio's private CoreBluetooth identifier and peer maps admit at most 64
distinct identities per scan, with stable handles and updates for retained
peers. The native state independently bounds its candidate set at the same
limit. Adapter or authorization loss invalidates the mapping, and replacing
the radio retires its previous index.
Discovery omits RSSI when CoreBluetooth supplies its unavailable value of
`127` and forwards measured RSSI in dBm.

The matching stop reply or event reports native discovery stopped and the
native observation fence settled. If a submitted start has no native record,
the idle state can install a generation fence and report release for that
generation. A delayed start at or below that fence cannot acquire discovery.
Advancing the fence retires candidates and peer handles from the older scan.
An unmatched stop while another owner is active provides no release proof.

One connection is armed against a current peer and owns an immutable
peripheral delegate for its generation. A CoreBluetooth disconnect callback
fences the peripheral delegate stream. A later attempt rediscovers and
binds new GATT handles even when the framework reuses an underlying object.
Operations blocked before a write call emit an affirmative no-submission
fact only for a recognized generation and write ID.

The Swift adapter publishes terminal events before it completes related
operation failures on the same platform queue. The production channel
carries callback errors as allow-listed categories. An error may carry a
CoreBluetooth value snapshot, which remains subordinate to the error.

Run the headless state and codec verification with
`tool/test_meshchan_ble_native.sh` from this package directory. The script
links the configured Flutter SDK's macOS framework and does not initialize
a Flutter engine or launch an AppKit application.
