"""Independent, value-redacting assertions for the Phase 2D product matrix."""
import base64
from contextlib import closing
from datetime import UTC, datetime, timedelta
import json
import re
import sqlite3

from check_schema_compatibility import database_files, rows
from schema1_samples import (HISTORICAL_PAYLOADS, PRODUCERS, canonical, hex_dump_pattern,
                             require, snapshot, validate)

DB = 'meshchan.sqlite'
NAME = 'Interop endpoint A'
HOST = '127.0.0.1'
DRAFT = ['draft', 'list', '--json']
# TCP content, BLE Ping content and route, and historical payloads.
BLE_ROUTE_HEX = 'be91dc4f'
PRIVATE_HEX = ('003c3eff', '00f9e3a8b7c1fe', BLE_ROUTE_HEX, *HISTORICAL_PAYLOADS)
PRIVATE_SEQUENCES = tuple(bytes.fromhex(marker) for marker in PRIVATE_HEX)
PRIVATE_BYTES = tuple(map(tuple, PRIVATE_SEQUENCES))
PRIVATE_HEX_DUMP = hex_dump_pattern(PRIVATE_HEX)
# A truncated frame may contain the entire private sequence but no closing bracket.
PRIVATE_DECIMAL = re.compile(
    r'(?:\[|,)\s*(?:' + '|'.join(r'\s*,\s*'.join(map(str, raw)) for raw in PRIVATE_BYTES)
    + r')(?=\s*(?:,|\]|\.{3}|…|[\r\n]|$))')
# Unpadded substrings also match padded output. Base64 is case-sensitive.
PRIVATE_BASE64 = {encode(raw).decode('ascii').rstrip('=') for raw in PRIVATE_SEQUENCES
                  for encode in (base64.b64encode, base64.urlsafe_b64encode)}
BASE64_TOKEN = re.compile(r'[A-Za-z0-9+/_-]{6,}')
# Plain-text output also contains ordinary labels. Restrict this check to
# numeric runtime details and leave saved ports to their fixture-specific rule.
PRIVATE_NUMERIC_LABELS = (
    'rssi', 'token', 'dispatch token', 'fence dispatch address', 'selection token', 'selection id',
    'peripheral', 'peripheral id', 'generation', 'scan generation', 'row index',
    'scan number', 'discovery generation',
    'row position', 'run nonce', 'pointer',
    'local test id', 'peer test id', 'sender test id', 'target test id',
)
PRIVATE_NUMERIC_FIELDS = {label.replace(' ', '') for label in PRIVATE_NUMERIC_LABELS}
PRIVATE_FIELDS = PRIVATE_NUMERIC_FIELDS | {
    'profileid', 'porthint', 'connectionid', 'savedid', 'lastused', 'endpoint',
    'port', 'savedport', 'tcpport', 'host', 'portpath',
    'evidence', 'payload', 'content', 'advertisedname',
    'pathkey', 'pathhex', 'peeridentity', 'rawframe', 'commandpathevidence',
    'transport', 'transporttype', 'savedconnectionid',
}
DART_KEY = re.compile(r'\s*(\w+)\s*:')
KEY_SEPARATOR = re.compile(r'\s*:')
# Dart prints Uint8List values such as runNonce as decimal lists. Match
# the first number after the opening bracket, even if the output is truncated.
# Keep the expression portable to Dart's RegExp for rendered History.
NUMERIC_LABEL = '|'.join(label.replace(' ', r'[\s_-]*') for label in PRIVATE_NUMERIC_LABELS)
# The one-byte historical Send route is only sensitive in a route context.
SEND_PATH = r'(?:0xA7|A7|167)'
NUMERIC_ASSIGNMENT = re.compile(
    rf'''\b(?:route|path)(?:[\s_-]*hex)?\b["']?(?:\s*[:=]\s*|\s+)["']?(?:\[\s*)?{SEND_PATH}\b|'''
    # selectedBleLabel appends this suffix. Keep ordinary "Scan 42 devices" valid.
    r'·\s*scan\s+\d+\b|'
    # BLE discovery rows may omit the name or signal. The separator also
    # distinguishes an unsigned RSSI from ordinary TX power metadata.
    r'\(device\s+\d+\)|(?:[+-]|·\s*)\d+\s*dBm\b|'
    # BleDiscoveryOwner._mintTarget encodes 18 random bytes and a base-36 counter.
    r'''\bselection[\s_-]*(?:id|token)\b["']?(?:\s*[:=]\s*|\s+)["']?[a-z0-9_-]{24}\.[a-z0-9]+\b|'''
    r'''\b(?:local|peer|sender|target)[\s_-]*test[\s_-]*id\b["']?(?:\s*[:=]\s*|\s+)["']?[0-9a-f]{8}\b|'''
    r'''\brun[\s_-]*nonce\b["']?(?:\s*[:=]\s*|\s+)["']?[0-9a-f]{32}\b|'''
    rf'''\b(?:{NUMERIC_LABEL})\b["']?(?:\s*[:=]\s*|\s+)["']?(?:\[\s*)?'''
    r'[+-]?(?:0x[\da-f]+|\d+)\b', re.I)


def saved_port_pattern(port):
    # Share this expression with the History widget. A bare integer could
    # instead be a duration, timestamp component or part of a run ID.
    require(type(port) is int and 0 < port <= 65535, 'Invalid saved TCP port')
    return rf'\b(?:port|tcp[_ -]?port|saved[_ -]?port)\b"?\s*(?:[:=]\s*|is\s+)?"?{port}\b'


def contains_private_frame(text):
    # A header shifts Base64 groups, so search the decoded bytes as well.
    for match in BASE64_TOKEN.finditer(text):
        token = match.group()
        if len(token) % 4 == 1:
            continue
        token = token.replace('-', '+').replace('_', '/')
        frame = base64.b64decode(token + '=' * (-len(token) % 4), validate=True)
        if any(raw in frame for raw in PRIVATE_SEQUENCES):
            return True
    return False


def scan_markers(text, markers, path):
    folded = text.casefold()
    require(not any(m.search(folded) if isinstance(m, re.Pattern) else m.casefold() in folded
                    for m in markers if m)
            and not any(encoded in text for encoded in PRIVATE_BASE64)
            and not contains_private_frame(text),
            'Private marker at ' + path)


def same(actual, expected, stage):
    require(canonical(actual) == canonical(expected), stage)


def private_copy(directory):
    require(directory.resolve() == directory and (directory / DB).is_file()
            and all(p.is_file() and not p.is_symlink() and p.stat().st_nlink == 1
                    for p in directory.iterdir()), 'Missing or linked database copy')


def unchanged_files(before, after):
    require(before[''] and before == after, 'SQLite file set or bytes changed')


def original(directory, name, receipt, baseline):
    private_copy(directory)
    unchanged_files(receipt['sqlite'], database_files(directory))
    require(receipt['producer']['commit'] == PRODUCERS[name][0], 'Wrong producer')
    same(snapshot(directory), baseline, 'Not a pristine schema 1 copy')
    runs = validate(baseline, name, receipt['recording']['runIds'])
    require([len(baseline['rows'][k]) for k in ('stored_drafts', 'stored_profiles',
            'stored_settings', 'stored_runs')] == ([1, 2, 1, 1] if name == 'dev2' else [1, 3, 1, 4]),
            'Wrong producer counts')
    if name == 'pr79':
        require(any(json.loads(r['cleanup_json'])['aggregate'] == 'failed' for r in runs),
                'Missing historical cleanup failure')


def state(directory):
    private_copy(directory)
    data = rows(directory, expected_version=2)
    with closing(sqlite3.connect((directory / DB).as_uri() + '?mode=ro', uri=True)) as db:
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)]
                and not db.execute('PRAGMA foreign_key_check').fetchall(), 'Damaged database')
        for table in ('stored_connections', 'stored_selection'):
            data[table] = db.execute('SELECT * FROM ' + table + ' ORDER BY 1').fetchall()
    return data


def addition(before, after, table, identity):
    extra = [row for row in after[table] if row[0] == identity]
    require(len(extra) == 1, 'Missing unique addition to ' + table)
    same(after, {**before, table: sorted([*before[table], *extra])}, 'Unexpected changes to ' + table)
    return extra[0]


def stamp(us):
    return (datetime(1970, 1, 1, tzinfo=UTC) + timedelta(microseconds=us)).strftime(
        '%Y-%m-%dT%H:%M:%S.%fZ')


def success(value):
    require(value['schemaVersion'] == 1 and value['exitCode'] == 0
            and value['operationSucceeded'] is True and value['failure'] is None
            and value['maintenance']['latest']['state'] == 'completed'
            and value['maintenance']['unacknowledgedFailureCount'] == 0
            and value['storageClose'] == {'state': 'closed', 'error': None}
            and value['hostCleanup'] == 'succeeded' and not value['additionalFailures'],
            'Incomplete command, maintenance or close')


def draft(value, data):
    row, = data['stored_drafts']
    item = dict(id=row[0], title=row[1], bodyUtf8ByteLength=len(row[2].encode()),
                createdAt=stamp(row[3]), updatedAt=stamp(row[4]), revision=row[5])
    expected = success_envelope(value, 'draft', 'list')
    expected.update(committed=None, nextCursor=None, items=[item])
    same(value, expected, 'Unexpected draft list response')


def refused(value, error, code):
    reason = 'data_directory_busy' if code == 69 else 'unsupported_database_version'
    failure = dict(domain='storage', source='open', code=reason, cleanupUnconfirmed=False)
    same(value, dict(schemaVersion=1, command='draft', action='list', operationSucceeded=False,
                     committed=False, reason='business_failure', exitCode=code, failure=failure,
                     maintenance=None, storageClose=None, hostCleanup='succeeded',
                     additionalFailures=[]), 'Wrong open refusal')
    prefix = 'Error: Business operation failed: '
    require(error.startswith(prefix), 'Missing classified error')
    same(json.loads(error[len(prefix):]), failure, 'Unexpected error output')


def released(value):
    same(value, dict(event='release', canExit=True, resourcesReleased=True, workerExited=True,
                     owner='released', pendingCount=0, openPortCount=0), 'Incomplete App Quit')


def counts(value, n):
    same(value, dict(event='counts', a=0, b=n, ping=n, eof=n), 'Wrong TCP traffic')


def ordered(data):
    return sorted(data['stored_runs'], key=lambda row: (row[5], row[0]), reverse=True)


def links(data):
    return [dict(runId=r[0], profileId=r[3]) for r in ordered(data)]


def ready(value, data, mode):
    settings = data['stored_settings'] or [(1, None, 1000)]
    candidate = value['savedId'] if mode == 'save' else data['stored_selection'][0][1]
    require(mode != 'save' or candidate, 'Missing confirmation')
    phase = 'confirmed' if mode == 'save' else 'pending' if candidate else 'manual'
    profiles = [dict(id=p[0], name=p[1], portHint=p[2]) for p in data['stored_profiles']]
    value['profiles'].sort(key=lambda p: p['id'])
    same(value, dict(event='ready', savedId=candidate, phase=phase, profiles=profiles,
                     drafts=[dict(id=d[0], title=d[1], body=d[2], revision=d[5])
                             for d in data['stored_drafts']], defaultProfileId=settings[0][1],
                     historyLimit=settings[0][2], history=links(data)), 'App business data or selection')
    return candidate


def scan(value, markers, path='diagnostics'):
    """Use structural offsets only. A private key must never become part of the error."""
    if isinstance(value, dict):
        for i, (key, child) in enumerate(value.items()):
            scan(key, markers, f'{path}.key[{i}]')
            field = key.lower().replace('_', '')
            require(field not in PRIVATE_FIELDS, f'Private field at {path}[{i}]')
            if field in ('path', 'route'):
                raw = child == [167] or child == 167 or (
                    isinstance(child, str) and re.fullmatch(SEND_PATH, child, re.I))
                require(not raw, f'Private field at {path}[{i}]')
            scan(child, markers, f'{path}[{i}]')
    elif isinstance(value, (list, tuple)):
        for i, child in enumerate(value):
            # A frame can wrap the private bytes with a header and trailer.
            for marker in PRIVATE_BYTES:
                if child == marker[0] and tuple(value[i:i + len(marker)]) == marker:
                    raise ValueError('Raw content at ' + path)
            scan(child, markers, f'{path}[{i}]')
    elif isinstance(value, str):
        scan_markers(value, markers, path)
        require(not PRIVATE_DECIMAL.search(value) and not PRIVATE_HEX_DUMP.search(value),
                'Raw content at ' + path)
        require(not NUMERIC_ASSIGNMENT.search(value), 'Private field at ' + path)
        for _, fragment in diagnostic_fragments(value):
            scan(fragment, markers, path + '.json')


def diagnostic_fragments(text):
    decoder = json.JSONDecoder()
    offset = 0
    map_depth = 0
    field_start = False
    while offset < len(text):
        if text[offset] in '{["':
            try:
                value, end = decoder.raw_decode(text, offset)
            except ValueError:
                pass
            else:
                # A truncated object can still contain a complete JSON key.
                if field_start and isinstance(value, str) and KEY_SEPARATOR.match(text, end):
                    value = {value: None}
                yield offset, value
                field_start = False
                offset = end
                continue
        # Dart Map.toString() emits unquoted keys. Check only field positions
        # in maps and reuse the JSON field policy without evaluating values.
        if text[offset] == '{':
            map_depth += 1
        elif text[offset] == '}':
            map_depth = max(0, map_depth - 1)
        if map_depth and text[offset] in '{,':
            field_start = True
            key = DART_KEY.match(text, offset + 1)
            if key:
                yield key.start(1), {key.group(1): None}
        elif not text[offset].isspace():
            field_start = False
        offset += 1


def scan_ble_log(text, markers, mode):
    """The saved BLE producer runs one named test per expanded reporter log."""
    events = re.findall(r'^\d+:\d+(?::\d+)? (\+\d+.*)$', text, re.MULTILINE)
    require(len(events) == 3
            and re.fullmatch(r'\+0: loading (?:.*/)?test/ble/ble_recorded_process_test\.dart', events[0])
            and events[1] == f'+0: {mode}'
            and events[2] == '+1: All tests passed!', 'Incomplete or mismatched BLE log: ' + mode)
    scan_log(text, markers, mode)


def scan_log(text, markers, path='diagnostics'):
    """Scan raw text and structured values embedded in Flutter reporter lines."""
    for number, line in enumerate(text.splitlines(), 1):
        scan_markers(line, markers, f'{path} line {number}')
    previous, number = 0, 1
    for offset, fragment in diagnostic_fragments(text):
        number += text.count('\n', previous, offset)
        previous = offset
        scan(fragment, markers, f'{path} line {number}')
    # Give structured diagnostics precedence so errors retain the opening line.
    if match := PRIVATE_DECIMAL.search(text) or PRIVATE_HEX_DUMP.search(text):
        number = text.count('\n', 0, match.start()) + 1
        raise ValueError(f'Raw content at {path} line {number}')
    if match := NUMERIC_ASSIGNMENT.search(text):
        number = text.count('\n', 0, match.start()) + 1
        raise ValueError(f'Private field at {path} line {number}')


def scan_business(data, markers, *, ble):
    for table in ('stored_drafts', 'stored_settings', 'stored_runs'):
        scan(data[table], markers, table)
    for index, row in enumerate(data['stored_profiles']):
        parameters = json.loads(row[4])
        # Only the local preset owns these IDs. Never exempt a run or export.
        if 'endpoints' in parameters:
            endpoints = parameters.pop('endpoints')
            require(isinstance(endpoints, dict) and set(endpoints) == {'localTestId', 'peerTestId'}
                    and all(type(v) is int and 1 <= v <= 0xffffffff for v in endpoints.values())
                    and endpoints['localTestId'] != endpoints['peerTestId'],
                    'Invalid local preset endpoints')
        if ble:
            # Both seeded BLE presets own this exact route. Only their local
            # parameters may contain it. Never exempt a run or export field.
            same(parameters.pop('route', None),
                 dict(routeDescriptor=66, path=list(bytes.fromhex(BLE_ROUTE_HEX))),
                 'Unexpected BLE preset route')
        elif (parameters.get('operation') == 'send'
              and parameters.get('route') == dict(routeDescriptor=1, path=[167])):
            # Only the historical Send preset may retain this raw path.
            parameters.pop('route')
        scan([*row[:4], parameters, *row[5:]], markers, f'stored_profiles[{index}]')


def ping_shape(configuration, result, cleanup, ble, *, app_tcp=False):
    def keys(item, names):
        require(set(item) == set(names.split()), 'Unexpected Ping projection fields')
    budgets = dict(requestTimeoutSeconds=2 if ble else 7,
                   initializationTimeoutSeconds=4 if ble else 15, startupDelayMilliseconds=0,
                   taskTimeoutSeconds=8 if ble else 15)
    same(configuration, dict(operation='ping', budgets=budgets, appTargetVersion=3,
                             maxQueuedCommands=8, sendChannelIndex=17 if ble else 3,
                             receiveChannelIndex=29 if ble else 2, maxEntries=16 if ble else 128,
                             maxReadsPerBatch=8, diagnosticWireVersion=1, diagnosticDataType=65535,
                             responseTimeoutSeconds=1 if ble else 4, contentByteLength=7 if ble else 4,
                             route=dict(routeDescriptor=66 if ble else 255, pathByteCount=4 if ble else 0)),
         'Unexpected effective Ping configuration')
    keys(result, 'operation reason stage failure send reception processedEntries matchingPongObserved '
         'exactContentValidated roundTripSucceeded firstMatchingPongElapsedUs applicationRttUs '
         'matchingPongDuplicates')
    keys(result['send'], 'attempted pendingAtTermination deviceAcceptanceConfirmed dispatched '
         'localWriteCompleted localOkObserved commandFailure')
    keys(result['reception'], 'reason publishedEntries dispatchedReads completedReads')
    require(result['reason'] == 'completed' and result['failure'] is None
            and result['send']['commandFailure'] is None
            and all(result[k] is True for k in ('matchingPongObserved', 'exactContentValidated',
                                                 'roundTripSucceeded'))
            and all(result['send'][k] is True for k in ('localOkObserved', 'deviceAcceptanceConfirmed')),
            'Unconfirmed Ping')
    scope = dict(state='succeeded', failures=[])
    host = dict(state='not_required', failures=[]) if ble or app_tcp else scope
    same(cleanup, dict(aggregate='succeeded', core=scope, hostSubscriptions=host), 'Ping cleanup')


def projections(data, markers, page, details, export, legacy=None, *, app_tcp=False):
    """Match all three bounded projections, including every historical failure."""
    for output in (page, details, export):
        scan(output, markers)
    same([r['runId'] for r in export['runs']], [r[0] for r in ordered(data)], 'Export IDs')
    require(page['nextCursor'] is None, 'Incomplete History')
    for row, item, detail, record in zip(ordered(data), page['items'], details, export['runs'], strict=True):
        rid, op, version, profile, config, start, end, status, result, cleanup, at, reason, fmt = row
        require(status == 'settled' and at is None and reason is None and fmt == 1
                and any(p[0] == profile and p[3] == op for p in data['stored_profiles']),
                'Run attribution or settlement')
        scan([*row[:3], *row[4:]], markers, 'snapshot')
        config, result, cleanup = map(json.loads, (config, result, cleanup))
        same(record, dict(runId=rid, operation=op, appVersion=version, diagnosticSummaryFormatVersion=1,
                          configuration=config, result=result, cleanup=cleanup, preparedAt=stamp(start),
                          logicalEndedAt=stamp(end), recordState=status, recoveredAt=None,
                          recoveryReason=None), 'Export facts')
        if legacy and rid in legacy:
            same([item, detail], legacy[rid], 'Legacy History changed')
            continue
        require(op == 'ping' and config['operation'] == result['operation'] == op, 'Expected Ping')
        ping_shape(config, result, cleanup, legacy is None, app_tcp=app_tcp)
        result.pop('operation')
        config.pop('operation')
        for scope in ('core', 'hostSubscriptions'):
            cleanup[scope]['failureCount'] = 0
        summary = {k: v for k, v in record.items() if k != 'configuration'}
        same(item, {**summary, 'result': result, 'cleanup': cleanup}, 'History list facts')
        same(detail['run'], {**item, 'configuration': config}, 'History detail facts')


def maintenance(value):
    same(value, dict(latest=dict(state='completed', deletedCount=0, historyLimit=1000,
                                 deferredCount=0, error=None),
                     unacknowledgedFailure=None, unacknowledgedFailureCount=0),
         'Unexpected maintenance effects')


def success_envelope(value, command, action):
    maintenance(value['maintenance'])
    return dict(schemaVersion=1, command=command, action=action, operationSucceeded=True,
                reason='completed', exitCode=0, failure=None, maintenance=value['maintenance'],
                storageClose=dict(state='closed', error=None), hostCleanup='succeeded',
                additionalFailures=[])


def history_envelope(value, action):
    expected = success_envelope(value, 'history', action)
    if action == 'export':
        expected.update(event='metadata', nextCursor=None)
    elif action == 'list':
        expected.update(committed=None, nextCursor=None, items=value['items'])
    else:
        expected.update(committed=None, run=value['run'])
    same(value, expected, 'Unexpected History envelope')


def ping_output(value):
    maintenance(value['maintenance'])
    recording = value['recording']
    require(set(recording) == {'runId', 'registration', 'logical', 'cleanup', 'coordinationFailure',
                               'fullySuccessful', 'saves'}
            and recording['fullySuccessful'] is True and recording['coordinationFailure'] is None
            and recording['saves'], 'Incomplete recording')
    for phase in ('registration', 'logical', 'cleanup'):
        save = recording[phase]
        same(save, dict(phase=phase, state='committed', error=None, finalCleanup=phase == 'cleanup'),
             'Missing recording commit')
        require(save in recording['saves'], 'Missing save receipt')
    for save in recording['saves']:
        require(save['phase'] in ('registration', 'logical', 'cleanup')
                and set(save) == {'phase', 'state', 'error', 'finalCleanup'}
                and save['state'] == 'committed' and save['error'] is None, 'Failed save')
    same(value, dict(schemaVersion=1, command='datagram', operation='ping', reason='completed',
                     exitCode=0, failure=None, result=value['result'], cleanup=value['cleanup'],
                     recording=recording, maintenance=value['maintenance'],
                     storageClose=dict(state='closed', error=None),
                     signalCleanup=dict(state='succeeded', error=None), additionalFailures=[]),
         'Ping did not close cleanly')
