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

import 'ble_bridge_process.dart' show companionFixtureWorker;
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
  final peer = BleRecordedPeer([
    RecordedPeerMode.ping,
    RecordedPeerMode.respond,
  ], report: (fact) => stdout.writeln(jsonEncode(fact)));
  final backend = recordedBackend(Directory(path), peer);
  final workerControl = ReceivePort()..listen((_) {});
  final runtime = RuntimeController(
    bleDiscovery: BleDiscoveryOwner(backend),
    resolveDirectory: () async => fixturePath(),
    prepareForResources: bootstrap.prepare,
    entry: companionFixtureWorker(workerControl.sendPort),
  );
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
      workerControl.close();
      await backend.dispose();
      stdout.writeln(
        jsonEncode({
          'runtime': 'meshchan.shutdown.1d3',
          'fixture': 'meshchan.ble.recorded.gui.2c7',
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
