"""Small shared checks for the Phase 1C local candidate, not a release service."""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import tarfile

from product_identity import apple_short_version

ROOT = Path(__file__).resolve().parents[1]
TARGET_VERSION = '0.1.0-dev.3'
MEMBERS = ('packages/meshcore_link', 'packages/meshchan_core', 'apps/meshctl')
REQUIRED_GATES = ('pub-get', 'generate', 'schema', 'generated-diff', 'format', 'analyze',
                  'python-tests', 'core-tests', 'cli-tests', 'link-tests',
                  'cli-build', 'observation-build', 'acceptance-build', 'smoke', 'diff-check')


def digest(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def write_json(path, value):
    Path(path).write_text(json.dumps(value, indent=2) + '\n')


def dart_sdk_directory(dart):
    """Find an installed SDK, accepting its binary or the standard Flutter launcher."""
    executable = Path(dart).expanduser().resolve(strict=True)
    sdk = executable.parent.parent
    markers = ('LICENSE', 'version', 'include/dart_api.h', 'lib/core/core.dart')
    def installed(folder):
        return all((folder / name).is_file() for name in markers)
    if installed(sdk):
        return sdk
    # Homebrew's dart symlink resolves to Flutter's launcher, not SDK/bin/dart.
    # A framework LICENSE alone must never qualify that root as the Dart SDK.
    bundled = executable.parent / 'cache/dart-sdk'
    if (executable.name in ('dart', 'dart.bat')
            and (executable.parent / 'internal/shared.sh').is_file()
            and (bundled / 'bin/dart').is_file() and installed(bundled)):
        return bundled.resolve()
    raise ValueError('Cannot locate an installed Dart SDK; use its bin/dart or the standard Flutter dart launcher: ' + str(dart))


def versions(root=ROOT, expected_version=TARGET_VERSION, *, app_build=None):
    """Validate independent manifest facts; the default remains the 1C contract."""
    apple_short_version(expected_version)
    if app_build is not None and (type(app_build) is not int or app_build <= 0):
        raise ValueError('Expected app build must be a positive integer')
    def required(pattern, text, label):
        match = re.search(pattern, text, re.M)
        if match is None:
            raise ValueError('Missing or malformed version field: ' + label)
        return match[1]

    result = {}
    texts = {}
    members = MEMBERS + (('apps/meshchan_app',) if app_build is not None else ())
    for member in members:
        value = (root / member / 'pubspec.yaml').read_text()
        name = required(r'^name: (\S+)$', value, member + ' name')
        version = required(r'^version: (\S+)$', value, member + ' version')
        expected = expected_version + (f'+{app_build}' if member == 'apps/meshchan_app' else '')
        if version != expected:
            raise ValueError('Member version mismatch: ' + name)
        result[name] = version
        texts[name] = value
    constraints = [('meshchan_core', 'meshcore_link'),
                   ('meshctl', 'meshchan_core'), ('meshctl', 'meshcore_link')]
    if app_build is not None:
        constraints += [('meshchan_app', 'meshchan_core'), ('meshchan_app', 'meshcore_link')]
    for owner, dependency in constraints:
        if required(r'^  ' + dependency + r': (\S+)$', texts[owner], owner + ' constraint ' + dependency) != '^' + expected_version:
            raise ValueError('Internal constraint mismatch: ' + owner)
    constant = (root / 'apps/meshctl/lib/src/version.dart').read_text()
    if required(r"const String meshctlVersion = '([^']+)';", constant, 'CLI constant') != expected_version:
        raise ValueError('CLI constant version mismatch')
    if app_build is not None:
        fallback = (root / 'apps/meshchan_app/lib/runtime/build_version.dart').read_text()
        for name, value in [('appBuildName', expected_version), ('appBuildNumber', str(app_build))]:
            if required(r"const String " + name + r" = '([^']+)';", fallback, name) != value:
                raise ValueError('App fallback version mismatch: ' + name)
    return result


def product_inputs(root=ROOT):
    files = [root / p for p in ('pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml')]
    for member in MEMBERS:
        files.append(root / member / 'pubspec.yaml')
        files.extend(p for p in (root / member / 'lib').rglob('*') if p.is_file())
        for config in ('build.yaml', 'dart_defines.json'):
            if (root / member / config).exists():
                files.append(root / member / config)
    files.extend(p for p in (root / 'apps/meshctl/bin').rglob('*') if p.is_file())
    return {str(p.relative_to(root)): digest(p) for p in sorted(set(files))}


def schema_snapshot(root=ROOT):
    """Track the source being built, including a historical dev.3 checkout."""
    database = root / 'packages/meshchan_core/lib/src/storage/database.dart'
    version = re.search(r'^const databaseSchemaVersion = ([1-9][0-9]*);$', database.read_text(), re.M)
    if not version:
        raise ValueError('Missing physical database schema version')
    name = f'packages/meshchan_core/drift_schemas/drift_schema_v{version[1]}.json'
    if not (root / name).is_file():
        raise ValueError('Missing production schema snapshot: ' + name)
    return name


def verification_inputs(root=ROOT):
    files = []
    for folder in ('tool', 'apps/meshctl/tool', 'apps/meshctl/test',
                   'packages/meshchan_core/test', 'packages/meshchan_core/tool',
                   'packages/meshcore_link/test', 'packages/meshcore_link/example'):
        files.extend(p for p in (root / folder).rglob('*')
                     if p.is_file() and p.suffix in ('.py', '.dart', '.yaml', '.json'))
    files.extend(root / p for p in ('.github/workflows/ci.yml',
        'apps/meshctl/dart_test.yaml', 'packages/meshchan_core/dart_test.yaml'))
    files.extend((root / 'packages/meshchan_core/drift_schemas').glob('drift_schema_v*.json'))
    return {str(p.relative_to(root)): digest(p) for p in sorted(set(files)) if p.exists()}


def inventory(folder):
    result = {}
    for path in sorted(folder.rglob('*')):
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise ValueError('Unsupported runtime member: ' + str(path))
        if path.is_file():
            result[str(path.relative_to(folder))] = {
                'sha256': digest(path), 'size': path.stat().st_size,
                'mode': stat.S_IMODE(path.stat().st_mode),
            }
    return result


def validate_runtime(files):
    if 'bin/meshctl' not in files or not files['bin/meshctl']['mode'] & 0o111:
        raise ValueError('Missing executable or execute permission')
    for component in ('serialport', 'sqlite3'):
        if not any(component in name.lower() and item['size'] > 0 for name, item in files.items()):
            raise ValueError('Missing native asset: ' + component)
    if any(re.search(r'(\.sqlite|\.db|\.wal|\.shm|\.owner|\.py|\.dart)$', p) for p in files):
        raise ValueError('Unexpected non-runtime asset')


def verify_sums(folder):
    sums = {}
    for line in (folder / 'SHA256SUMS').read_text().splitlines():
        value, name = line.split('  ', 1)
        path = PurePosixPath(name)
        if (not re.fullmatch(r'[0-9a-f]{64}', value) or path.is_absolute()
                or '..' in path.parts or str(path) != name or name in sums
                or name == 'SHA256SUMS' or digest(folder / name) != value):
            raise ValueError('Invalid member checksum')
        sums[name] = value
    if set(sums) != set(inventory(folder)) - {'SHA256SUMS'}:
        raise ValueError('Checksum file set differs')


def validate_gate(record, root=ROOT):
    if record['productCompilationInputHashes'] != product_inputs(root):
        raise ValueError('Product compilation inputs changed after validation')
    if record['verificationInputHashes'] != verification_inputs(root):
        raise ValueError('Acceptance tools changed after validation')
    for name, value in record.get('nativeHookEvidenceHashes', {}).items():
        if digest(root / name) != value:
            raise ValueError('Native hook/package-resolution evidence changed: ' + name)
    effective = {gate['name']: gate for gate in record['gates']}
    for name in REQUIRED_GATES:
        gate = effective.get(name)
        if not gate or gate.get('status') != 'PASS' or gate.get('exitCode') != 0:
            raise ValueError('Required gate missing or failed: ' + name)
        if digest(Path(record['directory']) / gate['log']) != gate['logSha256']:
            raise ValueError('Gate log changed: ' + name)
    versions(root)


def production_closure(graph, roots=('meshctl',)):
    """Follow declared production edges, including hook helpers; keep 1C defaults."""
    packages = {p['name']: p for p in graph['packages']}
    if len(packages) != len(graph['packages']):
        raise ValueError('Duplicate dependency graph node')
    first_party = {p['name'] for p in graph['packages'] if p.get('source') in ('root', 'workspace')}
    first_party.add('meshctl')
    visited = set()
    def visit(name):
        if name in visited:
            return
        if name not in packages:
            raise ValueError('Missing production dependency node: ' + name)
        visited.add(name)
        for dependency in packages[name].get('directDependencies', []):
            visit(dependency)
    if not roots:
        raise ValueError('At least one production root is required')
    for root in roots:
        visit(root)
    return packages, visited, first_party


def original_notices(folder):
    files = sorted(p for p in folder.iterdir() if p.is_file() and
                   p.name.upper().startswith(('LICENSE', 'COPYING', 'NOTICE')))
    if not files:
        raise ValueError('Missing original production notice: ' + str(folder))
    return files


def extract_verified(archive, archive_hash, destination, top, expected):
    """Inspect exact names/types/modes before extracting any archive member."""
    if digest(archive) != archive_hash:
        raise ValueError('Archive bytes changed')
    expected_files = {top + '/' + name: item for name, item in expected.items()}
    expected_dirs = {top}
    for name in expected_files:
        expected_dirs.update(str(p) for p in PurePosixPath(name).parents if str(p) != '.')
    with tarfile.open(archive, 'r:gz') as tar:
        names, files, dirs = set(), set(), set()
        for member in tar.getmembers():
            path = PurePosixPath(member.name)
            if (member.name != str(path) or path.is_absolute() or '..' in path.parts
                    or member.name in names or not (member.isfile() or member.isdir())):
                raise ValueError('Unsafe or duplicate archive member')
            names.add(member.name)
            if member.isfile():
                files.add(member.name)
                wanted = expected_files.get(member.name)
                if (wanted is None or member.mode != wanted['mode'] or member.size != wanted['size']
                        or hashlib.sha256(tar.extractfile(member).read()).hexdigest() != wanted['sha256']):
                    raise ValueError('Archive member bytes/mode/size mismatch')
            else:
                dirs.add(member.name)
        if files != set(expected_files) or dirs != expected_dirs:
            raise ValueError('Archive member set differs')
        tar.extractall(destination, filter='data')
    extracted = destination / top
    if inventory(extracted) != expected:
        raise ValueError('Extracted file inventory differs')
    return extracted
