# Phase 2B.6 TCP integration regression

## Source and scope

The starting checkout was clean `master`, tracking `origin/master` at
`1fcb028f4e1dc05f312828feb0bb2101e305b0bb`, tree
`9aa6a1de2afea8f86199578742b032e160fe4d1e`. GitHub shows
[PR #67](https://github.com/007pig/meshchan/pull/67) merged on December 1,
2026. Its final head is `eb559b32b7cc31458a2f21465ccbcb2eb5d665d4`, the
second parent of the merge. The first is
`b6d1149b0cfb701a2902bbcf2fd4a227a7b22d96`, which includes PR #66. The
2B.6 work uses `codex/phase-2b6-integration` from that merge. The initial
tracked diff, staged diff, and untracked-file list were empty. The change
covers the deployment evidence evaluator and its tests, the macOS CI job and
its evidence contract, and the source delivery documentation.

The local host was macOS 27.2.1 (26B131), arm64. Python was stable 3.15.2
at `/opt/homebrew/bin/python3`, resolving to
`/opt/homebrew/opt/python@3.15/bin/python3.15`. The installed Flutter 3.50.0
SDK at `/opt/homebrew/share/flutter` has framework
`ab2912035e160d9cad6306df307576da6128ebdb`, engine
`371f77202a73e8dff57a8b3bff75bca55c090aee`, and bundled Dart 3.14.0 stable
at `bin/cache/dart-sdk/bin/dart`. Apple Clang was 21.0.0
(`clang-2100.4.1.1`). The root lockfile SHA-256 is
`e25ed2f37c339206d8587e42e00a0b901bb37874554813840e2025b03bbf847c`.
The App identity is `0.1.0-rc.1+10`, CLI `0.1.0-rc.1`, schema 1, and
signing `local-adhoc`.
[Product version check](../../tool/check_product_version.py) ·
[Signing policy](../../tool/release_signing_policy.json)

## Integration evidence

`NEW_PASS` records a successful 2B.6 execution. `REUSED_PASS` records an
applicable prior execution whose retained material was checked in 2B.6.
`FAIL`, `BLOCKED`, and `NOT_RUN` identify failures, unavailable inputs or
access, and unexecuted checks. Historical reports with unavailable source
material are identified separately. Retained software evidence applies to
its reviewed inputs, platform, and scope. Even with identical inputs, a
separate native build has its own byte identity.

| Layer | Result | Coverage and evidence |
| --- | --- | --- |
| Link and TCP | `REUSED_PASS` | The 2B.4 full Link receipt shows 345 passing tests on macOS arm64. The included 2B.2 factory, adapter, session, loopback and ownership suites cover the typed target, fresh default factory, streamed framing, bounded time and input, write and input error ordering, Cancel, actual close and reader release, natural peer EOF, and delayed local events owned by the retired attempt. See [2B.2 controls and ownership](phase-2b2-tcp-transport.md#controlled-io-and-loopback-evidence). |
| CLI | `REUSED_PASS` | The retained 2B.5 `final-meshctl.log` ends with 334 passing tests. Product-level applicability comes from the unchanged dispatcher, factory, recording, and dependency inputs. The 2B.3 final process report independently shows 124 expected exits on the complete native product and development bundles, including TCP selection, Info, Watch, signals and output failure, safe projections, relocation, and recorded reopen. Unit tests cover finite send, listen, ping, and respond in recorded and unrecorded modes. See [2B.3 evidence](phase-2b3-cli-tcp.md#verification-boundaries). |
| macOS App | `REUSED_PASS` | The 2B.4 full App receipt shows 296 passing tests, and the retained signed Release guest receipt covers explicit selection, frozen attempt target, shared device gate, Check, Diagnostic, recording, Cancel, and normal Quit. Source and process evidence include actual storage release and observed worker exit. The original guest receipt, signed bundle, and source patch were available. See [2B.4 App evidence](phase-2b4-app-tcp.md#tools-and-evidence). |
| Core and data | `REUSED_PASS` | The 2B.4 Core receipt shows 364 passing tests and the schema guard confirms schema 1. The source App process and earlier native CLI relocation exercised closed-database reopen in an independent process, History, safe export, and absence of the TCP endpoint. Prior data semantics remain covered by the same Core storage tests. |
| Deployment evaluator | See [offline integrity](#offline-integrity) | Regression cases drive the real summary path and exercise App intake proof, retained attachments, known and unknown sends, G1, quiescence, cross-deployment isolation, and retry lineage. The tool derives budgets from argv, preserves case reservations, and retains independent receipts and product identity. |
| Owned TCP software fixtures | See [local checks and CI](#local-checks-and-ci) | CLI TCP smoke is covered by the earlier source and native smoke. The two macOS CI additions drive the real App worker and macOS native CLI against owned IPv4 loopback, with separate evidence directories. |
| Controlled deployment | `NEW_PASS` for the offline procedure | All eight plans, the registry, receipts and attachments, both complete product inventories, and recorded build inputs were available. Workflow results and evidence gaps appear below. This run made no new observations at the deployment. |
| Live deferred cases, new GUI or hardware matrix, distribution | `NOT_RUN` | The operator's December 1 deferral of live C12 and O1–O5 remains in effect. The frozen Build 10 download is separate from the current source, 2B.5 validation products, and 2B.6 software builds. See [source delivery](../releases/phase-2b-delivery.md). |

For applicability, the original 2B.4 `final/outcomes.tsv`, machine-readable
Link, Core, and App receipts, the schema guard, and the VM `acceptance.json`
were rechecked. The 2B.4 source at `b0f4b8bcc4b06ac6d379dda761992335deaaf2ed`
and the 2B.6 base match across Link, Core, App product code, tests, process
harnesses, native/build inputs, workspace manifests, and root lock. The 2B.3
PR-stage runner and `process/process-checks.json` were rechecked against the
retained macOS arm64 bundles. CLI product, synthetic datagram/serial drivers,
smoke scripts, and locked dependency inputs match the reviewed `65f6c38`
source. The subsequent [2B.5](phase-2b5-tcp-deployment.md) changes in the CLI
member were confined to the development peer/channel-audit paths and their
tests. Historical 2B.2 logs were unavailable at the documented path. The Link
result above uses the original 2B.4 full run of the same suite.

## Offline integrity

The final PR #67 source already consumes the ingest-time App measurement and
rehashes retained attachments. Existing focused tests distinguish a changed
App with an unchanged receipt declaration and retained attachments changed or
deleted with the receipt intact. Four new tests failed against the exact
merged evaluator, exposing the unbound App measurement, lost accounting for
a corrupted unreserved App receipt, loss of a known send when a reserved
App receipt's attachment was missing, and an ambiguous retained filename.
The evaluator now binds new measurement records to the plan, receipt, and
App inventory. Legacy measurements without a registry digest remain visible
as observations with insufficient qualification proof. Attachment verification
uses the complete SHA-256 from the receipt, and colliding retained names with
different full digests fail verification.

A damaged App receipt keeps its invocation and plan send ceiling, with the
count marked unknown. A readable receipt with an intact identity but damaged
attachments keeps its reported sends without supplying qualification or an
authoritative remote disposition. The deployment formats, CLI output schema,
and SQLite schema remain version 1.
[Deployment evidence format](../tcp-deployment-acceptance.md)

## Local checks and CI

The macOS job adds `tcp_process`, `native_cli`, and
`tcp_deployment_loopback` after the existing App process checks. The native
bundle is built on macOS before it is handed to the deployment fixture.
`check` retains its existing Linux gates and the CLI TCP smoke. The macOS
App build, XCTest, runtime, and SQLite gates still follow. The captured CI
step log and workflow bytes travel with the job report, and artifact
verification requires the applicable job contract. CI evidence retention is
30 days. See [CI evidence verification](../releases/phase-1e8-ci-retention.md).

| Check | Result | Observation |
| --- | --- | --- |
| Acceptance evaluator regression | `NEW_PASS` | 76 focused tests passed on Python 3.15.2 after the four reproductions against the merge baseline. See `acceptance-baseline-reproductions.log` and `acceptance-focused-final.log`. |
| CI evidence and collector regression | `NEW_PASS` | 27 focused contract and caller tests passed. Missing, failed, and skipped macOS gates cannot produce a complete report. Missing and changed logs also prevent artifact verification. Diagnostic logs remain available for unsuccessful attempts. See `ci-focused.log`. |
| Full Python engineering suite | `NEW_PASS` | All 831 tests passed with Python 3.15.2 through `unittest discover -s tool -p '*_test.py'`. The first run encountered a sandbox restriction on `/bin/ps`. The completed run had the process-table access required by the existing isolated regression fixtures. See `python-full-final.log`. |
| Locked dependencies and source identity | `NEW_PASS` | The locked Flutter dependency resolution and explicit `check_product_version.py --expected-version 0.1.0-rc.1 --app-build 10` check passed. |
| App TCP process | `NEW_PASS` | The default worker and TCP factory exercised six owned peers, each with a natural client EOF. An independent process reopened the three recorded runs and matched History and export. Quit while Check was initializing observed worker exit and zero pending requests or receive ports. The process did not launch AppKit. |
| Native CLI build | `NEW_PASS` | `dart build cli --target=lib/src/meshctl.dart` produced a complete macOS arm64 bundle on the `1fcb028` base with the 2B.6 patch and unchanged product inputs. Inventory `60dfbec786eeb2a581eddd4a30bcd37562a09f9bc3fabd046e5da240c9dfafc0` is distinct from the 2B.5 live bundle and the public download. |
| Native deployment loopback | `NEW_PASS` | The new macOS bundle passed Info, Watch, controlled ERR and synthetic C12 with owned peers. It completed the recorded send and independent matching History/export, and classified a delayed PING as `responseTimeout` with exit 69 and successful local cleanup. Of six fixture connections, five closed with natural client EOF. The fixture closed the sixth connection to exercise C12. |
| Workflow and documentation | `NEW_PASS` | Both jobs' workflow IDs match the capture contract in order. The required shell blocks pass Bash syntax validation. The Markdown check verified 13 files and 639 local links, and `git diff --check` passed. |
| Exact-source hosted CI | Tracked in the PR and CI snapshot | Use the actual tested merge SHA, PR head, run and attempt to identify `check` and `macos-app`. The separate CI snapshot records artifact IDs, digests and size verification when both are available. The tracked source record precedes that checkout-specific evidence. |

The local 2B.6 evidence root is
`/private/tmp/opencode/meshchan-2b6.yxUggg`. Process receipts are stored
separately from one another and from the native build. Local temporary
evidence has no guaranteed retention window.

## Offline replay of the controlled deployment

All eight registry-backed plans were validated and passed as explicit inputs to
`summarize`. The read-only replay used `/opt/homebrew/bin/python3` 3.15.2 and
blocked socket creation, name lookup, and child launch with test doubles.
There were 65 original registry records, including 18 starts, 18 finishes,
and 29 ingested receipts. The replay used original retained copies, including
failed attempts and retries. The input registry, receipts, old summaries, and
historical measurements were preserved in place.

The early 2B.5 summary reported 15 qualified workflows and 20 known sends.
Replaying the exact merged baseline evaluator (source SHA-256
`ca5532a5511335e833b73507035abe141318525e02c9d788c9bdad197bba6d0a`) verified
integrity and reproduced the nine qualifications in the later review, with
20 known application sends and a 21-send upper bound. Missing exact listener
delivery evidence and the unclosed A2 retest reservation account for the
change already present in the merge. Sends count application attempts. The
tally keeps failures, unsent operations, and remote work after local exit
visible. A counted send can lack a product OK, remote delivery, or an observed
RF transmission.

The 2B.6 replay found eight qualified workflows and the same 20 known sends,
21-send upper bound, and passing integrity check. The five legacy App
sidecars report an intake measurement, but none has a digest in its registry
entry. The App observations remain available, with App Check downgraded from
`QUALIFIED` to `UNVERIFIED` and all App workflows withheld. A present-day
rehash of the signed App cannot supply the missing historical linkage.
The eight qualifications cover the exclusive initial start and CLI Info,
Watch, controlled ERR, Ping, Respond, recorded operation, and Cancel. Ledger
and quiescence verdicts remain the same. Raw send/listen qualification still
needs independent product-listener payload attribution.

The private replay directory `/private/tmp/opencode/meshchan-2b6-history`
retains the exact evaluator sources, eight validation reports for each run,
source-material SHA-256 manifests, product/attempt joins, and the independent
new `phase-2b6-final-summary.json`. The final evaluator SHA-256 is
`b321c7be480cf3af13f120f4fda9a2acca0e6d50230f1f3f0345f073e9426228` and the
summary SHA-256 is
`17f51dfaef1e23d9657add3a17b91ba4d2955a5e7a0c0731a5d4fe92f4fad4b7`.
The separate input manifest binds original plan and registry bytes, receipts,
retained attachments and execution records, and previously saved summaries.
The original inputs rechecked against that manifest after the replay. The
private evidence remains outside Git with owner-only access and no guaranteed
temporary-directory retention.

### Plan and attempt mapping

Every plan below names the same full CLI and App inventories, listed in
[artifact identity](#artifact-identity-and-applicability). The table shows
which one supplied the observations. SHA-256 prefixes identify the plans in
the private `plan-product-map` files, which retain the full plan and input
digests, case-to-product joins, registry invocation/receipt IDs, counterpart
verdicts, and complete timeline.

| Original plan | Plan SHA-256 prefix | Products and decisive observations | Known sends / upper bound |
| --- | --- | --- | --- |
| r2 | `22903558da08` | CLI C1 Info, C2 Watch, and C4 controlled ERR pass with the recorded r2 start boundaries, G0 metadata and G1. | 1 / 1 |
| r3 | `0f9ae796f669` | CLI C3 never started the initiator after the receiver guard failed, and C5 lacks planned payload delivery evidence. C6–C9 prove the exact diagnostic round trips and recording. The initial C11 failed before the retest. App receipts cover A1, original A2, A3, and A4. Original A2's CLI responder did not confirm the planned PONG. | 12 / 12 |
| r3 C3 retest | `8e93287f11aa` | CLI `C3-send.r2-5270` retains local send/receive observations with no independent binding of the planned payload to delivery. | 1 / 1 |
| r3 C11 retest | `5fb81f46be53` | CLI `C11-cancel.r2-ccbc` passes with the active signal and exact counterpart response. The original failure remains separate. | 2 / 2 |
| r3 A2 retest | `67b3cf7975e6` | CLI counterpart for `A2-app-diagnostic.r2-f327` failed and no matching App closure receipt was retained. The App send and Companion ownership reservation remain pending. | 0 / 1 |
| r3 A2 third attempt | `dad13b02bba3` | CLI counterpart responds, with an App receipt and History/export for `A2-app-diagnostic.r3-4178`. The outstanding earlier reservation prevents a qualified start. | 2 / 2 |
| r4 | `416ccf07ce26` | A new G1 is supported by a captured server-observed disconnect. No product case ran under r4. | 0 / 0 |
| r5 | `3677903b3c1c` | CLI C1, C2 and C10 observations, plus G1 and a C10 server receipt. The unresolved earlier App attempt leaves each r5 start `UNCONFIRMED`; the qualified Info and Watch workflows use the r2 cases. | 2 / 2 |

The evaluator retained 16 passing and two failed quiescence observations.
The failed boundaries cover an earlier A1 observation and the A2 retest's
attempted start boundary. A1's later independent boundary had passed under
the merge evaluator. A local close, time delay, new socket, free App gate,
or process exit leaves remote work dependent on independent disposition.

### Artifact identity and applicability

| Artifact | Verified identity and source inputs | Scope |
| --- | --- | --- |
| Native CLI used in 2B.5 | Source `b6d1149b0cfb701a2902bbcf2fd4a227a7b22d96` with clean compiled inputs per original `native/source.txt` and build log. Dart 3.14.0 on macOS arm64, compiler from `/usr/bin`, with complete `bin/meshctl`, `liblibserialport_plus.dylib`, and `libsqlite3.dylib`. Their remeasured inventory equals `802cb6d40f1d587b71e359570dd636420a43961ba46efd1efb86e5d5520f7f7d`. All three Mach-O files are arm64 with ad hoc signatures. | The CLI cases and the separate Heltec counterpart in the plan mapping. Build evidence and process identity are independent of the version string. |
| Signed App used in 2B.5 | The original 2B.4 build base is `1185ea58729dcf4cd932f6976cd3a634ebcd3da3` plus source patch SHA-256 `6047f7ba93f7935337dcc9e15755601b36ab8030fd1e63fc59b2e6605083085a`, byte-identical to the App `lib` and macOS diff through `b0f4b8bcc4b06ac6d379dda761992335deaaf2ed`. Workspace package and lock inputs match. The complete 29-file, 12-link signed App inventory equals `c87baaa28c5a68ac11ef4897f0acdb72d1d9d01985785f5109b3caadc7597c57`. The retained and newly read-only verified App has identifier `org.meshchan.meshchan`, ad hoc CDHash `ef80d563e1661014bdefe9dcfcaef842e4ac03fd`, and empty effective entitlements. Runner, AOT, engine, serial and SQLite frameworks are arm64/x86_64; acceptance executed on arm64. | The 2B.4 guest software observations and the five historical App receipts. Current inventory and signature checks establish the retained artifact's identity today. Receipt-bound observations establish historical behavior. |
| Source-only development peer and channel audit | Original `peer-info-1/source.txt`, `peer-info-6/source.txt`, and `channel-audit-{1,3}/source.txt` bind the early and later source variants to base `b6d1149`. The early runner hash is `3dc77187296d45a3faecce43663e282f081fea23b2bd0a836d8cf67721c58c3f` at that base. The later runner is `5fd116171e27808490856c53cbcadefba0e3fe00198f5915eaf8f289acfb10d7`, matching the merged 2B.5 file. Audit entry point changed from `659d9cb175386912d90e5bc32b06428ddf54b2d9c74f561d05791d2b0b985bd8` to `5357bfb6550a129360853fc6e24db379c78e43955365ffd489d1eac8918057c6`. These are Dart source runs on the same host and lockfile, without a distributable peer bundle. | Adjacent read-only preflight and audit observations. The eight plans used the native CLI counterpart on the Heltec and contain no `products.peer` identity. |
| Earlier CLI TCP smoke | The retained 2B.3 PR-stage product bundle remeasures to inventory `b0061ca02b019ddb7d90e1a33667b0f80ba9a939ef7a99e0bf71c483d84946bf`, with the complete serial observation and datagram probe inventory recorded separately. It was built from the PR #65 source with the same locked inputs. | Source, native and relocated software smoke only. The independently built 2B.5 CLI has a different executable digest. |
| Acceptance evaluator | 2B.5 live execution receipts record the plan, authorization, product inventory, and Python version. The exact pre-merge Python bytes for every original invocation are not pinned in those receipts. The later review source is bound by the merge snapshot and its digest above. Phase 2B.6 retains the exact evaluator and input digests for its own replay. | Offline evaluation and owned software harness. Tool identity is separate from the evaluated products and their deployment. |
| Public Build 10 | Frozen source `c5cd5021da5e62c60127678b650d970721263296`, before 2A and 2B. | The public downloads retain their original release scope. A matching version string conveys no 2B byte identity. |

## Deployment and resumption boundaries

The controlled observations apply to Repeater `1.1.5.dev231`, Core
`1.1.4.dev9`, a literal LAN endpoint, the exclusive single-product-client
procedure, `local` and `link` Fabric, and the independent Heltec V4.3 on
MeshCore `1.18.0` with the above product bytes. Installed service metadata
agrees with the reviewed source versions. A byte-level binding for the
installed services and a complete modem firmware identity are unavailable.
The results support the stated deployment only. Other openHop builds,
WebSocket, native Wi-Fi/Ethernet, and serial bridges require their own scope.

- The final 60-second r5 Watch directly observed three `0x09` responses. The
  partial empty `0x0A` and `0x83` capability evidence follows from the C11
  retest counts and the receive-loop structure. C3 and C5 retain the local
  `0x3E`/OK and `0x1B` observations without exact payload-to-delivery proof.
- C10 wrote the PING and exited with `responseTimeout` while sending, with
  no OK and no matching product PONG. Local cleanup succeeded. The independent
  server and counterpart receipt supports a missed response window and leaves
  airtime start and duty-cycle causation open. C10 lacked a qualified start.
- The observed A1–A4 flows used independent server boundaries for each App
  attempt. That procedure leaves ordinary Check → Diagnostic unverified.
  The App was launched from its executable by a host already authorized for
  Local Network access. Finder's first LAN connection behavior is unverified.
- Replacement and manual retry while earlier server work is unresolved remain
  unsupported on this deployment. Cross-interface reply or inbox ownership
  remains unverified. A new build or enforced admission policy changes the
  deployment identity and requires independent evidence.

| Deferred item | Current status and evidence needed to resume |
| --- | --- |
| Live C12 | `NOT_RUN`. The owned fixture exercises a synthetic Watch fault boundary. Live verification needs an independently timestamped, reviewed fault limited to the exact test socket after Watch readiness, or a separately scoped modem-loss method that demonstrates how that socket terminates. |
| Live O1 and O2 | `NOT_RUN`. Attribute running commands and queued replies to their origin, independently observe write destination or discard, or prove that enforced admission withheld the next connection until remote disposition. |
| Live O3 | `NOT_RUN`. Establish the prior Check's command/reply disposition and the subsequent Diagnostic's admission and reply ownership without substituting independent start windows for the workflow under test. |
| Live O4 | `NOT_RUN`. Establish retry reply isolation after timeout or Cancel, or enforce and observe that the admission boundary waits for known disposition. |
| Live O5 | `NOT_RUN`. Attribute both interfaces' command and inbox activity, reply destination, and enqueue, write, discard, or denied admission for each relevant operation. |
| Finder first LAN connection | `NOT_RUN`. A future run needs the exact signed App, a fresh Finder-attributed LAN permission state, and an owned endpoint and authorization covering the observed prompt and result. |

The [2B.5 resumption conditions](phase-2b5-tcp-deployment.md#inputs-still-required)
and [2B.1 frozen ledger](phase-2b1-tcp-contract.md#first-deployment-qualification)
preserve the original scope. The operator and the relevant follow-up stage
select the next live window. The [2B delivery entry](../releases/phase-2b-delivery.md)
links the handoff for 2C through 2F.
