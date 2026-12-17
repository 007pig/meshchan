#!/usr/bin/env python3
"""Produce, replay, or copy closed schema-1 databases for Phase 2D."""
import argparse
from contextlib import closing
from datetime import datetime, timedelta
import io
import json
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

from candidate_common import ROOT, digest, write_json
from check_schema_compatibility import BASELINE, LEGACY_HARNESS, database_files, rows
from smoke_cli import executable

PR79 = '12c644769e2afcdec15f9b1949694031ba19f3eb'
PRODUCERS = {'dev2': (BASELINE, '0.1.0-dev.2'), 'pr79': (PR79, '0.1.0-rc.1')}
HARNESS = ['apps/meshctl/tool/datagram_acceptance.dart',
           'apps/meshctl/test/support/datagram_acceptance_scenarios.dart']
BODY = 'legacy 中文😀\r\nbody'
HISTORICAL_TEXT = ('synthetic-1b8', 'PRIVATE_CHAT')
# Send, bounded Listen and the ordinary chat frame received during Listen.
HISTORICAL_PAYLOADS = ('0011133C3E80FF', '001180FF', b'PRIVATE_CHAT'.hex())


def hex_dump_pattern(markers):
    pairs = (bytes.fromhex(marker).hex(' ').split() for marker in markers)
    return re.compile(r'\b(?:' + '|'.join(r'\s+'.join(row) for row in pairs) + r')\b', re.I)


HISTORICAL_DUMP = hex_dump_pattern(HISTORICAL_PAYLOADS)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def extract_source(source, name):
    commit, _ = PRODUCERS[name]
    harness = LEGACY_HARNESS if commit == BASELINE else commit
    source.mkdir()
    archives = [[commit]]
    if commit == BASELINE:
        archives.append([harness, *HARNESS])
    for args in archives:
        data = subprocess.check_output(['git', 'archive', *args], cwd=ROOT, timeout=60)
        with tarfile.open(fileobj=io.BytesIO(data)) as archive:
            archive.extractall(source, filter='data')
    return harness


def prepare(source, name, dart):
    commit, version = PRODUCERS[name]
    harness = extract_source(source, name)
    subprocess.run([dart, 'pub', 'get', '--enforce-lockfile'], cwd=source, check=True,
                   stdout=subprocess.DEVNULL)
    return dict(commit=commit, appVersion=version, harnessCommit=harness,
                harness={p: digest(source / p) for p in HARNESS},
                lockfile=digest(source / 'pubspec.lock'))


def invoke(source, command):
    raw = subprocess.check_output(command, cwd=source / 'apps/meshctl')
    return raw, json.loads(raw)


def closed(value):
    require(value['exitCode'] == 0 and value['storageClose']['state'] == 'closed',
            'Expected successful CLI close')


def produce(source, directory, name, dart):
    version = PRODUCERS[name][1]
    command = [dart, '--enable-asserts', 'run', 'tool/datagram_acceptance.dart',
               '--recording-directory', str(directory), '--expected-version', version]
    commands = [command + ['--legacy-fixture'],
                [dart, 'run', 'bin/meshctl.dart', '--data-dir', str(directory),
                 'profile', 'create', '--name=fixture send', '--port-hint=/synthetic/' + name,
                 '--operation=send', '--send-channel=3', '--route-descriptor=1',
                 '--path-hex=A7', '--data-type=4660', '--task-timeout=5', '--json']]
    if name == 'pr79':
        commands.append(command)
    ids = []
    for args in commands:
        _, report = invoke(source, args)
        if 'profile' in args:
            closed(report)
        else:
            require(report['passed'] is True and report['closedBeforeReport'] is True
                    and Path(report['databaseDirectory']).resolve() == directory
                    and report['appVersion'] == version and report['runIds'],
                    'Incomplete recording')
            ids.extend(report['runIds'])
    return dict(commands=commands, runIds=ids)


def snapshot(directory):
    data = rows(directory)
    uri = (directory / 'meshchan.sqlite').as_uri() + '?mode=ro'
    with closing(sqlite3.connect(uri, uri=True)) as db:
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)]
                and not db.execute('PRAGMA foreign_key_check').fetchall(), 'Damaged database')
        schema = db.execute('SELECT type, name, tbl_name, sql FROM sqlite_schema '
                            'ORDER BY type, name').fetchall()
        columns = {t: [r[1] for r in db.execute(f'PRAGMA table_info({t})')] for t in data}
    return dict(userVersion=1, schema=schema, columns=columns, rows=data)


def validate(data, name, ids):
    def records(table):
        return [dict(zip(data['columns'][table], row, strict=True)) for row in data['rows'][table]]

    require(all(data['rows'].values()), 'Empty business table')
    profiles = {p['id']: p for p in records('stored_profiles')}
    settings, = records('stored_settings')
    runs = records('stored_runs')
    require([d['body'] for d in records('stored_drafts')] == [BODY], 'Draft text changed')
    default = profiles.get(settings['default_profile_id'])
    require(default and default['name'] == 'legacy send' and default['operation'] == 'send'
            and default['port_hint'] is None, 'Missing default preset')
    require(any(p['name'] == 'fixture send' and p['port_hint'] == '/synthetic/' + name
                and p['operation'] == 'send' for p in profiles.values()), 'Missing exact port hint')
    require(len(runs) < settings['diagnostic_history_limit']
            and sorted(ids) == [r['run_id'] for r in runs], 'Incomplete recording set')
    for run in runs:
        require(run['app_version'] == PRODUCERS[name][1] and run['record_state'] == 'settled'
                and run['logical_ended_at_us'] is not None and run['result_json']
                and run['recovered_at_us'] is None and run['recovery_reason'] is None,
                'Wrong producer or unsettled run')
        preset = profiles.get(run['profile_id'])
        require(preset and preset['operation'] == run['operation'], 'Broken preset link')
    require(name != 'pr79' or any(r['operation'] == 'listen' for r in runs),
            'Missing PR #79 listen recording')
    return sorted(runs, key=lambda r: (r['prepared_at_us'], r['run_id']), reverse=True)


def canonical(value):
    # JSON comparison preserves the distinction between false, 0, and null.
    return json.dumps(value, sort_keys=True)


def safe(value, profiles):
    forbidden = {'profileId', 'profileName', 'portHint', 'payload', 'content', 'port',
                 'portPath', 'path', 'pathHex', 'payloadHex', 'runNonce', 'senderTestId',
                 'targetTestId', 'localTestId', 'peerTestId'}

    def walk(item):
        if isinstance(item, dict):
            require(not forbidden.intersection(item), 'Private History field')
            for child in item.values():
                walk(child)
        elif isinstance(item, str):
            require(item.upper() != 'A7', 'Raw route path')
            require(not HISTORICAL_DUMP.search(item), 'Private History value')
        elif isinstance(item, list):
            for child in item:
                walk(child)

    walk(value)
    markers = [*HISTORICAL_TEXT, *HISTORICAL_PAYLOADS, BODY]
    markers.extend(v for p in profiles for v in p[:3] if v)
    encoded = json.dumps(value, ensure_ascii=False).lower()
    require(not any(json.dumps(m, ensure_ascii=False)[1:-1].lower() in encoded
                    for m in markers), 'Private History value')


def comparable(export):
    require(set(export) == {'diagnosticSummaryFormatVersion', 'exportedAt', 'runs'}
            and canonical(export['diagnosticSummaryFormatVersion']) == '1' and export['runs'],
            'Invalid export envelope')
    instant = export['exportedAt']
    require(datetime.strptime(instant, '%Y-%m-%dT%H:%M:%S.%fZ').strftime(
        '%Y-%m-%dT%H:%M:%S.%fZ') == instant, 'Expected UTC microseconds')
    return {k: v for k, v in export.items() if k != 'exportedAt'}


def history(source, directory, dart, runs, profiles, version):
    ids = [r['run_id'] for r in runs]
    prefix = [dart, 'run', 'bin/meshctl.dart', '--data-dir', str(directory), 'history']
    queries = [['list', '--json'], *[['show', '--id', i, '--json'] for i in ids], ['export']]
    results = []
    for query in queries:
        process = subprocess.run(prefix + query, cwd=source / 'apps/meshctl',
                                 capture_output=True, check=True)
        result = json.loads(process.stdout)
        if query == ['export']:
            metadata = json.loads(process.stderr)
            safe(metadata, profiles)
            closed(metadata)
        else:
            closed(result)
        safe(result, profiles)
        results.append(result)
    page, *details, export = results
    comparable(export)
    for group in [page['items'], [d['run'] for d in details], export['runs']]:
        require([r['runId'] for r in group] == ids and all(r['appVersion'] == version for r in group),
                'History order, IDs, or producer mismatch')
        for item, row in zip(group, runs, strict=True):
            for key, column in [('preparedAt', 'prepared_at_us'),
                                ('logicalEndedAt', 'logical_ended_at_us')]:
                instant = datetime(1970, 1, 1) + timedelta(microseconds=row[column])
                require(item[key] == instant.strftime('%Y-%m-%dT%H:%M:%S.%fZ'), 'Run time changed')
    for item, row in zip(export['runs'], runs, strict=True):
        for key in ['configuration', 'result', 'cleanup']:
            require(canonical(item[key]) == canonical(json.loads(row[key + '_json'])),
                    'Export changed recorded facts')
    return dict(queries=queries, page=page, details=details), process.stdout


def copy_closed(original, target, files):
    require(files[''] and database_files(original) == files, 'Original SQLite digest mismatch')
    shutil.copytree(original, target)
    require(database_files(target) == files, 'Incomplete SQLite copy')


def hashes(root):
    return {str(p.relative_to(root)): digest(p) for p in sorted(root.rglob('*'))
            if p.is_file() and p != root / 'manifest.json'}


def exercise(root, name, dart, previous=None):
    folder = root / name
    original = folder / 'original'
    with TemporaryDirectory() as temp:
        work = Path(temp).resolve()
        source = work / 'source'
        identity = prepare(source, name, dart)
        if previous is None:
            folder.mkdir()
            receipt = produce(source, original, name, dart)
            files = database_files(original)
        else:
            require(identity == previous['producer'], 'Producer mismatch')
            receipt = previous['recording']
            files = previous['sqlite']
        inspect = work / 'inspect'
        reader = work / 'reader'
        copy_closed(original, inspect, files)
        before = snapshot(inspect)
        runs = validate(before, name, receipt['runIds'])
        copy_closed(original, reader, files)
        output, raw = history(source, reader, dart, runs, before['rows']['stored_profiles'],
                              identity['appVersion'])
        require(snapshot(reader) == before, 'History reopen changed schema or rows')
        for filename, value in [('database.json', before), ('history.json', output)]:
            path = folder / filename
            if previous is None:
                write_json(path, value)
            else:
                require(canonical(json.loads(path.read_bytes())) == canonical(value),
                        'Baseline mismatch: ' + filename)
        path = folder / 'export.json'
        if previous is None:
            path.write_bytes(raw)
        else:
            require(canonical(comparable(json.loads(path.read_bytes()))) ==
                    canonical(comparable(json.loads(raw))), 'Export mismatch')
        require(database_files(original) == files, 'Original changed')
        return dict(producer=identity, recording=receipt, sqlite=files,
                    counts={t: len(v) for t, v in before['rows'].items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['generate', 'verify', 'copy'])
    parser.add_argument('root', type=Path)
    parser.add_argument('--dart', type=executable)
    parser.add_argument('--destination', type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    if args.action == 'copy':
        if not args.destination or args.destination.resolve().is_relative_to(root):
            parser.error('Supply a new --destination outside the evidence directory')
    elif not args.dart:
        parser.error('Supply --dart for generation and verification')
    dart = str(args.dart)
    path = root / 'manifest.json'
    if args.action == 'generate':
        root.mkdir()
        samples = {n: exercise(root, n, dart) for n in PRODUCERS}
        write_json(path, dict(samples=samples, sha256=hashes(root), python=sys.executable,
                              pythonVersion=sys.version, sqliteVersion=sqlite3.sqlite_version,
                              dart=dart, dartVersion=subprocess.check_output(
                                  [dart, '--version'], text=True).strip()))
    else:
        manifest = json.loads(path.read_bytes())
        require(hashes(root) == manifest['sha256'], 'Evidence digest mismatch')
        if args.action == 'copy':
            args.destination.mkdir()
        for name in PRODUCERS:
            sample = manifest['samples'][name]
            if args.action == 'copy':
                for order in ['app-first', 'cli-first', 'rollback']:
                    copy_closed(root / name / 'original', args.destination / order / name,
                                sample['sqlite'])
            else:
                require(exercise(root, name, dart, sample) == sample, 'Sample receipt mismatch')
        require(hashes(root) == manifest['sha256'], 'Evidence changed')
    print(args.action, 'PASS', path)


if __name__ == '__main__':
    main()
