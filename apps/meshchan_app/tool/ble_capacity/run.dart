import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshcore_link/meshcore_link.dart';

import 'cases.dart';
import 'evidence.dart';

/// The selected row is the live candidate object from this scan, not a handle,
/// name matcher, or hard-coded identity. This host has one Session and no worker.
final class CapacityExecution {
  CapacityExecution({
    required this.plan,
    required this.fixture,
    required this.preflight,
    required this._createBackend,
    required this._detachBackend,
    required this.choose,
    required this.peerReady,
    required this.status,
    BleDiscoveryClock? discoveryClock,
  }) : _clock = discoveryClock ?? _CapacityClock();

  final CapacityPlan plan;
  final CapacityCase fixture;
  final CapacityPreflight preflight;
  final BleBackend Function() _createBackend;
  final Future<void> Function(BleBackend) _detachBackend;
  final BleDiscoveryClock _clock;
  final Future<BleCandidateId> Function(List<BleCandidate> rows) choose;
  final void Function() peerReady;
  final void Function(String message) status;
  final _canceled = Completer<void>();
  final _hint = Completer<void>();
  final _sessionFailed = Completer<void>();
  final _reported = Completer<void>();
  final _native = <_FrameFact>[];
  final _root = <_FrameFact>[];
  final _commands = <_CommandFact>[];
  bool _used = false;
  bool _peerWindow = false;
  bool _readMatched = false;
  bool? _reportedFirmwareMatched;
  bool _overrun = false;
  int _order = 0;
  int? _generation;
  BleTerminal? _terminal;
  StreamSubscription<BleEvent>? _nativeObserver;
  StreamSubscription<MeshCoreSessionEvent>? _sessionObserver;
  MeshCoreSession? _session;
  BleGattTransport? _link;
  BleOwnedConnectionScope? _owner;
  BleBackend? _backend;
  RandomAccessFile? _hostLock;
  Duration? _workCutoff;
  Duration? _initializationCutoff;
  Future<bool>? _firstCleanup;
  Future<bool>? _cleanup;
  bool _settled = false;
  bool _timedOut = false;
  String get _directory => plan.caseDirectory(fixture);

  Future<bool> run() async {
    if (_used) throw StateError('The checkpoint allows one execution.');
    _used = true;
    try {
      return await _runOnce();
    } finally {
      // The execution can fail before creating an owner, for example when it
      // discovers a concurrently used plan or cannot create its start receipt.
      if (_owner == null && _hostLock != null) await _observeCleanup();
      _reported.complete();
    }
  }

  Future<bool> _runOnce() async {
    if (_canceled.isCompleted) return false;
    _hostLock = _acquireHostLock();
    await saveNew('$_directory/started.json', {
      ...plan.identity(fixture),
      'preflightSha256': preflight.digest,
      'startedAtUtc': DateTime.now().toUtc().toIso8601String(),
    });
    if (_canceled.isCompleted) return false;
    final workBudget = Duration(seconds: plan.workBudgetSeconds);
    _workCutoff = _clock.now + workBudget;
    final deadline = Timer(workBudget, () {
      _timedOut = true;
      unawaited(cancel());
    });
    String? failure;
    try {
      await _work();
      _requireWorking();
    } catch (error) {
      failure = _reportedFirmwareMatched == false
          ? 'unexpectedReportedFirmwareVersion'
          : _timedOut
          ? 'deadline'
          : _failureCode(error);
    } finally {
      deadline.cancel();
    }
    status('Observing connection and scan release…');
    final released = await _observeCleanup();
    if (_canceled.isCompleted) failure ??= _timedOut ? 'deadline' : 'canceled';
    if (!released) failure ??= 'releaseUnconfirmed';
    final count = fixture.inbound ? 4 : 2;
    if (_native.where((frame) => frame.stockBackground == null).length !=
            count ||
        _root.where((frame) => frame.stockBackground == null).length != count ||
        _overrun) {
      failure ??= 'unexpectedFrameCount';
    }
    await _writeEvidence(failure, released);
    if (!released) {
      unawaited(_recordLateRelease());
      status(
        'Release unconfirmed. Keep this app open until it reports settlement.',
      );
    } else if (failure != null) {
      status('Stopped with $failure. The release receipt is available.');
    } else {
      status(
        plan.hostObservationOnly
            ? 'Host observation complete. The case is ineligible for capacity qualification.'
            : 'Host case complete. Verify independent receipts before proceeding.',
      );
    }
    return failure == null;
  }

  Future<void> _work() async {
    _requireWorking();
    final backend = _backend = _createBackend();
    final owner = _owner = BleDiscoveryOwner(
      backend,
      clock: _clock,
    ).bindOwnedHarness(1);
    final discovery = owner.discovery;
    _nativeObserver = backend.events.listen(_onNative);
    String? scanFault;
    status('Scanning for the Companion service…');
    final generation = discovery.admit(
      cutoff: _workBound(discovery.newCutoff()),
      onRelease: (_, release) {
        if (release == BleDiscoveryRelease.unconfirmed) {
          scanFault = 'scanReleaseUnconfirmed';
        }
      },
    );
    if (generation == null) throw const _Stopped('scanRejected');
    await _interruptible(
      discovery.settled.timeout(
        const Duration(seconds: scanSeconds + releaseSeconds),
      ),
    );
    final frozen = discovery.snapshot;
    if (scanFault != null ||
        frozen.phase != BleDiscoveryPhase.frozen ||
        frozen.candidates.isEmpty) {
      throw _Stopped(scanFault ?? 'scanDidNotFreezeWithCandidates');
    }
    final row = await _interruptible(
      choose(frozen.candidates)
          .timeout(const Duration(seconds: selectionSeconds)),
    );
    _requireWorking();
    final target = discovery.select(row);
    if (target == null) throw const _Stopped('selectionUnavailable');
    final initCutoff = _initializationCutoff = _workBound(
      discovery.cutoffAfter(const Duration(seconds: initializationSeconds)),
    );
    final link = _link = owner.createTransport(
      target,
      initializationCutoff: initCutoff,
      observeWithoutResponseMaximum: true,
    );
    final transport = _MeteredTransport(link, _acceptRootFrame, _dispatch);
    final session = _session = MeshCoreSession(
      transport: transport,
      appName: fixture.appName(plan.runId),
      initializationTimeout: const Duration(seconds: initializationSeconds),
      requestTimeout: const Duration(seconds: requestSeconds),
      maxQueuedCommands: 0,
    );
    _sessionObserver = session.events.listen((event) {
      if (event is MeshCoreSessionFailed && !_sessionFailed.isCompleted) {
        _sessionFailed.complete();
      }
    });
    status('Connecting and running the bounded Session initialization…');
    await _interruptible(session.connect());
    if (!fixture.inbound) return;
    _requireWorking();
    final peerBudget = Duration(seconds: plan.peerHintSeconds);
    if (plan.hostObservationOnly && _workCutoff! - _clock.now < peerBudget) {
      throw const _Stopped('peerWindowTooShort');
    }
    _peerWindow = true;
    if (plan.hostObservationOnly) {
      final openedAt = DateTime.now().toUtc();
      await _interruptible(
        saveNew('$_directory/peer-ready.json', {
          ...plan.identity(fixture),
          'preflightSha256': preflight.digest,
          'openedAtEpochMs': openedAt.millisecondsSinceEpoch,
          'closesAtEpochMs': openedAt.add(peerBudget).millisecondsSinceEpoch,
        }),
      );
    }
    peerReady();
    final hintOrFailure = Future.any([
      _hint.future,
      _sessionFailed.future.then<void>(
        (_) => throw const _Stopped('sessionFailedBeforeHint'),
      ),
    ]);
    await _interruptible(hintOrFailure.timeout(peerBudget));
    _requireWorking();
    // This Session is the sole consuming inbox owner. One observed waiting hint
    // opens one read. No initial peek, background reception, or extra drain.
    final response = await _interruptible(session.readNextMessage());
    final received = _root.where((frame) => frame.stockBackground == null);
    if (received.length != 4) {
      throw const _Stopped('unexpectedInboxResponse');
    }
    if (received.last.kind == 'inboxOther') {
      throw const _Stopped('nonFixtureInboxResponse');
    }
    if (response is! ChannelDataResponse) {
      throw const _Stopped('unexpectedInboxResponse');
    }
    fixture.validateChannel(
      received.last.bytes!,
      plan.runId,
      preflight.targetChannelIndex!,
    );
    _readMatched = true;
  }

  Future<T> _interruptible<T>(Future<T> operation) async {
    final result = await Future.any([
      operation,
      _canceled.future.then<T>(
        (_) => throw _Stopped(_timedOut ? 'deadline' : 'canceled'),
      ),
    ]);
    _requireWorking();
    return result;
  }

  void _requireWorking() {
    if (_clock.now >= _workCutoff!) _timedOut = true;
    if (_timedOut) throw const _Stopped('deadline');
    if (_canceled.isCompleted) throw const _Stopped('canceled');
  }

  Duration _workBound(Duration cutoff) =>
      cutoff < _workCutoff! ? cutoff : _workCutoff!;

  bool get _stockInbound => plan.hostObservationOnly && fixture.inbound;

  int get _frameBudget => _stockInbound ? 24 : 8;

  String? _stockBackgroundKind(Uint8List? bytes) {
    if (!_stockInbound || bytes == null) return null;
    return switch (bytes.firstOrNull) {
      0x80 when bytes.length == 33 => 'stockAdvert',
      0x81 when bytes.length == 33 => 'stockPathUpdate',
      0x88
          when bytes.length >= 5 &&
              bytes.length <= BleGattTransport.maxFrameLength =>
        'stockRfLog',
      _ => null,
    };
  }

  void _onNative(BleEvent event) {
    if (event case final BleConnectionEvent scoped) {
      _generation ??= scoped.generation;
    }
    if (event case final BleTerminal terminal
        when terminal.generation == _generation) {
      _terminal = terminal;
    }
    if (event is! BleNotification || event.generation != _generation) return;
    if (_native.length >= _frameBudget) {
      _overrun = true;
      return;
    }
    final bytes = event.bytes;
    _native.add(
      _FrameFact(
        ++_order,
        bytes,
        native: true,
        sequence: event.sequence,
        notifying: event.notifying,
        error: event.error?.name,
        stockBackground: event.error == null && event.notifying
            ? _stockBackgroundKind(bytes)
            : null,
      ),
    );
  }

  void _acceptRootFrame(Uint8List bytes) {
    _requireWorking();
    if (_root.length >= _frameBudget) {
      _overrun = true;
      throw const _Stopped('rootFrameBudget');
    }
    final frame = _FrameFact(
      ++_order,
      bytes,
      stockBackground: _stockBackgroundKind(bytes),
    );
    final index = _root.where((event) => event.stockBackground == null).length;
    _root.add(frame);
    if (frame.stockBackground != null) return;
    final expected = switch (index) {
      0 when _commands.length == 1 => 'deviceInfo',
      1 when _commands.length == 2 => 'selfInfo',
      2 when fixture.inbound && _peerWindow && _commands.length == 2 =>
        'waiting',
      3 when fixture.inbound && _peerWindow && _commands.length == 3 =>
        'channel',
      _ => null,
    };
    final stockInboxReply =
        _stockInbound &&
        expected == 'channel' &&
        (frame.kind == 'inboxOther' || frame.kind == 'inboxEmpty');
    if (expected == null || (frame.kind != expected && !stockInboxReply)) {
      throw const _Stopped('unexpectedRootFrame');
    }
    if (plan.hostObservationOnly && frame.kind == 'deviceInfo') {
      final info = decodeCompanionResponse(bytes) as DeviceInfoResponse;
      // Check the known stock version text before the Session dispatches
      // APP_START. Its reply cannot attest the digest of the installed image.
      _reportedFirmwareMatched = const {
        'v1.19.0',
        'v1.19.0-a292187',
      }.contains(info.firmwareVersion);
      if (_reportedFirmwareMatched != true) {
        throw const _Stopped('unexpectedReportedFirmwareVersion');
      }
    }
    if (frame.kind == 'waiting' && bytes.length == 1) _hint.complete();
  }

  Future<void> _dispatch(BleGattTransport link, Uint8List bytes) async {
    _requireWorking();
    final expected = fixture.commands(plan.runId);
    final index = _commands.length;
    if (index >= expected.length || !sameBytes(bytes, expected[index])) {
      throw const _Stopped('commandOutsidePlan');
    }
    final command = _CommandFact(Uint8List.fromList(bytes));
    _commands.add(command);
    final previous = link.lastWriteOperation;
    final completion = link.sendFrameBefore(
      bytes,
      cutoff: index < 2 ? _initializationCutoff! : _workCutoff!,
    );
    final current = link.lastWriteOperation;
    if (current > previous) command.operation = current;
    await completion;
    command.completed = true;
    _requireWorking();
  }

  Future<bool> cancel() {
    if (!_canceled.isCompleted) _canceled.complete();
    return _settled ? Future.value(true) : _observeCleanup();
  }

  /// Native Quit and cooperative signals allow the host to leave only after
  /// the owner settled and the execution had its chance to retain evidence.
  Future<bool> closeForHost() async {
    if (!await cancel()) return false;
    if (_used) await _reported.future;
    return true;
  }

  Future<bool> _observeCleanup() => _firstCleanup ??= _finishCleanup().timeout(
    const Duration(seconds: releaseSeconds),
    onTimeout: () => false,
  );

  Future<bool> _finishCleanup() => _cleanup ??= _cleanupOwners();

  Future<bool> _cleanupOwners() async {
    final session = _session;
    final owner = _owner;
    try {
      await Future.wait([
        if (session != null) session.close(),
        if (owner != null) owner.retire(),
      ]);
      await _sessionObserver?.cancel();
      await _nativeObserver?.cancel();
      final backend = _backend;
      if (backend != null) await _detachBackend(backend);
      await _hostLock?.close();
      _hostLock = null;
      _settled = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  static RandomAccessFile _acquireHostLock() {
    final path = '${Directory.systemTemp.path}/org.meshchan.ble.capacity.lock';
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    requireEvidence(
      type == FileSystemEntityType.notFound ||
          type == FileSystemEntityType.file,
      'The host execution lock is not a regular file.',
    );
    final file = File(path).openSync(mode: FileMode.append);
    try {
      file.lockSync(FileLock.exclusive);
      return file;
    } on FileSystemException {
      file.closeSync();
      throw const FormatException(
        'Another local checkpoint process holds the execution lease.',
      );
    }
  }

  Future<void> _recordLateRelease() async {
    if (!await _finishCleanup()) return;
    try {
      await saveNew('$_directory/late-release.json', {
        ...plan.identity(fixture),
        'rootSettled': true,
        'terminalReleased': _terminal?.release == BleRelease.released,
        'recordedAtUtc': DateTime.now().toUtc().toIso8601String(),
      });
      status('Late release settled. This run remains stopped.');
    } catch (_) {
      status(
        'Late release settled. The separate late receipt could not be saved.',
      );
    }
  }

  Future<void> _writeEvidence(String? failure, bool released) async {
    final link = _link;
    final commands = [
      for (final command in _commands)
        (
          bytes: command.bytes,
          operation: command.operation,
          localCompletion: command.completed,
          submission: command.operation == null || link == null
              ? BleWriteSubmission.notSubmitted.name
              : link.submission(command.operation!).name,
        ),
    ];
    Future<Map<String, Object?>> describe(_FrameFact frame) async {
      final bytes = frame.bytes;
      var ownedChannel = false;
      if (fixture.inbound && frame.kind == 'channel' && bytes != null) {
        try {
          fixture.validateChannel(
            bytes,
            plan.runId,
            preflight.targetChannelIndex!,
          );
          ownedChannel = true;
        } on FormatException catch (_) {
          // Unexpected frames retain lengths and hashes only.
        } on CompanionProtocolException catch (_) {
          // A malformed frame is never exported as owned synthetic content.
        }
      }
      return {
        'kind': frame.kind,
        'order': frame.order,
        if (plan.hostObservationOnly && bytes != null && bytes.isNotEmpty)
          'opcode': bytes.first,
        if (frame.native) ...{
          'sequence': frame.sequence,
          'notifying': frame.notifying,
          'error': frame.error,
        },
        if (bytes != null && bytes.length <= 176)
          ...await describeBytes(bytes, includeHex: ownedChannel),
        if (bytes != null && bytes.length > 176) 'length': bytes.length,
      };
    }

    await saveNew('$_directory/host.json', {
      ...plan.identity(fixture),
      'preflightSha256': preflight.digest,
      'outcome': switch (failure) {
        null when plan.hostObservationOnly => 'host-observation-completed',
        null => 'completed',
        _ => 'failed',
      },
      if (plan.hostObservationOnly) ...{
        'operatorReportedFirmwareVersion': plan.firmwareVersion,
        'deviceInfoFirmwareMatched': _reportedFirmwareMatched,
        'installedImageSha256': preflight.firmwareBuild,
      },
      'failure': ?failure,
      'commands': [
        for (final command in commands)
          {
            ...await describeBytes(command.bytes),
            'operation': command.operation,
            'localCompletion': command.localCompletion,
            'submission': command.submission,
          },
      ],
      'native': await Future.wait(_native.toList().map(describe)),
      'root': await Future.wait(_root.toList().map(describe)),
      'sessionReadMatched': _readMatched,
      if (_overrun) 'frameBudgetExceeded': true,
      'gatt': {
        'withResponseMaximum': link?.withResponseMaximum,
        'withoutResponseMaximum': link?.withoutResponseMaximum,
        'sendLimit': link?.sendLimit,
        'negotiatedMtu': 'unknown',
      },
      'release': {
        'observation': released ? 'released' : 'unknown',
        'terminalReleased': _terminal?.release == BleRelease.released,
        'terminalReason': _terminal?.reason.name,
        'terminalError': _terminal?.error?.name,
        'terminalSequence': _terminal?.sequence,
        'localRequested': _terminal?.localRequested,
        'rootSettled': released,
        'scanSettled': _owner?.discovery.resourcesReleased ?? true,
        'backendDetached': released,
      },
    });
  }

  static String _failureCode(Object error) => switch (error) {
    _Stopped(:final code) => code,
    MeshCoreSessionFailure(:final kind) => 'session:${kind.name}',
    MeshCoreSessionCommandFailure(:final sessionFailure) =>
      'session:${sessionFailure.kind.name}',
    BleGattException(:final failure) => 'bluetooth:${failure.name}',
    BleBackendException(:final failure) => 'bluetoothBackend:${failure.name}',
    TimeoutException() => 'deadline',
    FormatException() || CompanionProtocolException() => 'fixtureMismatch',
    FileSystemException() => 'evidenceIo',
    _ => 'hostFailure',
  };
}

final class _CapacityClock implements BleDiscoveryClock {
  final _watch = Stopwatch()..start();

  @override
  Duration get now => _watch.elapsed;

  @override
  Timer schedule(Duration delay, void Function() wake) => Timer(delay, wake);
}

final class _Stopped implements Exception {
  const _Stopped(this.code);
  final String code;
}

final class _FrameFact {
  _FrameFact(
    this.order,
    Uint8List? bytes, {
    this.native = false,
    this.sequence,
    this.notifying,
    this.error,
    this.stockBackground,
  }) : bytes = bytes == null ? null : Uint8List.fromList(bytes);

  final Uint8List? bytes;
  final int order;
  final bool native;
  final int? sequence;
  final bool? notifying;
  final String? error;
  final String? stockBackground;
  String get kind =>
      stockBackground ??
      switch (bytes?.firstOrNull) {
        0x0d => 'deviceInfo',
        0x05 => 'selfInfo',
        0x83 => 'waiting',
        0x1b => 'channel',
        0x07 || 0x08 || 0x10 || 0x11 => 'inboxOther',
        0x0a => 'inboxEmpty',
        _ => 'unexpected',
      };
}

final class _CommandFact {
  _CommandFact(this.bytes);
  final Uint8List bytes;
  int? operation;
  bool completed = false;
}

/// Evidence-only adapter over the product root and its one Session subscription.
final class _MeteredTransport implements CompanionTransport {
  const _MeteredTransport(this.link, this.observeFrame, this.dispatch);
  final BleGattTransport link;
  final void Function(Uint8List) observeFrame;
  final Future<void> Function(BleGattTransport, Uint8List) dispatch;

  @override
  Stream<Uint8List> get frames => link.frames.map((frame) {
    observeFrame(frame);
    return frame;
  });

  @override
  Future<void> open() => link.open();

  @override
  Future<void> sendFrame(Uint8List frame) => dispatch(link, frame);

  @override
  Future<void> close() => link.close();
}
