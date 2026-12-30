import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'ble/ble_backend.dart';
import 'ble/ble_discovery.dart';
import 'ble/darwin_ble_backend.dart';
import 'desktop/commands.dart';
import 'desktop/host_dispatch.dart';
import 'drafts/quit_coordinator.dart';
import 'export/coordinator.dart';
import 'host_bootstrap.dart';
import 'platform_probe.dart';
import 'probe_request.dart';
import 'launch_configuration.dart';
import 'runtime/controller.dart';
import 'runtime/recovery.dart';
import 'runtime/recovery_factory.dart';
import 'runtime/protocol.dart';
import 'runtime/verification.dart';

const _hostChannel = MethodChannel('org.meshchan.host/platform');
final _probeCompletion = Completer<bool>();

void _installQuit(
  Future<bool> Function() canQuit, {
  void Function()? onFailure,
  DesktopCommands? commands,
  ExportJob? Function()? currentJob,
}) {
  _hostChannel.setMethodCallHandler(
    HostPlatformDispatch(
      canQuit,
      commands: commands,
      currentJob: currentJob,
    ).handle,
  );
  unawaited(
    _hostChannel
        .invokeMethod<void>('runtimeReady')
        .then<void>(
          (_) {},
          onError: (Object _, StackTrace s) {
            onFailure?.call();
          },
        ),
  );
}

void _requestNativeQuit(RuntimeController runtime) {
  unawaited(
    _hostChannel
        .invokeMethod<void>('quitApplication')
        .then<void>(
          (_) {},
          onError: (Object _, StackTrace s) {
            runtime.reportHostFailure();
          },
        ),
  );
}

void main(List<String> arguments) {
  try {
    final config = LaunchConfiguration.parse(
      arguments,
      nativeTestHost:
          Platform.environment.containsKey('MESHCHAN_TEST_HOST') ||
          Platform.environment.containsKey('XCTestConfigurationFilePath') ||
          Platform.environment.containsKey('XCTestBundlePath'),
    );
    WidgetsFlutterBinding.ensureInitialized();
    if (config.mode == LaunchMode.nativeTest) {
      _installQuit(() async => true);
      runApp(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: Text(
                'Native test host: storage disabled before bootstrap.',
              ),
            ),
          ),
        ),
      );
      return;
    }
    final bootstrap = HostResourceBootstrap(
      firstFrame: () => WidgetsBinding.instance.waitUntilFirstFrameRasterized,
      authorize: () async =>
          await _hostChannel.invokeMethod<bool>('authorizeResourceBootstrap') ==
          true,
    );
    if (config.mode == LaunchMode.probe) {
      var probeStarted = false;
      _installQuit(() {
        bootstrap.stop();
        if (!probeStarted && !_probeCompletion.isCompleted) {
          _probeCompletion.complete(true); // No resources can start after stop.
        }
        return _probeCompletion.future;
      });
      runApp(
        MeshchanApp(
          request: config.probe,
          probe: (request) async {
            await bootstrap.prepare();
            if (bootstrap.stopped) {
              return {'passed': false, 'error': 'probe_cancelled_before_start'};
            }
            probeStarted = true;
            return _probe(request);
          },
        ),
      );
      return;
    }
    // Installation and the runtime observer are passive. Root scan admission
    // is the first path that may acquire Bluetooth resources.
    final bleBackend = DarwinBleBackend();
    Future<void>? lastBleReceipt;
    StreamSubscription<RuntimeSnapshot>? bleVerification;
    void recordBleFacts(String stage, {Future<bool> Function()? verifyClock}) {
      final previous = lastBleReceipt;
      lastBleReceipt = () async {
        await previous;
        await _publishBlePassiveFacts(
          bleBackend,
          stage,
          verifyClock: verifyClock,
        );
      }();
    }

    // Explicit verification-only directory barrier. It owns no resources and
    // is released after quit intent is saved, making startup races repeatable.
    final directoryGate =
        const {'quit-starting', 'hold-startup'}.contains(config.verification)
        ? Completer<void>()
        : null;
    final discovery = BleDiscoveryOwner(bleBackend);
    Future<String> resolve() async {
      if (directoryGate != null) await directoryGate.future;
      if (config.directory != null) return config.directory!;
      final facts = await const MethodChannel('org.meshchan.host/platform')
          .invokeMapMethod<String, Object?>('directoryFacts');
      final path = facts?['cliCompatibilityTarget'];
      if (path is! String) {
        throw const FormatException('Directory resolution failed.');
      }
      LaunchConfiguration.validateDirectory(path);
      return path;
    }

    final factory = RuntimeRecoveryFactory(
      resolve: resolve,
      bootstrap: bootstrap,
      discovery: discovery,
    );
    final runtime = RuntimeController(
      bleDiscovery: discovery,
      prepareForResources: bootstrap.prepare,
      resolveDirectory: config.mode == LaunchMode.normal
          ? factory.initialDirectory
          : resolve,
      fixtureWrites: config.verification == 'write',
    );
    RuntimeRecovery? recovery;
    RuntimeController current() => recovery?.owner ?? runtime;
    if (config.verifyPassiveBle) {
      recordBleFacts('registered');
      bleVerification = runtime.changes.listen((snapshot) {
        if (snapshot.phase == RuntimePhase.ready) {
          unawaited(bleVerification?.cancel());
          recordBleFacts('offlineReady', verifyClock: runtime.verifyBleClock);
        }
      });
    }
    var reportedShutdown = false;
    final quitCoordinator = DraftQuitCoordinator(
      runtime,
      afterShutdownIntent: () {
        bootstrap.stop();
        if (directoryGate != null && !directoryGate.isCompleted) {
          directoryGate.complete();
        }
      },
      afterRelease: (result, quitPhase) async {
        final runtime = current();
        if (reportedShutdown) return;
        if (config.verifyPassiveBle) {
          await bleVerification?.cancel();
          recordBleFacts('beforeQuit');
          await lastBleReceipt;
        }
        await bleBackend.detach();
        reportedShutdown = true;
        try {
          stdout.writeln(
            jsonEncode({
              'runtime': 'meshchan.shutdown.1d3',
              'quitPhase': quitPhase.name,
              'resourcesReleased': result.resourcesReleased,
              'workerExited': result.workerExited,
              'workerWasSpawned': result.workerWasSpawned,
              'owner': runtime.snapshot.owner.name,
              'error': runtime.snapshot.error?.code,
              'maintenanceFailureCount':
                  runtime.snapshot.maintenance?.failureCount,
              'pendingRequests': runtime.pendingCount,
              'receivePorts': runtime.openPortCount,
            }),
          );
          await stdout.flush();
        } catch (_) {
          // Logging cannot change the already confirmed resource conclusion.
        }
      },
    );
    if (config.mode == LaunchMode.normal) {
      recovery = RuntimeRecovery(
        runtime,
        quitCoordinator,
        permitted: factory.permitted,
        create: factory.create,
      );
    }
    final desktopCommands = DesktopCommands();
    desktopCommands.addListener(() {
      unawaited(
        _hostChannel
            .invokeMethod<void>('updateDesktopCommands', {
              'save': desktopCommands.canSave,
              'settings': desktopCommands.canOpenSettings,
              'cancelDialog': desktopCommands.canCancelDialog,
            })
            .catchError((Object _) {}),
      );
    });
    // Flush an AppKit quit received before Dart's handler was installed.
    _installQuit(
      recovery?.requestQuit ?? quitCoordinator.requestQuit,
      onFailure: () => current().reportHostFailure(),
      commands: desktopCommands,
      currentJob: () => (recovery?.documents ?? quitCoordinator).output.job,
    );
    if (config.verification == 'quit-starting') {
      // Bounded native acceptance of quit before bootstrap has settled. The
      // ordinary owner/coordinator is used, without a delay or fake resource.
      unawaited(runtime.start());
      runApp(
        MeshchanApp(
          probe: _probe,
          runtime: runtime,
          quitCoordinator: quitCoordinator,
          desktopCommands: desktopCommands,
        ),
      );
      _requestNativeQuit(runtime);
      return;
    }
    if (config.verification == 'quit-ready') {
      // Exercise AppKit's deferred reply with a live owner, not a runtime that
      // verification already closed. The native request starts the sole close.
      runApp(
        MeshchanApp(
          probe: _probe,
          runtime: runtime,
          quitCoordinator: quitCoordinator,
          desktopCommands: desktopCommands,
        ),
      );
      unawaited(runtime.start().then<void>((_) => _requestNativeQuit(runtime)));
      return;
    }
    if (config.mode == LaunchMode.runtimeVerification &&
        !const {'hold', 'hold-startup'}.contains(config.verification)) {
      // The verification owns startup so receipt validation precedes any open.
      runApp(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: Text('Verifying the application runtime…')),
          ),
        ),
      );
      unawaited(
        verifyRuntime(config, runtime).then<void>(
          (passed) {
            if (config.exitWhenDone) {
              // Uses the normal native/Dart shutdown barrier, never probe's exit().
              _requestNativeQuit(runtime);
            }
          },
          onError: (Object _, StackTrace s) {
            runtime.reportHostFailure();
            runApp(
              MeshchanApp(
                probe: _probe,
                runtime: runtime,
                quitCoordinator: quitCoordinator,
                desktopCommands: desktopCommands,
              ),
            );
          },
        ),
      );
    } else {
      runApp(
        MeshchanApp(
          probe: _probe,
          runtime: runtime,
          quitCoordinator: quitCoordinator,
          desktopCommands: desktopCommands,
          recovery: recovery,
        ),
      );
    }
  } on FormatException catch (error) {
    WidgetsFlutterBinding.ensureInitialized();
    _installQuit(() async => true); // Parsing failed before resources existed.
    stdout.writeln(
      jsonEncode({
        'probe': 'meshchan.macos.1d2',
        'passed': false,
        'error': 'invalid_arguments',
      }),
    );
    if (arguments.contains('--probe-exit')) exit(64);
    runApp(
      MaterialApp(
        home: Scaffold(body: Center(child: Text(error.message))),
      ),
    );
  }
}

Future<void> _publishBlePassiveFacts(
  BleBackend backend,
  String stage, {
  Future<bool> Function()? verifyClock,
}) async {
  final report = <String, Object?>{
    'verification': 'meshchan.ble.passive.2c2',
    'stage': stage,
    'passed': false,
  };
  try {
    final clockVerified = await verifyClock?.call();
    final facts = await backend.snapshot().timeout(const Duration(seconds: 3));
    report.addAll({
      'state': facts.state.name,
      'authorization': facts.authorization.name,
      'centralAllocations': facts.centralAllocations,
      'peripheralAllocations': facts.peripheralAllocations,
      'clockDomainVerified': ?clockVerified,
      'passed':
          clockVerified != false &&
          facts.state == BleAdapterState.uninitialized &&
          facts.authorization == BleAuthorization.unknown &&
          facts.centralAllocations == 0 &&
          facts.peripheralAllocations == 0,
    });
  } catch (_) {
    report['error'] = 'ble_passive_observation_failed';
  }
  try {
    stdout.writeln(jsonEncode(report));
    await stdout.flush();
  } catch (_) {
    // Verification output cannot change the App's resource ownership.
  }
}

Future<Map<String, Object?>> _probe(ProbeRequest request) async {
  Map<String, Object?> result;
  var workerInvoked = false;
  try {
    final facts = await const MethodChannel('org.meshchan.host/platform')
        .invokeMapMethod<String, Object?>('directoryFacts');
    workerInvoked = true;
    result = {
      ...await runPlatformProbe(request),
      'platformDirectories': facts,
      'dartHome': Platform.environment['HOME'],
      'buildMode': kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug',
    };
  } catch (_) {
    result = {
      'probe': 'meshchan.macos.1d2',
      'passed': false,
      'error': 'platform_probe_failed',
      'closes': const <String>[],
      'failures': [
        {
          'stage': workerInvoked ? 'worker' : 'directory_facts',
          'code': 'probe_failed',
          'cleanupUnconfirmed': workerInvoked,
        },
      ],
    };
  }
  result = await publishPlatformProbeReport(
    result,
    settleCleanup: _probeCompletion.complete,
    writeLine: (line) async {
      stdout.done.ignore();
      stdout.writeln(line);
      await stdout.flush();
    },
  );
  // The explicit one-shot process exit uses the published result's status.
  // Normal Quit uses the separate cleanup decision above.
  if (request.exitWhenDone) exit(result['passed'] == true ? 0 : 1);
  return result;
}
