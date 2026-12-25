import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../connection_target.dart';
import '../link_evidence.dart';
import '../protocol/serial_framing.dart';
import 'companion_transport.dart';

/// An error settles ownership without a task. Keep the Future pending if a
/// task or socket can still be transferred.
typedef TcpConnector = Future<TcpConnectionTask> Function(
  String host,
  int port,
);

/// Used only by a connector with an explicit resolver boundary. Native
/// startConnect errors cannot establish which stage failed.
final class TemporaryLookupFailure implements Exception {
  const TemporaryLookupFailure();
}

typedef TcpResolver = Future<InternetAddress> Function(String host);

/// A terminal error from [socket] settles connector ownership without a
/// transfer. Cancellation alone does not settle ownership.
final class TcpConnectionTask {
  const TcpConnectionTask({required this.socket, required this.cancel});

  final Future<TcpSocket> socket;
  final void Function() cancel;
}

/// The native socket operations owned by a single attempt.
abstract interface class TcpSocket {
  Stream<RawSocketEvent> get events;
  int available();
  Uint8List? read(int count);
  int write(Uint8List bytes, int offset);
  set writeEventsEnabled(bool enabled);
  Future<void> close();
}

enum TcpTransportFailureKind {
  connect,
  read,
  framing,
  write,
  inputEnded,
  stopped,
  cleanup,
}

enum TcpCleanupStep { cancelConnect, disableWrites, closeSocket, cancelReader }

final class TcpTransportFailure implements Exception {
  const TcpTransportFailure(this.kind, {this.decoderKind, this.cleanupStep})
    : _lookupOwner = null;

  TcpTransportFailure._lookup(this._lookupOwner)
    : kind = TcpTransportFailureKind.connect,
      decoderKind = null,
      cleanupStep = null;

  // Only the explicit resolver can create this cause. A late observation
  // cannot turn a cancellation or a different Open failure into this cause.
  final LinkEvidence? _lookupOwner;
  bool isTemporaryLookupFor(LinkEvidence evidence) =>
      identical(_lookupOwner, evidence);

  final TcpTransportFailureKind kind;
  final SerialFrameDecodeErrorKind? decoderKind;
  final TcpCleanupStep? cleanupStep;

  @override
  String toString() => 'TcpTransportFailure(${kind.name})';
}

enum _State { unopened, opening, open, stopping, terminal }

/// One explicit, single-use Companion byte pipe.
final class TcpTransport
    implements GuardedCompanionTransport, EvidenceTransport {
  TcpTransport(this._target, {TcpConnector? connector, this._resolver})
    : _connector = connector ?? _startConnect {
    _frames.onPause = _ownerStop;
    _frames.onCancel = _ownerStop;
  }

  void Function()? _guard;
  @override
  void guardAccess(void Function() guard) =>
      _guard = GuardedCompanionTransport.compose(_guard, guard);

  LinkEvidence? _evidence;

  @override
  void bindEvidence(LinkEvidence evidence) {
    _evidence = evidence;
    if (_resolver != null) evidence.dnsCalls = 0;
    for (final resource in [
      LinkResource.connector,
      LinkResource.socket,
      LinkResource.socketReader,
    ]) {
      evidence.resources[resource] = ReleaseState.unused;
    }
  }

  final TcpTarget _target;
  final TcpConnector _connector;
  final TcpResolver? _resolver;
  final _frames = StreamController<Uint8List>();
  final _decoder = SerialFrameDecoder();

  _State _state = _State.unopened;
  Completer<void>? _opening;
  Completer<void>? _connectorPending;
  TcpConnectionTask? _connectionTask;
  TcpSocket? _socket;
  StreamSubscription<RawSocketEvent>? _reader;
  Future<void>? _closing;
  TcpTransportFailure? _terminalFailure;
  (TcpTransportFailure, StackTrace)? _cleanupFailure;
  Completer<void>? _inputDelivered;
  _PendingWrite? _pendingWrite;
  bool _writeArmed = false;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> open() {
    if (_state != _State.unopened) {
      return Future.error(
        StateError('This transport permits one open attempt.'),
      );
    }
    if (!_frames.hasListener) {
      return Future.error(StateError('Subscribe to frames before open().'));
    }
    _state = _State.opening;
    final opening = _opening = Completer<void>();
    final pending = _connectorPending = Completer<void>();
    _evidence?.resources[LinkResource.connector] = ReleaseState.acquired;
    _evidence?.resources[LinkResource.socket] = ReleaseState.unknown;
    unawaited(_connect(pending));
    return opening.future;
  }

  Future<void> _connect(Completer<void> pending) async {
    try {
      var host = _target.host;
      if (_resolver case final resolve?) {
        _evidence?.dnsCalls = 1;
        try {
          host = (await resolve(host)).address;
        } on TemporaryLookupFailure catch (_, stack) {
          _evidence?.temporaryLookupFailure = true;
          if (_state == _State.opening) {
            _stop(TcpTransportFailure._lookup(_evidence), stack);
          }
          return;
        } finally {
          _evidence?.dnsSettled++;
        }
        if (_state != _State.opening) return;
      }
      // Explicit resolution may have outlived the original authorization.
      _guard?.call();
      final task = _connectionTask = await _connector(host, _target.port);
      // Install the observer before cancel(), which can reject the socket
      // Future or race a successful socket transfer.
      final transfer = _receiveSocket(task.socket);
      if (_state != _State.opening) _cancelConnection();
      await transfer;
    } catch (_, stack) {
      if (_state == _State.opening) {
        _stop(
          const TcpTransportFailure(TcpTransportFailureKind.connect),
          stack,
        );
      }
    } finally {
      _connectionTask = null;
      _connectorPending = null;
      if (_socket == null) {
        _evidence?.resources[LinkResource.socket] = ReleaseState.unused;
      }
      _evidence?.resources[LinkResource.connector] = _cleanupFailure == null
          ? ReleaseState.released
          : ReleaseState.failed;
      pending.complete();
    }
  }

  Future<void> _receiveSocket(Future<TcpSocket> transfer) async {
    final socket = _socket = await transfer;
    _evidence?.deliveries++;
    _evidence?.resources[LinkResource.socket] = ReleaseState.acquired;
    _connectionTask = null;
    if (_state != _State.opening) return;
    // Own the delivered socket for cleanup before checking permission to use it.
    _guard?.call();
    socket.writeEventsEnabled = false;
    _reader = socket.events.listen(
      _onEvent,
      onError: _onSocketError,
      onDone: () => _readInput(end: true),
    );
    _evidence?.resources[LinkResource.socketReader] = ReleaseState.acquired;
    _state = _State.open;
    _opening!.complete();
    _opening = null;
  }

  @override
  Future<void> sendFrame(Uint8List content) {
    if (_state != _State.open) {
      final delivery = _inputDelivered;
      if (delivery != null && !delivery.isCompleted) {
        return delivery.future.then<void>((_) => throw _terminalFailure!);
      }
      return Future.error(StateError('TCP transport is not open.'));
    }
    if (_pendingWrite != null) {
      return Future.error(StateError('A TCP frame write is already pending.'));
    }
    final Uint8List encoded;
    try {
      encoded = encodeSerialFrame(content);
    } on RangeError catch (error, stack) {
      return Future.error(error, stack);
    }
    final write = _pendingWrite = _PendingWrite(encoded, _evidence?.current);
    _write();
    return write.completed.future;
  }

  void _write() {
    final write = _pendingWrite;
    if (_state != _State.open || write == null) return;
    final socket = _socket!;
    try {
      beginGuardedWrite(write.command, _guard);
      final count = socket.write(write.bytes, write.offset);
      write.command?.progress(count);
      write.offset += count;
      if (_state != _State.open) return;
      if (write.offset == write.bytes.length) {
        _pendingWrite = null;
        write.completed.complete();
      } else {
        _writeArmed = true;
        socket.writeEventsEnabled = true;
      }
    } catch (_, stack) {
      _stop(const TcpTransportFailure(TcpTransportFailureKind.write), stack);
    }
  }

  void _onEvent(RawSocketEvent event) {
    if (_state != _State.open) return;
    if (event == RawSocketEvent.write) {
      _writeArmed = false; // RawSocket disables interest before delivery.
      _write();
    } else {
      _readInput(end: event != RawSocketEvent.read);
    }
  }

  void _readInput({required bool end}) {
    if (_state != _State.open) return;
    final socket = _socket!;
    try {
      // Drain the current readable bytes in bounded chunks. Native reads can
      // emit a stream error synchronously, so check state again after reading.
      var remaining = socket.available();
      while (remaining > 0 && _state == _State.open) {
        const maxChunk = 64 * 1024;
        final bytes = socket.read(remaining < maxChunk ? remaining : maxChunk);
        if (_state != _State.open || bytes == null || bytes.isEmpty) break;
        remaining -= bytes.length;
        final decoded = _decoder.add(bytes);
        for (final frame in decoded.frames) {
          _frames.add(frame);
        }
        if (decoded.error case final error?) {
          _framingFault(error);
          return;
        }
      }
      if (!end || _state != _State.open) return;
      if (_decoder.finish().error case final error?) {
        _framingFault(error);
      } else {
        _endInput(
          const TcpTransportFailure(TcpTransportFailureKind.inputEnded),
        );
      }
    } catch (_, stack) {
      _inputFault(stack);
    }
  }

  void _framingFault(SerialFrameDecodeError error) => _endInput(
    TcpTransportFailure(
      TcpTransportFailureKind.framing,
      decoderKind: error.kind,
    ),
  );

  void _inputFault(StackTrace stack) =>
      _endInput(const TcpTransportFailure(TcpTransportFailureKind.read), stack);

  void _onSocketError(Object error, StackTrace stack) {
    if (_state != _State.open) return;
    // The Dart VM's native write can return zero and report this specific
    // operation failure on the event stream in a subsequent microtask.
    if (_pendingWrite != null &&
        error is SocketException &&
        error.message == 'Write failed') {
      _stop(const TcpTransportFailure(TcpTransportFailureKind.write), stack);
    } else {
      _inputFault(stack);
    }
  }

  void _endInput(TcpTransportFailure failure, [StackTrace? stack]) {
    if (_state != _State.open) return;
    _inputDelivered = Completer<void>();
    _stop(failure, stack ?? StackTrace.current);
  }

  @override
  Future<void> close() {
    _ownerStop();
    return _closing!;
  }

  void _ownerStop() {
    _acknowledgeInput();
    _stop(
      const TcpTransportFailure(TcpTransportFailureKind.stopped),
      StackTrace.current,
    );
  }

  void _acknowledgeInput() {
    final delivery = _inputDelivered;
    if (delivery != null && !delivery.isCompleted) delivery.complete();
  }

  void _stop(TcpTransportFailure failure, StackTrace stack) {
    if (_closing != null) return;
    final closing = Completer<void>();
    _closing = closing.future;
    // Automatic stops may precede the owner's call to close().
    unawaited(
      closing.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    _state = _State.stopping;
    _terminalFailure = failure;
    _opening?.completeError(failure, stack);
    _opening = null;
    final interrupted = _pendingWrite?.completed;
    _pendingWrite = null;
    _decoder.reset();

    final delivery = _inputDelivered;
    if (delivery != null) {
      if (failure.kind != TcpTransportFailureKind.inputEnded) {
        _frames.addError(failure, stack);
      }
      if (interrupted != null) {
        unawaited(
          delivery.future.then<void>((_) {
            interrupted.completeError(failure, stack);
          }),
        );
      }
    } else {
      interrupted?.completeError(failure, stack);
    }
    // The public onCancel callback returns void, including Dart's implicit
    // cancellation on done. The listener's done handler can run before any
    // send-abort continuation, and neither callback awaits native cleanup.
    unawaited(_frames.close().then<void>((_) => _acknowledgeInput()));
    _cancelConnection();
    unawaited(_release(closing));
  }

  void _cancelConnection() {
    final task = _connectionTask;
    _connectionTask = null;
    if (task == null) return;
    try {
      task.cancel();
    } catch (_, stack) {
      _recordCleanupFailure(TcpCleanupStep.cancelConnect, stack);
    }
  }

  Future<void> _release(Completer<void> closing) async {
    if (_connectorPending case final pending?) {
      _evidence?.resources[LinkResource.connector] = ReleaseState.releasing;
      await pending.future;
    }
    final socket = _socket;
    final reader = _reader;
    _socket = null;
    _reader = null;
    if (_writeArmed) {
      _writeArmed = false;
      try {
        socket!.writeEventsEnabled = false;
      } catch (_, stack) {
        _recordCleanupFailure(TcpCleanupStep.disableWrites, stack);
      }
    }
    // Start and observe both operations even if the other throws or stalls.
    await Future.wait([
      if (socket != null)
        _releaseStep(TcpCleanupStep.closeSocket, socket.close),
      if (reader != null)
        _releaseStep(TcpCleanupStep.cancelReader, reader.cancel),
    ]);
    _state = _State.terminal;
    if (_cleanupFailure case (final failure, final stack)) {
      closing.completeError(failure, stack);
    } else {
      closing.complete();
    }
  }

  Future<void> _releaseStep(
    TcpCleanupStep step,
    Future<void> Function() run,
  ) async {
    final resource = step == TcpCleanupStep.closeSocket
        ? LinkResource.socket
        : LinkResource.socketReader;
    _evidence?.resources[resource] = ReleaseState.releasing;
    try {
      await run();
      _evidence?.resources[resource] = ReleaseState.released;
    } catch (_, stack) {
      _evidence?.resources[resource] = ReleaseState.failed;
      _recordCleanupFailure(step, stack);
    }
  }

  void _recordCleanupFailure(TcpCleanupStep step, StackTrace stack) {
    _cleanupFailure ??= (
      TcpTransportFailure(TcpTransportFailureKind.cleanup, cleanupStep: step),
      stack,
    );
  }
}

final class _PendingWrite {
  _PendingWrite(this.bytes, this.command);

  final CommandEvidence? command;

  final Uint8List bytes;
  final completed = Completer<void>();
  int offset = 0;
}

Future<TcpConnectionTask> _startConnect(String host, int port) async {
  final task = await RawSocket.startConnect(host, port);
  final socket = task.socket.then<TcpSocket>(_RawTcpSocket.new);
  // Guard the handoff to _connect even if the SDK has already failed.
  socket.ignore();
  return TcpConnectionTask(socket: socket, cancel: task.cancel);
}

final class _RawTcpSocket implements TcpSocket {
  _RawTcpSocket(this._socket);

  final RawSocket _socket;

  @override
  Stream<RawSocketEvent> get events => _socket;

  @override
  int available() => _socket.available();

  @override
  Uint8List? read(int count) => _socket.read(count);

  @override
  int write(Uint8List bytes, int offset) => _socket.write(bytes, offset);

  @override
  set writeEventsEnabled(bool enabled) => _socket.writeEventsEnabled = enabled;

  @override
  Future<void> close() async {
    await _socket.close();
  }
}
