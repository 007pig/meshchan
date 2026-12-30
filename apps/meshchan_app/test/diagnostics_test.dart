import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/diagnostics/view.dart';
import 'package:meshchan_app/diagnostics/outcomes.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/history/diagnostics_panel.dart';
import 'package:meshchan_app/profiles/editor.dart';
import 'package:meshchan_app/profiles/parameter_form.dart';
import 'package:meshchan_app/profiles/preview.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart'
    show ConnectionTarget, SerialPortDescription, TcpTarget, UsbSerialTarget;

import 'device_widget_test.dart' show DeviceRuntime;
import 'history_test.dart' show historyRun;
import 'support/draft_runtime.dart' show DraftRuntime;

class DiagnosticRuntime extends DeviceRuntime {
  EffectiveParameterRequest? request;
  var accepted = Completer<void>();
  Completer<void>? cancelReply;
  final reads = <String>[];
  DiagnosticRun? storedRun;
  int diagnosticStarts = 0;

  void observe(RuntimeSnapshot state) {
    snapshot = state;
    states.add(state);
  }

  @override
  Future<ReplyValue> historyRequest(HistoryRequest request) async {
    final read = request as ReadHistory;
    reads.add(read.id);
    return HistoryRunValue(storedRun!);
  }

  @override
  DiagnosticHandle startRecordedDiagnostic(
    ConnectionTarget target,
    EffectiveParameterRequest parameters, {
    SavedSource? source,
  }) {
    diagnosticStarts++;
    capturedTarget = target;
    request = parameters;
    return DiagnosticHandle(
      snapshot.generation,
      diagnosticStarts,
      accepted.future,
    );
  }

  @override
  Future<void> cancelRecordedDiagnostic(DiagnosticHandle handle) async {
    cancels.add(handle.id);
    await cancelReply?.future;
  }

  final previews = <Completer<EffectiveParameters>>[];
  @override
  Future<EffectiveParameters> resolveParameters(
    EffectiveParameterRequest request,
  ) {
    final c = Completer<EffectiveParameters>();
    previews.add(c);
    return c.future;
  }
}

// Observe actual listen/cancel completion, including delayed cancellation.
class _CountedRuntime extends DiagnosticRuntime {
  int created = 0, active = 0, peak = 0, requested = 0, completed = 0;
  final release = Completer<void>();
  @override
  Stream<RuntimeSnapshot> get changes {
    final observer = StreamController<RuntimeSnapshot>(
      sync: true,
      onListen: () {
        created++;
        if (++active > peak) peak = active;
      },
      onCancel: () async {
        requested++;
        await release.future;
        active--;
        completed++;
      },
    );
    return observer.stream;
  }
}

void main() {
  late DiagnosticRuntime r;
  late DeviceModel d;
  late DiagnosticsModel m;
  setUp(() {
    r = DiagnosticRuntime();
    d = DeviceModel(r);
    m = DiagnosticsModel(r, d);
  });
  tearDown(() async {
    m.dispose();
    d.dispose();
    await r.states.close();
  });
  void select() {
    d.ports = const [SerialPortDescription(path: ' exact ')];
    d.listed = true;
    d.select(' exact ');
  }

  void selectTarget(ConnectionTarget target) {
    if (target is TcpTarget) {
      d.selectMode(DeviceConnectionMode.tcp);
      d.host.text = target.host;
      d.port.text = '${target.port}';
    } else if (target is UsbSerialTarget) {
      d.selectMode(DeviceConnectionMode.usb);
      d.ports = [SerialPortDescription(path: target.portPath)];
      d.listed = true;
      d.select(target.portPath);
    }
  }

  testWidgets(
    'Retired buttons and runtime listeners stay retired when IDs repeat',
    (tester) async {
      final retained = <VoidCallback>[];
      for (final generation in [1, 2, 3]) {
        final owner = _CountedRuntime()
          ..snapshot = RuntimeSnapshot(
            generation: generation,
            phase: RuntimePhase.ready,
          );
        final device = DeviceModel(owner)..selectMode(DeviceConnectionMode.tcp);
        device.host.text = 'same.invalid';
        device.port.text = '434';
        final model = DiagnosticsModel(owner, device);
        final profiles = ProfilesEditor(
          owner,
          invalidatePreview: model.storageChanged,
        );
        Future<void> show(Widget body) =>
            tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
        VoidCallback capture(String label) => tester
            .widget<TextButton>(find.widgetWithText(TextButton, label))
            .onPressed!;
        owner.ack = Completer<void>();
        final check = device.check();
        await show(DeviceView(model: device));
        expect(device.handle!.id, 1);
        for (final action in retained) {
          action();
        }
        expect(owner.cancels, isEmpty);
        retained.add(capture('Cancel check'));
        owner.ack!.complete();
        await check;
        final ping = model.startDiagnostic();
        expect(model.handle!.id, 1);
        for (var i = 0; i < 2; i++) {
          await show(DeviceView(model: device));
          await show(
            DiagnosticsView(
              model: model,
              profiles: profiles,
              chooseDevice: () {},
            ),
          );
        }
        for (final action in retained) {
          action();
        }
        expect(owner.cancels, isEmpty);
        retained.add(capture('Cancel'));
        expect((owner.created, owner.active, owner.peak), (2, 2, 2));
        await show(const SizedBox.shrink());
        profiles.dispose();
        model.dispose();
        device.dispose();
        retained.last();
        expect(owner.cancels, isEmpty);
        expect((owner.requested, owner.completed), (2, 0));
        owner.accepted.complete();
        await ping;
        owner.release.complete();
        await tester.pump();
        expect((owner.completed, owner.active), (2, 0));
        await owner.states.close();
      }
    },
  );

  test('PING/respond invocation presence, lexical input and byte counts', () {
    expect(m.form.operation, DiagnosticOperation.ping);
    expect((m.form.request() as PingParameterRequest).content, null);
    m.mode = ContentMode.text;
    expect(m.bytes, isEmpty);
    m.content.text = '中文🙂';
    expect(m.bytes!.length, 10);
    m.mode = ContentMode.hex;
    m.content.text = '';
    expect(m.bytes, isEmpty);
    for (final bad in ['0x01', '01 02', 'a', '01\n']) {
      m.content.text = bad;
      expect(() => m.bytes, throwsFormatException);
    }
    m.changeOperation(DiagnosticOperation.respond);
    expect(m.form.request(), isA<RespondParameterRequest>());
    expect(m.form.fields, isNot(contains(ParameterField.dataType)));
    expect(m.form.explicit, isEmpty);
    m.form.inputs[ParameterField.routeDescriptor]!.text = '0xff';
    m.form.explicit.add(ParameterField.routeDescriptor);
    expect(
      (m.form.request() as RespondParameterRequest).overrides.route!.path,
      null,
    );
    m.form.explicit.add(ParameterField.path);
    expect(
      (m.form.request() as RespondParameterRequest).overrides.route!.path,
      isEmpty,
    );
  });
  test('exact current session port; stale/unavailable/fault cannot start; frozen request', () async {
    expect(m.canStart, false);
    select();
    expect(m.canStart, true);
    r.failure = const DeviceFailure('enumerationFailed');
    await d.refresh();
    expect(d.stale, isTrue);
    await m.startDiagnostic();
    expect(r.diagnosticStarts, 0);
    r.failure = null;
    r.ports = d.ports;
    await d.refresh();
    expect(d.stale, isFalse);
    expect(m.canStart, isFalse);
    await m.startDiagnostic();
    expect(r.diagnosticStarts, 0);
    d.select(' exact ');
    expect(m.canStart, isTrue);
    m.mode = ContentMode.text;
    m.content.text = '';
    final start = m.startDiagnostic();
    final duplicate = m.startDiagnostic();
    expect(r.diagnosticStarts, 1);
    expect(r.capturedTarget, UsbSerialTarget(portPath: ' exact '));
    expect((r.request as PingParameterRequest).content, isEmpty);
    expect(m.locked, true);
    d.selected = 'later';
    await m.cancelDiagnostic();
    await m.cancelDiagnostic();
    expect(r.cancels, [1]);
    r.accepted.complete();
    await start;
    await duplicate;
    expect(m.frozenTarget, UsbSerialTarget(portPath: ' exact '));
    r.snapshot = const RuntimeSnapshot(
      generation: 1,
      phase: RuntimePhase.fault,
      gate: DeviceGateState.quarantined,
    );
    expect(m.locked, false);
    m.content.text = 'next';
    expect(m.canStart, false);
    expect((m.frozenRequest as PingParameterRequest).content, isEmpty);
  });
  test('invalid selected target leaves diagnostic startup reusable', () async {
    r.ports = const [
      SerialPortDescription(path: ' \t '),
      SerialPortDescription(path: 'A\u0000B'),
      SerialPortDescription(path: 'valid'),
    ];
    await d.refresh();
    for (final port in r.ports.take(2)) {
      d.select(port.path);
      await m.startDiagnostic();
      expect(m.actionFailure?.host, CoordinationFault.invalidState);
      expect(m.starting, false);
      expect(m.handle, isNull);
      expect(m.frozenTarget, isNull);
      expect(r.diagnosticStarts, 0);
    }
    d.select('valid');
    r.accepted.complete();
    await m.startDiagnostic();
    expect(m.actionFailure, isNull);
    expect(m.starting, false);
    expect(r.capturedTarget, UsbSerialTarget(portPath: 'valid'));
    final previousHandle = m.handle;
    r.snapshot = const RuntimeSnapshot(
      generation: 1,
      phase: RuntimePhase.ready,
      operation: OperationSnapshot(generation: 1, attemptId: 1, done: true),
    );
    d.select('A\u0000B');
    await m.startDiagnostic();
    expect(r.diagnosticStarts, 1);
    expect(m.handle, same(previousHandle));
    expect(m.attempt?.attemptId, previousHandle!.id);
    expect(m.attemptTarget, UsbSerialTarget(portPath: 'valid'));
  });
  test(
    'TCP Check and Diagnostic share the target and keep separate budgets',
    () async {
      final target = TcpTarget(host: 'A.EXAMPLE.', port: 8400);
      selectTarget(target);
      r.failure = const DeviceFailure('enumerationFailed');
      await d.refresh();
      expect(d.listed, false);
      d.request.text = '-1';
      await d.check();
      expect(r.starts, 0);
      expect(m.canStart, true);
      final original = d.host.value;
      d.host.value = original.copyWith(
        composing: const TextRange(start: 0, end: 2),
      );
      await m.startDiagnostic();
      expect(r.diagnosticStarts, 0);
      d.host.value = original;
      m.form.explicit.add(ParameterField.requestTimeoutSeconds);
      m.form.inputs[ParameterField.requestTimeoutSeconds]!.text = '3';
      r.accepted.complete();
      await m.startDiagnostic();
      expect(r.diagnosticStarts, 1);
      expect(r.capturedTarget, target);
      expect(
        (r.request as PingParameterRequest)
            .overrides
            .budgets
            .requestTimeoutSeconds,
        3,
      );
      d.request.text = '9';
      await d.check();
      expect(r.starts, 1);
      expect(r.capturedTarget, target);
      expect(r.capturedOptions!.requestSeconds, 9);
    },
  );
  test('edited preview cannot replace newer invocation; preview has no device effects', () async {
    m.mode = ContentMode.text;
    final old = m.preview();
    m.changeOperation(DiagnosticOperation.respond);
    r.previews.single.complete(
      EffectiveParameters(
        profileId: null,
        parameters: RespondProfileParameters(
          budgets: ProfileBudgets(taskTimeoutSeconds: 2),
          sendChannelIndex: 0,
          receiveChannelIndex: 1,
          route: ProfileRoute(routeDescriptor: 255),
          endpoints: ProfileTestEndpoints(localTestId: 1, peerTestId: 2),
          listenDurationSeconds: 1,
        ),
      ),
    );
    await old;
    expect(m.result, null);
    expect(r.diagnosticStarts, 0);
    expect(r.enumerations, 0);
  });
  final usb = UsbSerialTarget(portPath: ' exact ');
  final tcpA = TcpTarget(host: 'A.EXAMPLE.', port: 8001);
  final tcpB = TcpTarget(host: 'B.EXAMPLE.', port: 8002);
  for (final operation in [
    DiagnosticOperation.ping,
    DiagnosticOperation.respond,
  ]) {
    testWidgets(
      'Switching during ${operation.name} keeps one cancellation across pages',
      (tester) async {
        final profiles = ProfilesEditor(r, invalidatePreview: m.storageChanged);
        addTearDown(profiles.dispose);
        selectTarget(tcpA);
        m.changeOperation(operation);
        m.form.explicit.add(ParameterField.requestTimeoutSeconds);
        m.form.inputs[ParameterField.requestTimeoutSeconds]!.text = '3';
        // Keep the delayed acknowledgment on the widget test's clock.
        r.accepted = Completer<void>();
        final starting = m.startDiagnostic();
        final request = m.frozenRequest;
        final diagnostics = DiagnosticsView(
          model: m,
          profiles: profiles,
          chooseDevice: () {},
        );
        Future<void> show(Widget body) =>
            tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
        Future<void> click(String label) async {
          final control = find.text(label);
          expect(control, findsOneWidget);
          await tester.ensureVisible(control);
          await tester.tap(control, kind: PointerDeviceKind.mouse);
          await tester.pumpAndSettle();
        }

        await show(diagnostics);
        final oldCancel = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .onPressed!;
        await click('Stop and switch…');
        await click('Manual USB');
        expect(r.cancels, isEmpty);
        await click('Stop and switch');
        expect(r.cancels, [1]);
        await show(DeviceView(model: d));
        await click('Change destination');
        await click('Manual TCP');
        await click('Update destination');
        await show(diagnostics);
        expect(find.textContaining('Manual TCP'), findsOneWidget);
        await click('Cancel switch');
        expect(find.text('Change destination'), findsNothing);
        expect(m.frozenRequest, same(request));
        expect(m.frozenTarget, tcpA);
        expect(m.form.inputs[ParameterField.requestTimeoutSeconds]!.text, '3');
        expect(r.cancels, [1]);
        expect(r.diagnosticStarts, 1);
        expect(r.enumerations, 0);
        expect(r.starts, 0);
        r.accepted.complete();
        await starting;
        await tester.pumpAndSettle();
        r.accepted = Completer<void>();
        final second = m.startDiagnostic();
        expect(m.handle!.id, 2);
        oldCancel();
        expect(r.cancels, [1]);
        expect(m.canCancel, isTrue);
        r.accepted.complete();
        await second;
        await tester.pumpAndSettle();
      },
    );
  }
  testWidgets('Worker exit ends waiting without losing the PING result', (
    tester,
  ) async {
    final profiles = ProfilesEditor(r, invalidatePreview: m.storageChanged);
    addTearDown(profiles.dispose);
    const operation = OperationSnapshot(
      generation: 1,
      attemptId: 1,
      registration: SaveSnapshot(RecordingSaveState.committed, false, null),
      summary: PingSummary(
        reason: LogicalReason.responseTimeout,
        send: SendFacts(
          attempted: true,
          pendingAtTermination: false,
          deviceAcceptanceConfirmed: true,
        ),
        matchingPongObserved: false,
      ),
    );
    void observe(bool exited) => r.observe(
      RuntimeSnapshot(
        generation: 1,
        sequence: exited ? 2 : 1,
        phase: exited ? RuntimePhase.fault : RuntimePhase.ready,
        workerExited: exited,
        operation: operation,
        diagnosticCleanup: DeviceRestriction.busy,
        restrictions: const {DeviceRestriction.busy},
        gate: DeviceGateState.occupied,
      ),
    );
    observe(false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsView(
            model: m,
            profiles: profiles,
            chooseDevice: () {},
          ),
        ),
      ),
    );
    expect(
      find.textContaining('Result: pending · Cleanup: pending'),
      findsOneWidget,
    );
    expect(find.textContaining('Waiting for local cleanup.'), findsOneWidget);
    observe(true);
    await tester.pump();
    expect(
      find.textContaining('No matching PONG was observed.'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Registration: saved · Result: unknown · Cleanup: unknown',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Local release unconfirmed.'), findsOneWidget);
    expect(find.textContaining('Waiting for local cleanup.'), findsNothing);
    expect(find.textContaining('Device busy. Wait for release'), findsNothing);
    expect(find.textContaining('Waiting for device resources'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'R07 keyboard and mouse submit one Start and keep the original run after a skipped insert',
    (tester) async {
      selectTarget(tcpA);
      final profiles = ProfilesEditor(r, invalidatePreview: m.storageChanged);
      addTearDown(profiles.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiagnosticsView(
              model: m,
              profiles: profiles,
              chooseDevice: () {},
            ),
          ),
        ),
      );
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      final start = find.text('Start and record');
      expect(
        tester.getSemantics(find.bySemanticsLabel('Start and record')),
        isSemantics(
          label: 'Start and record',
          isButton: true,
          isFocusable: true,
          isFocused: true,
          hasEnabledState: true,
          isEnabled: true,
          hasFocusAction: true,
          hasTapAction: true,
        ),
      );
      r.accepted = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.tap(start, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(r.diagnosticStarts, 1);
      final time = DateTime.utc(2026, 12, 24);
      final a = OperationSnapshot(
        generation: 1,
        attemptId: 1,
        done: true,
        runId: 'original',
        coreCleanup: CleanupState.succeeded,
        hostCleanup: CleanupState.succeeded,
        aggregate: CleanupState.succeeded,
        coreDoneObserved: true,
        observerCleanupComplete: true,
        observedAt: time,
        summary: const PingSummary(
          reason: LogicalReason.responseTimeout,
          send: SendFacts(
            attempted: true,
            pendingAtTermination: false,
            deviceAcceptanceConfirmed: true,
          ),
          matchingPongObserved: false,
        ),
      );
      r.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          operation: a,
          diagnosticCleanup: DeviceRestriction.quarantined,
          restrictions: const {
            DeviceRestriction.quarantined,
            DeviceRestriction.ownership,
          },
        ),
      );
      r.accepted.complete();
      await tester.pump();
      expect(
        find.textContaining('No matching PONG was observed.'),
        findsOneWidget,
      );
      expect(find.textContaining('Local release unconfirmed.'), findsOneWidget);
      expect(
        find.textContaining('Resources confirmed released: true'),
        findsNothing,
      );
      expect(m.canStart, isFalse);
      r.observe(
        RuntimeSnapshot(
          generation: 1,
          sequence: 2,
          phase: RuntimePhase.ready,
          operation: a,
          restrictions: const {DeviceRestriction.ownership},
        ),
      );
      await tester.pump();
      expect(m.canStart, isFalse);
      expect(find.textContaining('Local cleanup finished.'), findsOneWidget);
      expect(
        find.textContaining('Resources confirmed released: true'),
        findsOneWidget,
      );
      r.observe(
        RuntimeSnapshot(
          generation: 1,
          sequence: 3,
          phase: RuntimePhase.ready,
          operation: a,
        ),
      );
      await tester.pump();
      expect(m.canStart, isTrue);
      expect(r.diagnosticStarts, 1);
      r.accepted = Completer<void>();
      await tester.tap(start);
      r.observe(
        const RuntimeSnapshot(
          generation: 1,
          sequence: 4,
          phase: RuntimePhase.ready,
          operation: OperationSnapshot(
            generation: 2,
            attemptId: 2,
            done: true,
            registration: SaveSnapshot(
              RecordingSaveState.notAttempted,
              false,
              null,
            ),
            logicalSave: SaveSnapshot(
              RecordingSaveState.notAttempted,
              false,
              null,
            ),
            cleanupSave: SaveSnapshot(
              RecordingSaveState.notAttempted,
              false,
              null,
            ),
          ),
        ),
      );
      r.accepted.complete();
      await tester.pump();
      expect(m.previousRun?.runId, 'original');
      expect(
        find.textContaining('Previous run · ${time.toIso8601String()}'),
        findsOneWidget,
      );
      expect(find.textContaining('Cleanup: not attempted ·'), findsOneWidget);
      expect(
        find.textContaining('Registration: not attempted'),
        findsOneWidget,
      );
      expect(r.diagnosticStarts, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'R07 old Start callbacks expire on selection, edits and navigation',
    (tester) async {
      selectTarget(tcpA);
      m.mode = ContentMode.text;
      m.content.text = '中文';
      final profiles = ProfilesEditor(r, invalidatePreview: m.storageChanged);
      addTearDown(profiles.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiagnosticsView(
              model: m,
              profiles: profiles,
              chooseDevice: () {},
            ),
          ),
        ),
      );
      final start = find.widgetWithText(FilledButton, 'Start and record');
      VoidCallback capture() => tester.widget<FilledButton>(start).onPressed!;
      final selected = capture();
      selectTarget(tcpB);
      selectTarget(tcpA);
      selected();
      expect(r.diagnosticStarts, 0);
      await tester.pump();
      final edited = capture();
      m.content.text = '中文🙂';
      m.content.text = '中文';
      edited();
      expect(r.diagnosticStarts, 0);
      await tester.pump();
      final left = capture();
      await tester.pumpWidget(const SizedBox.shrink());
      left();
      expect(r.diagnosticStarts, 0);
      expect(m.content.text, '中文');
    },
  );
  for (final (firstTarget, nextTarget) in [
    (usb, tcpA),
    (tcpA, usb),
    (tcpA, tcpB),
  ]) {
    for (final observed in [false, true]) {
      test(
        'late admission preserves identity ${firstTarget.kind}/${nextTarget.kind}, observed=$observed',
        () async {
          selectTarget(firstTarget);
          m.mode = ContentMode.text;
          m.content.text = 'first';
          final first = m.startDiagnostic();
          final previousRequest = m.frozenRequest;
          r.snapshot = const RuntimeSnapshot(
            generation: 1,
            phase: RuntimePhase.ready,
            operation: OperationSnapshot(
              generation: 1,
              attemptId: 1,
              done: true,
            ),
          );
          r.accepted.complete();
          await first;
          final previousResult = m.attempt;
          selectTarget(nextTarget);
          m.content.text = 'second';
          r.accepted = Completer<void>();
          final next = m.startDiagnostic();
          expect(m.attempt, null);
          expect(m.attemptTarget, firstTarget);
          selectTarget(TcpTarget(host: 'C.EXAMPLE.', port: 8003));
          await m.cancelDiagnostic();
          expect(r.cancels, [2]);
          r.snapshot = RuntimeSnapshot(
            generation: 1,
            phase: RuntimePhase.fault,
            operation: observed
                ? const OperationSnapshot(generation: 2, attemptId: 2)
                : previousResult,
          );
          r.accepted.completeError(
            const RuntimeFault(host: CoordinationFault.requestUnknown),
          );
          await next;
          expect(m.handle!.id, 2);
          expect(m.frozenTarget, nextTarget);
          expect(r.capturedTarget, nextTarget);
          expect(m.frozenRequest, isNot(same(previousRequest)));
          expect(m.attemptTarget, observed ? nextTarget : firstTarget);
          if (observed) {
            expect(m.attempt!.attemptId, 2);
          } else {
            expect(m.attempt, same(previousResult));
          }
          m.content.text = 'third';
          expect(m.canStart, false);
          expect(
            (m.frozenRequest as PingParameterRequest).content,
            'second'.codeUnits,
          );
          expect(m.actionFailure!.host, CoordinationFault.requestUnknown);
        },
      );
    }
  }
  test('a late Cancel failure cannot overwrite the following Start', () async {
    selectTarget(tcpA);
    final first = m.startDiagnostic();
    r.cancelReply = Completer<void>();
    final cancel = m.cancelDiagnostic();
    expect(r.cancels, [1]);
    r.observe(
      const RuntimeSnapshot(
        generation: 1,
        phase: RuntimePhase.ready,
        operation: OperationSnapshot(generation: 8, attemptId: 1, done: true),
      ),
    );
    r.accepted.complete();
    await first;
    selectTarget(tcpB);
    r.accepted = Completer<void>();
    final second = m.startDiagnostic();
    r.cancelReply!.completeError(
      const RuntimeFault(host: CoordinationFault.staleRequest),
    );
    await cancel;
    expect(m.cancelFailure, isNull);
    expect(m.canCancel, isTrue);
    expect(m.actionFailure, isNull);
    expect(m.frozenTarget, tcpB);
    r.accepted.complete();
    await second;
  });
  test(
    'a retired runtime generation cannot label a reused attempt ID',
    () async {
      selectTarget(tcpA);
      final old = m.startDiagnostic();
      r.observe(
        const RuntimeSnapshot(
          generation: 2,
          phase: RuntimePhase.ready,
          operation: OperationSnapshot(generation: 8, attemptId: 1, done: true),
        ),
      );
      r.accepted.completeError(
        const RuntimeFault(host: CoordinationFault.requestUnknown),
      );
      await old;
      expect(m.handle, isNull);
      expect(m.matchingAttempt, isNull);
      expect(m.attemptTarget, isNull);
      expect(m.actionFailure, isNull);
      expect(m.canCancel, isFalse);
      expect(r.cancels, isEmpty);
    },
  );
  testWidgets(
    'navigation and History preserve a registered run through cleanup and the next rejection',
    (tester) async {
      final quit = DraftQuitCoordinator(r);
      addTearDown(quit.disposeEditors);
      final model = quit.diagnostics;
      quit.device.selectMode(DeviceConnectionMode.tcp);
      quit.device.host.text = tcpA.host;
      quit.device.port.text = '${tcpA.port}';
      model.mode = ContentMode.hex;
      model.content.text = '0080ff';
      Future<void> showDiagnostics() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiagnosticsPanel(coordinator: quit, chooseDevice: () {}),
          ),
        ),
      );
      final start = find.widgetWithText(FilledButton, 'Start and record');
      final read = find.text('Read this run from history');
      await showDiagnostics();
      r.accepted = Completer<void>();
      final first = model.startDiagnostic();
      await tester.pump();
      expect(find.textContaining('Start request submitted'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(read, findsNothing);
      expect((model.frozenRequest as PingParameterRequest).content, [
        0,
        128,
        255,
      ]);

      const ping = PingSummary(
        reason: LogicalReason.completed,
        matchingPongObserved: true,
        exactContentValidated: true,
        roundTripSucceeded: true,
        applicationRttUs: 150,
      );
      final run = r.storedRun = historyRun(
        1,
        configuration: const PingConfiguration(
          budgets: ProfileBudgets(taskTimeoutSeconds: 10),
          sendChannelIndex: 3,
          receiveChannelIndex: 2,
          route: DiagnosticRoute(routeDescriptor: 255, pathByteCount: 0),
          maxEntries: 4,
          responseTimeoutSeconds: 2,
          contentByteLength: 3,
        ),
        result: ping,
      );
      final id = run.runId.value;
      OperationSnapshot result({required bool settled}) => OperationSnapshot(
        generation: 5,
        attemptId: 1,
        runId: id,
        registration: const SaveSnapshot(
          RecordingSaveState.committed,
          false,
          null,
        ),
        summary: ping,
        logicalSave: const SaveSnapshot(
          RecordingSaveState.committed,
          false,
          null,
        ),
        cleanupSave: settled
            ? const SaveSnapshot(
                RecordingSaveState.failed,
                true,
                CoreErrorCode.storageWriteFailed,
              )
            : const SaveSnapshot(RecordingSaveState.committed, false, null),
        coreCleanup: settled ? CleanupState.succeeded : CleanupState.pending,
        hostCleanup: CleanupState.succeeded,
        aggregate: settled ? CleanupState.succeeded : CleanupState.pending,
        coreDoneObserved: settled,
        observerCleanupComplete: settled,
        done: settled,
      );
      r.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          gate: DeviceGateState.occupied,
          operation: result(settled: false),
        ),
      );
      r.accepted.complete();
      await first;
      await tester.pumpWidget(const SizedBox.shrink());
      await showDiagnostics();
      expect(read, findsOneWidget);
      expect(find.textContaining('Round trip succeeded: true'), findsOneWidget);
      expect(find.textContaining('Cleanup save: committed'), findsOneWidget);
      expect(
        find.textContaining('Cleanup: saved (intermediate)'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Cleanup final cleanup: false'),
        findsOneWidget,
      );
      expect(find.text('Device gate: occupied'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);

      r.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          operation: result(settled: true),
        ),
      );
      await tester.pump();
      expect(find.text('Device gate: free'), findsOneWidget);
      expect(find.textContaining('Cleanup save: failed'), findsOneWidget);
      expect(find.textContaining('Cleanup: save failed ·'), findsOneWidget);
      expect(
        find.textContaining('Resources confirmed released: true'),
        findsOneWidget,
      );
      expect(find.textContaining('Round trip succeeded: true'), findsOneWidget);

      quit.device.host.text = tcpB.host;
      quit.device.port.text = '${tcpB.port}';
      model.changeOperation(DiagnosticOperation.respond);
      r.accepted = Completer<void>();
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      expect(model.starting, isFalse);
      expect(quit.device.selectedTarget, tcpB);
      expect(model.canStart, isTrue);
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
      await tester.tap(start, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(r.diagnosticStarts, 2);
      expect(read, findsNothing);
      r.accepted.completeError(
        const RuntimeFault(host: CoordinationFault.commandPathUnverified),
      );
      await tester.pump();
      expect(
        find.textContaining('could not verify the Companion command path'),
        findsOneWidget,
      );
      expect(find.text('Showing previous attempt 1.'), findsOneWidget);
      expect(
        find.text('Captured connection for attempt 1: TCP'),
        findsOneWidget,
      );
      expect(model.attemptTarget, tcpA);
      expect(model.frozenTarget, tcpB);
      expect(model.frozenRequest, isA<RespondParameterRequest>());
      expect(read, findsNothing);
      await tester.tap(find.text('Read the previous run from history'));
      await tester.pumpAndSettle();
      expect(r.reads, [id]);
      expect(quit.history.detail, same(run));
      expect(r.diagnosticStarts, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('BLE admission timeout does not imply Commit was unsent', (
    tester,
  ) async {
    d.selectMode(DeviceConnectionMode.ble);
    m.actionFailure = const RuntimeFault(
      host: CoordinationFault.bleAdmissionTimeout,
    );
    final profiles = ProfilesEditor(r, invalidatePreview: m.storageChanged);
    addTearDown(profiles.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsView(
            model: m,
            profiles: profiles,
            chooseDevice: () {},
          ),
        ),
      ),
    );

    expect(
      find.text('BLE Start timed out before the diagnostic was admitted.'),
      findsOneWidget,
    );
    final start = find.widgetWithText(FilledButton, 'Start and record');
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
  });
  testWidgets('TCP result stays visible with an unknown Start acknowledgment', (
    tester,
  ) async {
    selectTarget(tcpA);
    await tester.runAsync(() async {
      r.accepted = Completer<void>();
      final first = m.startDiagnostic();
      r.snapshot = const RuntimeSnapshot(
        generation: 1,
        phase: RuntimePhase.ready,
        operation: OperationSnapshot(generation: 1, attemptId: 1, done: true),
      );
      r.accepted.completeError(
        const RuntimeFault(host: CoordinationFault.requestUnknown),
      );
      await first;
    });
    final profiles = ProfilesEditor(r, invalidatePreview: () {});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsView(
            model: m,
            profiles: profiles,
            chooseDevice: () {},
          ),
        ),
      ),
    );
    expect(find.text('The Start acknowledgment is unknown.'), findsOneWidget);
    expect(find.text('Selected connection: TCP'), findsOneWidget);
    expect(find.text('Captured connection for attempt 1: TCP'), findsOneWidget);
    expect(find.textContaining(tcpA.host), findsNothing);
    expect(find.textContaining('${tcpA.port}'), findsNothing);
    selectTarget(usb);
    await tester.pump();
    expect(find.text('Selected session port:  exact '), findsOneWidget);
    expect(find.text('Captured connection for attempt 1: TCP'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    profiles.dispose();
  });
  testWidgets(
    'real mouse pointer-down preserves marked content before Start and menus',
    (tester) async {
      select();
      m.mode = ContentMode.text;
      final profiles = ProfilesEditor(r, invalidatePreview: () {});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiagnosticsView(
              model: m,
              profiles: profiles,
              chooseDevice: () {},
            ),
          ),
        ),
      );
      final field = find.byKey(const ValueKey('diagnostic-content'));
      await tester.tap(field);
      await tester.pump();
      const editing = TextEditingValue(
        text: 'zhongwen',
        selection: TextSelection.collapsed(offset: 8),
        composing: TextRange(start: 0, end: 8),
      );
      tester.testTextInput.updateEditingValue(editing);
      await tester.pump();
      final editable = tester.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      for (final target in [
        find.text('Start and record'),
        find.byKey(const ValueKey('diagnostic-operation')),
        find.byKey(const ValueKey('diagnostic-profile')),
        find.byKey(const ValueKey('diagnostic-content-mode')),
      ]) {
        await tester.tap(target, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(m.content.value, editing);
        expect(editable.focusNode.hasFocus, true);
        expect(find.byType(PopupMenuItem<Object>), findsNothing);
      }
      expect(r.diagnosticStarts, 0);
      expect(r.enumerations, 0);
      await tester.pumpWidget(const SizedBox());
      profiles.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  for (final operation in [
    DiagnosticOperation.ping,
    DiagnosticOperation.respond,
  ]) {
    testWidgets(
      'override collapse defers live composition before rebuild: ${operation.name}',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final runtime = DraftRuntime();
        final quit = DraftQuitCoordinator(runtime);
        final model = quit.diagnostics;
        model.changeOperation(operation);
        model.form.explicit.add(ParameterField.requestTimeoutSeconds);
        final controller =
            model.form.inputs[ParameterField.requestTimeoutSeconds]!;
        controller.text = '5';
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          quit.disposeEditors();
          await runtime.states.close();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DiagnosticsView(
                model: model,
                profiles: quit.profiles,
                chooseDevice: () {},
              ),
            ),
          ),
        );
        final header = find.text('Invocation field overrides');
        final field = find.byKey(
          const ValueKey('diagnostic-requestTimeoutSeconds'),
        );
        await tester.tap(header, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await tester.tap(field, kind: PointerDeviceKind.mouse);
        await tester.pump();
        final element = tester.element(field);
        final editable = tester.widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        );
        const editing = TextEditingValue(
          text: '51',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: 2),
        );
        tester.testTextInput.updateEditingValue(editing);
        final before = controller.value;
        // Do not pump: the header must read live composition, not a build-time
        // enabled value from before this input-method update.
        await tester.tap(header, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(field, findsOneWidget);
        expect(tester.element(field), same(element));
        expect(controller.value, same(before));
        expect(editable.focusNode.hasFocus, true);
        expect(model.composing, true);
        expect(
          find.text('Finish composing text before changing this choice.'),
          findsOneWidget,
        );
        Future<Never> noPrompt({required bool unknown}) async =>
            throw StateError('No leave prompt expected');
        expect(await quit.leaveCurrent(noPrompt), false);
        expect(await quit.requestQuit(), false);
        expect(runtime.begins, 0);
        expect(runtime.shutdowns, 0);

        // Exercise both committing and canceling marked input before collapse.
        final resolved = operation == DiagnosticOperation.ping ? '51' : '5';
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: resolved,
            selection: TextSelection.collapsed(offset: resolved.length),
          ),
        );
        await tester.pumpAndSettle();
        expect(model.composing, false);
        await tester.tap(header, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(controller.text, resolved);
        expect(model.composing, false);
        await tester.tap(header, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(field, findsOneWidget);
        expect(controller.text, resolved);
        expect(await quit.leaveCurrent(noPrompt), true);
        expect(await quit.requestQuit(), true);
        expect(runtime.shutdowns, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }
  for (final (kind, written) in [
    (FailureKind.requestTimeout, false),
    (FailureKind.requestTimeout, true),
    (FailureKind.transport, false),
    (FailureKind.deviceRejected, false),
  ]) {
    test(
      'PING preserves an early OK without confirming acceptance on ${kind.name} (written=$written)',
      () {
        final ping = PingSummary(
          reason: LogicalReason.sendFailed,
          stage: DiagnosticStage.sending,
          send: SendFacts(
            attempted: true,
            pendingAtTermination: false,
            dispatched: true,
            localWriteCompleted: written,
            localOkObserved: true,
            deviceAcceptanceConfirmed: false,
            commandFailure: CommandFailureFacts(
              commandOpcode: 0x3e,
              dispatched: true,
              localWriteCompleted: written,
              matchingResponseObserved: true,
              sessionFailure: SessionFailureSummary(
                kind: kind,
                stage: SessionStage.ready,
                commandOpcode: 0x3e,
              ),
            ),
          ),
        );
        final result = diagnosticResult(ping);
        expect(result, contains('A matching OK was observed.'));
        expect(result.contains('ERR'), kind == FailureKind.deviceRejected);
        expect(result.contains('The local write completed.'), written);
        expect(
          result.contains('Local write completion is unconfirmed.'),
          !written,
        );
        expect(result, contains('Device acceptance is unknown.'));
        expect(result, contains('Review the original run in History.'));
      },
    );
  }

  test('a queue read ERR cannot be attributed to a pending send', () {
    const ping = PingSummary(
      send: SendFacts(
        attempted: true,
        dispatched: true,
        pendingAtTermination: false,
        deviceAcceptanceConfirmed: false,
        localOkObserved: false,
        commandFailure: CommandFailureFacts(
          commandOpcode: 0x3e,
          dispatched: true,
          localWriteCompleted: true,
          matchingResponseObserved: false,
          sessionFailure: SessionFailureSummary(
            kind: FailureKind.deviceRejected,
            stage: SessionStage.ready,
            commandOpcode: 0x0a,
          ),
        ),
      ),
    );
    expect(
      diagnosticResult(ping),
      'The send was dispatched. Device acceptance is unknown.',
    );
  });

  testWidgets(
    'nullable PING and zero responder render distinct facts without invented RTT',
    (tester) async {
      const ping = PingSummary(
        reason: LogicalReason.sendFailed,
        matchingPongObserved: true,
        exactContentValidated: true,
        roundTripSucceeded: false,
        firstMatchingPongElapsedUs: 123,
        matchingPongDuplicates: 0,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DiagnosticOutcomes(
                value: OperationSnapshot(generation: 1, summary: ping),
              ),
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Successful application RTT (µs): Not observed'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Matching PONG duplicates: 0'),
        findsOneWidget,
      );
      expect(
        logicalFacts(
          const RespondSummary(
            reason: LogicalReason.completed,
            responseAttempts: 0,
          ),
        ).toString(),
        contains('(Response attempts, 0)'),
      );
    },
  );
}
