import 'dart:async';

import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show CompanionTransport;

final class BarrierStorage implements CoreStorage, ConnectionRepository {
  BarrierStorage(
    this.inner, {
    this.afterConfirm,
    this.onRecord,
    this.beforeCommit,
    this.afterGate,
    this.beforeMutation,
    this.beforeCreate,
  });
  final CoreStorage inner;
  final void Function()? afterConfirm, onRecord;
  final Future<void> Function()? beforeCommit,
      afterGate,
      beforeMutation,
      beforeCreate;

  @override
  ConnectionRepository get connections => this;
  @override
  StorageState get state => inner.state;
  @override
  DiagnosticHistory get history => inner.history;
  @override
  Future<void> close() => inner.close();
  @override
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest request,
  ) => inner.resolveParameters(request);
  @override
  RecordedOperation record({
    void Function()? beforeRegistration,
    RecordingEvidence? evidence,
    required EffectiveParameters parameters,
    required String appVersion,
    required CompanionTransport Function() createTransport,
    List<RecordingSubscription> subscriptions = const [],
  }) {
    onRecord?.call();
    return inner.record(
      beforeRegistration: beforeRegistration,
      evidence: evidence,
      parameters: parameters,
      appVersion: appVersion,
      createTransport: createTransport,
      subscriptions: subscriptions,
    );
  }

  @override
  Future<LastUsedConnection> confirm(
    SavedConnection expected, {
    FutureOr<bool> Function()? beginCommit,
  }) async {
    final result = await inner.connections.confirm(
      expected,
      beginCommit: () async {
        await beforeCommit?.call();
        final allowed = await (beginCommit?.call() ?? true);
        if (allowed) await afterGate?.call();
        return allowed;
      },
    );
    afterConfirm?.call();
    return result;
  }

  @override
  Future<SavedConnection> save(ConnectionContent content, {LocalId? id}) async {
    await (id == null ? beforeCreate : beforeMutation)?.call();
    return inner.connections.save(content, id: id);
  }

  @override
  Future<void> delete(LocalId id) async {
    await beforeMutation?.call();
    await inner.connections.delete(id);
  }

  @override
  Future<SavedConnection> read(LocalId id) => inner.connections.read(id);
  @override
  Future<SavedConnection?> restore() => inner.connections.restore();
  @override
  Future<LastUsedConnection> lastUsed() => inner.connections.lastUsed();
  @override
  Future<Page<SavedConnection, LocalId>> list({
    PageSize? size,
    LocalId? after,
  }) => inner.connections.list(size: size, after: after);
  @override
  ProfileRepository get profiles => inner.profiles;
  @override
  DraftRepository get drafts => inner.drafts;
  @override
  SettingsRepository get settings => inner.settings;
}
