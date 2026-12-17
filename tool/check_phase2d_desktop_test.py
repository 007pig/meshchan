"""Mutation checks for closed desktop evidence, with synthetic inputs only."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from candidate_common import digest
import check_phase2d_desktop as desktop
import interop_checks as check
from schema1_samples import hashes


class DesktopTest(unittest.TestCase):
    def test_requires_matching_executable_and_complete_shutdown(self):
        shutdown = dict(runtime='meshchan.shutdown.1d3', quitPhase='ready',
                        resourcesReleased=True, workerExited=True, workerWasSpawned=True,
                        owner='released', error=None, maintenanceFailureCount=0,
                        pendingRequests=0, receivePorts=0)
        product = dict(executableSha256='release', shutdown=shutdown)
        desktop.closed(product, [shutdown], 'release')
        with self.assertRaises(ValueError):
            desktop.closed(product, [shutdown], 'engineering')
        with self.assertRaises(ValueError):
            desktop.closed(product, [], 'release')
        with self.assertRaises(ValueError):
            desktop.closed(dict(product, verifyPassiveBle=True), [shutdown], 'release', passive=True)
        for field in shutdown:
            truncated = shutdown.copy()
            del truncated[field]
            with self.subTest(field=field), self.assertRaises(ValueError):
                desktop.closed(dict(product, shutdown=truncated), [truncated], 'release')

    def test_deployment_rejects_replaced_aot_or_database(self):
        item = dict(pid=42, executable='release', aot='dart', database='closed')
        desktop.deployment({'mode': item}, 'mode', **item)
        for key in item:
            with self.subTest(key=key), self.assertRaises(ValueError):
                desktop.deployment({'mode': {**item, key: 'other'}}, 'mode', **item)

    def test_peer_requires_exact_order_eof_and_successful_exit(self):
        events = [json.dumps(dict(stage=s, accepted=a, eof=e)) for s, a, e in (
            ('ready', 0, 0), ('check', 1, 0), ('closed', 1, 1), ('ping', 2, 1),
            ('matched', 2, 1), ('closed', 2, 2), ('complete', 2, 2))] + ['0']
        desktop.peer(events)
        for invalid in [events[:-1], events[:-1] + ['1'], events[:2] + events[3:],
                        events[:4] + events[3:], events[:-2] + [
                            json.dumps(dict(stage='complete', accepted=3, eof=2)), '0']]:
            with self.assertRaises(ValueError):
                desktop.peer(invalid)

    def test_changed_original_and_rewritten_manifest(self):
        with TemporaryDirectory() as d:
            root = Path(d)
            source = root / 'original'
            manifest = root / 'manifest.json'
            source.write_bytes(b'old')
            manifest.write_text(json.dumps(dict(sha256=hashes(root))))
            pinned = digest(manifest)
            desktop.sources(root, pinned)
            source.write_bytes(b'new')
            with self.assertRaises(ValueError):
                desktop.sources(root, pinned)
            manifest.write_text(json.dumps(dict(sha256=hashes(root))))
            with self.assertRaises(ValueError):
                desktop.sources(root, pinned)

    def test_rejects_extra_recording_and_redacts_errors(self):
        marker = 'private-fixture-marker'
        with self.assertRaises(ValueError) as failure:
            check.addition({'stored_runs': []}, {'stored_runs': [(marker,), ('extra',)]},
                           'stored_runs', marker)
        self.assertNotIn(marker, str(failure.exception))
        markers = desktop.private_markers('saved-id', marker, '127.0.0.1', 12345)
        for value in (marker, 'port: 12345', '003c3eff', [0, 60, 62, 255], {'selectionToken': marker}):
            with self.assertRaises(ValueError) as failure:
                check.scan_log('error ' + json.dumps({'nested': json.dumps(value)}), markers)
            self.assertNotIn(marker, str(failure.exception))
