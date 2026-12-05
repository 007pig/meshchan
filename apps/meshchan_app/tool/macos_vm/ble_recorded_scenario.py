#!/usr/bin/env python3
"""Exercise the offline product and the separate recorded BLE GUI fixture."""
import argparse
import json
import re
import shlex
import shutil
import subprocess
import time

from host import MODES, Product
from scenario import Scenario


def passive_start_accessibility(rows):
    states = [
        row.get('enabled')
        for row in rows
        if row.get('role') == 'AXButton'
        and 'Start and record' in (row.get('description'), row.get('title'), row.get('value'))
    ]
    if any(state is True for state in states):
        return 'enabled'
    if any(state is False for state in states):
        return 'disabled'
    return 'unverified'


class RecordedBleScenario(Scenario):
    def find(self, name, value, *, scroll=None):
        for _ in range(24):
            try:
                return self.expect(name, value)
            except ValueError:
                if scroll:
                    self.act('scroll', str(scroll))
        raise ValueError(f'{name} did not show {value}')

    def passive(self):
        self._require_passive_ble()
        self.find('ready', 'Storage ready')
        self.act('size', '800', '600')
        frame = json.loads(self.act('geometry'))['window']
        (self.out / 'diagnostics-minimum-window.json').write_text(
            json.dumps(frame, indent=2) + '\n'
        )
        self.choose_ble()
        self.act('nav', 'Diagnostics')
        rows = self.find('ble-unselected', 'Scan for and select a BLE Companion on Device.')
        start_state = passive_start_accessibility(rows)
        self.capture('ble-unselected')
        (self.out / 'passive-start-state.json').write_text(
            json.dumps({
                'accessibilityState': start_state,
                'screenshot': 'ble-unselected.png',
            }, indent=2) + '\n'
        )
        if start_state == 'enabled':
            raise ValueError('Start was enabled without a BLE selection')
        if start_state == 'unverified':
            print('Start availability is unverified by accessibility. Review ble-unselected.png.')
        self.act('click', 'History')
        self.find('empty-history', 'Rows on this page: 0', scroll=-5)
        self.capture('empty-history')
        self.act('click', 'Run')
        self.find('offline-return', 'Scan for and select a BLE Companion on Device.')
        self.ble_passive_quit()

    def choose_ble(self):
        self.act('nav', 'Device')
        self.act('click', 'Connection: USB')
        self.act('click', 'BLE')

    def select_peer(self):
        self.find('ready', 'Storage ready')
        self.act('size', '1200', '950')
        self.choose_ble()
        self.act('pointer', 'Scan')
        rows = self.find('scan-result', 'DISCOVERY_ONLY_FIXTURE')
        if any(row.get('enabled') is True and 'Stop scan' in
               (row['description'], row['title']) for row in rows):
            self.act('pointer', 'Stop scan')
        rows = self.find('scan-settled', 'Scan complete.')
        candidates = [
            label
            for row in rows if row['role'] in ('AXButton', 'AXMenuItem')
            for label in (row['title'], row['description'])
            if label.startswith('DISCOVERY_ONLY_FIXTURE')
        ]
        if not candidates:
            raise ValueError('The fixture peer was not selectable')
        self.act('click', candidates[0])
        self.act('nav', 'Diagnostics')
        self.find('ble-selected', 'Selected connection: BLE')
        self.capture('ble-selected')

    def select_preset(self, name):
        product = self.product.state['products'][self.mode]
        label = product.get('selectedPreset', 'Use settings default (may be no preset)')
        self.act('click', 'Refresh preset choices')
        rows = self.find('preset-before', label)
        for row in rows:
            for text in (row['title'], row['description']):
                if text == label:
                    self.act('click', label)
                    rows = self.find('preset-menu', name)
                    for row in rows:
                        for item in (row['title'], row['description']):
                            if item.startswith(name + ' • '):
                                self.act('click', item)
                                product['selectedPreset'] = item.rsplit(' • ', 1)[1]
                                self.product.save()
                                return
        raise ValueError(f'Could not select fixture preset {name}')

    def ime_preedit(self):
        self.preedit('diagnostic')

    def ime_commit(self):
        # The operator must review the original preedit image and focus JSON
        # from this run before proceeding to this stage.
        self.defer('diagnostic', 'start')
        self.find('ime-start-deferred', 'Finish composing text before changing this choice.')
        self.defer('diagnostic', 'quit')
        self.act('key', 'space')
        if self.focus('ime-committed')['value'] != '中文':
            raise ValueError('The Pinyin candidate did not commit naturally')
        self.capture('ime-committed')
        self.act('key', 'space', 'control')
        original = self.product.state['products'][self.mode]['diagnosticOriginalSource']
        if self.focus('ime-restored')['sourceID'] != original:
            raise ValueError('The original guest input source was not restored')

    def record(self, operation):
        if operation == 'ping':
            self.prepare_ping()
            want = 'Round trip succeeded: true'
        else:
            self.act('click', 'ping')
            self.act('click', 'Finite Responder')
            self.select_preset('BLE fixture Responder')
            want = 'Local responses confirmed: 1'
        self.act('pointer', 'Start and record')
        self.find(operation + '-settled', 'Observation ended; review independent outcomes.')
        self.find(operation + '-captured', 'Captured connection for attempt', scroll=-6)
        self.find(operation + '-logical', want, scroll=-6)
        self.capture(operation + '-logical')
        self.find(operation + '-release', 'Resources confirmed released: true', scroll=-6)
        self.find(operation + '-saved', 'Cleanup final cleanup: true', scroll=-6)
        self.capture(operation + '-release-save')
        self.act('nav', 'Device')
        self.act('nav', 'Diagnostics')
        self.find(operation + '-navigation-return',
                  'Observation ended; review independent outcomes.', scroll=16)
        self.act('click', 'Read this run from history')
        rows = self.find(operation + '-history-id', 'Selected run ID: ', scroll=-6)
        run_id = next(
            match.group(1)
            for row in rows
            for text in (row['title'], row['description'], row['value'])
            if (match := re.search(r'Selected run ID: ([^\s]+)', text))
        )
        self.product.state['products'][self.mode].setdefault('recordedRuns', {})[run_id] = operation
        self.product.save()
        self.find(operation + '-history-cleanup', 'Aggregate cleanup: succeeded', scroll=-6)
        self.capture(operation + '-history')
        if operation == 'ping':
            self.act('click', 'Run')

    def prepare_ping(self):
        self.select_preset('BLE fixture Ping')
        before = self.state('ping-content-mode')
        label = 'notProvided'
        if any('text' in (row['description'], row['title']) for row in before):
            label = 'text'
        self.act('click', label)
        self.act('click', 'Hex')
        self.field(0, '00f9e3a8b7c1fe')

    def reports(self):
        path = shlex.quote(self.root + '/app.stdout')
        result = self.product.vm.remote(
            f'/bin/cat {path}', capture_output=True, text=True, timeout=10,
        )
        return [json.loads(line) for line in result.stdout.splitlines()
                if line.startswith('{') and line.endswith('}')]

    def wait_report(self, event, **expected):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            for fact in self.reports():
                if fact.get('event') == event and all(fact.get(k) == v for k, v in expected.items()):
                    return fact
        raise ValueError(f'No fixture receipt for {event} {expected}')

    def lifecycle(self):
        self.select_peer()
        self.prepare_ping()
        self.act('pointer', 'Start and record')
        self.wait_report('subscriptionHeld', connection=1, registeredRuns=1, writes=0)
        self.find('active-cancel-control', 'Cancel')
        self.capture('active-cancel-control')
        self.act('pointer', 'Cancel')
        first = self.wait_report('recordingSettled', logical='canceled')
        self.find('active-cancel-settled', 'Observation ended; review independent outcomes.')
        self.find('active-cancel-final-save', 'Cleanup final cleanup: true', scroll=-6)
        self.capture('active-cancel-final-save')

        self.find('second-start', 'Start and record', scroll=16)
        self.act('pointer', 'Start and record')
        self.wait_report('subscriptionHeld', connection=2, registeredRuns=2, writes=0)
        self.act('nav', 'Drafts')
        self.act('click', 'New')
        draft = ('BLE lifecycle fixture', 'Saved while the BLE release was held')
        for index, value in enumerate(draft):
            self.act('field', str(index))
            self.act('key', 'a', 'command')
            self.act('paste-owned', value)
            if self.focus(f'lifecycle-draft-{index}')['value'] != value:
                raise ValueError('Owned draft input did not reach the focused field')
        self.act('key', 'q', 'command')
        self.find('active-quit-choice', 'Leave this draft?')
        self.capture('active-quit-choice')
        self.act('click', 'Continue editing')
        resumed = self.wait_report('admissionResumed', cancelRequested=False, logical=None, gate='occupied')
        self.expect('active-quit-veto', 'Storage ready')
        if self.focus('active-quit-veto')['value'] != draft[1]:
            raise ValueError('Continue editing did not retain the dirty draft')
        self.capture('active-quit-veto')
        if resumed['attempt'] == first['attempt'] or not resumed['runId']:
            raise ValueError('Continue editing did not preserve the second recorded attempt')
        if any(fact.get('connection') == 2 and fact.get('event') in ('releaseHeld', 'nativeRelease')
               for fact in self.reports()):
            raise ValueError('Continue editing initiated BLE teardown')

        self.act('key', 'q', 'command')
        self.find('active-save-choice', 'Leave this draft?')
        self.capture('active-save-choice')
        self.act('click', 'Save')
        checkpoint = self.wait_report('draftBeforeWorkerShutdown')
        expected = [{'title': draft[0], 'body': draft[1], 'revision': 1}]
        if checkpoint['drafts'] != expected:
            raise ValueError('The exact draft was not committed before the worker handled shutdown')
        (self.out / 'draft-before-worker-shutdown.json').write_text(
            json.dumps(checkpoint, indent=2) + '\n', encoding='utf-8',
        )
        self.wait_report('shutdownCancelApplied', attempt=resumed['attempt'], runId=resumed['runId'],
                         owner='held', workerExited=False)
        self.wait_report('releaseHeld', connection=2)
        self.capture('active-release-held')
        if (self.out / 'fixture').exists():
            raise ValueError('Live collection copied an owned database')
        if any('resourcesReleased' in fact and 'runtime' in fact for fact in self.reports()):
            raise ValueError('Shutdown was reported before the second native release')
        self.release_after_saved_draft(draft)

        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            try:
                self.product.settled(self.mode)
                break
            except (ValueError, subprocess.SubprocessError):
                continue
        else:
            raise ValueError('App did not exit after the confirmed BLE release')
        second = self.wait_report('recordingSettled', attempt=resumed['attempt'], runId=resumed['runId'],
                                  logical='canceled')
        all_facts = self.reports()
        releases = [fact for fact in all_facts if fact.get('event') == 'nativeRelease']
        if releases != [{'event': 'nativeRelease', 'connection': i, 'writes': 0} for i in (1, 2)]:
            raise ValueError('Each connection must release once with zero writes')
        for run in (first, second):
            if (not run['runId'] or run['finalCleanup'] is not True or run['resourcesReleased'] is not True
                    or any(run[key] != 'committed' for key in ('registrationSave', 'logicalSave', 'cleanupSave'))):
                raise ValueError(f'Incomplete recording lifecycle receipt: {run}')
        shutdown = self.product.state['products'][self.mode]['shutdown']
        if shutdown['fixture'] != 'meshchan.ble.lifecycle.gui.2c8' or shutdown['releasedConnections'] != 2:
            raise ValueError('Unexpected fixture release receipt')
        (self.out / 'fixture' / 'lifecycle-receipt.json').write_text(json.dumps({
            'workerExited': shutdown['workerExited'],
            'resourcesReleased': shutdown['resourcesReleased'],
            'appExited': True,
            'runs': [first['runId'], second['runId']],
        }, indent=2) + '\n')

    def release_after_saved_draft(self, draft):
        product = self.product.state['products'][self.mode]
        executable = self.root + '/Meshchan.app/Contents/MacOS/Meshchan'
        fixture = self.root + '/fixture'
        argv = shlex.quote(executable + ' --data-dir=' + fixture)
        database = shlex.quote(fixture + '/meshchan.sqlite')
        marker = shlex.quote(fixture + '/release-connection-2')
        expected = shlex.quote('|'.join(draft) + '|1')
        query = shlex.quote('SELECT title, body, revision FROM stored_drafts;')
        # A recording transaction can briefly lock the live database.
        output = self.product.job(f'''test "$(/bin/ps -ww -p {int(product['pid'])} -o command=)" = {argv}
saved=$(/usr/bin/sqlite3 -readonly -cmd '.timeout 2000' {database} {query})
test "$saved" = {expected}
test ! -e {marker}
printf '%s\n' "$saved"
touch {marker}''')
        (self.out / 'draft-committed-before-release.txt').write_text(output)

    def export(self):
        name = 'ble-recorded-summaries.json'
        self.find('history-filter', 'Apply', scroll=16)
        self.act('click', 'Apply')
        self.find('export-page', 'Rows on this page: 2', scroll=-6)
        self.find('export-control', 'Export one page of redacted summaries', scroll=-16)
        self.act('click', 'Export one page of redacted summaries')
        self.act('key', 'a', 'command')
        self.act('paste-owned', name)
        if self.focus('save-panel-name')['value'] != name:
            raise ValueError('Export filename did not reach the Save panel')
        self.act('key', 'g', 'command,shift')
        self.act('paste-owned', self.root)
        self.act('key', 'return')
        self.act('key', 'return')
        self.find('file-published', 'file published: true', scroll=-6)
        self.capture('file-published')
        payload = json.loads((self.out / name).read_bytes())
        expected = self.product.state['products'][self.mode]['recordedRuns']
        if (set(payload) != {'diagnosticSummaryFormatVersion', 'exportedAt', 'runs'}
                or payload['diagnosticSummaryFormatVersion'] != 1
                or {run['runId']: run['operation'] for run in payload['runs']} != expected
                or len(payload['runs']) != 2):
            raise ValueError('Unexpected GUI export envelope or operations')

    def quit_fixture(self):
        self.act('key', 'q', 'command')
        for _ in range(24):
            try:
                self.product.settled(self.mode)
                break
            except (ValueError, subprocess.SubprocessError):
                continue
        else:
            raise ValueError('The recorded BLE GUI fixture did not shut down normally')
        shutdown = self.product.state['products'][self.mode]['shutdown']
        if shutdown.get('releasedConnections') != 2:
            raise ValueError('The fixture did not release both connections')
        fixture = self.out / 'fixture'
        shutil.copyfile(self.out / 'ble-recorded-summaries.json', fixture / 'summary.json')
        (fixture / 'recorded-receipt.json').write_text(json.dumps({
            'exited': shutdown['workerExited'],
            'released': shutdown['resourcesReleased'],
            'runs': self.product.state['products'][self.mode]['recordedRuns'],
        }) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', required=True)
    parser.add_argument('--evidence', required=True)
    parser.add_argument('mode', choices=MODES)
    parser.add_argument('stage', choices=[
        'passive', 'select', 'ime-preedit', 'ime-commit', 'ping', 'respond', 'export', 'quit', 'lifecycle',
    ])
    parser.add_argument('--visual-confirmed', action='store_true')
    args = parser.parse_args()
    scenario = RecordedBleScenario(Product(args.config, args.evidence), args.mode)
    match args.stage:
        case 'passive':
            scenario.passive()
        case 'select':
            scenario.select_peer()
        case 'ime-preedit':
            scenario.ime_preedit()
        case 'ime-commit':
            if not args.visual_confirmed:
                parser.error('Review original preedit screenshot and focus JSON first')
            scenario.ime_commit()
        case 'ping' | 'respond':
            scenario.record(args.stage)
        case 'export':
            scenario.export()
        case 'quit':
            scenario.quit_fixture()
        case 'lifecycle':
            scenario.lifecycle()


if __name__ == '__main__':
    main()
