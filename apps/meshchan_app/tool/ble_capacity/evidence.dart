import 'dart:async';

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'cases.dart';

const _schema = 'meshchan-2c4-capacity-v1';
const _observationSchema = 'meshchan-2c4-host-observation-v1';
const _stockObservationKind = 'operator-reported-stock';
final _sha = RegExp(r'^[0-9a-f]{64}$');
final _runId = RegExp(r'^[0-9a-f]{10}$');
final _basename = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,117}$');
const _officialImages = {
  'a560ef1e28a5bcb075aa2b1be74f9a1431f378c835aa1d78433075b74c6c8819',
  'a06596725844249bf7398f17a91ae0c9780db61b5479d519cfcf20f2c50396cc',
};
const _v119StockImages = {
  '271faa8fafc075193054697aa982db2592937ec3d4f9c4194bd44aa9e3643c8a',
  '3f2287aa5001b2acf01f7e33e8042920dd8310172c40521747448cc75bd55aa1',
};

void requireEvidence(bool valid, String reason) {
  if (!valid) throw FormatException(reason);
}

Map<String, dynamic> object(Object? value, String label) {
  if (value is Map<String, dynamic>) return value;
  throw FormatException('Missing or invalid $label.');
}

List<Object?> entries(Object? value, int count, String label) {
  if (value is List<Object?> && value.length == count) return value;
  throw FormatException('Wrong $label count.');
}

int integer(Object? value, int min, int max, String label) {
  if (value is int && value >= min && value <= max) return value;
  throw FormatException('Invalid $label.');
}

String fact(Object? value, String label) {
  if (value is String && value.trim().isNotEmpty && value.length <= 2048) {
    return value;
  }
  throw FormatException('Missing or invalid $label.');
}

String sha(Object? value) {
  requireEvidence(value is String && _sha.hasMatch(value), 'Invalid SHA-256.');
  return value as String;
}

Future<Map<String, dynamic>> readObject(String path) async {
  final file = File(path);
  requireEvidence(
    await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.file,
    'Expected a local regular evidence file.',
  );
  requireEvidence(
    await file.length() <= 65536,
    'Evidence JSON exceeds 64 KiB.',
  );
  return object(jsonDecode(await file.readAsString()), 'JSON object');
}

Future<void> saveNew(String path, Map<String, Object?> value) async {
  final file = File(path);
  await file.create(exclusive: true);
  await file.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(value)}\n',
    flush: true,
  );
}

Future<String> fileSha256(String path) async {
  final result = await Process.run('/usr/bin/shasum', [
    '-a',
    '256',
    path,
  ]).timeout(const Duration(seconds: 5));
  requireEvidence(result.exitCode == 0, 'Unable to hash an evidence file.');
  return sha((result.stdout as String).split(' ').first);
}

Future<String> bytesSha256(List<int> bytes) async {
  final process = await Process.start('/usr/bin/shasum', ['-a', '256']);
  final output = process.stdout.transform(utf8.decoder).join();
  final stderr = process.stderr.drain<void>();
  process.stdin.add(bytes);
  await process.stdin.close();
  try {
    final code = await process.exitCode.timeout(const Duration(seconds: 5));
    final digest = (await output).split(' ').first;
    await stderr;
    requireEvidence(code == 0, 'Unable to hash owned bytes.');
    return sha(digest);
  } on TimeoutException {
    process.kill();
    rethrow;
  }
}

Future<Map<String, Object?>> describeBytes(
  List<int> bytes, {
  bool includeHex = true,
}) async => {
  'length': bytes.length,
  'sha256': await bytesSha256(bytes),
  if (includeHex) 'hex': hexBytes(bytes),
};

const _extendedPeerSeconds = 60;
const _extendedWorkSeconds = 105;

Future<Map<String, Object?>> describeFixture(
  CapacityCase fixture,
  String runId, {
  bool extendedPeerWindow = false,
}) async => {
  'id': fixture.id,
  'direction': fixture.direction,
  'appNameUtf8Length': utf8.encode(fixture.appName(runId)).length,
  'commands': await Future.wait(
    fixture.commands(runId).map((value) => describeBytes(value)),
  ),
  if (fixture.inbound) ...{
    'peerPayload': await describeBytes(fixture.payload(runId)),
    'peerRoute': {
      'type': 'Flood',
      'descriptor': 255,
      'pathLength': 0,
      'dataType': capacityDataType,
    },
    'peerCommandLength': fixture.peerCommand(runId, 0).length,
    'channelFrameLength': fixture.payloadLength! + 9,
  },
  'limits': {
    'scans': 1,
    'connects': 1,
    'sessions': 1,
    'hostCommands': fixture.commandCount,
    'hostRfSends': 0,
    'independentPeerRfSends': fixture.inbound ? 1 : 0,
    'inboxReads': fixture.inbound ? 1 : 0,
    'inboxEntries': fixture.inbound ? 1 : 0,
    'scanSeconds': scanSeconds,
    'selectionSeconds': selectionSeconds,
    'initializationSeconds': initializationSeconds,
    'requestSeconds': requestSeconds,
    'peerHintSeconds': extendedPeerWindow ? _extendedPeerSeconds : peerSeconds,
    'workSeconds': extendedPeerWindow ? _extendedWorkSeconds : workSeconds,
    'releaseObservationSeconds': releaseSeconds,
  },
};

void validateBuild(Map<String, dynamic> build) {
  requireEvidence(
    build['bundleId'] == capacityBundleId &&
        build['entrypoint'] == capacityEntrypoint,
    'Wrong engineering bundle identity or entrypoint.',
  );
  for (final field in [
    'executableSha256',
    'dartAppSha256',
    'sourceManifestSha256',
    'darwinBackendSha256',
  ]) {
    sha(build[field]);
  }
  for (final field in [
    'sourceBase',
    'host',
    'flutter',
    'signature',
    'architectures',
  ]) {
    fact(build[field], 'build $field');
  }
}

final class CapacityPlan {
  CapacityPlan._(
    this.directory,
    this.runId,
    this.direction,
    this.build,
    this._observationCase,
    this.extendedPeerWindow,
  );

  final String directory;
  final String runId;
  final String direction;
  final Map<String, dynamic> build;
  final CapacityCase? _observationCase;
  final bool extendedPeerWindow;

  bool get hostObservationOnly => _observationCase != null;
  int get peerHintSeconds =>
      extendedPeerWindow ? _extendedPeerSeconds : peerSeconds;
  int get workBudgetSeconds =>
      extendedPeerWindow ? _extendedWorkSeconds : workSeconds;
  String get schema => hostObservationOnly ? _observationSchema : _schema;
  String get firmwareVersion => hostObservationOnly ? 'v1.19.0' : 'v1.18.0';

  List<CapacityCase> get cases => switch (_observationCase) {
    final selected? => [selected],
    null => capacityCases.where((c) => c.direction == direction).toList(),
  };

  static String newRunId() =>
      hexBytes(List<int>.generate(5, (_) => Random.secure().nextInt(256)));

  static Future<CapacityPlan> read(String directory) async {
    requireEvidence(
      directory.startsWith('/'),
      'Use an absolute evidence directory.',
    );
    final json = await readObject('$directory/plan.json');
    final schema = json['schema'];
    requireEvidence(
      schema == _schema || schema == _observationSchema,
      'Unexpected plan schema.',
    );
    final runId = fact(json['runId'], 'run ID');
    requireEvidence(_runId.hasMatch(runId), 'Invalid plan run ID.');
    final direction = fact(json['direction'], 'direction');
    requireEvidence(
      direction == 'rx' || direction == 'tx',
      'Invalid plan direction.',
    );
    final build = object(json['build'], 'build');
    validateBuild(build);
    final observationCase = schema == _observationSchema
        ? _reviewedCase(json['observationCase'])
        : null;
    requireEvidence(
      observationCase == null || observationCase.direction == direction,
      'Observed case has the wrong direction.',
    );
    final peerWindow = json['peerWindow'];
    requireEvidence(
      peerWindow == null ||
          peerWindow == 'extended-stock-long' &&
              _isLongInbound(observationCase),
      'Extended peer waiting requires a stock long inbound case.',
    );
    final plan = CapacityPlan._(
      directory,
      runId,
      direction,
      build,
      observationCase,
      peerWindow != null,
    );
    final expected = await Future.wait(
      plan.cases.map(
        (c) => describeFixture(
          c,
          runId,
          extendedPeerWindow: plan.extendedPeerWindow,
        ),
      ),
    );
    requireEvidence(
      jsonEncode(expected) == jsonEncode(json['fixtures']),
      'Plan fixtures or limits changed.',
    );
    return plan;
  }

  static Future<void> create(
    String directory,
    String direction,
    Map<String, dynamic> build,
  ) => _create(directory, direction, build);

  static Future<void> createObservation(
    String directory,
    String caseId,
    Map<String, dynamic> build,
  ) {
    final fixture = _reviewedCase(caseId);
    return _create(
      directory,
      fixture.direction,
      build,
      observationCase: fixture,
    );
  }

  static CapacityCase _reviewedCase(Object? id) => capacityCases.singleWhere(
    (fixture) => fixture.id == id,
    orElse: () => throw const FormatException(
      'Host observation requires one exact reviewed case.',
    ),
  );

  static bool _isLongInbound(CapacityCase? fixture) =>
      fixture?.id == 'rx-173' || fixture?.id == 'rx-174';

  static Future<void> _create(
    String directory,
    String direction,
    Map<String, dynamic> build, {
    CapacityCase? observationCase,
  }) async {
    requireEvidence(
      directory.startsWith('/'),
      'Use an absolute evidence directory.',
    );
    requireEvidence(
      direction == 'rx' || direction == 'tx',
      'Invalid plan direction.',
    );
    validateBuild(build);
    requireEvidence(
      await FileSystemEntity.type(directory, followLinks: false) ==
          FileSystemEntityType.notFound,
      'Create the plan in a new private directory.',
    );
    final runId = newRunId();
    final plan = CapacityPlan._(
      directory,
      runId,
      direction,
      build,
      observationCase,
      _isLongInbound(observationCase),
    );
    final fixtures = await Future.wait(
      plan.cases.map(
        (c) => describeFixture(
          c,
          runId,
          extendedPeerWindow: plan.extendedPeerWindow,
        ),
      ),
    );
    await Directory(directory).create();
    // Receipts may contain owned synthetic bytes or private evidence references.
    final status = await Process.run('/bin/chmod', ['700', directory]);
    requireEvidence(
      status.exitCode == 0,
      'Cannot make the evidence directory private.',
    );
    await saveNew('$directory/plan.json', {
      'schema': plan.schema,
      'runId': runId,
      'direction': direction,
      'build': build,
      'fixtures': fixtures,
      if (observationCase != null) 'observationCase': observationCase.id,
      if (plan.extendedPeerWindow) 'peerWindow': 'extended-stock-long',
    });
    for (final fixture in plan.cases) {
      await Directory(plan.caseDirectory(fixture)).create();
      await saveNew('${plan.caseDirectory(fixture)}/preflight.template.json', {
        ...plan.identity(fixture),
        'authorizationEvidence': null,
        'hostEvidence': null,
        'physicalTargetEvidence': null,
        'ownedTargetLabel': null,
        'installedImageEvidence': null,
        'exclusiveAndQuietEvidence': null,
        'priorCommandDispositionEvidence': null,
        'model': 'Heltec V4.3',
        'chip': 'ESP32-S3',
        'firmwareVariant': 'Companion Bluetooth',
        'firmwareVersion': plan.firmwareVersion,
        'firmwareBuildSha256': plan.hostObservationOnly ? 'unknown' : null,
        'imageKind': plan.hostObservationOnly ? _stockObservationKind : null,
        if (plan.hostObservationOnly) ...{
          'operatorFirmwareReport': null,
          'priorCommandFence': null,
        } else ...{
          'instrumentationDifferenceEvidence': null,
        },
        'pairingState': null,
        if (fixture.inbound) ...{
          'inboxIsolationEvidence': null,
          'peerConfigurationEvidence': null,
          'peerObserver': null,
          'peerChannelIndex': null,
          'targetChannelIndex': null,
        },
        if (!plan.hostObservationOnly) 'firmwareObserver': null,
      });
    }
  }

  CapacityCase caseFor(String id) => cases.singleWhere(
    (c) => c.id == id,
    orElse: () =>
        throw const FormatException('Case is outside this ordered plan.'),
  );

  String caseDirectory(CapacityCase fixture) => '$directory/${fixture.id}';

  Map<String, Object?> identity(CapacityCase fixture) => {
    'schema': schema,
    'runId': runId,
    'caseId': fixture.id,
    'attemptId': '$runId/${fixture.id}',
    'bundleId': capacityBundleId,
    'executableSha256': build['executableSha256'],
    'dartAppSha256': build['dartAppSha256'],
    if (hostObservationOnly) ...{
      'observationScope': 'stock-v1.19-host-only',
      'qualificationEligible': false,
    },
  };

  void checkIdentity(CapacityCase fixture, Map<String, dynamic> json) {
    for (final item in identity(fixture).entries) {
      requireEvidence(
        json[item.key] == item.value,
        'Wrong case, attempt, or build identity.',
      );
    }
  }
}

final class CapacityPreflight {
  CapacityPreflight._(
    this.firmwareBuild,
    this.imageKind,
    this.targetLabel,
    this.firmwareObserver,
    this.peerObserver,
    this.peerChannelIndex,
    this.targetChannelIndex,
    this.digest,
  );

  final String firmwareBuild;
  final String imageKind;
  final String targetLabel;
  final String? firmwareObserver;
  final String? peerObserver;
  final int? peerChannelIndex;
  final int? targetChannelIndex;
  final String digest;

  static Future<CapacityPreflight> read(
    CapacityPlan plan,
    CapacityCase fixture,
  ) async {
    requireEvidence(
      identical(plan.caseFor(fixture.id), fixture),
      'Preflight does not belong to the selected plan.',
    );
    final path = '${plan.caseDirectory(fixture)}/preflight.json';
    final before = await fileSha256(path);
    final json = await readObject(path);
    plan.checkIdentity(fixture, json);
    requireEvidence(
      json['model'] == 'Heltec V4.3' &&
          json['chip'] == 'ESP32-S3' &&
          json['firmwareVersion'] == plan.firmwareVersion &&
          json['firmwareVariant'] == 'Companion Bluetooth',
      'Preflight target falls outside the selected firmware scope.',
    );
    requireEvidence(
      ['bonded', 'unpaired'].contains(json['pairingState']),
      'Pairing state needs independent confirmation.',
    );
    for (final field in [
      'authorizationEvidence',
      'hostEvidence',
      'physicalTargetEvidence',
      'installedImageEvidence',
      'exclusiveAndQuietEvidence',
      'priorCommandDispositionEvidence',
      if (fixture.inbound) ...[
        'inboxIsolationEvidence',
        'peerConfigurationEvidence',
      ],
    ]) {
      fact(json[field], field);
    }
    final peer = fixture.inbound
        ? fact(json['peerObserver'], 'independent peer observer')
        : null;
    final firmware = plan.hostObservationOnly
        ? null
        : fact(json['firmwareObserver'], 'independent firmware observer');
    requireEvidence(
      (firmware == null || (firmware != peer && firmware != 'host')) &&
          peer != 'host',
      'Independent observer identities must be distinct.',
    );
    final imageKind = fact(json['imageKind'], 'installed image kind');
    final String image;
    if (plan.hostObservationOnly) {
      fact(json['operatorFirmwareReport'], 'operator firmware report');
      requireEvidence(
        const {
          'verified-disposition',
          'verified-isolated-start',
        }.contains(json['priorCommandFence']),
        'Choose an independently verified prior command and reply fence.',
      );
      requireEvidence(
        imageKind == _stockObservationKind,
        'Observation requires an operator-reported stock image.',
      );
      image = json['firmwareBuildSha256'] == 'unknown'
          ? 'unknown'
          : sha(json['firmwareBuildSha256']);
      requireEvidence(
        image == 'unknown' || _v119StockImages.contains(image),
        'Digest falls outside the reviewed v1.19 OLED assets.',
      );
    } else {
      image = sha(json['firmwareBuildSha256']);
      requireEvidence(
        imageKind == 'official' || imageKind == 'instrumented',
        'Identify the installed image as official or instrumented.',
      );
      if (imageKind == 'official') {
        requireEvidence(
          _officialImages.contains(image),
          'Official image hash falls outside the planned OLED variant.',
        );
      } else {
        fact(
          json['instrumentationDifferenceEvidence'],
          'reviewed instrumentation difference',
        );
      }
    }
    requireEvidence(
      before == await fileSha256(path),
      'Preflight changed during validation.',
    );
    return CapacityPreflight._(
      image,
      imageKind,
      fact(json['ownedTargetLabel'], 'owned target label'),
      firmware,
      peer,
      fixture.inbound
          ? integer(json['peerChannelIndex'], 0, 255, 'peer channel index')
          : null,
      fixture.inbound
          ? integer(json['targetChannelIndex'], 0, 255, 'target channel index')
          : null,
      before,
    );
  }
}

Future<Uint8List> checkedBytes(Object? value, [List<int>? expected]) async {
  final json = object(value, 'byte receipt');
  final bytes = unhex(json['hex']);
  requireEvidence(
    json['length'] == bytes.length &&
        json['sha256'] == await bytesSha256(bytes),
    'Byte count or digest disagrees with receipt.',
  );
  requireEvidence(
    expected == null || sameBytes(expected, bytes),
    'Receipt content disagrees with the independent fixture.',
  );
  return bytes;
}

Future<Map<String, dynamic>> _capture(
  CapacityPlan plan,
  CapacityCase fixture,
  String file,
  String source,
  String observer,
) async {
  final json = await readObject('${plan.caseDirectory(fixture)}/$file');
  plan.checkIdentity(fixture, json);
  requireEvidence(
    json['source'] == source && json['observer'] == observer,
    'Independent receipt has the wrong source or observer.',
  );
  final artifact = fact(json['captureFile'], 'independent capture filename');
  requireEvidence(
    _basename.hasMatch(artifact) &&
        artifact != file &&
        !const {
          'preflight.json',
          'preflight.template.json',
          'started.json',
          'host.json',
          'peer.json',
          'firmware.json',
          'late-release.json',
        }.contains(artifact),
    'Independent receipt needs its own capture artifact.',
  );
  final artifactPath = '${plan.caseDirectory(fixture)}/$artifact';
  requireEvidence(
    await FileSystemEntity.type(artifactPath, followLinks: false) ==
        FileSystemEntityType.file,
    'Independent capture artifact is missing or is not a regular file.',
  );
  requireEvidence(
    sha(json['captureSha256']) == await fileSha256(artifactPath),
    'Independent capture digest differs.',
  );
  final capture = await readObject(artifactPath);
  plan.checkIdentity(fixture, capture);
  requireEvidence(
    capture['source'] == source && capture['observer'] == observer,
    'Independent capture has the wrong source or observer.',
  );
  fact(
    capture['captureProvenance'],
    'independent observation point and capture method',
  );
  return {
    ...capture,
    'captureFile': artifact,
    'captureSha256': json['captureSha256'],
  };
}

Future<Map<String, Object?>> verifyCapacityCase(
  CapacityPlan plan,
  CapacityCase fixture,
) async {
  requireEvidence(
    !plan.hostObservationOnly,
    'Host observation receipts are ineligible for capacity qualification.',
  );
  final preflight = await CapacityPreflight.read(plan, fixture);
  final started = await readObject(
    '${plan.caseDirectory(fixture)}/started.json',
  );
  plan.checkIdentity(fixture, started);
  requireEvidence(
    started['preflightSha256'] == preflight.digest &&
        DateTime.tryParse(fact(started['startedAtUtc'], 'execution timestamp'))
                ?.isUtc ==
            true,
    'Execution did not start with the matching preflight.',
  );
  final host = await readObject('${plan.caseDirectory(fixture)}/host.json');
  plan.checkIdentity(fixture, host);
  requireEvidence(
    host['outcome'] == 'completed' &&
        host['preflightSha256'] == preflight.digest,
    'Host did not complete the matching case and preflight.',
  );
  final gatt = object(host['gatt'], 'GATT maximums');
  final maximum = integer(
    gatt['withResponseMaximum'],
    1,
    0x7fffffff,
    'write API maximum',
  );
  final ceiling = integer(gatt['sendLimit'], 1, 176, 'effective send limit');
  requireEvidence(
    ceiling <= maximum && gatt['negotiatedMtu'] == 'unknown',
    'Invalid GATT observation.',
  );
  final withoutResponse = gatt['withoutResponseMaximum'];
  if (withoutResponse != null) {
    integer(withoutResponse, 0, 0x7fffffff, 'without-response maximum');
  }
  final release = object(host['release'], 'host release');
  requireEvidence(
    release['observation'] == 'released' &&
        release['terminalReleased'] == true &&
        release['terminalReason'] == 'disconnected' &&
        release['terminalError'] == null &&
        release['localRequested'] == true &&
        release['rootSettled'] == true &&
        release['scanSettled'] == true &&
        release['backendDetached'] == true,
    'Host release is unconfirmed.',
  );
  final expectedCommands = fixture.commands(plan.runId);
  final commands = entries(
    host['commands'],
    expectedCommands.length,
    'host command',
  );
  for (var i = 0; i < commands.length; i++) {
    final command = object(commands[i], 'host command');
    requireEvidence(
      command['operation'] == i + 1 &&
          command['localCompletion'] == true &&
          command['submission'] == 'submitted' &&
          expectedCommands[i].length <= ceiling,
      'Incorrect command operation or unconfirmed local write.',
    );
    await checkedBytes(command, expectedCommands[i]);
  }
  final types = [
    'deviceInfo',
    'selfInfo',
    if (fixture.inbound) ...['waiting', 'channel'],
  ];
  final native = entries(host['native'], types.length, 'native frame');
  final root = entries(host['root'], types.length, 'root frame');
  var previousSequence = 0;
  var previousNativeOrder = 0;
  var previousRootOrder = 0;
  for (var i = 0; i < types.length; i++) {
    final n = object(native[i], 'native frame');
    final r = object(root[i], 'root frame');
    final nOrder = integer(
      n['order'],
      previousNativeOrder + 1,
      128,
      'native frame order',
    );
    final rOrder = integer(
      r['order'],
      max(previousRootOrder, nOrder) + 1,
      128,
      'root frame order',
    );
    requireEvidence(
      n['kind'] == types[i] &&
          r['kind'] == types[i] &&
          n['error'] == null &&
          n['notifying'] == true &&
          sha(n['sha256']) == sha(r['sha256']) &&
          integer(n['length'], 1, 176, 'native frame size') == r['length'],
      'Native and root frames disagree in kind, status, size, or content.',
    );
    previousSequence = integer(
      n['sequence'],
      previousSequence + 1,
      0x7fffffff,
      'native event sequence',
    );
    previousNativeOrder = nOrder;
    previousRootOrder = rOrder;
  }
  integer(
    release['terminalSequence'],
    previousSequence + 1,
    0x7fffffff,
    'terminal event sequence',
  );
  final firmware = await _capture(
    plan,
    fixture,
    'firmware.json',
    fixture.inbound ? 'firmwareNotifyEmission' : 'firmwareCommandIngress',
    preflight.firmwareObserver!,
  );
  requireEvidence(
    sha(firmware['firmwareBuildSha256']) == preflight.firmwareBuild,
    'Firmware evidence names a different installed build.',
  );
  final mtu = firmware['negotiatedMtu'];
  if (mtu != 'unknown') integer(mtu, 23, 517, 'observed negotiated MTU');
  final result = <String, Object?>{
    ...plan.identity(fixture),
    'result': 'qualified-case',
    'imageKind': preflight.imageKind,
    'firmwareBuildSha256': preflight.firmwareBuild,
    'withResponseMaximum': maximum,
    'withoutResponseMaximum': withoutResponse,
    'negotiatedMtu': mtu,
    'localWriteCompletion': true,
    'companionReply': true,
    'release': 'released',
  };
  if (!fixture.inbound) {
    final received = entries(
      firmware['ingress'],
      1,
      'firmware APP_START ingress',
    );
    final ingress = object(received.single, 'firmware APP_START ingress');
    requireEvidence(
      ingress['commandOrdinal'] == 2,
      'Wrong APP_START ingress order.',
    );
    await checkedBytes(ingress, expectedCommands[1]);
    return {
      ...result,
      'firmwareIngressLength': expectedCommands[1].length,
      'firmwareIngressSha256': ingress['sha256'],
    };
  }
  requireEvidence(
    host['sessionReadMatched'] == true,
    'The sole Session read did not return the matching payload.',
  );
  final peer = await _capture(
    plan,
    fixture,
    'peer.json',
    'independentPeerSend',
    preflight.peerObserver!,
  );
  requireEvidence(
    peer['captureSha256'] != firmware['captureSha256'] &&
        peer['captureFile'] != firmware['captureFile'],
    'Peer send and firmware emissions need separate captures.',
  );
  final sends = entries(peer['sends'], 1, 'independent peer send');
  final sent = object(sends.single, 'independent peer send');
  requireEvidence(
    sent['sendOrdinal'] == 1 && sent['sendObserved'] == true,
    'The independent peer send is unconfirmed.',
  );
  await checkedBytes(
    sent,
    fixture.peerCommand(plan.runId, preflight.peerChannelIndex!),
  );
  final emissions = entries(
    firmware['emissions'],
    2,
    'firmware notification emission',
  );
  final waiting = object(emissions[0], 'firmware queue hint');
  final packet = object(emissions[1], 'firmware channel response');
  requireEvidence(
    waiting['emissionOrdinal'] == 1 &&
        packet['emissionOrdinal'] == 2 &&
        const ['success', 'unknown'].contains(waiting['notifyApiResult']) &&
        const ['success', 'unknown'].contains(packet['notifyApiResult']),
    'Firmware notification order or status is invalid.',
  );
  await checkedBytes(waiting, [0x83]);
  requireEvidence(
    waiting['sha256'] == object(native[2], 'native hint')['sha256'],
    'Firmware hint disagrees with the native event.',
  );
  final expectedFrame = await checkedBytes(packet);
  final decoded = fixture.validateChannel(
    expectedFrame,
    plan.runId,
    preflight.targetChannelIndex!,
  );
  await checkedBytes(native[3], expectedFrame);
  await checkedBytes(root[3], expectedFrame);
  return {
    ...result,
    'independentPeerSends': 1,
    'channelFrameLength': expectedFrame.length,
    'channelFrameSha256': packet['sha256'],
    'payloadLength': decoded.payload.length,
    'channelIndex': decoded.channelIndex,
    'routeMetadata': decoded.routeMetadata,
    'snrQuarterDb': decoded.snrQuarterDb,
    'dataType': decoded.dataType,
  };
}

Future<void> requirePriorCases(
  CapacityPlan plan,
  CapacityCase fixture,
  CapacityPreflight preflight,
) async {
  if (plan.hostObservationOnly) {
    requireEvidence(
      identical(plan.cases.single, fixture),
      'Observation case is outside this one-case plan.',
    );
    return;
  }
  for (final prior in plan.cases.takeWhile((c) => c != fixture)) {
    final priorPreflight = await CapacityPreflight.read(plan, prior);
    requireEvidence(
      priorPreflight.firmwareBuild == preflight.firmwareBuild &&
          priorPreflight.targetLabel == preflight.targetLabel,
      'Ordered cases need the same target and installed build evidence.',
    );
    await verifyCapacityCase(plan, prior);
  }
}
