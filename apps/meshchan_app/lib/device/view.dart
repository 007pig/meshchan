import 'package:material_ui/material_ui.dart';
import 'package:meshchan_core/meshchan_core.dart'
    show BleConnectionContent, TcpConnectionContent, UsbConnectionContent;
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
import '../runtime/controller.dart';
import '../runtime/protocol.dart';
import '../widgets/selectable_label.dart';
import 'model.dart';
import 'saved_connections.dart';
import 'switch_view.dart';

class DeviceView extends StatefulWidget {
  const DeviceView({super.key, required this.model});
  final DeviceModel model;

  @override
  State<DeviceView> createState() => _DeviceViewState();
}

class _DeviceViewState extends State<DeviceView> {
  DeviceModel get model => widget.model;
  final _management = GlobalKey();
  final _targetSection = GlobalKey();

  void _show(GlobalKey section) {
    if (!mounted || !model.allowAction()) return;
    if (section.currentContext case final context?) {
      Scrollable.ensureVisible(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      // A refused request has no child. Keep the last actual Check visible.
      final attempt =
          model.checkAttempt ??
          (model.checkRequestFailure == null
              ? null
              : model.snapshot.deviceCheck);
      final owner = model;
      final identity = model.checkIdentity;
      final selection = model.selectionIdentity;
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
        enabled: model.canChooseTarget,
        onSelected: model.selectMode,
      );
      final session = model.connections;
      final row = session?.candidate;
      final usbList = model.listGeneration;
      final target = model.selectedTarget;
      final selectedPort = target is UsbSerialTarget ? target.portPath : null;
      final loading = session?.phase == ConnectionPhase.loading;
      final input = tcp && row == null ? model.tcpInput : null;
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
            else if (model.snapshot.gate == DeviceGateState.occupied)
              const Text(
                'Device busy. Wait for release before starting another operation.',
              )
            else if (!ble && attempt?.target is! BleTarget)
              Text(
                model.snapshot.gate != DeviceGateState.free
                    ? 'Device resource release is unconfirmed.'
                    : released
                    ? 'Not connected'
                    : 'Check ${attempt!.id}: ${attempt.state.name}',
              ),
            Wrap(
              key: _targetSection,
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                connection,
                if (session != null) ...[
                  if (session.phase != ConnectionPhase.manual)
                    _deviceButton(
                      'Use manual input',
                      model.canChooseTarget && model.allowAction()
                          ? () => model.useManual(model.mode)
                          : null,
                      key: const ValueKey('use-manual'),
                    ),
                  TextButton(
                    onPressed: () => _show(_management),
                    child: const Text('Manage connections'),
                  ),
                ],
              ],
            ),
            if (session != null) _Selection(model: model),
            if (!model.supportsBleDiscovery)
              const Text('Bluetooth discovery is unavailable in this app.'),
            const Text(
              'Check briefly connects to the selected target, initializes it, and closes the connection. No wireless test is performed.',
            ),
            if (!loading && ble && model.supportsBleDiscovery)
              _BleControls(model: model)
            else if (!loading && tcp && input != null) ...[
              _field(
                model.host,
                'Host',
                endpoint: true,
                error: input.hostError,
              ),
              _field(
                model.port,
                'Port',
                endpoint: true,
                error: input.portError,
              ),
              if (model.tcpReviewRequired &&
                  session?.phase == ConnectionPhase.manual)
                TextButton(
                  onPressed:
                      model.canChooseTarget &&
                          !model.composing &&
                          input.target != null
                      ? model.confirmManualTcp
                      : null,
                  child: const Text('Use reviewed TCP address'),
                ),
              if (target != null)
                SelectableLabel('Selected target: ${_target(target)}'),
            ] else if (!loading && !ble && !tcp) ...[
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
                    onPressed: model.canDiscover ? model.refresh : null,
                    child: Text(model.refreshing ? 'Refreshing…' : 'Refresh'),
                  ),
                  if (row == null)
                    GuardedChoice<String>(
                      label: selectedPort ?? 'Select a port',
                      choices: [
                        for (final p in model.ports)
                          (value: p.path, label: p.path),
                      ],
                      allowOpen: model.allowAction,
                      onSelected: (path) =>
                          model.select(path, generation: usbList),
                      enabled:
                          model.ports.isNotEmpty &&
                          !model.stale &&
                          model.canAccess,
                    ),
                ],
              ),
              SelectableLabel('Selected port: ${selectedPort ?? 'None'}'),
              if (row?.content case UsbConnectionContent(:final portPath))
                if (model.listed && !model.stale && target == null)
                  if (model.ports.any((p) => p.path == portPath))
                    _deviceButton(
                      'Use port: $portPath',
                      model.canConfirm
                          ? () => model.confirm(row!, usbList: usbList)
                          : null,
                      key: const ValueKey('confirm-usb'),
                    )
                  else ...[
                    Text(
                      model.ports.any((p) => model.validPortPath(p.path))
                          ? 'Saved path missing. Refresh again or choose a temporary port.'
                          : 'Saved path missing. Try Refresh again.',
                    ),
                    for (final path in model.ports.map((p) => p.path).toSet())
                      if (model.validPortPath(path))
                        _deviceButton(
                          'Use temporarily: $path',
                          model.canConfirm
                              ? () =>
                                    model.useTemporaryPort(row!, path, usbList)
                              : null,
                          key: ValueKey('manual-usb-$path'),
                        ),
                  ],
              if (model.stale)
                const Text(
                  'Previous metadata is stale. Refresh successfully before checking.',
                ),
              if (model.refreshFailure != null)
                Text(
                  'Metadata refresh failed: ${model.refreshFailure!.kind}. Try Refresh again.',
                ),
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
            if (tcp)
              CheckboxListTile(
                key: const ValueKey('retry-temporary-dns'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'Retry temporary DNS failures for this check',
                ),
                subtitle: const Text(
                  'Up to two retries after 1 and 2 seconds, within the same initialization timeout. '
                  'The system connector cannot confirm temporary DNS failures, so it will not retry.',
                ),
                value: model.retryTemporaryDns,
                onChanged:
                    model.canAccess &&
                        model.allowAction() &&
                        target is TcpTarget
                    ? (value) {
                        if (mounted && identical(owner, model)) {
                          model.setRetryTemporaryDns(
                            value!,
                            expected: selection,
                          );
                        }
                      }
                    : null,
              ),
            Wrap(
              spacing: 12,
              children: [
                _deviceButton(
                  model.canCheckAgain ? 'Check again' : 'Check device',
                  model.canCheck
                      ? () {
                          if (mounted && identical(owner, model)) {
                            model.check(expected: identity);
                          }
                        }
                      : null,
                  filled: true,
                ),
                _deviceButton(
                  'Cancel check',
                  model.canCancelCheck ? model.cancel : null,
                ),
              ],
            ),
            TargetSwitch(model: model),
            if (model.snapshot.retry case final retry?
                when retry.id == attempt?.id)
              _RetryStatus(model: model, retry: retry, attempt: attempt!),
            if (model.restrictionMessage case final message?)
              Semantics(liveRegion: true, child: Text(message)),
            if (target == null && !loading && !ble && !tcp)
              Text(
                model.listed && !model.stale && model.ports.isNotEmpty
                    ? 'Select the exact USB path from this list.'
                    : 'Choose Refresh, then select the exact USB path.',
              ),
            if (tcp && row != null && target == null)
              const Text('Choose Use this configuration or Use manual input.'),
            if (model.actionFailure case final failure? when !ble)
              Text('Request failed: ${failure.code}'),
            _CheckRequest(model: model),
            if (model.selectionChanged)
              const Text('The last Check used a previous selection.'),
            if (attempt?.target is BleTarget)
              _BleCheckResult(
                attempt: attempt!,
                runtimeFault: unknown,
                gate: model.snapshot.gate,
                targetLabel: model.attemptBleLabel,
              )
            else if (attempt != null) ...[
              const Divider(),
              Text(
                model.checkAttempt == null
                    ? 'Previous Check'
                    : 'Active / last attempt',
              ),
              SelectableLabel(
                'Check ${attempt.id} · ${_target(attempt.target)}\nRequest ${attempt.options.requestSeconds} s · Initialization ${attempt.options.initializationSeconds} s · Startup ${attempt.options.startupMilliseconds} ms\nSession: ${attempt.state.name}\nCancel applied: ${attempt.cancelApplied}\nSession cleanup: ${attempt.sessionCleanup.name}\nHost observer cleanup: ${attempt.observerCleanup.name}',
              ),
              Semantics(
                liveRegion: true,
                child: Text(
                  _wiredResult(
                    attempt,
                    workerExited: model.snapshot.workerExited,
                  ),
                ),
              ),
              if (attempt.resultObservedAt case final observed?)
                Text('Result observed: ${_localTime(observed)}'),
              Text(_wiredCleanup(attempt, model.snapshot)),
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
                '${_source(info.target, bleLabel: model.lastBleInfoLabel)}\nObserved: ${_localTime(info.observedAt)}\nName: ${info.nodeName}\nModel: ${info.hardwareModel}\nFirmware: ${info.firmwareVersion}\nBuild date: ${info.firmwareBuildDate}\nReported protocol code: ${info.protocolVersion}\nInitialization app target: ${info.appTargetVersion}\nTX power: ${info.txPowerDbm} dBm · Maximum: ${info.maxTxPowerDbm} dBm\nFrequency: ${info.radioFrequencyKhz} kHz\nBandwidth: ${info.radioBandwidthHz} Hz\nSpreading factor: ${info.radioSpreadingFactor}\nCoding rate code: ${info.radioCodingRate}\nAdvert type: ${info.advertType}\nMax contacts: ${info.maxContacts} · Max channels: ${info.maxChannels}\nRepeat enabled: ${info.repeatEnabled ?? 'Unavailable'}\nPath hash mode: ${info.pathHashMode ?? 'Unavailable'}',
              ),
            ],
            if (session != null)
              SavedConnections(
                key: _management,
                model: model,
                onOpen: () => WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _show(_targetSection),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Selection extends StatelessWidget {
  const _Selection({required this.model});
  final DeviceModel model;

  @override
  Widget build(BuildContext context) {
    final session = model.connections!;
    final row = session.candidate;
    if (session.phase == ConnectionPhase.loading) {
      return const Text('Loading saved connection…');
    }
    if (session.phase == ConnectionPhase.unknown) {
      return const Text(
        'The outcome is unknown. Saved connections need verification.',
      );
    }
    if (model.snapshot.phase == RuntimePhase.fault) {
      return const Text('Connection selection is unavailable.');
    }
    if (row == null) {
      if (session.failure != null) {
        return const Text(
          'Could not load a saved connection. Open it again or use manual input.',
        );
      }
      if (session.phase == ConnectionPhase.invalidated) {
        return const Text(
          'No target selected. Choose a saved connection or use manual input.',
        );
      }
      return Text(
        model.selectedTarget == null
            ? 'Manual input'
            : 'Manual input · Selected for this session',
      );
    }
    final selected = model.selectedSource != null;
    final status = switch (session.phase) {
      ConnectionPhase.changing => 'Updating saved connection…',
      ConnectionPhase.confirming => 'Confirming selection…',
      ConnectionPhase.invalidated => 'Selection expired',
      _ => selected ? 'Selected for this session' : 'Pending confirmation',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(status, style: Theme.of(context).textTheme.titleMedium),
        ),
        SelectableLabel('Saved connection: ${row.content.name}'),
        if (session.failure != null)
          const Text(
            'The local update failed. Review the saved values and try again.',
          ),
        switch (row.content) {
          TcpConnectionContent(:final host, :final port) => SelectableLabel(
            'Host: $host\nPort: $port',
          ),
          UsbConnectionContent(:final portPath) => SelectableLabel(
            'Saved path: $portPath',
          ),
          BleConnectionContent(:final hint) => SelectableLabel(
            'Recognition hint: ${hint ?? 'None'}',
          ),
        },
        if (!selected && row.content is TcpConnectionContent)
          _deviceButton(
            'Use this configuration',
            model.canConfirm ? () => model.confirm(row) : null,
            key: const ValueKey('confirm-tcp'),
          ),
        if (!selected && row.content is UsbConnectionContent)
          const Text('Choose Refresh, then click the exact saved path.'),
      ],
    );
  }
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
    final row = model.connections?.candidate;
    final stale =
        scan.phase == BleDiscoveryPhase.frozen && !model.hasCurrentBleList;
    final version = model.bleChoiceVersion;
    VoidCallback guard(VoidCallback action) => () {
      if (model.bleChoiceVersion == version) action();
    };
    final candidates = stale ? const <BleCandidate>[] : scan.candidates;
    final selectedLabel = model.selectedBleLabel;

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
        Semantics(
          liveRegion: true,
          child: Text(
            stale
                ? 'Choose Scan for a fresh device list.'
                : _scanStatus(
                    scan,
                    prompt:
                        selectedId == null && (row == null || model.canConfirm),
                  ),
          ),
        ),
        if (model.actionFailure case final failure?)
          Text(_scanAdmissionFailure(failure)),
        if (selectedLabel != null)
          const Text(
            'A scan identifies a device. Scanning again cannot verify the Companion command path.',
          ),
        if (!stale && scan.full)
          const Text(
            'The list has reached ${BleDiscoveryOwner.candidateLimit} devices. Devices already listed can still update.',
          ),
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Selected Bluetooth device: ${selectedLabel ?? 'None'}'),
            if (selectedLabel != null)
              _deviceButton(
                'Clear selection',
                model.canSelectBle ? guard(model.clearBleSelection) : null,
              ),
          ],
        ),
        if (candidates.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 192),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              primary: false,
              shrinkWrap: true,
              itemCount: candidates.length,
              itemBuilder: (context, index) {
                final candidate = candidates[index];
                final chosen = identical(candidate.id, selectedId);
                final signal = candidate.rssi;
                return _deviceButton(
                  '${chosen ? 'Selected · ' : ''}${bleCandidateLabel(candidate, index)}${signal == null ? '' : ' · $signal dBm'}',
                  !model.canSelectBle
                      ? null
                      : row == null
                      ? guard(() => model.selectBle(candidate.id))
                      : model.canConfirm && !chosen
                      ? guard(() => model.confirm(row, bleRow: candidate.id))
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
  final button = filled
      ? FilledButton(onPressed: onPressed, child: caption)
      : TextButton(onPressed: onPressed, style: style, child: caption);
  if (onPressed != null) {
    if (selected == null) return KeyedSubtree(key: key, child: button);
    return MergeSemantics(
      key: key,
      child: Semantics(selected: selected, child: button),
    );
  }
  return Semantics(
    key: key,
    label: label,
    enabled: false,
    button: true,
    selected: selected,
    excludeSemantics: true,
    child: button,
  );
}

String _scanStatus(BleDiscoverySnapshot scan, {required bool prompt}) =>
    switch (scan.phase) {
      BleDiscoveryPhase.inactive =>
        'Bluetooth scanning starts only when you choose Scan.',
      BleDiscoveryPhase.preparing => 'Waiting to start the Bluetooth scan…',
      BleDiscoveryPhase.waitingForAdapter =>
        'Waiting for Bluetooth. Allow access in macOS if prompted.',
      BleDiscoveryPhase.scanning => 'Scanning for Companion devices…',
      BleDiscoveryPhase.stopping =>
        'Stopping the Bluetooth scan and waiting for discovery to close…',
      BleDiscoveryPhase.frozen when scan.candidates.isEmpty =>
        'No Companion devices found. Choose Scan to try again.',
      BleDiscoveryPhase.frozen =>
        prompt ? 'Scan complete. Select a Bluetooth device.' : 'Scan complete.',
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

String _wiredResult(DeviceCheckSnapshot attempt, {required bool workerExited}) {
  final failure = attempt.failure;
  if (failure != null) {
    if (failure.temporaryLookupFailure && attempt.submissions == 0) {
      return 'Host lookup failed. No command was sent.';
    }
    if (failure.kind == 'requestTimeout' && failure.stage == 'initializing') {
      // USB can receive the primary reply before its completion query finishes.
      final step = switch (failure.commandOpcode) {
        0x16 => ' during the device query step',
        0x01 => ' during the app start step',
        _ => '',
      };
      return 'Initialization timed out$step. The command may still complete.';
    }
    final phase = switch (failure.stage) {
      'opening' => 'Opening connection',
      'initializing' => 'Initialization',
      _ => 'Check',
    };
    return '$phase: ${_failure(failure)}';
  }
  if (attempt.info != null) return 'Check succeeded.';
  if (attempt.cancelApplied) return 'Check cancellation requested.';
  return attempt.settled || workerExited
      ? 'Check result unknown.'
      : 'Waiting for the Check result…';
}

bool _wiredCleanupConfirmed(
  DeviceCheckSnapshot attempt,
  RuntimeSnapshot snapshot,
) => attempt.gateReleased && attempt.released && snapshot.checkCleanup == null;

String _wiredCleanup(DeviceCheckSnapshot attempt, RuntimeSnapshot snapshot) {
  if (snapshot.checkCleanup == DeviceRestriction.quarantined ||
      attempt.sessionCleanup == DeviceCleanup.failed ||
      attempt.observerCleanup == DeviceCleanup.failed ||
      !attempt.gateReleased && snapshot.phase == RuntimePhase.fault) {
    return 'Local cleanup is unconfirmed.';
  }
  if (_wiredCleanupConfirmed(attempt, snapshot)) {
    return 'Local cleanup finished.';
  }
  return attempt.resultObservedAt == null
      ? 'Local cleanup has not finished.'
      : 'Check finished. Waiting for cleanup.';
}

class _RetryStatus extends StatelessWidget {
  const _RetryStatus({
    required this.model,
    required this.retry,
    required this.attempt,
  });
  final DeviceModel model;
  final CheckRetryStatus retry;
  final DeviceCheckSnapshot attempt;

  String get status {
    final label = 'Attempt ${retry.child} of 3';
    if (retry.active && model.snapshot.phase == RuntimePhase.fault) {
      return '$label. Retry status unknown. Device access is blocked.';
    }
    if (retry.active && model.cancelRequested == retry.id) {
      return '$label. Canceling the check…';
    }
    if (retry.waiting case final delay? when retry.active) {
      final wait = delay.inSeconds == 1 ? '1 second' : '2 seconds';
      return '$label failed during host lookup. Retrying in $wait.';
    }
    return switch (retry.end) {
      RetryEnd.success => '$label succeeded.',
      RetryEnd.canceled => '$label. Check canceled.',
      RetryEnd.revoked => '$label. Retry permission withdrawn.',
      RetryEnd.exhausted => '$label failed. No retries left.',
      RetryEnd.budget => '$label. Not enough initialization time remaining.',
      RetryEnd.failed =>
        '$label failed. This failure cannot be retried automatically.',
      RetryEnd.cleanup when _wiredCleanupConfirmed(attempt, model.snapshot) =>
        '$label. Cleanup confirmed later. No retry.',
      RetryEnd.cleanup => '$label. Cleanup unconfirmed. No retry.',
      RetryEnd.access =>
        '$label. Device access could not be verified. No retry.',
      null when attempt.resultObservedAt == null => '$label in progress…',
      null when !attempt.gateReleased => '$label. Waiting for cleanup…',
      null => '$label. Checking retry eligibility…',
    };
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(liveRegion: true, child: Text(status)),
      for (final previous in retry.results)
        if (previous.child < retry.child)
          Text(
            'Attempt ${previous.child} of 3 failed during host lookup'
            '${previous.observedAt == null ? '' : ' at ${_localTime(previous.observedAt!)}'}. '
            '${previous.released ? 'Local cleanup finished.' : 'Cleanup unconfirmed.'}',
          ),
    ],
  );
}

class _CheckRequest extends StatelessWidget {
  const _CheckRequest({required this.model});
  final DeviceModel model;

  @override
  Widget build(BuildContext context) {
    final attempt = model.checkAttempt;
    final targetLabel = model.checkBleLabel;
    final failure = model.checkRequestFailure;
    final canceled = model.cancelRequested != null;
    final showRequestStatus =
        attempt == null || (attempt.target is! BleTarget && failure != null);
    final admission = model.snapshot.workerExited
        ? 'Check result unknown.'
        : model.starting
        ? 'Check requested. Waiting for admission…'
        : 'Check accepted. Waiting for device status…';
    final time = failure == null
        ? model.checkRequestedAt
        : model.checkRequestResolvedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (attempt == null && targetLabel != null)
          Text('Check target: $targetLabel'),
        if (showRequestStatus && (failure != null || model.handle != null))
          Semantics(
            liveRegion: true,
            child: Text(
              failure == null
                  ? admission
                  : _checkAdmissionFailure(
                      failure,
                      workerExited: model.snapshot.workerExited,
                    ),
            ),
          ),
        if (showRequestStatus && time != null)
          Text(
            '${failure == null ? 'Requested' : 'Request status observed'}: ${_localTime(time)}',
          ),
        if (attempt == null &&
            (failure?.host == CoordinationFault.requestUnknown ||
                failure?.host == CoordinationFault.bleAdmissionInterrupted) &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Device resource release is unconfirmed.'),
        if (attempt == null &&
            (failure?.host == CoordinationFault.bleAdmissionTimeout ||
                failure?.host == CoordinationFault.startCanceled) &&
            model.snapshot.gate != DeviceGateState.free)
          const Text('Waiting for Check preparation to release its resources.'),
        if (attempt?.cancellation == DeviceCheckCancellation.requested &&
            attempt?.id == model.cancelRequested)
          const Text('The Check received the cancellation request.')
        else if (model.cancelFailure != null)
          const Text('Meshchan could not confirm that Cancel was received.')
        else if (canceled)
          Text(
            attempt?.settled == true ||
                    failure != null ||
                    model.snapshot.phase == RuntimePhase.fault
                ? 'Cancel was requested.'
                : 'Cancel requested. Waiting for the Check to respond…',
          ),
      ],
    );
  }
}

String _checkAdmissionFailure(
  RuntimeFault failure, {
  required bool workerExited,
}) => switch (failure.host) {
  CoordinationFault.bleSelectionUnavailable => 'Check could not start because the Bluetooth selection expired. Select a device again, or scan for it.',
  CoordinationFault.commandPathUnverified => 'Check could not start because Meshchan could not verify the Companion command path.',
  CoordinationFault.bleAdmissionTimeout => 'Check could not start because preparation timed out. Try again when Check device is available.',
  CoordinationFault.bleAdmissionInterrupted =>
    'Check could not start because Bluetooth preparation was interrupted.',
  CoordinationFault.checkDispatchTimeout => 'Check could not start because the request timed out before it could be sent.',
  CoordinationFault.startCanceled => 'Check was canceled before it started.',
  CoordinationFault.requestUnknown =>
    workerExited ? 'The Check start acknowledgment is unknown.' : 'The Check start acknowledgment is unknown. Meshchan will show device status as it becomes available.',
  CoordinationFault.deviceBusy =>
    'Check did not start. Device resources are unavailable.',
  _ => 'Check could not start (${failure.code}).',
};

class _BleCheckResult extends StatelessWidget {
  const _BleCheckResult({
    required this.attempt,
    required this.runtimeFault,
    required this.gate,
    required this.targetLabel,
  });
  final DeviceCheckSnapshot attempt;
  final bool runtimeFault;
  final DeviceGateState gate;
  final String? targetLabel;

  @override
  Widget build(BuildContext context) {
    final bridgeRetired =
        attempt.failure?.bleFailure == BleBridgeFailure.bridgeRetired;
    final stoppedByFault =
        attempt.cancellation == DeviceCheckCancellation.fault;
    final result = switch (attempt) {
      DeviceCheckSnapshot(failure: final failure?)
          when !bridgeRetired &&
              !(stoppedByFault && failure.kind == 'canceled') =>
        _bleCheckFailure(failure),
      DeviceCheckSnapshot(info: final DeviceInformation _) =>
        'Check succeeded. Device information received.',
      _ when bridgeRetired || stoppedByFault => null,
      DeviceCheckSnapshot(cancelApplied: true, settled: true) =>
        'Check canceled.',
      _ when runtimeFault => null,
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
        if (targetLabel case final label?) Text('Check target: $label'),
        Semantics(
          liveRegion: true,
          child: Text(result ?? 'The Check result is unknown.'),
        ),
        if (result != null)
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
  final disconnectPhase = switch ((stage, failure.stage)) {
    (null, 'opening') => ' while opening the Bluetooth connection',
    (null, 'initializing') => ' during Companion initialization',
    _ => phase,
  };
  return switch (failure.kind) {
    'canceled' => 'Check canceled.',
    'commandPathUnverified' =>
      'Meshchan could no longer verify the Companion command path.',
    'requestTimeout' =>
      'Check reached the Companion request deadline (${_failure(failure)}).',
    'initializationTimeout' =>
      'Check reached the initialization deadline$phase (${_failure(failure)}).',
    'protocol' => 'The Companion response was invalid (${_failure(failure)}).',
    'deviceRejected' =>
      'The Companion rejected an initialization command (${_failure(failure)}).',
    _ => switch (failure.bleFailure) {
      BleBridgeFailure.incompatibleGatt => 'The device is missing a compatible Companion service or characteristic.',
      BleBridgeFailure.authentication =>
        'Bluetooth authentication failed$phase. Check pairing in macOS.',
      BleBridgeFailure.peerAuthorization =>
        'The Bluetooth device denied access$phase.',
      BleBridgeFailure.authorization =>
        'Bluetooth access was denied$phase. Check Meshchan’s Bluetooth permission in macOS.',
      BleBridgeFailure.stale => 'The Bluetooth selection expired. Select a device again, or scan for it.',
      BleBridgeFailure.evidenceExpired => 'The Companion command-path verification expired before the Check could finish.',
      BleBridgeFailure.unavailable =>
        'Bluetooth became unavailable$phase. Check Bluetooth in macOS.',
      BleBridgeFailure.disconnected =>
        'The Bluetooth device disconnected unexpectedly$disconnectPhase.'
            '${failure.bleAuthenticationFailed ? ' Bluetooth authentication failed. Check pairing in macOS.' : ''}',
      BleBridgeFailure.subscriptionLost =>
        'The Bluetooth device stopped sending Companion notifications.',
      BleBridgeFailure.capacity
          when failure.bleStage == BleBridgeStage.receive =>
        'Bluetooth received a Companion notification with an invalid frame length.',
      BleBridgeFailure.capacity =>
        'Bluetooth could not send the full Companion frame$phase.',
      BleBridgeFailure.receiveOverflow => 'The Bluetooth receive queue filled before Meshchan could process the notifications.',
      BleBridgeFailure.protocol =>
        'Bluetooth delivered invalid Companion data$phase.',
      BleBridgeFailure.io ||
      BleBridgeFailure.closed => 'Bluetooth failed$phase.',
      _ when failure.kind == 'disconnected' =>
        'The Bluetooth device disconnected unexpectedly$disconnectPhase.',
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

String _source(ConnectionTarget target, {String? bleLabel}) => switch (target) {
  UsbSerialTarget() => 'Source port: ${target.portPath}',
  BleTarget() when bleLabel != null => 'Source target: BLE $bleLabel',
  _ => 'Source target: ${_target(target)}',
};

String _failure(DeviceFailure f) =>
    '${f.kind}${f.stage == null ? '' : ' · ${f.stage}'}${f.commandOpcode == null ? '' : ' · command ${f.commandOpcode}'}${f.expectedResponseOpcode == null ? '' : ' · expected ${f.expectedResponseOpcode}'}${f.deviceErrorCode == null ? '' : ' · device error ${f.deviceErrorCode} ${f.deviceErrorName ?? ''}'}';
