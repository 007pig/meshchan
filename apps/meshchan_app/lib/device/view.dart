import 'package:material_ui/material_ui.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, ConnectionTarget, TcpTarget, UsbSerialTarget;

import '../widgets/selectable_label.dart';

import '../profiles/choice.dart';
import '../runtime/protocol.dart';
import 'model.dart';

class DeviceView extends StatelessWidget {
  const DeviceView({super.key, required this.model});
  final DeviceModel model;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final attempt = model.snapshot.deviceCheck;
      final info = model.snapshot.lastDeviceInfo;
      final unknown = model.snapshot.phase == RuntimePhase.fault;
      final released = !unknown && (attempt == null || attempt.released);
      final tcp = model.mode == DeviceConnectionMode.tcp;
      final connection = GuardedChoice<DeviceConnectionMode>(
        label: switch (model.mode) {
          DeviceConnectionMode.usb => 'Connection: USB',
          DeviceConnectionMode.tcp => 'Connection: TCP',
          DeviceConnectionMode.ble => 'Connection: BLE',
        },
        choices: const [
          (value: DeviceConnectionMode.usb, label: 'USB'),
          (value: DeviceConnectionMode.tcp, label: 'TCP'),
        ],
        allowOpen: model.allowAction,
        enabled: model.canAccess,
        onSelected: model.selectMode,
      );
      if (model.mode == DeviceConnectionMode.ble) return connection;
      final input = tcp ? model.tcpInput : null;
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              unknown
                  ? 'Runtime fault — retained device cleanup facts below'
                  : model.snapshot.gate == DeviceGateState.occupied &&
                        model.snapshot.operation?.done == false
                  ? 'Device is in use by the current diagnostic; release is pending.'
                  : model.snapshot.gate != DeviceGateState.free
                  ? 'Device resource release is unconfirmed.'
                  : released
                  ? 'Not connected'
                  : 'Check ${attempt!.id}: ${attempt.state.name}',
            ),
            connection,
            const Text(
              'Check briefly connects to the selected target, initializes it, and closes the connection. No wireless test is performed.',
            ),
            if (tcp) ...[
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
                FilledButton(
                  onPressed:
                      model.canAccess &&
                          (tcp ? input!.target : model.selectedTarget) !=
                              null &&
                          model.options != null
                      ? model.check
                      : null,
                  child: const Text('Check device'),
                ),
                TextButton(
                  onPressed:
                      model.starting || (attempt != null && !attempt.settled)
                      ? model.cancel
                      : null,
                  child: const Text('Cancel check'),
                ),
              ],
            ),
            if (model.starting && attempt?.id != model.handle?.id)
              const Text('Start requested; awaiting admission.'),
            if (model.cancelRequested != null)
              Text(
                'Cancel requested for check ${model.cancelRequested}. Native calls may delay application of this request.',
              ),
            if (model.actionFailure case final failure?)
              Text('Request failed: ${failure.code}'),
            if (attempt != null) ...[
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
              const Text(
                'Last successful information — historical, not a live connection',
              ),
              SelectableLabel(
                '${_source(info.target)}\nObserved: ${info.observedAt.toLocal().toIso8601String()} ${info.observedAt.toLocal().timeZoneName} (local time)\nName: ${info.nodeName}\nModel: ${info.hardwareModel}\nFirmware: ${info.firmwareVersion}\nBuild date: ${info.firmwareBuildDate}\nReported protocol code: ${info.protocolVersion}\nInitialization app target: ${info.appTargetVersion}\nTX power: ${info.txPowerDbm} dBm · Maximum: ${info.maxTxPowerDbm} dBm\nFrequency: ${info.radioFrequencyKhz} kHz\nBandwidth: ${info.radioBandwidthHz} Hz\nSpreading factor: ${info.radioSpreadingFactor}\nCoding rate code: ${info.radioCodingRate}\nAdvert type: ${info.advertType}\nMax contacts: ${info.maxContacts} · Max channels: ${info.maxChannels}\nRepeat enabled: ${info.repeatEnabled ?? 'Unavailable'}\nPath hash mode: ${info.pathHashMode ?? 'Unavailable'}',
              ),
            ],
          ],
        ),
      );
    },
  );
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
  BleTarget() => 'Unavailable',
};

String _source(ConnectionTarget target) => target is UsbSerialTarget
    ? 'Source port: ${target.portPath}'
    : 'Source target: ${_target(target)}';

String _failure(DeviceFailure f) =>
    '${f.kind}${f.stage == null ? '' : ' · ${f.stage}'}${f.commandOpcode == null ? '' : ' · command ${f.commandOpcode}'}${f.expectedResponseOpcode == null ? '' : ' · expected ${f.expectedResponseOpcode}'}${f.deviceErrorCode == null ? '' : ' · device error ${f.deviceErrorCode} ${f.deviceErrorName ?? ''}'}';
