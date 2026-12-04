import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshcore_link/meshcore_link.dart';

void main() {
  test('a fresh runtime rejects BLE without qualified captured evidence', () {
    final fixture = _Ledger();
    final selected = fixture.grant();
    final wrongTarget = BleTarget(selectionId: 'earlier-selection');
    expect(fixture.ledger.admitBle(selected), isFalse);
    fixture.quiet(wrongTarget, selected.path);
    expect(fixture.ledger.admitBle(selected), isFalse);
    fixture.quiet(selected.target, selected.path);
    expect(fixture.ledger.admitBle(selected), isTrue);
    final restarted = BleCommandPathLedger(
      runtime: fixture.runtime + 1,
      clock: fixture.clock,
      provider: fixture.evidence,
    );
    expect(
      restarted.admitBle(fixture.grant(runtime: fixture.runtime + 1)),
      isFalse,
    );
  });

  test(
    'a fenced no-submission write permits a follow-on on the verified endpoint',
    () {
      final fixture = _Ledger();
      final selected = fixture.grant();
      final usb = UsbSerialTarget(portPath: '/private/example');
      fixture.quiet(selected.target, selected.path);
      expect(fixture.ledger.admitBle(selected), isTrue);
      fixture.ledger.bleWriteDispatched(selected, 1);
      expect(fixture.ledger.admitBle(selected), isFalse);
      expect(fixture.ledger.admitOther(usb), isFalse);
      fixture.ledger.bleWriteSettled(
        fixture.grant(),
        1,
        BlePathWriteDisposition.notSubmitted,
      );
      expect(fixture.ledger.admitOther(usb), isFalse);
      fixture.ledger.bleWriteSettled(
        selected,
        1,
        BlePathWriteDisposition.notSubmitted,
      );
      expect(fixture.ledger.admitOther(usb), isTrue);
      expect(fixture.ledger.admitBle(fixture.grant()), isTrue);
    },
  );

  test(
    'an unresolved command survives reselection and unrelated endpoint use',
    () {
      final fixture = _Ledger();
      final selected = fixture.grant();
      fixture.quiet(selected.target, selected.path);
      expect(fixture.ledger.admitBle(selected), isTrue);
      fixture.ledger.bleWriteDispatched(selected, 1);
      fixture.ledger.bleWriteSettled(
        selected,
        1,
        BlePathWriteDisposition.uncertain,
      );

      fixture.advance();
      final reselected = fixture.grant(selection: 'another-scan');
      final another = fixture.grant(selection: 'another-peer', path: 71);
      final ambiguous = fixture.grant(
        selection: 'another-unknown-peer',
        path: 0,
      );
      for (final grant in [reselected, another, ambiguous]) {
        fixture.quiet(grant.target, grant.path, clearHold: false);
        expect(fixture.ledger.admitBle(grant), isFalse);
      }

      final isolatedUsb = UsbSerialTarget(portPath: '/private/independent');
      fixture.isolate(isolatedUsb, selected.path);
      expect(fixture.ledger.admitOther(isolatedUsb), isTrue);
      fixture.ledger.otherStarting(isolatedUsb);
      expect(fixture.ledger.admitBle(reselected), isFalse);

      fixture.quiet(reselected.target, selected.path);
      expect(fixture.ledger.admitBle(reselected), isTrue);
    },
  );

  for (final target in [
    UsbSerialTarget(portPath: '/private/serial'),
    TcpTarget(host: 'mesh.local', port: 5000),
  ]) {
    test(
      '${target.kind.name} stays fenced after successful BLE until covered',
      () {
        final fixture = _Ledger();
        final selected = fixture.grant();
        fixture.quiet(selected.target, selected.path);
        expect(fixture.ledger.admitBle(selected), isTrue);
        fixture.ledger.bleWriteDispatched(selected, 1);
        fixture.ledger.bleWriteSettled(
          selected,
          1,
          BlePathWriteDisposition.response,
        );
        expect(fixture.ledger.admitBle(fixture.grant()), isTrue);
        expect(fixture.ledger.admitOther(target), isFalse);

        fixture.advance();
        fixture.quiet(target, selected.path);
        expect(fixture.ledger.admitOther(target), isTrue);
        fixture.ledger.otherStarting(target);
        expect(fixture.ledger.admitBle(selected), isFalse);

        fixture.advance();
        fixture.quiet(selected.target, selected.path);
        final next = fixture.grant();
        expect(fixture.ledger.admitBle(next), isTrue);
        fixture.ledger.bleWriteDispatched(next, 1);
        fixture.ledger.bleWriteSettled(
          next,
          1,
          BlePathWriteDisposition.response,
        );
        expect(fixture.ledger.admitOther(target), isFalse);
      },
    );
  }

  test(
    'only evidence newer than prior legacy use qualifies a new BLE path',
    () {
      final fixture = _Ledger();
      final selected = fixture.grant();
      final legacy = TcpTarget(host: 'mesh.local', port: 5000);
      fixture.quiet(selected.target, selected.path);
      expect(fixture.ledger.admitOther(legacy), isTrue);
      fixture.ledger.otherStarting(legacy);
      expect(fixture.ledger.admitBle(selected), isFalse);
      fixture.advance();
      fixture.quiet(selected.target, selected.path);
      expect(fixture.ledger.admitBle(selected), isTrue);
    },
  );

  test('expired and misbound affirmative observations are rejected', () {
    final fixture = _Ledger();
    final selected = fixture.grant();
    fixture.quiet(selected.target, selected.path);
    fixture.advance(const Duration(seconds: 10));
    expect(fixture.ledger.admitBle(fixture.grant()), isFalse);
    fixture.quiet(selected.target, selected.path + 1);
    expect(fixture.ledger.admitBle(fixture.grant()), isFalse);
  });

  test('a valid committed path can outlive Prepare but not its evidence', () {
    final fixture = _Ledger();
    final selected = fixture.grant();
    fixture.quiet(selected.target, selected.path);
    expect(fixture.ledger.admitBle(selected), isTrue);
    fixture.advance(const Duration(seconds: 4));
    expect(fixture.ledger.admitBle(selected), isFalse);
    expect(fixture.ledger.bleStarting(selected), isTrue);
    fixture.advance(const Duration(seconds: 6));
    expect(fixture.ledger.bleStarting(selected), isFalse);
  });
}

final class _Ledger {
  _Ledger() : clock = _Clock(), evidence = _Evidence() {
    ledger = BleCommandPathLedger(
      runtime: runtime,
      clock: clock,
      provider: evidence,
    );
  }

  final runtime = 19;
  final _Clock clock;
  final _Evidence evidence;
  late final BleCommandPathLedger ledger;

  void advance([Duration period = const Duration(microseconds: 1)]) =>
      clock.current += period;

  BleBridgeGrant grant({
    String selection = 'retained-selection',
    int path = 31,
    int? runtime,
  }) => BleBridgeGrant(
    scope: BleBridgeScope(
      runtime: runtime ?? this.runtime,
      lease: 1,
      start: 1,
      kind: BleBridgeStartKind.check,
      preflight: 1,
    ),
    target: BleTarget(selectionId: selection),
    path: path,
    cutoff: clock.current + const Duration(seconds: 4),
  );

  void quiet(ConnectionTarget target, int path, {bool clearHold = true}) {
    final result = BlePathQuiescence(
      runtime: runtime,
      target: target,
      path: path,
      observedAt: clock.current,
      validUntil: clock.current + const Duration(seconds: 10),
    );
    evidence.results[(target, path, BleEvidencePurpose.verifyBle)] = result;
    evidence.results[(target, path, BleEvidencePurpose.verifyDestination)] =
        result;
    if (clearHold) {
      evidence.results[(target, path, BleEvidencePurpose.clearHold)] = result;
    }
  }

  void isolate(ConnectionTarget target, int path) {
    final result = BleIsolatedEndpoint(
      runtime: runtime,
      target: target,
      path: path,
      observedAt: clock.current,
      validUntil: clock.current + const Duration(seconds: 10),
    );
    evidence.results[(target, path, BleEvidencePurpose.verifyDestination)] =
        result;
    evidence.results[(target, path, BleEvidencePurpose.clearHold)] = result;
  }
}

final class _Evidence implements BlePathEvidenceProvider {
  final results =
      <(ConnectionTarget, int, BleEvidencePurpose), BlePathEvidence>{};

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) =>
      results[(request.target, request.path, request.purpose)];
}

final class _Clock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 40);

  @override
  Duration now() => current;

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      throw UnsupportedError('Ledger scheduling is unexpected.');
}
