#!/usr/bin/env python3
"""Run the BLE model-to-worker fixture, then independently reopen SQLite."""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


def run(command, *, cwd, log, env=None):
    with log.open('w', encoding='utf-8') as output:
        with subprocess.Popen(
            command, cwd=cwd, env=env, stdout=output, stderr=subprocess.STDOUT,
            start_new_session=True,
        ) as child:
            try:
                result = child.wait(timeout=180)
            except BaseException:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.wait(timeout=10)
                raise
    if result:
        raise RuntimeError(f'Command failed ({result}). See {log}')
    return log.read_text(encoding='utf-8')


def closed_fixture(evidence, mode):
    fixtures = [path for path in evidence.glob(f'{mode}-*') if path.is_dir()]
    if len(fixtures) != 1:
        raise RuntimeError(f'Missing unique {mode} fixture. See {evidence}')
    fixture = fixtures[0]
    receipt = json.loads((fixture / 'recorded-receipt.json').read_text(encoding='utf-8'))
    pid = receipt['fixturePid']
    if not isinstance(pid, int) or pid <= 1:
        raise RuntimeError(f'Invalid process receipt for {mode}. See {evidence}')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return fixture, receipt
    raise RuntimeError(f'The {mode} fixture process is still present. See {evidence}')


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
    flutter = [args.flutter, 'test', '--no-pub', '--concurrency=1',
               '--reporter', 'expanded', 'test/ble/ble_recorded_process_test.dart']
    env = {**os.environ, 'MESHCHAN_BLE_RECORDED_EVIDENCE': str(evidence)}
    fixture_output = run(
        [*flutter, '--name', r'^(?!.*-worker-loss)'],
        cwd=app,
        log=evidence / 'round-trips-and-controls.log',
        env=env,
    )
    for marker in ('DISCOVERY_ONLY_FIXTURE', 'PROTOCOL_ONLY_FIXTURE', '79EAA38B-0CD2-4F81-A478-DF9789FD378D'):
        if marker.lower() in fixture_output.lower():
            raise RuntimeError(f'Private fixture data in diagnostic process output. See {evidence}')

    reopened = {}
    for mode in ('round-trips', 'default-denied'):
        fixture, receipt = closed_fixture(evidence, mode)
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

    lifecycle = {}
    for mode, verifier in (
        ('cancel-and-disconnect', 'reopen-lifecycle'),
        ('quit-before-disconnect', 'reopen-quit-order'),
        ('disconnect-before-quit', 'reopen-quit-order'),
        ('logical-save-failed', 'inspect-save-failure'),
        ('prepared-worker-loss', 'recover-interruption'),
        ('settled-worker-loss', 'recover-interruption'),
    ):
        if verifier == 'recover-interruption':
            # An abruptly exited isolate cannot certify SQLite closure. Run
            # each failure in an independent process before reopening its data.
            run([*flutter, '--plain-name', mode], cwd=app,
                log=evidence / f'{mode}.log', env=env)
        fixture, _ = closed_fixture(evidence, mode)
        output = run(
            [args.dart, 'run', 'tool/ble_recorded_storage.dart', verifier, str(fixture)],
            cwd=app, log=evidence / f'{mode}-reopen.log',
        )
        receipt = json.loads(output.strip().splitlines()[-1])
        if (receipt.get('storageClosed') is not True
                or receipt.get('normalOwnerRelease') != (verifier != 'recover-interruption')):
            raise RuntimeError(f'Unexpected lifecycle verification. See {evidence}')
        lifecycle[mode] = receipt
    print(json.dumps({
        'passed': True,
        'evidence': str(evidence),
        'python': sys.executable,
        'reopened': reopened,
        'lifecycle': lifecycle,
        'hardware': False,
    }))


if __name__ == '__main__':
    main()
