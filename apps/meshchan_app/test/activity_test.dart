import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/diagnostics/model.dart';
import 'package:meshchan_app/diagnostics/outcomes.dart';
import 'package:meshchan_app/diagnostics/view.dart';
import 'package:meshchan_app/profiles/editor.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshchan_core/meshchan_core.dart';
import 'package:meshcore_link/meshcore_link.dart' show TcpTarget;

import 'diagnostics_test.dart' show DiagnosticRuntime;

void main() {
  testWidgets(
    'A retained confirmation cannot switch to a later choice in the same dialog',
    (tester) async {
      final runtime = DiagnosticRuntime()..ack = Completer<void>();
      final device = DeviceModel(runtime);
      addTearDown(() async {
        device.dispose();
        await runtime.states.close();
      });
      device.selectMode(DeviceConnectionMode.tcp);
      device.host.text = 'device.invalid';
      device.port.text = '1234';
      final check = device.check();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: device)),
        ),
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Stop and switch…');
      await tap('Manual USB');
      final stale = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Stop and switch'),
          )
          .onPressed!;
      await tap('Back');
      await tap('Manual TCP');
      stale();
      await tester.pumpAndSettle();
      expect(device.switchDestination, isNull);
      expect(runtime.cancels, isEmpty);
      await tap('Stop and switch');
      expect(runtime.cancels, [1]);
      expect(device.switchDestination, 'Manual TCP');
      runtime.ack!.complete();
      await check;
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Both pages follow the admitted kind, parent and lease across reused numbers',
    (tester) async {
      final runtime = DiagnosticRuntime();
      final device = DeviceModel(runtime);
      final diagnostics = DiagnosticsModel(runtime, device);
      final profiles = ProfilesEditor(
        runtime,
        invalidatePreview: diagnostics.storageChanged,
      );
      addTearDown(() async {
        profiles.dispose();
        diagnostics.dispose();
        device.dispose();
        await runtime.states.close();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      const secret = 'private-target.invalid';
      device.selectMode(DeviceConnectionMode.tcp);
      device.host.text = secret;
      device.port.text = '4242';
      final target = device.selectedTarget! as TcpTarget;
      final previous = DeviceCheckSnapshot(
        id: 1,
        lease: 9,
        target: target,
        options: const DeviceCheckOptions(retryTemporaryDns: true),
        settled: true,
        gateReleased: true,
      );
      final retry = CheckRetryStatus(1, 1, [], null, RetryEnd.success);
      runtime.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          deviceCheck: previous,
          retry: retry,
        ),
      );
      runtime.accepted = Completer<void>();
      final start = diagnostics.startDiagnostic();
      device.host.text = 'new.invalid';
      device.host.text = secret;
      Future<void> checkPages(String expected) async {
        for (final size in [const Size(800, 600), const Size(1100, 850)]) {
          tester.view.physicalSize = size;
          for (final onDevice in [true, false]) {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: onDevice
                      ? DeviceView(model: device)
                      : DiagnosticsView(
                          model: diagnostics,
                          profiles: profiles,
                          chooseDevice: () {},
                        ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.textContaining(expected), findsOneWidget);
            if (runtime.snapshot.retry == retry) {
              final result = find.text('Attempt 1 of 3 succeeded.');
              if (onDevice) {
                expect(result, findsOneWidget);
                expect(
                  tester.getTopLeft(result).dy,
                  greaterThan(
                    tester.getTopLeft(find.text('Previous Check')).dy,
                  ),
                );
              } else {
                expect(result, findsNothing);
              }
            }
            expect(find.text('Not connected'), findsNothing);
            if (!onDevice) expect(find.textContaining(secret), findsNothing);
            expect(tester.takeException(), isNull);
          }
        }
      }

      await checkPages('Start request submitted. Waiting for admission.');
      runtime.accepted.complete();
      await start;
      await checkPages('Start acknowledged. Waiting for its operation.');
      const ping = OperationSnapshot(
        generation: 10,
        attemptId: 1,
        summary: PingSummary(
          reason: LogicalReason.responseTimeout,
          matchingPongObserved: false,
          send: SendFacts(
            attempted: true,
            pendingAtTermination: false,
            deviceAcceptanceConfirmed: true,
          ),
        ),
      );
      runtime.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          gate: DeviceGateState.occupied,
          operation: ping,
          diagnosticCleanup: DeviceRestriction.busy,
          deviceCheck: previous,
          retry: retry,
        ),
      );
      await checkPages(
        'Runtime 1 · Ping 1 · TCP · Manual · Previous selection · Lease 10',
      );
      expect(
        find.textContaining('No matching PONG was observed.'),
        findsOneWidget,
      );
      const settled = OperationSnapshot(
        generation: 10,
        attemptId: 1,
        done: true,
        coreCleanup: CleanupState.succeeded,
        hostCleanup: CleanupState.succeeded,
        aggregate: CleanupState.succeeded,
        coreDoneObserved: true,
        observerCleanupComplete: true,
      );
      runtime.observe(
        const RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          operation: settled,
        ),
      );
      device.setRetryTemporaryDns(true);
      await device.check();
      runtime.observe(
        RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          operation: settled,
          deviceCheck: DeviceCheckSnapshot(
            id: 1,
            lease: 11,
            target: target,
            options: runtime.capturedOptions!,
            settled: true,
            gateReleased: true,
          ),
          retry: CheckRetryStatus(1, 1, [], const Duration(seconds: 1), null),
        ),
      );
      await checkPages('Runtime 1 · Check 1 · TCP · Manual · Lease 11');
      expect(find.textContaining('Retry delay: 1 second.'), findsOneWidget);
      expect(device.canCheck || diagnostics.canStart, isFalse);
      expect(
        (runtime.starts, runtime.diagnosticStarts, runtime.enumerations),
        (1, 1, 0),
      );
      expect(runtime.cancels, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('An intermediate cleanup commit never supplies the final receipt', () {
    const value = OperationSnapshot(
      generation: 8,
      cleanupSave: SaveSnapshot(RecordingSaveState.committed, false, null),
      logicalSave: SaveSnapshot(
        RecordingSaveState.failed,
        false,
        CoreErrorCode.storageWriteFailed,
      ),
    );
    for (final exited in [false, true]) {
      final status = diagnosticSettlement(
        value,
        DeviceRestriction.busy,
        workerExited: exited,
      );
      expect(status, contains('Result: save failed'));
      expect(status, contains('Cleanup: saved (intermediate)'));
      expect(
        status,
        contains(
          exited
              ? 'Final cleanup save unknown.'
              : 'Waiting for the final cleanup save.',
        ),
      );
    }
  });
}
