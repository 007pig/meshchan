"""Offline and synthetic-harness tests for the 2B.5 product TCP acceptance tool.

The harness replaces the native product with a scripted stand-in. It verifies
tool execution and classification only and never contacts a real deployment.
"""
import datetime
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tcp_deployment_acceptance as acceptance  # noqa: E402
import run_openhop_acceptance  # noqa: E402

HOST = '10.20.30.40'
PORT = 4403
EXAMPLE = Path(__file__).resolve().parents[1] / 'docs/examples/tcp-deployment-acceptance-input.example.json'

FAKE = '''#!{python}
import json, os, signal, sys, time
argv = sys.argv[1:]
with open(os.environ['FAKE_MESHCTL_LOG'], 'a') as log:
    log.write(json.dumps(argv) + '\\n')
args = [a for a in argv if not a.startswith('--data-dir=')]
if args[0] in ('info', 'watch'):
    op = args[0]
elif args[0] == 'history':
    op = 'history-' + args[1]
else:
    op = args[1]
role = 'tcp' if any(a.startswith('--tcp-host=') for a in args) else 'usb'
scenario = json.load(open(os.environ['FAKE_MESHCTL_SCENARIO'])).get(op + ':' + role)
if scenario is None:
    sys.exit(70)
stopped = []
signal.signal(signal.SIGINT, lambda *_: stopped.append(1))
sys.stdout.write(scenario.get('prefixStdout', ''))
sys.stdout.flush()
deadline = time.monotonic() + scenario.get('sleep', 0)
while time.monotonic() < deadline and not stopped:
    time.sleep(0.02)
wait_file = scenario.get('waitForFile')
if wait_file:
    deadline = time.monotonic() + 10
    while not os.path.exists(wait_file):
        if time.monotonic() >= deadline:
            sys.exit(70)
        time.sleep(0.02)
if scenario.get('waitForSigint'):
    while not stopped:
        time.sleep(0.02)
    sys.stdout.write(scenario['sigintStdout'])
    sys.exit(130)
sys.stdout.write(scenario.get('stdout', ''))
sys.stderr.write(scenario.get('stderr', ''))
sys.exit(scenario.get('exit', 0))
'''


def send_facts(accepted=True, pending=False):
    return {'attempted': True, 'pendingAtTermination': pending, 'dispatched': True,
            'localWriteCompleted': accepted, 'localOkObserved': accepted, 'deviceAcceptanceConfirmed': accepted}


def cleanup(state='succeeded'):
    return {'state': state, 'failureCount': 0, 'failures': []}


def reception(published=1, completed=3, dispatched=None, reason='durationElapsed'):
    return {'reason': reason, 'publishedEntries': published, 'dispatchedReads': completed if dispatched is None else dispatched,
            'completedReads': completed}


def datagram(op, result, exit_code=0, reason='completed', failure=None, clean='succeeded'):
    return json.dumps({'schemaVersion': 1, 'command': 'datagram', 'operation': op, 'reason': reason,
                       'exitCode': exit_code, 'cleanup': cleanup(clean), 'failure': failure, 'result': result}) + '\n'


def ping_result(rtt=1234):
    return {'reason': 'completed', 'stage': 'completed', 'send': send_facts(), 'matchingPongObserved': True,
            'exactContentValidated': True, 'roundTripSucceeded': True, 'firstMatchingPongElapsedUs': rtt,
            'applicationRttUs': rtt, 'matchingPongDuplicates': 0, 'publishedEntries': 1, 'processedEntries': 1,
            'reception': reception(1, 2)}


def respond_result(attempts=1, reason='completed', stop='responseLimit', completed=3):
    return {'reason': reason, 'stage': 'completed', 'listenStopReason': stop, 'lastSend': send_facts(),
            'responseAttempts': attempts, 'localResponsesConfirmed': attempts, 'duplicates': 0, 'conflicts': 0,
            'cacheCapacityRejections': 0, 'returnCapacityRejections': 0, 'publishedEntries': 1,
            'processedEntries': 1, 'reception': reception(1, completed)}


def info_stdout():
    return json.dumps({'schemaVersion': 1, 'command': 'info',
                       'connection': {'kind': 'tcp', 'host': HOST, 'port': PORT},
                       'initializationCompleted': True, 'sessionClosed': True, 'appTargetVersion': 3,
                       'device': {'protocolVersion': 14}, 'self': {'nodeName': 'n'}}) + '\n'


def complete_input(root, bundle, app=None):
    data = json.loads(EXAMPLE.read_text())
    data['run'].update(runId='run-1', executionHost='host-mac', evidenceRoot=str(root / 'evidence'),
                       dataRoot=str(root / 'data'))
    data['target'].update(host=HOST, port=PORT)
    for key in data['deployment']:
        data['deployment'][key] = {'value': 'v1', 'source': 'operator'}
    data['network'].update(listenerBinding='lan', networkBoundary='vlan', accessControl='acl',
                           clientSlotPolicy='replace', idleTimeoutSeconds=300, deferredSendSeconds=20)
    data['interfaces'][1]['control'] = 'excluded'
    data['topology'].update(virtualCompanion='vc', bridgeSender='bridge', modem='modem-1', fabricEgress='modem-1',
                            counterpartRadio='radio-usb', source='operator', physicallyIndependent=True)
    data['channels'].update(productSend=1, productReceive=1, counterpartSend=2, counterpartReceive=2,
                            sameKeyConfirmed=True, radioCompatibleConfirmed=True)
    data['routes'] = {'forward': {'descriptor': '0', 'pathHex': ''}, 'return': {'descriptor': '0', 'pathHex': ''}}
    data['content']['rawDataType'] = 65535
    data['budgets'].update(taskSeconds=20, receiverTaskSeconds=60, pingResponseSeconds=10, listenSeconds=30,
                           respondSeconds=30, watchSeconds=5, maxEntries=16, shortResponseSeconds=2)
    data['coordination'].update(receiverGuardSeconds=1, watchdogMarginSeconds=10)
    data['counterpart'].update(role='usb-cli', usbPort='/dev/cu.usbmodem-test')
    data['controlledErr'] = {'method': 'unconfigured-send-channel', 'sendChannel': 7, 'expectedErrorCode': 2,
                             'justification': 'reviewed'}
    data['faults'] = [{'method': 'operator unplugs modem', 'boundary': 'modem-loss', 'observation': 'server-log'}]
    data['observation'] = {k: 'server-log' for k in data['observation']}
    data['products'].update(cliBundle=str(bundle), cliSourceCommit='a' * 40,
                            app=str(app) if app else None, appSourceCommit='b' * 40 if app else None)
    return data


class Harness:
    def __init__(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.bundle = self.root / 'bundle'
        (self.bundle / 'bin').mkdir(parents=True)
        (self.bundle / 'lib').mkdir()
        executable = self.bundle / 'bin/meshctl'
        executable.write_text(FAKE.format(python=sys.executable))
        executable.chmod(0o755)
        (self.bundle / 'lib/libsqlite3.dylib').write_bytes(b'fake')
        self.app = self.root / 'Meshchan.app'
        (self.app / 'Contents/MacOS').mkdir(parents=True)
        (self.app / 'Contents/MacOS/Meshchan').write_bytes(b'app')
        self.evidence = self.root / 'evidence'
        self.scenario = self.root / 'scenario.json'
        self.log = self.root / 'invocations.log'
        self.log.write_text('')

    def plan(self, mutate=None):
        data = complete_input(self.root, self.bundle, self.app)
        if mutate:
            mutate(data)
        path = self.root / 'input.json'
        path.write_text(json.dumps(data))
        out = self.root / ('plan-' + os.urandom(3).hex())
        plan_path = acceptance.prepare(path, out)
        plan, sha = acceptance.load_plan(plan_path)
        return plan_path, plan, sha

    def authorize(self, sha, cases, sends=100, entries=16, **extra):
        now = datetime.datetime.now(datetime.timezone.utc)
        auth = {'format': acceptance.AUTHORIZATION_FORMAT, 'formatVersion': 1, 'planSha256': sha,
                'grantedBy': 'operator', 'grantedUtc': now.isoformat(),
                'window': {'notBeforeUtc': (now - datetime.timedelta(hours=1)).isoformat(),
                           'notAfterUtc': (now + datetime.timedelta(hours=1)).isoformat()},
                'cases': cases, 'maxApplicationSends': sends,
                'inbox': {'productMaxEntriesPerInvocation': entries, 'productConsumptionConsented': True,
                          'counterpartConsumptionConsented': True},
                'replacementAllowed': False, 'faults': ['modem-loss'], 'notes': ''}
        auth.update(extra)
        path = self.root / ('auth-' + os.urandom(3).hex() + '.json')
        path.write_text(json.dumps(auth))
        return path

    def receipt(self, plan_path, sha, case_id, kind, body, *, source='server-log', touches=False,
                unresolved=False, started=None, ended=None, digest=None, evidence_files=None):
        plan, _ = acceptance.load_plan(plan_path)
        now = datetime.datetime.now(datetime.timezone.utc)
        receipt = {'format': acceptance.RECEIPT_FORMAT, 'formatVersion': 1, 'kind': kind, 'caseId': case_id,
                   'planSha256': sha, 'deploymentDigest': digest or plan['context']['deploymentDigest'],
                   'startedUtc': started or (now - datetime.timedelta(seconds=2)).isoformat(),
                   'endedUtc': ended or (now - datetime.timedelta(seconds=1)).isoformat(),
                   'touchesCompanion': touches, 'unresolvedRemoteWork': unresolved,
                   'attribution': {'source': source, 'method': 'reviewed method', 'reference': 'private'},
                   'evidenceFiles': evidence_files or [], 'body': body}
        path = self.root / ('receipt-' + os.urandom(3).hex() + '.json')
        path.write_text(json.dumps(receipt))
        return acceptance.ingest(plan_path, case_id, self.evidence, path)

    def exclusive(self, plan_path, sha, *, evidence_files=None, **overrides):
        now = datetime.datetime.now(datetime.timezone.utc)
        body = {'interfaces': [{'name': 'direct-tcp', 'role': 'product', 'state': 'product'},
                               {'name': 'websocket-proxy', 'role': 'other', 'state': 'excluded'}],
                'otherClientsExcluded': True,
                'serverIdle': {'observedUtc': (now - datetime.timedelta(seconds=1.5)).isoformat(),
                               'pendingCommands': 0, 'queuedReplies': 0},
                'inboxConsent': {'product': True, 'syntheticOnly': True},
                'window': {'notBeforeUtc': (now - datetime.timedelta(hours=1)).isoformat(),
                           'notAfterUtc': (now + datetime.timedelta(hours=1)).isoformat()}}
        body.update(overrides)
        return self.receipt(plan_path, sha, 'G1-exclusive-start', 'exclusive-start', body,
                            evidence_files=evidence_files)

    def quiet(self, plan_path, sha, before, source='server-log', observed=None, label=None):
        now = observed or datetime.datetime.now(datetime.timezone.utc)
        return self.receipt(plan_path, sha, 'Q-' + (label or 'before-' + before), 'quiescence',
                            {'beforeCase': before, 'remoteQuiescence': {
                                'observedUtc': now.isoformat(), 'pendingCommands': 0, 'queuedReplies': 0}},
                            source=source, started=(now - datetime.timedelta(seconds=1)).isoformat(),
                            ended=now.isoformat())

    def scenarios(self, mapping):
        self.scenario.write_text(json.dumps(mapping))

    def run(self, plan_path, case_id, auth, role=None):
        env = {'FAKE_MESHCTL_SCENARIO': str(self.scenario), 'FAKE_MESHCTL_LOG': str(self.log)}
        with mock.patch.dict(os.environ, env), mock.patch('builtins.print'):
            return acceptance.execute(plan_path, case_id, self.evidence, auth, role)

    def execute_args(self, plan_path, case_id, auth):
        return [sys.executable, '-B', acceptance.__file__, 'execute', '--plan', str(plan_path),
                '--case', case_id, '--evidence', str(self.evidence), '--authorization', str(auth)]

    def state(self, plan_path):
        return acceptance.evaluate_evidence(self.evidence, [acceptance.load_plan(plan_path)])

    def verdict(self, plan_path, sha, case_id):
        return self.state(plan_path)['verdicts'][f'{sha}:{case_id}']


class NoNetwork:
    """Fail on any socket, name lookup or child process."""
    def __enter__(self):
        def refuse(*args, **kwargs):
            raise AssertionError('offline command attempted I/O')
        self.patches = [mock.patch.object(socket, name, refuse) for name in
                        ('socket', 'create_connection', 'getaddrinfo', 'gethostbyname')]
        self.patches.append(mock.patch.object(subprocess, 'Popen', refuse))
        for patch in self.patches:
            patch.start()
        return self

    def __exit__(self, *exc):
        for patch in self.patches:
            patch.stop()


class InputAndPlanTest(unittest.TestCase):
    def setUp(self):
        self.h = Harness()

    def tearDown(self):
        self.h.temp.cleanup()

    def test_target_rules_and_placeholders(self):
        for host in ('10.0.0.1', '2001:db9::1', 'companion', 'a-b.example.net.', 'xn--bcher-kva.de'):
            self.assertTrue(acceptance.valid_tcp_host(host), host)
        for host in ('', ' 10.0.0.1', '[::1]', 'fe80::1%en0', 'http://x', 'a..b', '1.2.3', 'bücher.de', 'h:80'):
            self.assertFalse(acceptance.valid_tcp_host(host), host)
        for host in ('192.0.2.10', '2001:db8::25', 'companion.example', '127.0.0.1', '::1', 'localhost'):
            self.assertTrue(acceptance.placeholder_target(host), host)
        self.assertFalse(acceptance.placeholder_target(HOST))

    def test_route_capacity_matches_link_helpers(self):
        self.assertEqual(acceptance.raw_capacity('0xFF', ''), 165)
        self.assertEqual(acceptance.diagnostic_capacity('0', ''), 131)
        self.assertEqual(acceptance.raw_capacity('0x3F', '00' * 63), 108)
        self.assertEqual(acceptance.diagnostic_capacity('0x3F', '00' * 63), 74)
        for descriptor, path in (('0xC1', '000000'), ('0x01', ''), ('256', '')):
            with self.assertRaises(acceptance.AcceptanceError):
                acceptance.raw_capacity(descriptor, path)

    def test_template_is_an_offline_draft_with_every_live_case_blocked(self):
        out = self.h.root / 'template-plan'
        with NoNetwork(), mock.patch.dict(os.environ, {'MESHCHAN_OPENHOP_JWT': 'secret'}):
            plan_path = acceptance.prepare(EXAMPLE, out)
            plan, _ = acceptance.load_plan(plan_path)
            acceptance.validate_plan(plan)
        self.assertEqual(plan['status'], 'draft')
        fields = {m['field'] for m in plan['missing']}
        self.assertIn('target.host', fields)  # documentation address
        self.assertIn('channels.sameKeyConfirmed', fields)
        live = [c for c in plan['cases'] if c['kind'] in ('cli', 'app')]
        self.assertTrue(live and all(not c['ready'] and not c.get('invocations') for c in live))
        self.assertEqual(plan['maximumApplicationSends'], 0)
        self.assertNotIn('secret', plan_path.read_text())

    def test_complete_input_derives_case_send_limits_from_argv(self):
        with NoNetwork():
            plan_path, plan, sha = self.h.plan()
            report = acceptance.validate_plan(plan)
        self.assertEqual(plan['status'], 'reviewable')
        expected = {'C1-info': 0, 'C2-watch': 0, 'C3-send': 1, 'C4-send-err': 1, 'C5-listen': 1, 'C6-ping': 2,
                    'C7-respond': 2, 'C8-ping-boundary': 2, 'C9-ping-recorded': 2, 'C10-response-timeout': 2,
                    'C11-cancel': 3, 'C12-fault': 0, 'A1-app-check': 0, 'A2-app-diagnostic': 2,
                    'A3-app-cancel': 1, 'A4-app-quit': 1}
        self.assertEqual({k: v['sendLimit'] for k, v in report.items() if v['sendLimit'] is not None}, expected)
        self.assertEqual(plan['maximumApplicationSends'], sum(expected.values()))
        cases = {c['id']: c for c in plan['cases']}
        self.assertEqual(cases['C8-ping-boundary']['recipe']['content']['bytes'], 131)
        self.assertEqual(cases['C7-respond']['recipe']['content']['bytes'], 0)
        product = cases['C6-ping']['invocations'][0]['argv']
        self.assertIn(f'--tcp-host={HOST}', product)
        self.assertIn('--task-timeout=20', product)
        self.assertEqual(cases['C4-send-err']['invocations'][0]['expectedExit'], 69)
        ids = cases['C6-ping']['recipe']['ids']
        self.assertIn(f'--local-id={ids[0]}', product)
        self.assertIn(f'--local-id={ids[1]}', cases['C6-ping']['invocations'][1]['argv'])
        commands = (plan_path.parent / 'commands.txt').read_text()
        self.assertIn('Do not paste these into a shell', commands)

    def test_present_product_bundles_need_source_commits(self):
        _, plan, _ = self.h.plan(lambda data: data['products'].update(cliSourceCommit=None, appSourceCommit=None))
        for case in plan['cases']:
            if case['kind'] not in ('cli', 'app'):
                continue
            with self.subTest(case=case['id']):
                self.assertFalse(case['ready'])
                self.assertIn('products.' + case['kind'], case['missing'])
                self.assertFalse(case.get('invocations'))
        _, reviewable, _ = self.h.plan()
        reviewable['products']['cli']['sourceCommit'] = None
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'source commit'):
            acceptance.validate_plan(reviewable, 'C1-info')

    def test_planning_rejects_bundle_links_that_escape_tree(self):
        outside = self.h.root / 'outside'
        outside.mkdir()
        outside_file = outside / 'artifact'
        outside_file.write_bytes(b'outside the bundle')
        # The relay resolves back inside, but would let the bundle depend on an external path.
        relay = outside / 'relay'
        relay.symlink_to(self.h.bundle / 'lib/libsqlite3.dylib')
        app_link = self.h.app / 'Contents/External.framework'
        for path, target in ((self.h.bundle / 'bin/meshctl', outside_file),
                             (self.h.bundle / 'lib/libsqlite3.dylib', outside_file),
                             (self.h.bundle / 'lib/alias.dylib', '../../outside/relay'),
                             (app_link, outside)):
            with self.subTest(path=path.name):
                original = path.read_bytes() if path.exists() else None
                if original is not None:
                    path.unlink()
                path.symlink_to(target)
                try:
                    with NoNetwork(), self.assertRaisesRegex(acceptance.AcceptanceError, 'outside the bundle'):
                        self.h.plan()
                finally:
                    path.unlink()
                    if original is not None:
                        path.write_bytes(original)

    def test_inventory_preserves_internal_bundle_link_identity(self):
        framework = self.h.app / 'Contents/Frameworks/Example.framework'
        version = framework / 'Versions/A'
        version.mkdir(parents=True)
        binary = version / 'Example'
        binary.write_bytes(b'first build')
        (version.parent / 'Current').symlink_to('A', target_is_directory=True)
        (framework / 'Example').symlink_to('Versions/Current/Example')
        _, plan, _ = self.h.plan()
        files = plan['products']['app']['inventory']
        self.assertEqual(files[str((framework / 'Example').relative_to(self.h.app))],
                         'symlink:Versions/Current/Example')
        self.assertEqual(files[str(binary.relative_to(self.h.app))], acceptance.sha256(b'first build'))
        binary.write_bytes(b'new build')
        self.assertNotEqual(acceptance.inventory(self.h.app), files)

    def test_dns_target_without_pinned_address_is_blocked(self):
        with NoNetwork():
            _, plan, _ = self.h.plan(lambda data: data['target'].update(
                host='openhop', addressPolicy='single-address-verified', resolvedAddress=None))
            case = next(c for c in plan['cases'] if c['id'] == 'C1-info')
            self.assertFalse(case['ready'])
            self.assertIn('target.resolvedAddress', case['missing'])

    def test_deferral_measurement_preserves_identity_and_bounds_c10(self):
        _, before, _ = self.h.plan(lambda data: data['network'].update(deferredSendSeconds=None))
        _, after, _ = self.h.plan()
        self.assertEqual(before['context']['deploymentDigest'], after['context']['deploymentDigest'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'shorter than the measured send deferral'):
            self.h.plan(lambda data: data['network'].update(deferredSendSeconds=2))

    def test_validation_rejects_changed_argv_content_or_ceilings(self):
        plan_path, plan, _ = self.h.plan()
        mutations = [
            lambda p: p['cases'][15]['invocations'][0]['argv'].__setitem__(-1, '--max-responses=9'),
            lambda p: p['cases'][14]['recipe']['content'].__setitem__('bytes', 3),
            lambda p: p.__setitem__('maximumApplicationSends', 1),
            lambda p: p['cases'][10]['invocations'][0]['argv'].append('--record'),
            lambda p: p['cases'][9].__setitem__('dependsOn', []),
        ]
        for mutate in mutations:
            copy = json.loads(json.dumps(plan))
            mutate(copy)
            with self.assertRaises(acceptance.AcceptanceError):
                acceptance.validate_plan(copy)

    def test_formats_stay_separate_from_the_h0_h7_matrix(self):
        legacy = json.loads((EXAMPLE.parent / 'openhop-acceptance-input.example.json').read_text())
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_input(legacy)
        legacy_plan = self.h.root / 'legacy-plan.json'
        legacy_plan.write_text(json.dumps({'schemaVersion': 1, 'maximumApplicationSendAttempts': 12, 'cases': []}))
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_plan(legacy_plan)
        _, plan, _ = self.h.plan()
        with self.assertRaises((ValueError, KeyError, TypeError)):
            run_openhop_acceptance.validate_plan(plan)

    def test_inputs_reject_false_prerequisites_and_private_paths_in_checkout(self):
        data = complete_input(self.h.root, self.h.bundle)
        data['channels']['sameKeyConfirmed'] = False
        data['topology']['counterpartRadio'] = 'modem-1'
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_input(data)
        data = complete_input(self.h.root, self.h.bundle)
        data['channels']['sameKeyConfirmed'] = False
        _, missing, _ = acceptance.load_input(data)
        self.assertIn('channels.sameKeyConfirmed', {m['field'] for m in missing})
        data = complete_input(self.h.root, self.h.bundle)
        data['target']['host'] = 'companion.lan'
        with self.assertRaises(acceptance.AcceptanceError):  # literal policy requires an IP
            acceptance.load_input(data)
        data['run']['evidenceRoot'] = str(acceptance.ROOT / 'evidence')
        data['target']['host'] = HOST
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_input(data)
        data = complete_input(self.h.root, self.h.bundle)
        data['observation']['remoteQuiescence'] = 'local-eof'
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_input(data)

    def test_limits_reject_unplanned_options(self):
        base = {'role': 'product', 'tool': 'meshctl', 'operation': 'ping',
                'argv': ['/b/bin/meshctl', '--data-dir=/d', 'datagram', 'ping', f'--tcp-host={HOST}',
                         f'--tcp-port={PORT}', '--json', '--record']}
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.derive_limits(base)
        usb = dict(base, argv=['/b/bin/meshctl', '--data-dir=/d', 'datagram', 'respond', '--port=/dev/x',
                               '--json', '--max-responses=2'], operation='respond')
        with self.assertRaises(acceptance.AcceptanceError):  # products need the TCP pair
            acceptance.derive_limits(usb)
        self.assertEqual(acceptance.derive_limits(dict(usb, role='counterpart'))[0], 2)

    def test_public_examples_parse_and_stay_inert(self):
        auth = EXAMPLE.parent / 'tcp-deployment-authorization.example.json'
        sha = json.loads(auth.read_text())['planSha256']
        now = datetime.datetime(2026, 11, 30, 10, tzinfo=datetime.timezone.utc)
        loaded, _ = acceptance.load_authorization(auth, sha, 'C1-info', now)
        self.assertEqual(loaded['maxApplicationSends'], 0)
        with self.assertRaises(acceptance.AcceptanceError):
            acceptance.load_authorization(auth, sha, 'C6-ping', now)
        receipt = json.loads((EXAMPLE.parent / 'tcp-deployment-receipt.example.json').read_text())
        acceptance.validate_receipt(receipt)
        self.assertNotIn('REPLACE', json.dumps(receipt['body']))

    def test_retest_mints_new_identifiers_and_directories(self):
        plan_path, plan, sha = self.h.plan()
        new_path = acceptance.retest(plan_path, 'C6-ping', self.h.root / 'retest', 'counterpart restarted')
        new, _ = acceptance.load_plan(new_path)
        acceptance.validate_plan(new)
        old = next(c for c in plan['cases'] if c['id'] == 'C6-ping')
        fresh = new['cases'][0]
        self.assertRegex(fresh['id'], r'^C6-ping\.r2-[0-9a-f]{4}$')
        self.assertEqual(new['parentPlanSha256'], sha)
        again, _ = acceptance.load_plan(acceptance.retest(plan_path, 'C6-ping', self.h.root / 'retest-2', 'again'))
        self.assertNotEqual(again['cases'][0]['id'], fresh['id'])
        self.assertTrue(set(fresh['recipe']['ids']).isdisjoint(old['recipe']['ids']))
        self.assertNotEqual(fresh['recipe']['content']['hex'], old['recipe']['content']['hex'])
        self.assertNotEqual(fresh['invocations'][0]['argv'][1], old['invocations'][0]['argv'][1])


class FactsTest(unittest.TestCase):
    context = {'target': {'host': HOST, 'port': PORT}, 'channels': {'productReceive': 1, 'counterpartReceive': 2},
               'content': {'rawDataType': 65535}, 'controlledErr': None}

    def facts(self, operation, stdout, exit_code=0, stderr='', recorded=False, role='product', tool='meshctl'):
        record = {'label': 'P', 'role': role, 'operation': operation, 'tool': tool, 'expectedExit': exit_code,
                  'actualExit': exit_code, 'stdout': stdout, 'stderr': stderr, 'recorded': recorded}
        return acceptance.invocation_facts(record, self.context)

    def test_info_success_and_failure(self):
        ok = self.facts('info', info_stdout())
        self.assertEqual((ok['problems'], ok['cleanup'], ok['unresolvedRemoteWork']), ([], 'succeeded', False))
        failure = ('Error: Session failure: {"kind":"requestTimeout","stage":"initializing","commandOpcode":22,'
                   '"expectedResponseOpcode":13,"deviceErrorCode":null,"deviceErrorName":null}\n')
        failed = self.facts('info', '', 69, failure)
        self.assertEqual((failed['problems'], failed['unresolvedRemoteWork']), ([], True))
        self.assertTrue(self.facts('info', '{"partial":', 69)['problems'])
        wrong = json.loads(info_stdout())
        wrong['connection']['port'] = PORT + 1
        self.assertTrue(self.facts('info', json.dumps(wrong) + '\n')['problems'])

    def test_watch_endpoint_only_in_ready(self):
        ready = json.loads(info_stdout())
        ready.update(command='watch', event='ready', sessionClosed=False)
        lines = [{'schemaVersion': 1, 'command': 'watch', 'event': 'state', 'previous': 'opening', 'state': 'initializing'},
                 ready,
                 {'schemaVersion': 1, 'command': 'watch', 'event': 'unassociated_response', 'opcode': 0x83,
                  'contentLength': 1, 'stage': 'ready', 'deviceErrorCode': None, 'deviceErrorName': None},
                 {'schemaVersion': 1, 'command': 'watch', 'event': 'end', 'reason': 'duration', 'exitCode': 0,
                  'cleanup': 'succeeded'}]
        text = ''.join(json.dumps(line) + '\n' for line in lines)
        facts = self.facts('watch', 'Running build hooks...' + text)
        self.assertEqual(facts['problems'], [])
        self.assertEqual(facts['unassociatedOpcodes'], [0x83])
        lines[0]['host'] = HOST
        leaked = self.facts('watch', ''.join(json.dumps(line) + '\n' for line in lines))
        self.assertTrue(any('endpoint' in p for p in leaked['problems']))

    def test_recorded_output_needs_every_finalization_fact(self):
        value = json.loads(datagram('ping', ping_result()))
        value['cleanup'] = {'aggregate': 'succeeded', 'core': cleanup(), 'hostSubscriptions': cleanup()}
        value['recording'] = {'runId': 'r1', 'fullySuccessful': True, **{p: {'state': 'committed'}
                                                                         for p in ('registration', 'logical', 'cleanup')}}
        value['signalCleanup'] = {'state': 'succeeded'}
        value['storageClose'] = {'state': 'closed'}
        self.assertEqual(self.facts('ping', json.dumps(value) + '\n', recorded=True)['cleanup'], 'succeeded')
        del value['signalCleanup']
        self.assertEqual(self.facts('ping', json.dumps(value) + '\n', recorded=True)['cleanup'], 'failed')

    def test_send_accounting_and_remote_work(self):
        early = {'domain': 'session', 'kind': 'transport', 'stage': 'opening',
                 'session': {'kind': 'transport', 'stage': 'opening', 'commandOpcode': None}}
        facts = self.facts('send', datagram('send', None, 69, 'task_failure', early), 69)
        self.assertEqual((facts['sends'], facts['unresolvedRemoteWork']), (0, False))
        pending = self.facts('send', datagram('send', {'send': send_facts(False, True)}, 69, 'task_failure'), 69)
        self.assertEqual((pending['sends'], pending['unresolvedRemoteWork']), (1, True))
        unknown = self.facts('respond', datagram('respond', None, 69, 'task_failure'), 69)
        self.assertIsNone(unknown['sends'])
        listen_end = json.dumps({'schemaVersion': 1, 'command': 'datagram', 'operation': 'listen', 'event': 'end',
                                 'reason': 'completed', 'exitCode': 0, 'cleanup': cleanup(), 'failure': None,
                                 'result': {'receptionReason': 'durationElapsed', 'publishedEntries': 0}}) + '\n'
        self.assertIsNone(self.facts('listen', listen_end)['unresolvedRemoteWork'])
        reads = self.facts('respond', datagram('respond', respond_result() | {'reception': reception(1, 1, 2)}))
        self.assertTrue(reads['unresolvedRemoteWork'])

    def test_real_product_err_settles_the_send(self):
        # Stdout of the native product for an associated ERR, from the owned loopback check.
        real = ('{"schemaVersion":1,"command":"datagram","operation":"send","reason":"task_failure","exitCode":69,'
                '"cleanup":{"state":"succeeded","failureCount":0,"failures":[]},"failure":{"domain":"session",'
                '"kind":"deviceRejected","stage":"ready","session":{"kind":"deviceRejected","stage":"ready",'
                '"commandOpcode":62,"expectedResponseOpcode":0,"deviceErrorCode":2,"deviceErrorName":"not found"}},'
                '"result":{"send":{"attempted":true,"pendingAtTermination":false,"dispatched":true,'
                '"localWriteCompleted":true,"localOkObserved":false,"deviceAcceptanceConfirmed":false}}}\n')
        facts = self.facts('send', real, 69)
        self.assertEqual((facts['problems'], facts['sends'], facts['unresolvedRemoteWork']), ([], 1, False))
        timeout = real.replace('deviceRejected', 'requestTimeout')
        self.assertTrue(self.facts('send', timeout, 69)['unresolvedRemoteWork'])

    def test_reception_inference_is_structural_and_bounded(self):
        two_batches = self.facts('respond', datagram('respond', respond_result(completed=3)))
        self.assertEqual(set(acceptance.reception_inference(two_batches)), {'0x0A-empty', '0x83'})
        one = self.facts('respond', datagram('respond', respond_result(completed=2)))
        self.assertEqual(acceptance.reception_inference(one), {})
        limited = respond_result(completed=3)
        limited['reception']['reason'] = 'entryLimit'
        self.assertEqual(acceptance.reception_inference(self.facts('respond', datagram('respond', limited))), {})


def event(phase, owner, **extra):
    return {'phase': phase, 'owner': owner, **extra}


class OwnershipTest(unittest.TestCase):
    """Event orders mirror the audits asserted by packages/meshcore_link/test/tcp_ownership_test.dart."""

    def receipt(self, scenario_events, mode='reply-binding', source='server-instrumentation'):
        return {'attribution': {'source': source, 'method': 'tracepoints'},
                'body': {'mode': mode, 'events': scenario_events, 'productSessionResult': 'ok'}}

    def scenario_one(self, isolated):
        destination = 'A' if isolated else 'B'
        return [event('dispatched', 'A', opcode=0x3E), event('accepted', 'B'), event('peerDisconnected', 'A'),
                event('dispatched', 'B', opcode=0x3E), event('generated', 'A', opcode=0x00),
                event('enqueued', 'A', destination=destination),
                event('discarded' if isolated else 'written', 'A', destination=destination),
                event('generated', 'B'), event('written', 'B', destination='B')]

    def test_bound_reply_qualifies_and_negative_control_never_does(self):
        self.assertEqual(acceptance.evaluate_ownership(1, self.receipt(self.scenario_one(True)))[0], 'PASS')
        verdict, reasons, _ = acceptance.evaluate_ownership(1, self.receipt(self.scenario_one(False)))
        # The product Session matched the old OK; the deployment verdict stays unconfirmed.
        self.assertEqual(verdict, 'UNCONFIRMED')
        self.assertIn('A work reached B', reasons[0])

    def test_queued_reply_and_sources(self):
        queued = [event('dispatched', 'A'), event('generated', 'A'), event('enqueued', 'A', destination='A'),
                  event('accepted', 'B'), event('discarded', 'A'), event('dispatched', 'B'),
                  event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(2, self.receipt(queued))[0], 'PASS')
        stale = queued[:2] + [event('enqueued', 'A', destination='B')] + queued[3:4] + queued[5:]
        self.assertEqual(acceptance.evaluate_ownership(2, self.receipt(stale))[0], 'UNCONFIRMED')
        for source in ('local-eof', 'quiet-wait', 'product-session', 'rest-running'):
            self.assertEqual(acceptance.evaluate_ownership(2, self.receipt(queued, source=source))[0], 'UNCONFIRMED')

    def test_check_then_diagnostic_requires_remote_quiescence_before_b(self):
        events = [event('dispatched', 'A', opcode=0x16), event('written', 'A', destination='A'),
                  event('dispatched', 'A', opcode=0x01), event('written', 'A', destination='A'),
                  event('localRelease', 'A'), event('remoteQuiescent', 'A'), event('accepted', 'B'),
                  event('dispatched', 'B'), event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(3, self.receipt(events))[0], 'PASS')
        no_quiet = [e for e in events if e['phase'] != 'remoteQuiescent']
        self.assertEqual(acceptance.evaluate_ownership(3, self.receipt(no_quiet))[0], 'UNVERIFIED')

    def test_admission_boundary_is_a_constrained_pass(self):
        events = [event('dispatched', 'A'), event('admissionBlocked', 'B'), event('localRelease', 'A'),
                  event('generated', 'A'), event('written', 'A', destination='A'), event('remoteQuiescent', 'A'),
                  event('admissionGranted', 'B'), event('accepted', 'B'), event('dispatched', 'B'),
                  event('written', 'B', destination='B')]
        verdict, _, claims = acceptance.evaluate_ownership(4, self.receipt(events, 'admission-boundary'))
        self.assertEqual((verdict, claims['ownershipScope']), ('PASS', 'constrained-admission'))
        early = events[:1] + [event('admissionGranted', 'B')] + events[2:]
        self.assertEqual(acceptance.evaluate_ownership(4, self.receipt(early, 'admission-boundary'))[0], 'UNVERIFIED')

    def test_queued_admission_boundary_needs_enqueue_and_prior_disposition(self):
        dispatched, enqueued = event('dispatched', 'A'), event('enqueued', 'A', destination='A')
        blocked, disposed = event('admissionBlocked', 'B'), event('discarded', 'A')
        quiet, granted = event('remoteQuiescent', 'A'), event('admissionGranted', 'B')
        reply = event('written', 'B', destination='B')
        allowed = [dispatched, enqueued, blocked, disposed, quiet, granted, reply]
        status, _, claims = acceptance.evaluate_ownership(2, self.receipt(allowed, 'admission-boundary'))
        self.assertEqual((status, claims['ownershipScope']), ('PASS', 'constrained-admission'))
        traces = {
            'no queue': [dispatched, blocked, disposed, quiet, granted, reply],
            'queued after block': [dispatched, blocked, enqueued, disposed, quiet, granted, reply],
            'disposed before block': [dispatched, enqueued, disposed, blocked, quiet, granted, reply],
            'disposal after admission': [dispatched, enqueued, blocked, quiet, granted, disposed, reply],
        }
        for explanation, trace in traces.items():
            with self.subTest(explanation=explanation):
                self.assertEqual(acceptance.evaluate_ownership(2, self.receipt(trace, 'admission-boundary'))[0],
                                 'UNVERIFIED')

    def test_retry_and_cross_interface_need_overlap(self):
        sequential = [event('dispatched', 'A'), event('localRelease', 'A'), event('generated', 'A'),
                      event('discarded', 'A'), event('accepted', 'B'), event('dispatched', 'B'),
                      event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(4, self.receipt(sequential))[0], 'UNVERIFIED')
        late = [event('dispatched', 'A'), event('localRelease', 'A'), event('accepted', 'B'),
                event('dispatched', 'B'), event('generated', 'A'), event('discarded', 'A'),
                event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(4, self.receipt(late))[0], 'PASS')
        unrelated = [event('written', 'B', destination='B'), event('dispatched', 'other')]
        self.assertEqual(acceptance.evaluate_ownership(5, self.receipt(unrelated))[0], 'UNVERIFIED')
        pending = [event('dispatched', 'B'), event('dispatched', 'other'), event('written', 'other', destination='other'),
                   event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(5, self.receipt(pending))[0], 'PASS')

    def test_cross_interface_outcome_must_follow_other_dispatch(self):
        b, other = event('dispatched', 'B'), event('dispatched', 'other')
        b_reply = event('written', 'B', destination='B')
        for outcome in (event('written', 'other', destination='other'), event('discarded', 'other'),
                        event('consumed', 'other', destination='other')):
            with self.subTest(outcome=outcome):
                self.assertEqual(acceptance.evaluate_ownership(5, self.receipt([b, outcome, other, b_reply]))[0],
                                 'UNVERIFIED')
                verdict, _, claims = acceptance.evaluate_ownership(5, self.receipt([b, other, b_reply, outcome]))
                self.assertEqual((verdict, claims['ownershipScope']), ('PASS', 'reply-isolation'))
        for receipt_event in (event('generated', 'other'), event('enqueued', 'other', destination='other'),
                              event('written', 'other'), event('consumed', 'other')):
            with self.subTest(receipt_event=receipt_event):
                self.assertEqual(acceptance.evaluate_ownership(5, self.receipt([b, other, b_reply, receipt_event]))[0],
                                 'UNVERIFIED')

    def test_cross_interface_consumption_is_contamination(self):
        events = [event('dispatched', 'other'), event('consumed', 'B', destination='other'),
                  event('written', 'B', destination='B')]
        self.assertEqual(acceptance.evaluate_ownership(5, self.receipt(events))[0], 'UNCONFIRMED')
        excluded = [event('excluded', 'other'), event('admissionBlocked', 'other')]
        self.assertEqual(acceptance.evaluate_ownership(5, self.receipt(excluded, 'exclusion'))[0], 'PASS')


class ExecutionTest(unittest.TestCase):
    def setUp(self):
        self.h = Harness()
        self.plan_path, self.plan, self.sha = self.h.plan()

    def tearDown(self):
        self.h.temp.cleanup()

    def case(self, case_id):
        return next(c for c in self.plan['cases'] if c['id'] == case_id)

    def info_ok(self):
        return {'info:tcp': {'stdout': info_stdout()}}

    def test_gates_authorization_and_single_execution(self):
        auth = self.h.authorize(self.sha, ['C1-info'])
        self.h.scenarios(self.info_ok())
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'G1-exclusive-start'):
            self.h.run(self.plan_path, 'C1-info', auth)
        self.h.exclusive(self.plan_path, self.sha)
        other = self.h.authorize('0' * 64, ['C1-info'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'different plan'):
            self.h.run(self.plan_path, 'C1-info', other)
        expired = self.h.authorize(self.sha, ['C1-info'], window={'notBeforeUtc': '2020-01-01T00:00:00Z',
                                                                  'notAfterUtc': '2020-01-02T00:00:00Z'})
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'window'):
            self.h.run(self.plan_path, 'C1-info', expired)
        self.assertEqual(self.h.log.read_text(), '')
        self.assertEqual(self.h.run(self.plan_path, 'C1-info', auth), 0)
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, 'C1-info')['verdict'], 'PASS')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'retest'):
            self.h.run(self.plan_path, 'C1-info', auth)

    def test_evidence_directory_is_bound_to_the_plan(self):
        case = 'C1-info'
        self.h.exclusive(self.plan_path, self.sha)
        sibling = self.h.root / 'other-evidence'
        shutil.copytree(self.h.evidence, sibling)
        auth = self.h.authorize(self.sha, [case])
        self.h.scenarios(self.info_ok())
        spelling = self.h.root / 'same-evidence'
        spelling.symlink_to(self.h.evidence, target_is_directory=True)
        self.h.evidence = spelling
        self.assertEqual(self.h.run(self.plan_path, case, auth), 0)
        self.h.evidence = sibling
        with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)evidence'):
            self.h.run(self.plan_path, case, auth)
        with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)evidence'):
            self.h.quiet(self.plan_path, self.sha, 'C2-watch')
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)
        self.assertEqual([entry['event'] for entry in acceptance.read_registry(sibling)], ['ingested'])

    def test_legacy_evidence_alias_stays_readable_but_needs_a_new_plan_for_writes(self):
        canonical = self.h.evidence
        alias = self.h.root / 'legacy-alias'
        alias.symlink_to(canonical, target_is_directory=True)
        legacy_value = json.loads(self.plan_path.read_text())
        legacy_value['context']['evidenceRoot'] = str(alias)
        legacy = self.h.root / 'legacy-plan.json'
        legacy.write_text(json.dumps(legacy_value))
        legacy_plan, legacy_sha = acceptance.load_plan(legacy)
        case = 'C1-info'
        self.h.scenarios(self.info_ok())
        legacy_auth = self.h.authorize(legacy_sha, [case])
        # Model evidence produced before the canonical-root requirement.
        with (mock.patch.object(acceptance, 'validate_plan'),
              mock.patch.object(acceptance, '_evidence_root', return_value=canonical)):
            self.h.exclusive(legacy, legacy_sha)
            self.assertEqual(self.h.run(legacy, case, legacy_auth), 0)
        expected = r'(?is)(?=.*canonical)(?=.*new plan)(?=.*authoriz)'
        with self.assertRaisesRegex(acceptance.AcceptanceError, expected):
            acceptance.validate_plan(legacy_plan)
        with self.assertRaisesRegex(acceptance.AcceptanceError, expected):
            self.h.quiet(legacy, legacy_sha, case)
        with self.assertRaisesRegex(acceptance.AcceptanceError, expected):
            self.h.run(legacy, case, legacy_auth)
        summary = acceptance.summarize(canonical, [legacy])
        self.assertTrue(summary['integrity']['ok'])
        self.assertEqual(summary['workflows']['cliInfo']['status'], 'QUALIFIED')
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)

        fresh, fresh_plan, fresh_sha = self.h.plan(lambda data: data['run'].update(evidenceRoot=str(alias)))
        self.assertEqual(fresh_plan['context']['evidenceRoot'], str(canonical))
        self.h.quiet(fresh, fresh_sha, case)
        fresh_auth = self.h.authorize(fresh_sha, [case])
        self.assertEqual(self.h.run(fresh, case, fresh_auth), 0)

    def test_private_writers_refuse_a_symlink_to_the_checkout(self):
        checkout = self.h.root / 'checkout'
        checkout.mkdir()
        alias = self.h.root / 'aliased-checkout'
        alias.symlink_to(checkout, target_is_directory=True)
        self.h.evidence = alias / 'evidence'
        dns, _, _ = self.h.plan(lambda data: data['target'].update(
            host='openhop', addressPolicy='single-address-verified', resolvedAddress=HOST))
        with mock.patch.object(acceptance, 'ROOT', checkout), NoNetwork():
            with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)outside the checkout'):
                acceptance.retest(self.plan_path, 'C1-info', alias / 'retest', 'recheck')
            with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)outside the checkout'):
                self.h.exclusive(self.plan_path, self.sha)
            with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)outside the checkout'):
                acceptance.resolve(dns, self.h.evidence)
        self.assertEqual(list(checkout.iterdir()), [])

    def test_dns_preflight_observes_and_execution_uses_pinned_address(self):
        pinned = HOST
        p, plan, sha = self.h.plan(lambda data: data['target'].update(
            host='openhop', addressPolicy='single-address-verified', resolvedAddress=pinned))
        case_id = 'C1-info'
        case = next(c for c in plan['cases'] if c['id'] == case_id)
        self.assertIn(f'--tcp-host={pinned}', case['invocations'][0]['argv'])
        self.h.exclusive(p, sha)
        auth = self.h.authorize(sha, [case_id])
        self.h.scenarios(self.info_ok())

        def resolver_record(address):
            return (socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, '', (address, PORT))

        def verify_dns():
            with mock.patch.object(socket, 'getaddrinfo', return_value=[resolver_record(pinned)]) as lookup:
                resolution = acceptance.resolve(p, self.h.evidence)
            lookup.assert_called_once_with('openhop', PORT, type=socket.SOCK_STREAM)
            self.assertEqual(resolution['address'], pinned)

        verify_dns()
        with mock.patch.object(socket, 'getaddrinfo', return_value=[resolver_record('10.20.30.41')]):
            with self.assertRaises(acceptance.AcceptanceError):
                acceptance.resolve(p, self.h.evidence)
        with self.assertRaises(acceptance.AcceptanceError):
            self.h.run(p, case_id, auth)
        self.assertEqual(self.h.log.read_text(), '')
        verify_dns()
        dns_error = socket.gaierror(socket.EAI_NONAME, 'could not resolve openhop')
        with mock.patch.object(socket, 'getaddrinfo', side_effect=dns_error):
            with self.assertRaises(acceptance.AcceptanceError) as raised:
                acceptance.resolve(p, self.h.evidence)
        self.assertNotIn('openhop', str(raised.exception))
        latest = [e for e in acceptance.read_registry(self.h.evidence) if e['event'] == 'resolved'][-1]
        self.assertIsNone(latest['address'])
        self.assertFalse(latest['singleAddress'])
        with self.assertRaises(acceptance.AcceptanceError):
            self.h.run(p, case_id, auth)
        self.assertEqual(self.h.log.read_text(), '')
        verify_dns()
        with mock.patch.object(socket, 'getaddrinfo', side_effect=AssertionError('unexpected DNS lookup')):
            self.assertEqual(self.h.run(p, case_id, auth), 0)
        self.assertEqual(self.h.verdict(p, sha, case_id)['verdict'], 'PASS')
        summary = acceptance.summarize(self.h.evidence, [p])
        self.assertEqual(summary['deployment']['alias'], 'openhop-direct-tcp')
        self.assertNotIn(pinned, json.dumps(summary))

    def test_follow_on_case_needs_independent_quiescence(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C6-ping'])
        respond = datagram('respond', respond_result())
        self.h.scenarios({**self.info_ok(), 'respond:usb': {'sleep': 1.5, 'stdout': respond},
                          'ping:tcp': {'stdout': datagram('ping', ping_result())}})
        self.h.run(self.plan_path, 'C1-info', auth)
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, 'C6-ping', auth)
        self.h.quiet(self.plan_path, self.sha, 'C6-ping', source='local-eof')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, 'C6-ping', auth)
        self.h.quiet(self.plan_path, self.sha, 'C6-ping.alt')  # wrong target case
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, 'C6-ping', auth)

    def test_o3_sequential_fallback_requires_the_previous_end(self):
        self.h.exclusive(self.plan_path, self.sha)
        now = datetime.datetime.now(datetime.timezone.utc)
        interval = datetime.timedelta(milliseconds=100)
        state = self.h.state(self.plan_path)
        state['verdicts']['o3'] = {'base': 'O3-check-then-diagnostic', 'verdict': 'PASS',
                                   'endedUtc': (now - 2 * interval).isoformat()}
        previous = {'identity': (self.sha, 'prior'), 'caseId': 'C1-info',
                    'startedUtc': (now - interval).isoformat(), 'endedUtc': (now + interval).isoformat(),
                    'settled': True, 'unresolvedRemoteWork': False}
        state['timeline'].append(previous)
        boundary, reasons = acceptance.gate(self.case('A1-app-check'), now, state)
        self.assertIsNone(boundary)
        self.assertTrue(reasons)
        previous['endedUtc'] = now.isoformat()
        self.assertEqual(acceptance.gate(self.case('A1-app-check'), now, state), ('qualified-sequential', []))

    def test_repeated_case_id_in_another_plan_needs_new_quiescence(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.scenarios({'info:tcp': {
            'exit': 69, 'stderr': 'Error: Session failure: {"kind":"requestTimeout","stage":"initializing"}\n',
        }})
        auth = self.h.authorize(self.sha, ['C1-info'])
        self.assertEqual(self.h.run(self.plan_path, 'C1-info', auth), 1)

        later_path, later, later_sha = self.h.plan()
        self.assertEqual(later['context']['deploymentDigest'], self.plan['context']['deploymentDigest'])
        later_auth = self.h.authorize(later_sha, ['C1-info'])
        self.h.scenarios(self.info_ok())
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(later_path, 'C1-info', later_auth)
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)

        self.h.quiet(later_path, later_sha, 'C1-info')
        self.assertEqual(self.h.run(later_path, 'C1-info', later_auth), 0)
        verdict = self.h.verdict(later_path, later_sha, 'C1-info')
        self.assertEqual((verdict['verdict'], verdict['startBoundary']), ('PASS', 'quiescence-receipt'))

    def test_concurrent_executors_cannot_share_an_active_evidence_root(self):
        self.h.exclusive(self.plan_path, self.sha)
        release = self.h.root / 'release-first'
        self.h.scenarios({'info:tcp': {'stdout': info_stdout(), 'waitForFile': str(release)}})
        env = dict(os.environ, FAKE_MESHCTL_SCENARIO=str(self.h.scenario), FAKE_MESHCTL_LOG=str(self.h.log))
        later_path, _, later_sha = self.h.plan()

        case = 'C1-info'
        first_args = self.h.execute_args(self.plan_path, case, self.h.authorize(self.sha, [case]))
        later_args = self.h.execute_args(later_path, case, self.h.authorize(later_sha, [case]))
        with subprocess.Popen(first_args, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as first:
            try:
                deadline = time.monotonic() + 5
                while not self.h.log.stat().st_size and first.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertEqual(len(self.h.log.read_text().splitlines()), 1)
                for args in (first_args, later_args):
                    rejected = subprocess.run(args, env=env, capture_output=True, text=True, timeout=5)
                    self.assertEqual(rejected.returncode, 2, rejected.stdout + rejected.stderr)
                    self.assertIn('Another operation owns this evidence root', rejected.stderr)
                self.assertEqual(len(self.h.log.read_text().splitlines()), 1)
            finally:
                release.touch()
            stdout, stderr = first.communicate(timeout=10)
            self.assertEqual(first.returncode, 0, stdout + stderr)
        entries = acceptance.read_registry(self.h.evidence)
        self.assertEqual([entry['event'] for entry in entries], ['ingested', 'started', 'finished'])
        self.assertEqual(self.h.state(self.plan_path)['problems'], [])

    def test_concurrent_executor_cannot_enter_gate_before_reservation_is_written(self):
        case = 'C1-info'
        self.h.exclusive(self.plan_path, self.sha)
        self.h.scenarios(self.info_ok())
        auth = self.h.authorize(self.sha, [case])
        append = acceptance.append_registry

        def append_with_contender(root, entry):
            if entry['event'] == 'started':
                self.assertEqual([item['event'] for item in acceptance.read_registry(root)], ['ingested'])
                contender = subprocess.run(self.h.execute_args(self.plan_path, case, auth),
                                           capture_output=True, text=True, timeout=5)
                self.assertEqual(contender.returncode, 2, contender.stdout + contender.stderr)
                self.assertIn('Another operation owns this evidence root', contender.stderr)
                self.assertEqual(self.h.log.read_text(), '')
            append(root, entry)

        with mock.patch.object(acceptance, 'append_registry', side_effect=append_with_contender):
            self.assertEqual(self.h.run(self.plan_path, case, auth), 0)
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)

    def test_unfinished_reservation_blocks_other_cases_without_process_evidence(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C2-watch'])
        with mock.patch.object(acceptance, 'run_case', side_effect=RuntimeError('test interruption')):
            with self.assertRaisesRegex(RuntimeError, 'test interruption'):
                self.h.run(self.plan_path, 'C1-info', auth)
        state = self.h.state(self.plan_path)
        self.assertIn('C1-info invocation did not record completion', state['problems'])
        [unsettled] = state['timeline']
        self.assertEqual(unsettled['caseId'], 'C1-info')
        self.assertIsNone(unsettled['endedUtc'])
        self.assertFalse(unsettled['settled'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'did not record completion'):
            self.h.run(self.plan_path, 'C2-watch', auth)
        self.assertEqual(self.h.log.read_text(), '')

    def test_ping_pair_receiver_first_then_summary(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C6-ping'], sends=2)
        self.h.scenarios({**self.info_ok(),
                          'respond:usb': {'sleep': 1.5, 'stdout': datagram('respond', respond_result())},
                          'ping:tcp': {'stdout': datagram('ping', ping_result())}})
        self.h.run(self.plan_path, 'C1-info', auth)
        self.h.quiet(self.plan_path, self.sha, 'C6-ping')
        self.assertEqual(self.h.run(self.plan_path, 'C6-ping', auth), 0)
        logged = [json.loads(line) for line in self.h.log.read_text().splitlines()]
        order = [a[0] if a[0] == 'info' else a[2] for a in logged]
        self.assertEqual(order, ['info', 'respond', 'ping'])  # receiver first
        verdict = self.h.verdict(self.plan_path, self.sha, 'C6-ping')
        self.assertEqual((verdict['verdict'], verdict['startBoundary']), ('PASS', 'quiescence-receipt'))
        self.assertTrue(verdict['claims']['exactPingPong'])
        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertTrue(summary['integrity']['ok'])
        self.assertEqual(summary['applicationSends'], {'known': 2, 'upperBound': 2, 'allKnown': True})
        self.assertEqual(summary['workflows']['cliInfo']['status'], 'QUALIFIED')
        self.assertEqual(summary['workflows']['cliPing']['status'], 'UNVERIFIED')  # boundary case not run
        self.assertEqual(summary['workflows']['replacement']['status'], 'UNVERIFIED')
        self.assertEqual(summary['cases']['C3-send']['verdict'], 'NOT_RUN')
        self.assertIn('CURRENT_BEHAVIOR_VERIFIED', summary['ledger']['binaryStreamProtocol'])
        self.assertIn('PENDING_VERIFICATION', summary['ledger']['replyIsolation'])
        self.assertNotIn(HOST, json.dumps(summary))
        # A further authorized case cannot exceed the remaining send ceiling.
        auth3 = self.h.authorize(self.sha, ['C7-respond'], sends=2)
        self.h.quiet(self.plan_path, self.sha, 'C7-respond')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'send ceiling'):
            self.h.run(self.plan_path, 'C7-respond', auth3)

    def observed_attachment(self):
        path = self.h.root / 'observation.json'
        path.write_text('{"source":"test observer"}\n')
        return [{'path': str(path), 'sha256': acceptance.sha256(path.read_bytes())}]

    def test_native_listen_needs_independent_receipt_for_this_raw_datagram(self):
        self.h.exclusive(self.plan_path, self.sha)
        send, listen = 'C3-send', 'C5-listen'
        auth = self.h.authorize(self.sha, ['C1-info', send, listen], sends=2)
        send_stdout = datagram('send', {'send': send_facts()})
        listen_end = json.loads(datagram('listen', {'reception': reception()})) | {'event': 'end'}
        end_stdout = json.dumps(listen_end) + '\n'

        def listen_event(case_id, channel):
            return json.dumps({'schemaVersion': 1, 'command': 'datagram', 'operation': 'listen',
                               'event': 'datagram', 'channelIndex': channel, 'dataType': 65535,
                               'payloadLength': self.case(case_id)['recipe']['content']['bytes']}) + '\n'

        def raw_observation(case_id, sender_label, receiver_label):
            run = self.h.verdict(self.plan_path, self.sha, case_id)
            self.assertEqual(run['verdict'], 'UNVERIFIED')
            folder = self.h.evidence / case_id / run['invocationId']
            sender = json.loads((folder / f'{sender_label}.process.json').read_text())
            receiver = json.loads((folder / f'{receiver_label}.process.json').read_text())
            payload = bytes.fromhex(self.case(case_id)['recipe']['content']['hex'])
            body = {'payloadSha256': acceptance.sha256(payload),
                    'transmittedUtc': sender['startedUtc'], 'receivedUtc': sender['endedUtc']}
            return run, folder, receiver, body

        def listener_attachment(case_id, run, body, **overrides):
            source = self.h.root / f'{case_id}-listener.json'
            trace = {'invocationId': run['invocationId'], 'payloadSha256': body['payloadSha256'],
                     'deliveredUtc': body['receivedUtc'], 'datagramIndex': 0, **overrides}
            source.write_text(json.dumps(trace))
            digest = acceptance.sha256(source.read_bytes())
            return {'path': str(source), 'sha256': digest}

        def matches(case_id, run, receipt, retained):
            entry = next(i for i in acceptance.read_registry(self.h.evidence)
                         if i['event'] == 'started' and i['caseId'] == case_id)
            return acceptance._case_observation_matches(
                receipt, self.case(case_id), self.plan, entry, run, self.h.evidence, receipt_folder=retained)

        self.h.scenarios({**self.info_ok(), 'send:tcp': {'stdout': send_stdout},
                          'listen:usb': {'prefixStdout': listen_event(send, 2), 'sleep': 1.5, 'stdout': end_stdout},
                          'send:usb': {'stdout': send_stdout},
                          'listen:tcp': {'sleep': 1.5, 'stdout': listen_event(listen, 1) + end_stdout}})
        self.assertEqual(self.h.run(self.plan_path, 'C1-info', auth), 0)
        self.h.quiet(self.plan_path, self.sha, send)
        self.assertEqual(self.h.run(self.plan_path, send, auth), 1)
        send_run, send_folder, send_receiver, send_body = raw_observation(send, 'P', 'X')
        self.assertEqual(json.loads((send_folder / 'notes.json').read_text())['datagramsBeforeSend'], 1)
        self.assertFalse(send_run['claims'].get('rfForward', False))
        air_only = self.h.receipt(self.plan_path, self.sha, send, 'raw-rf', send_body,
                                  started=send_receiver['startedUtc'], ended=send_receiver['endedUtc'],
                                  evidence_files=self.observed_attachment())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, send)['verdict'], 'UNVERIFIED')
        early_datagram = listener_attachment(send, send_run, send_body)
        cached_receipt = json.loads((air_only / 'receipt.json').read_text()) | {
            'body': dict(send_body, listenerEvidenceSha256=early_datagram['sha256']),
            'evidenceFiles': [early_datagram],
        }
        synthetic = self.h.root / 'cached-receipt'
        synthetic.mkdir()
        shutil.copyfile(early_datagram['path'], synthetic / acceptance._attachment_name(early_datagram))
        self.assertFalse(matches(send, send_run, cached_receipt, synthetic))

        self.h.quiet(self.plan_path, self.sha, listen)
        self.assertEqual(self.h.run(self.plan_path, listen, auth), 1)
        run, folder, receiver, radio_body = raw_observation(listen, 'X', 'P')
        self.assertEqual(json.loads((folder / 'notes.json').read_text())['datagramsBeforeSend'], 0)
        span = {'started': receiver['startedUtc'], 'ended': receiver['endedUtc']}
        radio_attachment = self.observed_attachment()[0]
        original = self.h.receipt(self.plan_path, self.sha, listen, 'raw-rf', radio_body,
                                  started=radio_body['transmittedUtc'], ended=receiver['endedUtc'],
                                  evidence_files=[radio_attachment])
        archived_files = {path.name: path.read_bytes() for path in original.iterdir()}
        registry_before = acceptance.read_registry(self.h.evidence)
        original_record = next(row for row in registry_before if row.get('receiptId') == original.name)
        before = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(before['workflows']['cliListen']['status'], 'UNVERIFIED')
        invoked_before = self.h.log.read_bytes()

        invalid = listener_attachment(listen, run, radio_body, invocationId=send_run['invocationId'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'verified listener delivery'):
            self.h.receipt(self.plan_path, self.sha, listen, 'raw-rf',
                           dict(radio_body, listenerEvidenceSha256=invalid['sha256']),
                           **span, evidence_files=[invalid])
        self.assertEqual(acceptance.read_registry(self.h.evidence), registry_before)
        self.assertEqual(list(original.parent.iterdir()), [original])

        attachment = listener_attachment(listen, run, radio_body)
        body = dict(radio_body, listenerEvidenceSha256=attachment['sha256'])
        retained = self.h.receipt(self.plan_path, self.sha, listen, 'raw-rf', body,
                                  **span, evidence_files=[attachment])
        after = acceptance.read_registry(self.h.evidence)
        self.assertEqual(after[:-1], registry_before)
        self.assertEqual(after[-1]['receiptId'], retained.name)
        self.assertEqual(after[-1]['supplementsReceiptId'], original_record['receiptId'])
        self.assertEqual({path.name: path.read_bytes() for path in original.iterdir()}, archived_files)
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, listen)['verdict'], 'PASS')
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(summary['workflows']['cliListen']['status'], 'QUALIFIED')
        self.assertEqual(summary['workflows']['cliSend']['status'], 'UNVERIFIED')
        self.assertEqual(summary['applicationSends'], before['applicationSends'])
        self.assertEqual(self.h.log.read_bytes(), invoked_before)
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'already has a receipt'):
            self.h.receipt(self.plan_path, self.sha, listen, 'raw-rf', body,
                           **span, evidence_files=[attachment])
        self.assertEqual(acceptance.read_registry(self.h.evidence), after)

        for defect in ('missing-original', 'foreign-original', 'later-original', 'missing-original-attachment'):
            with self.subTest(supplement=defect):
                archive = self.h.root / defect
                shutil.copytree(self.h.evidence, archive)
                archived_original = archive / original.relative_to(self.h.evidence)
                rows = after
                if defect == 'missing-original':
                    shutil.rmtree(archived_original)
                    rows = [row for row in rows if row != original_record]
                elif defect == 'foreign-original':
                    rows = after[:-1] + [dict(after[-1], supplementsReceiptId=air_only.name)]
                elif defect == 'later-original':
                    rows = [row for row in rows if row != original_record] + [original_record]
                else:
                    (archived_original / acceptance._attachment_name(radio_attachment)).unlink()
                (archive / 'registry.jsonl').write_text(''.join(json.dumps(row) + '\n' for row in rows))
                broken = acceptance.summarize(archive, [self.plan_path])
                self.assertFalse(broken['integrity']['ok'])
                self.assertTrue(any('raw RF supplement' in reason for reason in broken['integrity']['problems']))
                self.assertEqual(broken['cases'][listen]['verdict'], 'UNVERIFIED')

        receipt = json.loads((retained / 'receipt.json').read_text())
        start = acceptance.parse_utc(radio_body['transmittedUtc'], 'transmittedUtc')
        bad_bodies = [radio_body, dict(body, payloadSha256='0' * 64),
                      dict(body, transmittedUtc=(start - datetime.timedelta(milliseconds=20)).isoformat()),
                      dict(body, receivedUtc=receiver['startedUtc'])]
        for bad in bad_bodies:
            with self.subTest(body=bad):
                self.assertFalse(matches(listen, run, dict(receipt, body=bad), retained))
        for overrides in ({'invocationId': send_run['invocationId']}, {'datagramIndex': 1},
                          {'deliveredUtc': receiver['startedUtc']}, {'payloadSha256': '0' * 64},
                          {'unexpected': 'extra field'}):
            with self.subTest(delivery=overrides):
                wrong = listener_attachment(listen, run, radio_body, **overrides)
                shutil.copyfile(wrong['path'], synthetic / acceptance._attachment_name(wrong))
                other = dict(receipt, body=dict(body, listenerEvidenceSha256=wrong['sha256']), evidenceFiles=[wrong])
                self.assertFalse(matches(listen, run, other, synthetic))

        (retained / acceptance._attachment_name(attachment)).unlink()
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, listen)['verdict'], 'UNVERIFIED')

    def test_response_budget_requires_one_pong_and_independent_deferral(self):
        case = 'C10-response-timeout'
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', case], sends=2)
        timeout = ping_result() | {
            'reason': 'responseTimeout', 'roundTripSucceeded': False, 'matchingPongObserved': False,
            'applicationRttUs': None, 'send': send_facts(False, True) | {'localWriteCompleted': True},
        }
        scenarios = {**self.info_ok(), 'ping:tcp': {
            'sleep': 0.1, 'stdout': datagram('ping', timeout, 69, 'task_failure'), 'exit': 69,
        }, 'respond:usb': {'sleep': 1.5, 'stdout': datagram('respond', respond_result())}}
        self.h.scenarios(scenarios)
        self.h.run(self.plan_path, 'C1-info', auth)
        self.h.quiet(self.plan_path, self.sha, case)
        self.assertEqual(self.h.run(self.plan_path, case, auth), 1)
        run = self.h.verdict(self.plan_path, self.sha, case)
        self.assertEqual(run['verdict'], 'UNVERIFIED')
        observed = run['startedUtc']
        folder = self.h.receipt(self.plan_path, self.sha, case, 'response-budget',
                                {'deferredUtc': observed, 'deferredMicroseconds': 3_000_000},
                                started=observed, ended=run['endedUtc'], evidence_files=self.observed_attachment())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, case)['verdict'], 'PASS')
        root = self.h.evidence
        state = self.h.state(self.plan_path)
        observation = next(item['receipt'] for item in state['receipts'] if item['caseId'] == case)
        entry = next(item for item in acceptance.read_registry(root)
                     if item['event'] == 'started' and item['caseId'] == case)
        for at, expected in ((run['startedUtc'], False), (run['endedUtc'], True)):
            with self.subTest(first_transmission_utc=at):
                late = {**observation, 'body': {'firstTransmissionUtc': at}}
                acceptance.validate_receipt(late)
                self.assertEqual(acceptance._case_observation_matches(
                    late, self.case(case), self.plan, entry, run, root), expected)
        retry_path = acceptance.retest(self.plan_path, case, self.h.root / 'retest', 'No confirmed PONG')
        retry, retry_sha = acceptance.load_plan(retry_path)
        retry_case = retry['cases'][0]['id']
        self.h.quiet(retry_path, retry_sha, retry_case)
        retry_auth = self.h.authorize(retry_sha, [retry_case], sends=2)
        scenarios['respond:usb']['stdout'] = datagram('respond', respond_result(attempts=0))
        self.h.scenarios(scenarios)
        self.assertEqual(self.h.run(retry_path, retry_case, retry_auth), 1)
        self.assertEqual(self.h.verdict(retry_path, retry_sha, retry_case)['verdict'], 'FAIL')
        next(folder.glob('file-*')).unlink()
        verdict = self.h.verdict(self.plan_path, self.sha, case)
        self.assertEqual(verdict['verdict'], 'UNVERIFIED')
        self.assertFalse(verdict['claims']['responseBudgetReceipt'])

    def test_fault_needs_matching_authorization_and_observation_after_ready(self):
        case = 'C12-fault'
        self.h.exclusive(self.plan_path, self.sha)
        wrong = self.h.authorize(self.sha, [case], sends=0, faults=['tcp-disconnect'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'fault boundary from this plan'):
            self.h.run(self.plan_path, case, wrong)
        self.assertEqual(self.h.log.read_text(), '')
        ready = json.loads(info_stdout()) | {'command': 'watch', 'event': 'ready', 'sessionClosed': False}
        watch = {'schemaVersion': 1, 'command': 'watch'}
        failed = (watch | {'event': 'failure', 'kind': 'disconnected'},
                  watch | {'event': 'end', 'reason': 'session_failure', 'exitCode': 69, 'cleanup': 'succeeded'})
        self.h.scenarios({'watch:tcp': {'prefixStdout': json.dumps(ready) + '\n', 'sleep': 0.2, 'exit': 69,
                                       'stdout': ''.join(json.dumps(line) + '\n' for line in failed)}})
        auth = self.h.authorize(self.sha, [case], sends=0)
        self.assertEqual(self.h.run(self.plan_path, case, auth), 1)
        run = self.h.verdict(self.plan_path, self.sha, case)
        self.assertEqual(run['verdict'], 'UNVERIFIED')
        folder = self.h.evidence / case / run['invocationId']
        observed = json.loads((folder / 'watch-ready.json').read_text())['observedUtc']
        receipt = self.h.receipt(self.plan_path, self.sha, case, 'fault',
                                 {'boundary': 'tcp-disconnect', 'actionUtc': observed},
                                 started=run['startedUtc'], ended=run['endedUtc'],
                                 evidence_files=self.observed_attachment())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, case)['verdict'], 'UNVERIFIED')
        self.assertTrue(receipt.is_dir())
        root = self.h.evidence
        entry = next(item for item in acceptance.read_registry(root) if item['event'] == 'started')
        observation = json.loads((receipt / 'receipt.json').read_text())
        for at, expected in ((run['startedUtc'], False), (observed, True)):
            with self.subTest(action_utc=at):
                matching = {**observation, 'body': {'boundary': 'modem-loss', 'actionUtc': at}}
                self.assertEqual(acceptance._case_observation_matches(
                    matching, self.case(case), self.plan, entry, run, root), expected)

    def test_failed_receiver_never_starts_the_initiator(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C6-ping'])
        self.h.scenarios({**self.info_ok(), 'respond:usb': {'exit': 69, 'stderr': 'Error: Session failure: {}\n',
                                                            'stdout': datagram('respond', None, 69, 'task_failure')}})
        self.h.run(self.plan_path, 'C1-info', auth)
        self.h.quiet(self.plan_path, self.sha, 'C6-ping')
        self.assertEqual(self.h.run(self.plan_path, 'C6-ping', auth), 1)
        self.assertEqual(len(self.h.log.read_text().splitlines()), 2)
        verdict = self.h.verdict(self.plan_path, self.sha, 'C6-ping')
        self.assertEqual(verdict['verdict'], 'FAIL')
        sends = [i for i in self.h.state(self.plan_path)['invocations'] if i['caseId'] == 'C6-ping']
        # The counterpart's send facts are unknown, so its ceiling stays reserved.
        self.assertEqual(sum(i['sendUpperBound'] for i in sends), 1)

    def test_active_cancel_after_counterpart_pong(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C11-cancel'])
        canceled = respond_result(reason='canceled', stop=None)
        self.h.scenarios({**self.info_ok(), 'respond:tcp': {'waitForSigint': True, 'sigintStdout': datagram(
                              'respond', canceled, 130, 'sigint')},
                          'ping:usb': {'stdout': datagram('ping', ping_result())}})
        self.h.run(self.plan_path, 'C1-info', auth)
        self.h.quiet(self.plan_path, self.sha, 'C11-cancel')
        self.assertEqual(self.h.run(self.plan_path, 'C11-cancel', auth), 0)
        verdict = self.h.verdict(self.plan_path, self.sha, 'C11-cancel')
        self.assertEqual(verdict['verdict'], 'PASS')
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertTrue(summary['binaryCapability']['0x0A-empty'])
        self.assertTrue(summary['binaryCapability']['0x83'])
        folder = next((self.h.evidence / 'C11-cancel').iterdir())
        self.assertTrue((folder / 'signal-precondition.json').exists())

    def test_watchdog_reclaim_is_blocked_and_blocks_the_next_case(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info', 'C2-watch'])
        self.h.scenarios({'info:tcp': {'sleep': 30, 'stdout': info_stdout()}})
        case = self.case('C1-info')
        case['invocations'][0]['watchdogSeconds'] = 1
        with mock.patch.object(acceptance, 'validate_plan'), \
                mock.patch.object(acceptance, 'load_plan', return_value=(self.plan, self.sha)):
            self.assertEqual(self.h.run(self.plan_path, 'C1-info', auth), 1)
            state = acceptance.evaluate_evidence(self.h.evidence, [(self.plan, self.sha)])
            self.assertEqual(state['verdicts'][f'{self.sha}:C1-info']['verdict'], 'BLOCKED')
            with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
                self.h.run(self.plan_path, 'C2-watch', auth)

    def test_changed_product_bytes_refuse_execution(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info'])
        (self.h.bundle / 'lib/libsqlite3.dylib').write_bytes(b'changed')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'bytes'):
            self.h.run(self.plan_path, 'C1-info', auth)

    def test_existing_plan_with_external_link_refuses_execution(self):
        external = self.h.root / 'outside-library'
        external.write_bytes(b'new build')
        library = self.h.bundle / 'lib/libsqlite3.dylib'
        library.unlink()
        library.symlink_to(external)
        legacy = self.plan['products']['cli']['inventory'] | {
            'lib/libsqlite3.dylib': 'symlink:' + str(external),
        }
        inventory = acceptance.inventory
        # Model a plan prepared before external bundle links were rejected.
        with mock.patch.object(acceptance, 'inventory', side_effect=lambda path:
                               legacy if Path(path) == self.h.bundle else inventory(path)):
            plan_path, _, sha = self.h.plan()
        self.h.exclusive(plan_path, sha)
        self.h.scenarios(self.info_ok())
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'outside the bundle'):
            self.h.run(plan_path, 'C1-info', self.h.authorize(sha, ['C1-info'], sends=0))
        self.assertEqual(self.h.log.read_text(), '')
        self.assertTrue(all(entry['event'] != 'started' for entry in acceptance.read_registry(self.h.evidence)))

    def test_integrity_problems_disqualify_the_summary(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info'])
        self.h.scenarios(self.info_ok())
        self.h.run(self.plan_path, 'C1-info', auth)
        stray = self.h.evidence / 'C1-info' / 'unregistered'
        stray.mkdir()
        (stray / 'P.process.json').write_text('{}')
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(summary['workflows']['cliInfo']['status'], 'UNVERIFIED')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'integrity'):
            self.h.run(self.plan_path, 'C2-watch', self.h.authorize(self.sha, ['C2-watch']))
        receipt = next((self.h.evidence / 'receipts' / 'G1-exclusive-start').iterdir()) / 'receipt.json'
        receipt.write_text(receipt.read_text().replace('"product"', '"other"', 1))
        problems = acceptance.evaluate_evidence(self.h.evidence, [(self.plan, self.sha)])['problems']
        self.assertTrue(any('changed' in p for p in problems))

    def test_completed_invocation_with_missing_process_record_retains_send_ceiling(self):
        case = 'C4-send-err'
        self.h.exclusive(self.plan_path, self.sha)
        send = send_facts(accepted=False) | {'localWriteCompleted': True}
        failure = {'session': {'kind': 'deviceRejected', 'commandOpcode': 0x3E, 'deviceErrorCode': 2}}
        self.h.scenarios({**self.info_ok(), 'send:tcp': {
            'stdout': datagram('send', {'send': send}, 69, 'task_failure', failure), 'exit': 69,
        }})
        auth = self.h.authorize(self.sha, [case, 'C1-info'], sends=1)
        self.assertEqual(self.h.run(self.plan_path, case, auth), 0)
        self.assertEqual(acceptance.summarize(self.h.evidence, [self.plan_path])['applicationSends'],
                         {'known': 1, 'upperBound': 1, 'allKnown': True})
        next((self.h.evidence / case).iterdir()).joinpath('P.process.json').unlink()
        state = self.h.state(self.plan_path)
        self.assertTrue(any(case in problem and 'process' in problem for problem in state['problems']))
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(summary['applicationSends'], {'known': 0, 'upperBound': 1, 'allKnown': False})
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'integrity'):
            self.h.run(self.plan_path, 'C1-info', auth)
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)

    def test_reconciliation_checks_every_retained_attachment_without_the_originals(self):
        attachments = []
        for label in ('first', 'second'):
            source = self.h.root / label / 'observation.txt'
            source.parent.mkdir()
            source.write_text(label)
            attachments.append({'path': str(source), 'sha256': acceptance.sha256(source.read_bytes())})
        folder = self.h.exclusive(self.plan_path, self.sha, evidence_files=attachments)
        copies = [folder / f"file-{item['sha256'][:16]}-observation.txt" for item in attachments]
        for item in attachments:
            Path(item['path']).unlink()
        with NoNetwork():
            self.assertEqual(self.h.verdict(self.plan_path, self.sha, 'G1-exclusive-start')['verdict'], 'PASS')
            self.assertEqual(self.h.state(self.plan_path)['problems'], [])

        copies[0].write_text('mutated')
        copies[1].unlink()
        state = self.h.state(self.plan_path)
        self.assertEqual(state['verdicts'][f'{self.sha}:G1-exclusive-start']['verdict'], 'UNVERIFIED')
        for index in (1, 2):
            self.assertIn(f'retained attachment {index} for G1-exclusive-start is missing or changed',
                          state['problems'])
        self.assertFalse(acceptance.summarize(self.h.evidence, [self.plan_path])['integrity']['ok'])

    def test_attachment_mapping_rejects_a_colliding_prefix_and_basename(self):
        for basename in ('observation.txt', 'Observation.txt'):
            with self.subTest(basename=basename):
                attachments = [
                    {'path': '/fixture/first/observation.txt', 'sha256': 'a' * 16 + 'b' * 48},
                    {'path': f'/fixture/second/{basename}', 'sha256': 'a' * 16 + 'c' * 48},
                ]
                with self.assertRaisesRegex(acceptance.AcceptanceError, 'ambiguous retained attachment'):
                    self.h.exclusive(self.plan_path, self.sha, evidence_files=attachments)

    def test_receipt_registry_missing_identity_is_an_integrity_problem(self):
        self.h.exclusive(self.plan_path, self.sha)
        registry = self.h.evidence / 'registry.jsonl'
        [entry] = acceptance.read_registry(self.h.evidence)
        for field in ('kind', 'receiptId', 'receiptSha256'):
            with self.subTest(field=field):
                damaged = {key: value for key, value in entry.items() if key != field}
                registry.write_text(json.dumps(damaged) + '\n')
                summary = acceptance.summarize(self.h.evidence, [self.plan_path])
                self.assertFalse(summary['integrity']['ok'])
                self.assertIn(f'receipt registry entry has missing or invalid fields: {field}',
                              summary['integrity']['problems'])
                with self.assertRaisesRegex(acceptance.AcceptanceError, 'malformed receipt registry'):
                    self.h.exclusive(self.plan_path, self.sha)
                self.assertEqual(acceptance.read_registry(self.h.evidence), [damaged])

    def app_common(self):
        app = self.plan['products']['app']
        return {'app': {'inventorySha256': app['inventorySha256'], 'codesignVerified': True,
                        'developmentTransport': False, 'fakeProbe': False}, 'targetAlias': 'openhop-direct-tcp'}

    def check_body(self):
        return {**self.app_common(), 'appSends': 0, 'check': {
            'initializationCompleted': True, 'targetKind': 'tcp', 'sessionCleanup': 'succeeded',
            'observerCleanup': 'succeeded', 'gateReleased': True}}

    def test_app_receipt_needs_g1(self):
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                       source='operator-controlled-observation', touches=True)
        verdict = self.h.verdict(self.plan_path, self.sha, 'A1-app-check')
        self.assertEqual(verdict['verdict'], 'UNCONFIRMED')
        self.assertTrue(any('G1' in r for r in verdict['reasons']))
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'NOT_QUALIFIED')

    def test_failed_app_start_does_not_clear_unresolved_cli_work(self):
        info, check, controlled_err = 'C1-info', 'A1-app-check', 'C4-send-err'
        self.h.exclusive(self.plan_path, self.sha)
        now = datetime.datetime.now(datetime.timezone.utc)
        o3 = 'O3-check-then-diagnostic'
        ordering = [event('dispatched', 'A'), event('written', 'A', destination='A'), event('localRelease', 'A'),
                    event('remoteQuiescent', 'A'), event('accepted', 'B'), event('written', 'B', destination='B')]
        self.h.receipt(self.plan_path, self.sha, o3, 'ownership', {'mode': 'reply-binding', 'events': ordering},
                       source='server-instrumentation', touches=True,
                       started=(now - datetime.timedelta(milliseconds=600)).isoformat(),
                       ended=(now - datetime.timedelta(milliseconds=300)).isoformat())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, o3)['verdict'], 'PASS')

        self.h.scenarios({'info:tcp': {
            'sleep': 0.2, 'exit': 69,
            'stderr': 'Error: Session failure: {"kind":"requestTimeout","stage":"initializing"}\n',
        }})
        auth = self.h.authorize(self.sha, [info, controlled_err])
        self.assertEqual(self.h.run(self.plan_path, info, auth), 1)
        [prior] = [row for row in self.h.state(self.plan_path)['timeline'] if row['caseId'] == info]
        self.assertTrue(prior['unresolvedRemoteWork'])
        cli_start = acceptance.parse_utc(prior['startedUtc'], 'startedUtc')
        cli_end = acceptance.parse_utc(prior['endedUtc'], 'endedUtc')
        app_start = cli_start + (cli_end - cli_start) / 2
        self.h.receipt(self.plan_path, self.sha, check, 'app', self.check_body(),
                       source='operator-controlled-observation', touches=True,
                       started=app_start.isoformat(), ended=acceptance.utc())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, check)['verdict'], 'UNCONFIRMED')

        send = send_facts(accepted=False) | {'localWriteCompleted': True}
        failure = {'session': {'kind': 'deviceRejected', 'commandOpcode': 0x3E, 'deviceErrorCode': 2}}
        self.h.scenarios({'send:tcp': {'stdout': datagram('send', {'send': send}, 69, 'task_failure', failure),
                                       'exit': 69}})
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, controlled_err, auth)
        self.assertEqual(len(self.h.log.read_text().splitlines()), 1)

        self.h.quiet(self.plan_path, self.sha, controlled_err)
        self.assertEqual(self.h.run(self.plan_path, controlled_err, auth), 0)
        verdict = self.h.verdict(self.plan_path, self.sha, controlled_err)
        self.assertEqual((verdict['verdict'], verdict['startBoundary']), ('PASS', 'quiescence-receipt'))

    def test_app_sends_above_case_limit_are_counted_and_block_remaining_budget(self):
        self.h.exclusive(self.plan_path, self.sha)
        now = datetime.datetime.now(datetime.timezone.utc)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', dict(self.check_body(), appSends=3),
                       source='operator-controlled-observation', touches=True,
                       started=(now - datetime.timedelta(milliseconds=600)).isoformat(),
                       ended=(now - datetime.timedelta(milliseconds=300)).isoformat())
        verdict = self.h.verdict(self.plan_path, self.sha, 'A1-app-check')
        self.assertEqual(verdict['verdict'], 'FAIL')
        self.assertTrue(any('send' in reason for reason in verdict['reasons']))
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(summary['applicationSends'], {'known': 3, 'upperBound': 3, 'allKnown': True})

        case = 'C1-info'
        self.h.quiet(self.plan_path, self.sha, case)
        auth = self.h.authorize(self.sha, ['A1-app-check', case], sends=2)
        self.h.scenarios(self.info_ok())
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'send ceiling'):
            self.h.run(self.plan_path, case, auth)
        self.assertEqual(self.h.log.read_text(), '')

    def test_recorded_app_inventory_failure_overrides_the_declared_digest(self):
        self.h.exclusive(self.plan_path, self.sha)
        binary = self.h.app / 'Contents/MacOS/Meshchan'
        attachment = self.observed_attachment()[0]
        original = binary.read_bytes()
        binary.write_bytes(b'changed after planning')
        folder = self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                                source='operator-controlled-observation', touches=True, evidence_files=[attachment])
        binary.write_bytes(original)
        verdict = self.h.verdict(self.plan_path, self.sha, 'A1-app-check')
        self.assertEqual(verdict['verdict'], 'FAIL')
        self.assertTrue(any('not independently verified' in reason for reason in verdict['reasons']))
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'NOT_QUALIFIED')

        retained = folder / acceptance._attachment_name(attachment)
        retained.unlink()
        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        case = summary['cases']['A1-app-check']
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(case['verdict'], 'FAIL')
        self.assertTrue(any('not independently verified' in reason for reason in case['reasons']))
        self.assertIn('retained receipt attachments are incomplete or changed', case['reasons'])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'NOT_QUALIFIED')
        shutil.copyfile(attachment['path'], retained)

        sidecar = folder / 'app-integrity.json'
        sidecar.write_text(sidecar.read_text().replace('changed', 'verified'))
        state = self.h.state(self.plan_path)
        self.assertEqual(state['verdicts'][f'{self.sha}:A1-app-check']['verdict'], 'UNVERIFIED')
        self.assertIn('App integrity record for A1-app-check is missing, malformed or changed', state['problems'])

    def test_inconsistent_planned_app_inventory_blocks_validation_and_ingest(self):
        self.plan['products']['app']['inventory']['Contents/MacOS/Meshchan'] = '0' * 64
        self.plan_path.write_bytes(acceptance.canonical(self.plan))
        _, self.sha = acceptance.load_plan(self.plan_path)
        with NoNetwork():
            with self.assertRaisesRegex(acceptance.AcceptanceError, 'App inventory.*digest'):
                acceptance.validate_plan(self.plan)
            with self.assertRaisesRegex(acceptance.AcceptanceError, 'App inventory.*digest'):
                self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                               source='operator-controlled-observation', touches=True)
        self.assertEqual(acceptance.read_registry(self.h.evidence), [])
        self.assertFalse((self.h.evidence / 'receipts').exists())

    def test_retained_app_measurement_cannot_confirm_an_inconsistent_plan(self):
        app = self.plan['products']['app']
        app['inventory']['Contents/MacOS/Meshchan'] = '0' * 64
        self.plan_path.write_bytes(acceptance.canonical(self.plan))
        _, self.sha = acceptance.load_plan(self.plan_path)
        self.h.exclusive(self.plan_path, self.sha)
        # Model a v2 sidecar registered before the plan's inventory was checked.
        with NoNetwork(), mock.patch.object(
            acceptance, '_planned_app_inventory_digest', return_value=app['inventorySha256']
        ):
            self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                           source='operator-controlled-observation', touches=True,
                           started=acceptance.utc(), ended=acceptance.utc())
            self.assertEqual(acceptance.summarize(self.h.evidence, [self.plan_path])
                             ['workflows']['appCheck']['status'], 'QUALIFIED')
        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'UNVERIFIED')
        self.assertEqual(summary['applicationSends'], {'known': 0, 'upperBound': 0, 'allKnown': True})

    def test_unavailable_app_receipt_plan_blocks_qualification_and_execution(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                       source='operator-controlled-observation', touches=True,
                       started=acceptance.utc(), ended=acceptance.utc())
        second_path, _, second_sha = self.h.plan(lambda data: data['run'].update(planRevision=2))
        case = 'A3-app-cancel'
        folder = self.h.receipt(second_path, second_sha, case, 'app', dict(self.app_common(), appSends=1),
                                source='operator-controlled-observation', touches=True, unresolved=True,
                                started=acceptance.utc(), ended=acceptance.utc())
        entries = acceptance.read_registry(self.h.evidence)
        del entries[-1]['planPath']
        registry = self.h.evidence / 'registry.jsonl'
        registry.write_text(''.join(json.dumps(entry) + '\n' for entry in entries))

        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
            self.assertFalse(summary['integrity']['ok'])
            self.assertIn(f'Retained App receipt for {case} has no available matching plan',
                          summary['integrity']['problems'])
            self.assertEqual(summary['workflows']['appCheck']['status'], 'UNVERIFIED')
            self.assertTrue(acceptance.summarize(self.h.evidence, [self.plan_path, second_path])['integrity']['ok'])

            (folder / 'app-integrity.json').unlink()
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
            self.assertFalse(summary['integrity']['ok'])
            self.assertEqual(summary['workflows']['appCheck']['status'], 'UNVERIFIED')
            with self.assertRaisesRegex(acceptance.AcceptanceError, 'Reconcile evidence integrity'):
                self.h.run(self.plan_path, 'C1-info', self.h.authorize(self.sha, ['C1-info']))

            summary = acceptance.summarize(self.h.evidence, [self.plan_path, second_path])
            self.assertFalse(summary['integrity']['ok'])
            self.assertIn(f'App integrity record for {case} is missing, malformed or changed',
                          summary['integrity']['problems'])
            self.assertEqual(summary['applicationSends'], {'known': 1, 'upperBound': 1, 'allKnown': True})

    def test_missing_app_attachment_keeps_confirmed_send_overrun(self):
        self.h.exclusive(self.plan_path, self.sha)
        case = 'A1-app-check'
        attachment = self.observed_attachment()[0]
        folder = self.h.receipt(self.plan_path, self.sha, case, 'app', dict(self.check_body(), appSends=1),
                                source='operator-controlled-observation', touches=True, evidence_files=[attachment],
                                started=acceptance.utc(), ended=acceptance.utc())
        (folder / acceptance._attachment_name(attachment)).unlink()
        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(summary['cases'][case]['verdict'], 'FAIL')
        self.assertIn('App sends exceed the case allocation', summary['cases'][case]['reasons'])
        self.assertIn('retained receipt attachments are incomplete or changed', summary['cases'][case]['reasons'])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'NOT_QUALIFIED')
        self.assertEqual(summary['applicationSends'], {'known': 1, 'upperBound': 1, 'allKnown': True})

    def test_app_measurement_offline_binds_the_receipt_and_does_not_rescan(self):
        self.h.exclusive(self.plan_path, self.sha)
        case = 'A1-app-check'
        started = acceptance.utc()
        folder = self.h.receipt(self.plan_path, self.sha, case, 'app', self.check_body(),
                                source='operator-controlled-observation', touches=True,
                                started=started, ended=acceptance.utc())
        path = folder / 'app-integrity.json'
        measured = path.read_bytes()
        registry = self.h.evidence / 'registry.jsonl'
        original = acceptance.read_registry(self.h.evidence)
        shutil.rmtree(self.h.app)
        with NoNetwork():
            self.assertEqual(acceptance.summarize(self.h.evidence, [self.plan_path])
                             ['workflows']['appCheck']['status'], 'QUALIFIED')
        for defect in ('missing', 'malformed', 'foreign', 'unbound'):
            with self.subTest(defect=defect), NoNetwork():
                entry = original[-1].copy()
                if defect == 'missing':
                    path.unlink()
                elif defect == 'malformed':
                    path.write_bytes(b'{')
                elif defect == 'foreign':
                    record = json.loads(measured) | {'receiptId': 'other-receipt'}
                    path.write_bytes(acceptance.canonical(record))
                    entry['appIntegritySha256'] = acceptance.sha256(path.read_bytes())
                else:
                    old_record = {key: json.loads(measured)[key] for key in ('checkedUtc', 'inventory')}
                    path.write_bytes(acceptance.canonical(old_record))
                    del entry['appIntegritySha256']
                registry.write_text(''.join(json.dumps(row) + '\n' for row in [*original[:-1], entry]))
                summary = acceptance.summarize(self.h.evidence, [self.plan_path])
                self.assertEqual(summary['workflows']['appCheck']['status'], 'UNVERIFIED')
                self.assertEqual(summary['applicationSends'], {'known': 0, 'upperBound': 0, 'allKnown': True})
                self.assertEqual(summary['integrity']['ok'], defect == 'unbound')
                if defect == 'unbound':
                    self.assertTrue(any('unbound' in reason for reason in summary['cases'][case]['reasons']))
                    # The prior format also exists with a digest in its receipt registry row.
                    entry['appIntegritySha256'] = acceptance.sha256(path.read_bytes())
                    registry.write_text(''.join(json.dumps(row) + '\n' for row in [*original[:-1], entry]))
                    self.assertEqual(self.h.verdict(self.plan_path, self.sha, case)['verdict'], 'PASS')

    def test_corrupt_unreserved_app_receipt_retains_unknown_send_and_timeline(self):
        case = 'A3-app-cancel'
        folder = self.h.receipt(self.plan_path, self.sha, case, 'app', dict(self.app_common(), appSends=1),
                                source='operator-controlled-observation', touches=True, unresolved=True)
        self.assertEqual(acceptance.summarize(self.h.evidence, [self.plan_path])['applicationSends'],
                         {'known': 1, 'upperBound': 1, 'allKnown': True})
        path = folder / 'receipt.json'
        path.write_text(path.read_text().replace('"appSends": 1', '"appSends": 7'))
        with NoNetwork():
            summary = acceptance.summarize(self.h.evidence, [self.plan_path])
            self.assertFalse(summary['integrity']['ok'])
            self.assertEqual(summary['cases'][case]['verdict'], 'UNVERIFIED')
            self.assertEqual(summary['applicationSends'], {'known': 0, 'upperBound': 1, 'allKnown': False})
            [window] = self.h.state(self.plan_path)['timeline']
            self.assertEqual(window['caseId'], case)
            self.assertFalse(window['settled'])
            self.assertIsNone(window['endedUtc'])

    def test_missing_app_attachment_keeps_known_sends_but_cannot_settle_work(self):
        case = 'A3-app-cancel'
        attachment = self.observed_attachment()[0]
        folder = self.h.receipt(self.plan_path, self.sha, case, 'app', dict(self.app_common(), appSends=1),
                                source='operator-controlled-observation', touches=True, evidence_files=[attachment])
        (folder / acceptance._attachment_name(attachment)).unlink()
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertFalse(summary['integrity']['ok'])
        self.assertEqual(summary['cases'][case]['verdict'], 'UNVERIFIED')
        self.assertEqual(summary['applicationSends'], {'known': 1, 'upperBound': 1, 'allKnown': True})
        [window] = self.h.state(self.plan_path)['timeline']
        self.assertFalse(window['settled'])
        self.assertIsNone(window['unresolvedRemoteWork'])

    def test_app_diagnostic_after_check_is_bound_and_gated(self):
        delta = datetime.timedelta
        self.h.exclusive(self.plan_path, self.sha)
        t0 = datetime.datetime.now(datetime.timezone.utc)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                       source='operator-controlled-observation', touches=True,
                       started=(t0 - delta(milliseconds=800)).isoformat(),
                       ended=(t0 - delta(milliseconds=600)).isoformat())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, 'A1-app-check')['verdict'], 'PASS')
        self.h.quiet(self.plan_path, self.sha, 'A2-app-diagnostic', label='late', observed=t0 + delta(hours=1))
        auth = self.h.authorize(self.sha, ['A2-app-diagnostic', 'C4-send-err'], sends=2)
        self.h.scenarios({'respond:usb': {'sleep': 0.3, 'stdout': datagram('respond', respond_result())}})
        # Quiescence observed only after the attempt would start cannot open the gate.
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, 'A2-app-diagnostic', auth, role='counterpart')
        self.h.quiet(self.plan_path, self.sha, 'A2-app-diagnostic', label='between', observed=t0 - delta(milliseconds=500))
        self.assertEqual(self.h.run(self.plan_path, 'A2-app-diagnostic', auth, role='counterpart'), 0)
        counterpart = self.h.verdict(self.plan_path, self.sha, 'A2-app-diagnostic#counterpart')
        pending = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(pending['applicationSends'], {'known': 1, 'upperBound': 2, 'allKnown': False})
        self.h.quiet(self.plan_path, self.sha, 'C4-send-err')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'App receipt'):
            self.h.run(self.plan_path, 'C4-send-err', auth)
        ids = self.case('A2-app-diagnostic')['recipe']['ids']
        body = {**self.app_common(), 'appSends': 1,
                'diagnostic': {'operation': 'ping', 'recorded': True, 'runId': 'run-a2', 'localId': ids[0],
                               'peerId': ids[1], 'roundTripSucceeded': True, 'exactContentValidated': True,
                               'localAcceptance': True, 'cleanup': 'succeeded'},
                'history': {'runIdVisible': True}, 'export': {'runIdPresent': True, 'endpointAbsent': True}}
        attachment = self.observed_attachment()[0]
        folder = self.h.receipt(self.plan_path, self.sha, 'A2-app-diagnostic', 'app', body,
                                source='operator-controlled-observation', touches=True, evidence_files=[attachment],
                                started=counterpart['startedUtc'], ended=counterpart['endedUtc'])
        verdict = self.h.verdict(self.plan_path, self.sha, 'A2-app-diagnostic')
        self.assertEqual((verdict['verdict'], verdict['claims']['startBoundary']), ('PASS', 'quiescence-receipt'))
        sends = [i for i in self.h.state(self.plan_path)['invocations'] if i['caseId'] == 'A2-app-diagnostic']
        self.assertEqual(sum(i['sendUpperBound'] for i in sends), 2)  # counterpart PONG and the App PING
        settled = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(settled['applicationSends'], {'known': 2, 'upperBound': 2, 'allKnown': True})
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'send ceiling'):
            self.h.run(self.plan_path, 'C4-send-err', auth)
        wrong_ids = dict(body, diagnostic=dict(body['diagnostic'], localId=ids[1], peerId=ids[0]))
        case = self.case('A2-app-diagnostic')
        lookup = lambda **_: {'counterpartResponded': True, 'verdict': 'PASS',
                              'startedUtc': counterpart['startedUtc'], 'endedUtc': counterpart['endedUtc']}
        receipt = {'body': wrong_ids, 'startedUtc': counterpart['startedUtc'], 'endedUtc': counterpart['endedUtc']}
        self.assertEqual(acceptance.evaluate_app(case, receipt, self.plan, lookup)[0], 'FAIL')
        rejected = lambda **kwargs: dict(lookup(**kwargs), verdict='FAIL')
        self.assertEqual(acceptance.evaluate_app(case, dict(receipt, body=body), self.plan, rejected)[0], 'FAIL')

        later_path, _, later_sha = self.h.plan(lambda data: data['run'].update(planRevision=2))
        self.h.quiet(later_path, later_sha, case['id'])
        later_auth = self.h.authorize(later_sha, [case['id']])
        self.assertEqual(self.h.run(later_path, case['id'], later_auth, role='counterpart'), 0)
        later_counterpart = self.h.verdict(later_path, later_sha, case['id'] + '#counterpart')
        self.assertGreater(later_counterpart['startedUtc'], counterpart['endedUtc'])
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, case['id'])['verdict'], 'PASS')
        (folder / acceptance._attachment_name(attachment)).unlink()
        with NoNetwork():
            invalid = acceptance.summarize(self.h.evidence, [self.plan_path])
            self.assertEqual(invalid['cases'][case['id']]['verdict'], 'UNVERIFIED')
            self.assertFalse(invalid['integrity']['ok'])
            self.assertEqual(invalid['applicationSends'], {'known': 3, 'upperBound': 4, 'allKnown': False})
            state = self.h.state(self.plan_path)
            [window] = [row for row in state['timeline'] if row['identity'][0] == self.sha
                        and row['caseId'] == case['id']]
            self.assertTrue(window['appReceiptPending'])
            self.assertFalse(window['settled'])

    def test_a2_only_matching_receipt_releases_app_reservations(self):
        app_case, controlled_err = 'A2-app-diagnostic', 'C4-send-err'
        self.plan_path, self.plan, self.sha = self.h.plan(lambda data: data['target'].update(
            host='openhop', addressPolicy='single-address-verified', resolvedAddress=HOST))
        resolution = [(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, '', (HOST, PORT))]
        with mock.patch.object(socket, 'getaddrinfo', return_value=resolution):
            acceptance.resolve(self.plan_path, self.h.evidence)
        self.h.exclusive(self.plan_path, self.sha)
        now = datetime.datetime.now(datetime.timezone.utc)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', dict(self.check_body(), targetAddress=HOST),
                       source='operator-controlled-observation', touches=True,
                       started=(now - datetime.timedelta(milliseconds=600)).isoformat(),
                       ended=(now - datetime.timedelta(milliseconds=300)).isoformat())
        o3 = 'O3-check-then-diagnostic'
        ordering = [event('dispatched', 'A'), event('written', 'A', destination='A'), event('localRelease', 'A'),
                    event('remoteQuiescent', 'A'), event('accepted', 'B'), event('written', 'B', destination='B')]
        self.h.receipt(self.plan_path, self.sha, o3, 'ownership', {'mode': 'reply-binding', 'events': ordering},
                       source='server-instrumentation', touches=True,
                       started=(now - datetime.timedelta(milliseconds=250)).isoformat(),
                       ended=(now - datetime.timedelta(milliseconds=150)).isoformat())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, o3)['verdict'], 'PASS')
        self.h.quiet(self.plan_path, self.sha, app_case)
        send = send_facts(accepted=False) | {'localWriteCompleted': True}
        failure = {'session': {'kind': 'deviceRejected', 'commandOpcode': 0x3E, 'deviceErrorCode': 2}}
        self.h.scenarios({'respond:usb': {'sleep': 0.3, 'stdout': datagram('respond', respond_result())},
                          'send:tcp': {'stdout': datagram('send', {'send': send}, 69, 'task_failure', failure),
                                       'exit': 69}})
        auth = self.h.authorize(self.sha, [app_case, controlled_err], sends=3)
        self.assertEqual(self.h.run(self.plan_path, app_case, auth, role='counterpart'), 0)
        counterpart = self.h.verdict(self.plan_path, self.sha, app_case + '#counterpart')
        self.h.quiet(self.plan_path, self.sha, controlled_err)
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'App receipt'):
            self.h.run(self.plan_path, controlled_err, auth)

        no_send = dict(self.app_common(), appSends=0, targetAddress=HOST)
        reported = {'source': 'operator-controlled-observation', 'touches': True,
                    'started': counterpart['startedUtc'], 'ended': counterpart['endedUtc']}
        later = acceptance.parse_utc(reported['started'], 'startedUtc') + datetime.timedelta(milliseconds=5)
        mismatch = dict(reported, digest='f' * 64, started=later.isoformat())
        before = acceptance.read_registry(self.h.evidence)
        with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)deployment'):
            self.h.receipt(self.plan_path, self.sha, app_case, 'app', no_send, **mismatch)
        self.assertEqual(acceptance.read_registry(self.h.evidence), before)
        self.assertFalse((self.h.evidence / 'receipts' / app_case).exists())
        # Model a legacy ingest made before App receipts were scope-checked.
        with mock.patch.object(acceptance, '_app_receipt_in_scope', return_value=True):
            self.h.receipt(self.plan_path, self.sha, app_case, 'app', no_send, **mismatch)
        pending = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(pending['cases'][app_case]['verdict'], 'UNVERIFIED')
        self.assertEqual(pending['applicationSends'], {'known': 1, 'upperBound': 2, 'allKnown': False})
        [unsettled] = [row for row in self.h.state(self.plan_path)['timeline'] if row['caseId'] == app_case]
        self.assertIsNone(unsettled['endedUtc'])
        self.assertFalse(unsettled['settled'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'App receipt'):
            self.h.run(self.plan_path, controlled_err, auth)

        for wrong_target in (dict(no_send, targetAlias='another-companion'),
                             dict(no_send, targetAddress='10.20.30.41')):
            with self.subTest(target=wrong_target):
                sources = set(self.h.root.glob('receipt-*.json'))
                prior = acceptance.read_registry(self.h.evidence)
                with self.assertRaisesRegex(acceptance.AcceptanceError, 'App target mismatch'):
                    self.h.receipt(self.plan_path, self.sha, app_case, 'app', wrong_target, **reported)
                self.assertEqual(acceptance.read_registry(self.h.evidence), prior)
                # Reconciliation must also ignore wrong-target receipts accepted by older versions.
                [wrong_path] = set(self.h.root.glob('receipt-*.json')) - sources
                wrong_receipt, raw = acceptance.read_json(wrong_path)
                acceptance._retain_receipt(
                    self.h.evidence, self.plan_path, self.plan, self.sha, wrong_receipt, raw, {})
                self.assertEqual(acceptance.summarize(self.h.evidence, [self.plan_path])['applicationSends'],
                                 pending['applicationSends'])
                with self.assertRaisesRegex(acceptance.AcceptanceError, 'App receipt'):
                    self.h.run(self.plan_path, controlled_err, auth)

        unverified = dict(reported, source='operator-report', started=later.isoformat())
        sources = set(self.h.root.glob('receipt-*.json'))
        prior = acceptance.read_registry(self.h.evidence)
        with self.assertRaisesRegex(acceptance.AcceptanceError, '(?i)independent|reservation'):
            self.h.receipt(self.plan_path, self.sha, app_case, 'app', no_send, **unverified)
        self.assertEqual(acceptance.read_registry(self.h.evidence), prior)
        # A legacy same-scope report without independent attribution cannot settle the reservation either.
        [unverified_path] = set(self.h.root.glob('receipt-*.json')) - sources
        unverified_receipt, raw = acceptance.read_json(unverified_path)
        acceptance._retain_receipt(self.h.evidence, self.plan_path, self.plan, self.sha, unverified_receipt, raw, {})
        still_pending = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(still_pending['applicationSends'], pending['applicationSends'])
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'App receipt'):
            self.h.run(self.plan_path, controlled_err, auth)

        ended = datetime.datetime.now(datetime.timezone.utc).isoformat()
        self.h.receipt(self.plan_path, self.sha, app_case, 'app', no_send,
                       **dict(reported, ended=ended, unresolved=True))
        actual = self.h.verdict(self.plan_path, self.sha, app_case)
        self.assertEqual(actual['verdict'], 'FAIL')
        self.assertEqual((actual['startedUtc'], actual['endedUtc']), (reported['started'], ended))
        confirmed = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(confirmed['applicationSends'], {'known': 1, 'upperBound': 1, 'allKnown': True})
        [observed] = [row for row in self.h.state(self.plan_path)['timeline'] if row['caseId'] == app_case]
        self.assertEqual((observed['startedUtc'], observed['endedUtc']), (unsettled['startedUtc'], ended))
        self.assertFalse(observed['settled'])
        self.assertTrue(observed['unresolvedRemoteWork'])
        remaining = self.h.authorize(self.sha, [controlled_err], sends=2)
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'quiescence'):
            self.h.run(self.plan_path, controlled_err, remaining)
        self.h.quiet(self.plan_path, self.sha, controlled_err, label='after-app')
        self.assertEqual(self.h.run(self.plan_path, controlled_err, remaining), 0)
        used = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(used['applicationSends'], {'known': 2, 'upperBound': 2, 'allKnown': True})

    def test_app_identity_and_quit_without_diagnostic_fail(self):
        mismatched = dict(self.check_body(), app=dict(self.app_common()['app'], inventorySha256='0' * 64))
        status = acceptance.evaluate_app({'base': 'A1-app-check', 'id': 'A1-app-check'},
                                         {'body': mismatched}, self.plan, lambda **_: None)
        self.assertEqual(status[0], 'FAIL')
        quit_body = {**self.app_common(), 'quit': {'activeWorkAtQuit': True, 'resourcesReleased': True,
                                                   'workerExited': True, 'pendingRequests': 0, 'receivePorts': 0,
                                                   'appExitCode': 0},
                     'reopen': {'afterOwnerExit': True, 'copiedActiveDatabase': False, 'quickCheck': 'ok',
                                'userVersion': 2, 'historyRunIds': [], 'exportRunIds': []}}
        self.assertTrue(acceptance.APP_REQUIRED['A4-app-quit'](quit_body))
        for version in (1, 3, 2.0, '2', None):
            with self.subTest(version=version):
                invalid = dict(quit_body, reopen=dict(quit_body['reopen'], userVersion=version))
                self.assertFalse(acceptance.APP_REQUIRED['A4-app-quit'](invalid))
        status = acceptance.evaluate_app({'base': 'A4-app-quit', 'id': 'A4-app-quit'}, {'body': quit_body},
                                         self.plan, lambda **_: None)
        self.assertEqual(status[0], 'FAIL')

    def test_later_ingested_work_unconfirms_an_earlier_pass(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info'])
        self.h.scenarios(self.info_ok())
        before = datetime.datetime.now(datetime.timezone.utc)
        self.h.run(self.plan_path, 'C1-info', auth)
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, 'C1-info')['verdict'], 'PASS')
        # An App attempt reported later but performed before C1 left work unresolved.
        self.h.receipt(self.plan_path, self.sha, 'A3-app-cancel', 'app', self.app_common(),
                       source='operator-controlled-observation', touches=True, unresolved=True,
                       started=(before - datetime.timedelta(milliseconds=400)).isoformat(),
                       ended=(before - datetime.timedelta(milliseconds=200)).isoformat())
        self.assertEqual(self.h.verdict(self.plan_path, self.sha, 'C1-info')['verdict'], 'UNCONFIRMED')

    def test_receipt_touch_flag_comes_from_the_catalog(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                       source='operator-controlled-observation', touches=False)
        verdict = self.h.verdict(self.plan_path, self.sha, 'A1-app-check')
        self.assertEqual(verdict['verdict'], 'FAIL')
        # The catalog value still places the attempt on the Companion timeline.
        self.assertTrue(any(t['caseId'] == 'A1-app-check' for t in self.h.state(self.plan_path)['timeline']))

    def test_missing_app_evidence_does_not_mask_a_conflicting_touch_flag(self):
        self.h.exclusive(self.plan_path, self.sha)
        case = 'A1-app-check'
        attachment = self.observed_attachment()[0]
        folder = self.h.receipt(self.plan_path, self.sha, case, 'app', self.check_body(),
                                source='operator-controlled-observation', touches=False, evidence_files=[attachment],
                                started=acceptance.utc(), ended=acceptance.utc())
        retained = folder / acceptance._attachment_name(attachment)
        for defect in ('missing attachment', 'unbound inventory'):
            with self.subTest(defect=defect), NoNetwork():
                if defect == 'missing attachment':
                    retained.unlink()
                else:
                    shutil.copyfile(attachment['path'], retained)
                    sidecar = folder / 'app-integrity.json'
                    measured = json.loads(sidecar.read_bytes())
                    sidecar.write_bytes(acceptance.canonical({
                        key: measured[key] for key in ('checkedUtc', 'inventory')
                    }))
                    entries = acceptance.read_registry(self.h.evidence)
                    del entries[-1]['appIntegritySha256']
                    (self.h.evidence / 'registry.jsonl').write_text(
                        ''.join(json.dumps(entry) + '\n' for entry in entries))

                summary = acceptance.summarize(self.h.evidence, [self.plan_path])
                verdict = summary['cases'][case]
                self.assertEqual(summary['integrity']['ok'], defect == 'unbound inventory')
                self.assertEqual(verdict['verdict'], 'FAIL')
                self.assertIn('touchesCompanion differs from the case definition', verdict['reasons'])
                self.assertEqual(summary['workflows']['appCheck']['status'], 'NOT_QUALIFIED')
                reason = 'attachments are incomplete' if defect == 'missing attachment' else 'inventory record is unbound'
                self.assertTrue(any(reason in text for text in verdict['reasons']))

    def test_other_deployment_evidence_is_not_pooled(self):
        self.h.exclusive(self.plan_path, self.sha)
        auth = self.h.authorize(self.sha, ['C1-info'])
        self.h.scenarios(self.info_ok())
        self.h.run(self.plan_path, 'C1-info', auth)
        other_path, other, other_sha = self.h.plan(
            lambda d: d['deployment'].__setitem__('core', {'value': 'v2', 'source': 'operator'}))
        self.assertNotEqual(other['context']['deploymentDigest'], self.plan['context']['deploymentDigest'])
        summary = acceptance.summarize(self.h.evidence, [other_path])
        self.assertEqual(summary['workflows']['cliInfo']['status'], 'UNVERIFIED')
        self.assertEqual(summary['workflows']['exclusiveInitialStart']['status'], 'UNVERIFIED')
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'G1'):
            self.h.run(other_path, 'C2-watch', self.h.authorize(other_sha, ['C2-watch']))

    def test_product_qualification_uses_the_summary_build_identity(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.scenarios(self.info_ok())
        self.h.run(self.plan_path, 'C1-info', self.h.authorize(self.sha, ['C1-info']))
        now = datetime.datetime.now(datetime.timezone.utc)
        self.h.quiet(self.plan_path, self.sha, 'A1-app-check', observed=now)
        self.h.receipt(self.plan_path, self.sha, 'A1-app-check', 'app', self.check_body(),
                       source='operator-controlled-observation', touches=True, started=now.isoformat(),
                       ended=(now + datetime.timedelta(milliseconds=1)).isoformat())
        old = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(old['workflows']['cliInfo']['status'], 'QUALIFIED')
        self.assertEqual(old['workflows']['appCheck']['status'], 'QUALIFIED')

        (self.h.bundle / 'lib/libsqlite3.dylib').write_bytes(b'new CLI bytes')
        newer_cli, cli_plan, _ = self.h.plan(lambda data: data['products'].update(cliSourceCommit='c' * 40))
        self.assertEqual(cli_plan['context']['deploymentDigest'], self.plan['context']['deploymentDigest'])
        summary = acceptance.summarize(self.h.evidence, [newer_cli, self.plan_path])
        self.assertEqual(summary['workflows']['cliInfo']['status'], 'UNVERIFIED')
        self.assertEqual(summary['workflows']['appCheck']['status'], 'QUALIFIED')
        self.assertEqual(summary['products']['cli']['sourceCommit'], 'c' * 40)
        self.assertEqual(summary['cases']['C1-info']['verdict'], 'UNVERIFIED')
        self.assertEqual([attempt['verdict'] for attempt in summary['cases']['C1-info']['attempts']], ['PASS'])

        (self.h.app / 'Contents/MacOS/Meshchan').write_bytes(b'new App bytes')
        newer_app, _, _ = self.h.plan(lambda data: data['products'].update(appSourceCommit='d' * 40))
        summary = acceptance.summarize(self.h.evidence, [newer_app, self.plan_path])
        self.assertEqual(summary['workflows']['appCheck']['status'], 'UNVERIFIED')
        self.assertEqual(summary['products']['app']['sourceCommit'], 'd' * 40)
        self.assertEqual(summary['cases']['A1-app-check']['verdict'], 'UNVERIFIED')
        self.assertEqual([attempt['verdict'] for attempt in summary['cases']['A1-app-check']['attempts']], ['PASS'])

    def test_confirmed_ownership_contamination_overrides_old_qualification(self):
        running, queued = 'O1-running-command', 'O2-queued-reply'
        ownership = OwnershipTest()
        self.h.receipt(self.plan_path, self.sha, running, 'ownership',
                       ownership.receipt(ownership.scenario_one(True))['body'],
                       source='server-instrumentation', touches=True)
        self.h.receipt(self.plan_path, self.sha, queued, 'ownership', ownership.receipt([
            event('dispatched', 'A'), event('enqueued', 'A', destination='A'), event('accepted', 'B'),
            event('discarded', 'A'), event('written', 'B', destination='B'),
        ])['body'], source='server-instrumentation', touches=True)
        first = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(first['workflows']['replacement']['status'], 'QUALIFIED')

        incomplete, _, incomplete_sha = self.h.plan(lambda data: data['run'].update(planRevision=2))
        self.h.receipt(incomplete, incomplete_sha, running, 'ownership',
                       ownership.receipt(ownership.scenario_one(False))['body'], source='product-session', touches=True)
        after_incomplete = acceptance.summarize(self.h.evidence, [self.plan_path, incomplete])
        self.assertEqual(after_incomplete['workflows']['replacement']['status'], 'QUALIFIED')

        witnessed, _, witnessed_sha = self.h.plan(lambda data: data['run'].update(planRevision=3))
        self.h.receipt(witnessed, witnessed_sha, running, 'ownership',
                       ownership.receipt(ownership.scenario_one(False))['body'],
                       source='server-instrumentation', touches=True)
        after_witnessed = acceptance.summarize(self.h.evidence, [self.plan_path, incomplete, witnessed])
        self.assertEqual(after_witnessed['workflows']['replacement']['status'], 'NOT_QUALIFIED')
        self.assertEqual([a['verdict'] for a in after_witnessed['cases'][running]['attempts']],
                         ['PASS', 'UNCONFIRMED', 'UNCONFIRMED'])

    def test_reply_isolation_ledger_needs_explicit_binding_not_only_admission_boundaries(self):
        a = event('dispatched', 'A')
        queued = event('enqueued', 'A', destination='A')
        blocked = event('admissionBlocked', 'B')
        disposed = event('discarded', 'A')
        release = event('localRelease', 'A')
        quiet = event('remoteQuiescent', 'A')
        granted = event('admissionGranted', 'B')
        accepted = event('accepted', 'B')
        own = event('written', 'B', destination='B')

        def observe(plan_path, plan_sha, case, mode, events):
            self.h.receipt(plan_path, plan_sha, case, 'ownership', {'mode': mode, 'events': events},
                           source='server-instrumentation', touches=True)

        running_case, queued_case = 'O1-running-command', 'O2-queued-reply'
        sequential_case, retry_case = 'O3-check-then-diagnostic', 'O4-manual-retry'
        for case, events in ((running_case, [a, blocked, disposed, quiet, granted, own]),
                             (queued_case, [a, queued, blocked, disposed, quiet, granted, own]),
                             (retry_case, [a, blocked, release, disposed, quiet, granted, own])):
            observe(self.plan_path, self.sha, case, 'admission-boundary', events)
        observe(self.plan_path, self.sha, sequential_case, 'reply-binding',
                [a, event('written', 'A', destination='A'), release, quiet, accepted, own])
        restricted = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertEqual(restricted['workflows']['replacement']['status'], 'QUALIFIED_CONSTRAINED')
        self.assertEqual(restricted['workflows']['manualRetryAfterTimeout']['status'], 'QUALIFIED_CONSTRAINED')
        self.assertIn('PENDING_VERIFICATION', restricted['ledger']['replyIsolation'])
        self.assertNotIn('CURRENT_BEHAVIOR_VERIFIED', restricted['ledger']['replyIsolation'])

        binding_plan, _, binding_sha = self.h.plan(lambda data: data['run'].update(planRevision=2))
        generated = event('generated', 'A')
        for case, events in ((running_case, [a, accepted, generated, disposed, own]),
                             (queued_case, [a, queued, accepted, disposed, own]),
                             (retry_case, [a, release, accepted, generated, disposed, own])):
            observe(binding_plan, binding_sha, case, 'reply-binding', events)
        attributed = acceptance.summarize(self.h.evidence, [binding_plan, self.plan_path])
        self.assertIn('CURRENT_BEHAVIOR_VERIFIED', attributed['ledger']['replyIsolation'])

    def test_incomplete_o5_receipt_does_not_upgrade_cross_interface_qualification(self):
        case = 'O5-cross-interface'
        overlap = [event('dispatched', 'B'), event('dispatched', 'other'), event('written', 'B', destination='B')]
        self.h.receipt(self.plan_path, self.sha, case, 'ownership', {'mode': 'reply-binding', 'events': overlap},
                       source='server-instrumentation', touches=True)
        summary = acceptance.summarize(self.h.evidence, [self.plan_path])
        self.assertTrue(summary['integrity']['ok'])
        self.assertEqual(summary['cases'][case]['verdict'], 'UNVERIFIED')
        self.assertEqual(summary['workflows']['crossInterface']['status'], 'UNVERIFIED')
        self.assertIn('PENDING_VERIFICATION', summary['ledger']['crossInterfaceOwnership'])
        self.assertNotIn('CURRENT_BEHAVIOR_VERIFIED', summary['ledger']['crossInterfaceOwnership'])

    def test_malformed_receipts_write_nothing(self):
        with self.assertRaises(acceptance.AcceptanceError):
            self.h.receipt(self.plan_path, self.sha, 'Q-bad', 'quiescence',
                           {'beforeCase': 'C1-info', 'remoteQuiescence': ['x']})
        attachment = self.h.root / 'note.txt'
        attachment.write_text('evidence')
        receipt = self.h.root / 'with-file.json'
        plan, _ = acceptance.load_plan(self.plan_path)
        body = json.loads((EXAMPLE.parent / 'tcp-deployment-receipt.example.json').read_text())
        body.update(planSha256=self.sha, deploymentDigest=plan['context']['deploymentDigest'],
                    evidenceFiles=[{'path': str(attachment), 'sha256': '0' * 64}])
        receipt.write_text(json.dumps(body))
        with self.assertRaisesRegex(acceptance.AcceptanceError, 'hash'):
            acceptance.ingest(self.plan_path, 'G1-exclusive-start', self.h.evidence, receipt)
        self.assertFalse((self.h.evidence / 'receipts').exists())
        self.assertEqual(acceptance.evaluate_evidence(self.h.evidence, [(self.plan, self.sha)])['problems'], [])

    def test_later_plan_placeholders_do_not_hide_earlier_evidence(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.scenarios(self.info_ok())
        self.h.run(self.plan_path, 'C1-info', self.h.authorize(self.sha, ['C1-info']))
        later_path, later, _ = self.h.plan()
        self.assertEqual(later['context']['deploymentDigest'], self.plan['context']['deploymentDigest'])
        summary = acceptance.summarize(self.h.evidence, [later_path, self.plan_path])
        self.assertEqual(summary['cases']['C1-info']['verdict'], 'PASS')
        self.assertEqual(len(summary['cases']['C1-info']['attempts']), 1)
        self.assertEqual(summary['cases']['C2-watch']['verdict'], 'NOT_RUN')

    def test_missing_notes_is_an_integrity_problem(self):
        self.h.exclusive(self.plan_path, self.sha)
        self.h.scenarios(self.info_ok())
        self.h.run(self.plan_path, 'C1-info', self.h.authorize(self.sha, ['C1-info']))
        next((self.h.evidence / 'C1-info').iterdir()).joinpath('notes.json').unlink()
        state = self.h.state(self.plan_path)
        self.assertTrue(any('notes.json' in p for p in state['problems']))
        self.assertNotEqual(state['verdicts'][f'{self.sha}:C1-info']['verdict'], 'PASS')

    def test_start_failure_is_recorded_as_not_started(self):
        case = json.loads(json.dumps(self.case('C1-info')))
        case['invocations'][0]['argv'][0] = str(self.h.root / 'missing/meshctl')
        folder = self.h.root / 'start-failure'
        folder.mkdir()
        acceptance.run_case(case, folder, dict(os.environ), self.plan['context'], {'requested': False})
        meta = json.loads((folder / 'P.process.json').read_text())
        self.assertIn('start failed', meta['notStarted'])

    def test_interrupt_before_start_starts_nothing(self):
        case = self.case('C6-ping')
        folder = self.h.root / 'interrupted'
        folder.mkdir()
        notes = acceptance.run_case(case, folder, dict(os.environ), self.plan['context'], {'requested': True})
        self.assertIsNone(notes['receiverReadiness'])
        metas = [json.loads(p.read_text()) for p in folder.glob('*.process.json')]
        self.assertTrue(metas and all('notStarted' in m for m in metas))
        self.assertEqual(self.h.log.read_text(), '')


if __name__ == '__main__':
    unittest.main()
