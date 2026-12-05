"""Test the VM product harness with owned local fixtures."""
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import types
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    'meshchan_vm_host', Path(__file__).resolve().parents[1]
    / 'apps/meshchan_app/tool/macos_vm/host.py')
host = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(host)


class CollectionTest(unittest.TestCase):
    def test_passive_start_requires_an_explicit_accessibility_state(self):
        with patch.object(sys, 'path', [str(Path(host.__file__).parent), *sys.path]):
            from ble_recorded_scenario import passive_start_accessibility

        start = {'role': 'AXButton', 'title': 'Start and record'}
        for rows, expected in (
            ([], 'unverified'),
            ([start], 'unverified'),
            ([{**start, 'role': 'AXStaticText', 'enabled': False}], 'unverified'),
            ([{**start, 'enabled': False}], 'disabled'),
            ([{**start, 'enabled': True}], 'enabled'),
            ([{**start, 'enabled': False}, {**start, 'enabled': True}], 'enabled'),
        ):
            with self.subTest(rows=rows):
                self.assertEqual(passive_start_accessibility(rows), expected)

    def test_passive_ble_verification_requires_every_stage_and_exact_counts(self):
        observations = [
            {'verification': 'meshchan.ble.passive.2c2', 'stage': stage, 'passed': True,
             'state': 'uninitialized', 'authorization': 'unknown',
             'centralAllocations': 0, 'peripheralAllocations': 0}
            for stage in ('registered', 'offlineReady', 'beforeQuit')
        ]
        self.assertEqual(host.verify_passive_ble_reports([*observations, {'runtime': 'shutdown'}]),
                         observations)
        invalid = [
            observations[1:],
            list(reversed(observations)),
            [*observations, observations[-1]],
            [*observations[:2], {**observations[-1], 'centralAllocations': 1}],
            [*observations[:2], {**observations[-1], 'peripheralAllocations': False}],
            [*observations[:2], {**observations[-1], 'authorization': 'notDetermined'}],
            [*observations[:2], {**observations[-1], 'passed': False}],
        ]
        for reports in invalid:
            with self.subTest(reports=reports), self.assertRaises(ValueError):
                host.verify_passive_ble_reports(reports)

    def test_fixture_is_collected_only_after_explicit_os_exit(self):
        for state, error in [('live', ''), ('closed', ''), ('unknown', ''), ('closed', 'ps denied')]:
            with self.subTest(state=state, error=error), tempfile.TemporaryDirectory() as directory:
                class VM:
                    def remote(self, command, **kwargs):
                        if command.startswith('if /bin/ps'):
                            return types.SimpleNamespace(stdout=state + '\n', stderr=error)
                        with tarfile.open(fileobj=kwargs['stdout'], mode='w') as archive:
                            names = ['app.stdout']
                            if '--exclude=fixture' not in command:
                                names.append('fixture/meshchan.sqlite')
                            for name in names:
                                info = tarfile.TarInfo(name)
                                info.size = 5
                                archive.addfile(info, io.BytesIO(b'owned'))
                        return types.SimpleNamespace(stdout='')

                product = host.Product.__new__(host.Product)
                product.out = Path(directory)
                product.vm = VM()
                product.state = {'products': {'Release': {'pid': 123, 'root': '/owned'}}}
                product.collect('Release')
                self.assertTrue((product.out / 'Release/app.stdout').is_file())
                self.assertEqual((product.out / 'Release/fixture/meshchan.sqlite').exists(),
                                 state == 'closed' and not error)


class JobTest(unittest.TestCase):
    def test_job_waits_for_complete_reply_without_resubmitting(self):
        for code in (0, 9):
            with self.subTest(code=code), tempfile.TemporaryDirectory(prefix='vm job ') as directory:
                replies = Path(directory)/'replies'
                replies.mkdir()
                status = replies/'42.exit'
                status.touch()
                (replies/'42.stdout').write_text('job result\n')
                (replies/'42.stderr').write_text('job diagnostic\n')
                sent = []

                def remote(command, **kwargs):
                    if 'input' in kwargs:
                        sent.append(kwargs['input'])
                        return
                    retry = f"sleep() {{ printf '%s\\n' {code} > {host.q(str(status))}; }}\n"
                    return subprocess.run(['/bin/bash', '-c', retry+command], check=True, **kwargs)

                product = host.Product.__new__(host.Product)
                product.vm = types.SimpleNamespace(remote=remote, runpath=lambda _: directory)
                product.state = {'run': 'owned'}
                with patch.object(host.time, 'time_ns', return_value=42):
                    if code == 0:
                        self.assertEqual(product.job('owned command'), 'job result\n')
                    else:
                        with self.assertRaisesRegex(ValueError, 'Guest command failed: job diagnostic'):
                            product.job('owned command')
                self.assertEqual(status.read_text(), f'{code}\n')
                self.assertEqual(sent, ['set -euo pipefail\nowned command\n'])


if __name__ == '__main__':
    unittest.main()
