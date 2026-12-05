import 'package:material_ui/material_ui.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        ConnectionTarget,
        MeshCoreSessionState,
        TcpTarget,
        UsbSerialTarget;

import '../ble/ble_bridge_protocol.dart';
import '../ble/ble_discovery.dart';
import '../profiles/choice.dart';
import '../runtime/protocol.dart';
import '../widgets/selectable_label.dart';
import 'model.dart';

class DeviceView extends StatelessWidget {
  const DeviceView({super.key, required this.model});
  final DeviceModel model;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final attempt = model.checkAttempt;
      final info = model.snapshot.lastDeviceInfo;
      final unknown = model.snapshot.phase == RuntimePhase.fault;
      final released = !unknown && (attempt == null || attempt.released);
      final tcp = model.mode == DeviceConnectionMode.tcp;
      final ble = model.mode == DeviceConnectionMode.ble;
      final diagnosticActive =
          model.snapshot.gate == DeviceGateState.occupied &&
          model.snapshot.operation?.done == false;
      final connection = GuardedChoice<DeviceConnectionMode>(
        label: switch (model.mode) {
          DeviceConnectionMode.usb => 'Connection: USB',
          DeviceConnectionMode.tcp => 'Connection: TCP',
          DeviceConnectionMode.ble => 'Connection: BLE',
        },
        choices: [
          const (value: DeviceConnectionMode.usb, label: 'USB'),
          const (value: DeviceConnectionMode.tcp, label: 'TCP'),
          if (model.supportsBleDiscovery)
            const (value: DeviceConnectionMode.ble, label: 'BLE'),
        ],
        allowOpen: model.allowAction,
        enabled: model.canAccess,
        onSelected: model.selectMode,
      );
      final input = tcp ? model.tcpInput : null;
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (unknown)
              const Text('The app encountered a runtime fault.')
            else if (diagnosticActive)
              const Text(
                'The current diagnostic is using the device. Release is pending.',
              )
            else if (!ble && attempt?.target is! BleTarget)
              Text(
                model.snapshot.gate != DeviceGateState.free
                    ? 'Device resource release is unconfirmed.'
                    : released
                    ? 'Not connected'
                    : 'Check ${attempt!.id}: ${attempt.state.name}',
              ),
            connection,
            if (!model.supportsBleDiscovery)
              const Text('Bluetooth discovery is unavailable in this app.'),
            const Text(
              'Check briefly connects to the selected target, initializes it, and closes the connection. No wireless test is performed.',
            ),
            if (ble)
              _BleControls(model: model)
            else if (tcp) ...[
              _field(
                model.host,
                'Host',
                endpoint: true,
                error: input!.hostError,
              ),
              _field(
                model.port,
                'Port',
                endpoint: true,
                error: input.portError,
              ),
              if (input.target case final target?)
                SelectableLabel('Selected target: ${_target(target)}'),
            ] else ...[
              if (!model.listed && model.refreshFailure == null)
                const Text('No ports have been listed or opened.'),
              const Text(
                'Refresh lists USB serial port metadata. Opening a USB port may reset some boards.',
              ),
              Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: model.canAccess ? model.refresh : null,
                    child: Text(model.refreshing ? 'Refreshing…' : 'Refresh'),
                  ),
                  GuardedChoice<String>(
                    label: model.selected ?? 'Select a port',
                    choices: [
                      for (final p in model.ports)
                        (value: p.path, label: p.path),
                    ],
                    allowOpen: model.allowAction,
                    onSelected: model.select,
                    enabled: model.ports.isNotEmpty && model.canAccess,
                  ),
                ],
              ),
              SelectableLabel('Selected port: ${model.selected ?? 'None'}'),
              if (model.stale)
                const Text(
                  'Previous metadata is stale. Refresh successfully before checking.',
                ),
              if (model.refreshFailure != null)
                Text('Metadata refresh failed: ${model.refreshFailure!.kind}'),
              if (model.listed &&
                  model.ports.isEmpty &&
                  model.refreshFailure == null)
                const Text('No available ports were reported.'),
              for (final p in model.ports)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: SelectableLabel(
                    '${p.path}\nDescription: ${p.description ?? 'Unavailable'} · Transport: ${p.transport ?? 'Unknown'} · USB VID: ${p.usbVid ?? 'Unknown'} · PID: ${p.usbPid ?? 'Unknown'}${p.warning == null ? '' : '\nMetadata warning: ${p.warning}'}',
                  ),
                ),
              const Text(
                'Paths are not stable device identities. Metadata does not identify or authenticate MeshCore hardware.',
              ),
            ],
            const SizedBox(height: 12),
            const Text('Check options (this application session only)'),
            for (final field in [
              (model.request, 'Request timeout (seconds)'),
              (model.initialization, 'Initialization timeout (seconds)'),
              (model.startup, 'Startup delay (milliseconds)'),
            ])
              _field(field.$1, field.$2),
            if (model.inputError case final error?) Text(error),
            Wrap(
              spacing: 12,
              children: [
                _deviceButton(
                  'Check device',
                  model.canCheck ? model.check : null,
                  filled: true,
                ),
                _deviceButton(
                  'Cancel check',
                  model.canCancelCheck ? model.cancel : null,
                ),
              ],
            ),
            if (model.actionFailure case final failure? when !ble)
              Text('Request failed: ${failure.code}'),
            _CheckRequest(model: model),
            if (attempt?.target is BleTarget)
              _BleCheckResult(
                attempt: attempt!,
                runtimeFault: unknown,
                gate: model.snapshot.gate,
              )
            else if (attempt != null) ...[
              const Divider(),
              const Text('Active / last attempt'),
              SelectableLabel(
                'Check ${attempt.id} · ${_target(attempt.target)}\nRequest ${attempt.options.requestSeconds} s · Initialization ${attempt.options.initializationSeconds} s · Startup ${attempt.options.startupMilliseconds} ms\nSession: ${attempt.state.name}\nCancel applied: ${attempt.cancelApplied}\nSession cleanup: ${attempt.sessionCleanup.name}\nHost observer cleanup: ${attempt.observerCleanup.name}',
              ),
              if (attempt.failure != null)
                Text('Initialization: ${_failure(attempt.failure!)}'),
              if (attempt.cleanupFailure != null)
                Text(
                  'Session cleanup: ${_failure(attempt.cleanupFailure!)} (release unconfirmed)',
                ),
              if (attempt.observerFailure != null)
                Text('Host observation: ${_failure(attempt.observerFailure!)}'),
            ],
            if (info != null) ...[
              const Divider(),
              const Text('Last successful device information'),
              SelectableLabel(
                '${_source(info.target)}\nObserved: ${_localTime(info.observedAt)}\nName: ${info.nodeName}\nModel: ${info.hardwareModel}\nFirmware: ${info.firmwareVersion}\nBuild date: ${info.firmwareBuildDate}\nReported protocol code: ${info.protocolVersion}\nInitialization app target: ${info.appTargetVersion}\nTX power: ${info.txPowerDbm} dBm · Maximum: ${info.maxTxPowerDbm} dBm\nFrequency: ${info.radioFrequencyKhz} kHz\nBandwidth: ${info.radioBandwidthHz} Hz\nSpreading factor: ${info.radioSpreadingFactor}\nCoding rate code: ${info.radioCodingRate}\nAdvert type: ${info.advertType}\nMax contacts: ${info.maxContacts} · Max channels: ${info.maxChannels}\nRepeat enabled: ${info.repeatEnabled ?? 'Unavailable'}\nPath hash mode: ${info.pathHashMode ?? 'Unavailable'}',
              ),
            ],
          ],
        ),
      );
    },
  );
}

class _BleControls extends StatelessWidget {
  const _BleControls({required this.model});
  final DeviceModel model;

  @override
  Widget build(BuildContext context) {
    final scan = model.bleSnapshot;
    if (scan == null) {
      return const Text('Bluetooth discovery is unavailable in this app.');
    }
    final selectedId = model.selectedBleCandidate;
    final selected = scan.candidates
        .where((candidate) => identical(candidate.id, selectedId))
        .firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          children: [
            _deviceButton('Scan', model.canScanBle ? model.scanBle : null),
            _deviceButton(
              'Stop scan',
              model.canStopBleScan ? model.stopBleScan : null,
            ),
          ],
        ),
        Semantics(liveRegion: true, child: Text(_scanStatus(scan))),
        if (model.actionFailure case final failure?)
          Text(_scanAdmissionFailure(failure)),
        if (scan.full)
          const Text(
            'The list has reached ${BleDiscoveryOwner.candidateLimit} devices. Devices already listed can still update.',
          ),
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Selected Bluetooth device: ${selected?.name ?? 'None'}'),
            if (selected != null)
              _deviceButton(
                'Clear selection',
                model.canSelectBle ? model.clearBleSelection : null,
              ),
          ],
        ),
        if (scan.candidates.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 192),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              primary: false,
              shrinkWrap: true,
              itemCount: scan.candidates.length,
              itemBuilder: (context, index) {
                final candidate = scan.candidates[index];
                final chosen = identical(candidate.id, selectedId);
                final signal = candidate.rssi;
                return _deviceButton(
                  '${chosen ? 'Selected · ' : ''}${candidate.name}${signal == null ? '' : ' · $signal dBm'}',
                  model.canSelectBle
                      ? () => model.selectBle(candidate.id)
                      : null,
                  key: ObjectKey(candidate.id),
                  selected: chosen,
                  style: TextButton.styleFrom(
                    alignment: AlignmentDirectional.centerStart,
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

// Export the same caption and availability on macOS even when a button cannot
// be focused or invoked.
Widget _deviceButton(
  String label,
  VoidCallback? onPressed, {
  Key? key,
  bool filled = false,
  bool? selected,
  ButtonStyle? style,
}) {
  final caption = Text(label);
  return Semantics(
    key: key,
    label: label,
    enabled: onPressed != null,
    button: true,
    selected: selected,
    onTap: onPressed,
    excludeSemantics: true,
    child: filled
        ? FilledButton(onPressed: onPressed, child: caption)
        : TextButton(onPressed: onPressed, style: style, child: caption),
  );
}

String _scanStatus(BleDiscoverySnapshot scan) => switch (scan.phase) {
  BleDiscoveryPhase.inactive =>
    'Bluetooth scanning starts only when you choose Scan.',
  BleDiscoveryPhase.preparing => 'Waiting to start the Bluetooth scan…',
  BleDiscoveryPhase.waitingForAdapter =>
    'Waiting for Bluetooth. Allow access in macOS if prompted.',
  BleDiscoveryPhase.scanning => 'Scanning for Companion devices…',
  BleDiscoveryPhase.stopping =>
    'Stopping the Bluetooth scan and waiting for discovery to close…',
  BleDiscoveryPhase.frozen =>
    scan.candidates.isEmpty
        ? 'No Companion devices found. Choose Scan to try again.'
        : 'Scan complete. Select a Bluetooth device to check.',
  BleDiscoveryPhase.failed => _scanFailure(scan.failure),
  BleDiscoveryPhase.releaseUnconfirmed => 'Bluetooth scan release is unconfirmed. Device controls are unavailable while Meshchan waits for release.',
};

String _scanFailure(BleDiscoveryFailure? failure) => switch (failure) {
  BleDiscoveryFailure.bluetoothOff =>
    'Bluetooth is off. Turn it on in macOS, then choose Scan.',
  BleDiscoveryFailure.authorizationDenied => 'Bluetooth access was denied. Check Meshchan’s Bluetooth permission in macOS System Settings, then choose Scan.',
  BleDiscoveryFailure.authorizationRestricted =>
    'macOS restricts Bluetooth access. Check this Mac’s Bluetooth permissions.',
  BleDiscoveryFailure.unsupported || BleDiscoveryFailure.backendUnavailable =>
    'Bluetooth is unavailable on this Mac.',
  BleDiscoveryFailure.adapterReset => 'Bluetooth reset during discovery. Choose Scan when Bluetooth is available.',
  BleDiscoveryFailure.mappingLost => 'The device list is no longer valid. Choose Scan and select a device again.',
  BleDiscoveryFailure.releaseUnconfirmed =>
    'Bluetooth scan release is unconfirmed.',
  BleDiscoveryFailure.backendFault ||
  null => 'Bluetooth discovery failed. Choose Scan to try again.',
};

String _scanAdmissionFailure(RuntimeFault failure) => switch (failure.host) {
  CoordinationFault.requestUnknown => 'The Bluetooth scan reservation timed out. Try again when Scan is available.',
  CoordinationFault.deviceBusy =>
    'The device is busy. Wait for release, then choose Scan.',
  _ => 'The Bluetooth scan could not start.',
};

class _CheckRequest extends StatelessWidget {
  const _CheckRequest({required this.model});
  final DeviceModel model;

  @override
  Widget build(BuildContext context) {
    final attempt = model.checkAttempt;
    final failure = model.checkRequestFailure;
    final canceled = model.cancelRequested != null;
    final admission = model.starting
        ? 'Check requested. Waiting for admission…'
        : 'Check accepted. Waiting for device status…';
    final time = failure == null
        ? model.checkRequestedAt
        : model.checkRequestResolvedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (failure != null || (attempt == null && model.handle != null))
          Semantics(
            liveRegion: true,
            child: Text(
              failure == null ? admission : _checkAdmissionFailure(failure),
            ),
          ),
        if ((failure != null || attempt == null) && time != null)
          Text(
            '${failure == null ? 'Requested' : 'Request status observed'}: ${_localTime(time)}',
          ),
        if (attempt == null &&
            failure?.host == CoordinationFault.requestUnknown &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Device resource release is unconfirmed.'),
        if (attempt == null &&
            (failure?.host == CoordinationFault.bleAdmissionTimeout ||
                failure?.host == CoordinationFault.startCanceled) &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Waiting for Check preparation to release its resources.'),
        if (attempt?.cancelApplied == true)
          const Text('The Check received the cancellation request.')
        else if (canceled)
          Text(
            attempt?.settled == true || failure != null
                ? 'Cancel was requested.'
                : 'Cancel requested. Waiting for the Check to respond…',
          ),
        if (model.cancelFailure != null)
          const Text('Meshchan could not confirm that Cancel was received.'),
      ],
    );
  }
}

String _checkAdmissionFailure(RuntimeFault failure) => switch (failure.host) {
  CoordinationFault.bleSelectionUnavailable => 'Check could not start because the Bluetooth selection expired. Select a device again, or scan for it.',
  CoordinationFault.commandPathUnverified => 'Check could not start because Meshchan could not verify the Companion command path.',
  CoordinationFault.bleAdmissionTimeout => 'Check could not start because preparation timed out. Try again when Check device is available.',
  CoordinationFault.startCanceled => 'Check was canceled before it started.',
  CoordinationFault.requestUnknown => 'The Check start acknowledgment is unknown. Meshchan will show device status as it becomes available.',
  CoordinationFault.deviceBusy =>
    'Check could not start because the device is busy.',
  _ => 'Check could not start (${failure.code}).',
};

class _BleCheckResult extends StatelessWidget {
  const _BleCheckResult({
    required this.attempt,
    required this.runtimeFault,
    required this.gate,
  });
  final DeviceCheckSnapshot attempt;
  final bool runtimeFault;
  final DeviceGateState gate;

  @override
  Widget build(BuildContext context) {
    final result = switch (attempt) {
      DeviceCheckSnapshot(failure: final failure?) => _bleCheckFailure(failure),
      DeviceCheckSnapshot(info: final DeviceInformation _) =>
        'Check succeeded. Device information received.',
      DeviceCheckSnapshot(cancelApplied: true, settled: true) =>
        'Check canceled.',
      _ => switch (attempt.state) {
        MeshCoreSessionState.idle => 'Check accepted. Preparing to connect…',
        MeshCoreSessionState.opening => 'Connecting over Bluetooth and preparing notifications. Respond to a macOS pairing prompt if one appears, or cancel the Check.',
        MeshCoreSessionState.initializing => 'Waiting for Companion responses…',
        MeshCoreSessionState.ready => 'Reading device information…',
        MeshCoreSessionState.closing => 'Waiting for the Check result…',
        MeshCoreSessionState.closed ||
        MeshCoreSessionState.failed => 'Waiting for the Check result…',
      },
    };
    final cleanup = switch (attempt.bleRelease) {
      BleBridgeReleaseFact.failed => 'Bluetooth release failed.',
      BleBridgeReleaseFact.unknown =>
        'Bluetooth release is unconfirmed. Close may still be in progress.',
      null when attempt.gateReleased => 'The Check’s device gate was released.',
      _ when attempt.gateReleased =>
        'Bluetooth, the Session, and the Check’s device gate were released.',
      _
          when attempt.sessionCleanup == DeviceCleanup.failed ||
              attempt.observerCleanup == DeviceCleanup.failed ||
              runtimeFault ||
              gate == DeviceGateState.quarantined =>
        'Check resource release is unconfirmed.',
      BleBridgeReleaseFact.released =>
        'Bluetooth was released. Waiting for the Check’s remaining cleanup.',
      _
          when attempt.state == MeshCoreSessionState.closing ||
              attempt.resultObservedAt != null =>
        'Releasing Check resources…',
      _ => 'The Check holds the device gate.',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        const Text('Latest Check result'),
        Semantics(liveRegion: true, child: Text(result)),
        if (attempt.resultObservedAt case final observed?)
          Text('Observed: ${_localTime(observed)}'),
        const Text('Check cleanup'),
        Semantics(liveRegion: true, child: Text(cleanup)),
        if (attempt.cleanupFailure != null &&
            attempt.bleRelease != BleBridgeReleaseFact.unknown &&
            !attempt.gateReleased)
          const Text('The Session could not confirm close.'),
        if (attempt.observerFailure != null)
          const Text('The Check could not confirm observer cleanup.'),
      ],
    );
  }
}

String _bleCheckFailure(DeviceFailure failure) {
  final stage = switch (failure.bleStage) {
    BleBridgeStage.connect => 'while connecting',
    BleBridgeStage.discover => 'while discovering the Companion service',
    BleBridgeStage.subscribe => 'while enabling Companion notifications',
    BleBridgeStage.write => 'while writing a Companion command',
    BleBridgeStage.receive => 'while receiving a Companion response',
    null => null,
  };
  final phase = stage == null ? '' : ' $stage';
  return switch (failure.kind) {
    'canceled' => 'Check canceled.',
    'commandPathUnverified' =>
      'Meshchan could no longer verify the Companion command path.',
    'requestTimeout' =>
      'Check timed out waiting for a Companion response (${_failure(failure)}).',
    'initializationTimeout' =>
      'Check reached the initialization deadline$phase (${_failure(failure)}).',
    'protocol' => 'The Companion response was invalid (${_failure(failure)}).',
    'deviceRejected' =>
      'The Companion rejected an initialization command (${_failure(failure)}).',
    _ => switch (failure.bleFailure) {
      BleBridgeFailure.incompatibleGatt => 'The device is missing a compatible Companion service or characteristic.',
      BleBridgeFailure.authentication =>
        'Bluetooth authentication failed$phase. Check pairing in macOS.',
      BleBridgeFailure.authorization =>
        'Bluetooth access was denied$phase. Check Meshchan’s Bluetooth permission in macOS.',
      BleBridgeFailure.stale => 'The Bluetooth selection expired. Select a device again, or scan for it.',
      BleBridgeFailure.evidenceExpired => 'The Companion command-path verification expired before the Check could finish.',
      BleBridgeFailure.unavailable =>
        'Bluetooth became unavailable$phase. Check Bluetooth in macOS.',
      BleBridgeFailure.disconnected =>
        'The Bluetooth device disconnected unexpectedly$phase.',
      BleBridgeFailure.capacity =>
        'Bluetooth could not carry the full Companion frame$phase.',
      BleBridgeFailure.protocol =>
        'Bluetooth delivered invalid Companion data$phase.',
      BleBridgeFailure.io ||
      BleBridgeFailure.closed => 'Bluetooth failed$phase.',
      _ when failure.kind == 'disconnected' =>
        'The Bluetooth device disconnected unexpectedly.',
      _ => 'Bluetooth Check failed (${_failure(failure)}).',
    },
  };
}

String _localTime(DateTime time) {
  final local = time.toLocal();
  final date = local.toIso8601String().replaceFirst('T', ' ');
  return '$date ${local.timeZoneName} (local time)';
}

Widget _field(
  TextEditingController controller,
  String label, {
  bool endpoint = false,
  String? error,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 4),
  child: TextField(
    controller: controller,
    // EditableText removes pasted LF in single-line fields. Keep it so
    // target validation can reject the original endpoint input.
    minLines: 1,
    maxLines: endpoint ? 2 : 1,
    textInputAction: endpoint ? TextInputAction.done : null,
    autocorrect: !endpoint,
    enableSuggestions: !endpoint,
    // Keep marked text live until the action's composition guard.
    onTapOutside: (_) {},
    decoration: InputDecoration(
      labelText: label,
      errorText: error,
      errorMaxLines: 2,
      border: const OutlineInputBorder(),
    ),
  ),
);

String _target(ConnectionTarget target) => switch (target) {
  UsbSerialTarget(:final portPath) => portPath,
  TcpTarget(:final host, :final port) =>
    'TCP ${host.contains(':') ? '[$host]' : host}:$port',
  BleTarget() => 'BLE',
};

String _source(ConnectionTarget target) => target is UsbSerialTarget
    ? 'Source port: ${target.portPath}'
    : 'Source target: ${_target(target)}';

String _failure(DeviceFailure f) =>
    '${f.kind}${f.stage == null ? '' : ' · ${f.stage}'}${f.commandOpcode == null ? '' : ' · command ${f.commandOpcode}'}${f.expectedResponseOpcode == null ? '' : ' · expected ${f.expectedResponseOpcode}'}${f.deviceErrorCode == null ? '' : ' · device error ${f.deviceErrorCode} ${f.deviceErrorName ?? ''}'}';
