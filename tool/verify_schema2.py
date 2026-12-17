#!/usr/bin/env python3
"""Verify physical migration and History replay on unused schema1_samples.py copies."""
import argparse
from contextlib import closing
from datetime import UTC, datetime
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

from candidate_common import ROOT, digest
from check_schema_compatibility import database_files, rows
from schema1_samples import PRODUCERS, canonical, closed, comparable, hashes, require, snapshot
from smoke_cli import executable


def verify_v2(directory, baseline=None, expected_schema=None):
    path = directory / 'meshchan.sqlite'
    require(path.is_file(), 'Missing database after close')
    data = rows(directory, expected_version=2)
    with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)) as db:
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)]
                and not db.execute('PRAGMA foreign_key_check').fetchall(), 'Damaged schema 2')
        schema = db.execute('SELECT type, name, tbl_name, sql FROM sqlite_schema '
                            'ORDER BY type, name').fetchall()
        if expected_schema is not None:
            require(schema == expected_schema, 'Schema differs from fresh creation')
        require(not db.execute('SELECT * FROM stored_connections').fetchall()
                and db.execute('SELECT * FROM stored_selection').fetchall() == [(1, None)],
                'Unexpected initial connections or selection')
        if baseline is None:
            require(not any(data.values()), 'Unexpected business data in fresh database')
        else:
            columns = {t: [r[1] for r in db.execute(f'PRAGMA table_info({t})')] for t in data}
            require(columns == baseline['columns'] and canonical(data) == canonical(baseline['rows']),
                    'Legacy columns or business rows changed')
    return schema


def replay(cli, directory, folder, *, invoke=None):
    history = json.loads((folder / 'history.json').read_bytes())
    export = json.loads((folder / 'export.json').read_bytes())
    ids = [row['runId'] for row in history['page']['items']]
    queries = [['list', '--json'], *[['show', '--id', i, '--json'] for i in ids], ['export']]
    require(queries == history['queries'], 'Unexpected historical queries')
    for query, expected in zip(queries, [history['page'], *history['details'], export], strict=True):
        start = datetime.now(UTC)
        if invoke is None:
            process = subprocess.run([cli, '--data-dir', directory, 'history', *query],
                                     capture_output=True, check=True, timeout=60)
            actual = json.loads(process.stdout)
            if query == ['export']:
                closed(json.loads(process.stderr))
            else:
                require(not process.stderr, 'Unexpected History diagnostic')
        else:
            actual = invoke(['history', *query])
        end = datetime.now(UTC)
        if query == ['export']:
            instant = datetime.fromisoformat(actual['exportedAt'])
            require(start <= instant <= end, 'Stale export timestamp')
            actual, expected = comparable(actual), comparable(expected)
        else:
            closed(actual)
        require(canonical(actual) == canonical(expected), 'History mismatch on ' + query[0])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dart', type=executable, required=True)
    parser.add_argument('--cli', type=executable, required=True)
    parser.add_argument('--samples', type=Path, required=True)
    parser.add_argument('--copies', type=Path, required=True)
    args = parser.parse_args()
    samples, copies = args.samples.resolve(), args.copies.resolve()
    require(not copies.is_relative_to(samples), 'Use copies outside the evidence tree')
    manifest_path = samples / 'manifest.json'
    receipt = digest(manifest_path)
    manifest = json.loads(manifest_path.read_bytes())
    require(hashes(samples) == manifest['sha256'], 'Evidence digest mismatch')

    def peer(action, directory):
        subprocess.run([args.dart, 'run', 'tool/schema2_peer.dart', action, directory],
                       cwd=ROOT / 'packages/meshchan_core', check=True)

    with TemporaryDirectory() as temp:
        fresh = Path(temp).resolve()
        peer('open', fresh)
        schema = verify_v2(fresh)
        peer('open', fresh)
        verify_v2(fresh, expected_schema=schema)
        peer('exercise', fresh)
        verify_v2(fresh, expected_schema=schema)
        print('PASS fresh schema 2, reopen, connections and selection', flush=True)

    with TemporaryDirectory() as temp:
        empty = Path(temp).resolve()
        with closing(sqlite3.connect(empty / 'meshchan.sqlite')) as db:
            db.execute('PRAGMA user_version = 0')
        for _ in range(2):
            peer('open', empty)
            verify_v2(empty, expected_schema=schema)
        print('PASS empty v0 -> v2 and reopen', flush=True)

    # These are independent Core processes. The copy labels do not imply host acceptance.
    for name in PRODUCERS:
        folder = samples / name
        baseline = json.loads((folder / 'database.json').read_bytes())
        sample = manifest['samples'][name]
        for label, fault in [('app-first', None), ('rollback', 'rollback'), ('cli-first', 'partial')]:
            directory = copies / label / name
            path = directory / 'meshchan.sqlite'
            require(directory.resolve() == directory and path.is_file()
                    and all(not p.is_symlink() and p.stat().st_nlink == 1 for p in directory.iterdir())
                    and database_files(directory) == sample['sqlite'], 'Expected unused private copy')
            require(canonical(snapshot(directory)) == canonical(baseline), 'Wrong schema 1 input')
            if fault:
                peer(fault, directory)
                # The faulting owner has exited. No product open until read-only v1 proof.
                require(path.is_file() and canonical(snapshot(directory)) == canonical(baseline),
                        'Rollback did not restore the complete schema 1 baseline')
                print('PASS', name, fault, 'read-only v1 schema, integrity and rows', flush=True)
            for _ in range(2):
                peer('open', directory)
                verify_v2(directory, baseline, schema)
            print('PASS', name, label, 'v1 -> v2 and reopen', sample['counts'], flush=True)
            replay(args.cli, directory, folder)
            verify_v2(directory, baseline, schema)
            print('PASS', name, label, 'History list/show/export', flush=True)
            if not fault:
                peer('exercise', directory)
                verify_v2(directory, baseline, schema)
                print('PASS', name, 'connections and selection', flush=True)
    require(hashes(samples) == manifest['sha256'] and digest(manifest_path) == receipt,
            'Evidence changed')
    print('PASS original evidence and manifest', receipt)


if __name__ == '__main__':
    main()
