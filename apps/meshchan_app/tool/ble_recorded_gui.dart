// Alternate Flutter entry point for the owned, hardware-free GUI fixture.
// The ordinary App entry point does not import this file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:meshchan_app/app.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshchan_app/desktop/commands.dart';
import 'package:meshchan_app/desktop/host_dispatch.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/host_bootstrap.dart';
import 'package:meshchan_app/launch_configuration.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:sqlite3/sqlite3.dart';

import 'ble_bridge_process.dart'
    show CompanionFixtureBackend, companionFixtureWorker;
import 'ble_recorded_peer.dart';

const _host = MethodChannel('org.meshchan.host/platform');

String resolveRecordedGuiFixture(
  List<String> arguments, {
  required String executable,
  required String? home,
}) {
  const invalid = FormatException('An owned VM product fixture is required.');
  final config = LaunchConfiguration.parse(arguments);
  final path = config.directory;
  final product = File(executable).parent.parent.parent.parent.path;
  if (config.mode != LaunchMode.normal ||
      config.verifyPassiveBle ||
      path == null ||
      home == null ||
      Directory(product).parent.path != '$home/utm-ui-isolation/products' ||
      executable != '$product/Meshchan.app/Contents/MacOS/Meshchan' ||
      path != '$product/fixture') {
    throw invalid;
  }
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.directory &&
        Directory(path).resolveSymbolicLinksSync() == path) {
      return path;
    }
  } on FileSystemException {
    throw invalid;
  }
  throw invalid;
}

void main(List<String> arguments) {
  String fixturePath() => resolveRecordedGuiFixture(
    arguments,
    executable: Platform.resolvedExecutable,
    home: Platform.environment['HOME'],
  );
  final String path;
  try {
    path = fixturePath();
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exit(64);
  }
  WidgetsFlutterBinding.ensureInitialized();
  final bootstrap = HostResourceBootstrap(
    firstFrame: () => WidgetsBinding.instance.waitUntilFirstFrameRasterized,
    authorize: () async =>
        await _host.invokeMethod<bool>('authorizeResourceBootstrap') == true,
  );
  final fixture = Directory(path);
  final lifecycle = File('$path/active-lifecycle').existsSync();
  void report(Map<String, Object?> fact) => stdout.writeln(jsonEncode(fact));
  final peer = BleRecordedPeer([
    RecordedPeerMode.ping,
    lifecycle ? RecordedPeerMode.ping : RecordedPeerMode.respond,
  ], report: report);
  final backend = recordedBackend(fixture, peer);
  final workerControl = ReceivePort()
    ..listen((message) {
      if (message is Map<String, Object?>) report(message);
    });
  final runtime = RuntimeController(
    bleDiscovery: BleDiscoveryOwner(backend),
    resolveDirectory: () async => fixturePath(),
    prepareForResources: bootstrap.prepare,
    entry: companionFixtureWorker(
      workerControl.sendPort,
      beforeShutdown: lifecycle ? _reportDraftBeforeWorkerShutdown : null,
    ),
  );
  final lifecycleEvents = lifecycle
      ? _observeLifecycle(fixture, backend, runtime, report)
      : null;
  final commands = DesktopCommands();
  commands.addListener(() {
    unawaited(
      _host
          .invokeMethod<void>('updateDesktopCommands', {
            'save': commands.canSave,
            'settings': commands.canOpenSettings,
            'cancelDialog': commands.canCancelDialog,
          })
          .catchError((Object _) {}),
    );
  });
  var reportedShutdown = false;
  final coordinator = DraftQuitCoordinator(
    runtime,
    afterShutdownIntent: bootstrap.stop,
    afterRelease: (result, phase) async {
      if (reportedShutdown) return;
      reportedShutdown = true;
      await lifecycleEvents?.cancel();
      workerControl.close();
      await backend.dispose();
      stdout.writeln(
        jsonEncode({
          'runtime': 'meshchan.shutdown.1d3',
          'fixture': lifecycle
              ? 'meshchan.ble.lifecycle.gui.2c8'
              : 'meshchan.ble.recorded.gui.2c7',
          'quitPhase': phase.name,
          'resourcesReleased': result.resourcesReleased,
          'workerExited': result.workerExited,
          'workerWasSpawned': result.workerWasSpawned,
          'pendingRequests': runtime.pendingCount,
          'receivePorts': runtime.openPortCount,
          'releasedConnections': backend.attempts
              .where((c) => c.retired)
              .length,
        }),
      );
      await stdout.flush();
    },
  );
  _host.setMethodCallHandler(
    HostPlatformDispatch(coordinator.requestQuit, commands: commands).handle,
  );
  unawaited(
    _host.invokeMethod<void>('runtimeReady').catchError((Object _) {
      runtime.reportHostFailure();
    }),
  );
  stdout.writeln('Meshchan recorded BLE GUI fixture (synthetic Companion).');
  runApp(
    MeshchanApp(
      probe: (_) async => throw UnsupportedError('Fixture offers no probe.'),
      runtime: runtime,
      quitCoordinator: coordinator,
      desktopCommands: commands,
    ),
  );
}

void _reportDraftBeforeWorkerShutdown(
  WorkerBootstrap bootstrap,
  RequestEnvelope request,
  SendPort observer,
) {
  // Sample committed state on a new reader before dispatching the first Stop
  // or Shutdown to the worker. Native release can remain held independently.
  final database = sqlite3.open(
    '${bootstrap.directory}/meshchan.sqlite',
    mode: OpenMode.readOnly,
  );
  try {
    observer.send(<String, Object?>{
      'event': 'draftBeforeWorkerShutdown',
      'requestId': request.id,
      'drafts': [
        for (final row in database.select(
          'SELECT title, body, revision FROM stored_drafts',
        ))
          Map<String, Object?>.of(row),
      ],
    });
  } finally {
    database.close();
  }
}

StreamSubscription<RuntimeSnapshot> _observeLifecycle(
  Directory fixture,
  CompanionFixtureBackend backend,
  RuntimeController runtime,
  void Function(Map<String, Object?>) report,
) {
  backend
    ..holdSubscription = true
    ..holdDisconnect = true;
  unawaited(() async {
    for (final ordinal in [1, 2]) {
      final connection = await backend.awaitAttempt(ordinal);
      await connection.subscribing.future;
      report({
        'event': 'subscriptionHeld',
        'connection': ordinal,
        'registeredRuns': connection.registeredRunsAtCreate,
        'writes': connection.writeCount,
      });
      await connection.canceled.future;
      if (ordinal == 2) {
        final marker = File('${fixture.path}/release-connection-2');
        final release = Completer<void>();
        final watcher = fixture.watch().listen((event) {
          if (marker.existsSync() && !release.isCompleted) release.complete();
        }, onError: release.completeError);
        try {
          report({'event': 'releaseHeld', 'connection': ordinal});
          if (!marker.existsSync()) await release.future;
        } finally {
          await watcher.cancel();
        }
      }
      report({
        'event': 'nativeRelease',
        'connection': ordinal,
        'writes': connection.writeCount,
      });
      connection.proveRelease();
    }
  }());

  var wasPaused = false;
  final finished = <int>{};
  var cancellationReported = false;
  return runtime.changes.listen((state) {
    final operation = state.operation;
    if (wasPaused && !state.admissionPaused && operation != null) {
      report({
        'event': 'admissionResumed',
        'attempt': operation.attemptId,
        'runId': operation.runId,
        'cancelRequested': operation.cancelRequested,
        'logical': operation.logical?.name,
        'gate': state.gate.name,
      });
    }
    wasPaused = state.admissionPaused;
    if (operation == null) return;
    if (state.stopReceived &&
        operation.cancelRequested &&
        !cancellationReported) {
      cancellationReported = true;
      report({
        'event': 'shutdownCancelApplied',
        'attempt': operation.attemptId,
        'runId': operation.runId,
        'owner': state.owner.name,
        'workerExited': state.workerExited,
      });
    }
    final attempt = operation.attemptId;
    if (attempt != null && operation.done && finished.add(attempt)) {
      report({
        'event': 'recordingSettled',
        'attempt': attempt,
        'runId': operation.runId,
        'logical': operation.logical?.name,
        'registrationSave': operation.registration?.state.name,
        'logicalSave': operation.logicalSave?.state.name,
        'cleanupSave': operation.cleanupSave?.state.name,
        'finalCleanup': operation.cleanupSave?.finalCleanup,
        'resourcesReleased': operation.resourcesReleased,
      });
    }
  });
}
