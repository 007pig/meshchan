#!/usr/bin/env python3
"""Build the staged, distinctly signed 2C.4 engineering app without launching it."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[4]
FLUTTER = Path('/opt/homebrew/share/flutter/bin/flutter')
APP = Path('apps/meshchan_app')
CAPACITY = (
    'tool/ble_capacity/main.dart',
    'org.meshchan.ble.capacity',
    'Meshchan BLE Capacity',
    'The Meshchan BLE Capacity harness uses Bluetooth only for an '
    'explicitly authorized Companion checkpoint.',
)
CHANNEL_AUDIT = (
    'tool/ble_capacity/stock_channel_audit.dart',
    'org.meshchan.ble.channelaudit',
    'Meshchan BLE Channel Audit',
    'The Meshchan BLE Channel Audit uses Bluetooth to read the selected Companion channel.',
)
PLUGIN = Path('third_party/bluetooth_low_energy_darwin')
SOURCE_SCOPES = (APP, Path('apps/meshctl'), Path('packages'), PLUGIN)
VERSION_SOURCES = {
    'tool/check_product_version.py', 'tool/candidate_common.py', 'tool/product_identity.py',
}
SOURCE_FILES = {'analysis_options.yaml', 'pubspec.yaml', 'pubspec.lock'} | VERSION_SOURCES


def run(args, cwd=ROOT, capture=False, **kwargs):
    return subprocess.run(
        args, cwd=cwd, check=True, stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None, **kwargs,
    ).stdout


def digest(path):
    with path.open('rb') as data:
        return hashlib.file_digest(data, 'sha256').hexdigest()


def staged_sources(staged, entrypoint):
    paths = run(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], capture=True)
    files = set()
    for raw in paths.split(b'\0'):
        if not raw:
            continue
        relative = Path(raw.decode())
        if relative.as_posix() not in SOURCE_FILES and not any(relative.is_relative_to(scope) for scope in SOURCE_SCOPES):
            continue
        source = ROOT / relative
        if source.is_symlink():
            raise ValueError(f'Unexpected symlink in source input: {relative}')
        if not source.is_file():
            continue
        destination = staged / relative
        destination.parent.mkdir(exist_ok=True, parents=True)
        shutil.copy2(source, destination)
        files.add(relative)
    for required in (
        Path('pubspec.lock'), APP / entrypoint, APP / 'macos/Runner/Info.plist',
        PLUGIN / 'MESHCHAN_SOURCE.md', *sorted(map(Path, VERSION_SOURCES)),
    ):
        if required not in files:
            raise ValueError(f'Missing engineering source input: {required}')
    return sorted(files)


def engineering_bundle(staged, output, bundle_id, product_name, usage_description):
    # Keep the normal Runner's version/source gates intact during Xcode build.
    # Only the copied engineering bundle receives a separate privacy identity.
    source = staged / APP / 'build/macos/Build/Products/Release/Meshchan.app'
    app = output / f'{product_name}.app'
    run(['/usr/bin/ditto', source, app])
    path = app / 'Contents/Info.plist'
    plist = plistlib.loads(path.read_bytes())
    if plist['CFBundleIdentifier'] != 'org.meshchan.meshchan':
        raise ValueError('Unexpected staged Runner identity.')
    plist.update(
        CFBundleIdentifier=bundle_id,
        CFBundleName=product_name,
        CFBundleDisplayName=product_name,
        NSBluetoothAlwaysUsageDescription=usage_description,
    )
    path.write_bytes(plistlib.dumps(plist))
    run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier', bundle_id,
         '--preserve-metadata=entitlements', app])
    return app


def build(output, profile=CAPACITY):
    entrypoint, bundle_id, product_name, usage_description = profile
    if not output.is_absolute() or output.exists() or output.is_symlink():
        raise ValueError('Use a new absolute output directory.')
    if sys.version_info[:2] < (3, 15) or sys.version_info.releaselevel != 'final':
        raise ValueError('Use the verified installed stable Python 3.15 or newer.')
    if not FLUTTER.is_file():
        raise ValueError('The repository Flutter SDK is unavailable.')
    output.mkdir(mode=0o700)
    staged = output / 'workspace'
    files = staged_sources(staged, entrypoint)
    manifest = output / 'source-files.sha256'
    manifest.write_text(''.join(f'{digest(staged / name)}  {name.as_posix()}\n' for name in files))
    plugin_hash = hashlib.sha256()
    for name in files:
        if name.is_relative_to(PLUGIN):
            plugin_hash.update(f'{digest(staged / name)}  {name.as_posix()}\n'.encode())
    flutter = run([FLUTTER, '--version', '--machine'], cwd=staged, capture=True, text=True)
    flutter_id = json.loads(flutter)
    run([FLUTTER, 'pub', 'get', '--enforce-lockfile'], cwd=staged)
    if digest(staged / 'pubspec.lock') != digest(ROOT / 'pubspec.lock'):
        raise ValueError('The staged locked dependency set changed.')
    run([FLUTTER, 'build', 'macos', '--release', '--no-pub', '--target', entrypoint], cwd=staged / APP)
    app = engineering_bundle(staged, output, bundle_id, product_name, usage_description)
    contents = app / 'Contents'
    plist = plistlib.loads((contents / 'Info.plist').read_bytes())
    if plist['CFBundleIdentifier'] != bundle_id or not plist.get('NSBluetoothAlwaysUsageDescription'):
        raise ValueError('Wrong built engineering identity or Bluetooth usage string.')
    executable = contents / 'MacOS' / plist['CFBundleExecutable']
    dart_app = contents / 'Frameworks/App.framework/App'
    registrant = staged / APP / 'macos/Flutter/GeneratedPluginRegistrant.swift'
    if 'BluetoothLowEnergyDarwinPlugin.register' not in registrant.read_text():
        raise ValueError('Controlled Darwin plugin is absent from the Runner registrant.')
    linkage = run(['/usr/bin/otool', '-L', executable], capture=True, text=True)
    symbol = run(['/usr/bin/nm', executable], capture=True, text=True)
    if 'CoreBluetooth' not in linkage or 'MeshchanBleChannel' not in symbol:
        raise ValueError('CoreBluetooth linkage or the controlled native BLE channel is absent.')
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', '--all-architectures', app])
    signature = run(['/usr/bin/codesign', '-dvv', app], capture=True, text=True)
    if 'Signature=adhoc' not in signature or f'Identifier={bundle_id}' not in signature.splitlines():
        raise ValueError('Expected the distinct local ad hoc engineering signature.')
    entitlements = run(['/usr/bin/codesign', '-d', '--entitlements', ':-', app], capture=True, text=True)
    if 'com.apple.security.app-sandbox' in entitlements:
        raise ValueError('The engineering bundle must use the existing unsandboxed signing route.')
    (output / 'signature.txt').write_text(signature)
    (output / 'linkage.txt').write_text(linkage)
    (output / 'entitlements.txt').write_text(entitlements)
    result = {
        'bundleId': bundle_id,
        'entrypoint': entrypoint,
        'sourceBase': run(['git', 'rev-parse', 'HEAD'], capture=True, text=True).strip(),
        'sourceManifestSha256': digest(manifest),
        'darwinBackendSha256': plugin_hash.hexdigest(),
        'executableSha256': digest(executable),
        'dartAppSha256': digest(dart_app),
        'host': run(['/usr/bin/sw_vers'], capture=True, text=True).strip(),
        'flutter': f"Flutter {flutter_id['frameworkVersion']} / Dart {flutter_id['dartSdkVersion']} / {flutter_id['frameworkRevision']}",
        'architectures': run(['/usr/bin/lipo', '-archs', executable], capture=True, text=True).strip(),
        'signature': 'ad hoc, strict/deep/all architectures verified',
        'app': str(app),
        'executable': str(executable),
        'python': f'{sys.executable} ({sys.version.split()[0]})',
    }
    (output / 'build.json').write_text(json.dumps(result, indent=2) + '\n')
    print(output / 'build.json')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='New absolute build/evidence directory, outside the source tree.')
    parser.add_argument('--channel-audit', action='store_true', help='Build the stock-firmware channel audit app.')
    args = parser.parse_args()
    try:
        build(args.output, CHANNEL_AUDIT if args.channel_audit else CAPACITY)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Engineering build failed. {error}\n')


if __name__ == '__main__':
    main()
