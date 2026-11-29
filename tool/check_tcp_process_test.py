"""Regression tests for the App TCP process evidence driver."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch


DRIVER = Path(__file__).resolve().parents[1] / 'apps/meshchan_app/tool/check_tcp_process.py'
SPEC = importlib.util.spec_from_file_location('app_tcp_process', DRIVER)
tcp_process = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(tcp_process)


class TcpProcessTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def test_hook_progress_preserves_valid_receipt_and_raw_logs(self):
        out = b'Running build hooks...\nRunning build hooks...{"passed":true}\n'
        err = b'Running build hooks...Running build hooks...\r\n'
        child = MagicMock(returncode=0)
        child.communicate.return_value = out, err
        with patch.object(tcp_process.subprocess, 'Popen', return_value=child):
            report = tcp_process.run('dart', DRIVER, 'exercise', self.root, self.root)
        self.assertEqual(report, {'passed': True})
        self.assertEqual((self.root / 'exercise.stdout.jsonl').read_bytes(), out)
        self.assertEqual((self.root / 'exercise.stderr.log').read_bytes(), err)

    def test_hook_progress_does_not_hide_other_stderr(self):
        child = MagicMock(returncode=0)
        child.communicate.return_value = (
            b'{"passed":true}\n',
            b'Running build hooks...\nUnexpected product diagnostic\n',
        )
        with patch.object(tcp_process.subprocess, 'Popen', return_value=child):
            with self.assertRaisesRegex(RuntimeError, 'Missing clean exercise receipt'):
                tcp_process.run('dart', DRIVER, 'exercise', self.root, self.root)

    def test_safe_export_must_match_reopened_history(self):
        exercise = {
            'passed': True,
            'resourcesReleased': True,
            'workerExited': True,
            'pendingRequests': 0,
            'receivePorts': 0,
            'clientEof': 6,
            'quitWhileCheckInitializing': True,
            'runIds': ['ping', 'timeout', 'responder'],
            'diagnosticReasons': ['completed', 'responseTimeout', 'completed'],
        }
        rows = [
            {'runId': run_id, 'result': {'reason': reason}}
            for run_id, reason in zip(exercise['runIds'], exercise['diagnosticReasons'], strict=True)
        ]
        cases = {
            'reordered': rows[::-1],
            'empty': [],
            'missing': rows[:-1],
            'duplicate': [*rows, rows[0]],
            'wrong-run': [*rows[:-1], {**rows[-1], 'runId': 'another'}],
            'wrong-reason': [*rows[:-1], {**rows[-1], 'result': {'reason': 'responseTimeout'}}],
        }
        for case, exported in cases.items():
            with self.subTest(case=case):
                args = [str(DRIVER), '--dart', sys.executable, '--evidence-root', str(self.root / case)]
                inspected = {**exercise, 'safeExport': {'runs': exported}}
                with (
                    patch.object(sys, 'argv', args),
                    patch.object(tcp_process, 'run', side_effect=[exercise, inspected]),
                    contextlib.redirect_stderr(io.StringIO()),
                    contextlib.redirect_stdout(io.StringIO()) as stdout,
                ):
                    if case == 'reordered':
                        tcp_process.main()
                        self.assertEqual(json.loads(stdout.getvalue())['runs'], 3)
                    else:
                        with self.assertRaisesRegex(RuntimeError, 'Safe export differs from reopened History'):
                            tcp_process.main()
