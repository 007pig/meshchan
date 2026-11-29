import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';
import 'package:meshcore_link/src/transport/tcp_transport.dart';
import 'package:test/test.dart';

final class ControlledTcp {
  ControlledTcp({TcpTarget? target}) {
    transport = TcpTransport(
      target ?? TcpTarget(host: 'Fixture-Host.test.', port: 54321),
      connector: (host, port) {
        calls.add((host, port));
        return task.future;
      },
    );
  }

  late final TcpTransport transport;
  final calls = <(String, int)>[];
  final task = Completer<TcpConnectionTask>();
  final socketResult = Completer<TcpSocket>();
  final socket = ControlledTcpSocket();
  int cancelCalls = 0;
  void Function()? onCancel;

  void provideTask() {
    task.complete(
      TcpConnectionTask(
        socket: socketResult.future,
        cancel: () {
          cancelCalls++;
          onCancel?.call();
        },
      ),
    );
  }

  void provideSocket() => socketResult.complete(socket);
}

// Like RawSocket, the event source delivers readiness synchronously and turns
// off write interest before delivering the one-shot event.
final class ControlledTcpSocket implements TcpSocket {
  ControlledTcpSocket() {
    _events.onListen = () => listenCalls++;
    _events.onPause = () => pauseCalls++;
    _events.onCancel = () {
      cancelCalls++;
      return onCancel?.call() ?? Future<void>.value();
    };
  }

  final _events = StreamController<RawSocketEvent>(sync: true);
  final _input = Queue<Uint8List>();
  final writeSizes = Queue<int>();
  final writeOffsets = <int>[];
  final accepted = <int>[];
  final readiness = <bool>[];
  final reads = <int>[];
  final writes = <Uint8List>[];
  bool writeArmed = true;
  int listenCalls = 0;
  int pauseCalls = 0;
  int cancelCalls = 0;
  int closeCalls = 0;
  int availableCalls = 0;

  Object? writeFault;
  Object? readFault;
  void Function(bool)? onWriteInterest;
  Future<void> Function()? onClose;
  Future<void> Function()? onCancel;

  @override
  Stream<RawSocketEvent> get events => _events.stream;

  void queue(Uint8List bytes) => _input.add(bytes);

  void input(List<int> bytes) {
    queue(Uint8List.fromList(bytes));
    event(RawSocketEvent.read);
  }

  void event(RawSocketEvent event) => _events.add(event);
  void fault(Object error) => _events.addError(error, StackTrace.current);
  void finish() => unawaited(_events.close());

  void writable() {
    expect(writeArmed, isTrue);
    writeArmed = false;
    event(RawSocketEvent.write);
  }

  @override
  int available() {
    availableCalls++;
    return _input.fold(0, (sum, bytes) => sum + bytes.length);
  }

  @override
  Uint8List? read(int count) {
    reads.add(count);
    if (readFault case final error?) throw error;
    if (_input.isEmpty) return null;
    final bytes = _input.removeFirst();
    if (bytes.length <= count) return bytes;
    _input.addFirst(Uint8List.sublistView(bytes, count));
    return Uint8List.sublistView(bytes, 0, count);
  }

  @override
  int write(Uint8List bytes, int offset) {
    writeOffsets.add(offset);
    writes.add(Uint8List.fromList(bytes));
    if (writeFault case final error?) throw error;
    final size = writeSizes.isEmpty
        ? bytes.length - offset
        : writeSizes.removeFirst();
    accepted.addAll(bytes.getRange(offset, offset + size));
    return size;
  }

  @override
  set writeEventsEnabled(bool enabled) {
    readiness.add(enabled);
    onWriteInterest?.call(enabled);
    writeArmed = enabled;
  }

  @override
  Future<void> close() {
    closeCalls++;
    return onClose?.call() ?? Future.value();
  }
}

Uint8List peerFrame(List<int> content) =>
    encodeSerialFrame(Uint8List.fromList(content))..[0] = 0x3e;
