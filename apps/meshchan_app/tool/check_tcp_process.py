#!/usr/bin/env python3
"""Exercise the App worker with owned TCP peers and independently reopen its TCP records."""

import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile


# Dart can print the progress banner on its own or prefix the product receipt.
_HOOK_PROGRESS = re.compile(rb'(?m)^(?:Running build hooks\.\.\.[ \t]*)+')


def run(dart, entry, mode, data_dir, evidence):
    command = [str(dart), 'run', str(entry), mode, str(data_dir)]
    # Drain both streams during protocol barriers. The watchdog reclaims only
    # the isolated test process group and never produces a normal-close receipt.
    child = subprocess.Popen(
        command, cwd=evidence, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True,
    )
    try:
        out, err = child.communicate(timeout=90)
    except BaseException as failure:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            out, err = child.communicate(timeout=10)
        except subprocess.TimeoutExpired as cleanup:
            out, err = cleanup.stdout or b'', cleanup.stderr or b''
            failure.add_note('Test watchdog could not drain both output streams')
        (evidence / f'{mode}.stdout.jsonl').write_bytes(out)
        (evidence / f'{mode}.stderr.log').write_bytes(err)
        raise
    finally:
        child.stdout.close()
        child.stderr.close()
    (evidence / f'{mode}.stdout.jsonl').write_bytes(out)
    (evidence / f'{mode}.stderr.log').write_bytes(err)
    if child.returncode != 0:
        raise subprocess.CalledProcessError(child.returncode, command, out, err)
    lines = _HOOK_PROGRESS.sub(b'', out).strip().splitlines()
    report = json.loads(lines[-1]) if lines else {}
    if report.get('passed') is not True or _HOOK_PROGRESS.sub(b'', err).strip():
        raise RuntimeError(f'Missing clean {mode} receipt in {evidence}')
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dart', required=True, type=Path)
    parser.add_argument('--evidence-root', required=True, type=Path)
    args = parser.parse_args()
    dart = args.dart.resolve(strict=True)
    evidence = args.evidence_root.resolve()
    evidence.mkdir(parents=True, exist_ok=False)
    entry = Path(__file__).resolve().with_name('tcp_process.dart')
    print(f'Evidence: {evidence}', file=sys.stderr)
    with tempfile.TemporaryDirectory(prefix='data-', dir=evidence) as fixture:
        data_dir = Path(fixture)
        exercise = run(dart, entry, 'exercise', data_dir, evidence)
        expected = {
            'resourcesReleased': True,
            'workerExited': True,
            'pendingRequests': 0,
            'receivePorts': 0,
            'clientEof': 6,
            'quitWhileCheckInitializing': True,
            'blockedWithoutReceipt': True,
            'productionControlEof': 1,
        }
        if any(exercise.get(key) != value for key, value in expected.items()):
            raise RuntimeError(f'Missing actual release or EOF evidence in {evidence}')
        inspected = run(dart, entry, 'inspect', data_dir, evidence)
        verify_history(exercise, inspected, evidence)
    saved = saved_scenario(dart, entry, evidence)
    print(json.dumps({**exercise, 'independentReopen': True,
                      'runs': len(inspected['runIds']), 'saved': saved}))


def verify_history(exercise, inspected, evidence):
    exercise_results = sorted(zip(exercise['runIds'], exercise['diagnosticReasons'], strict=True))
    reopened_results = sorted(zip(inspected['runIds'], inspected['diagnosticReasons'], strict=True))
    if exercise_results != reopened_results:
        raise RuntimeError(f'Independent database results differ in {evidence}')
    exported_results = sorted(
        (run['runId'], run['result']['reason']) for run in inspected['safeExport']['runs']
    )
    if exported_results != reopened_results:
        raise RuntimeError(f'Safe export differs from reopened History in {evidence}')


def saved_scenario(dart, entry, evidence):
    with tempfile.TemporaryDirectory(prefix='saved-', dir=evidence) as fixture:
        data_dir = Path(fixture)
        exercise = run(dart, entry, 'saved', data_dir, evidence)
        expected = {
            'resourcesReleased': True,
            'workerExited': True,
            'pendingRequests': 0,
            'receivePorts': 0,
            'accepted': 2,
            'clientEof': 2,
            'diagnosticReasons': ['completed'],
            # Accepts, client EOFs, committed registrations and History rows.
            'stages': [[0, 0, 0, 0], [1, 1, 0, 0], [2, 2, 1, 1]],
        }
        if any(exercise.get(key) != value for key, value in expected.items()):
            raise RuntimeError(f'Missing saved TCP execution or release evidence in {evidence}')
        for field in ('checkAttemptIds', 'diagnosticAttemptIds', 'runIds'):
            ids = exercise.get(field)
            if not isinstance(ids, list) or len(ids) != 1 or not ids[0]:
                raise RuntimeError(f'Missing saved TCP {field} in {evidence}')
        inspected = run(dart, entry, 'inspect-saved', data_dir, evidence)
        if inspected.get('pendingRestore') is not True:
            raise RuntimeError(f'Missing pending restore after Quit in {evidence}')
        verify_history(exercise, inspected, evidence)
        exported, = inspected['safeExport']['runs']
        if (exported.get('operation') != 'ping' or exported.get('recordState') != 'settled'
                or exported.get('cleanup', {}).get('aggregate') != 'succeeded'):
            raise RuntimeError(f'Missing settled Ping in safe export in {evidence}')
        return {**exercise, 'independentReopen': True, 'pendingRestore': True, 'runs': 1}


if __name__ == '__main__':
    main()
