#!/usr/bin/env python3
"""Generate a schema-1 file with controlled dev.2 source, then open it with an explicitly checked consumer."""
import argparse
from contextlib import closing
import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tarfile

from candidate_common import ROOT, digest, product_inputs, write_json, versions
from smoke_cli import Checks, executable, nonempty_history_checks

BASELINE = 'e237be5c2fb9e4fd1cf2f2c26717582f34a5e757'
LEGACY_HARNESS = 'd70585f3b913967f3d4d98d0930486f88b678183'


def database_files(directory):
    """Record both presence and bytes of SQLite's recognized files, after close."""
    return {suffix: digest(path) if path.exists() else None
            for suffix in ('', '-wal', '-shm', '-journal')
            for path in [directory / ('meshchan.sqlite' + suffix)]}


def rows(directory, *, expected_version=1):
    uri = (directory / 'meshchan.sqlite').resolve().as_uri() + '?mode=ro'
    with closing(sqlite3.connect(uri, uri=True)) as db:
        version = db.execute('PRAGMA user_version').fetchone()[0]
        if version != expected_version:
            raise ValueError(f'Expected real database schema {expected_version}, got {version}')
        return {table: db.execute('SELECT * FROM ' + table + ' ORDER BY 1').fetchall()
                for table in ('stored_drafts', 'stored_profiles', 'stored_settings', 'stored_runs')}


def build_identity(inputs, cli):
    inventory = json.dumps(inputs, sort_keys=True).encode()
    bundle = cli.resolve().parent.parent
    libraries = {path.relative_to(bundle).as_posix(): digest(path)
                 for path in sorted((bundle / 'lib').rglob('*')) if path.is_file()}
    if not libraries:
        raise ValueError('Missing CLI runtime libraries')
    return dict(inputsSha256=hashlib.sha256(inventory).hexdigest(), cliSha256=digest(cli),
                runtimeLibrarySha256=libraries)


def build_products(base, dart, env):
    """Build only into unused paths, capturing inputs before compilation."""
    targets = [('cli', 'bin/meshctl.dart'), ('acceptance', 'tool/datagram_acceptance.dart')]
    if any(os.path.lexists(base / name) for name, _ in targets):
        raise ValueError('Use a new directory for the compatibility builds')
    inputs = product_inputs()
    for name, target in targets:
        subprocess.run([dart, 'build', 'cli', '--target=' + target, '--output=' + str(base / name)],
                       cwd=ROOT / 'apps/meshctl', env=env, check=True, timeout=600)
        if product_inputs() != inputs:
            raise ValueError('Product inputs changed during compilation')
        if name == 'cli':
            build = build_identity(inputs, base / 'cli/bundle/bin/meshctl')
    return inputs, build


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-directory', type=Path, required=True)
    parser.add_argument('--dart', type=executable, required=True)
    parser.add_argument('--expected-version', default='0.1.0-dev.3')
    parser.add_argument('--build-products', action='store_true',
                        help='Build fresh CLI and acceptance bundles for the Phase 2D interop matrix.')
    args = parser.parse_args()
    versions(expected_version=args.expected_version)
    base = args.build_directory.resolve()
    folder = base / 'schema-compatibility'
    folder.mkdir(exist_ok=False)
    old = folder / 'dev2-source'
    old.mkdir()
    # Keep the producer's development harness compatible with dev.2's
    # path-based transport factory. Only these two files overlay old source.
    overlays = ['apps/meshctl/tool/datagram_acceptance.dart',
                'apps/meshctl/test/support/datagram_acceptance_scenarios.dart']
    for commit, paths in ((BASELINE, []), (LEGACY_HARNESS, overlays)):
        archived = subprocess.check_output(['git', 'archive', commit, *paths], cwd=ROOT)
        with tarfile.open(fileobj=io.BytesIO(archived)) as tar:
            tar.extractall(old, filter='data')
    env = {**os.environ, 'PATH': '/usr/bin:/bin:/opt/homebrew/bin:' + os.environ.get('PATH', '')}
    # Legacy regression plans supply prebuilt bundles. Only an observed build
    # can attest to the source inventory used by the interop matrix.
    if args.build_products:
        inputs, build = build_products(base, args.dart, env)
    else:
        inputs, build = product_inputs(), None
    checks = Checks(env=env)
    checks.check('legacy locked resolution', [str(args.dart), 'pub', 'get', '--enforce-lockfile'], old, out='')
    legacy = folder / 'legacy database'
    checks.check('dev.2 controlled CLI/core recording', [str(args.dart), '--enable-asserts', 'run',
        'tool/datagram_acceptance.dart', '--recording-directory', str(legacy),
        '--expected-version', '0.1.0-dev.2', '--legacy-fixture'], old / 'apps/meshctl', out='')
    before = rows(legacy)
    if not all(before.values()) or before['stored_runs'][0][2] != '0.1.0-dev.2':
        raise ValueError('Legacy fixture lacks actual business data and old version')
    shutil.copytree(legacy, folder / 'original closed fixture')
    old_hash = digest(legacy / 'meshchan.sqlite')
    current = base / 'acceptance/bundle/bin/datagram_acceptance'
    checks.check(args.expected_version + ' AOT runCli/core records into schema-1 file',
        [str(current), '--recording-directory', str(legacy), '--expected-version', args.expected_version], folder, out='')
    product = base / 'cli/bundle/bin/meshctl'
    if build and build != build_identity(inputs, product):
        raise ValueError('CLI bundle changed after compilation')
    product_hash = build['cliSha256'] if build else digest(product)
    checks.check('new product business commit into legacy file', [str(product), '--data-dir', str(legacy),
        'draft', 'create', '--body=new ' + args.expected_version + ' 中文😀', '--json'], folder, out='')
    nonempty_history_checks(checks, 'schema compatibility', [str(product)], folder, legacy, args.expected_version)
    after = rows(legacy, expected_version=2)
    for table, existing in before.items():
        if any(row not in after[table] for row in existing):
            raise ValueError('Upgrade changed old row bytes/IDs/revision/times/configuration: ' + table)
    if len(after['stored_runs']) != len(before['stored_runs']) + 3:
        raise ValueError('Unexpected recording count')
    if any(row[2] != args.expected_version for row in after['stored_runs'] if row not in before['stored_runs']):
        raise ValueError('New run appVersion mismatch')
    rejected = []
    for name in ('future', 'corrupt'):
        target = folder / name
        target.mkdir()
        path = target / 'meshchan.sqlite'
        if name == 'future':
            shutil.copy2(legacy / path.name, path)
            with closing(sqlite3.connect(path)) as db:
                db.execute('PRAGMA user_version=3')
        else:
            path.write_bytes(b'controlled corrupt database\x00')
        previous = database_files(target)
        def failure(value):
            data = json.loads(value)
            expected = 'unsupported_database_version' if name == 'future' else 'database_corrupt'
            if data['failure']['code'] != expected:
                raise ValueError('Wrong schema rejection')
        checks.check('preserve rejected ' + name, [str(product), '--data-dir', str(target),
            'draft', 'list', '--json'], folder, code=74, out='', validate=failure)
        if database_files(target) != previous:
            raise ValueError('Rejected original database or SQLite sidecars changed')
        rejected.append({'fixture': name, 'sha256BeforeAndAfter': previous[''],
                         'sqliteFilesBeforeAndAfter': previous})
    if inputs != product_inputs():
        raise ValueError('Product inputs changed during compatibility checks')
    if build and build != build_identity(inputs, product):
        raise ValueError('CLI bundle changed during compatibility checks')
    if not build and digest(product) != product_hash:
        raise ValueError('CLI changed during compatibility checks')
    write_json(base / 'schema-compatibility.json', {'status': 'PASS',
        'processPath': env['PATH'], 'dartExecutable': str(args.dart),
        'baselineCommit': BASELINE, 'baselineProductionSource': 'git archive; no production overlay',
        'legacyHarnessCommit': LEGACY_HARNESS,
        'harnessOverlays': {p: digest(old / p) for p in overlays},
        'productCliSha256': product_hash,
        'productBuild': build, 'productCompilationInputHashes': inputs, 'oldDatabaseSha256': old_hash,
        'originalClosedFixture': str(folder / 'original closed fixture'),
        'newDatabaseSha256': digest(legacy / 'meshchan.sqlite'),
        'oldUserVersion': 1, 'newUserVersion': 2, 'preservedTables': list(before),
        'oldAppVersion': '0.1.0-dev.2', 'newAppVersion': args.expected_version,
        'recoveryRetention': 'No residual rows; limit 1000. Existing recovery/retention suites remain the separate contract gate.',
        'rejections': rejected, 'checks': checks.records,
        'verifiedUtc': datetime.datetime.now(datetime.timezone.utc).isoformat()})


if __name__ == '__main__':
    main()
