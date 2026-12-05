#!/usr/bin/env python3
"""Run the BLE model-to-worker fixture, then independently reopen SQLite."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def run(command, *, cwd, log, env=None):
    with log.open('w', encoding='utf-8') as output:
        completed = subprocess.run(
            command, cwd=cwd, env=env, stdout=output, stderr=subprocess.STDOUT,
            timeout=180, check=False,
        )
    if completed.returncode:
        raise RuntimeError(f'Command failed ({completed.returncode}). See {log}')
    return log.read_text(encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--flutter', required=True)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--evidence-root', type=Path)
    args = parser.parse_args()
    evidence = (
        args.evidence_root or Path(tempfile.mkdtemp(prefix='meshchan-ble-recorded-'))
    ).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    if any(evidence.iterdir()):
        parser.error('--evidence-root must be a new empty directory')

    app = Path(__file__).resolve().parents[1]
    fixture_output = run(
        [args.flutter, 'test', '--no-pub', '--concurrency=1',
         '--reporter', 'expanded', 'test/ble/ble_recorded_process_test.dart'],
        cwd=app,
        log=evidence / 'round-trips-and-controls.log',
        env={**os.environ, 'MESHCHAN_BLE_RECORDED_EVIDENCE': str(evidence)},
    )
    for marker in ('DISCOVERY_ONLY_FIXTURE', 'PROTOCOL_ONLY_FIXTURE', '79EAA38B-0CD2-4F81-A478-DF9789FD378D'):
        if marker.lower() in fixture_output.lower():
            raise RuntimeError(f'Private fixture data in diagnostic process output. See {evidence}')

    reopened = {}
    for mode in ('round-trips', 'default-denied'):
        fixtures = [path for path in evidence.glob(f'{mode}-*') if path.is_dir()]
        if len(fixtures) != 1:
            raise RuntimeError(f'Missing unique {mode} fixture. See {evidence}')
        fixture = fixtures[0]
        receipt = json.loads((fixture / 'recorded-receipt.json').read_text(encoding='utf-8'))
        if mode == 'round-trips':
            runs = receipt['runs']
            if (runs.get(receipt.get('boundedExportRun')) != 'ping'
                    or runs.get(receipt.get('boundedExcludedRun')) != 'respond'
                    or runs.get(receipt.get('boundedNextRun')) != 'ping'
                    or receipt.get('boundedNextRun') == receipt.get('boundedExportRun')):
                raise RuntimeError(f'Missing bounded export evidence. See {evidence}')
        output = run(
            [args.dart, 'run', 'tool/ble_recorded_storage.dart', 'reopen', str(fixture)],
            cwd=app, log=evidence / f'{mode}-reopen.log',
        )
        result = json.loads(output.strip().splitlines()[-1])
        if result != {'passed': True, 'runs': receipt['runs'], 'storageClosed': True}:
            raise RuntimeError(f'Independent reopen returned unexpected facts. See {evidence}')
        reopened[mode] = result['runs']
    if sorted(reopened['round-trips'].values()) != ['ping', 'ping', 'ping', 'respond'] or reopened['default-denied']:
        raise RuntimeError(f'Unexpected recordings in the reopened fixtures. See {evidence}')
    print(json.dumps({
        'passed': True,
        'evidence': str(evidence),
        'python': sys.executable,
        'reopened': reopened,
        'hardware': False,
    }))


if __name__ == '__main__':
    main()
