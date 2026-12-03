#!/usr/bin/env python3
"""Verify BLE scan release and SQLite reopen with an owned process fixture."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import threading

from check_runtime_process import reports


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--evidence-root', type=Path)
    args = parser.parse_args()
    tools = Path(__file__).resolve().parent
    evidence = (args.evidence_root or Path(tempfile.mkdtemp(prefix='meshchan-ble-process-'))).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    fixture = Path(tempfile.mkdtemp(prefix='fixture-', dir=evidence))
    owner = subprocess.Popen(
        [args.dart, 'run', str(tools / 'ble_scan_process.dart'), str(fixture)],
        cwd=evidence, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    watchdog = threading.Timer(120, owner.terminate)
    watchdog.start()
    startup = []
    try:
        for line in owner.stdout:
            startup.append(line)
            if '"held":true' in line:
                held = reports(line)[0]
                break
        else:
            errors = owner.stderr.read()
            (evidence / 'owner.log').write_text(''.join(startup) + errors)
            raise RuntimeError(f'Scan owner did not reach the release barrier. See {evidence}')
        tail, errors = owner.communicate('release\n', timeout=60)
        (evidence / 'owner.log').write_text(''.join(startup) + tail + errors)
        released = {'released': True, 'exited': True, 'ports': 0, 'pending': 0}
        if owner.returncode != 0 or reports(tail) != [released]:
            raise RuntimeError(f'Scan owner did not confirm normal shutdown. See {evidence}')
    finally:
        watchdog.cancel()
        if owner.poll() is None:
            owner.terminate()  # Fixture reclamation after failure only.
            owner.wait(timeout=30)

    reopened = subprocess.run(
        [args.dart, 'run', str(tools / 'runtime_process.dart'), 'read', str(fixture)],
        cwd=evidence, text=True, capture_output=True, timeout=120,
    )
    (evidence / 'reopened.log').write_text(reopened.stdout + reopened.stderr)
    reopened.check_returncode()
    observed = reports(reopened.stdout)
    draft = {'id': held['draftId'], 'revision': 1, 'body': 'First\r\n第二行 🙂\nLast\rEnd'}
    if (len(observed) != 3 or observed[0]['phase'] != 'ready' or
            observed[1]['drafts'] != [draft] or observed[2] != released):
        raise RuntimeError(f'Independent process failed to reopen cleanly. See {evidence}')
    print(json.dumps({'passed': True, 'fixture': str(fixture), 'workerExited': True,
                      'independentlyReopened': True, 'hardware': False}))


if __name__ == '__main__':
    main()
