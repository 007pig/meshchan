#!/usr/bin/env python3
"""Exercise both product owners on fresh copies and inspect closed BLE fixtures."""
import argparse
from contextlib import contextmanager, suppress
from datetime import UTC, datetime
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
from subprocess import PIPE
import sys
import time

from candidate_common import ROOT, digest, product_inputs
from check_schema_compatibility import build_identity, database_files
import interop_checks as check
from schema1_samples import (HARNESS, HISTORICAL_TEXT, PRODUCERS, canonical, comparable, copy_closed,
                             extract_source, hashes, require, snapshot)
from smoke_cli import executable
from verify_schema2 import replay, verify_v2

APP = ROOT / 'apps/meshchan_app'
CTL = ROOT / 'apps/meshctl'
CORE = ROOT / 'packages/meshchan_core'
sys.path.insert(0, str(APP / 'tool'))
from check_ble_recorded_process import PRIVATE_FIXTURE_MARKERS, closed_fixture

CREATE = ('profile create --name=fixture-ping --operation=ping --task-timeout=15 --timeout=7 '
          '--send-channel=3 --receive-channel=2 --route-descriptor=0xff --local-id=1 '
          '--peer-id=2 --response-timeout=4 --json').split()


def read(path):
    return json.loads(path.read_bytes())


def verify_compatibility(compatibility, cli):
    require(compatibility['status'] == 'PASS'
            and compatibility['baselineCommit'] == PRODUCERS['dev2'][0]
            and compatibility['newUserVersion'] == 2, 'Missing compatibility evidence')
    require(compatibility.get('productCompilationInputHashes') == product_inputs(),
            'Product inputs differ from the compatibility report')
    identity = build_identity(compatibility['productCompilationInputHashes'], cli)
    cli_hash = identity['cliSha256']
    require(compatibility.get('productCliSha256') == cli_hash,
            'Missing or mismatched CLI digest. Regenerate the compatibility report.')
    require(compatibility.get('productBuild') == identity,
            'Missing or mismatched build evidence. Rerun compatibility with --build-products.')
    return cli_hash


def line(stream):
    # Unbuffered pipes keep select and complete-line reads in sync.
    end = time.monotonic() + 90
    raw = bytearray()
    while len(raw) < 1_000_000:
        require(select.select([stream], [], [], max(0, end - time.monotonic()))[0],
                'Peer response timeout')
        byte = stream.read(1)
        require(byte, 'Peer exited without a receipt')
        if byte == b'\n':
            return json.loads(raw)
        raw.extend(byte)
    raise ValueError('Oversized peer receipt')


def send(child, command):
    child.stdin.write((command + '\n').encode())


class Matrix:
    def __init__(self, args):
        self.args = args
        self.root = args.evidence_root
        self.widget = {}
        self.directory = self.root

    def log(self, event, **facts):
        with (self.root / 'events.jsonl').open('a') as log:
            print(json.dumps(dict(time=datetime.now(UTC).isoformat(), directory=str(self.directory),
                                  event=event, **facts)), file=log)

    @contextmanager
    def child(self, role, argv, cwd=ROOT):
        with subprocess.Popen(argv, cwd=cwd, stdin=PIPE, stdout=PIPE, stderr=PIPE,
                              bufsize=0, start_new_session=True) as p:
            try:
                self.log('start', role=role, pid=p.pid)
                yield p
                require(p.returncode is not None, 'Missing process exit')
            except BaseException as error:
                # A child can exit while a descendant still holds a pipe.
                with suppress(ProcessLookupError):
                    os.killpg(p.pid, signal.SIGKILL)
                p.wait(timeout=10)
                self.log('failed', role=role, pid=p.pid, kind=type(error).__name__)
                if isinstance(error, subprocess.TimeoutExpired):
                    raise TimeoutError(role + ' timed out') from None
                raise
            finally:
                self.log('exit', role=role, pid=p.pid, code=p.returncode)

    def run(self, role, argv, cwd=ROOT, code=0, timeout=100):
        with self.child(role, argv, cwd) as p:
            out, err = p.communicate(timeout=timeout)
            require(p.returncode == code, f'{role} unexpected exit {p.returncode}')
            return out.decode(), err.decode()

    def prepare_legacy_cli(self, archive, producer):
        # Resolve packages in a fresh tree so cached package mappings in the
        # supplied archive cannot redirect the legacy client to another Core.
        pinned = self.root / 'dev2-source'
        harness = extract_source(pinned, 'dev2')
        require(producer['commit'] == PRODUCERS['dev2'][0] and producer['harnessCommit'] == harness
                and digest(pinned / 'pubspec.lock') == producer['lockfile']
                and set(producer['harness']) == set(HARNESS)
                and all(digest(archive / path) == digest(pinned / path) == producer['harness'][path]
                        for path in HARNESS), 'Wrong legacy archive')
        expected = product_inputs(pinned)
        require(product_inputs(archive) == expected, 'Legacy product sources differ from dev.2')
        self.run('legacy locked resolution', [self.args.dart, 'pub', 'get', '--enforce-lockfile'],
                 pinned, timeout=180)
        require(product_inputs(pinned) == expected, 'Legacy inputs changed during resolution')
        self.log('verified legacy sources', commit=producer['commit'],
                 inputsSha256=sha256(canonical(expected).encode()).hexdigest())
        return pinned / 'apps/meshctl'

    def cli(self, args, code=0, old=False):
        check.private_copy(self.directory)
        command = [self.args.dart, 'run', 'bin/meshctl.dart'] if old else [self.args.cli]
        role = ('dev2' if old else 'AOT') + ' ' + ' '.join(args[:2])
        out, err = self.run(role, [*command, '--data-dir', self.directory, *args],
                            self.legacy_cli_dir if old else ROOT, code)
        if code == 64:
            require(not out and err == 'Error: Select a connection with (--port <path> | '
                    '--tcp-host <host> --tcp-port <port>).\nRun "meshctl --help" for usage.\n',
                    'Wrong missing endpoint rejection')
            return
        value = json.loads(out)
        if code:
            check.refused(value, err, code)
        elif args == ['history', 'export']:
            metadata = json.loads(err)
            check.history_envelope(metadata, 'export')
            check.scan(metadata, self.markers)
        elif args[0] == 'datagram':
            prefix = 'Recorded logical result: '
            require(err.startswith(prefix), 'Missing Ping diagnostic')
            check.same(json.loads(err[len(prefix):]), value['result'], 'Logical result disagreement')
            check.scan(value, self.markers)
            check.ping_output(value)
        else:
            require(not err, 'Unexpected CLI stderr')
            if args[0] == 'history':
                check.history_envelope(value, args[1])
            else:
                check.success(value)
        return value

    def app(self, mode, data, *extra):
        d = self.directory
        check.private_copy(d)
        with self.child('App ' + mode, [self.args.dart, 'run', 'tool/interop.dart',
                                       mode, d, *map(str, extra)], APP) as p:
            receipt = line(p.stdout)
            if mode == 'busy':
                check.same(receipt, dict(event='busy', code='data_directory_busy', owner='none'),
                           'Wrong App busy outcome')
                self.log('busy', **{k: receipt[k] for k in ('owner', 'code')})
                saved = None
            else:
                saved = check.ready(receipt, data, mode)
                self.log('ready', pid=p.pid, phase=receipt['phase'], runs=len(receipt['history']))
                if mode == 'hold':
                    self.cli(check.DRAFT, 69)
                    send(p, 'release')
                release = line(p.stdout)
                check.released(release)
                self.log('Quit', pid=p.pid, receipt=release)
            require(p.communicate(timeout=60) == (b'', b'') and p.returncode == 0,
                    'Unexpected App output or exit')
            return saved

    def held_cli(self, data):
        with self.child('held runCli', [self.args.dart, 'run', 'tool/held_draft_list.dart',
                                        self.directory], CTL) as p:
            check.same(line(p.stderr), dict(ready=True, pid=p.pid, directory=str(self.directory)),
                       'Wrong CLI holder')
            self.log('ready', pid=p.pid)
            self.app('busy', data)
            send(p, 'release')
            out, err = p.communicate(timeout=60)
            require(not err and p.returncode == 0, 'CLI did not exit cleanly')
            check.draft(json.loads(out), data)
            self.log('closed', pid=p.pid)

    def rollback(self, baseline):
        self.run('beforeUpgradeCommit', [self.args.dart, 'run', 'tool/schema2_peer.dart',
                                         'rollback', self.directory], CORE)
        actual = snapshot(self.directory)
        check.same(actual, baseline, 'Pre-retry rollback mismatch')
        self.log('read-only before retry', version=actual['userVersion'],
                 snapshotSha256=sha256(canonical(actual).encode()).hexdigest())

    def reject(self, data):
        before = database_files(self.directory)
        require(before[''], 'Missing upgraded database')
        self.cli(check.DRAFT, 74, old=True)
        after = database_files(self.directory)
        self.log('unsupported_database_version', before=before, after=after)
        check.unchanged_files(before, after)
        check.draft(self.cli(check.DRAFT), data)

    def migrate(self, name, order, receipt, baseline, schema):
        folder = self.args.samples / name
        d = self.directory = self.args.copies / order / name
        if order in ('aot', 'control'):
            copy_closed(folder / 'original', d, receipt['sqlite'])
        check.original(d, name, receipt, baseline)
        self.log('schema 1', producer=name, order=order, commit=receipt['producer']['commit'],
                 snapshotSha256=sha256(canonical(baseline).encode()).hexdigest())
        data = dict(baseline['rows'], stored_connections=[], stored_selection=[(1, None)])
        if order == 'control':
            check.draft(self.cli(check.DRAFT, old=True), data)
            check.same(snapshot(d), baseline, 'Legacy control changed')
            return
        if order == 'app-first':
            self.app('hold', data)
        elif order == 'cli-first':
            self.held_cli(data)
        else:
            if order == 'rollback':
                self.rollback(baseline)
            check.draft(self.cli(check.DRAFT), data)
        verify_v2(d, baseline, schema)
        self.log('verified schema 2')
        if order in ('aot', 'cli-first'):
            self.app('read', data)
        else:
            check.draft(self.cli(check.DRAFT), data)
        self.markers = [v for p in data['stored_profiles'] for v in p[:3] if v]
        replay(self.args.cli, d, folder, invoke=self.cli)
        verify_v2(d, baseline, schema)
        self.log('replayed all History', runs=len(data['stored_runs']))
        if order == 'rollback':
            self.reject(data)
            verify_v2(d, baseline, schema)
        print('PASS', name, order, flush=True)

    def privacy(self, data):
        markers = [*PRIVATE_FIXTURE_MARKERS, check.HOST, check.NAME, *check.PRIVATE_HEX,
                   *HISTORICAL_TEXT]
        saved, = data['stored_connections']
        markers.append(saved[0])
        port = check.saved_port_pattern(saved[5]) if saved[2] == 'tcp' else None
        patterns = [re.compile(port)] if port else []
        check.scan_business(data, markers + patterns, ble=saved[2] == 'ble')
        markers.extend(p[i] for p in data['stored_profiles'] for i in (1, 2) if p[i])
        if data['stored_runs']:
            self.widget[str(self.directory)] = dict(history=check.links(data), forbidden=markers,
                                                    savedPortPattern=port)
        self.markers = markers + patterns + [p[0] for p in data['stored_profiles']]

    def history(self, data, legacy=None):
        page = self.cli(['history', 'list', '--json'])
        details = [self.cli(['history', 'show', '--id', r[0], '--json']) for r in check.ordered(data)]
        start = datetime.now(UTC)
        export = self.cli(['history', 'export'])
        end = datetime.now(UTC)
        comparable(export)
        require(start <= datetime.fromisoformat(export['exportedAt']) <= end, 'Stale export')
        check.projections(data, self.markers, page, details, export, legacy)
        check.same(check.state(self.directory), data, 'History changed storage')
        self.log('verified projections', runs=len(details),
                 exportDigest=sha256(canonical(comparable(export)).encode()).hexdigest())
        return details

    def tcp(self, name):
        d = self.directory = self.args.copies / 'app-first' / name
        prior = read(self.args.samples / name / 'history.json')
        legacy = {r['runId']: [r, detail] for r, detail in
                  zip(prior['page']['items'], prior['details'], strict=True)}
        before = check.state(d)
        created = self.cli(CREATE)
        profile = created['profile']['id']
        data = check.state(d)
        added = check.addition(before, data, 'stored_profiles', profile)
        require(created['committed'] is True and added[1:4] == ('fixture-ping', None, 'ping'),
                'Wrong new preset')
        with self.child('TCP fixture', [self.args.dart, 'run', 'tool/interop.dart', 'listen'], APP) as p:
            def observe(n, command='counts'):
                send(p, command)
                receipt = line(p.stdout)
                check.counts(receipt, n)
                self.log('observed TCP', receipt=receipt)

            ports = line(p.stdout)
            a, b = ports['a'], ports['b']
            require(ports['event'] == 'ready' and a != b and min(a, b) > 0, 'Invalid listeners')
            saved = self.app('save', data, a)
            data.update(stored_connections=[(saved, check.NAME, 'tcp', None, check.HOST, a, None)],
                        stored_selection=[(1, saved)])
            check.same(check.state(d), data, 'Wrong committed TCP selection')
            check.draft(self.cli(check.DRAFT), data)
            check.same(check.state(d), data, 'Draft read changed storage')
            observe(0)
            self.app('pending', data, a, saved)
            observe(0)
            self.privacy(data)
            self.history(data, legacy)
            args = ['datagram', 'ping', '--profile=' + profile, '--content-hex=003c3eff',
                    '--record', '--json']
            observe(0)
            self.cli(args, 64)
            check.same(check.state(d), data, 'Missing endpoint changed storage')
            observe(0)
            ping = self.cli([*args, '--tcp-host=' + check.HOST, '--tcp-port=' + str(b)])
            observe(1)
            recording = ping['recording']
            rid = recording['runId']
            after = check.state(d)
            row = check.addition(data, after, 'stored_runs', rid)
            require(row[3] == profile and len({rid, profile, saved}) == 3, 'Wrong Ping attribution')
            self.privacy(after)
            details = self.history(after, legacy)
            detail, = [v['run'] for v in details if v['run']['runId'] == rid]
            for field in ('result', 'cleanup'):
                check.same(ping[field], detail[field], 'Ping differs from History')
            self.app('pending', after, a, saved)
            check.same(check.state(d), after, 'Reopen changed storage')
            observe(1, 'stop')
            self.log('verified explicit Ping', before=len(data['stored_runs']),
                     after=len(after['stored_runs']), matchingPong=True, pending=True,
                     runSha256=sha256(rid.encode()).hexdigest())
            require(p.communicate(timeout=30) == (b'', b'') and p.returncode == 0, 'Listener exit')
        print('PASS', name, 'TCP, pending, one explicit recording, History', flush=True)

    def ble(self):
        pids = set()
        for suffix, fact, registrations in [('denied', 'checkRefused', []),
                                            ('check', 'checkReleased', [0]),
                                            ('ping', 'startedWithoutCheck', [1])]:
            mode = 'saved-ble-' + suffix
            d, receipt = closed_fixture(self.args.ble_evidence, mode)
            self.directory = d
            pid = receipt['fixturePid']
            require(pid not in pids and receipt['scenario'] == mode and receipt[fact] is True
                    and receipt['released'] is True and receipt['exited'] is True
                    and receipt['ports'] == receipt['pending'] == 0
                    and receipt['nativeConnectionAttempts'] == len(registrations)
                    and receipt['registeredRunsAtCreate'] == registrations,
                    'Invalid BLE receipt')
            pids.add(pid)
            data = check.state(d)
            saved, = data['stored_connections']
            require(saved[1:] == ('SAVED_PROCESS_NAME 设备', 'ble', None, None, None,
                                  '  SAVED_PROCESS_HINT 🛰️  ')
                    and sha256(saved[0].encode()).hexdigest() == receipt['savedIdSha256']
                    and data['stored_selection'] == [(1, saved[0])], 'Wrong BLE selection')
            check.same(receipt['runs'], {r[0]: r[1] for r in data['stored_runs']}, 'BLE run IDs')
            require(len(data['stored_runs']) == int(suffix == 'ping'), 'Wrong BLE recording count')
            self.privacy(data)
            out, err = self.run(mode, [self.args.dart, 'run', 'tool/ble_recorded_storage.dart',
                                       'reopen-saved', d], APP)
            require(not err, 'Unexpected BLE verifier stderr')
            check.same(json.loads(out), dict(passed=True, runs=receipt['runs'], storageClosed=True,
                                             savedVerified=True), 'BLE verification failed')
            check.scan_ble_log((self.args.ble_evidence / (mode + '.log')).read_text(),
                               [*self.markers, *receipt['presetIds'].values()], mode)
            self.log(mode, fixturePid=pid, registrations=registrations, runs=len(receipt['runs']))
            if suffix == 'ping':
                row, = data['stored_runs']
                require(row[3] == receipt['presetIds']['ping'] and len({saved[0], row[0], row[3]}) == 3,
                        'Wrong BLE attribution')
                self.app('inspect', data)
                self.history(data)
                check.scan(read(d / 'summary.json'), self.markers)
            check.same(check.state(d), data, 'BLE verification changed data')
        print('PASS BLE refusal, Check, saved Ping and History', flush=True)

    def widgets(self):
        self.directory = self.root
        expected = self.root / 'widget.json'
        for facts in self.widget.values():
            facts['privateBytes'] = check.PRIVATE_BYTES
            facts['privateNumericPattern'] = check.NUMERIC_ASSIGNMENT.pattern
            facts['forbidden'] = sorted(set(facts['forbidden']).union(check.PRIVATE_HEX, HISTORICAL_TEXT))
        expected.write_text(canonical(self.widget))
        inputs = {Path(p): check.state(Path(p)) for p in self.widget}
        out, err = self.run('widgets', [self.args.flutter, 'test', '--no-pub', '--concurrency=1',
                            '-r', 'expanded', '--dart-define=INTEROP_EXPECTED=' + str(expected),
                            '--dart-define=INTEROP_DIR=' + ':'.join(self.widget),
                            'test/interop_test.dart'], APP, timeout=240)
        require('+2: All tests passed!' in out, 'Real-store widget tests did not run')
        for path, data in inputs.items():
            facts = self.widget[str(path)]
            markers = facts['forbidden'] + [p[0] for p in data['stored_profiles']]
            if port := facts.get('savedPortPattern'):
                markers.append(re.compile(port))
            check.scan_log(out, markers, 'widget stdout')
            check.scan_log(err, markers, 'widget stderr')
            check.same(check.state(path), data, 'Widget changed committed data')
        self.log('widgets passed', stores=len(inputs))

    def execute(self):
        args = self.args
        manifest = args.samples / 'manifest.json'
        expected_digest = digest(manifest)
        inputs = read(manifest)
        require(hashes(args.samples) == inputs['sha256'], 'Invalid original digests')
        for name in PRODUCERS:
            check.private_copy(args.samples / name / 'original')
        archive = args.legacy_cli_dir.parents[1]
        compatibility = read(archive.parent.parent / 'schema-compatibility.json')
        cli_hash = verify_compatibility(compatibility, args.cli)
        self.legacy_cli_dir = self.prepare_legacy_cli(archive, inputs['samples']['dev2']['producer'])
        self.log('inputs', manifest=expected_digest, product=cli_hash, python=sys.executable,
                 pythonVersion=sys.version,
                 source=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip())
        self.run('copy', [sys.executable, '-B', ROOT / 'tool/schema1_samples.py', 'copy',
                          args.samples, '--destination', args.copies])
        fresh = self.root / 'fresh'
        fresh.mkdir()
        self.run('fresh', [args.dart, 'run', 'tool/schema2_peer.dart', 'open', fresh], CORE)
        schema = verify_v2(fresh)
        for name in PRODUCERS:
            baseline = read(args.samples / name / 'database.json')
            for order in ('control', 'app-first', 'cli-first', 'aot', 'rollback'):
                self.migrate(name, order, inputs['samples'][name], baseline, schema)
            forbidden = [v for p in baseline['rows']['stored_profiles'] for v in p[1:3] if v]
            self.widget[str(self.directory)] = dict(history=check.links(baseline['rows']),
                                                    forbidden=[check.NAME, check.HOST, *forbidden])
            self.tcp(name)
        self.ble()
        self.widgets()
        verify_compatibility(compatibility, args.cli)
        require(hashes(args.samples) == inputs['sha256'] and digest(manifest) == expected_digest,
                'Original evidence changed')
        self.log('complete', manifest=expected_digest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ('dart', 'flutter', 'cli'):
        parser.add_argument('--' + flag, type=executable, required=True)
    for flag in ('samples', 'copies', 'legacy-cli-dir', 'ble-evidence', 'evidence-root'):
        parser.add_argument('--' + flag, type=lambda s: Path(s).absolute(), required=True)
    args = parser.parse_args()
    roots = [args.samples, args.copies, args.legacy_cli_dir, args.ble_evidence, args.evidence_root]
    for i, path in enumerate(roots):
        require(path.resolve() == path and all(not path.is_relative_to(p)
                and not p.is_relative_to(path) for p in roots[:i]), 'Linked or overlapping roots')
    require(not args.copies.exists(), 'Use a fresh copy destination')
    args.evidence_root.mkdir(mode=0o700)
    Matrix(args).execute()
    print('PASS product matrix and real-store widgets', args.evidence_root)


if __name__ == '__main__':
    main()
