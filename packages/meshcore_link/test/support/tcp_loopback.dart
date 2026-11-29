import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshcore_link/meshcore_link.dart';

/// An owned IPv4 listener with a system-assigned port and independent peers.
final class OwnedTcpLoopback {
  OwnedTcpLoopback._(this._server) {
    _accepts = StreamIterator(_accepted.stream);
    _listener = _server.listen(
      (socket) {
        final peer = LoopbackPeer._(socket);
        peers.add(peer);
        _accepted.add(peer);
      },
      onError: _accepted.addError,
      onDone: () => _accepted.close().ignore(),
    );
  }

  static Future<OwnedTcpLoopback> bind() async => OwnedTcpLoopback._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
  );

  final ServerSocket _server;
  final _accepted = StreamController<LoopbackPeer>();
  final peers = <LoopbackPeer>[];
  late final StreamIterator<LoopbackPeer> _accepts;
  late final StreamSubscription<Socket> _listener;
  Future<void>? _closing;

  TcpTarget get target =>
      TcpTarget(host: InternetAddress.loopbackIPv4.address, port: _server.port);

  Future<LoopbackPeer> accept() async {
    if (!await _accepts.moveNext()) {
      throw StateError('The owned listener ended before accepting a peer.');
    }
    return _accepts.current;
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await _server.close();
    } finally {
      await Future.wait([
        _listener.cancel(),
        _accepts.cancel(),
        for (final peer in peers) peer.close(),
      ]);
      _accepted.close().ignore();
    }
  }
}

/// A server-side wire observer. [disconnected] requires remote EOF on the
/// socket while the fixture still owns it. Fixture disposal is not evidence.
final class LoopbackPeer {
  LoopbackPeer._(this._socket) {
    _incoming = StreamIterator(_frames.stream);
    _disconnected.future.ignore();
    _socket.done.ignore();
    _reader = _socket.listen(
      _read,
      onError: _inputFailed,
      onDone: () {
        if (_buffer.isNotEmpty) {
          _inputFailed(StateError('Client closed with a partial host frame.'));
        }
        if (!_disconnected.isCompleted) _disconnected.complete();
        _frames.close().ignore();
      },
    );
  }

  final Socket _socket;
  final _buffer = <int>[];
  final _frames = StreamController<Uint8List>();
  final _disconnected = Completer<void>();
  final receivedFrames = <Uint8List>[];
  late final StreamIterator<Uint8List> _incoming;
  late final StreamSubscription<Uint8List> _reader;
  Future<void>? _closing;

  Future<void> get disconnected => _disconnected.future;

  int get clientPort => _socket.remotePort;

  Future<Uint8List> nextFrame() async {
    if (!await _incoming.moveNext()) {
      throw StateError('The peer disconnected before sending the next frame.');
    }
    return _incoming.current;
  }

  Future<void> write(List<int> bytes) async {
    _socket.add(bytes);
    await _socket.flush();
  }

  Future<void> reply(List<int> content) => write(deviceWire(content));

  Future<void> finishOutput() async => await _socket.close();

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    if (!_disconnected.isCompleted) {
      _disconnected.completeError(
        StateError(
          'The fixture disposed the socket before observing remote EOF.',
        ),
      );
    }
    _socket.destroy();
    await Future.wait([_reader.cancel(), _incoming.cancel()]);
    _frames.close().ignore();
  }

  void _read(Uint8List chunk) {
    if (_frames.isClosed) return;
    _buffer.addAll(chunk);
    var offset = 0;
    while (_buffer.length - offset >= 3) {
      final length = _buffer[offset + 1] | (_buffer[offset + 2] << 8);
      if (_buffer[offset] != 0x3c ||
          length < 1 ||
          length > maxSerialFrameContentLength) {
        _inputFailed(StateError('The client sent an invalid host frame.'));
        return;
      }
      final end = offset + 3 + length;
      if (end > _buffer.length) break;
      final frame = Uint8List.fromList(_buffer.sublist(offset + 3, end));
      receivedFrames.add(frame);
      _frames.add(frame);
      offset = end;
    }
    _buffer.removeRange(0, offset);
  }

  void _inputFailed(Object error) {
    if (!_disconnected.isCompleted) _disconnected.completeError(error);
    if (_frames.isClosed) return;
    _frames.addError(error);
    _frames.close().ignore();
  }
}

List<int> deviceWire(List<int> content) => [
  0x3e,
  content.length & 0xff,
  content.length >> 8,
  ...content,
];
