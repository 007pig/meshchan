#!/usr/bin/env python3
"""Drive the 2B.5 acceptance executor against the real native CLI and an owned loopback peer.

This validates the tool's argv, gates, process settlement and parsers against
actual product bytes. The owned fixture is the only server, so its capture is
the independent attribution for the synthetic gate receipts. It establishes no
deployment, openHop, inbox or RF fact.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tcp_deployment_acceptance as acceptance  # noqa: E402
from smoke_cli_tcp import APP_START, DEVICE_QUERY, _device_info, _expect_frame, _read_exact, _reply, _self_info  # noqa: E402

LOOPBACK = '127.0.0.1'
EXAMPLE = acceptance.ROOT / 'docs/examples/tcp-deployment-acceptance-input.example.json'


class Fixture:
    """Serve one scripted Companion connection per step and observe client EOF."""

    def __init__(self):
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.bind((LOOPBACK, 0))
        self.listener.listen()
        self.port = self.listener.getsockname()[1]
        self.log = []
        self.error = None

    def serve(self, step, ready_root=None):
        thread = threading.Thread(target=self._serve, args=(step, ready_root), daemon=True)
        thread.start()
        return thread

    def _serve(self, step, ready_root):
        deadline = time.monotonic() + 60
        entry = {'step': step, 'hostOpcodes': [], 'clientEof': False}
        self.log.append(entry)
        try:
            self.listener.settimeout(60)
            peer, _ = self.listener.accept()
            with peer:
                _expect_frame(peer, DEVICE_QUERY, deadline)
                entry['hostOpcodes'].append(0x16)
                _reply(peer, _device_info(), deadline)
                _expect_frame(peer, APP_START, deadline)
                entry['hostOpcodes'].append(0x01)
                _reply(peer, _self_info(), deadline)
                if step == 'fault':
                    while not list(ready_root.glob('*/watch-ready.json')):
                        if time.monotonic() >= deadline:
                            raise TimeoutError('Watch readiness not observed')
                        time.sleep(0.02)
                    entry['actionUtc'] = acceptance.utc()
                    peer.shutdown(socket.SHUT_RDWR)
                    return
                if step == 'delayed-ping':
                    while True:
                        header = _read_exact(peer, 3, deadline)
                        frame = _read_exact(peer, int.from_bytes(header[1:], 'little'), deadline)
                        entry['hostOpcodes'].append(frame[0])
                        if frame[0] == 0x3E:
                            break
                        if frame != b'\x0a':
                            raise ValueError('unexpected command before PING')
                        _reply(peer, b'\x0a', deadline)
                if step in ('err', 'recorded-send'):
                    header = _read_exact(peer, 3, deadline)
                    size = int.from_bytes(header[1:], 'little')
                    frame = _read_exact(peer, size, deadline)
                    entry['hostOpcodes'].append(frame[0])
                    entry['sendChannel'] = frame[1]
                    # ERR with code 2 for the controlled rejection, OK otherwise.
                    _reply(peer, b'\x01\x02' if step == 'err' else b'\x00', deadline)
                peer.settimeout(max(0.1, deadline - time.monotonic()))
                if peer.recv(1):
                    raise ValueError('client sent an unexpected extra frame')
                entry['clientEof'] = True
                entry['endedUtc'] = acceptance.utc()
        except Exception as error:  # Retained as evidence; the check fails below.
            self.error = f'{step}: {type(error).__name__}: {error}'

    def no_extra_connection(self):
        self.listener.setblocking(False)
        try:
            extra, _ = self.listener.accept()
        except BlockingIOError:
            return True
        extra.close()
        return False


def run_product(argv, folder, label):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=120)
    (folder / f'{label}.stdout.txt').write_text(result.stdout)
    (folder / f'{label}.stderr.txt').write_text(result.stderr)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cli-bundle', type=Path, required=True)
    parser.add_argument('--source-commit', required=True)
    parser.add_argument('--evidence-root', type=Path, required=True)
    args = parser.parse_args()
    root = args.evidence_root.resolve()
    root.mkdir(parents=True, exist_ok=False)
    fixture = Fixture()
    data = json.loads(EXAMPLE.read_text())
    data['run'].update(runId='owned-loopback', executionHost=socket.gethostname(),
                       evidenceRoot=str(root / 'evidence'), dataRoot=str(root / 'data'))
    data['target'].update(alias='owned-loopback', host=LOOPBACK, port=fixture.port)
    for key in data['deployment']:
        data['deployment'][key] = {'value': 'owned loopback fixture', 'source': 'this check'}
    data['network'].update(listenerBinding='127.0.0.1', networkBoundary='loopback', accessControl='owned',
                           clientSlotPolicy='reject', idleTimeoutSeconds=60)
    data['interfaces'] = [{'name': 'fixture', 'kind': 'tcp', 'role': 'product', 'control': 'product'}]
    data['topology'].update(virtualCompanion='fixture', bridgeSender='none', modem='none', fabricEgress='none',
                            counterpartRadio='not-exercised', source='this check', physicallyIndependent=True)
    data['channels'].update(productSend=3, productReceive=3, counterpartSend=3, counterpartReceive=3,
                            sameKeyConfirmed=True, radioCompatibleConfirmed=True)
    data['routes'] = {'forward': {'descriptor': '0', 'pathHex': ''}, 'return': {'descriptor': '0', 'pathHex': ''}}
    data['content']['rawDataType'] = 65535
    data['budgets'].update(taskSeconds=20, receiverTaskSeconds=60, pingResponseSeconds=10, listenSeconds=30,
                           respondSeconds=30, watchSeconds=3, maxEntries=16)
    data['coordination'].update(receiverGuardSeconds=1, watchdogMarginSeconds=30)
    data['counterpart'].update(role='usb-cli', usbPort='/dev/not-exercised')
    data['controlledErr'] = {'method': 'unconfigured-send-channel', 'sendChannel': 7, 'expectedErrorCode': 2,
                             'justification': 'owned fixture rejects channel 7'}
    data['faults'] = [{'method': 'fixture closes the accepted socket after Watch is ready',
                       'boundary': 'tcp-disconnect', 'observation': 'controlled-capture'}]
    data['observation'] = {k: 'controlled-capture' for k in data['observation']}
    data['products'].update(cliBundle=str(args.cli_bundle.resolve()), cliSourceCommit=args.source_commit)
    input_path = root / 'input.json'
    input_path.write_text(json.dumps(data, indent=2) + '\n')

    # Loopback is a placeholder for any deployment. Permit it only for this
    # owned fixture's exact host so the real executor path can run.
    original = acceptance.placeholder_target
    acceptance.placeholder_target = lambda host: False if host == LOOPBACK else original(host)
    plan_path = acceptance.prepare(input_path, root / 'plan')
    plan, sha = acceptance.load_plan(plan_path)
    evidence = root / 'evidence'
    now = datetime.datetime.now(datetime.timezone.utc)
    window = {'notBeforeUtc': (now - datetime.timedelta(minutes=5)).isoformat(),
              'notAfterUtc': (now + datetime.timedelta(minutes=30)).isoformat()}
    cases = ['C1-info', 'C2-watch', 'C4-send-err', 'C12-fault']
    auth = root / 'authorization.json'
    auth.write_text(json.dumps({
        'format': acceptance.AUTHORIZATION_FORMAT, 'formatVersion': 1, 'planSha256': sha,
        'grantedBy': 'owned-loopback-fixture', 'grantedUtc': now.isoformat(), 'window': window, 'cases': cases,
        'maxApplicationSends': 1, 'inbox': {'productMaxEntriesPerInvocation': 0, 'productConsumptionConsented': False,
                                            'counterpartConsumptionConsented': False},
        'replacementAllowed': False, 'faults': ['tcp-disconnect'],
        'notes': 'Owned loopback check; no deployment.'}, indent=2))

    def receipt(case_id, kind, body, attachment=None):
        stamp = datetime.datetime.now(datetime.timezone.utc)
        path = root / f'{case_id}.receipt.json'
        path.write_text(json.dumps({
            'format': acceptance.RECEIPT_FORMAT, 'formatVersion': 1, 'kind': kind, 'caseId': case_id,
            'planSha256': sha, 'deploymentDigest': plan['context']['deploymentDigest'],
            'startedUtc': (stamp - datetime.timedelta(seconds=1)).isoformat(), 'endedUtc': stamp.isoformat(),
            'touchesCompanion': False, 'unresolvedRemoteWork': False,
            'attribution': {'source': 'controlled-capture', 'method': 'owned fixture accept/EOF log',
                            'reference': 'fixture.json'},
            'evidenceFiles': [{'path': str(attachment), 'sha256': acceptance.sha256(attachment.read_bytes())}]
            if attachment else [], 'body': body}, indent=2))
        acceptance.ingest(plan_path, case_id, evidence, path)

    idle = {'observedUtc': acceptance.utc(), 'pendingCommands': 0, 'queuedReplies': 0}
    receipt('G1-exclusive-start', 'exclusive-start', {
        'interfaces': [{'name': 'fixture', 'role': 'product', 'state': 'product'}], 'otherClientsExcluded': True,
        'serverIdle': idle, 'inboxConsent': {'product': True, 'syntheticOnly': True}, 'window': window})
    results = {}
    for case_id, step in (('C1-info', 'init'), ('C2-watch', 'init'), ('C4-send-err', 'err'), ('C12-fault', 'fault')):
        if case_id != 'C1-info':
            receipt(f'Q-before-{case_id}', 'quiescence', {'beforeCase': case_id, 'remoteQuiescence': {
                'observedUtc': acceptance.utc(), 'pendingCommands': 0, 'queuedReplies': 0}})
        thread = fixture.serve(step, evidence / case_id)
        results[case_id] = acceptance.execute(plan_path, case_id, evidence, auth)
        thread.join(65)
        if step == 'fault' and 'actionUtc' in fixture.log[-1]:
            observed = fixture.log[-1]
            attachment = root / 'fixture-fault.json'
            attachment.write_text(json.dumps(observed) + '\n')
            receipt(case_id, 'fault', {'boundary': 'tcp-disconnect', 'actionUtc': observed['actionUtc']},
                    attachment)

    # Recorded send, History and export parse checks on real product bytes.
    direct = root / 'recorded'
    direct.mkdir()
    exe = str(args.cli_bundle.resolve() / 'bin/meshctl')
    data_dir = f'--data-dir={direct / "data"}'
    thread = fixture.serve('recorded-send')
    send = run_product([exe, data_dir, 'datagram', 'send', f'--tcp-host={LOOPBACK}', f'--tcp-port={fixture.port}',
                        '--json', '--task-timeout=20', '--send-channel=3', '--route-descriptor=0xFF',
                        '--data-type=0xFFFF', '--payload-hex=00ff', '--record'], direct, 'P')
    thread.join(65)
    history = run_product([exe, data_dir, 'history', 'list', '--json'], direct, 'H1')
    export = run_product([exe, data_dir, 'history', 'export'], direct, 'H2')
    thread = fixture.serve('delayed-ping')
    timeout = run_product([exe, f'--data-dir={direct / "timeout-data"}', 'datagram', 'ping',
                           f'--tcp-host={LOOPBACK}', f'--tcp-port={fixture.port}', '--json',
                           '--task-timeout=20', '--response-timeout=2', '--send-channel=3', '--receive-channel=3',
                           '--route-descriptor=0', '--path-hex=', '--local-id=3', '--peer-id=4',
                           '--content-hex=00', '--max-entries=16'], direct, 'timeout')
    thread.join(65)
    context = plan['context']

    def facts(label, operation, result, recorded=False):
        return acceptance.invocation_facts({'label': label, 'role': 'product' if label == 'P' else 'followup',
                                            'operation': operation, 'tool': 'meshctl', 'expectedExit': 0,
                                            'actualExit': result.returncode, 'stdout': result.stdout,
                                            'stderr': result.stderr, 'recorded': recorded}, context)
    recorded = facts('P', 'send', send, True)
    persisted = acceptance._persisted(recorded, {'H1': facts('H1', 'history-list', history),
                                                 'H2': facts('H2', 'history-export', export)}, context)
    timed_out = facts('P', 'ping', timeout)
    timeout_result = (timed_out['final'] or {}).get('result') or {}
    timeout_send = timeout_result.get('send') or {}
    timeout_confirmed = (acceptance._clean(timed_out, 69) and timeout_result.get('reason') == 'responseTimeout'
                         and timeout_result.get('matchingPongObserved') is False
                         and timeout_send.get('localWriteCompleted') is True
                         and timeout_send.get('pendingAtTermination') is True
                         and timed_out['unresolvedRemoteWork'] is True)
    summary = acceptance.summarize(evidence, [plan_path])
    acceptance.placeholder_target = original
    (root / 'fixture.json').write_text(json.dumps(fixture.log, indent=2) + '\n')
    (root / 'summary.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    verdicts = {k: v['verdict'] for k, v in summary['cases'].items() if k in cases}
    report = {
        'verdicts': verdicts, 'executorExits': results, 'fixtureError': fixture.error,
        'noExtraConnection': fixture.no_extra_connection(),
        'connections': [{k: e.get(k) for k in ('step', 'hostOpcodes', 'clientEof', 'sendChannel')} for e in fixture.log],
        'recordedSend': {'exit': send.returncode, 'cleanup': recorded['cleanup'], 'sends': recorded['sends'],
                         'runIdPresent': bool(recorded.get('runId')), 'problems': recorded['problems'],
                         'historyMatched': persisted},
        'summaryIntegrity': summary['integrity']['ok'], 'applicationSends': summary['applicationSends'],
        'workflows': {k: summary['workflows'][k]['status']
                      for k in ('cliInfo', 'cliWatch', 'cliControlledErr', 'faultBoundary')},
        'delayedPing': {'confirmed': timeout_confirmed, 'exit': timeout.returncode,
                        'reason': timeout_result.get('reason'), 'cleanup': timed_out['cleanup']},
        'python': sys.executable, 'pythonVersion': sys.version.split()[0],
    }
    passed = (verdicts == {c: 'PASS' for c in cases} and fixture.error is None and report['noExtraConnection']
              and all(e['clientEof'] for e in fixture.log if e['step'] != 'fault') and timeout_confirmed
              and recorded['cleanup'] == 'succeeded'
              and not recorded['problems'] and recorded['sends'] == 1 and persisted and summary['integrity']['ok'])
    report['passed'] = passed
    print(json.dumps(report, indent=2))
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
