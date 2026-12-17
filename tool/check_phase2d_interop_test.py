"""Mutation tests for the product matrix. No historical database is edited."""
import base64
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import interop_checks as check
from candidate_common import digest, product_inputs
from check_phase2d_interop import Matrix, verify_compatibility
from check_schema_compatibility import build_identity, build_products, database_files
from schema1_samples import HARNESS, LEGACY_HARNESS


class InteropTest(unittest.TestCase):
    def test_compatibility_binds_product_inputs_and_executable(self):
        with TemporaryDirectory() as temp:
            cli = Path(temp) / 'bin/meshctl'
            cli.parent.mkdir()
            library = Path(temp) / 'lib/libsqlite3.dylib'
            library.parent.mkdir()
            library.write_bytes(b'validated SQLite')
            serial = library.with_name('liblibserialport_plus.dylib')
            serial.write_bytes(b'validated serial')
            cli.write_bytes(b'validated executable')
            report = dict(status='PASS', baselineCommit=check.PRODUCERS['dev2'][0],
                          newUserVersion=2, productCompilationInputHashes=product_inputs(),
                          productCliSha256=digest(cli))
            with self.assertRaisesRegex(ValueError, 'build evidence'):
                verify_compatibility(report | dict(productBuild=None), cli)
            report['productBuild'] = build_identity(report['productCompilationInputHashes'], cli)
            verify_compatibility(report, cli)
            for path in (library, serial):
                with self.subTest(library=path.name):
                    original = path.read_bytes()
                    path.write_bytes(b'replacement')
                    with self.assertRaisesRegex(ValueError, 'build evidence'):
                        verify_compatibility(report, cli)
                    path.unlink()
                    with self.assertRaisesRegex(ValueError, 'build evidence'):
                        verify_compatibility(report, cli)
                    path.write_bytes(original)
            verify_compatibility(report, cli)
            stale = report['productCompilationInputHashes'] | {'pubspec.lock': '0' * 64}
            with patch('check_phase2d_interop.product_inputs', return_value=stale):
                with self.assertRaisesRegex(ValueError, 'build evidence'):
                    verify_compatibility(report | dict(productCompilationInputHashes=stale), cli)
            with self.assertRaisesRegex(ValueError, 'Product inputs'):
                verify_compatibility(report | dict(productCompilationInputHashes=stale), cli)
            with self.assertRaisesRegex(ValueError, 'CLI digest'):
                verify_compatibility({k: v for k, v in report.items() if k != 'productCliSha256'}, cli)
            cli.write_bytes(b'replacement executable')
            with self.assertRaisesRegex(ValueError, 'build evidence'):
                verify_compatibility(report | dict(productCliSha256=digest(cli)), cli)
            with self.assertRaises(ValueError):
                verify_compatibility(report, cli)

    def test_build_rejects_reused_outputs_and_changing_inputs(self):
        with TemporaryDirectory() as temp, patch('check_schema_compatibility.subprocess.run') as run:
            root = Path(temp)
            with patch('check_schema_compatibility.product_inputs', side_effect=[{}, {'a': 'changed'}]):
                with self.assertRaisesRegex(ValueError, 'changed during compilation'):
                    build_products(root, 'dart', {})
            run.assert_called_once()
            (root / 'cli').mkdir()
            with self.assertRaisesRegex(ValueError, 'new directory'):
                build_products(root, 'dart', {})
            run.assert_called_once()

    def test_saved_tcp_port_requires_context_in_logs_and_history(self):
        matrix = Matrix(SimpleNamespace(evidence_root=Path('fixture')))
        saved = ('fixture-id', check.NAME, 'tcp', None, check.HOST, 53117, None)
        data = dict(stored_connections=[saved], stored_profiles=[], stored_settings=[],
                    stored_drafts=[], stored_runs=[('run', None, None, 'preset', None, 1)])
        matrix.privacy(data)
        facts = matrix.widget['fixture']
        self.assertRegex('saved port 53117', facts['savedPortPattern'])
        for value in ('Connecting to saved port 53117', 'TCP port: 53117', 'savedPort=53117',
                      '{"savedPort":53117}', '{"tcp_port":53117}', '{"saved_port":"53117"}',
                      'Port is 53117', json.dumps(dict(detail='tcp_port: 53117'))):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private marker') as caught:
                    check.scan_log(value, matrix.markers)
                self.assertNotIn('53117', str(caught.exception))
        for safe in ('elapsed 53117 ms', '2026-12-13T10:00:00.53117Z', 'port 5311',
                     'port 531170', 'transport: 53117', 'run-53117', '{"savedPortCount":53117}',
                     '{"durationMs":"53117"}'):
            check.scan_log(safe, matrix.markers)

    def test_decoded_port_fields_are_private_without_text_markers(self):
        for field in ('savedPort', 'tcp_port', 'saved_port', 'tcpPort'):
            for value in (53117, '53117'):
                with self.subTest(field=field, value=value):
                    with self.assertRaisesRegex(ValueError, 'Private field') as caught:
                        check.scan({'detail': {field: value}}, [])
                    self.assertNotIn(field, str(caught.exception))
                    self.assertNotIn('53117', str(caught.exception))

    def test_persisted_messages_reject_interpolated_private_arrays(self):
        data = dict(stored_profiles=[], stored_settings=[], stored_drafts=[], stored_runs=[])
        for message in ('received [0, 60, 62, 255]', 'reply [170,190,145,220,79,85] done',
                        'result ' + json.dumps(dict(text='data [0,249,227,168,183,193,254]'))):
            with self.subTest(message=message):
                data['stored_runs'] = [(json.dumps(dict(detail=message)),)]
                with self.assertRaisesRegex(ValueError, 'Raw content at stored_runs') as caught:
                    check.scan_business(data, check.PRIVATE_HEX, ble=False)
                self.assertNotIn(message, str(caught.exception))
        data['stored_runs'] = [('received [0, 60, 62] and [255]',)]
        check.scan_business(data, check.PRIVATE_HEX, ble=False)

    def test_ble_connection_fields_are_private_in_json_and_dart_maps(self):
        for field in ('peripheral', 'dispatchToken', 'dispatch_token', 'DISPATCH_TOKEN',
                      'selectionToken', 'rowPosition', 'commandPathEvidence', 'localTestId',
                      'peerTestId', 'selection_token', 'row_position', 'command_path_evidence',
                      'local_test_id', 'peer_test_id'):
            for value in (json.dumps({field: 314}), f'{{{field}: 314}}'):
                with self.subTest(field=field, value=value):
                    with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                        check.scan_log('loading\n[flutter] ' + value, [])
                    self.assertNotIn(field, str(caught.exception))
                    self.assertNotIn('314', str(caught.exception))
        for safe in ('{peripheralCount: 1, dispatchTokenCount: 0}',
                     '{selectionTokenCount: 0, rowPositionCount: 1}',
                     '{"peripheralCount":1,"dispatchTokenCount":0}',
                     'No peripheral selected, dispatchToken unavailable'):
            check.scan_log(safe, [])

    def test_ble_scan_identifiers_are_private_in_maps_logs_and_display_labels(self):
        for field in ('scanNumber', 'scan_number', 'discoveryGeneration', 'discovery_generation'):
            for value in (json.dumps({field: 42}), f'{{{field}: 42}}', f'{field}=42'):
                with self.subTest(value=value):
                    with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                        check.scan_log('loading\n[flutter] ' + value, [])
                    self.assertNotIn(field, str(caught.exception))
                    self.assertNotIn('42', str(caught.exception))
            check.scan_log(json.dumps({field + 'Count': 42}), [])
        for label in ('Scan number: 42', 'Discovery generation 17', 'Device · Scan 42'):
            with self.assertRaisesRegex(ValueError, 'Private field'):
                check.scan_log(label, [])
        for safe in ('Scan 42 devices', 'Scan number: unavailable', 'Discovery generation count: 17'):
            check.scan_log(safe, [])

    def test_ble_discovery_row_and_signal_are_private_independently(self):
        for scan in (check.scan, check.scan_log):
            for label in ('(device 2) · -27 dBm', '(device 2)', '-27 dBm', '+3 dBm', '· 0 dBm'):
                with self.subTest(scan=scan.__name__, label=label):
                    with self.assertRaisesRegex(ValueError, 'Private field') as caught:
                        scan('worker: ' + label, [])
                    self.assertNotIn(label, str(caught.exception))
            for safe in ('Scan 2 devices', '(device unavailable)', '-27 ms', 'TX power: 20 dBm'):
                scan(safe, [])

    def test_protocol_test_ids_are_private_in_maps_and_plain_text(self):
        for field in ('senderTestId', 'targetTestId', 'sender_test_id', 'TARGET_TEST_ID'):
            for value in (json.dumps({field: 314}), f'{{{field}: 314}}',
                          f'worker: {field}=0x9b5938af', f'{field}: 314'):
                with self.subTest(field=field, value=value):
                    with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                        check.scan_log('loading\n' + value, check.PRIVATE_HEX)
                    for private in (field, '314', '0x9b5938af'):
                        self.assertNotIn(private, str(caught.exception))
            check.scan_log(f'{field}Count=314', [])
            check.scan_log(json.dumps({field + 'Count': 314}), [])

    def test_display_labels_are_private_only_with_numeric_values(self):
        for value in ('Row 1 · RSSI -45', 'Sender test ID: 123', 'Target Test ID 0xFE',
                      'Dispatch token = 314', 'worker: peripheral ID 42', 'Scan generation 7'):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2'):
                    check.scan_log('loading\n' + value, [])
        for safe in ('Row 1 · RSSI unknown', 'Sender test ID count: 123', 'RSSI samples: 45',
                     'Dispatch token: unavailable', 'Run ID: 42', 'Saved profile ID: 314'):
            check.scan_log(safe, [])

    def test_historical_listen_payload_is_private(self):
        for value in ('001180ff', '[0,17,128,255]', 'ABGA/w==', 'ABGA_w'):
            with self.subTest(value=value), self.assertRaises(ValueError):
                check.scan_log('worker: ' + value, check.PRIVATE_HEX)

    def test_ordinary_chat_and_spaced_hex_frames(self):
        chat = b'PRIVATE_CHAT'
        frame = bytes.fromhex('3E 17 00 11 00 00 00 00 00 00 00 00 00 00') + chat
        for value in (chat.hex(), str(list(chat)), base64.b64encode(chat).decode(),
                      frame.hex(' '), base64.b64encode(frame).decode(),
                      '3C 0D 00 3E 03 01 A7 34 12 00 11 13 3C 3E 80 FF',
                      '00 f9 E3 a8 b7 c1 fe', 'BE\t91\nDC  4F'):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'diagnostics line 2') as caught:
                    check.scan_log('loading\nframe: ' + value, check.PRIVATE_HEX)
                self.assertNotIn(value, str(caught.exception))
                with self.assertRaises(ValueError):
                    check.scan({'detail': value}, check.PRIVATE_HEX)
        for safe in ('00 f9 e3 a8 b7 c1 ff', '1BE 91 DC 4F', 'BE 91 DC 4F0'):
            check.scan_log(safe, check.PRIVATE_HEX)

    def test_ble_selection_token_in_messages(self):
        token = 'AbCdEfGhIjKlMnOpQrStUvWx.1'
        for scan in (check.scan, check.scan_log):
            for value in (f'selectionId: {token}', 'Selection ID = "_-CdEfGhIjKlMnOpQrStUvWx.z1"',
                          f'selection_token={token}'):
                with self.subTest(scan=scan.__name__, value=value):
                    with self.assertRaisesRegex(ValueError, 'Private field') as caught:
                        scan('worker: ' + value, [])
                    self.assertNotIn(token, str(caught.exception))
            for safe in (f'Run ID: {token}', 'selectionId: unavailable', 'Selection ID count: 2'):
                scan(safe, [])

    def test_hex_test_ids_require_a_test_id_label(self):
        for value in ('Local test ID: 9b5938af', 'Peer test ID: d78f3b2e',
                      'senderTestId=9B5938AF', 'target_test_id D78F3B2E'):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'Private field'):
                check.scan_log('worker: ' + value, [])
        for safe in ('Run ID: 9b5938af', 'Peer test ID count: d78f3b2e',
                     'Local test ID: unavailable', 'targetTestId: d78f3b2e1'):
            check.scan_log(safe, [])

    def test_hex_nonce_requires_a_nonce_label(self):
        nonce = 'b64ce1a53a9ca4f108665fc69f3df2c0'
        for value in (f'worker: runNonce: {nonce}', f'Run nonce = {nonce.upper()}',
                      json.dumps(dict(detail=f'run_nonce: {nonce}'))):
            with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                check.scan_log('loading\n' + value, check.PRIVATE_HEX)
            self.assertNotIn(nonce, str(caught.exception).lower())
        for safe in (f'Run ID: {nonce}', 'Run nonce length: 16', 'runNonce: unavailable'):
            check.scan_log(safe, check.PRIVATE_HEX)

    def test_truncated_frames_require_a_complete_private_sequence(self):
        for raw in check.PRIVATE_BYTES:
            frame = 'worker: frame [170, ' + ', '.join(map(str, raw))
            for suffix in (', ...]', '…', '', '\nnext event'):
                with self.assertRaisesRegex(ValueError, 'Raw content at diagnostics line 2') as caught:
                    check.scan_log('loading\n' + frame + suffix, [])
                self.assertNotIn(frame, str(caught.exception))
                with self.assertRaisesRegex(ValueError, 'Raw content'):
                    check.scan({'detail': frame + suffix}, [])
            check.scan_log(frame.rsplit(',', 1)[0] + ', ...]', [])
            check.scan_log(frame + '0, ...]', [])

    def test_nonce_lists_and_ble_dispatch_addresses_are_private(self):
        nonce = list(range(16))
        for value in (f'runNonce: {nonce}', f'Run nonce = {nonce}', 'run_nonce: ' + json.dumps(nonce, indent=2),
                      json.dumps(dict(message=f'worker: runNonce: {nonce}')),
                      '{fenceDispatchAddress: 83217391}', '{"fence_dispatch_address":83217391}',
                      'fenceDispatchAddress=83217391', 'Fence dispatch address: 0x4F5CAAF'):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                    check.scan_log('loading\n' + value, check.PRIVATE_HEX)
                self.assertNotIn(str(nonce), str(caught.exception))
                self.assertNotIn('83217391', str(caught.exception))
        for safe in (f'indices: {nonce}', 'Run nonce length: 16', 'runNonce: unavailable',
                     'Fence dispatch address: unknown', 'fenceDispatchAddressCount=1'):
            check.scan_log(safe, check.PRIVATE_HEX)

    def test_plain_numeric_diagnostics_are_redacted(self):
        for value in ('RSSI: -27', 'dispatchToken=314', 'worker: peripheralId=42',
                      'scan_generation = 123', 'selectionToken: 0xFE',
                      json.dumps(dict(message='worker: rowPosition=42'))):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line 2') as caught:
                    check.scan_log('loading\n[flutter] ' + value, [])
                for private in ('RSSI', '-27', '314', '42', '0xFE'):
                    self.assertNotIn(private, str(caught.exception))
        for safe in ('token: unavailable', 'RSSI: unknown', 'dispatchTokenCount=314',
                     'peripheralIdCount: 42', 'elapsed: 27 ms', 'worker: 42'):
            check.scan_log(safe, [])

    def test_truncated_json_checks_quoted_keys_only_in_field_positions(self):
        for value in ('{"commandPathEvidence":"private", ...',
                      '{"ok":true,\n "command_path_evidence" :',
                      r'{"details": {"command\u0050athEvidence": "private"',
                      json.dumps(dict(message='{"commandPathEvidence":"private", ...'))):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line') as caught:
                    check.scan_log('loading\n[flutter] ' + value, [])
                self.assertNotIn('private', str(caught.exception))
                self.assertNotIn('command', str(caught.exception))
        for safe in ('{"message":"commandPathEvidence", ...', '{"commandPathEvidenceCount":2, ...',
                     'worker "commandPathEvidence": unavailable', '{"message":"ok"}, "host": offline'):
            check.scan_log(safe, [])

    def test_dart_map_fields_are_checked_only_in_field_positions(self):
        prefix = '00:00 +0: loading\n[flutter] 00:01 +1: '
        for value in ('{rssi: -27, token: 314}', '{ok: true, token: 314}',
                      '{metrics: {scan_generation: 314}}', '{ok: true,\nRSSI: -27}',
                      json.dumps(dict(message='details {rawFrame: 314}'))):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private field at diagnostics line') as caught:
                    check.scan_log(prefix + value, [])
                for private in ('rssi', 'token', '314', '-27', 'rawFrame'):
                    self.assertNotIn(private, str(caught.exception))
        for safe in ('Check RSSI, token: unavailable', 'port: offline',
                     '{rssiCount: 2, tokenCount: 0, ports: 0}', '{status: ok}, host: unavailable',
                     json.dumps(dict(message='status, token: unavailable'))):
            check.scan_log(prefix + safe, [])

    def test_base64_frames_are_checked_at_every_byte_alignment(self):
        with self.assertRaisesRegex(ValueError, 'Private marker'):
            check.scan_log('detail qgA8Pv9V', check.PRIVATE_HEX)
        for marker in check.PRIVATE_HEX:
            raw = bytes.fromhex(marker)
            for size in (1, 2, 3):
                for tail in (b'', b'U', b'UV'):
                    frame = b'\xff' * size + raw + tail
                    for encode in (base64.b64encode, base64.urlsafe_b64encode):
                        padded = encode(frame).decode('ascii')
                        for token in (padded, padded.rstrip('=')):
                            with self.assertRaisesRegex(ValueError, 'Private marker') as caught:
                                check.scan_log('detail ' + token, check.PRIVATE_HEX)
                            self.assertNotIn(token, str(caught.exception))
                            with self.assertRaisesRegex(ValueError, 'Private marker'):
                                check.scan({'detail': 'frame=' + token}, [])
            near = b'\xaa' + raw[:-1] + bytes([raw[-1] ^ 1]) + b'U'
            check.scan_log('detail ' + base64.b64encode(near).decode('ascii'), [])

    def test_base64_private_bytes_are_rejected_in_logs_and_projections(self):
        for value in ('ADw+/w==', 'ADw-_w', 'APnjqLfB/g==', 'APnjqLfB_g',
                      'vpHcTw==', 'vpHcTw', 'ABETPD6A/w==', 'ABETPD6A_w'):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'Private marker at diagnostics line 2') as caught:
                    check.scan_log('loading\n[flutter] detail ' + value, [])
                self.assertNotIn(value, str(caught.exception))
                with self.assertRaisesRegex(ValueError, 'Private marker'):
                    check.scan({'detail': value}, [])
        check.scan_log('detail VPHCTW==', [])

    def test_expanded_logs_scan_embedded_values_without_echoing_them(self):
        prefix = '00:00 +0: loading\n[flutter] 00:01 +1: {"ok":true} '
        check.scan_log(prefix + '[1, 2] done', check.PRIVATE_HEX)
        for value in ('{"rssi":-27}', '[0,249,227,168,183,193,254]',
                      json.dumps('{"nested":[190,145,220,79]}'), *check.PRIVATE_HEX):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'line 2') as caught:
                    check.scan_log(prefix + value + ' done', check.PRIVATE_HEX)
                self.assertNotIn(value, str(caught.exception))

    def test_log_fragments_span_lines_and_report_their_start(self):
        prefix = '00:00 +0: loading\n[flutter] {"ok":true}\n00:01 +1: '
        for value in (dict(rssi=-27), [0, 60, 62, 255], dict(data=[170, 190, 145, 220, 79, 85])):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'diagnostics line 3') as caught:
                    check.scan_log(prefix + json.dumps(value, indent=2) + ' done', check.PRIVATE_HEX)
                self.assertNotIn('rssi', str(caught.exception))
                self.assertNotIn('255', str(caught.exception))
        check.scan_log(prefix + '[0,\n60, 62]\n[255]', check.PRIVATE_HEX)

    def test_log_messages_scan_interpolated_json_recursively(self):
        prefix = '00:00 +0: loading\n[flutter] 00:01 +1: '
        raw = '[0, 60, 62, 255]'
        message = 'PONG content: ' + raw
        for value in (dict(message=message),
                      dict(events=[dict(message='reply ' + json.dumps(dict(text=message)) + ' done')]),
                      dict(message='[debug] [1, 2] frame [170, 190, 145, 220, 79, 85] end'),
                      dict(message='metrics {"rssi":-27} done')):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, 'diagnostics line 2') as caught:
                    check.scan_log(prefix + json.dumps(value), check.PRIVATE_HEX)
                self.assertNotIn(raw, str(caught.exception))
                self.assertNotIn('message', str(caught.exception))
        clean = dict(message='[debug] PONG content: [0, 60, 62] [255] done')
        check.scan_log(prefix + json.dumps(clean), check.PRIVATE_HEX)

    def test_expanded_logs_reject_private_sequences_inside_frames(self):
        prefix = '00:00 +0: loading\n[flutter] 00:01 +1: '
        for index, marker in enumerate(check.PRIVATE_HEX):
            raw = list(bytes.fromhex(marker))
            frame = [170, *raw, 85]
            with self.subTest(index=index):
                line = prefix + json.dumps({'nested': frame}) + ' done'
                with self.assertRaisesRegex(ValueError, 'Raw content at diagnostics line 2') as caught:
                    check.scan_log(line, check.PRIVATE_HEX)
                self.assertNotIn(str(raw)[1:-1], str(caught.exception))
                check.scan_log(prefix + json.dumps([170, *raw[:-1], 85]), check.PRIVATE_HEX)
                check.scan_log(prefix + json.dumps([*raw[:2], 42, *raw[2:]]), check.PRIVATE_HEX)
                check.scan_log(prefix + json.dumps([raw[:2], raw[2:]]), check.PRIVATE_HEX)

    @staticmethod
    def ble_log(mode):
        return ('00:00 +0: loading /app/test/ble/ble_recorded_process_test.dart\n'
                f'00:00 +0: {mode}\n00:03 +1: All tests passed!\n')

    def test_ble_log_requires_the_completed_scenario(self):
        mode = 'saved-ble-check'
        log = self.ble_log(mode)
        check.scan_ble_log(log, [], mode)
        for invalid in ('', log.split('00:03')[0], self.ble_log('saved-ble-ping'),
                        log.replace('ble_recorded_process', 'other'), log + log,
                        log.replace('All tests passed!', 'Some tests failed.')):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, 'BLE log'):
                check.scan_ble_log(invalid, [], mode)
        with self.assertRaisesRegex(ValueError, 'Private marker'):
            check.scan_ble_log(log.replace('00:03', 'private-value\n00:03'), ['private-value'], mode)

    def test_zero_run_ble_business_rows_are_scanned(self):
        saved = 'saved-id'
        clean = dict(stored_connections=[(saved, 'SAVED_PROCESS_NAME 设备', 'ble', None, None, None,
                                          '  SAVED_PROCESS_HINT 🛰️  ')],
                     stored_selection=[(1, saved)], stored_profiles=[], stored_settings=[],
                     stored_runs=[], stored_drafts=[])
        leak = clean | dict(stored_drafts=[('DISCOVERY_ONLY_FIXTURE',)])
        with TemporaryDirectory() as temp:
            root = Path(temp)
            fixtures = []
            for index, (suffix, fact, runs) in enumerate([('denied', 'checkRefused', []),
                                                         ('check', 'checkReleased', [0])]):
                mode = 'saved-ble-' + suffix
                (root / (mode + '.log')).write_text(self.ble_log(mode))
                receipt = dict(scenario=mode, fixturePid=index, released=True, exited=True,
                               ports=0, pending=0, nativeConnectionAttempts=len(runs),
                               registeredRunsAtCreate=runs, runs={}, presetIds={},
                               savedIdSha256=sha256(saved.encode()).hexdigest())
                fixtures.append((root, receipt | {fact: True}))
                matrix = Matrix(SimpleNamespace(evidence_root=root, ble_evidence=root, dart='dart'))
                verified = dict(passed=True, runs={}, storageClosed=True, savedVerified=True)
                with (self.subTest(mode=mode),
                      patch('check_phase2d_interop.closed_fixture', side_effect=fixtures),
                      patch.object(check, 'state', side_effect=[clean, clean] * index + [leak]),
                      patch.object(matrix, 'run', return_value=(json.dumps(verified), ''))):
                    with self.assertRaisesRegex(ValueError, 'Private marker at stored_drafts'):
                        matrix.ble()
                    self.assertFalse(matrix.widget)

    def test_legacy_sources_match_pinned_tree_before_resolution(self):
        # Keep unit tests independent of Git history in shallow checkouts.
        production = ('apps/meshctl/bin/meshctl.dart', 'packages/meshchan_core/lib/core.dart',
                      'packages/meshcore_link/lib/link.dart')

        def extract(root, name):
            self.assertEqual(name, 'dev2')
            for path in (*production, *HARNESS, 'pubspec.yaml', 'pubspec.lock',
                         'analysis_options.yaml', 'apps/meshctl/pubspec.yaml',
                         'packages/meshchan_core/pubspec.yaml', 'packages/meshcore_link/pubspec.yaml'):
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                (root / path).write_text('original')
            return LEGACY_HARNESS

        with TemporaryDirectory() as temp, patch('check_phase2d_interop.extract_source', extract):
            root = Path(temp)
            archive = root / 'supplied'
            extract(archive, 'dev2')
            producer = dict(commit=check.PRODUCERS['dev2'][0], harnessCommit=LEGACY_HARNESS,
                            lockfile=digest(archive / 'pubspec.lock'),
                            harness={p: digest(archive / p) for p in HARNESS})
            for index, changed in enumerate((*production, None)):
                with self.subTest(path=changed):
                    evidence = root / str(index)
                    matrix = Matrix(SimpleNamespace(evidence_root=evidence, dart='dart'))
                    with patch.object(matrix, 'run') as run:
                        if changed:
                            (archive / changed).write_text('edited')
                            with self.assertRaisesRegex(ValueError, 'Legacy product sources'):
                                matrix.prepare_legacy_cli(archive, producer)
                            run.assert_not_called()
                            (archive / changed).write_text('original')
                        else:
                            cli = matrix.prepare_legacy_cli(archive, producer)
                            self.assertEqual(cli, evidence / 'dev2-source/apps/meshctl')
                            self.assertEqual(run.call_args.args[2], cli.parents[1])

    def test_ble_content_and_route_are_rejected_in_nested_arrays_and_json(self):
        for raw in ([0, 249, 227, 168, 183, 193, 254], [190, 145, 220, 79]):
            for value in (raw, json.dumps(raw), json.dumps({'nested': [raw]})):
                with self.subTest(encoding=type(value).__name__):
                    with self.assertRaisesRegex(ValueError, 'Raw content') as caught:
                        check.scan({'unknown': [value]}, [])
                    self.assertNotIn(str(raw), str(caught.exception))
            check.scan({'unknown': [raw[:-1]]}, [])

    def test_endpoint_ids_are_private_outside_local_preset_endpoints(self):
        ids = dict(localTestId=123, peerTestId=456)
        parameters = dict(operation='ping', endpoints=ids)
        row = ['id', 'preset', None, 'ping', json.dumps(parameters), 0]
        data = dict(stored_drafts=[], stored_settings=[], stored_runs=[], stored_profiles=[row])
        check.scan_business(data, [], ble=False)
        with self.assertRaisesRegex(ValueError, 'Private field'):
            check.scan_business(data | dict(stored_runs=[(row[4],)]), [], ble=False)
        row[4] = json.dumps(parameters | dict(other=ids))
        with self.assertRaisesRegex(ValueError, 'Private field'):
            check.scan_business(data, [], ble=False)
        for invalid in (ids | dict(selectionToken='random.1'), ids | dict(localTestId=True),
                        ids | dict(peerTestId=123), ids | dict(peerTestId=2**32)):
            row[4] = json.dumps(parameters | dict(endpoints=invalid))
            with self.assertRaisesRegex(ValueError, 'Invalid local preset endpoints'):
                check.scan_business(data, [], ble=False)

    def test_historical_route_is_private_outside_local_preset(self):
        for value in ('worker: {pathHex: A7}', 'Route path: a7', 'Path: [167]',
                      'route=0xA7', 'Path hex: A7', '{"path":"A7"}'):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'Private field'):
                check.scan_log(value, [])
        for value in ({'pathHex': 'A7'}, {'path_hex': 'a7'}, {'path': [167]}, {'path': 'A7'}):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'Private field'):
                check.scan(value, [])
        for safe in ('Run ID: a7b52da7', 'Run ID: A7', 'Route path bytes: 1', 'Path: A70'):
            check.scan_log(safe, [])
        check.scan(dict(route=dict(routeDescriptor=1, pathByteCount=1)), [])
        preset = dict(operation='send', route=dict(routeDescriptor=1, path=[167]))
        row = ['id', 'preset', None, 'send', json.dumps(preset), 0]
        check.scan_business(dict(stored_drafts=[], stored_settings=[], stored_runs=[],
                                 stored_profiles=[row]), [], ble=False)

    def test_empty_selection_widgets_reject_historical_text(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            matrix = Matrix(SimpleNamespace(evidence_root=root, flutter='flutter'))
            for name in ('dev2', 'pr79'):
                matrix.widget[str(root / name)] = dict(history=[], forbidden=[check.NAME, check.HOST])
            with (patch.object(check, 'state', return_value=dict(stored_profiles=[])),
                  patch.object(matrix, 'run', return_value=('+2: All tests passed!', ''))):
                matrix.widgets()
            for facts in json.loads((root / 'widget.json').read_text()).values():
                for marker in ('PRIVATE_CHAT', 'synthetic-1b8'):
                    with self.subTest(marker=marker), self.assertRaisesRegex(ValueError, 'Private marker'):
                        check.scan_log('detail: ' + marker, facts['forbidden'])

    def test_ble_route_is_local_to_preset_parameters(self):
        route = dict(routeDescriptor=66, path=[190, 145, 220, 79])
        parameters = dict(operation='ping', route=route)
        row = ['id', 'preset', None, 'ping', json.dumps(parameters), 0]
        data = dict(stored_drafts=[], stored_settings=[], stored_runs=[], stored_profiles=[row])
        check.scan_business(data, [], ble=True)
        for leaked in (dict(route=route), dict(other=route['path'])):
            with self.assertRaisesRegex(ValueError, 'Raw content'):
                check.scan_business(data | dict(stored_runs=[(json.dumps(leaked),)]), [], ble=True)
        row[4] = json.dumps(parameters | dict(other=route['path']))
        with self.assertRaisesRegex(ValueError, 'Raw content'):
            check.scan_business(data, [], ble=True)
        row[4] = json.dumps(parameters | dict(route=dict(routeDescriptor=66, path=[])))
        with self.assertRaisesRegex(ValueError, 'preset route'):
            check.scan_business(data, [], ble=True)

    def test_draft_rejects_private_fields_in_success_envelope(self):
        data = dict(stored_drafts=[('draft', 'title', 'body', 0, 1, 1)])
        item = dict(id='draft', title='title', bodyUtf8ByteLength=4, revision=1,
                    createdAt=check.stamp(0), updatedAt=check.stamp(1))
        maintenance = dict(latest=dict(state='completed', deletedCount=0, historyLimit=1000,
                                       deferredCount=0, error=None),
                           unacknowledgedFailure=None, unacknowledgedFailureCount=0)
        value = dict(schemaVersion=1, command='draft', action='list', operationSucceeded=True,
                     committed=None, reason='completed', exitCode=0, failure=None, items=[item],
                     nextCursor=None, maintenance=maintenance, hostCleanup='succeeded',
                     storageClose=dict(state='closed', error=None), additionalFailures=[])
        check.draft(value, data)
        for extra in [dict(savedConnectionId='private'), dict(host='private'),
                      dict(maintenance=maintenance | dict(pointer='private'))]:
            with self.subTest(field=next(iter(extra))):
                with self.assertRaises(ValueError) as caught:
                    check.draft(value | extra, data)
                self.assertNotIn('private', str(caught.exception))

    def test_missing_database_and_links(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            d = root / 'copy'
            d.mkdir()
            with self.assertRaises(ValueError):
                check.private_copy(d)
            source = root / 'source'
            source.write_bytes(b'fixture')
            path = d / check.DB
            path.symlink_to(source)
            with self.assertRaises(ValueError):
                check.private_copy(d)
            path.unlink()
            path.hardlink_to(source)
            with self.assertRaises(ValueError):
                check.private_copy(d)

    def test_wrong_producer_and_reused_copy(self):
        with TemporaryDirectory() as temp:
            d = Path(temp).resolve()
            path = d / check.DB
            path.write_bytes(b'closed')
            sample = dict(sqlite=database_files(d), producer=dict(commit=check.PRODUCERS['dev2'][0]))
            with self.assertRaisesRegex(ValueError, 'producer'):
                check.original(d, 'pr79', sample, {})
            path.write_bytes(b'upgraded')
            with self.assertRaisesRegex(ValueError, 'bytes'):
                check.original(d, 'dev2', sample, {})

    def test_sidecar_add_delete_rewrite(self):
        for suffix in ('-wal', '-shm', '-journal'):
            for old, new in [(None, 'a'), ('a', None), ('a', 'b')]:
                with self.subTest(suffix=suffix), self.assertRaises(ValueError):
                    check.unchanged_files({'': 'db', suffix: old}, {'': 'db', suffix: new})

    def test_rollback_residue_fails_before_retry(self):
        matrix = Matrix(SimpleNamespace(evidence_root=Path('.'), dart='dart'))
        baseline = dict(userVersion=1, schema=[], columns={}, rows={})
        for change in (dict(schema=['residue']), dict(userVersion=2), dict(rows={'extra': []})):
            with patch.object(matrix, 'run'), patch('check_phase2d_interop.snapshot',
                    return_value=baseline | change), self.assertRaisesRegex(ValueError, 'rollback'):
                matrix.rollback(baseline)

    def test_busy_reason_and_missing_quit(self):
        failure = dict(domain='storage', source='open', code='data_directory_busy',
                       cleanupUnconfirmed=False)
        value = dict(schemaVersion=1, command='draft', action='list', operationSucceeded=False,
                     committed=False, reason='business_failure', exitCode=69, failure=failure,
                     maintenance=None, storageClose=None, hostCleanup='succeeded', additionalFailures=[])
        error = 'Error: Business operation failed: ' + json.dumps(failure)
        check.refused(value, error, 69)
        failure['code'] = 'conflict'
        with self.assertRaises(ValueError):
            check.refused(value, error, 69)
        with self.assertRaises(ValueError):
            check.released(dict(event='release', canExit=True))

    def test_wrong_endpoint_or_extra_connection(self):
        for a, b in ((1, 0), (1, 1), (0, 2)):
            with self.assertRaises(ValueError):
                check.counts(dict(event='counts', a=a, b=b, ping=1, eof=1), 1)

    def test_pointer_saved_record_and_extra_run(self):
        before = dict(stored_connections=[['a']], stored_selection=[[1, 'a']], stored_runs=[])
        after = before | dict(stored_runs=[['run']])
        check.addition(before, after, 'stored_runs', 'run')
        for change in (dict(stored_connections=[['b']]), dict(stored_selection=[[1, None]]),
                       dict(stored_runs=[['run'], ['another']])):
            with self.assertRaises(ValueError):
                check.addition(before, after | change, 'stored_runs', 'run')

    def test_missing_export_and_wrong_profile(self):
        data = dict(stored_runs=[['run', 'ping', 'v', 'other', '{}', 0, 1, 'settled', '{}',
                                 '{}', None, None, 1]], stored_profiles=[['correct', '', None, 'ping']])
        for runs, reason in [([], 'Export IDs'), ([dict(runId='run')], 'attribution')]:
            with self.assertRaisesRegex(ValueError, reason):
                check.projections(data, [], dict(nextCursor=None, items=[{}]), [{}], dict(runs=runs))

    def test_history_cannot_substitute_another_preset_of_the_same_operation(self):
        data = dict(stored_profiles=[['first', 'old', None, 'ping'],
                                     ['second', 'new', None, 'ping']],
                    stored_selection=[(1, None)], stored_settings=[(1, 'second', 1000)],
                    stored_drafts=[], stored_runs=[('run', 'ping', 'v', 'first', '{}', 0)])
        receipt = dict(event='ready', savedId=None, phase='manual', drafts=[],
                       history=check.links(data), defaultProfileId='second', historyLimit=1000,
                       profiles=[dict(id=p[0], name=p[1], portHint=None)
                                 for p in data['stored_profiles']])
        check.ready(receipt, data, 'read')
        receipt['history'][0]['profileId'] = 'second'
        with self.assertRaisesRegex(ValueError, 'business data'):
            check.ready(receipt, data, 'read')

    def test_escaped_nested_keys_values_and_bytes_are_redacted(self):
        for value in [('row', 'secret'), r'{"items":[{"x":"secr\u0065t"}]}', {'SECRET': 1}, {'rssi': -79},
                      [{'another': [0, 60, 62, 255]}], {'connection_id': None}]:
            with self.assertRaises(ValueError) as caught:
                check.scan(value, ['secret'])
            self.assertNotIn('secret', str(caught.exception).lower())
        check.scan({'preparedAt': '2026-12-13T00:00:00.061392Z'}, [])


if __name__ == '__main__':
    unittest.main()
