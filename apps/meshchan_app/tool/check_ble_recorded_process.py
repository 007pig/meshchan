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

PRIVATE_FIXTURE_MARKERS = (
    'SAVED_PROCESS_NAME',
    'SAVED_PROCESS_HINT',
    'DISCOVERY_ONLY_FIXTURE',
    'PROTOCOL_ONLY_FIXTURE',
    '79EAA38B-0CD2-4F81-A478-DF9789FD378D',
)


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
    output = log.read_text(encoding='utf-8')
    folded_output = output.lower()
    if any(marker.lower() in folded_output for marker in PRIVATE_FIXTURE_MARKERS):
        raise RuntimeError(f'Private fixture data in diagnostic process output. See {log}')
    return output


def closed_fixture(evidence, mode):
    fixtures = [path for path in evidence.glob(f'{mode}-*') if path.is_dir()]
    if len(fixtures) != 1:
        raise RuntimeError(f'Missing unique {mode} fixture. See {evidence}')
    fixture = fixtures[0]
    raw = (fixture / 'recorded-receipt.json').read_text(encoding='utf-8')
    if any(marker.lower() in raw.lower() for marker in PRIVATE_FIXTURE_MARKERS):
        raise RuntimeError(f'Private fixture data in {mode} receipt. See {evidence}')
    receipt = json.loads(raw)
    pid = receipt['fixturePid']
    if not isinstance(pid, int) or pid <= 1:
        raise RuntimeError(f'Invalid process receipt for {mode}. See {evidence}')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return fixture, receipt
    raise RuntimeError(f'The {mode} fixture process is still present. See {evidence}')


def reopen_runs(dart, evidence, mode, fixture, receipt, *, app):
    if not isinstance(receipt.get('presetIds'), dict):
        raise RuntimeError(f'Missing seeded preset IDs for {mode}. See {evidence}')
    saved = mode.startswith('saved-ble-')
    verifier = 'reopen-saved' if saved else 'reopen'
    output = run(
        [dart, 'run', 'tool/ble_recorded_storage.dart', verifier, str(fixture)],
        cwd=app, log=evidence / f'{mode}-reopen.log',
    )
    result = json.loads(output.strip().splitlines()[-1])
    expected = {'passed': True, 'runs': receipt['runs'], 'storageClosed': True}
    if saved:
        expected['savedVerified'] = True
    if result != expected:
        raise RuntimeError(f'Independent reopen returned unexpected facts. See {evidence}')
    return result['runs']


def first_start_sequence(flutter, dart, app, evidence, env, *, saved=False):
    steps = (
        ('saved-ble-denied', 'saved-ble-denied', 'checkRefused', []),
        ('saved-ble-check', 'saved-ble-check', 'checkReleased', []),
        ('saved-ble-ping', 'saved-ble-ping', 'startedWithoutCheck', ['ping']),
    ) if saved else (
        ('default-denied', 'ordinary worker rejects selected BLE', 'checkRefused', []),
        ('first-start-check', 'first-start-check', 'checkReleased', []),
        ('first-start-ping', 'first-start-ping', 'startedWithoutCheck', ['ping']),
    )
    reopened = {}
    pids = set()
    for mode, name, fact, expected in steps:
        selector = ['--name', f'^{name}$'] if saved else ['--plain-name', name]
        run([*flutter, *selector], cwd=app, env=env,
            log=evidence / f'{mode}.log')
        fixture, receipt = closed_fixture(evidence, mode)
        pid = receipt['fixturePid']
        if (pid in pids or receipt.get(fact) is not True
                or receipt.get('pending') != 0 or receipt.get('ports') != 0):
            raise RuntimeError(f'Missing independent {mode} completion facts. See {evidence}')
        if saved:
            counts = {'saved-ble-denied': [], 'saved-ble-check': [0], 'saved-ble-ping': [1]}
            if (receipt.get('scenario') != mode or receipt.get('released') is not True
                    or receipt.get('exited') is not True or not receipt.get('savedIdSha256')
                    or receipt.get('registeredRunsAtCreate') != counts[mode]
                    or receipt.get('nativeConnectionAttempts') != len(counts[mode])):
                raise RuntimeError(f'Unexpected saved BLE receipt for {mode}. See {evidence}')
        pids.add(pid)
        runs = reopen_runs(dart, evidence, mode, fixture, receipt, app=app)
        if sorted(runs.values()) != expected:
            raise RuntimeError(f'Unexpected reopened {mode} recordings. See {evidence}')
        reopened[mode] = runs
    print(json.dumps({
        'passed': True,
        'evidence': str(evidence),
        'python': sys.executable,
        'reopened': reopened,
        'separateProcesses': len(pids),
        'hardware': False,
    }))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--flutter', required=True)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--evidence-root', type=Path)
    sequence = parser.add_mutually_exclusive_group()
    sequence.add_argument(
        '--saved-first-start-sequence', action='store_true',
        help='Repeat the three independent starts with restored saved BLE connections.',
    )
    sequence.add_argument(
        '--first-start-sequence', action='store_true',
        help='Run default refusal, fixture Check and fixture recorded Ping in separate processes.',
    )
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
    if args.first_start_sequence or args.saved_first_start_sequence:
        first_start_sequence(flutter, args.dart, app, evidence, env,
                             saved=args.saved_first_start_sequence)
        return
    run(
        [*flutter, '--name', r'^(?!.*(?:-worker-loss|first-start-|saved-ble-))'],
        cwd=app,
        log=evidence / 'round-trips-and-controls.log',
        env=env,
    )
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
        reopened[mode] = reopen_runs(args.dart, evidence, mode, fixture, receipt, app=app)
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
