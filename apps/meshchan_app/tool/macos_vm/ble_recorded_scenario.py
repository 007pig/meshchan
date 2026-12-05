#!/usr/bin/env python3
"""Exercise the offline product and the separate recorded BLE GUI fixture."""
import argparse
import json
import re
import shutil
import subprocess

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
            self.select_preset('BLE fixture Ping')
            before = self.state('ping-content-mode')
            label = 'notProvided'
            if any('text' in (row['description'], row['title']) for row in before):
                label = 'text'
            self.act('click', label)
            self.act('click', 'Hex')
            self.field(0, '00f9e3a8b7c1fe')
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
        'passive', 'select', 'ime-preedit', 'ime-commit', 'ping', 'respond', 'export', 'quit',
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


if __name__ == '__main__':
    main()
