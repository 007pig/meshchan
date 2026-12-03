import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart' show CoreErrorCode;
import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, TcpTarget, UsbSerialTarget;

import '../../tool/device_fixture.dart' show DeviceFixtureTransport;
import '../../tool/diagnostic_fixture.dart'
    show DiagnosticFixtureTransport, diagnosticRequest;

void main() {
  test(
    'raw scan lease excludes device paths and quarantines unproved release',
    () async {
      final fixture = _RawWorker();
      await fixture.start();
      final worker = fixture.worker;
      final first = fixture.reserve();
      expect(worker.gate.state, DeviceGateState.occupied);
      const busy = CoordinationFault.deviceBusy;
      expect(fixture.send(const ReserveBleScan()).error?.host, busy);
      expect(fixture.send(const RefreshDevicePorts(1)).error?.host, busy);
      for (final target in [
        UsbSerialTarget(portPath: 'fixture'),
        TcpTarget(host: 'fixture.invalid', port: 5000),
      ]) {
        expect(
          fixture
              .send(StartDeviceCheck(1, target, const DeviceCheckOptions()))
              .error
              ?.host,
          busy,
        );
        expect(
          fixture
              .send(StartRecordedDiagnostic(1, target, diagnosticRequest()))
              .error
              ?.host,
          busy,
        );
      }
      expect(fixture.enumerations, 0);
      expect(fixture.checkFactories, 0);
      expect(fixture.diagnosticFactories, 0);
      expect(fixture.send(const GetStatus()).error, isNull);

      fixture.release(first, BleScanReleaseFact.unused);
      expect(worker.gate.state, DeviceGateState.free);
      final second = fixture.reserve();
      expect(second.lease, greaterThan(first.lease));
      fixture.release(first, BleScanReleaseFact.released);
      for (final stale in [
        BleScanRelease(
          second.generation + 1,
          second.requestId,
          second.lease,
          BleScanReleaseFact.released,
        ),
        BleScanRelease(
          second.generation,
          first.requestId,
          second.lease,
          BleScanReleaseFact.released,
        ),
        BleScanRelease(
          second.generation,
          second.requestId,
          first.lease,
          BleScanReleaseFact.released,
        ),
      ]) {
        worker.receive(stale);
        expect(worker.gate.state, DeviceGateState.occupied);
      }

      fixture.release(second, BleScanReleaseFact.unconfirmed);
      expect(worker.gate.state, DeviceGateState.quarantined);
      expect(worker.snapshot.error?.cleanupUnconfirmed, isTrue);
      expect(fixture.send(const RefreshDevicePorts(2)).error, isNotNull);
      fixture.release(second, BleScanReleaseFact.unused);
      expect(worker.gate.state, DeviceGateState.quarantined);
      final closing = fixture.shutdown();
      expect(fixture.stopRequested.single.lease, second.lease);
      expect(worker.snapshot.owner, OwnerFact.held);
      expect(fixture.releaseReported, isFalse);
      fixture.release(second, BleScanReleaseFact.released);
      await closing;
      expect(worker.gate.state, DeviceGateState.free);
      expect(worker.snapshot.owner, OwnerFact.released);
      expect(fixture.finishes, 1);
    },
  );

  test(
    'late scan release preserves an already admitted offline error',
    () async {
      final fixture = _RawWorker();
      await fixture.start();
      final scan = fixture.reserve();
      final offline = fixture.sendQueued(const ListDrafts(size: 0));
      fixture.release(scan, BleScanReleaseFact.unconfirmed);
      expect((await offline).error?.core, CoreErrorCode.invalidInput);
      expect(fixture.worker.snapshot.phase, RuntimePhase.fault);
      expect(fixture.worker.snapshot.gate, DeviceGateState.quarantined);
      expect(
        fixture.worker.snapshot.error?.host,
        CoordinationFault.releaseUnconfirmed,
      );

      fixture.release(scan, BleScanReleaseFact.released);
      expect(fixture.worker.snapshot.gate, DeviceGateState.free);
      expect(fixture.worker.snapshot.phase, RuntimePhase.ready);
      expect(fixture.worker.snapshot.error?.core, CoreErrorCode.invalidInput);
      expect(
        (await fixture.sendQueued(const ListDrafts())).value,
        isA<DraftPage>(),
      );
      await fixture.shutdown();
    },
  );

  for (final kind in ['USB Check', 'TCP Check', 'recorded diagnostic']) {
    test('raw $kind holds the device lease against scans', () async {
      final fixture = _RawWorker();
      await fixture.start();
      final usb = UsbSerialTarget(portPath: 'fixture');
      final tcp = TcpTarget(host: 'fixture.invalid', port: 5000);
      final recorded = kind == 'recorded diagnostic';
      final request = recorded
          ? StartRecordedDiagnostic(1, usb, diagnosticRequest())
          : StartDeviceCheck(
              1,
              kind == 'TCP Check' ? tcp : usb,
              const DeviceCheckOptions(),
            );
      expect(fixture.send(request).value, isA<Accepted>());
      expect(fixture.worker.gate.state, DeviceGateState.occupied);
      expect(
        fixture.send(const ReserveBleScan()).error?.host,
        CoordinationFault.deviceBusy,
      );
      await (recorded ? fixture.diagnostic : fixture.check).closing.future;
      expect(
        fixture.send(const ReserveBleScan()).error?.host,
        CoordinationFault.deviceBusy,
      );
      expect(fixture.grants, isEmpty);
      fixture.unblockDevice();
      await fixture.when((status) => status.gate == DeviceGateState.free);
      final granted = fixture.reserve();
      fixture.release(granted, BleScanReleaseFact.unused);
      expect(fixture.checkFactories, recorded ? 0 : 1);
      expect(fixture.diagnosticFactories, recorded ? 1 : 0);
      expect(fixture.enumerations, 0);
      await fixture.shutdown();
    });
  }

  test('raw business requests still reject a BLE selection', () async {
    final fixture = _RawWorker();
    await fixture.start();
    final ble = BleTarget(selectionId: 'private-test-token');
    expect(
      fixture
          .send(StartDeviceCheck(1, ble, const DeviceCheckOptions()))
          .error
          ?.host,
      CoordinationFault.invalidState,
    );
    expect(
      fixture
          .send(StartRecordedDiagnostic(1, ble, diagnosticRequest()))
          .error
          ?.host,
      CoordinationFault.invalidState,
    );
    expect(fixture.worker.gate.state, DeviceGateState.free);
    expect(fixture.checkFactories, 0);
    expect(fixture.diagnosticFactories, 0);
    await fixture.shutdown();
  });
}

class _RawWorker {
  _RawWorker() {
    worker = WorkerDispatcher(
      WorkerBootstrap(1, _directory.path, _port.sendPort),
      send: (event) {
        switch (event) {
          case RequestReply():
            _reply = event;
            _pending.remove(event.id)?.complete(event);
          case SnapshotEvent():
            _snapshots.add(event.snapshot);
          case BleScanGranted():
            grants.add(event);
          case BleScanStopRequested():
            stopRequested.add(event);
          case ReleaseReport():
            _released.complete(event);
          default:
            break;
        }
      },
      finish: () => finishes++,
      enumeratePorts: () {
        enumerations++;
        return const [];
      },
      createCheckTransport: (_) {
        checkFactories++;
        return check;
      },
      createDiagnosticTransport: (_) {
        diagnosticFactories++;
        return diagnostic;
      },
    );
    addTearDown(() async {
      unblockDevice();
      if (grants.isNotEmpty) release(grants.last, BleScanReleaseFact.released);
      if (!_released.isCompleted) await shutdown();
      await _snapshots.close();
      _port.close();
      _directory.deleteSync(recursive: true);
    });
  }

  final _directory = Directory.systemTemp.createTempSync(
    'meshchan-ble-dispatch-',
  );
  final _port = ReceivePort();
  final _snapshots = StreamController<RuntimeSnapshot>.broadcast();
  final _released = Completer<ReleaseReport>();
  final _cleanup = Completer<void>();
  final _pending = <int, Completer<RequestReply>>{};
  final grants = <BleScanGranted>[];
  final stopRequested = <BleScanStopRequested>[];
  late final check = DeviceFixtureTransport(closeBarrier: _cleanup);
  late final diagnostic = DiagnosticFixtureTransport(closeBarrier: _cleanup);
  late final WorkerDispatcher worker;
  RequestReply? _reply;
  int _id = 0;
  int enumerations = 0,
      checkFactories = 0,
      diagnosticFactories = 0,
      finishes = 0;
  bool get releaseReported => _released.isCompleted;

  Future<void> start() async {
    worker.start();
    await when((status) => status.phase == RuntimePhase.ready);
  }

  Future<RuntimeSnapshot> when(bool Function(RuntimeSnapshot) predicate) {
    final snapshot = worker.snapshot;
    return predicate(snapshot)
        ? Future.value(snapshot)
        : _snapshots.stream
              .firstWhere(predicate)
              .timeout(const Duration(seconds: 10));
  }

  RequestReply send(RuntimeRequest request) {
    _reply = null;
    worker.receive(RequestEnvelope(1, ++_id, request));
    return _reply!;
  }

  Future<RequestReply> sendQueued(RuntimeRequest request) {
    final id = ++_id;
    final reply = _pending[id] = Completer<RequestReply>();
    worker.receive(RequestEnvelope(1, id, request));
    return reply.future.timeout(const Duration(seconds: 10));
  }

  BleScanGranted reserve() {
    expect(send(const ReserveBleScan()).value, isA<Accepted>());
    return grants.last;
  }

  void release(BleScanGranted grant, BleScanReleaseFact fact) => worker.receive(
    BleScanRelease(grant.generation, grant.requestId, grant.lease, fact),
  );

  void unblockDevice() {
    if (!_cleanup.isCompleted) _cleanup.complete();
  }

  Future<void> shutdown() async {
    worker.receive(RequestEnvelope(1, ++_id, const ShutdownRuntime()));
    expect(
      (await _released.future.timeout(const Duration(seconds: 10)))
          .resourcesReleased,
      isTrue,
    );
    worker.receive(const ReleaseAcknowledged(1));
  }
}
