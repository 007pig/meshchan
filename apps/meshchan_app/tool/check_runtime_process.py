#!/usr/bin/env python3
"""Verify production worker ownership, draft text and saved connections across processes."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import threading


def reports(text):
    # dart run may prefix the first product line with native-hook progress.
    return [json.loads(line[line.index('{'):]) for line in text.splitlines() if '{' in line]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--evidence-root', type=Path)
    args = parser.parse_args()
    tools = Path(__file__).resolve().parent
    evidence = (args.evidence_root or Path(tempfile.mkdtemp(prefix='meshchan-runtime-process-'))).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    fixture = Path(tempfile.mkdtemp(prefix='fixture-', dir=evidence))
    connections = Path(tempfile.mkdtemp(prefix='connections-', dir=evidence))

    def command(tool, mode, directory):
        return [args.dart, 'run', str(tools / (tool + '_process.dart')), mode, str(directory)]

    def run(tool, mode, directory):
        result = subprocess.run(command(tool, mode, directory), cwd=evidence, text=True,
                                capture_output=True, timeout=120)
        log = f'{mode}-{len(list(evidence.glob(mode + "-*.log")))}.log'
        (evidence / log).write_text(result.stdout + result.stderr)
        result.check_returncode()
        return reports(result.stdout)

    def hold(tool, directory):
        owner = subprocess.Popen(command(tool, 'hold', directory), cwd=evidence, text=True,
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        watchdog = threading.Timer(120, owner.terminate)
        watchdog.start()
        try:
            while True:
                line = owner.stdout.readline()
                if not line:
                    raise RuntimeError('Owner startup failed: ' + owner.stderr.read())
                if '{' in line:
                    ready = reports(line)[0]
                    break
            if ready.get('phase') != 'ready' and ready.get('ready') is not True:
                raise RuntimeError('Owner did not become ready')
            busy = run('runtime', 'read', directory)
            if busy[0]['error'] != 'data_directory_busy' or busy[0]['owner'] != 'none':
                raise RuntimeError('Second process did not preserve exclusive ownership')
            tail, errors = owner.communicate('close\n', timeout=120)
            log = 'owner.log' if tool == 'runtime' else 'connection-owner.log'
            (evidence / log).write_text(tail + errors)
            if owner.returncode != 0:
                raise RuntimeError('Owner did not confirm release: ' + errors)
            return ready, busy, reports(tail)[-1]
        finally:
            watchdog.cancel()
            if owner.poll() is None:
                # Test-environment reclamation only; never counts as release PASS.
                owner.terminate()
                owner.wait(timeout=30)

    ready, busy, closed = hold('runtime', fixture)
    released = {'released': True, 'exited': True, 'ports': 0, 'pending': 0}
    if closed != released:
        raise RuntimeError('Owner did not release cleanly')
    reopened = run('runtime', 'read', fixture)
    if reopened[0]['phase'] != 'ready' or reopened[-1] != released:
        raise RuntimeError('Separate process did not reopen cleanly')
    draft = reopened[1]['drafts'][0]
    if draft != {'id': ready['draftId'], 'revision': 1,
                 'body': 'First\r\n第二行 🙂\nLast\rEnd'}:
        raise RuntimeError('Committed draft text or identity changed across processes')

    _, _, closed = hold('connection', connections)
    if closed != {'passed': True, 'mode': 'hold'}:
        raise RuntimeError('Connection owner did not drain the edit')
    for mode in ('lost', 'delete', 'empty'):
        if run('connection', mode, connections)[-1] != {'passed': True, 'mode': mode}:
            raise RuntimeError('Connection process check failed: ' + mode)
    print(json.dumps({'passed': True, 'fixture': str(fixture), 'busy': busy[0]['error'],
                      'draftMatches': True, 'reopened': released,
                      'connections': ['busy', 'edit during Quit', 'identity and content match',
                                      'lost reply', 'committed edit', 'delete', 'empty reopen']}))


if __name__ == '__main__':
    main()
