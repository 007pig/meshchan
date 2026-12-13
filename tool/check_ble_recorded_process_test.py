import contextlib
import io
import json
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch


DRIVER = (Path(__file__).resolve().parents[1]
          / 'apps/meshchan_app/tool/check_ble_recorded_process.py')


class FirstStartLogTest(unittest.TestCase):
    def test_saved_sequence_withholds_success_on_child_or_reopen_failure(self):
        sequence = runpy.run_path(str(DRIVER))['first_start_sequence']
        receipt = {
            'fixturePid': 101, 'scenario': 'saved-ble-denied',
            'checkRefused': True, 'pending': 0, 'ports': 0,
            'released': True, 'exited': True, 'savedIdSha256': 'a' * 64,
            'registeredRunsAtCreate': [], 'nativeConnectionAttempts': 0,
            'presetIds': {'ping': 'p', 'respond': 'r'}, 'runs': {},
        }
        cases = (
            ('raise SystemExit(3)', None, 'Command failed'),
            ('print("saved_process_hint")', None, 'Private fixture data'),
            ('pass', {'passed': True, 'runs': {}, 'storageClosed': True},
             'Independent reopen'),
            ('pass', {'passed': True, 'runs': {'other': 'ping'}, 'storageClosed': True,
                      'savedVerified': True}, 'Independent reopen'),
        )
        for child, result, error in cases:
            with self.subTest(child=child, result=result), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                if result is not None:
                    # Run a controlled replacement for the independent Dart reader.
                    (root / 'run').write_text(
                        'import sys\nassert sys.argv[2] == "reopen-saved"\n'
                        f'print({json.dumps(result)!r})\n', encoding='utf-8',
                    )
                with patch.dict(sequence.__globals__, {
                    'closed_fixture': lambda evidence, stage: (evidence, receipt),
                }), contextlib.redirect_stdout(io.StringIO()) as output:
                    with self.assertRaisesRegex(RuntimeError, error) as failure:
                        sequence([sys.executable, '-c', child], sys.executable, root,
                                 root, None, saved=True)
                self.assertNotIn('saved_process_hint', str(failure.exception))
                self.assertEqual(output.getvalue(), '')

    def test_refuses_a_private_marker_from_each_first_start_child(self):
        sequence = runpy.run_path(str(DRIVER))['first_start_sequence']
        stages = (
            ('default-denied', 'ordinary worker rejects selected BLE', 'checkRefused',
             'discovery_only_fixture', 'stdout'),
            ('first-start-check', 'first-start-check', 'checkReleased',
             'PROTOCOL_ONLY_FIXTURE', 'stderr'),
            ('first-start-ping', 'first-start-ping', 'startedWithoutCheck',
             '79eaa38b-0cd2-4f81-a478-df9789fd378d', 'stdout'),
        )
        receipts = {
            mode: {'fixturePid': pid, fact: True, 'pending': 0, 'ports': 0}
            for pid, (mode, _, fact, _, _) in enumerate(stages, start=10)
        }

        def reopen_runs(dart, evidence, mode, fixture, receipt, *, app):
            return {'run': 'ping'} if mode == 'first-start-ping' else {}

        child = (
            'import sys\n'
            'if sys.argv[1] == sys.argv[-1]:\n'
            '    print(sys.argv[2], file=getattr(sys, sys.argv[3]))\n'
        )
        for mode, name, _, marker, stream in stages:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                with patch.dict(sequence.__globals__, {
                    'closed_fixture': lambda evidence, stage: (evidence, receipts[stage]),
                    'reopen_runs': reopen_runs,
                }), contextlib.redirect_stdout(io.StringIO()) as output:
                    with self.assertRaisesRegex(
                        RuntimeError, rf'Private fixture data .*{mode}\.log'
                    ) as error:
                        sequence(
                            [sys.executable, '-c', child, name, marker, stream],
                            sys.executable, root, root, None,
                        )
                self.assertIn(marker, (root / f'{mode}.log').read_text(encoding='utf-8'))
                self.assertNotIn(marker, str(error.exception))
                self.assertEqual(output.getvalue(), '')


if __name__ == '__main__':
    unittest.main()
