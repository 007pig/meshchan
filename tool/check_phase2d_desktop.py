"""Check closed Release upgrade fixtures and previously collected projections."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import re
import sys

from candidate_common import ROOT, digest
import interop_checks as check
from schema1_samples import HISTORICAL_TEXT, comparable, hashes, require, safe


sys.path.insert(0, str(ROOT / 'apps/meshchan_app/tool'))
from macos_vm.host import verify_passive_ble_reports


def read(path):
    return json.loads(path.read_bytes())


def private_markers(cid, name, host, port):
    return [cid, name, host, re.compile(check.saved_port_pattern(port)),
            *check.PRIVATE_HEX, *HISTORICAL_TEXT]


def peer(lines):
    expected = [('ready', 0, 0), ('check', 1, 0), ('closed', 1, 1),
                ('ping', 2, 1), ('matched', 2, 1), ('closed', 2, 2), ('complete', 2, 2)]
    receipts = [dict(stage=s, accepted=a, eof=e) for s, a, e in expected]
    check.same([json.loads(line) for line in lines], receipts + [0],
               'Unexpected peer traffic or missing exit status')


def snapshot(directory, name):
    return '\n'.join(row['value'] for row in read(directory / (name + '.json')))


def closed(product, reports, executable, *, passive=False):
    require(bool(reports), 'Missing shutdown receipt')
    if passive:
        require(product.get('verifyPassiveBle') is True, 'Missing passive launch flag')
        check.same(verify_passive_ble_reports(reports), product['passiveBle'],
                   'Passive receipt mismatch')
    else:
        require('verifyPassiveBle' not in product and 'passiveBle' not in product,
                'Expected ordinary active launch')
    require(product['executableSha256'] == executable, 'Unexpected executable')
    shutdown = product['shutdown']
    check.same(reports[-1], shutdown, 'Shutdown receipt mismatch')
    check.same(shutdown, dict(runtime='meshchan.shutdown.1d3', quitPhase='ready',
                             resourcesReleased=True, workerExited=True, workerWasSpawned=True,
                             owner='released', error=None, maintenanceFailureCount=0,
                             pendingRequests=0, receivePorts=0), 'Incomplete normal Quit')


def sources(samples, manifest_digest):
    manifest = samples / 'manifest.json'
    require(digest(manifest) == manifest_digest, 'Unexpected manifest')
    check.same(hashes(samples), read(manifest)['sha256'], 'Source samples changed')


def deployment(inventory, mode, pid, executable, aot, database):
    check.same(inventory[mode], dict(pid=pid, executable=executable, aot=aot, database=database),
               'Deployed build or closed database mismatch')


def verify(root, executable, aot, manifest_digest):
    samples = root / 'samples'
    sources(samples, manifest_digest)
    vm = root / 'vm'
    products = read(vm / 'session.json')['products']
    first, saved, active = (vm / name for name in ('ReleaseDevice', 'Release', 'ReleaseDiscard'))
    require(len({products[d.name]['pid'] for d in (first, saved, active)}) == 3,
            'Expected separate sessions')
    baseline = read(samples / 'pr79/database.json')['rows']
    check.original(root / 'gui-seeds/app-first/pr79', 'pr79',
                   read(samples / 'manifest.json')['samples']['pr79'], read(samples / 'pr79/database.json'))
    initial = check.state(first / 'fixture')
    check.same(initial, dict(baseline, stored_connections=[], stored_selection=[[1, None]]),
               'Migration changed old data')
    selected = check.state(saved / 'fixture')
    connection, = selected['stored_connections']
    cid, name, _, _, host, port, _ = connection
    require(name and host == check.HOST and port == int((root / 'endpoint').read_text()),
            'Wrong saved endpoint')
    check.same(selected, dict(initial, stored_connections=[(cid, name, 'tcp', None, host, port, None)],
                              stored_selection=[(1, cid)]), 'Wrong saved selection')
    markers = private_markers(cid, name, host, port)
    inventory = read(root / 'deployment.json')
    for directory in (first, saved, active):
        product = products[directory.name]
        deployment(inventory, directory.name, product['pid'], executable, aot,
                   digest(directory / 'fixture/meshchan.sqlite'))
        for stream in ('app.stdout', 'app.stderr'):
            text = (directory / stream).read_text()
            check.scan_log(text, markers)
            if stream == 'app.stdout':
                reports = [json.loads(line) for line in text.splitlines() if line.startswith('{')]
                closed(product, reports, executable, passive=directory != active)
    for stage in ('before', 'saved', 'applied'):
        check.same(read(root / ('events-' + stage)), dict(stage='ready', accepted=0, eof=0),
                   'Unexpected connection before Check')
    traffic = (root / 'events-afterping').read_text().splitlines()
    peer(traffic)
    check.same((root / 'events-aftercheck').read_text().splitlines(), traffic[:3],
               'Unexpected traffic after Check')
    for directory, confirmed in ((saved, 'used'), (active, 'applied')):
        pending = snapshot(directory, 'pending')
        for fact in ('Pending confirmation', 'Saved connection: ' + name,
                     'Host: ' + host, 'Port: ' + str(port)):
            require(fact in pending, 'Incorrect pending configuration')
        require('Selected for this session' in snapshot(directory, confirmed),
                'Missing explicit selection')
    require('Pending confirmation' in snapshot(active, 'blocked'), 'Missing Diagnostics refusal')
    require('Session cleanup: succeeded' in snapshot(active, 'check')
            and 'Host observer cleanup: succeeded' in snapshot(active, 'check')
            and 'Rows on this page: 4.' in snapshot(active, 'afterCheck'),
            'Missing Check release or History changed')
    ready = check.state(root / 'preset')
    profile = read(root / 'preset.json')['profile']['id']
    preset = check.addition(selected, ready, 'stored_profiles', profile)
    require(preset[3] == 'ping', 'Wrong preset')
    data = check.state(active / 'fixture')
    check.scan_business(data, markers, ble=False)
    export_path, = active.glob('meshchan-summary-*.json')
    export = read(export_path)
    check.same(comparable(export), comparable(read(root / 'cli-export.json')), 'Export mismatch')
    rid = export['runs'][0]['runId']
    run = check.addition(ready, data, 'stored_runs', rid)
    require(run[3] == profile and len({cid, profile, rid}) == 3, 'Wrong attribution')
    require(datetime.fromisoformat(export['exportedAt']) >= datetime.fromisoformat(check.stamp(run[6])),
            'Export predates settlement')
    check.same([r['runId'] for r in export['runs']], [r[0] for r in check.ordered(data)],
               'Wrong desktop History order')
    result = snapshot(active, 'result')
    for fact in ('Run ID: ' + rid, 'Send matching local OK observed: true',
                 'Exact content validated: true', 'Round trip succeeded: true',
                 'Matching PONG observed: true', 'Cleanup save: committed'):
        require(fact in result, 'Missing desktop Ping outcome')
    detail = read(active / 'detail.json')
    check.scan(detail, markers)
    values = '\n'.join(row['value'] for row in detail)
    require('Run ID: ' + rid in values and 'Saved profile ID: ' + profile in values,
            'App History attribution missing')
    page = read(root / 'page.json')
    details = [read(root / (row[0] + '.json')) for row in check.ordered(data)]
    metadata = read(root / 'meta.json')
    check.history_envelope(metadata, 'export')
    check.scan(metadata, markers)
    check.history_envelope(page, 'list')
    for item in details:
        check.history_envelope(item, 'show')
    safe([metadata, page, details, export], data['stored_profiles'])
    previous = read(samples / 'pr79/history.json')
    legacy = {row['runId']: [row, item] for row, item in
              zip(previous['page']['items'], previous['details'], strict=True)}
    check.projections(data, markers, page, details, export, legacy, app_tcp=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--executable-sha256', required=True)
    parser.add_argument('--aot-sha256', required=True)
    parser.add_argument('--manifest-sha256', required=True)
    args = parser.parse_args()
    try:
        verify(args.root, args.executable_sha256, args.aot_sha256, args.manifest_sha256)
    except (OSError, ValueError, TypeError, KeyError, IndexError):
        sys.exit('FAIL: invalid desktop evidence')
    print('PASS: closed Release fixtures, peer sequence and History projections')
