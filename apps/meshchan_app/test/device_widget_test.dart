import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/device/model.dart';
import 'package:meshchan_app/device/view.dart';
import 'package:meshchan_app/drafts/quit_coordinator.dart';
import 'package:meshchan_app/runtime/controller.dart';
import 'package:meshchan_app/runtime/protocol.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../tool/device_fixture.dart';

class DeviceRuntime implements AppRuntime {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
  @override
  RuntimeSnapshot snapshot = const RuntimeSnapshot(
    generation: 1,
    phase: RuntimePhase.ready,
  );
  final states = StreamController<RuntimeSnapshot>.broadcast(sync: true);
  @override
  Stream<RuntimeSnapshot> get changes => states.stream;
  int enumerations = 0, starts = 0;
  final cancels = <int>[];
  List<SerialPortDescription> ports = const [];
  DeviceFailure? failure;
  Completer<void>? ack;
  Completer<void>? cancelAck;
  ConnectionTarget? capturedTarget;
  DeviceCheckOptions? capturedOptions;
  @override
  Future<DevicePortsValue> refreshDevicePorts(int generation) async {
    enumerations++;
    return DevicePortsValue(generation, ports, failure: failure);
  }

  @override
  DeviceCheckHandle startDeviceCheck(
    ConnectionTarget target,
    DeviceCheckOptions options, {
    SavedSource? source,
  }) {
    starts++;
    capturedTarget = target;
    capturedOptions = options;
    return DeviceCheckHandle(
      snapshot.generation,
      starts,
      ack?.future ?? Future.value(),
    );
  }

  @override
  Future<void> cancelDeviceCheck(DeviceCheckKey key) async {
    cancels.add(key.id);
    await cancelAck?.future;
  }
}

void main() {
  late DeviceRuntime runtime;
  late DeviceModel model;
  setUp(() {
    runtime = DeviceRuntime();
    model = DeviceModel(runtime);
  });
  tearDown(() async {
    model.dispose();
    await runtime.states.close();
  });
  test('no implicit enumeration/selection; empty, partial, stale and disappeared paths', () async {
    expect(runtime.enumerations, 0);
    expect(model.selected, null);
    expect(model.options!.requestSeconds, 5);
    expect(model.options!.initializationSeconds, 15);
    expect(model.options!.startupMilliseconds, 0);
    await model.check();
    expect(runtime.starts, 0);
    await model.refresh();
    expect(model.listed, true);
    expect(model.ports, isEmpty);
    runtime.ports = const [
      SerialPortDescription(
        path: ' A ',
        transport: 'USB',
        usbVid: 1,
        usbPid: 2,
      ),
      SerialPortDescription(path: 'B', warning: 'partial'),
    ];
    await model.refresh();
    expect(model.selected, null);
    model.select(' A ');
    expect(model.selected, ' A ');
    runtime.failure = const DeviceFailure('enumerationFailed');
    await model.refresh();
    expect(model.stale, true);
    expect(model.ports.length, 2);
    await model.check();
    expect(runtime.starts, 0);
    runtime.failure = null;
    runtime.ports = const [SerialPortDescription(path: 'B')];
    await model.refresh();
    expect(model.selected, null);
    expect(model.stale, false);
  });
  test('raw integer validation, bounds and exact cross constraint', () {
    for (final invalid in ['', ' ', '-1', '+1', '1.5', '1e2', '86401', '0']) {
      model.request.text = invalid;
      expect(model.options, null, reason: invalid);
      expect(model.request.text, invalid);
    }
    model.request.text = '86400';
    model.initialization.text = '86400';
    model.startup.text = '86399999';
    expect(model.options, isNotNull);
    model.startup.text = '86400000';
    expect(model.options, null);
    model.initialization.text = '15';
    model.startup.text = '15000';
    expect(model.options, null);
    model.startup.text = '14999';
    expect(model.options, isNotNull);
    model.initialization.text = '0';
    expect(model.options, null);
  });
  test(
    'TCP preserves host and port text and validates the whole input',
    () async {
      model.selectMode(DeviceConnectionMode.tcp);
      model.port.text = '${'0' * 128}65535';
      for (final host in [
        'Example.TEST.',
        'Local',
        'xn--bcher-kva.example',
        '127.0.0.1',
        '2001:DB8::BAD',
      ]) {
        model.host.text = host;
        expect(model.selectedTarget, TcpTarget(host: host, port: 65535));
        expect(model.tcpInput.hostError, isNull);
        expect(model.tcpInput.portError, isNull);
      }
      for (final host in [
        '',
        'https://example.test',
        'user@example.test',
        '[::1]',
        'fe80::1%en0',
        'bücher.example',
        'example.test ',
        'example.test\n',
        'example\u0000.test',
      ]) {
        model.host.text = host;
        expect(model.selectedTarget, isNull, reason: host);
        expect(model.tcpInput.hostError, isNotNull);
        expect(model.host.text, host);
        await model.check();
      }
      model.host.text = 'Valid.TEST.';
      for (final port in [
        '',
        '0',
        '65536',
        '+1',
        '-1',
        '0x50',
        '1.0',
        '80 ',
        ' 80',
        '80\r',
        '80\n',
        '１２',
        '٩',
        '9' * 128,
      ]) {
        model.port.text = port;
        expect(model.selectedTarget, isNull, reason: port);
        expect(model.tcpInput.portError, isNotNull);
        expect(model.port.text, port);
        await model.check();
      }
      expect(runtime.starts, 0);
      expect(runtime.enumerations, 0);
    },
  );

  testWidgets('TCP retry consent follows one selection and one Check', (
    tester,
  ) async {
    const label = 'Retry temporary DNS failures for this check';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    expect(find.text(label), findsNothing);
    model.selectMode(DeviceConnectionMode.tcp);
    model.host.text = 'local.invalid';
    model.port.text = '80';
    await tester.pumpAndSettle();
    final control = find.text(label);
    Future<void> enable() async {
      expect(model.retryTemporaryDns, isFalse);
      await tester.pumpAndSettle();
      await tester.ensureVisible(control);
      await tester.tap(control, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(model.retryTemporaryDns, isTrue);
    }

    await enable();
    model.host.selection = const TextSelection.collapsed(offset: 1);
    model.request.text = '4';
    expect(model.options!.retryTemporaryDns, isTrue);
    model.host.text = 'other.invalid';
    model.host.text = 'local.invalid';
    await enable();
    model.port.text = '080';
    model.port.text = '80';
    await enable();
    model.selectMode(DeviceConnectionMode.usb);
    model.selectMode(DeviceConnectionMode.tcp);
    expect(model.options!.retryTemporaryDns, isFalse);
    await tester.pumpAndSettle();
    final startup = find.byType(TextField).last;
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(model.options!.retryTemporaryDns, isTrue);
    expect(runtime.starts, 0);
    expect(runtime.enumerations, 0);
    await model.check();
    expect(runtime.capturedOptions!.retryTemporaryDns, isTrue);
    expect(model.retryTemporaryDns, isFalse);
    await model.check();
    expect(runtime.capturedOptions!.retryTemporaryDns, isFalse);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test(
    'TCP Check freezes inputs and starts independently of USB metadata',
    () async {
      model.selectMode(DeviceConnectionMode.tcp);
      model.host.text = 'A.EXAMPLE.';
      model.port.text = '00080';
      runtime.ack = Completer<void>();
      final started = model.check();
      model.host.text = 'B.EXAMPLE.';
      model.port.text = '81';
      model.request.text = '9';
      await model.cancel();
      await model.check();
      expect(runtime.enumerations, 0);
      expect(runtime.starts, 1);
      expect(runtime.cancels, [1]);
      expect(runtime.capturedTarget, TcpTarget(host: 'A.EXAMPLE.', port: 80));
      expect(runtime.capturedOptions!.requestSeconds, 5);
      runtime.ack!.complete();
      await started;
      await model.refresh();
      expect(model.ports, isEmpty);
      await model.check();
      runtime.failure = const DeviceFailure('enumerationFailed');
      await model.refresh();
      expect(model.stale, true);
      await model.check();
      expect(runtime.starts, 3);
      expect(runtime.capturedTarget, TcpTarget(host: 'B.EXAMPLE.', port: 81));
      expect(runtime.capturedOptions!.requestSeconds, 9);
    },
  );
  test('frozen A/options, B selection and cancel intent before ack', () async {
    runtime.ports = const [
      SerialPortDescription(path: ' A\t '),
      SerialPortDescription(path: 'B'),
    ];
    await model.refresh();
    model.select(' A\t ');
    runtime.ack = Completer<void>();
    final started = model.check();
    model.request.text = '9';
    model.select('B');
    await model.cancel();
    expect(runtime.cancels, [1]);
    expect(model.cancelRequested, 1);
    expect(runtime.capturedTarget, UsbSerialTarget(portPath: ' A\t '));
    expect(runtime.capturedOptions!.requestSeconds, 5);
    await model.check();
    expect(runtime.starts, 1);
    runtime.ack!.complete();
    await started;
  });
  test('invalid selected target leaves Check startup reusable', () async {
    runtime.ports = const [
      SerialPortDescription(path: ' \t '),
      SerialPortDescription(path: 'A\u0000B'),
      SerialPortDescription(path: 'valid'),
    ];
    await model.refresh();
    for (final port in runtime.ports.take(2)) {
      model.select(port.path);
      await model.check();
      expect(model.actionFailure?.host, CoordinationFault.invalidState);
      expect(model.starting, false);
      expect(model.handle, isNull);
      expect(runtime.starts, 0);
    }
    model.select('valid');
    await model.check();
    expect(model.actionFailure, isNull);
    expect(model.starting, false);
    expect(runtime.capturedTarget, UsbSerialTarget(portPath: 'valid'));
  });
  testWidgets('An open menu cannot select a path from a later Refresh', (
    tester,
  ) async {
    runtime.ports = const [SerialPortDescription(path: 'A')];
    await model.refresh();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    await tester.tap(find.widgetWithText(TextButton, 'Select a port'));
    await tester.pumpAndSettle();
    await model.refresh();
    await tester.tap(find.text('A').last);
    await tester.pumpAndSettle();
    expect(model.selectedTarget, isNull);
    model.select('A');
    expect(model.canCheck, isTrue);
    await model.refresh();
    expect(model.selectedTarget, isNull);
    expect(runtime.starts, 0);
  });

  testWidgets('USB port menu stays disabled until refresh recovers', (
    tester,
  ) async {
    runtime.ports = const [SerialPortDescription(path: 'A')];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    final menu = find.widgetWithText(TextButton, 'Select a port');
    Future<void> refresh() async {
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
    }

    await refresh();
    expect(tester.widget<TextButton>(menu).enabled, isTrue);
    runtime.failure = const DeviceFailure('enumerationFailed');
    await refresh();
    expect(find.textContaining('Previous metadata is stale'), findsOneWidget);
    expect(find.textContaining('A\nDescription:'), findsOneWidget);
    expect(tester.widget<TextButton>(menu).enabled, isFalse);

    runtime.failure = null;
    runtime.ports = const [SerialPortDescription(path: 'B')];
    await refresh();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('B').last);
    await tester.pumpAndSettle();
    expect(model.selected, 'B');
  });
  testWidgets(
    'real controls show metadata, invalid raw text and composition guards',
    (tester) async {
      runtime.ports = const [
        SerialPortDescription(path: 'A', warning: 'partial'),
        SerialPortDescription(path: 'B'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(runtime.enumerations, 0);
      expect(find.text('Not connected'), findsOneWidget);
      expect(
        find.text('Bluetooth discovery is unavailable in this app.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(model.selected, null);
      expect(find.textContaining('Metadata warning: partial'), findsOneWidget);
      model.request.value = const TextEditingValue(
        text: 'zhongwen',
        composing: TextRange(start: 0, end: 8),
      );
      await tester.pump();
      await tester.tap(find.text('Select a port'));
      await tester.pump();
      expect(find.byType(PopupMenuItem<String>), findsNothing);
      expect(model.composing, true);
      model.request.value = const TextEditingValue(text: '5');
      await tester.pump();
      await tester.tap(find.text('Select a port'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A').last);
      await tester.pumpAndSettle();
      expect(model.selected, 'A');
      model.startup.text = '-1';
      await tester.pump();
      expect(model.startup.text, '-1');
      expect(model.inputError, isNotNull);
      expect(tester.takeException(), null);
    },
  );
  testWidgets(
    'focused Device inputs retain composition on mouse menu and refresh taps',
    (tester) async {
      runtime.ports = const [SerialPortDescription(path: 'A')];
      await model.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      await tester.pumpAndSettle();
      for (var index = 0; index < 3; index++) {
        final field = find.byType(TextField).at(index);
        await tester.ensureVisible(field);
        await tester.tap(field, kind: PointerDeviceKind.mouse);
        await tester.showKeyboard(field);
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'zhongwen',
            selection: TextSelection.collapsed(offset: 8),
            composing: TextRange(start: 0, end: 8),
          ),
        );
        await tester.pump();
        expect(
          tester
              .state<EditableTextState>(
                find.descendant(of: field, matching: find.byType(EditableText)),
              )
              .widget
              .focusNode
              .hasFocus,
          true,
          reason: 'before mouse index $index',
        );
        await tester.tap(
          find.text('Select a port'),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        final editable = tester.state<EditableTextState>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        );
        expect(
          editable.widget.focusNode.hasFocus,
          true,
          reason: 'after mouse index $index',
        );
        expect(
          model.inputs[index].value.composing,
          const TextRange(start: 0, end: 8),
        );
        expect(find.byType(PopupMenuItem<String>), findsNothing);
        await tester.tap(find.text('Refresh'), kind: PointerDeviceKind.mouse);
        await tester.pump();
        expect(
          editable.widget.focusNode.hasFocus,
          true,
          reason: 'after mouse index $index',
        );
        expect(runtime.enumerations, 1);
        model.inputs[index].value = TextEditingValue(
          text: ['5', '15', '0'][index],
        );
        await tester.pump();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  testWidgets(
    'TCP mode and Check respect marked inputs and keep layout usable',
    (tester) async {
      tester.view.physicalSize = const Size(440, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      await tester.tap(
        find.text('Connection: USB'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('TCP'));
      await tester.pumpAndSettle();
      expect(find.text('Refresh'), findsNothing);
      expect(
        find.text('Enter a decimal port from 1 to 65535.'),
        findsOneWidget,
      );
      final host = find.widgetWithText(TextField, 'Host');
      final port = find.widgetWithText(TextField, 'Port');
      await tester.enterText(host, '2001:DB8::1');
      await tester.enterText(port, '434\n');
      await tester.pump();
      expect(model.port.text, '434\n');
      expect(model.selectedTarget, isNull);
      await tester.enterText(port, '00434');
      await tester.pumpAndSettle();
      expect(
        find.text('Selected target: TCP [2001:DB8::1]:434'),
        findsOneWidget,
      );
      for (final (field, controller) in [
        (host, model.host),
        (port, model.port),
      ]) {
        await tester.tap(field, kind: PointerDeviceKind.mouse);
        await tester.showKeyboard(field);
        final original = controller.value;
        final marked = original.copyWith(
          composing: TextRange(start: 0, end: original.text.length),
        );
        tester.testTextInput.updateEditingValue(marked);
        await tester.pump();
        final editable = tester.widget<EditableText>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        );
        for (final button in [
          'Connection: TCP',
          'Retry temporary DNS failures for this check',
          'Check device',
        ]) {
          await tester.ensureVisible(find.text(button));
          await tester.pumpAndSettle();
          final pointer = await tester.startGesture(
            tester.getCenter(find.text(button)),
            kind: PointerDeviceKind.mouse,
          );
          expect(editable.focusNode.hasFocus, true);
          expect(controller.value, marked);
          await pointer.up();
          await tester.pumpAndSettle();
          expect(editable.focusNode.hasFocus, true);
          expect(controller.value, marked);
          expect(
            find.byType(PopupMenuItem<DeviceConnectionMode>),
            findsNothing,
          );
        }
        tester.testTextInput.updateEditingValue(original);
        await tester.ensureVisible(host);
        await tester.pump();
      }
      expect(runtime.starts, 0);
      expect(runtime.enumerations, 0);
      await tester.ensureVisible(find.text('Check device'));
      await tester.tap(
        find.text('Check device'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(runtime.capturedTarget, TcpTarget(host: '2001:DB8::1', port: 434));
      expect(runtime.starts, 1);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  testWidgets('E05 browsing destinations leaves Check authorization intact', (
    tester,
  ) async {
    model.selectMode(DeviceConnectionMode.tcp);
    model.host.text = 'device.example';
    model.port.text = '434';
    runtime.ack = Completer<void>();
    final check = model.check();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    final entry = find.text('Stop and switch…');
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual USB'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Manual USB'), findsNothing);
    expect(runtime.cancels, isEmpty);
    expect(runtime.starts, 1);
    expect(runtime.enumerations, 0);
    expect(model.mode, DeviceConnectionMode.tcp);
    runtime.ack!.complete();
    await check;
  });
  testWidgets('pending Check still accepts Cancel after the view is rebuilt', (
    tester,
  ) async {
    model.selectMode(DeviceConnectionMode.tcp);
    model.host.text = 'device.example';
    model.port.text = '434';
    runtime.snapshot = RuntimeSnapshot(
      generation: 1,
      phase: RuntimePhase.ready,
      deviceCheck: DeviceCheckSnapshot(
        id: 99,
        target: TcpTarget(host: 'previous.example', port: 434),
        options: const DeviceCheckOptions(),
        settled: true,
      ),
    );
    final check = find.text('Check device');
    final cancel = find.widgetWithText(TextButton, 'Cancel check');
    Future<void> showDevice() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    await showDevice();
    expect(
      find.textContaining('Check 99 · TCP previous.example'),
      findsOneWidget,
    );
    runtime.ack = Completer<void>();
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pump();
    expect(
      find.textContaining('Check 99 · TCP previous.example'),
      findsNothing,
    );
    expect(
      find.text('Check requested. Waiting for admission…'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await showDevice();
    await tester.ensureVisible(cancel);
    final staleCancel = tester.widget<TextButton>(cancel).onPressed!;
    await tester.tap(cancel);
    await tester.pump();
    expect(
      find.text('Cancel requested. Waiting for the Check to respond…'),
      findsOneWidget,
    );
    expect(runtime.cancels, [1]);
    expect(tester.widget<TextButton>(cancel).onPressed, isNull);
    runtime.ack!.completeError(
      const RuntimeFault(host: CoordinationFault.bleAdmissionTimeout),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('preparation timed out'), findsOneWidget);
    expect(find.textContaining('Request status observed:'), findsOneWidget);
    final request = find.text('Previous Check request #1');
    expect(request, findsOneWidget);
    for (final message in [
      find.textContaining('preparation timed out'),
      find.text('Cancel was requested.'),
    ]) {
      expect(
        tester.getTopLeft(message).dy,
        greaterThan(tester.getTopLeft(request).dy),
      );
    }
    expect(find.text('Previous Check'), findsOneWidget);
    expect(
      find.textContaining('Check 99 · TCP previous.example'),
      findsOneWidget,
    );

    runtime.ack = Completer<void>();
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pump();
    expect(find.textContaining('preparation timed out'), findsNothing);
    staleCancel();
    expect(runtime.cancels, [1]);
    runtime.snapshot = RuntimeSnapshot(
      generation: 1,
      phase: RuntimePhase.ready,
      gate: DeviceGateState.occupied,
      deviceCheck: DeviceCheckSnapshot(
        id: 2,
        target: TcpTarget(host: 'device.example', port: 434),
        options: const DeviceCheckOptions(),
        state: MeshCoreSessionState.closing,
        sessionCleanup: DeviceCleanup.pending,
      ),
    );
    runtime.states.add(runtime.snapshot);
    runtime.ack!.completeError(
      const RuntimeFault(host: CoordinationFault.requestUnknown),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('start acknowledgment is unknown'),
      findsOneWidget,
    );
    expect(find.textContaining('Session cleanup: pending'), findsOneWidget);
    expect(find.text('Not connected'), findsNothing);
    runtime.snapshot = RuntimeSnapshot(
      generation: 1,
      phase: RuntimePhase.fault,
      workerExited: true,
      deviceCheck: runtime.snapshot.deviceCheck,
    );
    runtime.states.add(runtime.snapshot);
    await tester.pump();
    expect(
      find.text('The Check start acknowledgment is unknown.'),
      findsOneWidget,
    );
    expect(find.text('Check result unknown.'), findsOneWidget);
  });
  testWidgets('late cleanup confirmation leaves retries stopped', (
    tester,
  ) async {
    model.selectMode(DeviceConnectionMode.tcp);
    model.host.text = 'owned.invalid';
    model.port.text = '434';
    model.setRetryTemporaryDns(true);
    await model.check();
    final retry = CheckRetryStatus(1, 1, [], null, RetryEnd.cleanup);
    void publish({required bool released, DeviceRestriction? hold}) {
      runtime.snapshot = RuntimeSnapshot(
        generation: 1,
        sequence: runtime.snapshot.sequence + 1,
        phase: RuntimePhase.ready,
        gate: released ? DeviceGateState.free : DeviceGateState.quarantined,
        retry: retry,
        checkCleanup: hold,
        deviceCheck: DeviceCheckSnapshot(
          id: 1,
          target: runtime.capturedTarget!,
          options: runtime.capturedOptions!,
          failure: const DeviceFailure(
            'transport',
            temporaryLookupFailure: true,
          ),
          resultObservedAt: DateTime.utc(2026),
          sessionCleanup: DeviceCleanup.succeeded,
          observerCleanup: DeviceCleanup.succeeded,
          settled: true,
          gateReleased: released,
        ),
      );
      runtime.states.add(runtime.snapshot);
    }

    publish(released: false, hold: DeviceRestriction.quarantined);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    final unconfirmed = find.textContaining('Cleanup unconfirmed. No retry.');
    expect(unconfirmed, findsOneWidget);
    publish(released: true, hold: DeviceRestriction.busy);
    await tester.pump();
    expect(unconfirmed, findsOneWidget);
    publish(released: true);
    await tester.pump();
    expect(unconfirmed, findsNothing);
    expect(
      find.textContaining('Cleanup confirmed later. No retry.'),
      findsOneWidget,
    );
    expect(find.text('Local cleanup finished.'), findsOneWidget);
    expect(runtime.starts, 1);
  });

  testWidgets(
    'R02 rejects old actions after edits, cleanup and selection changes',
    (tester) async {
      model.selectMode(DeviceConnectionMode.tcp);
      model.host.text = 'owned.invalid';
      model.port.text = '434';
      await model.check();
      void observe({
        required bool released,
        Set<DeviceRestriction> holds = const {},
      }) {
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          sequence: runtime.snapshot.sequence + 1,
          phase: RuntimePhase.ready,
          restrictions: holds,
          deviceCheck: DeviceCheckSnapshot(
            id: 1,
            target: runtime.capturedTarget!,
            options: runtime.capturedOptions!,
            failure: const DeviceFailure(
              'transport',
              temporaryLookupFailure: true,
            ),
            resultObservedAt: DateTime.utc(2026),
            submissions: 0,
            sessionCleanup: DeviceCleanup.succeeded,
            observerCleanup: released
                ? DeviceCleanup.succeeded
                : DeviceCleanup.pending,
            settled: released,
            gateReleased: released,
          ),
          gate: released ? DeviceGateState.free : DeviceGateState.occupied,
        );
        runtime.states.add(runtime.snapshot);
      }

      observe(released: false, holds: {DeviceRestriction.busy});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(find.text('Check finished. Waiting for cleanup.'), findsOneWidget);
      expect(model.canCheck, isFalse);
      observe(released: true);
      await tester.pump();
      expect(
        find.text('Host lookup failed. No command was sent.'),
        findsOneWidget,
      );
      VoidCallback again() => tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check again'),
          )
          .onPressed!;
      final beforeEdit = again();
      model.request.text = '6';
      model.request.text = '5';
      beforeEdit();
      await tester.pump();
      final beforeHold = again();
      observe(
        released: true,
        holds: {DeviceRestriction.ownership, DeviceRestriction.expired},
      );
      beforeHold();
      await tester.pump();
      expect(model.canCheck, isFalse);
      observe(released: true);
      beforeHold();
      await tester.pump();
      final beforeSwitch = again();
      model.host.text = 'other.invalid';
      model.host.text = 'owned.invalid';
      beforeSwitch();
      await tester.pump();
      expect(find.text('Check again'), findsNothing);
      expect(
        find.text('The last Check used a previous selection.'),
        findsOneWidget,
      );
      expect(model.canCheck, isTrue);
      expect(runtime.starts, 1);
    },
  );

  testWidgets(
    'Worker exit after Check admission ends the wait for device status',
    (tester) async {
      model.selectMode(DeviceConnectionMode.tcp);
      model.host.text = 'owned.invalid';
      model.port.text = '434';
      await model.check();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(
        find.text('Check accepted. Waiting for device status…'),
        findsOneWidget,
      );
      runtime.snapshot = const RuntimeSnapshot(
        generation: 1,
        phase: RuntimePhase.fault,
        workerExited: true,
      );
      runtime.states.add(runtime.snapshot);
      await tester.pump();
      expect(find.textContaining('Waiting for device status'), findsNothing);
      expect(find.text('Check result unknown.'), findsOneWidget);
    },
  );

  for (final target in [
    UsbSerialTarget(portPath: 'owned'),
    TcpTarget(host: 'owned.invalid', port: 434),
  ]) {
    for (final state in [
      MeshCoreSessionState.opening,
      MeshCoreSessionState.initializing,
    ]) {
      testWidgets(
        'Worker exit during ${target.kind.name} Check ${state.name}',
        (tester) async {
          final check = DeviceCheckSnapshot(
            id: 1,
            target: target,
            options: const DeviceCheckOptions(),
            state: state,
            sessionCleanup: DeviceCleanup.pending,
          );
          void publish(bool exited) {
            runtime.snapshot = RuntimeSnapshot(
              generation: 1,
              sequence: exited ? 2 : 1,
              phase: exited ? RuntimePhase.fault : RuntimePhase.ready,
              gate: DeviceGateState.occupied,
              workerExited: exited,
              deviceCheck: check,
            );
            runtime.states.add(runtime.snapshot);
          }

          publish(false);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: DeviceView(model: model)),
            ),
          );
          expect(find.text('Waiting for the Check result…'), findsOneWidget);
          publish(true);
          await tester.pump();
          expect(find.text('Waiting for the Check result…'), findsNothing);
          expect(find.text('Check result unknown.'), findsOneWidget);
          expect(find.text('Local cleanup is unconfirmed.'), findsOneWidget);
          expect(find.textContaining('Result observed:'), findsNothing);
          expect(find.text('Check again'), findsNothing);
        },
      );
    }
  }

  for (final (opcode, label, usb) in [
    (0x16, 'device query', false),
    (1, 'app start', false),
    (0x16, 'device query', true),
    (1, 'app start', true),
  ]) {
    testWidgets(
      'R05a identifies the unresolved $label without offering another Check (USB=$usb)',
      (tester) async {
        if (usb) {
          runtime.ports = const [SerialPortDescription(path: 'owned')];
          await model.refresh();
          model.select('owned');
        } else {
          model.selectMode(DeviceConnectionMode.tcp);
          model.host.text = 'owned.invalid';
          model.port.text = '434';
        }
        await model.check();
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          sequence: 1,
          phase: RuntimePhase.ready,
          restrictions: const {DeviceRestriction.ownership},
          deviceCheck: DeviceCheckSnapshot(
            id: 1,
            target: runtime.capturedTarget!,
            options: runtime.capturedOptions!,
            failure: DeviceFailure(
              'requestTimeout',
              stage: 'initializing',
              commandOpcode: opcode,
            ),
            resultObservedAt: DateTime.utc(2026),
            submissions: (opcode == 1 ? 2 : 1) * (usb ? 2 : 1),
            sessionCleanup: DeviceCleanup.succeeded,
            observerCleanup: DeviceCleanup.succeeded,
            settled: true,
            gateReleased: true,
          ),
        );
        runtime.states.add(runtime.snapshot);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: DeviceView(model: model)),
          ),
        );
        expect(
          find.textContaining(
            'Initialization timed out during the $label step.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Result observed:'), findsOneWidget);
        expect(find.text('Local cleanup finished.'), findsOneWidget);
        expect(find.text('Check again'), findsNothing);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Check device'),
              )
              .onPressed,
          isNull,
        );
        await model.check();
        expect(runtime.starts, 1);
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          sequence: 2,
          phase: RuntimePhase.fault,
          workerExited: true,
          deviceCheck: runtime.snapshot.deviceCheck,
        );
        runtime.states.add(runtime.snapshot);
        await tester.pump();
        expect(
          find.textContaining(
            'Initialization timed out during the $label step.',
          ),
          findsOneWidget,
        );
        expect(find.text('Local cleanup finished.'), findsOneWidget);
        expect(find.text('Check result unknown.'), findsNothing);
      },
    );
  }

  testWidgets('Tab focus is exposed on enabled Device Check controls', (
    tester,
  ) async {
    model.selectMode(DeviceConnectionMode.tcp);
    model.host.text = 'device.example';
    model.port.text = '434';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DeviceView(model: model)),
      ),
    );
    final startup = find.widgetWithText(
      TextField,
      'Startup delay (milliseconds)',
    );
    final check = find.bySemanticsLabel('Check device');
    final cancel = find.bySemanticsLabel('Cancel check');
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    // The TCP-only retry choice is the next enabled control.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(check),
      isSemantics(
        label: 'Check device',
        isButton: true,
        isFocusable: true,
        isFocused: true,
        hasEnabledState: true,
        isEnabled: true,
        hasFocusAction: true,
        hasTapAction: true,
      ),
    );

    runtime.ack = Completer<void>();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(runtime.starts, 1);
    await tester.ensureVisible(startup);
    await tester.tap(startup);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(cancel),
      isSemantics(
        label: 'Cancel check',
        isButton: true,
        isFocusable: true,
        isFocused: true,
        hasEnabledState: true,
        isEnabled: true,
        hasFocusAction: true,
        hasTapAction: true,
      ),
    );
    runtime.ack!.complete();
    await tester.pumpAndSettle();
  });

  for (final snapshotFirst in [false, true]) {
    testWidgets(
      'matching Cancel snapshot prevails with snapshotFirst=$snapshotFirst',
      (tester) async {
        model.selectMode(DeviceConnectionMode.tcp);
        model.host.text = 'device.example';
        model.port.text = '434';
        await model.check();
        void publish({required bool applied}) {
          runtime.snapshot = RuntimeSnapshot(
            generation: 1,
            phase: RuntimePhase.ready,
            gate: DeviceGateState.occupied,
            deviceCheck: DeviceCheckSnapshot(
              id: model.handle!.id,
              target: model.selectedTarget!,
              options: const DeviceCheckOptions(),
              cancellation: applied ? DeviceCheckCancellation.requested : null,
            ),
          );
          runtime.states.add(runtime.snapshot);
        }

        publish(applied: false);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: DeviceView(model: model)),
          ),
        );
        final received = find.text(
          'The Check received the cancellation request.',
        );
        final unknown = find.text(
          'Meshchan could not confirm that Cancel was received.',
        );
        runtime.cancelAck = Completer<void>();
        final cancellation = model.cancel();
        if (snapshotFirst) publish(applied: true);
        runtime.cancelAck!.completeError(
          const RuntimeFault(host: CoordinationFault.requestUnknown),
        );
        await cancellation;
        await tester.pump();
        expect(unknown, snapshotFirst ? findsNothing : findsOneWidget);
        expect(received, snapshotFirst ? findsOneWidget : findsNothing);
        publish(applied: true);
        await tester.pump();
        expect(received, findsOneWidget);
        expect(unknown, findsNothing);
      },
    );
  }

  testWidgets(
    'fault teardown preserves unknown results and prior Check cancellation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      final target = BleTarget(selectionId: 'stopped-before-session');
      for (final (reason, failure, result) in [
        (DeviceCheckCancellation.fault, null, 'The Check result is unknown.'),
        (
          DeviceCheckCancellation.fault,
          const DeviceFailure('canceled'),
          'The Check result is unknown.',
        ),
        (DeviceCheckCancellation.requested, null, 'Check canceled.'),
      ]) {
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.fault,
          deviceCheck: DeviceCheckSnapshot(
            id: 1,
            target: target,
            options: const DeviceCheckOptions(),
            cancellation: reason,
            failure: failure,
            settled: true,
            gateReleased: true,
          ),
        );
        runtime.states.add(runtime.snapshot);
        await tester.pump();
        expect(find.text(result), findsOneWidget);
        expect(
          find.text('The Check received the cancellation request.'),
          findsNothing,
        );
        expect(
          find.text('The Check’s device gate was released.'),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'BLE result time, historical information and release are independent',
    (tester) async {
      final ble = BleTarget(selectionId: 'selection-privacy-sentinel');
      final observed = DateTime.utc(2026, 12, 5, 1, 23, 45);
      final info = (await tester.runAsync(() async {
        final session = MeshCoreSession(transport: DeviceFixtureTransport());
        try {
          return DeviceInformation(await session.connect(), ble, observed);
        } finally {
          await session.close();
        }
      }))!;
      void publish({
        required int id,
        required DeviceGateState gate,
        required BleBridgeReleaseFact bridge,
        RuntimePhase phase = RuntimePhase.ready,
        bool released = false,
        DeviceInformation? result,
        DeviceFailure? failure,
      }) {
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          phase: phase,
          gate: gate,
          lastDeviceInfo: info,
          deviceCheck: DeviceCheckSnapshot(
            id: id,
            target: ble,
            options: const DeviceCheckOptions(),
            info: result,
            resultObservedAt: id == 1
                ? observed
                : observed.add(const Duration(seconds: 1)),
            failure: failure,
            bleRelease: bridge,
            gateReleased: released,
            settled: released,
            state: released
                ? MeshCoreSessionState.closed
                : MeshCoreSessionState.closing,
            sessionCleanup: released
                ? DeviceCleanup.succeeded
                : DeviceCleanup.pending,
            observerCleanup: released
                ? DeviceCleanup.succeeded
                : DeviceCleanup.pending,
          ),
        );
        runtime.states.add(runtime.snapshot);
      }

      publish(
        id: 1,
        gate: DeviceGateState.occupied,
        bridge: BleBridgeReleaseFact.unknown,
        result: info,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      final history = find.textContaining('Source target: BLE');
      expect(
        find.text('Check succeeded. Device information received.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Bluetooth release is unconfirmed.'),
        findsOneWidget,
      );
      expect(find.textContaining('device gate were released'), findsNothing);
      expect(history, findsOneWidget);
      final historicalText = tester.widget<Text>(history).data;
      publish(
        id: 1,
        gate: DeviceGateState.occupied,
        bridge: BleBridgeReleaseFact.released,
        result: info,
      );
      await tester.pump();
      expect(
        find.textContaining('Bluetooth was released. Waiting'),
        findsOneWidget,
      );
      expect(find.textContaining('device gate were released'), findsNothing);
      publish(
        id: 1,
        gate: DeviceGateState.occupied,
        bridge: BleBridgeReleaseFact.released,
        result: info,
        failure: const DeviceFailure(
          'transport',
          bleFailure: BleBridgeFailure.bridgeRetired,
        ),
        phase: RuntimePhase.fault,
      );
      await tester.pump();
      expect(
        find.text('Check succeeded. Device information received.'),
        findsOneWidget,
      );
      expect(find.text('The Check result is unknown.'), findsNothing);
      expect(
        find.text('Check resource release is unconfirmed.'),
        findsOneWidget,
      );
      expect(tester.widget<Text>(history).data, historicalText);
      publish(
        id: 1,
        gate: DeviceGateState.free,
        bridge: BleBridgeReleaseFact.released,
        released: true,
        result: info,
      );
      await tester.pump();
      expect(find.textContaining('device gate were released'), findsOneWidget);

      for (final (failure, message) in [
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.unavailable,
          ),
          'Bluetooth became unavailable. Check Bluetooth in macOS.',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.incompatibleGatt,
            bleStage: BleBridgeStage.discover,
          ),
          'missing a compatible Companion service or characteristic',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.authentication,
            bleStage: BleBridgeStage.subscribe,
          ),
          'Bluetooth authentication failed while enabling Companion notifications',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.peerAuthorization,
            bleStage: BleBridgeStage.subscribe,
          ),
          'The Bluetooth device denied access while enabling Companion notifications.',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.authorization,
          ),
          'Check Meshchan’s Bluetooth permission in macOS.',
        ),
        (
          const DeviceFailure(
            'disconnected',
            bleFailure: BleBridgeFailure.disconnected,
            stage: 'opening',
            bleStage: BleBridgeStage.subscribe,
          ),
          'disconnected unexpectedly while enabling Companion notifications',
        ),
        (
          const DeviceFailure(
            'disconnected',
            bleFailure: BleBridgeFailure.disconnected,
            stage: 'initializing',
          ),
          'disconnected unexpectedly during Companion initialization.',
        ),
        (
          const DeviceFailure(
            'disconnected',
            bleFailure: BleBridgeFailure.disconnected,
            stage: 'initializing',
            bleAuthenticationFailed: true,
          ),
          'disconnected unexpectedly during Companion initialization. Bluetooth authentication failed. Check pairing in macOS.',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.subscriptionLost,
            bleStage: BleBridgeStage.receive,
          ),
          'stopped sending Companion notifications',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.receiveOverflow,
          ),
          'The Bluetooth receive queue filled before Meshchan could process the notifications.',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.capacity,
            bleStage: BleBridgeStage.receive,
          ),
          'Bluetooth received a Companion notification with an invalid frame length.',
        ),
        (
          const DeviceFailure(
            'transport',
            bleFailure: BleBridgeFailure.capacity,
          ),
          'Bluetooth could not send the full Companion frame.',
        ),
        (
          const DeviceFailure(
            'requestTimeout',
            stage: 'initializing',
            commandOpcode: 22,
          ),
          'reached the Companion request deadline (requestTimeout · initializing · command 22)',
        ),
      ]) {
        publish(
          id: 2,
          gate: DeviceGateState.quarantined,
          bridge: BleBridgeReleaseFact.failed,
          failure: failure,
        );
        await tester.pump();
        expect(find.textContaining(message), findsOneWidget);
        expect(find.text('Bluetooth release failed.'), findsOneWidget);
        expect(find.textContaining('device gate were released'), findsNothing);
        expect(tester.widget<Text>(history).data, historicalText);
        expect(find.textContaining(ble.selectionId), findsNothing);
      }
      expect(find.textContaining('authentication failed'), findsNothing);
      expect(
        find.text('Check succeeded. Device information received.'),
        findsNothing,
      );
    },
  );
  testWidgets(
    'TCP information stays visible through pending and failed cleanup',
    (tester) async {
      final captured = TcpTarget(host: '2001:DB8::42', port: 434);
      final info = (await tester.runAsync(() async {
        final session = MeshCoreSession(transport: DeviceFixtureTransport());
        try {
          return DeviceInformation(
            await session.connect(),
            captured,
            DateTime.utc(2026, 11, 29),
          );
        } finally {
          await session.close();
        }
      }))!;
      void publish(DeviceCleanup cleanup) {
        final failed = cleanup == DeviceCleanup.failed;
        runtime.snapshot = RuntimeSnapshot(
          generation: 1,
          phase: RuntimePhase.ready,
          gate: failed ? DeviceGateState.quarantined : DeviceGateState.occupied,
          lastDeviceInfo: info,
          deviceCheck: DeviceCheckSnapshot(
            id: 1,
            target: captured,
            info: info,
            options: const DeviceCheckOptions(),
            sessionCleanup: cleanup,
            cleanupFailure: failed
                ? const DeviceFailure('transportClose')
                : null,
            observerCleanup: DeviceCleanup.succeeded,
            settled: failed,
          ),
        );
        runtime.states.add(runtime.snapshot);
      }

      model.selectMode(DeviceConnectionMode.tcp);
      model.host.text = 'B.EXAMPLE.';
      model.port.text = '8080';
      publish(DeviceCleanup.pending);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(find.text('Selected target: TCP B.EXAMPLE.:8080'), findsOneWidget);
      expect(
        find.textContaining('Check 1 · TCP [2001:DB8::42]:434'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Source target: TCP [2001:DB8::42]:434'),
        findsOneWidget,
      );
      expect(find.textContaining('Session cleanup: pending'), findsOneWidget);
      expect(find.text('Not connected'), findsNothing);
      publish(DeviceCleanup.failed);
      model.host.text = 'C.EXAMPLE.';
      await tester.pump();
      expect(
        find.textContaining('Source target: TCP [2001:DB8::42]:434'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Session cleanup: transportClose (release unconfirmed)',
        ),
        findsOneWidget,
      );
      expect(find.text('Not connected'), findsNothing);
      runtime.snapshot = RuntimeSnapshot(
        generation: 1,
        phase: RuntimePhase.fault,
        workerExited: true,
        gate: DeviceGateState.quarantined,
        deviceCheck: runtime.snapshot.deviceCheck,
        lastDeviceInfo: info,
      );
      runtime.states.add(runtime.snapshot);
      await tester.pump();
      expect(find.text('Check succeeded.'), findsOneWidget);
      expect(find.text('Local cleanup is unconfirmed.'), findsOneWidget);
    },
  );
  testWidgets(
    'history keeps captured source/time and units after navigation/rebuild',
    (tester) async {
      final info = (await tester.runAsync(() async {
        final t = DeviceFixtureTransport();
        final session = MeshCoreSession(transport: t);
        final info = DeviceInformation(
          await session.connect(),
          UsbSerialTarget(portPath: 'A'),
          DateTime.utc(2026, 11, 14),
        );
        await session.close();
        return info;
      }))!;
      runtime.snapshot = RuntimeSnapshot(
        generation: 1,
        phase: RuntimePhase.ready,
        lastDeviceInfo: info,
        deviceCheck: DeviceCheckSnapshot(
          id: 1,
          target: info.target,
          options: const DeviceCheckOptions(),
          settled: true,
          state: MeshCoreSessionState.closed,
          sessionCleanup: DeviceCleanup.succeeded,
          observerCleanup: DeviceCleanup.succeeded,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.textContaining('Source port: A'), findsOneWidget);
      expect(find.textContaining('Reported protocol code: 14'), findsOneWidget);
      expect(find.textContaining('TX power: -4 dBm'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DeviceView(model: model)),
        ),
      );
      expect(runtime.starts, 0);
      expect(runtime.enumerations, 0);
      expect(runtime.snapshot.lastDeviceInfo, same(info));
    },
  );
  test(
    'application quit/navigation defer for live Device composition',
    () async {
      final quit = DraftQuitCoordinator(runtime);
      quit.device.request.value = const TextEditingValue(
        text: 'zhongwen',
        composing: TextRange(start: 0, end: 8),
      );
      expect(
        await quit.leaveCurrent(
          ({required unknown}) async => throw StateError('modal'),
        ),
        false,
      );
      expect(await quit.requestQuit(), false);
      expect(quit.device.composing, true);
      quit.disposeEditors();
    },
  );
}
