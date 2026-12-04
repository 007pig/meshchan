import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_backend.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/ble/darwin_ble_backend.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../../meshctl/tool/support/channel_audit.dart';
import 'evidence.dart';

const _host = MethodChannel('org.meshchan.host/platform');
const _schema = 'meshchan-2c4-stock-channel-audit-v1';
const _request = Duration(seconds: 5);
const _initialization = Duration(seconds: 15);
const _endpoint = Duration(seconds: 20);
const _work = Duration(seconds: 60);
const _release = Duration(seconds: 10);

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(home: _AuditScreen(args)));
}

final class _Config {
  const _Config(this.directory, this.digest, this.peer);

  final String directory;
  final String digest;
  final TcpTarget peer;

  static Future<_Config> read(String path) async {
    requireEvidence(
      path.startsWith('/'),
      'An absolute private configuration file is required.',
    );
    final directory = File(path).parent.path;
    final file = await FileStat.stat(path);
    final parent = await FileStat.stat(directory);
    requireEvidence(
      file.type == FileSystemEntityType.file &&
          parent.type == FileSystemEntityType.directory &&
          file.mode & 0x3f == 0 &&
          parent.mode & 0x3f == 0,
      'Use a private configuration file and evidence directory.',
    );
    final digest = await fileSha256(path);
    final json = await readObject(path);
    requireEvidence(
      json['schema'] == _schema && json['aSlot'] == 1 && json['bSlot'] == 3,
      'This audit accepts only the reviewed A slot 1 and B slot 3.',
    );
    for (final name in [
      'authorizationEvidence',
      'physicalTargetEvidence',
      'freshIsolationEvidence',
      'priorCommandDispositionEvidence',
      'protectedPeerTransportEvidence',
    ]) {
      fact(json[name], name);
    }
    requireEvidence(
      digest == await fileSha256(path),
      'Configuration changed during validation.',
    );
    final peer = TcpTarget(
      host: fact(json['bHost'], 'peer host'),
      port: integer(json['bPort'], 1, 65535, 'peer port'),
    );
    return _Config(directory, digest, peer);
  }
}

final class _Audit {
  _Audit(this.config, this.choose, this.status);

  final _Config config;
  final Future<BleCandidateId> Function(List<BleCandidate>) choose;
  final void Function(String) status;
  final _stop = Completer<String>();
  final _finished = Completer<bool>();
  DarwinBleBackend? _backend;
  BleOwnedConnectionScope? _owner;
  CompanionTransport? _tcp;
  ChannelAuditRunner? _runner;
  Future<void>? _releasingBle;

  Future<void> run() async {
    RandomAccessFile? lease;
    Timer? timer;
    var started = false;
    var released = true;
    Map<String, Object?>? result;
    String? failure;
    try {
      lease = _lockHost();
      await saveNew('${config.directory}/stock-channel-audit-started.json', {
        'schema': _schema,
        'configurationSha256': config.digest,
        'aSlot': 1,
        'bSlot': 3,
        'startedUtc': DateTime.now().toUtc().toIso8601String(),
      });
      started = true;
      if (_stop.isCompleted) throw const ChannelAuditFailure('canceled');
      final backend = _backend = DarwinBleBackend();
      final owner = _owner = BleDiscoveryOwner(backend).bindOwnedHarness(1);
      final discovery = owner.discovery;
      final cutoff = discovery.cutoffAfter(_work);
      timer = discovery.scheduleCutoff(
        cutoff,
        () => unawaited(cancel('workTimeout')),
      );
      void requireWork() {
        if (_stop.isCompleted) throw const ChannelAuditFailure('canceled');
        if (!discovery.beforeCutoff(cutoff)) {
          throw const ChannelAuditFailure('workTimeout');
        }
      }

      status('Scanning for the Companion service…');
      final generation = discovery.admit(
        cutoff: discovery.newCutoff(),
        onRelease: (_, release) {
          if (release == BleDiscoveryRelease.unconfirmed) {
            status(
              'Scan release unconfirmed. Keep this window open for settlement.',
            );
            unawaited(cancel('scanReleaseUnconfirmed'));
          }
        },
      );
      if (generation == null) throw const ChannelAuditFailure('scanRejected');
      await _interrupt(discovery.settled);
      requireWork();
      final frozen = discovery.snapshot;
      if (frozen.phase != BleDiscoveryPhase.frozen ||
          frozen.candidates.isEmpty) {
        throw const ChannelAuditFailure('noConfirmedCandidate');
      }
      final row = await _interrupt(
        choose(frozen.candidates).timeout(const Duration(seconds: 15)),
      );
      requireWork();
      final target = discovery.select(row);
      if (target == null) {
        throw const ChannelAuditFailure('selectionUnavailable');
      }

      final initCutoff = discovery.cutoffAfter(_initialization);
      final link = owner.createTransport(
        target,
        initializationCutoff: initCutoff < cutoff ? initCutoff : cutoff,
      );
      unawaited(
        link.releaseObservation.then((release) {
          if (release != BleRelease.released) {
            status(
              'Bluetooth release unconfirmed. Keep this window open for settlement.',
            );
          }
        }),
      );
      final ble = _AuditBle(
        link,
        requireWork,
        _releaseBle,
        initializationCutoff: initCutoff < cutoff ? initCutoff : cutoff,
        workCutoff: cutoff,
      );
      final runner = _runner = ChannelAuditRunner(
        createA: () => ble,
        createB: () {
          final tcp = _tcp = createCompanionTransportFactory(
            appCompletionQueries: false,
          )(config.peer);
          return _BoundedPipe(tcp, requireWork);
        },
        aSlots: const [1],
        bSlots: const [3],
        commandTimeout: _request,
        initializationTimeout: _initialization,
        endpointTimeout: _endpoint,
      );
      status('Reading only A slot 1 and B slot 3…');
      result = await runner.run();
    } catch (error) {
      failure = switch (error) {
        ChannelAuditFailure(:final reason) => reason,
        TimeoutException() => 'selectionTimeout',
        _ => 'auditStopped',
      };
    } finally {
      timer?.cancel();
      final [bleReleased, tcpReleased] = await Future.wait([
        _releaseBle().then((_) => true, onError: (Object _) => false),
        _releaseTcp().then((_) => true, onError: (Object _) => false),
      ]);
      released = bleReleased && tcpReleased;
      if (released) {
        try {
          await lease?.close();
        } catch (_) {
          released = false;
        }
      }
      try {
        if (started) {
          await saveNew(
            '${config.directory}/stock-channel-audit-receipt.json',
            {
              'schema': _schema,
              'configurationSha256': config.digest,
              'aSlot': 1,
              'bSlot': 3,
              'bluetoothOwnerSettled': bleReleased,
              'tcpOwnerSettled': tcpReleased,
              'audit': ?result,
              'failure': ?failure,
              'capacityQualificationEligible': false,
            },
          );
        }
        status(
          !released
              ? 'Release unconfirmed. The audit remains isolated.'
              : result?['status'] == 'PASS'
              ? 'Audit complete. Structural receipt saved.'
              : 'Audit stopped. See the structural receipt if execution started.',
        );
      } catch (_) {
        status('Audit stopped. The structural receipt could not be saved.');
      } finally {
        _finished.complete(released);
      }
    }
  }

  Future<T> _interrupt<T>(Future<T> operation) => Future.any([
    operation,
    _stop.future.then<T>((reason) => throw ChannelAuditFailure(reason)),
  ]);

  Future<bool> cancel(String reason) {
    if (!_stop.isCompleted) {
      _stop.complete(reason);
      _runner?.cancel(reason);
      _releaseBle().ignore();
      _releaseTcp().ignore();
    }
    return _finished.future.timeout(
      _release,
      onTimeout: () {
        status('Release unconfirmed. Keep this window open for settlement.');
        return false;
      },
    );
  }

  Future<void> _releaseTcp() => _tcp?.close() ?? Future.value();

  Future<void> _releaseBle() {
    final owner = _owner;
    final backend = _backend;
    if (owner == null && backend == null) return Future.value();
    return _releasingBle ??= () async {
      await owner?.retire();
      await backend?.detach();
    }();
  }

  static RandomAccessFile _lockHost() {
    final path = '${Directory.systemTemp.path}/org.meshchan.ble.capacity.lock';
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const ChannelAuditFailure('invalidHostLock');
    }
    final file = File(path).openSync(mode: FileMode.append);
    try {
      file.lockSync(FileLock.exclusive);
      return file;
    } on FileSystemException {
      file.closeSync();
      throw const ChannelAuditFailure('hostAlreadyOwned');
    }
  }
}

class _BoundedPipe implements CompanionTransport {
  const _BoundedPipe(this.inner, this.requireWork);

  final CompanionTransport inner;
  final void Function() requireWork;

  @override
  Stream<Uint8List> get frames => inner.frames;

  @override
  Future<void> open() async {
    requireWork();
    await inner.open();
    requireWork();
  }

  @override
  Future<void> sendFrame(Uint8List frame) async {
    requireWork();
    await inner.sendFrame(frame);
    requireWork();
  }

  @override
  Future<void> close() => inner.close();
}

final class _AuditBle extends _BoundedPipe {
  _AuditBle(
    this.link,
    void Function() requireWork,
    this.retire, {
    required this.initializationCutoff,
    required this.workCutoff,
  }) : super(link, requireWork);

  final BleGattTransport link;
  final Future<void> Function() retire;
  final Duration initializationCutoff;
  final Duration workCutoff;

  @override
  Stream<Uint8List> get frames => link.frames.map((frame) {
    if (frame.firstOrNull == 0x0d) {
      final response = decodeCompanionResponse(frame) as DeviceInfoResponse;
      if (!const {
        'v1.19.0',
        'v1.19.0-a292187',
      }.contains(response.firmwareVersion)) {
        throw const ChannelAuditFailure('unexpectedStockFirmwareVersion');
      }
    }
    // The audit runner wipes its input after extracting the key. Its mutable
    // copy is distinct from the root transport's immutable owned snapshot.
    return frame.firstOrNull == 0x12 ? Uint8List.fromList(frame) : frame;
  });

  @override
  Future<void> sendFrame(Uint8List frame) async {
    requireWork();
    await link.sendFrameBefore(
      frame,
      cutoff: frame.firstOrNull == 0x1f ? workCutoff : initializationCutoff,
    );
    requireWork();
  }

  @override
  Future<void> close() async {
    try {
      await link.close();
    } finally {
      await retire();
    }
  }
}

class _AuditScreen extends StatefulWidget {
  const _AuditScreen(this.args);
  final List<String> args;

  @override
  State<_AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<_AuditScreen> {
  _Config? _config;
  _Audit? _audit;
  bool _quit = false;
  bool _starting = false;
  bool _running = false;
  String _status =
      'Offline. Supply a private --config file to prepare the audit.';
  List<BleCandidate> _rows = const [];
  Completer<BleCandidateId>? _selection;
  final _signals = <StreamSubscription<ProcessSignal>>[];

  @override
  void initState() {
    super.initState();
    _host.setMethodCallHandler((call) async {
      if (call.method != 'requestQuit') return null;
      _quit = true;
      return _audit?.cancel('quit') ?? true;
    });
    if (Platform.isMacOS) {
      for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
        _signals.add(
          signal.watch().listen((_) async {
            _quit = true;
            final audit = _audit;
            if (audit == null || await audit.cancel(signal.name)) {
              await _host.invokeMethod<void>('quitApplication');
            }
          }),
        );
      }
    }
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      await WidgetsBinding.instance.endOfFrame;
      await _host.invokeMethod<void>('runtimeReady');
      if (_quit || !mounted) return;
      if (widget.args case ['--config', final path]) {
        final config = await _Config.read(path);
        if (_quit || !mounted) return;
        setState(() {
          _config = config;
          _status = 'A slot 1 and B slot 3 are ready for the authorized audit.';
        });
      }
    } catch (_) {
      _show('The audit configuration could not be verified.');
    }
  }

  Future<void> _start() async {
    final config = _config;
    if (_quit || _starting || _audit != null || config == null) return;
    setState(() => _starting = true);
    try {
      final current = await _Config.read(widget.args[1]);
      requireEvidence(
        current.digest == config.digest,
        'Configuration changed after review.',
      );
      if (_quit || !mounted) return;
      final granted = await _host.invokeMethod<bool>(
        'authorizeResourceBootstrap',
      );
      if (granted != true || _quit || !mounted) return;
      final audit = _audit = _Audit(current, _choose, _show);
      setState(() => _running = true);
      await audit.run();
    } catch (_) {
      _show('The audit could not start.');
    } finally {
      if (mounted) {
        setState(() {
          _starting = false;
          _running = false;
          _selection = null;
          _rows = const [];
        });
      }
    }
  }

  Future<BleCandidateId> _choose(List<BleCandidate> rows) {
    final selected = _selection = Completer<BleCandidateId>();
    setState(() {
      _rows = rows;
      _status =
          'Choose the exact A device using the private preflight evidence.';
    });
    return selected.future;
  }

  void _select(BleCandidate row) {
    final selected = _selection;
    if (selected == null || selected.isCompleted) return;
    setState(() {
      _rows = const [];
      _selection = null;
    });
    selected.complete(row.id);
  }

  void _show(String message) {
    if (mounted) setState(() => _status = message);
  }

  @override
  void dispose() {
    _host.setMethodCallHandler(null);
    for (final signal in _signals) {
      unawaited(signal.cancel());
    }
    _audit?.cancel('disposed').ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Meshchan Stock Channel Audit')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_status),
          const SizedBox(height: 16),
          if (_config != null && _audit == null)
            FilledButton(
              onPressed: _starting || _quit ? null : _start,
              child: const Text('Start scan'),
            ),
          if (_running)
            OutlinedButton(
              onPressed: () async {
                await _audit?.cancel('canceled');
              },
              child: const Text('Cancel'),
            ),
          if (_rows.isNotEmpty)
            Expanded(
              child: ListView.builder(
                itemCount: _rows.length,
                itemBuilder: (_, index) {
                  final row = _rows[index];
                  return ListTile(
                    title: Text(row.name),
                    subtitle: Text('Row ${index + 1}'),
                    onTap: () => _select(row),
                  );
                },
              ),
            ),
        ],
      ),
    ),
  );
}
