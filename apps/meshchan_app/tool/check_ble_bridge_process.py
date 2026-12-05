#!/usr/bin/env python3
"""Exercise the production BLE isolate bridge and reopen its owned fixtures."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from check_runtime_process import reports


def run(evidence, name, command, *, timeout=120):
    result = subprocess.run(
        command, cwd=evidence, capture_output=True, text=True, timeout=timeout
    )
    (evidence / f'{name}.log').write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f'{name} failed. See {evidence / (name + ".log")}')
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--evidence-root', type=Path)
    args = parser.parse_args()
    evidence = (
        args.evidence_root or Path(tempfile.mkdtemp(prefix='meshchan-ble-bridge-'))
    ).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    tools = Path(__file__).resolve().parent
    variants = {
        'normal': {
            'check': True,
            'followOn': True,
            'mixedRefused': True,
            'creditLimit': 16,
            'registrationBeforeOpen': True,
            'canceled': True,
            'released': True,
            'exited': True,
        },
        'denied': {'unverifiedRefused': True, 'exited': True},
        'worker-loss': {
            'workerExitObserved': True,
            'nativeRetired': True,
            'storageReleaseReported': False,
            'canExit': False,
            'writes': 1,
        },
        'root-retired': {
            'rootRetired': True,
            'exited': True,
            'released': True,
            'canExit': True,
            'checkSettled': True,
            'writes': 1,
        },
    }
    for mode, expected in variants.items():
        fixture = tempfile.mkdtemp(prefix=f'{mode}-', dir=evidence)
        result = reports(run(evidence, mode, [
            args.dart, 'run', str(tools / 'ble_bridge_process.dart'), mode, fixture,
        ]))
        if len(result) != 1 or any(result[0].get(k) != v for k, v in expected.items()):
            raise RuntimeError(f'{mode} returned incomplete facts. See {evidence}')

        if mode in {'normal', 'denied', 'root-retired'}:
            reopened = reports(run(evidence, f'{mode}-reopen', [
                args.dart, 'run', str(tools / 'runtime_process.dart'), 'read', fixture,
            ]))
            expected_drafts = (
                [{'id': result[0]['draftId'], 'revision': 1, 'body': 'Owned recording'}]
                if mode == 'normal' else []
            )
            if (
                len(reopened) != 3
                or reopened[0]['phase'] != 'ready'
                or reopened[1]['drafts'] != expected_drafts
                or reopened[2] != {'released': True, 'exited': True, 'ports': 0, 'pending': 0}
            ):
                raise RuntimeError(f'{mode} independent reopen failed. See {evidence}')
        if mode in {'normal', 'denied'}:
            history = reports(run(evidence, f'{mode}-history', [
                args.dart, 'run', str(tools / 'diagnostic_process.dart'), 'read', fixture,
            ]))
            expected_runs = 1 if mode == 'normal' else 0
            if history != [{'passed': True, 'runs': expected_runs}]:
                raise RuntimeError(f'{mode} returned unexpected recordings. See {evidence}')

    print(json.dumps({
        'passed': True,
        'modes': list(variants),
        'evidence': str(evidence),
        'python': sys.executable,
        'hardware': False,
    }))


if __name__ == '__main__':
    main()
