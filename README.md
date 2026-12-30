# Meshchan

The macOS arm64 Build 10 engineering prerelease pairs **Meshchan 0.1.0-rc.1+10**
with **meshctl 0.1.0-rc.1** from frozen product commit
`c5cd5021da5e62c60127678b650d970721263296`. The download predates 2A and 2B
and provides USB Companion access.
[Download Build 10 from GitHub Releases](https://github.com/007pig/meshchan/releases/tag/v0.1.0-rc.1)

The release attachments cover installation, changes, corresponding source,
and license materials. [Engineering guide](https://github.com/007pig/meshchan/releases/download/v0.1.0-rc.1/rc1-build10-engineering-guide.md) ·
[Release notes](https://github.com/007pig/meshchan/releases/download/v0.1.0-rc.1/rc1-build10-release-notes.md) ·
[Source and license index](https://github.com/007pig/meshchan/releases/download/v0.1.0-rc.1/rc1-build10-source-materials.md)

The privacy audit, independent Safari first install, and installed App and
CLI replacement runtime passed. [1E.12 publication and validation](docs/releases/phase-1e12-publication.md)

**Current source.** Phase 2B adds explicit direct TCP to `meshctl info`,
`watch`, and the four finite `datagram` commands, and to macOS App Device Check
and recorded Ping/Responder. Select the endpoint for the CLI invocation or
the current App session. The source retains the version strings shown above.
Real qualification covers specific workflows on one controlled openHop
deployment with an exclusive, known-quiescent start.
[2B source delivery](docs/releases/phase-2b-delivery.md) ·
[TCP guide](docs/protocol/tcp-transport.md) ·
[2A delivery](docs/releases/phase-2a-delivery.md)

Phase 2C source adds explicit BLE Scan and selection to the macOS App.
The ordinary App requires verified command-path evidence for BLE Check or
recorded Start and declines both when that evidence is absent.
[BLE support by build](docs/releases/phase-2c-delivery.md) ·
[2C development plan](docs/releases/phase-2c-plan.md)

For failed checks, cancellation, target changes and Worker loss, see the
[Phase 2E recovery guide](docs/releases/phase-2e-delivery.md) and
[integration evidence](docs/validation/phase-2e10-integration-regression.md).

Phase 2D source saves USB, TCP and BLE configurations in the macOS App.
On restart, confirm the last choice again before using it. **Back up the
entire closed data directory before upgrading.** Opening storage upgrades
schema 1 to 2. Older clients cannot open that upgraded directory.
[Upgrade and connection guide](docs/releases/phase-2d-delivery.md) ·
[Desktop acceptance and hardware gaps](docs/validation/phase-2d9-integration-regression.md)

The [Build 9 user guide](docs/releases/rc1-engineering-guide.md),
[release notes](docs/releases/rc1-engineering-release-notes.md), and
[source and license index](docs/releases/rc1-engineering-source-materials.md)
apply to the original Build 9 image. The
[Build 9 hardware record](docs/validation/phase-1e10-hardware-acceptance.md) and
[Build 8 install and upgrade](docs/validation/phase-1e9-install-upgrade.md)
preserve earlier candidate-specific results.

The historical **0.1.0-beta.1** (app build **5**) remains the accepted 1D Beta.
**Local beta accepted with documented limits** for macOS arm64 and the selected
USB Companion. The [completed finite matrix](docs/validation/phase-1d11-rf-matrix-completion.md)
establishes exact PONG in both GUI directions, real unplug/error/explicit Check
recovery, expected timeout, receiving Cancel and active native Quit. Offline
Save/reopen and twelve-row safe export use the same complete Release, with the
remaining hardware-free UI run in the operator-selected macOS VM. Intermittent
USB initialization, a failed scheduling-margin assertion and host synthetic-input
observations retain their documented limits. 1D.11 local acceptance is closed.
The [1E release contract](docs/releases/phase-1e-plan.md) defines the
engineering release scope, gates, open decisions, and handoffs.
The earlier [fresh build 5 continuation](docs/validation/phase-1d11-build5-gui-delay.md)
passed a GUI finite Check, but U03 failed USB initialization before receiving.
B obtained actual local OK with the new finite delayed-confirmation policy,
then timed out waiting for PONG. RF stopped; no physical action followed.
History, safe export and the first normal Quit/independent read passed.
Build 4 retains its own receiving-stage Cancel, active native Quit and exact
Chinese/emoji Save/reopen evidence. The earlier [reviewed v2 continuation](docs/validation/phase-1d11-v2-hardware-continuation.md)
recorded one locally accepted GUI Responder reply, but B did not obtain exact
PONG. RF stopped at that stage, before the later bidirectional and unplug/replug checks.
The later [B acknowledgment investigation](docs/validation/phase-1d11-openhop-ok-investigation.md)
reproduced a server duty-cycle deferral longer than the finite client budget.
The upstream modification proposal was withdrawn. Meshchan's source-only peer
now offers explicit bounded delayed-OK handling; remote code/configuration is
outside this work. See the [client compatibility record](docs/validation/phase-1d11-delayed-ok-client.md).
The first [real B-only policy check](docs/validation/phase-1d11-delayed-ok-rf.md)
obtained actual OK and the expected post-acceptance no-responder timeout;
it did not reproduce an OK delay beyond 15 seconds or establish GUI exact PONG.
The historical Beta app provides offline drafts, presets/settings, explicit USB
checks, recorded PING/Responder, History and safe single-page export through
one long-lived storage/device worker. See [the beta delivery](docs/releases/phase-1d-beta1.md)
and [Beta validation](docs/validation/phase-1d11-hardware-beta.md).


Meshchan is an open-source decentralized content application based on MeshCore. It includes a Flutter macOS app and a Dart command-line diagnostic tool built on a reusable, Flutter-independent communication core.

The offline business core and product CLI now cover **Phase 1 / 1C / Step 9**:
persistent drafts, complete operation presets, typed settings, default/explicit
profile resolution, opt-in diagnostic recording, recovery, bounded history,
protected deletion, retention and safe single-page export. The [CLI guide](docs/cli.md#offline-business-commands-and-storage-1c8)
explains data directories, revision/cursor inputs and independent logical,
cleanup, save, maintenance and close results. All finite datagrams open business
storage; only `--record` adds a diagnostic run. Recorded listen emits one final
summary, while unrecorded listen keeps its per-entry NDJSON. Package versions
were `0.1.0-dev.3` at that historical cut; the [local delivery record](docs/releases/phase-1c-dev3.md)
separates source/native/archive acceptance from CI, clean-environment and public distribution status.
These are software/source/AOT results, not new hardware acceptance.

**Phase 1 / 1D / Step 3** connects the [Flutter macOS host](apps/meshchan_app/README.md)
to one application-owned long-lived storage worker, a typed control/read bridge,
device admission, recording lifecycle observation and confirmed shutdown.
Normal startup reads bounded offline data without enumerating or opening devices.
Drafts, Device and Diagnostics share real runtime status and public business APIs. See the [runtime record](docs/validation/phase-1d3-runtime.md)
for current results and limits, and the [1D.2 platform record](docs/validation/phase-1d2-platform.md)
for the historical finite probe. The [host contract](docs/architecture/flutter-host.md)
preserves the original macOS arm64 and USB design scope alongside the current
device contract.

The historical hardware track covers **Phase 1 / 1B / Step 9: finite USB/openHop development acceptance and a local `0.1.0-dev.2` candidate**. That product was USB-only. A source-only [openHop peer](docs/openhop-acceptance.md) reuses Meshchan's existing core for a selected virtual Companion over binary WebSocket. It is excluded from the product bundle and is not an independent application-protocol oracle. The fresh [software gate](docs/development.md#1b9-software-validation-on-november-10-2026) and source/AOT synthetic checks passed. [Real Direct acceptance](docs/hardware-validation.md#direct-rf-matrix-on-november-10-2026) established exact round trips in both directions, the binary boundary, and no-responder timeout. A later [authorized H2/H7 comparison](docs/hardware-validation.md#authorized-command-budget-comparison-on-november-11-2026) passed local acceptance and active cancellation with B command=15 s/A=5 s. Every basic case now has a passing record, with all earlier failures retained; relay paths and physical unplug remain untested. See the [dev.2 local delivery record](docs/releases/phase-1b-dev2.md).

Historical 1A evidence remains separate. On November 9, 2026, a fresh software gate and the fixed H2–H7 USB hardware matrix passed on one macOS 27.2 arm64 host and one explicitly authorized Companion USB device. H1 enumeration, H8 nonexistent-port handling and H9 initialization cancellation passed. Later H10 startups failed three times before ready, with confirmed cleanup; a separate manual replug/info sequence had one timeout and one success. Ready-state disconnect detection and a complete H10 recovery cycle remain untested. See the [1A delivery record](docs/releases/phase-1a-dev1.md) and [latest H10 attempt](docs/hardware-validation.md#step-9-h10-third-startup-on-november-9-2026).

The complete archived 1A bundle passed extraction and integrity checks. The recommendation remains **development with known limitations**: historical intermittent USB delivery failures remain unresolved, and a successful info call did not establish stable initialization or a waiting/replug fix. The [channel-datagram contract](docs/protocol/channel-datagrams.md) is implemented in software. Its basic Direct real-device cases have passing records in the [November 10 matrix](docs/hardware-validation.md#direct-rf-matrix-on-november-10-2026) and the [November 11 H2/H7 follow-up](docs/hardware-validation.md#authorized-command-budget-comparison-on-november-11-2026), with earlier failures retained. Specified relay paths and ready-state physical USB unplug remain untested; public redistribution remains open.

See the [testing guide](docs/testing.md) for the behavior audit and shared source/native smoke checks, including broken pipes and complete-bundle relocation. `meshctl info --port <path>` initializes one existing `MeshCoreSession`, awaits cleanup, and prints a complete closed-connection snapshot. `meshctl watch --port <path>` initializes once and observes session states and unassociated response summaries until duration, signal, or failure. Both commands send `DEVICE_QUERY` and `APP_START`. The repository source includes additional completion response checks on the macOS USB path for Heltec V4.3 OLED. The [release handoff](docs/releases/phase-1e11-release-materials.md) identifies the source and acceptance of each packaged cut. The original `ports` and `port-check` commands remain available. All four commands support JSON, and watch uses NDJSON. See the [CLI guide](docs/cli.md) for options, schemas, cancellation, exit codes, and explicit-port hardware authorization.

See the [session contract and minimal caller example](docs/protocol/companion-session.md), [Companion codec layout](docs/protocol/companion-initialization.md), [serial transport contract and read-only example](docs/protocol/serial-transport.md), and [serial framing protocol](docs/protocol/serial-framing.md). Session software tests use a fake transport and synthetic responses. An [authorized Step 6 hardware follow-up](docs/hardware-validation.md#authorized-session-hardware-follow-up-on-november-9-2026) passed actual source and AOT initialization and cleanup on one selected macOS USB port. A [subsequent timeout investigation](docs/hardware-validation.md#session-timeout-investigation-on-november-9-2026) reproduced a delayed 64-byte response body with an independent POSIX client, outside Dart. Zero- and one-second sessions also passed; three seconds is not an established fix for this intermittent USB delivery problem. The product startup-delay default stays zero. Step 2/4 hardware results and the Step 5 probe remain separate historical evidence. Step 7 software acceptance uses synthetic transport tests and hardware-free process checks; the historical hardware runs do not validate the new CLI on a device.

A separately authorized [Step 7 CLI hardware follow-up](docs/hardware-validation.md#step-7-authorized-cli-hardware-follow-up-on-november-9-2026) passed source/native watch, duration, and ready-state signal cleanup on one selected port; both initial info attempts timed out. A later [bounded native CLI comparison](docs/hardware-validation.md#step-7-cli-timeout-comparison-on-november-9-2026) observed both successful info snapshots and watch timeouts with unchanged defaults. Captured failures had incomplete input at the native receive boundary; no CLI initialization defect was demonstrated. The delivery issue remains unresolved.

A subsequent [independent POSIX control](docs/hardware-validation.md#step-7-independent-posix-comparison-on-november-9-2026) reproduced the header-only 64-byte wait three times without Dart, libserialport_plus, or its reader. At the unchanged request deadline the tty input queue was empty and direct OS reads returned no remaining bytes. The stall therefore does not require those client components; device/USB/driver responsibility remains unresolved, with no retry or configuration workaround added.

| Package | Responsibility and current status |
| --- | --- |
| `packages/meshcore_link` | Flutter-independent Dart core with typed targets, a shared USB/direct TCP factory, single-use Companion sessions, serialized commands, bounded shared-inbox reception, binary channel codecs, finite diagnostic PING/responder tasks, and serial diagnostics. |
| `packages/meshchan_core` | Persistent drafts/profiles/settings and parameter resolution; finite diagnostic recording with separate logical/cleanup/persistence results and exclusive startup recovery; bounded history queries, guarded deletion, automatic retention and safe JSON summary export (1C.7). SQLite schema 2 upgrades existing schema 1 files under exclusive ownership. See [migration verification](docs/validation/phase-2d3-schema-migration.md). The public host API is now wired into meshctl (1C.8). See the [offline history API and example](packages/meshchan_core/README.md#diagnostic-history-retention-and-safe-export-1c7). |
| `apps/meshctl` | Offline draft/profile/settings/history commands, USB `ports`/`port-check`, and explicit USB or TCP for `info`, `watch` and finite `datagram send/listen/ping/respond`, with text/JSON/NDJSON output and awaited cleanup. Separate development-only source/AOT acceptance probe. |
| `apps/meshchan_app` | Flutter macOS host, source version `0.1.0-rc.1+10`, with offline saves, explicit USB or TCP Check and recorded Ping/Responder, BLE discovery and selection, History/export, and coordinated Quit. Normal startup opens offline storage without device access. |

Local Python scripts and tests use the latest installed stable Python **3.15 or
newer**. On this Mac, `/opt/homebrew/bin/python3` is the verified 3.15.2 entry;
see [toolchain selection](docs/development.md#local-python-toolchain) to keep it
selected alongside Apple Clang. Python is not required by the product bundle.

## Developer quick start

Use **Flutter 3.50.0 stable and its bundled Dart 3.14.0**. On this machine,
use the existing Homebrew-managed SDK; see the
[current SDK and upgrade workflow](docs/development.md#current-flutter-sdk).
For release builds and packaging, see the
[Release tooling guide](docs/development.md#release-tooling).

```bash
export PATH="/opt/homebrew/share/flutter/bin:$PATH"

# Run from the project root.
flutter pub get --enforce-lockfile
cd apps/meshctl
dart run bin/meshctl.dart --help
dart run bin/meshctl.dart --version
dart run bin/meshctl.dart ports --help
dart run bin/meshctl.dart port-check --help
dart run bin/meshctl.dart info --help
dart run bin/meshctl.dart watch --help
dart run bin/meshctl.dart datagram --help
dart run bin/meshctl.dart datagram ping --help
dart run bin/meshctl.dart datagram respond --help
```

Running without arguments or with `-h` also displays help. The application
version is `0.1.0-rc.1`. Help and version do not access hardware. For Companion
commands, choose exactly one target per invocation with `--port <usb-path>` or
`--tcp-host <host> --tcp-port <port>`. The
[connection guide](docs/cli.md#connection-selection) covers examples and
deployment prerequisites. `ports` lists exact serial paths, descriptions,
transport types, and USB VID/PID when available. It does not open ports or
send probes. Missing metadata appears as `-`. A per-port metadata failure
retains the path and writes a warning to stderr.

**Current native platform limits:** macOS is locally validated. With the pinned `libserialport_plus` 1.0.5, native `ports` is blocked on Linux, Android, and Windows before enumeration because the backend can open unselected ports. Windows `port-check` is also blocked before native handle creation because the wrapper's handle state check is unsafe on 64-bit Windows. These operations return `69` with an explanation. Explicit-port checking on Linux/Android remains unverified. Malformed UTF-8 metadata on an enabled backend produces a warning for that path while other records remain available.

To check a device, select its exact path explicitly, then run `dart run bin/meshctl.dart port-check --port "$MESHCHAN_PORT"` after setting `MESHCHAN_PORT` to that path. The command opens only that port for reading and writing, checks its state, closes it, verifies closure, and disposes native resources. It does not read or write data or explicitly configure serial settings. Opening or closing a port can still reset some boards through driver or control-line behavior. No port is chosen automatically.

| Exit code | Meaning |
| --- | --- |
| `0` | Success, including a genuinely empty enumeration (`No serial ports found.`). |
| `64` | Invalid arguments, including missing or invalid targets, a partial or repeated TCP pair, mixed USB/TCP flags, unknown commands/options, or extra positional arguments. |
| `69` | Expected transport, platform, session, or cleanup failure. |
| `74` | Host/storage/file/output I/O failure without an earlier primary cause; see the CLI guide for independent finalization facts. |
| `130` / `143` | SIGINT / SIGTERM cancellation; cleanup is still awaited. |
| `70` | Unexpected program error at the process boundary. |

**An open/close success does not identify a MeshCore device.** Transport `open()` establishes local I/O only; `sendFrame()` completion means the local native/OS API accepted the framed bytes. Neither proves command execution, physical TX completion, or remote receipt. Offline database features are available through the CLI and Flutter host. Automated tests do not access hardware.

## Native CLI bundle

Source execution and compilation run the dependency's build hook, so a working native compiler and platform SDK are required, even for source help/version commands. On this validated macOS installation, prefer the installed Apple Clang for this terminal session:

```bash
# Run from the repository root.
export PATH="/opt/homebrew/share/flutter/bin:/usr/bin:$PATH"
cd apps/meshctl
dart build cli --target=lib/src/meshctl.dart --output=build/dist
build/dist/bundle/bin/meshctl --version
build/dist/bundle/bin/meshctl info --help
build/dist/bundle/bin/meshctl watch --help
```

Move or copy the entire `apps/meshctl/build/dist/bundle/` directory, including `bin/meshctl` and all serial/SQLite native assets under `lib/` on macOS. Do not distribute the executable alone. Build output is ignored by Git. This bundle was checked on local macOS arm64, including after moving it outside the repository; clean-machine compatibility and other platforms remain unverified, with the runtime restrictions described above.

See the [Developer Guide](docs/development.md) for toolchain requirements, reproducible checks, dependency sources and licenses, and CI details. The [Validation Record](docs/hardware-validation.md) separates verified software and selected-port checks from remaining validation.


A later [read-only channel audit](docs/hardware-validation.md#read-only-channel-audit-on-november-10-2026)
found eight matching A/B 16-byte key representations without consuming the inbox
or sending RF data. Its two initial USB timeouts remain recorded. The separate
development WS adapter cleanup correction waits for receive EOF; the later CLI
suite passed 84 tests. Those counts and the original dev.2 binary/archive remain
historical. Basic Direct acceptance subsequently completed on the selected
A slot 1/B slot 3 zero-hop path, including the authorized H2/H7 follow-up linked
above. This dev.3 delivery adds no new RF acceptance.


The macOS app now has an [offline draft list and explicit-save editor](apps/meshchan_app/README.md#offline-drafts-1d4).
See the [1D.4 validation record](docs/validation/phase-1d4-drafts.md) for tested
runtime, persistence, input and quit behavior and the handoff to presets/settings.

The app also provides [complete profiles, settings and offline parameter preview](apps/meshchan_app/README.md#profiles-settings-and-offline-preview-1d5). See the [1D.5 validation record](docs/validation/phase-1d5-profiles-settings.md) for evidence and device-step boundaries.

The macOS app provides [explicit finite device checks](apps/meshchan_app/README.md#explicit-finite-device-checks-1d6).
Refresh and select an exact path for USB, or enter a host and port for TCP.
Check initializes once, publishes dated source information, and awaits close.
The [1D.6 validation record](docs/validation/phase-1d6-device-check.md) covers
the original USB workflow. The [2B.4 record](docs/validation/phase-2b4-app-tcp.md)
covers the TCP App integration.


## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before submitting a change. External
contributors retain their copyright and explicitly accept [CLA.md](CLA.md)
before merge. This separate agreement authorizes 007pig to use covered
contributions in the GPL community edition and paid, closed-source commercial
editions, including the corresponding sublicensing rights. Each rights holder
records acceptance for the exact agreement version/hash and contribution head;
the maintainer reviews and acknowledges it before merge.

## License

Copyright (c) 2026 Meshchan Contributors.

Meshchan's first-party code, tools, tests, documentation and original assets are
licensed under the GNU General Public License, version 3 only
(`GPL-3.0-only`). See [LICENSE](LICENSE) for the unmodified license text and
[COPYRIGHT](COPYRIGHT) for the project notice and scope. Third-party components
retain their original licenses and notices. Distribution materials and applicable
corresponding-source requirements are documented in the
[Phase 1E.3 contract](docs/releases/phase-1e3-licenses.md).
The CLA governs incoming contributions and does not change this community
license, transfer contributor copyright, or establish that past contributors
already granted commercial relicensing rights.
