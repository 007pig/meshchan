import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/ble/darwin_ble_backend.dart';

import 'cases.dart';
import 'evidence.dart';
import 'run.dart';

const _host = MethodChannel('org.meshchan.host/platform');

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(home: _CapacityScreen(args)));
}

class _CapacityScreen extends StatefulWidget {
  const _CapacityScreen(this.args);
  final List<String> args;

  @override
  State<_CapacityScreen> createState() => _CapacityScreenState();
}

class _CapacityScreenState extends State<_CapacityScreen> {
  CapacityPlan? _plan;
  CapacityCase? _fixture;
  CapacityPreflight? _preflight;
  CapacityExecution? _run;
  List<BleCandidate> _rows = const [];
  Completer<BleCandidateId>? _selection;
  final _signals = <StreamSubscription<ProcessSignal>>[];
  bool _quitRequested = false;
  bool _starting = false;
  bool _running = false;
  String _status =
      'Offline. Use plan.dart to generate fixtures and validate evidence.';

  @override
  void initState() {
    super.initState();
    _host.setMethodCallHandler((call) async {
      if (call.method != 'requestQuit') return null;
      _quitRequested = true;
      final run = _run;
      if (run == null) return true;
      _setStatus('Canceling and observing owned release…');
      return run.closeForHost();
    });
    if (Platform.isMacOS) {
      for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
        _signals.add(
          signal.watch().listen((_) async {
            _quitRequested = true;
            final run = _run;
            if (run == null || await run.closeForHost()) {
              await _host.invokeMethod<void>('quitApplication');
            } else {
              _setStatus(
                'Signal requested cancellation. Owned release is unconfirmed.',
              );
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
      if (_quitRequested || !mounted) return;
      if (widget.args.isEmpty ||
          widget.args.length == 1 &&
              const [
                'help',
                '--help',
                '-h',
                'dry-run',
                '--dry-run',
              ].contains(widget.args.single)) {
        return;
      }
      if (widget.args case ['--execute', final directory, final caseId]) {
        final plan = await CapacityPlan.read(directory);
        final fixture = plan.caseFor(caseId);
        final preflight = await CapacityPreflight.read(plan, fixture);
        await requirePriorCases(plan, fixture, preflight);
        await _checkBuiltHost(plan);
        requireEvidence(
          !await File('${plan.caseDirectory(fixture)}/started.json').exists(),
          'This plan case already has an execution boundary.',
        );
        if (_quitRequested || !mounted) return;
        setState(() {
          _plan = plan;
          _fixture = fixture;
          _preflight = preflight;
          _status =
              'Preflight verified for ${fixture.id}. Start the authorized scan when the controlled target is ready.';
        });
      } else {
        _setStatus(
          'Invalid arguments. Use --execute with the absolute evidence directory and exact case ID.',
        );
      }
    } on FormatException catch (error) {
      _setStatus('Preflight rejected. ${error.message}');
    } catch (_) {
      _setStatus('Preflight could not be completed.');
    }
  }

  Future<void> _checkBuiltHost(CapacityPlan plan) async {
    Future<String> checkedProcess(String command, List<String> args) async {
      final result = await Process.run(
        command,
        args,
      ).timeout(const Duration(seconds: 5));
      requireEvidence(
        result.exitCode == 0,
        'Native host identity check failed.',
      );
      return (result.stdout as String).trim();
    }

    requireEvidence(
      Platform.isMacOS &&
          await checkedProcess('/usr/bin/uname', ['-m']) == 'arm64',
      'This plan requires a macOS arm64 host.',
    );
    requireEvidence(
      await checkedProcess('/usr/bin/sw_vers', []) == plan.build['host'],
      'The execution host build differs from the plan.',
    );
    final executable = File(Platform.resolvedExecutable);
    final contents = executable.parent.parent;
    await checkedProcess('/usr/bin/codesign', [
      '--verify',
      '--deep',
      '--strict',
      contents.parent.path,
    ]);
    final bundleId = await checkedProcess('/usr/libexec/PlistBuddy', [
      '-c',
      'Print CFBundleIdentifier',
      '${contents.path}/Info.plist',
    ]);
    requireEvidence(
      bundleId == capacityBundleId &&
          await fileSha256(executable.path) == plan.build['executableSha256'] &&
          await fileSha256('${contents.path}/Frameworks/App.framework/App') ==
              plan.build['dartAppSha256'],
      'The executing bundle differs from its reviewed build identity.',
    );
  }

  Future<void> _start() async {
    final plan = _plan;
    final fixture = _fixture;
    final preflight = _preflight;
    if (plan == null ||
        fixture == null ||
        preflight == null ||
        _starting ||
        _run != null ||
        _quitRequested) {
      return;
    }
    setState(() => _starting = true);
    try {
      final current = await CapacityPreflight.read(plan, fixture);
      requireEvidence(
        current.digest == preflight.digest,
        'The preflight changed after review. Reopen this case.',
      );
      await requirePriorCases(plan, fixture, current);
      if (_quitRequested || !mounted) return;
      // A native Quit during passive startup closes this grant permanently.
      final granted = await _host.invokeMethod<bool>(
        'authorizeResourceBootstrap',
      );
      if (granted != true || _quitRequested || !mounted) return;
      final run = _run = CapacityExecution(
        plan: plan,
        fixture: fixture,
        preflight: current,
        createBackend: DarwinBleBackend.new,
        detachBackend: (backend) => (backend as DarwinBleBackend).detach(),
        choose: _choose,
        peerReady: () => _setStatus(
          'Independent peer may send the one planned ${fixture.id} fixture now.',
        ),
        status: _setStatus,
      );
      setState(() => _running = true);
      await run.run();
    } on FormatException catch (error) {
      _setStatus('Execution rejected. ${error.message}');
    } catch (_) {
      _setStatus('The case stopped before producing a complete host receipt.');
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

  Future<BleCandidateId> _choose(List<BleCandidate> candidates) {
    final selection = _selection = Completer<BleCandidateId>();
    setState(() {
      _rows = candidates;
      _status = 'Choose the exact device row using the preflight physical-target evidence.';
    });
    return selection.future;
  }

  void _select(BleCandidate row) {
    final selection = _selection;
    if (selection == null || selection.isCompleted) return;
    setState(() {
      _selection = null;
      _rows = const [];
    });
    selection.complete(row.id);
  }

  void _setStatus(String message) {
    if (mounted) setState(() => _status = message);
  }

  @override
  void dispose() {
    for (final signal in _signals) {
      unawaited(signal.cancel());
    }
    final run = _run;
    if (run != null) unawaited(run.cancel());
    _host.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Meshchan BLE Capacity')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_status, key: const ValueKey('capacity-status')),
          const SizedBox(height: 16),
          if (_plan != null && _run == null)
            FilledButton(
              onPressed: _starting || _quitRequested ? null : _start,
              child: const Text('Start scan'),
            ),
          if (_running)
            OutlinedButton(
              onPressed: () async {
                _setStatus('Canceling and observing owned release…');
                await _run?.cancel();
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
                    subtitle: Text(
                      'Row ${index + 1} · RSSI ${row.rssi ?? "unknown"}',
                    ),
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
