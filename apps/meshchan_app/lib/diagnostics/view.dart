import 'package:material_ui/material_ui.dart';

import '../widgets/selectable_label.dart';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show BleTarget, CompanionTransportKind, TcpTarget, UsbSerialTarget;

import '../ble/ble_discovery.dart';
import '../device/activity.dart';
import '../device/model.dart';
import '../device/switch_view.dart';
import '../profiles/choice.dart';
import '../profiles/editor.dart';
import '../profiles/parameter_form.dart';
import '../profiles/preview.dart';
import '../runtime/controller.dart';
import '../runtime/protocol.dart';
import 'model.dart';
import 'outcomes.dart';

class DiagnosticsView extends StatefulWidget {
  const DiagnosticsView({
    super.key,
    required this.model,
    required this.profiles,
    required this.chooseDevice,
  });
  final DiagnosticsModel model;
  final ProfilesEditor profiles;
  final VoidCallback chooseDevice;

  @override
  State<DiagnosticsView> createState() => _DiagnosticsViewState();
}

class _DiagnosticsViewState extends State<DiagnosticsView> {
  late final _overrides = _GuardedExpansionController(
    () => !widget.model.deferChangeForComposition(),
  );

  @override
  void dispose() {
    _overrides.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.model, widget.profiles]),
    builder: (context, _) {
      final m = widget.model;
      final activity = DeviceActivity(m.device);
      final a = m.attempt;
      final workerExited = m.runtime.snapshot.workerExited;
      final identity = m.startIdentity;
      final current = m.matchingAttempt;
      final session = m.device.connections;
      final target = m.device.selectedTarget;
      final tcp = m.device.mode == DeviceConnectionMode.tcp;
      final usb = m.device.mode == DeviceConnectionMode.usb;
      String bytesLabel() {
        try {
          return m.bytes == null
              ? 'Content: Not provided'
              : 'Content: ${m.bytes!.length} bytes';
        } catch (_) {
          return 'Content: invalid UTF-8 or hex input';
        }
      }

      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'PING sends diagnostic data and waits for a response. Responder receives within a finite window and may send PONG. Both save safe diagnostic summaries.',
            ),
            if (session?.phase == ConnectionPhase.unknown)
              const Text(
                'Connection status unknown. Saved connections need verification.',
              )
            else if (session?.phase == ConnectionPhase.loading)
              const Text('Loading saved connection…')
            else if (!tcp &&
                !usb &&
                target == null &&
                session?.phase != ConnectionPhase.confirming &&
                session?.phase != ConnectionPhase.changing)
              Text(_bleGuidance(m.device))
            else if (session?.candidate != null && target == null)
              Text(switch (session!.phase) {
                ConnectionPhase.confirming => 'Confirming selection on Device…',
                ConnectionPhase.changing =>
                  'Updating saved connection on Device…',
                ConnectionPhase.invalidated =>
                  'Selection expired. Choose a device again on Device.',
                _ => 'Pending confirmation. Confirm the saved connection on Device.',
              })
            else if (session?.phase == ConnectionPhase.invalidated)
              const Text('No target selected. Choose a connection on Device.')
            else if (tcp)
              Text(
                target == null
                    ? m.device.tcpReviewRequired
                          ? 'TCP selection needs review.'
                          : 'Selected connection: TCP (enter a valid target on Device)'
                    : 'Selected connection: TCP',
              )
            else if (usb)
              SelectableLabel(
                'Selected session port: ${target is UsbSerialTarget ? target.portPath : 'None'}',
              )
            else
              const Text('Selected connection: BLE'),
            if (target != null && session != null)
              Text(
                m.device.selectedSource == null
                    ? 'Manual input'
                    : 'Saved connection · Selected for this session',
              ),
            if (usb && m.device.refreshFailure != null)
              const Text('Port listing failed. Try Refresh again on Device.')
            else if (usb && m.device.stale && target == null)
              const Text(
                'Port metadata is stale. Refresh on Device before starting.',
              ),
            TextButton(
              onPressed: () {
                if (m.device.allowAction() && !m.deferChangeForComposition()) {
                  widget.chooseDevice();
                }
              },
              child: const Text('Choose or refresh on Device'),
            ),
            Text('Form · ${_parameters(m)}'),
            if (m.frozenRequest case final request?
                when activity.diagnosticActive &&
                    activity.request?.handle == m.handle)
              Text(_capturedParameters(request)),
            OperationStatus(activity: activity, onDevice: false),
            Wrap(
              spacing: 12,
              children: [
                FilledButton(
                  onPressed: m.canStart
                      ? () {
                          if (mounted &&
                              identical(widget.model, m) &&
                              identity == m.startIdentity) {
                            m.startDiagnostic();
                          }
                        }
                      : null,
                  child: const Text('Start and record'),
                ),
                TextButton(
                  onPressed: m.cancelAction,
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: !m.locked && !m.pending ? m.preview : null,
                  child: const Text('Preview parameters'),
                ),
              ],
            ),
            TargetSwitch(
              model: m.device,
              composing: m.composing,
              onDevice: false,
            ),
            if (m.actionFailure case final failure?)
              Text(_startFailure(failure, ble: m.frozenTarget is BleTarget)),
            if (m.failedRequest case final failure?)
              Text(
                'Latest Start request · ${_operationName(failure.operation)} · ${_connectionName(failure.transport)} · ${failure.at.toIso8601String()}',
              ),
            if (m.runtime.snapshot.operation case final previous?
                when m.starting && current == null)
              Text(
                'Previous attempt ${previous.attemptId} · ${previous.summary == null ? "Result unknown" : diagnosticResult(previous.summary!)}',
              ),
            if (a != null &&
                (current == null && m.handle != null ||
                    m.failedRequest != null && a.done))
              Text('Showing previous attempt ${a.attemptId}.'),
            if (!activity.diagnosticActive && m.cancelRequested != null)
              Text(
                m.cancelFailure == null
                    ? 'Cancel was requested.'
                    : 'Cancel acknowledgment failed (${m.cancelFailure!.code}).',
              ),
            if (a != null && (a.done || a.summary != null || workerExited)) ...[
              Text(
                [
                  _operationName(
                    a.summary?.operation ??
                        a.registration?.snapshot?.operation ??
                        (current == null ? null : m.frozenRequest?.operation),
                  ),
                  _connectionName(m.attemptTarget?.kind),
                  if (m.selectionChanged) 'Previous selection',
                  if (a.summary?.reason case final reason?) reason.name,
                  a.observedAt == null
                      ? 'Observation time unknown'
                      : localObservation(a.observedAt!),
                ].join(' · '),
              ),
              if (a.summary case final summary?)
                Text(diagnosticResult(summary))
              else if (a.error case final failure?)
                Text('Preparation failed (${failure.code}).')
              else if (a.cancelRequested)
                const Text(
                  'Cancellation requested. No logical result observed.',
                ),
              Text(
                diagnosticSettlement(
                  a,
                  m.runtime.snapshot.diagnosticCleanup,
                  workerExited: workerExited,
                ),
              ),
              if (m.previousRun?.summary case final previous?)
                Text(
                  'Previous run · ${m.previousRun!.observedAt?.toIso8601String() ?? "Observation time unknown"} · ${diagnosticResult(previous)}',
                ),
            ],
            if (m.notice != null) Text(m.notice!),
            GuardedChoice<DiagnosticOperation>(
              key: const ValueKey('diagnostic-operation'),
              label: m.form.operation.name,
              choices: const [
                (value: DiagnosticOperation.ping, label: 'PING'),
                (value: DiagnosticOperation.respond, label: 'Finite Responder'),
              ],
              enabled: !m.locked,
              allowOpen: m.allowChange,
              onSelected: m.changeOperation,
            ),
            GuardedChoice<String>(
              key: const ValueKey('diagnostic-profile'),
              label: m.profileId ?? 'Use settings default (may be no preset)',
              expanded: true,
              choices: [
                (value: '', label: 'Use settings default (may be no preset)'),
                for (final p in widget.profiles.items)
                  (
                    value: p.id.value,
                    label: '${p.name} • ${p.operation.name} • ${p.id.value}',
                  ),
              ],
              enabled: !m.locked,
              allowOpen: m.allowChange,
              onSelected: (id) => m.select(id.isEmpty ? null : id),
            ),
            TextButton(
              onPressed: !m.locked
                  ? () {
                      if (m.allowChange()) widget.profiles.refresh();
                    }
                  : null,
              child: const Text('Refresh preset choices'),
            ),
            if (m.selectionError != null)
              Text('Selection display read failed: ${m.selectionError}'),
            const Text(
              'Explicit overrides → saved/default preset → core defaults. Test IDs are labels, not authentication. Channels are local slots and do not establish matching radio configuration. Device check options do not set diagnostic budgets.',
            ),
            if (m.form.operation == DiagnosticOperation.ping) ...[
              GuardedChoice<ContentMode>(
                key: const ValueKey('diagnostic-content-mode'),
                label: m.mode.name,
                choices: const [
                  (value: ContentMode.notProvided, label: 'Not provided'),
                  (value: ContentMode.text, label: 'Text (UTF-8)'),
                  (value: ContentMode.hex, label: 'Hex'),
                ],
                enabled: !m.locked,
                allowOpen: m.allowChange,
                onSelected: (mode) {
                  m.mode = mode;
                  m.invalidate();
                },
              ),
              if (m.mode != ContentMode.notProvided)
                TextField(
                  key: const ValueKey('diagnostic-content'),
                  controller: m.content,
                  readOnly: m.locked,
                  onTapOutside: (_) {},
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'PING content',
                    helperText: 'Exact input. Explicit empty content is valid; missing content is different.',
                  ),
                ),
              Text(bytesLabel()),
            ],
            ExpansionTile(
              controller: _overrides,
              title: const Text('Invocation field overrides'),
              children: [
                for (final f in m.form.fields) ...[
                  CheckboxListTile(
                    title: Text('Override ${f.name}'),
                    subtitle: Text(
                      'Inherited display: ${m.inherited == null ? 'core default or required' : m.form.values(m.inherited!.parameters)[f] ?? 'required'}',
                    ),
                    value: m.form.explicit.contains(f),
                    onChanged: m.locked
                        ? null
                        : (v) {
                            if (!m.allowChange()) return;
                            if (v!) {
                              m.form.explicit.add(f);
                            } else {
                              m.form.explicit.remove(f);
                            }
                            m.invalidate();
                          },
                  ),
                  if (m.form.explicit.contains(f))
                    TextField(
                      key: ValueKey('diagnostic-${f.name}'),
                      controller: m.form.inputs[f],
                      readOnly: m.locked,
                      onTapOutside: (_) {},
                      decoration: InputDecoration(
                        labelText: f.name,
                        helperText: f == ParameterField.path
                            ? 'Even-length ASCII hex. Empty explicitly clears the path.'
                            : protocolNumber(f)
                            ? 'Decimal or 0x hexadecimal integer.'
                            : 'Decimal integer. Seconds; startup delay uses milliseconds.',
                      ),
                    ),
                ],
              ],
            ),
            Text(m.form.routeHint),
            if (m.pending)
              const Text('Resolving preview without device access…'),
            if (m.error != null) Text('Preview failed: ${m.error}'),
            if (m.result case final r?) ...[
              Text(
                'Preview ${r.operation.name} • profile ${r.profileId?.value ?? 'none'} • content ${r.content?.length ?? 'not supplied'} bytes',
              ),
              for (final e in m.form.values(r.parameters).entries)
                SelectableLabel('${e.key.name}: ${e.value}'),
              const Text(
                'Start resolves the captured request again in the worker.',
              ),
            ],
            if (a != null) ...[
              Text('Device gate: ${m.runtime.snapshot.gate.name}'),
              switch (m.attemptTarget) {
                BleTarget() => Text(
                  'Captured connection for attempt ${a.attemptId}: BLE',
                ),
                TcpTarget() => Text(
                  'Captured connection for attempt ${a.attemptId}: TCP',
                ),
                UsbSerialTarget(:final portPath) => SelectableLabel(
                  'Captured attempt port (local session context): $portPath',
                ),
                _ => const Text('Captured connection: Unavailable'),
              },
              DiagnosticOutcomes(
                current: activity.diagnosticActive && current != null,
                value: a,
                cleanupHold: m.runtime.snapshot.diagnosticCleanup,
              ),
            ],
            if (m.runtime.snapshot.maintenance case final h?)
              SelectableLabel(
                'History maintenance: ${observed(h.latest)}\nUnacknowledged maintenance failures: ${h.failureCount}\nMaintenance error: ${h.failure?.code ?? 'None observed'}',
              ),
          ],
        ),
      );
    },
  );
}

String _operationName(DiagnosticOperation? operation) => switch (operation) {
  DiagnosticOperation.ping => 'PING',
  DiagnosticOperation.respond => 'Responder',
  _ => 'Diagnostic',
};

String _connectionName(CompanionTransportKind? kind) => switch (kind) {
  CompanionTransportKind.tcp => 'TCP',
  CompanionTransportKind.ble => 'BLE',
  CompanionTransportKind.usbSerial => 'USB',
  null => 'Unknown connection',
};

String _capturedParameters(EffectiveParameterRequest request) {
  String seconds(int? value) => value == null ? 'inherited' : '$value s';
  return switch (request) {
    PingParameterRequest(:final overrides) =>
      'Captured PING · Reply timeout: ${seconds(overrides.responseTimeoutSeconds)} · Task timeout: ${seconds(overrides.budgets.taskTimeoutSeconds)}',
    RespondParameterRequest(:final overrides) =>
      'Captured Responder · Listen: ${seconds(overrides.listenDurationSeconds)} · Response limit: ${overrides.maxResponses ?? "inherited"}',
    _ => 'Captured diagnostic',
  };
}

String _parameters(DiagnosticsModel model) {
  final preview = model.result?.parameters;
  final values = preview == null ? null : model.form.values(preview);
  String field(ParameterField key, [String unit = '']) {
    try {
      final number = values?[key] ?? model.form.number(key)?.toString();
      return number == null ? 'inherited' : '$number$unit';
    } on FormatException {
      return 'invalid';
    }
  }

  return [
    if (model.form.operation == DiagnosticOperation.ping)
      'PING · Reply timeout: ${field(ParameterField.responseTimeoutSeconds, ' s')}'
    else ...[
      'Responder · Listen: ${field(ParameterField.listenDurationSeconds, ' s')}',
      'Response limit: ${field(ParameterField.maxResponses)}',
    ],
    'Task timeout: ${field(ParameterField.taskTimeoutSeconds, ' s')}',
    if (preview != null) 'Preview',
  ].join(' · ');
}

String _startFailure(
  RuntimeFault failure, {
  required bool ble,
}) => switch (failure.host) {
  CoordinationFault.commandPathUnverified => 'Diagnostic could not start because Meshchan could not verify the Companion command path (commandPathUnverified).',
  CoordinationFault.bleSelectionUnavailable =>
    'The BLE selection expired. Select a Companion again on Device.',
  CoordinationFault.bleAdmissionTimeout =>
    'BLE Start timed out before the diagnostic was admitted.',
  CoordinationFault.bleAdmissionInterrupted =>
    'BLE Start preparation was interrupted before Commit.',
  CoordinationFault.startCanceled =>
    'The Start request was canceled before it started.',
  CoordinationFault.requestUnknown when ble =>
    'The BLE Commit was sent. Its acknowledgment is unknown.',
  CoordinationFault.requestUnknown => 'The Start acknowledgment is unknown.',
  CoordinationFault.deviceBusy ||
  CoordinationFault.staleRequest ||
  CoordinationFault.stopped =>
    'The request did not start (${failure.code}). Review the current selection and availability.',
  _ when failure.core == CoreErrorCode.invalidInput =>
    'Check the syntax of the diagnostic inputs (invalid_input).',
  _ => 'Start request failed (${failure.code}).',
};

/// The header and accessibility actions reach this public controller before
/// expansion changes. Read live composition here, before any editor is removed.
class _GuardedExpansionController extends ExpansibleController {
  _GuardedExpansionController(this.allowCollapse);
  final bool Function() allowCollapse;

  @override
  void collapse() {
    if (isExpanded && !allowCollapse()) return;
    super.collapse();
  }
}

String _bleGuidance(DeviceModel device) => switch (device.bleSnapshot?.phase) {
  BleDiscoveryPhase.preparing ||
  BleDiscoveryPhase.waitingForAdapter ||
  BleDiscoveryPhase.scanning =>
    'Wait for the scan to finish or stop it on Device.',
  BleDiscoveryPhase.stopping =>
    'Wait for the Bluetooth scan to stop on Device.',
  BleDiscoveryPhase.releaseUnconfirmed =>
    'Bluetooth release is unconfirmed. Review the status on Device.',
  BleDiscoveryPhase.failed =>
    'Review Bluetooth status on Device before scanning again.',
  BleDiscoveryPhase.frozen
      when device.hasCurrentBleList &&
          device.bleSnapshot!.candidates.isNotEmpty =>
    'Select a Bluetooth device from the completed scan on Device.',
  _ => 'Scan for and select a BLE Companion on Device.',
};
