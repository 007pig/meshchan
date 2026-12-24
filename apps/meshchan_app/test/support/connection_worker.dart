import 'dart:async';
import 'dart:isolate';

import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_app/runtime/worker.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/device_fixture.dart';
import '../../tool/diagnostic_fixture.dart';
import 'connection_barrier.dart';

const fixturePath = ' private-USB-marker ';

enum ConnectionAction {
  delayPauseSnapshot,
  holdRestore,
  holdList,
  failList,
  holdPorts,
  replayPorts,
  usbCounts,
  emptyPorts,
  failPorts,
  holdReply,
  holdStart,
  forward,
  deliver,
  deliverReadFailure,
  holdCommit,
  holdGate,
  holdChange,
  proceed,
  fail,
  counts,
  holdOpen,
}

void Function(WorkerBootstrap) connectionWorker(
  SendPort observer,
) => (bootstrap) {
  final port = ReceivePort();
  final transports = <DeviceFixtureTransport>[];
  int enumerations = 0, confirmations = 0, commits = 0, records = 0;
  List<String> paths = const [fixturePath];
  bool holdPorts = false;
  RequestReply? savedPorts;
  ConnectionAction? portResult;
  bool holdRestore = false, holdList = false;
  bool failList = false, holdNext = false, holdStart = false;
  bool delayPause = false;
  SnapshotEvent? pauseSnapshot;
  RequestEnvelope? forwarded;
  int? heldId;
  RequestReply? reply;
  Completer<bool>? change, commit, gate;
  Completer<void>? open;
  Future<void> wait(Completer<bool>? barrier) async {
    if (barrier == null) return;
    observer.send('waiting');
    if (!await barrier.future) {
      throw const CoreException(CoreErrorCode.storageWriteFailed);
    }
  }

  final peers = ScriptedPeerOwner();
  final worker = WorkerDispatcher(
    bootstrap,
    finish: port.close,
    wiredEvidence: peers.evidence,
    send: (event) {
      if (event is SnapshotEvent &&
          event.snapshot.gate == DeviceGateState.free) {
        peers.observe();
      }
      if (delayPause &&
          event is SnapshotEvent &&
          event.snapshot.admissionPaused) {
        pauseSnapshot = event;
      } else if (event is RequestReply && event.id == heldId) {
        reply = event;
        if (event.value is DevicePortsValue) savedPorts = event;
        observer.send('held');
      } else {
        bootstrap.events.send(event);
      }
    },
    openStorage: (dir) async => BarrierStorage(
      await CoreStorage.open(dataDirectory: dir),
      beforeCommit: () => wait(commit),
      afterConfirm: () => commits++,
      onRecord: () => records++,
      afterGate: () => wait(gate),
      beforeMutation: () => wait(change),
      beforeCreate: () => wait(change),
    ),
    enumeratePorts: () {
      enumerations++;
      if (portResult == ConnectionAction.emptyPorts) return const [];
      if (portResult == ConnectionAction.failPorts) {
        throw const SerialPortFailure('fixture');
      }
      return [for (final path in paths) SerialPortDescription(path: path)];
    },
    createCheckTransport: (target) {
      final transport = DeviceFixtureTransport(openBarrier: open);
      transports.add(transport);
      if (open != null) {
        unawaited(transport.opened.future.then((_) => observer.send(target)));
      }
      return peers.track(target, transport);
    },
    createDiagnosticTransport: (target) {
      final transport = DiagnosticFixtureTransport(closeBarrier: open);
      if (open != null) {
        unawaited(transport.closing.future.then((_) => observer.send(target)));
      }
      transports.add(transport);
      return peers.track(target, transport);
    },
  );
  port.listen((message) {
    switch (message) {
      case ConnectionAction.delayPauseSnapshot:
        delayPause = true;
      case ConnectionAction.holdRestore:
        holdRestore = true;
      case ConnectionAction.holdList:
        holdList = true;
      case ConnectionAction.failList:
        failList = true;
      case List<String>():
        paths = message;
        portResult = null;
      case ConnectionAction.holdPorts:
        holdPorts = true;
      case ConnectionAction.replayPorts:
        bootstrap.events.send(savedPorts!);
      case ConnectionAction.usbCounts:
        observer.send((
          enumerations: enumerations,
          confirmations: confirmations,
          commits: commits,
          records: records,
        ));
      case ConnectionAction.emptyPorts || ConnectionAction.failPorts:
        portResult = message as ConnectionAction;
      case ConnectionAction.holdStart:
        holdStart = true;
      case ConnectionAction.forward:
        worker.receive(forwarded);
        forwarded = null;
      case ConnectionAction.holdReply:
        holdNext = true;
      case ConnectionAction.deliverReadFailure:
        bootstrap.events.send(
          RequestReply(
            bootstrap.generation,
            heldId!,
            error: const RuntimeFault(core: CoreErrorCode.storageReadFailed),
          ),
        );
        heldId = null;
      case ConnectionAction.deliver:
        bootstrap.events.send(reply!);
        bootstrap.events.send(reply!);
        heldId = null;
      case ConnectionAction.holdGate:
        gate = Completer<bool>();
      case ConnectionAction.holdCommit:
        commit = Completer<bool>();
      case ConnectionAction.holdChange:
        change = Completer<bool>();
      case ConnectionAction.holdOpen:
        open = Completer<void>();
      case ConnectionAction.proceed || ConnectionAction.fail:
        change?.complete(message == ConnectionAction.proceed);
        commit?.complete(message == ConnectionAction.proceed);
        open?.complete();
        gate?.complete(message == ConnectionAction.proceed);
        change = commit = gate = null;
        open = null;
      case ConnectionAction.counts:
        observer.send([
          enumerations,
          transports.length,
          for (final t in transports) ...[t.opens, t.closes],
        ]);
      default:
        // The host dispatched a write before seeing the worker close admission.
        if (pauseSnapshot != null &&
            message is RequestEnvelope &&
            (message.request is WriteConnection ||
                message.request is DeleteConnection)) {
          delayPause = false;
          bootstrap.events.send(pauseSnapshot);
          pauseSnapshot = null;
        }
        if (failList &&
            message is RequestEnvelope &&
            message.request is ListConnections) {
          failList = false;
          bootstrap.events.send(
            RequestReply(
              bootstrap.generation,
              message.id,
              error: const RuntimeFault(core: CoreErrorCode.storageReadFailed),
            ),
          );
          return;
        }
        if (holdStart &&
            message is RequestEnvelope &&
            message.request is DeviceStartRequest) {
          holdStart = false;
          forwarded = message;
          observer.send((message.request as DeviceStartRequest).source);
          return;
        }
        if (message is RequestEnvelope &&
            (holdRestore && message.request is RestoreConnection ||
                holdList && message.request is ListConnections)) {
          holdNext = true;
          holdRestore = holdList = false;
        }
        if (message is RequestEnvelope &&
            message.request is ConfirmConnection) {
          confirmations++;
        }
        if (holdPorts &&
            message is RequestEnvelope &&
            message.request is RefreshDevicePorts) {
          holdPorts = false;
          holdNext = true;
        }
        if (holdNext &&
            message is RequestEnvelope &&
            (message.request is ConnectionRequest ||
                message.request is RefreshDevicePorts)) {
          heldId = message.id;
          holdNext = false;
        }
        worker.receive(message);
    }
  });
  observer.send(port.sendPort);
  bootstrap.events.send(WorkerHello(bootstrap.generation, port.sendPort));
  worker.start();
};
