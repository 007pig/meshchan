import 'dart:isolate';

import 'package:meshcore_link/meshcore_link.dart'
    show
        BleTarget,
        ConnectionTarget,
        SerialPortDescription,
        TcpTarget,
        UsbSerialTarget;

import '../ble/ble_bridge_protocol.dart';
import 'device_protocol.dart';
export 'device_protocol.dart';

import 'package:meshchan_core/meshchan_core.dart';

part 'connection_protocol.dart';
part 'command_handoff.dart';

enum RuntimePhase {
  starting,
  opening,
  ready,
  busy,
  stopping,
  closing,
  closed,
  fault,
}

enum OwnerFact { none, held, released, unknown }

enum DeviceRestriction { stopped, stale, busy, quarantined, ownership, expired }

enum DeviceGateState { free, occupied, quarantined }

enum CoordinationFault {
  invalidState,
  staleRequest,
  deviceBusy,
  stopped,
  bleAdmissionTimeout,
  bleAdmissionInterrupted,
  bleSelectionUnavailable,
  commandPathUnverified,
  checkDispatchTimeout,
  startCanceled,
  requestUnknown,
  spawnFailed,
  workerFailed,
  workerExited,
  releaseUnconfirmed,
  observationFailed,
}

/// Only controlled categories cross the bridge; never native exceptions/stacks.
final class RuntimeFault implements Exception {
  const RuntimeFault({
    this.core,
    this.host,
    this.cleanupUnconfirmed = false,
    this.preCreationDirectoryIdentity,
    this.failedOpenIdentity,
    this.dispatched,
  });
  final bool? dispatched;
  factory RuntimeFault.from(Object error) => error is CoreException
      ? RuntimeFault(
          core: error.code,
          cleanupUnconfirmed: error.cleanupUnconfirmed,
          preCreationDirectoryIdentity: error.preCreationDirectoryIdentity,
          failedOpenIdentity: error.failedOpenIdentity,
        )
      : error is RuntimeFault
      ? error
      : const RuntimeFault(host: CoordinationFault.observationFailed);
  final CoreErrorCode? core;
  final CoordinationFault? host;
  final bool cleanupUnconfirmed;
  final String? preCreationDirectoryIdentity;
  bool get databaseCreationNotStarted => preCreationDirectoryIdentity != null;
  final String? failedOpenIdentity;
  String get code => core?.code ?? host!.name;
  @override
  String toString() => 'RuntimeFault($code)';
}

final class MaintenanceSnapshot {
  const MaintenanceSnapshot(
    this.latest,
    this.failure,
    this.failureCount, {
    this.latestReport,
    this.unacknowledgedReport,
    this.revision = 0,
  });
  final HistoryMaintenanceState? latest;
  final CoreErrorCode? failure;
  final int failureCount;
  final MaintenanceReportSnapshot? latestReport, unacknowledgedReport;
  final int revision;
}

final class MaintenanceReportSnapshot {
  MaintenanceReportSnapshot(HistoryMaintenanceReport report)
    : state = report.state,
      deletedCount = report.deletedCount,
      deferredCount = report.deferredCount,
      historyLimit = report.historyLimit,
      error = report.error?.code;
  final HistoryMaintenanceState state;
  final int deletedCount, deferredCount;
  final int? historyLimit;
  final CoreErrorCode? error;
}

final class SaveSnapshot {
  const SaveSnapshot(
    this.state,
    this.finalCleanup,
    this.error, {
    this.cleanupUnconfirmed = false,
    this.phase,
    this.snapshot,
  });
  factory SaveSnapshot.from(RecordingSave save) => SaveSnapshot(
    save.state,
    save.finalCleanup,
    save.error?.code,
    cleanupUnconfirmed: save.error?.cleanupUnconfirmed ?? false,
    phase: save.phase,
    snapshot: save.state == RecordingSaveState.committed ? save.snapshot : null,
  );
  final RecordingPhase? phase;
  final DiagnosticRun? snapshot;
  final RecordingSaveState state;
  final bool finalCleanup;
  final CoreErrorCode? error;
  final bool cleanupUnconfirmed;
}

final class OperationSnapshot {
  const OperationSnapshot({
    required this.generation,
    this.observedAt,
    this.runId,
    this.attemptId,
    this.preparation = DiagnosticPreparation.recording,
    this.cancelRequested = false,
    this.error,
    this.summary,
    this.cleanup,
    this.saves = const [],
    this.coordination,
    this.coreDoneObserved = false,
    this.cleanupDoneObserved = false,
    this.observerCleanupComplete = false,
    this.observerCleanup,
    this.observerCleanupFailureCount = 0,
    this.fullySuccessful,
    this.noResourcesAcquired = false,
    this.logical,
    this.registration,
    this.logicalSave,
    this.cleanupSave,
    this.coreCleanup,
    this.hostCleanup,
    this.aggregate,
    this.coordinationFailure = false,
    this.coordinationKind,
    this.observationFailure = false,
    this.done = false,
  });
  final int generation;

  /// UTC logical observation (or preparation failure), independent of saves.
  final DateTime? observedAt;
  final int? attemptId;
  final DiagnosticPreparation preparation;
  final bool cancelRequested,
      coreDoneObserved,
      cleanupDoneObserved,
      observerCleanupComplete;
  final CleanupState? observerCleanup;
  final int observerCleanupFailureCount;
  final RuntimeFault? error;
  final LogicalSummary? summary;
  final CleanupSummary? cleanup;
  final List<SaveSnapshot> saves;
  final FailureSummary? coordination;
  final bool? fullySuccessful;
  final bool noResourcesAcquired;
  final String? runId;
  final LogicalReason? logical;
  final SaveSnapshot? registration, logicalSave, cleanupSave;
  final CleanupState? coreCleanup, hostCleanup, aggregate;
  final bool coordinationFailure, observationFailure, done;
  final FailureKind? coordinationKind;
  bool get resourcesReleased =>
      (noResourcesAcquired && done && !observationFailure) ||
      done &&
          !observationFailure &&
          observerCleanupComplete &&
          coreDoneObserved &&
          !resourceUncertainty &&
          _released(coreCleanup) &&
          _released(hostCleanup) &&
          _released(aggregate);
  bool get resourceUncertainty =>
      observationFailure ||
      [
        registration,
        logicalSave,
        cleanupSave,
        ...saves,
      ].any((s) => s?.cleanupUnconfirmed == true) ||
      [cleanup?.core, cleanup?.hostSubscriptions].any(
        (s) =>
            s != null &&
            (s.failureCount > 0 ||
                s.state == CleanupState.failed ||
                s.state == CleanupState.unconfirmedAfterExit),
      ) ||
      ((cleanupDoneObserved || done) &&
          (!_released(coreCleanup) ||
              !_released(hostCleanup) ||
              !_released(aggregate)));
  static bool _released(CleanupState? state) =>
      state == CleanupState.succeeded || state == CleanupState.notRequired;
}

final class RuntimeSnapshot {
  const RuntimeSnapshot({
    required this.generation,
    this.sequence = 0,
    this.phase = RuntimePhase.starting,
    this.owner = OwnerFact.none,
    this.storage,
    this.gate = DeviceGateState.free,
    this.scanQuarantined = false,
    this.restrictions = const {},
    this.reviewAvailable = false,
    this.wiredDestinationHold = false,
    this.checkCleanup,
    this.diagnosticCleanup,
    this.stopReceived = false,
    this.stopApplied = false,
    this.admissionPaused = false,
    this.workerExited = false,
    this.error,
    this.maintenance,
    this.operation,
    this.deviceCheck,
    this.retry,
    this.lastDeviceInfo,
    this.maintenanceAction,
  });
  final int generation, sequence;
  final RuntimePhase phase;
  final OwnerFact owner;
  final StorageState? storage;
  final DeviceGateState gate;
  // Conservative for all destinations. A qualified owner may refine only
  // the ownership hold for a particular choice, never the local holds.
  final Set<DeviceRestriction> restrictions;
  final bool reviewAvailable, wiredDestinationHold;
  Set<DeviceRestriction> restrictionsFor(ConnectionTarget target) =>
      wiredDestinationHold && target is! BleTarget
      ? {...restrictions, DeviceRestriction.ownership}
      : restrictions;
  final DeviceRestriction? checkCleanup, diagnosticCleanup;
  int? get checkSubmissions => deviceCheck?.submissions;
  final bool scanQuarantined;
  final bool stopReceived, stopApplied, admissionPaused, workerExited;
  final RuntimeFault? error;
  final MaintenanceSnapshot? maintenance;
  final OperationSnapshot? operation;
  final DeviceCheckSnapshot? deviceCheck;
  final CheckRetryStatus? retry;
  final DeviceInformation? lastDeviceInfo;
  final MaintenanceActionSnapshot? maintenanceAction;
}

final class DraftSnapshot {
  const DraftSnapshot(
    this.id,
    this.revision,
    this.title,
    this.body,
    this.createdAt,
    this.updatedAt,
    this.bodyUtf8Bytes,
  );
  factory DraftSnapshot.from(Draft d) => DraftSnapshot(
    d.id.value,
    d.revision,
    d.title,
    d.body,
    d.createdAt,
    d.updatedAt,
    d.bodyUtf8ByteLength,
  );
  final String id, title, body;
  final int revision, bodyUtf8Bytes;
  final DateTime createdAt, updatedAt;
}

final class DraftCursor {
  const DraftCursor(this.updatedAt, this.id);
  final DateTime updatedAt;
  final String id;
}

final class DraftPage extends ReplyValue {
  DraftPage(Iterable<DraftSnapshot> items, this.nextCursor)
    : items = List.unmodifiable(items);
  final List<DraftSnapshot> items;
  final DraftCursor? nextCursor;
}

final class DeletedDraft extends ReplyValue {
  const DeletedDraft(this.id);
  final String id;
}

/// One decision, one document session, at most one final save. Not a general
/// admission bypass. Human decision time never occupies a pending worker RPC.
enum EditorTarget { draft, profile, settings }

final class DraftDecision extends ReplyValue {
  const DraftDecision(
    this.generation,
    this.documentGeneration, {
    this.target = EditorTarget.draft,
    this.targetId,
  });
  final int generation, documentGeneration;
  final EditorTarget target;
  final String? targetId;
}

sealed class ReplyValue {
  const ReplyValue();
}

final class OfflineSnapshot extends ReplyValue {
  OfflineSnapshot(
    this.defaultProfileId,
    this.historyLimit,
    Iterable<DraftSnapshot> drafts,
    this.nextCursor,
  ) : drafts = List.unmodifiable(drafts);
  final String? defaultProfileId;
  final int historyLimit;
  final List<DraftSnapshot> drafts;
  final DraftCursor? nextCursor;
}

final class Accepted extends ReplyValue {
  const Accepted();
}

/// Passive test-mode witness for the engine's root/worker clock domain.
final class SampleBleClock extends RuntimeRequest {
  const SampleBleClock(this.cutoff);
  final Duration cutoff;
}

final class BleClockSample extends ReplyValue {
  const BleClockSample(this.observed, {required this.beforeCutoff});
  final Duration observed;
  final bool beforeCutoff;
}

final class StatusValue extends ReplyValue {
  const StatusValue(this.snapshot);
  final RuntimeSnapshot snapshot;
}

final class DraftValue extends ReplyValue {
  const DraftValue(this.draft);
  final DraftSnapshot draft;
}

/// Explicit bootstrap values only. Production constructs dependencies in worker.
final class WorkerBootstrap {
  const WorkerBootstrap(
    this.generation,
    this.directory,
    this.events, {
    this.fixtureWrites = false,
    this.bleBridge,
    this.inheritedCommands,
    this.expectedIdentity,
    this.expectedDirectoryIdentity,
    this.requireAbsent = false,
  });
  final int generation;
  final String directory;
  final SendPort events;
  final bool fixtureWrites;
  final BleBridgeEndpoint? bleBridge;
  final String? expectedIdentity;
  final String? expectedDirectoryIdentity;
  final bool requireAbsent;
  final CommandHandoff? inheritedCommands;
}

sealed class RuntimeRequest {
  const RuntimeRequest();
}

final class ListDrafts extends RuntimeRequest {
  const ListDrafts({this.size = 20, this.after});
  final int size;
  final DraftCursor? after;
}

final class ReadDraft extends RuntimeRequest {
  const ReadDraft(this.id);
  final String id;
}

final class WriteDraft extends RuntimeRequest {
  const WriteDraft({
    required this.title,
    required this.body,
    this.id,
    this.expectedRevision,
    this.session,
    this.decision,
  });
  final String title, body;
  final String? id;
  final int? expectedRevision, session;
  final DraftDecision? decision;
}

final class DeleteDraft extends RuntimeRequest {
  const DeleteDraft(this.id, this.expectedRevision);
  final String id;
  final int expectedRevision;
}

final class BeginDraftDecision extends RuntimeRequest {
  const BeginDraftDecision(this.decision);
  final DraftDecision decision;
}

final class EndDraftDecision extends RuntimeRequest {
  const EndDraftDecision(this.decision);
  final DraftDecision decision;
}

final class ReadOffline extends RuntimeRequest {
  const ReadOffline({this.pageSize = 20, this.after});
  final int pageSize; // App bound 1..50; core's independent bound is 1..200.
  final DraftCursor? after;
}

final class GetStatus extends RuntimeRequest {
  const GetStatus();
}

final class StopRuntime extends RuntimeRequest {
  const StopRuntime();
}

final class CancelOperation extends RuntimeRequest {
  const CancelOperation(this.operationGeneration);
  final int operationGeneration;
}

final class PauseAdmission extends RuntimeRequest {
  const PauseAdmission();
}

final class ResumeAdmission extends RuntimeRequest {
  const ResumeAdmission();
}

final class ShutdownRuntime extends RuntimeRequest {
  const ShutdownRuntime();
}

/// A scan reserves the same device gate as a Check or recorded diagnostic.
/// The envelope ID identifies the scan request in this runtime. Native scan
/// generations and discovery data stay at the root.
final class ReserveBleScan extends RuntimeRequest {
  const ReserveBleScan();
}

/// Fixed verification write, enabled only by explicit fixture bootstrap.
final class CreateFixtureDraft extends RuntimeRequest {
  const CreateFixtureDraft();
}

const runtimeFixtureTitle = 'Runtime 中文 🛰️';
const runtimeFixtureBody = 'First\r\n第二行 🙂\nLast\rEnd';

final class RequestEnvelope {
  const RequestEnvelope(this.generation, this.id, this.request);
  final int generation, id;
  final RuntimeRequest request;
}

final class ReleaseAcknowledged {
  const ReleaseAcknowledged(this.generation);
  final int generation;
}

enum BleScanReleaseFact { unused, released, unconfirmed }

/// Cleanup is independent of ordinary admission and request ordering.
final class BleScanRelease {
  const BleScanRelease(this.generation, this.requestId, this.lease, this.fact);
  final int generation, requestId, lease;
  final BleScanReleaseFact fact;
}

sealed class WorkerEvent {
  const WorkerEvent(this.generation);
  final int generation;
}

/// Independent of the request stream, just like a subscription update.
/// No action ID, Prepare, admission, or dispatch is associated with this.
final class ObserveRecovery {
  const ObserveRecovery(
    this.generation,
    this.sequence,
    this.id,
    this.target,
    this.source,
  );
  final int generation, sequence, id;
  final ConnectionTarget target;
  final SavedSource? source;
}

final class RecoveryObservation extends WorkerEvent {
  const RecoveryObservation(
    super.generation,
    this.sequence,
    this.id,
    this.restrictions,
    this.remaining,
  );
  final int sequence, id;
  final Set<DeviceRestriction> restrictions;
  final Duration? remaining;
}

final class WorkerHello extends WorkerEvent {
  const WorkerHello(super.generation, this.commands);
  final SendPort commands;
}

final class SnapshotEvent extends WorkerEvent {
  const SnapshotEvent(super.generation, this.snapshot, {this.storeIdentity});
  final String? storeIdentity;
  final RuntimeSnapshot snapshot;
}

final class RequestReply extends WorkerEvent {
  const RequestReply(super.generation, this.id, {this.value, this.error});
  final int id;
  final ReplyValue? value;
  final RuntimeFault? error;
}

final class BleScanGranted extends WorkerEvent {
  const BleScanGranted(super.generation, this.requestId, this.lease);
  final int requestId, lease;
}

final class BleScanStopRequested extends WorkerEvent {
  const BleScanStopRequested(super.generation, this.requestId, this.lease);
  final int requestId, lease;
}

final class ReleaseReport extends WorkerEvent {
  const ReleaseReport(
    super.generation,
    this.requestId,
    this.snapshot,
    this.resourcesReleased,
  );
  final int requestId;
  final RuntimeSnapshot snapshot;
  final bool resourcesReleased;
}

final class ProfilePage extends ReplyValue {
  ProfilePage(Iterable<ConnectionProfile> items, this.nextCursor)
    : items = List.unmodifiable(items);
  final List<ConnectionProfile> items;
  final UpdatedCursor? nextCursor;
}

final class ProfileValue extends ReplyValue {
  const ProfileValue(this.profile);
  final ConnectionProfile profile;
}

final class SettingsValue extends ReplyValue {
  const SettingsValue(this.settings);
  final AppSettings settings;
}

final class ParametersValue extends ReplyValue {
  const ParametersValue(this.parameters);
  final EffectiveParameters parameters;
}

final class ListProfiles extends RuntimeRequest {
  const ListProfiles({this.size = 20, this.after});
  final int size;
  final UpdatedCursor? after;
}

final class ReadProfile extends RuntimeRequest {
  const ReadProfile(this.id);
  final String id;
}

final class WriteProfile extends RuntimeRequest {
  const WriteProfile(
    this.content, {
    this.id,
    required this.session,
    this.decision,
  });
  final ProfileContent content;
  final String? id;
  final int session;
  final DraftDecision? decision;
}

final class DeleteProfile extends RuntimeRequest {
  const DeleteProfile(this.id);
  final String id;
}

final class ReadSettings extends RuntimeRequest {
  const ReadSettings();
}

final class WriteSettings extends RuntimeRequest {
  const WriteSettings(this.settings, {this.decision});
  final AppSettings settings;
  final DraftDecision? decision;
}

final class RestoreSettings extends RuntimeRequest {
  const RestoreSettings();
}

final class ResolveParameters extends RuntimeRequest {
  const ResolveParameters(this.request);
  final EffectiveParameterRequest request;
}

final class RefreshDevicePorts extends RuntimeRequest {
  const RefreshDevicePorts(this.generation);
  final int generation;
}

final class DevicePortsValue extends ReplyValue {
  DevicePortsValue(
    this.generation,
    Iterable<SerialPortDescription> ports, {
    this.failure,
  }) : ports = List.unmodifiable(ports);
  final int generation;
  final List<SerialPortDescription> ports;
  final DeviceFailure? failure;
}

bool _supportedDeviceTarget(ConnectionTarget target) =>
    target is UsbSerialTarget || target is TcpTarget || target is BleTarget;

/// Local correlation only, including requests refused before admission.
typedef DeviceIntent = ({
  int runtime,
  BleBridgeStartKind kind,
  int id,
  DiagnosticOperation? operation,
});

sealed class DeviceStartRequest extends RuntimeRequest {
  const DeviceStartRequest({this.source});
  final SavedSource? source;
  int get id;
  ConnectionTarget get target;
  bool get validInputs;
  BleBridgeStartKind get kind;

  DeviceIntent intent(int runtime) => (
    runtime: runtime,
    kind: kind,
    id: id,
    operation: switch (this) {
      StartDeviceCheck() => null,
      StartRecordedDiagnostic(:final parameters) => parameters.operation,
    },
  );
}

final class StartDeviceCheck extends DeviceStartRequest {
  StartDeviceCheck(this.id, this.target, this.options, {super.source});
  @override
  final int id;
  @override
  final ConnectionTarget target;
  final DeviceCheckOptions options;
  @override
  BleBridgeStartKind get kind => BleBridgeStartKind.check;
  @override
  bool get validInputs =>
      _supportedDeviceTarget(target) &&
      options.valid &&
      (!options.retryTemporaryDns || target is TcpTarget);
}

final class CancelDeviceCheck extends RuntimeRequest {
  const CancelDeviceCheck(this.generation, this.id);
  final int generation, id;
}

/// Admission, registration and settlement are independent observations.
enum DiagnosticPreparation { resolving, recording, settled }

final class StartRecordedDiagnostic extends DeviceStartRequest {
  StartRecordedDiagnostic(
    this.id,
    this.target,
    this.parameters, {
    super.source,
  });
  @override
  final int id;
  @override
  final ConnectionTarget target;
  final EffectiveParameterRequest parameters;
  @override
  BleBridgeStartKind get kind => BleBridgeStartKind.diagnostic;
  @override
  bool get validInputs =>
      _supportedDeviceTarget(target) &&
      (parameters is PingParameterRequest ||
          parameters is RespondParameterRequest);
}

final class PrepareBleStart extends RuntimeRequest {
  const PrepareBleStart(this.start, this.originCutoff);
  final DeviceStartRequest start;
  final Duration originCutoff;
}

final class BleStartPrepared extends ReplyValue {
  const BleStartPrepared(this.scope, this.cutoff);
  final BleBridgeScope scope;
  final Duration cutoff;
}

final class CommitBleStart extends RuntimeRequest {
  const CommitBleStart(this.prepared);
  final BleStartPrepared prepared;
}

/// Best-effort control notice. Only the worker snapshot proves gate release.
final class RetireBleStart {
  const RetireBleStart(this.generation, this.kind, this.startId);
  final int generation, startId;
  final BleBridgeStartKind kind;
}

final class CancelRecordedDiagnostic extends RuntimeRequest {
  const CancelRecordedDiagnostic(this.generation, this.id);
  final int generation, id;
}

final class DiagnosticHandle {
  const DiagnosticHandle(this.generation, this.id, this.accepted);
  final int generation, id;
  final Future<void> accepted;
}

/// Offline history requests never acquire the device gate or resolve presets.
sealed class HistoryRequest extends RuntimeRequest {
  const HistoryRequest();
}

final class HistorySelection {
  const HistorySelection({this.filter, this.size = 50, this.after});
  final HistoryQuery? filter;
  final int size;
  final HistoryCursor? after;
}

final class QueryHistory extends HistoryRequest {
  const QueryHistory(this.selection);
  final HistorySelection selection;
}

final class ReadHistory extends HistoryRequest {
  const ReadHistory(this.id);
  final String id;
}

final class DeleteHistory extends HistoryRequest {
  const DeleteHistory(this.id);
  final String id;
}

final class ExportHistoryPage extends HistoryRequest {
  const ExportHistoryPage(this.selection);
  final HistorySelection selection;
}

final class ReadMaintenanceStatus extends HistoryRequest {
  const ReadMaintenanceStatus();
}

final class StartMaintenance extends HistoryRequest {
  const StartMaintenance(this.id);
  final int id;
}

final class AcknowledgeMaintenance extends HistoryRequest {
  const AcknowledgeMaintenance(this.generation, this.revision, this.count);
  final int generation, revision, count;
}

final class HistoryPageValue extends ReplyValue {
  const HistoryPageValue(this.page);
  final Page<DiagnosticRun, HistoryCursor> page;
}

final class HistoryRunValue extends ReplyValue {
  const HistoryRunValue(this.run);
  final DiagnosticRun run;
}

final class HistoryExportValue extends ReplyValue {
  const HistoryExportValue(this.page);
  final DiagnosticSummaryPage page;
}

final class MaintenanceValue extends ReplyValue {
  const MaintenanceValue(this.snapshot, this.action);
  final MaintenanceSnapshot snapshot;
  final MaintenanceActionSnapshot? action;
}

final class MaintenanceActionSnapshot {
  const MaintenanceActionSnapshot(
    this.id, {
    this.done = false,
    this.report,
    this.error,
  });
  final int id;
  final bool done;
  final MaintenanceReportSnapshot? report;
  final RuntimeFault? error;
}

/// A one-use selection check. This never counts as a new Start.
final class VerifyCheckRetry extends WorkerEvent {
  const VerifyCheckRetry(super.generation, this.id, this.child, this.schedule);
  final int id, child, schedule;
}

final class ConfirmCheckRetry {
  const ConfirmCheckRetry(
    this.generation,
    this.id,
    this.child,
    this.schedule,
    this.allowed,
  );
  final int generation, id, child, schedule;
  final bool allowed;
}

final class RetireCheckRetry {
  const RetireCheckRetry(this.generation, this.id);
  final int generation, id;
}
