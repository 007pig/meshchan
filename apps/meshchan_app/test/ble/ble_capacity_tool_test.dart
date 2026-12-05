import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshchan_app/ble/ble_discovery.dart';
import 'package:meshcore_link/meshcore_link.dart';

import '../../tool/ble_capacity/cases.dart';
import '../../tool/ble_capacity/evidence.dart';
import '../../tool/ble_capacity/main.dart' as engineering;
import '../../tool/ble_capacity/run.dart';
import 'support/fake_ble_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stock observation is a single case with independent preflight and cannot qualify', () async {
    final scenario = await _Scenario.create('rx-174', observation: true);
    final plan = scenario.plan;
    final fixture = scenario.fixture;
    expect(plan.cases.single, fixture);
    expect(() => plan.caseFor('rx-173'), throwsFormatException);
    expect(plan.peerHintSeconds, 60);
    expect(plan.workBudgetSeconds, 105);
    expect(scenario.preflight.firmwareBuild, 'unknown');
    expect(scenario.preflight.firmwareObserver, isNull);
    expect(scenario.preflight.targetChannelIndex, 2);
    await requirePriorCases(plan, fixture, scenario.preflight);
    await expectLater(
      scenario.verify(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('ineligible'),
        ),
      ),
    );

    final path = '${scenario.directory}/preflight.json';
    final valid = await readObject(path);
    for (final (field, invalid) in <(String, Object?)>[
      ('firmwareVersion', 'v1.18.0'),
      ('priorCommandFence', 'no other client visible'),
      ('priorCommandDispositionEvidence', ''),
      ('operatorFirmwareReport', ''),
      ('inboxIsolationEvidence', ''),
      ('peerChannelIndex', null),
    ]) {
      await _save(path, {...valid, field: invalid});
      await expectLater(
        CapacityPreflight.read(plan, fixture),
        throwsFormatException,
      );
    }
  });

  test('stock observation fences APP_START when DEVICE_INFO reports another version', () async {
    final scenario = await _Scenario.create('tx-173', observation: true);
    final harness = _NativeRun(scenario);
    final running = harness.execution.run();
    await harness.scan();
    await harness.open();
    final query = await harness.write(
      1,
      scenario.fixture.commands(scenario.plan.runId).first,
    );
    final otherVersion = utf8.encode('v1.18.0-81dbae5');
    await harness.notify(
      _deviceInfo()..setRange(60, 60 + otherVersion.length, otherVersion),
    );
    query.reply();
    (await harness.request('notify')).reply(false);
    (await harness.request('cancel')).reply('pending');
    await harness.terminal();
    (await harness.request('retire')).reply('released');
    expect(await running, isFalse);
    final host = await readObject('${scenario.directory}/host.json');
    expect(host['observationScope'], 'stock-v1.19-host-only');
    expect(host['qualificationEligible'], isFalse);
    expect(host['deviceInfoFirmwareMatched'], isFalse);
    expect(host['commands'], hasLength(1));
    expect(host['failure'], 'unexpectedReportedFirmwareVersion');
  });

  testWidgets('default, help, and dry run do not ask for native Bluetooth', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const host = MethodChannel('org.meshchan.host/platform');
    const radio = MethodChannel('meshchan/ble_backend');
    final hostCalls = <String>[];
    final radioCalls = <String>[];
    messenger.setMockMethodCallHandler(host, (call) async {
      hostCalls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(radio, (call) async {
      radioCalls.add(call.method);
      return null;
    });
    for (final args in <List<String>>[
      [],
      ['--help'],
      ['--dry-run'],
    ]) {
      engineering.main(args);
      await tester.pumpAndSettle();
      expect(find.textContaining('Offline.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    expect(hostCalls, List.filled(3, 'runtimeReady'));
    expect(radioCalls, isEmpty);
    messenger.setMockMethodCallHandler(host, null);
    messenger.setMockMethodCallHandler(radio, null);
  });

  test(
    'fixtures use the real codec, byte counts, complete tails, and Flood route',
    () async {
      const runId = '0123456789';
      for (final fixture in capacityCases) {
        final result = await describeFixture(fixture, runId);
        final commands = fixture.commands(runId);
        expect(utf8.encode(fixture.appName(runId)), commands[1].sublist(8));
        expect(commands[1], encodeAppStart(appName: fixture.appName(runId)));
        expect(commands[1].sublist(0, 8), [1, 0, 0, 0, 0, 0, 0, 0]);
        expect(commands[1], isNot(contains(0xff)));
        expect(fixture.appName(runId), endsWith('/${fixture.id}/π✓'));
        if (fixture.inbound) {
          final peer = fixture.peerCommand(runId, 42);
          expect(peer.sublist(0, 5), [0x3e, 42, 0xff, 0xff, 0xff]);
          expect(peer.sublist(5), fixture.payload(runId));
          expect(
            result['channelFrameLength'],
            9 + fixture.payload(runId).length,
          );
          expect(commands[2], encodeSyncNextMessage());
        } else {
          expect(commands[1].length, fixture.appStartLength);
          expect(fixture.appName(runId), isNot(contains('\u0000')));
          expect(
            utf8.encode(fixture.appName(runId)).length,
            isNot(fixture.appName(runId).length),
          );
        }
      }
      expect(capacityCases.take(3).map((c) => c.commands(runId)[1].length), [
        173,
        174,
        176,
      ]);
      expect(
        capacityCases.skip(3).map((c) => _channel(c.payload(runId)).length),
        [33, 173, 174],
      );
    },
  );

  test('outbound receipt requires independent APP_START ingress with exact content and identity', () async {
    final scenario = await _Scenario.create('tx-176');
    await scenario.simulatedHost();
    await expectLater(scenario.verify(), throwsFormatException);
    final expected = scenario.fixture.commands(scenario.plan.runId)[1];
    await scenario.independent('firmware', {
      'ingress': [await _ingress(expected)],
    });
    expect((await scenario.verify())['firmwareIngressLength'], 176);
    await scenario.independent('firmware', {
      'ingress': [await _ingress(expected), await _ingress(expected)],
    });
    await expectLater(scenario.verify(), throwsFormatException);
    await scenario.independent('firmware', {
      'ingress': [await _ingress(expected.sublist(0, 173))],
    });
    await expectLater(scenario.verify(), throwsFormatException);
    await scenario.independent('firmware', {
      'attemptId': 'other-attempt',
      'ingress': [await _ingress(expected)],
    });
    await expectLater(scenario.verify(), throwsFormatException);
  });

  test('inbound verifier rejects parseable loss, missing bytes, duplicates, and split notifications', () async {
    final scenario = await _Scenario.create('rx-174');
    final payload = scenario.fixture.payload(scenario.plan.runId);
    final expected = _channel(payload);
    await scenario.simulatedHost();
    await scenario.peer();
    await scenario.emission(expected);
    expect((await scenario.verify())['channelFrameLength'], 174);

    final truncated = _channel(payload.sublist(0, 164));
    expect(decodeCompanionResponse(truncated), isA<ChannelDataResponse>());
    await scenario.simulatedHost(inboundOverride: [truncated]);
    await scenario.emission(truncated);
    await expectLater(scenario.verify(), throwsFormatException);
    await scenario.emission(expected);
    await scenario.simulatedHost(
      inboundOverride: [expected.sublist(0, 173), expected.sublist(173)],
    );
    await expectLater(scenario.verify(), throwsFormatException);
    await scenario.simulatedHost(inboundOverride: [expected, expected]);
    await expectLater(scenario.verify(), throwsFormatException);
    await scenario.simulatedHost();
    await File('${scenario.directory}/peer-capture.json').delete();
    await expectLater(scenario.verify(), throwsFormatException);
  });

  test('prior capacity cases and root release gate the next case', () async {
    final scenario = await _Scenario.create('tx-174');
    await expectLater(
      requirePriorCases(scenario.plan, scenario.fixture, scenario.preflight),
      throwsFormatException,
    );
    await scenario.simulatedHost(released: false);
    await scenario.independent('firmware', {
      'ingress': [
        await _ingress(scenario.fixture.commands(scenario.plan.runId)[1]),
      ],
    });
    await expectLater(scenario.verify(), throwsFormatException);
  });

  test('engineering owner stops while create is pending and saves actual release before Quit', () async {
    final scenario = await _Scenario.create('tx-173');
    final harness = _NativeRun(scenario);
    final running = harness.execution.run();
    await harness.scan();
    await harness.request('createConnection');
    final closing = harness.execution.closeForHost();
    (await harness.request('cancel')).reply('pending');
    expect(harness.backend.hasConnectionResources, isTrue);
    expect(await File('${scenario.directory}/host.json').exists(), isFalse);
    await harness.terminal();
    (await harness.request('retire')).reply('released');
    expect(await closing, isTrue);
    expect(await running, isFalse);
    expect(harness.backend.hasConnectionResources, isFalse);
    final host = await readObject('${scenario.directory}/host.json');
    expect(host['failure'], 'canceled');
    expect(host['release'], containsPair('terminalReleased', true));
    expect(host['release'], containsPair('rootSettled', true));
    expect(harness.backend.hasWaitingRequest, isFalse);
  });

  test('engineering owner uses sole Session with early replies, one hint, one read and exact native/root receipt', () async {
    final scenario = await _Scenario.create('rx-174');
    final harness = _NativeRun(scenario);
    final running = harness.execution.run();
    final expected = scenario.fixture.commands(scenario.plan.runId);
    await harness.readyForPeer(expected);
    expect(
      await File('${scenario.directory}/peer-ready.json').exists(),
      isFalse,
    );
    expect(harness.backend.hasWaitingRequest, isFalse);
    await harness.notify([0x83]);
    final read = await harness.write(3, expected[2]);
    final frame = _channel(scenario.fixture.payload(scenario.plan.runId));
    await harness.notify(frame);
    read.reply();
    (await harness.request('notify')).reply(false);
    (await harness.request('cancel')).reply('pending');
    await harness.terminal();
    (await harness.request('retire')).reply('released');
    expect(await running, isTrue);
    expect(harness.backend.hasWaitingRequest, isFalse);
    expect(harness.backend.hasConnectionResources, isFalse);
    await scenario.peer();
    await scenario.emission(frame);
    final result = await scenario.verify();
    expect(result['channelFrameLength'], 174);
    expect(result['withResponseMaximum'], 173);
  });

  test('stock RF logs and adverts preserve evidence and only the waiting hint opens one read', () async {
    final scenario = await _Scenario.create('rx-short', observation: true);
    final harness = _NativeRun(scenario);
    final running = harness.execution.run();
    final commands = scenario.fixture.commands(scenario.plan.runId);
    await harness.readyForPeer(commands, firmware: 'v1.19.0-a292187');
    final rfLog = [0x88, ...List<int>.filled(43, 0)];
    await harness.notify(rfLog);
    await harness.notify([0x80, ...List<int>.filled(32, 0)]);
    await harness.notify([0x81, ...List<int>.filled(32, 0)]);
    expect(harness.backend.hasWaitingRequest, isFalse);
    await harness.notify([0x83]);
    final read = await harness.write(3, commands[2]);
    final frame = _channel(scenario.fixture.payload(scenario.plan.runId));
    await harness.notify(frame);
    await harness.notify(rfLog);
    read.reply();
    (await harness.request('notify')).reply(false);
    (await harness.request('cancel')).reply('pending');
    await harness.terminal();
    (await harness.request('retire')).reply('released');
    expect(await running, isTrue);
    final host = await readObject('${scenario.directory}/host.json');
    expect(host['sessionReadMatched'], isTrue);
    for (final boundary in ['native', 'root']) {
      final frames = host[boundary] as List;
      expect(frames.map((entry) => (entry as Map)['kind']), [
        'deviceInfo',
        'selfInfo',
        'stockRfLog',
        'stockAdvert',
        'stockPathUpdate',
        'waiting',
        'channel',
        'stockRfLog',
      ]);
      final log = frames[2] as Map;
      expect(log['opcode'], 0x88);
      expect(log['length'], 44);
      expect(log.containsKey('hex'), isFalse);
      expect((frames[3] as Map).containsKey('hex'), isFalse);
      expect((frames[4] as Map).containsKey('hex'), isFalse);
    }
  });

  test(
    'a stock queue text reply settles the one read and retains metadata only',
    () async {
      final scenario = await _Scenario.create('rx-173', observation: true);
      final harness = _NativeRun(scenario);
      final running = harness.execution.run();
      final commands = scenario.fixture.commands(scenario.plan.runId);
      await harness.readyForPeer(commands, firmware: 'v1.19.0-a292187');
      await harness.notify([0x83]);
      final read = await harness.write(3, commands[2]);
      await harness.notify([0x11, ...List<int>.filled(10, 0), 0x41]);
      read.reply();
      (await harness.request('notify')).reply(false);
      (await harness.request('cancel')).reply('pending');
      await harness.terminal();
      (await harness.request('retire')).reply('released');
      expect(await running, isFalse);
      final host = await readObject('${scenario.directory}/host.json');
      expect(host['failure'], 'nonFixtureInboxResponse');
      expect(host['sessionReadMatched'], isFalse);
      final writes = host['commands'] as List;
      expect(writes, hasLength(3));
      expect(writes.last, containsPair('localCompletion', true));
      for (final boundary in ['native', 'root']) {
        final frames = host[boundary] as List;
        final entry = frames.last as Map;
        expect(entry, containsPair('kind', 'inboxOther'));
        expect(entry, containsPair('length', 12));
        expect(entry.containsKey('hex'), isFalse);
      }
    },
  );

  test(
    'elapsed work cutoff fences a late hint and prevents any further write',
    () async {
      final scenario = await _Scenario.create('rx-short', observation: true);
      final harness = _NativeRun(scenario);
      final running = harness.execution.run();
      final readyPath = '${scenario.directory}/peer-ready.json';
      expect(await File(readyPath).exists(), isFalse);
      await harness.readyForPeer(
        scenario.fixture.commands(scenario.plan.runId),
        firmware: 'v1.19.0-a292187',
      );
      final ready = await readObject(readyPath);
      scenario.plan.checkIdentity(scenario.fixture, ready);
      expect(ready['preflightSha256'], scenario.preflight.digest);
      expect(
        (ready['closesAtEpochMs'] as int) - (ready['openedAtEpochMs'] as int),
        peerSeconds * 1000,
      );
      harness.clock.expireWork();
      await harness.notify([0x83]);
      (await harness.request('notify')).reply(false);
      (await harness.request('cancel')).reply('pending');
      await harness.terminal();
      (await harness.request('retire')).reply('released');
      expect(await running, isFalse);
      expect(harness.backend.hasWaitingRequest, isFalse);
      final host = await readObject('${scenario.directory}/host.json');
      expect(host['failure'], 'deadline');
      expect(host['commands'], hasLength(2));
      expect(host['sessionReadMatched'], isFalse);
    },
  );
}

final class _Scenario {
  _Scenario(this.plan, this.fixture, this.preflight);

  final CapacityPlan plan;
  final CapacityCase fixture;
  final CapacityPreflight preflight;
  String get directory => plan.caseDirectory(fixture);

  static Future<_Scenario> create(
    String caseId, {
    bool observation = false,
  }) async {
    final temporary = await Directory.systemTemp.createTemp(
      'ble-capacity-test-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final directory = '${temporary.path}/evidence';
    final build = <String, dynamic>{
      'bundleId': capacityBundleId,
      'entrypoint': capacityEntrypoint,
      'sourceBase': 'test checkout',
      'host': 'test host',
      'flutter': 'test SDK',
      'signature': 'test signature',
      'architectures': 'arm64',
      'executableSha256': 'a' * 64,
      'dartAppSha256': 'b' * 64,
      'sourceManifestSha256': 'c' * 64,
      'darwinBackendSha256': 'd' * 64,
    };
    if (observation) {
      await CapacityPlan.createObservation(directory, caseId, build);
    } else {
      await CapacityPlan.create(directory, caseId.substring(0, 2), build);
    }
    final plan = await CapacityPlan.read(directory);
    final fixture = plan.caseFor(caseId);
    final evidence = plan.caseDirectory(fixture);
    final json = await readObject('$evidence/preflight.template.json');
    await saveNew('$evidence/preflight.json', {
      ...json,
      'ownedTargetLabel': 'synthetic-only-A',
      for (final field in [
        'authorizationEvidence',
        'hostEvidence',
        'physicalTargetEvidence',
        'installedImageEvidence',
        'exclusiveAndQuietEvidence',
        'priorCommandDispositionEvidence',
        'instrumentationDifferenceEvidence',
        'inboxIsolationEvidence',
        'peerConfigurationEvidence',
      ])
        field: 'synthetic fixture $field',
      'pairingState': 'bonded',
      if (observation) ...{
        'operatorFirmwareReport': 'synthetic fixture reports stock v1.19.0',
        'priorCommandFence': 'verified-disposition',
      } else ...{
        'imageKind': 'instrumented',
        'firmwareBuildSha256': '1' * 64,
        'firmwareObserver': 'test-ingress',
      },
      'peerObserver': 'test-peer',
      'peerChannelIndex': 42,
      'targetChannelIndex': 2,
    });
    return _Scenario(
      plan,
      fixture,
      await CapacityPreflight.read(plan, fixture),
    );
  }

  Future<Map<String, Object?>> verify() => verifyCapacityCase(plan, fixture);

  Future<void> simulatedHost({
    List<Uint8List>? inboundOverride,
    bool released = true,
  }) async {
    final commands = fixture.commands(plan.runId);
    final frames = <(String, List<int>)>[
      ('deviceInfo', _deviceInfo()),
      ('selfInfo', _selfInfo()),
      if (fixture.inbound) ...[
        ('waiting', [0x83]),
        for (final frame
            in inboundOverride ?? [_channel(fixture.payload(plan.runId))])
          ('channel', frame),
      ],
    ];
    Future<List<Map<String, Object?>>> projection(bool native) async => [
      for (final (index, frame) in frames.indexed)
        {
          ...await describeBytes(frame.$2, includeHex: frame.$1 == 'channel'),
          'kind': frame.$1,
          'order': 2 * index + (native ? 1 : 2),
          if (native) ...{'sequence': 2 * index + 10, 'notifying': true},
        },
    ];
    await _save('$directory/started.json', {
      ...plan.identity(fixture),
      'preflightSha256': preflight.digest,
      'startedAtUtc': '2026-12-04T00:00:00.000Z',
    });
    await _save('$directory/host.json', {
      ...plan.identity(fixture),
      'preflightSha256': preflight.digest,
      'outcome': 'completed',
      'gatt': {
        'withResponseMaximum': 512,
        'withoutResponseMaximum': 173,
        'sendLimit': 176,
        'negotiatedMtu': 'unknown',
      },
      'release': {
        'observation': released ? 'released' : 'unknown',
        'terminalReason': 'disconnected',
        'terminalReleased': released,
        'localRequested': true,
        'terminalSequence': 50,
        'rootSettled': released,
        'scanSettled': true,
        'backendDetached': released,
      },
      'commands': [
        for (final (index, bytes) in commands.indexed)
          {
            ...await describeBytes(bytes),
            'operation': index + 1,
            'localCompletion': true,
            'submission': 'submitted',
          },
      ],
      'native': await projection(true),
      'root': await projection(false),
      'sessionReadMatched': fixture.inbound,
    });
  }

  Future<void> independent(
    String side,
    Map<String, Object?> captureFields,
  ) async {
    final observer = side == 'firmware'
        ? preflight.firmwareObserver
        : preflight.peerObserver!;
    final source = side == 'peer'
        ? 'independentPeerSend'
        : fixture.inbound
        ? 'firmwareNotifyEmission'
        : 'firmwareCommandIngress';
    final index = {
      ...plan.identity(fixture),
      'observer': observer,
      'source': source,
    };
    final capture = '$side-capture.json';
    await _save('$directory/$capture', {
      ...index,
      'captureProvenance': 'synthetic verifier test, no hardware',
      'firmwareBuildSha256': preflight.firmwareBuild,
      'negotiatedMtu': 'unknown',
      ...captureFields,
    });
    await _save('$directory/$side.json', {
      ...index,
      'captureFile': capture,
      'captureSha256': await fileSha256('$directory/$capture'),
    });
  }

  Future<void> peer() async => independent('peer', {
    'sends': [
      {
        ...await describeBytes(
          fixture.peerCommand(plan.runId, preflight.peerChannelIndex!),
        ),
        'sendOrdinal': 1,
        'sendObserved': true,
      },
    ],
  });

  Future<void> emission(Uint8List frame) async => independent('firmware', {
    'emissions': [
      {
        ...await describeBytes([0x83]),
        'emissionOrdinal': 1,
        'notifyApiResult': 'unknown',
      },
      {
        ...await describeBytes(frame),
        'emissionOrdinal': 2,
        'notifyApiResult': 'unknown',
      },
    ],
  });
}

Future<void> _save(String path, Map<String, Object?> value) async {
  await File(path).writeAsString(jsonEncode(value));
}

Future<Map<String, Object?>> _ingress(List<int> bytes) async => {
  ...await describeBytes(bytes),
  'commandOrdinal': 2,
};

Uint8List _deviceInfo() => Uint8List(82)..setRange(0, 3, [0x0d, 14, 25]);
Uint8List _selfInfo() => Uint8List(58)..setRange(0, 4, [0x05, 1, 20, 22]);
Uint8List _channel(List<int> payload) => Uint8List.fromList([
  0x1b,
  0xfc,
  0,
  0,
  2,
  0,
  capacityDataType & 0xff,
  capacityDataType >> 8,
  payload.length,
  ...payload,
]);

final class _NativeRun {
  _NativeRun(_Scenario scenario) {
    execution = CapacityExecution(
      plan: scenario.plan,
      fixture: scenario.fixture,
      preflight: scenario.preflight,
      createBackend: () => backend,
      detachBackend: (_) => backend.detach(),
      discoveryClock: clock,
      choose: (rows) async => rows.single.id,
      peerReady: peerReady.complete,
      status: (_) {},
    );
  }

  final backend = FakeBleBackend();
  final clock = _ScanClock();
  final peerReady = Completer<void>();
  late final CapacityExecution execution;
  int generation = 0;

  Future<FakeBleRequest> request(String method) async {
    final request = await backend.nextRequest();
    expect(request.call.method, method);
    if (method == 'createConnection') {
      generation = (request.call.arguments as Map)['generation'] as int;
    }
    return request;
  }

  Future<void> scan() async {
    (await request('activate')).reply({
      'version': 1,
      'state': 'poweredOn',
      'authorization': 'allowedAlways',
      'centralAllocations': 1,
      'peripheralAllocations': 0,
    });
    (await request('scanStart')).reply();
    await backend.emit({
      'type': 'discovery',
      'generation': 1,
      'peripheral': 12,
      'name': 'synthetic candidate',
    });
    clock.finishScan();
    (await request('scanStop'))
        .reply({'stopped': true, 'observerSettled': true});
  }

  Future<void> open() async {
    (await request('createConnection')).reply();
    (await request('connect')).reply();
    await backend.emit({
      'type': 'connected',
      'generation': generation,
      'peripheral': 12,
    });
    (await request('discoverServices')).reply();
    (await request('discoverCharacteristics')).reply([
      {
        'instance': 20,
        'uuid': BleDiscoveryOwner.companionService,
        'characteristics': [
          {
            'instance': 31,
            'uuid': '6E400002-B5A3-F393-E0A9-E50E24DCCA9E',
            'properties': 12,
            'notifying': false,
          },
          {
            'instance': 32,
            'uuid': '6E400003-B5A3-F393-E0A9-E50E24DCCA9E',
            'properties': 16,
            'notifying': false,
          },
        ],
      },
    ]);
    (await request('maximum')).reply(173);
    (await request('maximum')).reply(173);
    (await request('notify')).reply(true);
  }

  Future<void> readyForPeer(
    List<Uint8List> expected, {
    String? firmware,
  }) async {
    await scan();
    await open();
    final query = await write(1, expected[0]);
    final deviceInfo = _deviceInfo();
    if (firmware != null) {
      final version = utf8.encode(firmware);
      deviceInfo.setRange(60, 60 + version.length, version);
    }
    await notify(deviceInfo);
    expect(backend.hasWaitingRequest, isFalse);
    query.reply();
    final appStart = await write(2, expected[1]);
    await notify(_selfInfo());
    expect(backend.hasWaitingRequest, isFalse);
    appStart.reply();
    await peerReady.future;
  }

  Future<FakeBleRequest> write(int operation, List<int> content) async {
    final result = await request('write');
    expect(result.call.arguments, containsPair('bytes', content));
    expect(result.call.arguments, containsPair('operation', operation));
    await backend.emit({
      'type': 'writeSubmission',
      'generation': generation,
      'peripheral': 12,
      'operation': operation,
      'submission': 'submitted',
    });
    return result;
  }

  Future<void> notify(List<int> bytes) => backend.emit({
    'type': 'notification',
    'generation': generation,
    'peripheral': 12,
    'service': 20,
    'characteristic': 32,
    'notifying': true,
    'bytes': Uint8List.fromList(bytes),
  });

  Future<void> terminal() => backend.emit({
    'type': 'terminal',
    'generation': generation,
    'peripheral': 12,
    'reason': 'disconnected',
    'localRequested': true,
    'release': 'released',
  });
}

final class _ScanClock implements BleDiscoveryClock {
  final _watch = Stopwatch()..start();
  Duration _offset = Duration.zero;
  void Function()? _scanDeadline;
  @override
  Duration get now => _watch.elapsed + _offset;

  @override
  Timer schedule(Duration delay, void Function() wake) {
    _scanDeadline ??= wake;
    return Timer(delay, wake);
  }

  void finishScan() {
    _offset += BleDiscoveryOwner.scanBudget;
    _scanDeadline!();
  }

  void expireWork() => _offset += const Duration(seconds: workSeconds);
}
