#!/usr/bin/env python3
"""Compare expanded Flutter logs without exporting private paths or test output."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re


# Trials have fixed payload lengths. The TCP adapter may split a frame.
BYTES = dict(check=24, lookup=0, query=5, start=24, read=78, send=74,
             rejected=74, accepted=74, quiet=28, twice=116)
RECORDED = {'read', 'send', 'rejected', 'accepted', 'quiet', 'twice'}
TIMINGS = ('late OK', 'queued OK', 'late ERR', 'queued ERR')
HOLDS = 'backoff pong close observer destination resolve registration logical finalCleanup maintenance'
# Expanded reporter titles also appear for skipped tests.
QUIT = re.compile(r'QUIT completed (\w+) resume=(true|false)')
TCP = re.compile(r'TCP (.+) calls=(\d+) bytes=(\d+)')
RUN = re.compile(r'RUN (.+) q=(\d+) ok=(\d+) intermediate=(\d+) final=(\d+)')


def scenarios():
    for trial in BYTES:
        blocked = trial in {'query', 'start', 'read', 'send'}
        for successor in (('Check', 'Start') if blocked else ('none',)):
            for timing in (TIMINGS if trial == 'send' else ('',)):
                yield ' '.join(filter(None, (trial, timing, 'B=' + successor))), trial


def parse(lines):
    expected = dict(scenarios())
    sockets, runs, quits = {}, {}, Counter()
    passed = False
    for raw in lines:
        line = raw.strip().removeprefix('Shell: ')
        if line.endswith('All tests passed!'):
            passed = True
        if match := QUIT.fullmatch(line):
            quits[match.groups()] += 1
        for pattern, observations in ((TCP, sockets), (RUN, runs)):
            if match := pattern.fullmatch(line):
                name = ' '.join(match[1].split())
                if name not in expected or name in observations:
                    raise ValueError('Unexpected or duplicate observation')
                observations[name] = tuple(map(int, match.groups()[1:]))
    if not passed:
        raise ValueError('Missing successful suite completion')
    if quits != Counter((hold, flag) for hold in HOLDS.split() for flag in ('true', 'false')):
        raise ValueError('Incomplete or repeated Quit case')
    if sockets.keys() != expected.keys() or runs.keys() != {
        name for name, trial in expected.items() if trial in RECORDED
    }:
        raise ValueError('Incomplete TCP or recording matrix')
    for name, trial in expected.items():
        calls, progress = sockets[name]
        if progress != BYTES[trial] or (calls == 0) != (progress == 0):
            raise ValueError('Unexpected socket totals for ' + name)
        if trial in RECORDED:
            reads = 2 if trial in {'read', 'twice'} else 1
            accepted = {'read': 1, 'accepted': 1, 'twice': 2}.get(trial, 0)
            if runs[name] != (reads, accepted, 2, 1):
                raise ValueError('Unexpected recording totals for ' + name)
    return sockets, runs


def compare(focused, full):
    first, recordings = parse(focused)
    second, repeated = parse(full)
    if recordings != repeated:
        raise ValueError('Recording counts changed')
    result = {}
    for name in sorted(first):
        row = dict(focusedCalls=first[name][0], fullCalls=second[name][0], bytes=first[name][1])
        if name in recordings:
            row.update(zip(('reads', 'accepted', 'intermediate', 'final'), recordings[name], strict=True))
        result[name] = row
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('focused', type=Path)
    parser.add_argument('full', type=Path)
    args = parser.parse_args()
    with args.focused.open() as focused, args.full.open() as full:
        print(json.dumps(compare(focused, full), indent=2))
