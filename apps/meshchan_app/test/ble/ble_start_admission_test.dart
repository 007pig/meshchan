import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/diagnostic_fixture.dart' show diagnosticRequest;
import 'support/fake_ble_backend.dart';

void main() {
  test('host Prepare timeout keeps the runtime available', () async {
    final fixture = await _HostFixture.start();
    final start = fixture.startCheck();
    final sent = await fixture.next<PrepareBleStart>();
    fixture.clock.current = sent.originCutoff;
    fixture.clock.fireDue();
    await expectLater(
      start.accepted,
      throwsA(_hostFault(CoordinationFault.bleAdmissionTimeout)),
    );
    await fixture.lateApproval();
    expect(await fixture.status(), 0);
    expect(fixture.runtime.snapshot.phase, RuntimePhase.ready);
    await fixture.close();
  });

  test(
    'host draft freeze ignores a late Prepared, then admits a new Start',
    () async {
      final fixture = await _HostFixture.start();
      final start = fixture.startCheck();
      await fixture.next<PrepareBleStart>();
      final decision = await fixture.runtime.beginDraftDecision(1);
      await expectLater(
        start.accepted,
        throwsA(_hostFault(CoordinationFault.stopped)),
      );
      await fixture.lateApproval();
      expect(await fixture.status(), 0);
      await fixture.runtime.endDraftDecision(decision);
      final next = fixture.startCheck();
      await fixture.next<PrepareBleStart>();
      await fixture.lateApproval();
      await next.accepted;
      expect(await fixture.status(), 1);
      await fixture.close();
    },
  );

  test(
    'the originating deadline wins and a silent root cannot hold the gate',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 2);
      final id = fixture.send(PrepareBleStart(fixture.diagnostic(1), origin));
      final prepare = await fixture.next<BleBridgePreflight>();
      expect(prepare.cutoff, origin);
      expect(fixture.worker.gate.state, DeviceGateState.occupied);
      expect(fixture.worker.snapshot.operation, isNull);
      expect(
        (await fixture.reply(fixture.send(const ListDrafts()))).value,
        isA<DraftPage>(),
      );
      fixture.clock.current = origin;
      fixture.clock.fireDue();
      expect(
        (await fixture.reply(id)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      await fixture.next<BleBridgeRetirePreflight>();

      // The old correlated approval crosses a real mailbox after retirement.
      fixture.approve(prepare);
      final next = fixture.send(
        PrepareBleStart(
          fixture.diagnostic(2),
          fixture.clock.now() + const Duration(seconds: 20),
        ),
      );
      final newer = await fixture.next<BleBridgePreflight>();
      expect(newer.cutoff, fixture.clock.now() + const Duration(seconds: 5));
      fixture.approve(newer);
      final reply = await fixture.reply(next);
      expect((reply.value as BleStartPrepared).scope, newer.scope);
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'an approval delivered at the cutoff expires before its Timer',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 1);
      final id = fixture.send(PrepareBleStart(fixture.check(1), origin));
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.clock.current = origin;
      fixture.approve(prepare);
      expect(
        (await fixture.reply(id)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);
      await fixture.close();
    },
  );

  test(
    'Commit at the cutoff retires the original lease before any work',
    () async {
      final fixture = await _WorkerFixture.start();
      final origin = fixture.clock.now() + const Duration(seconds: 1);
      final id = fixture.send(PrepareBleStart(fixture.check(1), origin));
      final request = await fixture.next<BleBridgePreflight>();
      fixture.approve(request);
      final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
      fixture.clock.current = origin;
      final commit = fixture.send(CommitBleStart(prepared));
      expect(
        (await fixture.reply(commit)).error?.host,
        CoordinationFault.bleAdmissionTimeout,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);
      await fixture.next<BleBridgeRetirePreflight>();
      await fixture.close();
    },
  );

  test(
    'freeze wins against prepared Commit and Resume requires a new Start',
    () async {
      final fixture = await _WorkerFixture.start();
      final id = fixture.send(
        PrepareBleStart(
          fixture.diagnostic(1),
          fixture.clock.now() + const Duration(seconds: 8),
        ),
      );
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.approve(prepare);
      final prepared = (await fixture.reply(id)).value! as BleStartPrepared;
      const decision = DraftDecision(1, 1);
      expect(
        (await fixture.reply(fixture.send(BeginDraftDecision(decision)))).error,
        isNull,
      );
      final refused = await fixture.reply(
        fixture.send(CommitBleStart(prepared)),
      );
      expect(refused.error?.host, CoordinationFault.stopped);
      expect(fixture.worker.snapshot.operation, isNull);
      expect(fixture.worker.gate.state, DeviceGateState.free);
      final save = fixture.send(
        WriteDraft(
          title: 'Prepared work did not block Save',
          body: 'Owned test fixture',
          session: 1,
          decision: decision,
        ),
      );
      expect((await fixture.reply(save)).value, isA<DraftValue>());
      expect(
        (await fixture.reply(fixture.send(EndDraftDecision(decision)))).error,
        isNull,
      );
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared)))).error,
        isNotNull,
      );
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'Cancel a pending Check and Stop a pending diagnostic without root',
    () async {
      final fixture = await _WorkerFixture.start();
      final cutoff = fixture.clock.now() + const Duration(seconds: 10);
      final check = fixture.send(PrepareBleStart(fixture.check(1), cutoff));
      await fixture.next<BleBridgePreflight>();
      expect(
        (await fixture.reply(fixture.send(const CancelDeviceCheck(1)))).error,
        isNull,
      );
      expect(
        (await fixture.reply(check)).error?.host,
        CoordinationFault.startCanceled,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.deviceCheck, isNull);

      await fixture.next<BleBridgeRetirePreflight>();
      final diagnostic = fixture.send(
        PrepareBleStart(fixture.diagnostic(1), cutoff),
      );
      await fixture.next<BleBridgePreflight>();
      expect(
        (await fixture.reply(fixture.send(const StopRuntime()))).error,
        isNull,
      );
      expect(
        (await fixture.reply(diagnostic)).error?.host,
        CoordinationFault.stopped,
      );
      expect(fixture.worker.gate.state, DeviceGateState.free);
      expect(fixture.worker.snapshot.operation, isNull);
      await fixture.close();
    },
  );

  test(
    'Commit transfers one lease and its old Timer cannot revoke it',
    () async {
      final fixture = await _WorkerFixture.start();
      final cutoff = fixture.clock.now() + const Duration(seconds: 2);
      final start = fixture.send(
        PrepareBleStart(fixture.diagnostic(1), cutoff),
      );
      final prepare = await fixture.next<BleBridgePreflight>();
      fixture.approve(prepare);
      final prepared = (await fixture.reply(start)).value! as BleStartPrepared;
      final lease = fixture.worker.gate.generation;
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared)))).value,
        isA<Accepted>(),
      );
      final committed = await fixture.next<BleBridgeCommit>();
      expect(committed.scope.lease, lease);
      fixture.clock.current = cutoff;
      fixture.clock.fireDue();
      expect(fixture.worker.gate.generation, lease);
      expect(fixture.worker.snapshot.operation?.attemptId, 1);
      expect(
        (await fixture.reply(fixture.send(CommitBleStart(prepared))))
            .error
            ?.host,
        CoordinationFault.staleRequest,
      );
      // Apply Cancel before start can reach Open, or return an affirmative
      // no-submission Release if Open has already reached the fake endpoint.
      await fixture.reply(fixture.send(const CancelRecordedDiagnostic(7, 1)));
      await fixture.close();
    },
  );
}

final class _WorkerFixture {
  static Future<_WorkerFixture> start() async {
    final directory = await Directory.systemTemp.createTemp(
      'ble-start-admission-',
    );
    final fixture = _WorkerFixture(directory);
    fixture.worker.start();
    await fixture.events.stream.firstWhere(
      (event) =>
          event is SnapshotEvent && event.snapshot.phase == RuntimePhase.ready,
    );
    await fixture.next<BleBridgeAttach>();
    addTearDown(() => directory.delete(recursive: true));
    return fixture;
  }

  _WorkerFixture(this.directory) {
    messages = StreamIterator(ordered);
    control.listen((message) {
      if (message is BleBridgeClose) {
        message.reply.send(
          BleBridgeRelease(
            runtime: message.runtime,
            attempt: message.attempt,
            request: message.request,
            nativeGeneration: null,
            write: message.write,
            release: BleBridgeReleaseFact.released,
            submission: BleWriteSubmission.notSubmitted,
          ),
        );
      }
    });
    worker = WorkerDispatcher(
      WorkerBootstrap(
        7,
        directory.path,
        controller.sendPort,
        bleBridge: BleBridgeEndpoint(
          runtime: 7,
          ordered: ordered.sendPort,
          control: control.sendPort,
        ),
      ),
      bleClock: clock,
      bleEvidence: const _Evidence(),
      send: (event) {
        if (event is RequestReply) {
          replies
              .putIfAbsent(event.id, Completer<RequestReply>.new)
              .complete(event);
        }
        events.add(event);
      },
      finish: () {},
    );
  }

  final Directory directory;
  final controller = ReceivePort(),
      ordered = ReceivePort(),
      control = ReceivePort();
  final events = StreamController<WorkerEvent>.broadcast();
  final replies = <int, Completer<RequestReply>>{};
  final clock = _ManualClock();
  final target = BleTarget(selectionId: 'transient-selection');
  late final StreamIterator<Object?> messages;
  late final WorkerDispatcher worker;
  int _id = 0;

  DeviceStartRequest check(int id) =>
      StartDeviceCheck(id, target, const DeviceCheckOptions());
  DeviceStartRequest diagnostic(int id) =>
      StartRecordedDiagnostic(id, target, diagnosticRequest());

  int send(RuntimeRequest request) {
    worker.receive(RequestEnvelope(7, ++_id, request));
    return _id;
  }

  Future<RequestReply> reply(int id) =>
      replies.putIfAbsent(id, Completer<RequestReply>.new).future;

  Future<T> next<T>() async {
    expect(await messages.moveNext(), isTrue);
    expect(messages.current, isA<T>());
    return messages.current as T;
  }

  void approve(BleBridgePreflight request) => request.reply.send(
    BleBridgePreflightResult(
      scope: request.scope,
      grant: BleBridgeGrant(
        scope: request.scope,
        target: request.target,
        path: 1,
        cutoff: request.cutoff,
      ),
    ),
  );

  Future<void> close() async {
    final report = events.stream
        .where((event) => event is ReleaseReport)
        .cast<ReleaseReport>()
        .first;
    send(const ShutdownRuntime());
    final released = await report;
    expect(released.resourcesReleased, isTrue);
    worker.receive(const ReleaseAcknowledged(7));
    await messages.cancel();
    ordered.close();
    control.close();
    controller.close();
    await events.close();
  }
}

final class _Evidence implements BlePathEvidenceProvider {
  const _Evidence();

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) =>
      BlePathQuiescence(
        runtime: request.runtime,
        target: request.target,
        path: request.path,
        observedAt: request.now,
        validUntil: request.now + const Duration(seconds: 30),
      );
}

final class _ManualClock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 1);
  final _timers = <_ManualTimer>[];

  @override
  Duration now() => current;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    final timer = _ManualTimer(current + delay, callback);
    _timers.add(timer);
    return timer;
  }

  void fireDue() {
    for (final timer in _timers.toList()) {
      if (timer.isActive && current >= timer.cutoff) timer.fire();
    }
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this.cutoff, this.callback);
  final Duration cutoff;
  final void Function() callback;

  @override
  bool isActive = true;
  @override
  int tick = 0;

  void fire() {
    cancel();
    tick++;
    callback();
  }

  @override
  void cancel() => isActive = false;
}

Matcher _hostFault(CoordinationFault fault) =>
    isA<RuntimeFault>().having((error) => error.host, 'host fault', fault);

enum _HostCommand { sendPrepared, commitCount }

final class _HostFixture {
  static Future<_HostFixture> start() async {
    final fixture = _HostFixture();
    await fixture.runtime.start();
    fixture.worker = await fixture.next<SendPort>();
    return fixture;
  }

  _HostFixture() {
    messages = StreamIterator(events);
    runtime = RuntimeController(
      resolveDirectory: () async => '/unused',
      bleDiscovery: BleDiscoveryOwner(backend),
      bleClock: clock,
      entry: _hostFixtureEntry(events.sendPort),
    );
  }

  final backend = FakeBleBackend();
  final clock = _ManualClock();
  final events = ReceivePort();
  late final StreamIterator<Object?> messages;
  late final RuntimeController runtime;
  late final SendPort worker;

  DeviceCheckHandle startCheck() => runtime.startDeviceCheck(
    BleTarget(selectionId: 'host-prepare-selection'),
    const DeviceCheckOptions(),
  );

  Future<T> next<T>() async {
    expect(await messages.moveNext(), isTrue);
    expect(messages.current, isA<T>());
    return messages.current as T;
  }

  Future<void> lateApproval() async {
    worker.send(_HostCommand.sendPrepared);
    // The following response is on the same worker→controller port and
    // establishes that the controller had a chance to process Prepared.
    await runtime.request(const GetStatus());
  }

  Future<int> status() {
    worker.send(_HostCommand.commitCount);
    return next<int>();
  }

  Future<void> close() async {
    expect((await runtime.shutdown()).canExit, isTrue);
    await messages.cancel();
    events.close();
    await backend.detach();
  }
}

void Function(WorkerBootstrap) _hostFixtureEntry(SendPort observer) => (b) {
  final port = ReceivePort();
  final snapshot = RuntimeSnapshot(
    generation: b.generation,
    phase: RuntimePhase.ready,
    owner: OwnerFact.held,
  );
  int? preparingId;
  PrepareBleStart? preparing;
  var commits = 0;
  port.listen((message) {
    switch (message) {
      case _HostCommand.sendPrepared:
        final start = preparing!;
        b.events.send(
          RequestReply(
            b.generation,
            preparingId!,
            value: BleStartPrepared(
              BleBridgeScope(
                runtime: b.generation,
                lease: 1,
                start: start.start.id,
                kind: start.start.kind,
                preflight: preparingId!,
              ),
              start.originCutoff,
            ),
          ),
        );
      case _HostCommand.commitCount:
        observer.send(commits);
      case RequestEnvelope(:final id, :final request):
        switch (request) {
          case PrepareBleStart():
            preparingId = id;
            preparing = request;
            observer.send(request);
          case BeginDraftDecision():
            b.events.send(
              RequestReply(b.generation, id, value: request.decision),
            );
          case ShutdownRuntime():
            b.events.send(
              ReleaseReport(
                b.generation,
                id,
                RuntimeSnapshot(
                  generation: b.generation,
                  phase: RuntimePhase.closed,
                  owner: OwnerFact.released,
                  stopReceived: true,
                  stopApplied: true,
                  admissionPaused: true,
                ),
                true,
              ),
            );
          default:
            if (request is CommitBleStart) commits++;
            b.events.send(
              RequestReply(b.generation, id, value: const Accepted()),
            );
        }
      case ReleaseAcknowledged():
        port.close();
      default:
        break;
    }
  });
  b.events.send(WorkerHello(b.generation, port.sendPort));
  b.events.send(SnapshotEvent(b.generation, snapshot));
  observer.send(port.sendPort);
};
