import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_bridge_protocol.dart';
import 'package:meshchan_app/runtime/ble_command_path.dart';
import 'package:meshcore_link/meshcore_link.dart';

void main() {
  for (final starting in [false, true]) {
    test(
      'wired evidence expiring during a later lookup blocks ${starting ? 'factory dispatch' : 'admission'}',
      () {
        final fixture = _Ledger();
        final first = fixture.grant();
        fixture.quiet(first.target, first.path);
        expect(fixture.ledger.admitBle(first), isTrue);
        fixture.ledger.bleWriteDispatched(first, 1);
        fixture.ledger.bleWriteSettled(
          first,
          1,
          BlePathWriteDisposition.response,
        );
        fixture.advance();
        final second = fixture.grant(selection: 'another-path', path: 42);
        fixture.quiet(second.target, second.path);
        expect(fixture.ledger.admitBle(second), isTrue);
        if (!starting) {
          fixture.ledger.bleWriteDispatched(second, 2);
          fixture.ledger.bleWriteSettled(
            second,
            2,
            BlePathWriteDisposition.response,
          );
        }

        fixture.advance();
        final target = TcpTarget(host: 'mesh.local', port: 5000);
        final cutoff = fixture.clock.current + const Duration(seconds: 10);
        fixture.quiet(target, first.path);
        fixture.isolate(
          target,
          second.path,
          lifetime: const Duration(seconds: 20),
        );
        expect(fixture.ledger.admitOther(target), isTrue);
        fixture.evidence.beforeLookup = (request) {
          if (request.target == target && request.path == second.path) {
            fixture.clock.current = cutoff;
          }
        };
        final accepted = starting
            ? fixture.ledger.otherStarting(target)
            : fixture.ledger.admitOther(target);
        expect(accepted, isFalse);
      },
    );
  }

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
      expect(fixture.ledger.otherStarting(isolatedUsb), isTrue);
      fixture.ledger.otherSettled();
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
        expect(fixture.ledger.otherStarting(target), isTrue);
        fixture.ledger.otherSettled();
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
      expect(fixture.ledger.otherStarting(legacy), isTrue);
      fixture.ledger.otherSettled();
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
    final evidenceCutoff = fixture.clock.current + const Duration(seconds: 10);
    expect(fixture.ledger.admitBle(selected), isTrue);
    fixture.advance(const Duration(seconds: 4));
    expect(fixture.ledger.admitBle(selected), isFalse);
    expect(
      fixture.ledger.bleOpenEvidence(selected)?.validUntil,
      evidenceCutoff,
    );
    fixture.advance(const Duration(seconds: 6));
    expect(fixture.ledger.bleOpenEvidence(selected), isNull);
  });

  test('Ready cannot restore pre-command verification when clearance expires before the first write', () {
    final fixture = _Ledger();
    final original = fixture.grant();
    fixture.quiet(original.target, original.path, clearHold: false);
    expect(fixture.ledger.admitBle(original), isTrue);
    fixture.ledger.bleWriteDispatched(original, 1);
    fixture.advance();
    fixture.ledger.bleWriteSettled(
      original,
      1,
      BlePathWriteDisposition.uncertain,
    );

    fixture.advance();
    final recovery = fixture.grant(selection: 'recovery-selection');
    fixture.quiet(recovery.target, recovery.path, clearHold: false);
    const clearanceLifetime = Duration(seconds: 1);
    final clearanceCutoff = fixture.clock.current + clearanceLifetime;
    fixture.evidence.results[(
      recovery.target,
      recovery.path,
      BleEvidencePurpose.clearHold,
    )] = BlePathQuiescence(
      runtime: fixture.runtime,
      target: recovery.target,
      path: recovery.path,
      observedAt: fixture.clock.current,
      validUntil: clearanceCutoff,
    );
    final proof = fixture.ledger.bleOpenEvidence(recovery)!;
    expect(proof.validUntil, clearanceCutoff);
    fixture.ledger.bleOpened(proof);
    fixture.advance(clearanceLifetime);
    // The first write is blocked at the cutoff before the proxy dispatches it.
    expect(fixture.ledger.admitBle(fixture.grant()), isFalse);
    expect(fixture.ledger.admitBle(recovery), isTrue);
  });

  test('isolation permits preflight only for a different selection on a known source path', () {
    for (final sourcePath in [0, 31]) {
      final fixture = _Ledger();
      final ledger = fixture.ledger;
      final source = fixture.grant(path: sourcePath);
      final other = fixture.grant(selection: 'other', path: 42);
      fixture.isolate(other.target, sourcePath);
      ledger.bleWriteDispatched(source, 1);
      expect(ledger.assessBleHolds(other.target).allowed, isFalse);
      ledger.bleWriteSettled(source, 1, BlePathWriteDisposition.uncertain);
      fixture.isolate(source.target, sourcePath);
      expect(ledger.assessBleHolds(source.target).allowed, isFalse);
      expect(ledger.assessBleHolds(other.target).allowed, sourcePath != 0);
      expect(ledger.hasPendingHold, isTrue);

      // The grant may resolve a different selection to the same or an
      // ambiguous path. Neither can use isolation to bypass the hold.
      for (final path in {0, sourcePath, 42}) {
        final grant = fixture.grant(selection: 'other', path: path);
        fixture.advance();
        fixture.quiet(other.target, path, clearHold: false);
        final evidence = ledger.bleOpenEvidence(grant);
        if (sourcePath != 0 && path == 42) {
          ledger.bleOpened(evidence!);
        } else {
          expect(evidence, isNull);
        }
        expect(ledger.hasPendingHold, isTrue);
      }
    }
  });

  test('BLE Open validity includes the shorter isolation evidence for another held path', () {
    final fixture = _Ledger();
    final original = fixture.grant();
    fixture.quiet(original.target, original.path);
    expect(fixture.ledger.admitBle(original), isTrue);
    fixture.ledger.bleWriteDispatched(original, 1);
    fixture.ledger.bleWriteSettled(
      original,
      1,
      BlePathWriteDisposition.uncertain,
    );
    fixture.advance();
    final other = fixture.grant(selection: 'independent-ble', path: 42);
    fixture.quiet(other.target, other.path);
    const lifetime = Duration(seconds: 1);
    expect(fixture.ledger.assessBleHolds(other.target).allowed, isFalse);
    fixture.isolate(other.target, original.path, lifetime: lifetime);
    expect(fixture.ledger.assessBleHolds(other.target), (
      allowed: true,
      cutoff: fixture.clock.current + lifetime,
    ));
    expect(
      fixture.ledger.bleOpenEvidence(other)?.validUntil,
      fixture.clock.current + lifetime,
    );
    fixture.advance(lifetime);
    expect(fixture.ledger.assessBleHolds(other.target).allowed, isFalse);
    expect(fixture.ledger.bleOpenEvidence(other), isNull);
  });

  test('Prepare and repeated BLE checks retain expiring quiescence for another held path', () {
    final fixture = _Ledger();
    final original = fixture.grant();
    fixture.quiet(original.target, original.path);
    expect(fixture.ledger.admitBle(original), isTrue);
    fixture.ledger.bleWriteDispatched(original, 1);
    fixture.ledger.bleWriteSettled(
      original,
      1,
      BlePathWriteDisposition.uncertain,
    );
    fixture.advance();
    final other = fixture.grant(selection: 'another-path', path: 42);
    fixture.quiet(other.target, other.path);
    const lifetime = Duration(seconds: 1);
    fixture.quiet(other.target, original.path, lifetime: lifetime);
    expect(fixture.ledger.admitBle(other), isTrue);
    expect(fixture.ledger.admitBle(other), isTrue);
    final proof = fixture.ledger.bleOpenEvidence(other)!;
    expect(proof.validUntil, fixture.clock.current + lifetime);
    fixture.advance(lifetime);
    fixture.ledger.bleOpened(proof);
    expect(fixture.ledger.bleOpenEvidence(other), isNull);

    fixture.quiet(other.target, original.path, lifetime: lifetime);
    fixture.ledger.bleOpened(fixture.ledger.bleOpenEvidence(other)!);
    fixture.advance(lifetime);
    expect(fixture.ledger.bleOpenEvidence(other), isNotNull);
  });

  test('a wired operation invalidates observations made before settlement', () {
    final fixture = _Ledger();
    final known = fixture.grant();
    final unmapped = fixture.grant(selection: 'another-path', path: 42);
    final legacy = TcpTarget(host: 'mesh.local', port: 5000);
    fixture.quiet(known.target, known.path);
    expect(fixture.ledger.admitBle(known), isTrue);
    expect(fixture.ledger.otherStarting(legacy), isTrue);
    fixture.advance();
    fixture.quiet(known.target, known.path);
    fixture.quiet(unmapped.target, unmapped.path);
    expect(fixture.ledger.admitBle(known), isFalse);
    fixture.advance();
    fixture.ledger.otherSettled();
    expect(fixture.ledger.admitBle(known), isFalse);
    expect(fixture.ledger.admitBle(unmapped), isFalse);
    fixture.advance();
    fixture.quiet(known.target, known.path);
    fixture.quiet(unmapped.target, unmapped.path);
    expect(fixture.ledger.admitBle(known), isTrue);
    expect(fixture.ledger.admitBle(unmapped), isTrue);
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

  void quiet(
    ConnectionTarget target,
    int path, {
    bool clearHold = true,
    Duration lifetime = const Duration(seconds: 10),
  }) {
    final result = BlePathQuiescence(
      runtime: runtime,
      target: target,
      path: path,
      observedAt: clock.current,
      validUntil: clock.current + lifetime,
    );
    evidence.results[(target, path, BleEvidencePurpose.verifyBle)] = result;
    evidence.results[(target, path, BleEvidencePurpose.verifyDestination)] =
        result;
    if (clearHold) {
      evidence.results[(target, path, BleEvidencePurpose.clearHold)] = result;
    }
  }

  void isolate(
    ConnectionTarget target,
    int path, {
    Duration lifetime = const Duration(seconds: 10),
  }) {
    final result = BleIsolatedEndpoint(
      runtime: runtime,
      target: target,
      path: path,
      observedAt: clock.current,
      validUntil: clock.current + lifetime,
    );
    evidence.results[(target, path, BleEvidencePurpose.verifyDestination)] =
        result;
    evidence.results[(target, path, BleEvidencePurpose.clearHold)] = result;
  }
}

final class _Evidence implements BlePathEvidenceProvider {
  void Function(BlePathEvidenceRequest)? beforeLookup;
  final results =
      <(ConnectionTarget, int, BleEvidencePurpose), BlePathEvidence>{};

  @override
  BlePathEvidence? evidenceFor(BlePathEvidenceRequest request) {
    beforeLookup?.call(request);
    return results[(request.target, request.path, request.purpose)];
  }
}

final class _Clock implements CompanionDeadlineClock {
  Duration current = const Duration(seconds: 40);

  @override
  Duration now() => current;

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      throw UnsupportedError('Ledger scheduling is unexpected.');
}
