#!/usr/bin/env python3
"""Reviewable UI stages. Chinese input comes only from guest virtual keycodes."""
import argparse
import json
import subprocess
import time
from host import MODES, Product


class Scenario:
    def __init__(self, product, mode):
        self.product, self.mode = product, mode
        self.root = product.state['products'][mode]['root']
        self.out = product.out / mode
        self.out.mkdir(exist_ok=True)

    def act(self, *args):
        return self.product.act(self.mode,list(args))

    def state(self, name):
        rows = json.loads(self.act('snapshot'))
        (self.out / (name + '.json')).write_text(json.dumps(rows,ensure_ascii=False,indent=2) + '\n')
        return rows

    def expect(self, name, value):
        rows = self.state(name)
        if not any(value in row.get(k,'') for row in rows for k in ['value','title','description']):
            raise ValueError('Missing expectation: ' + name + ' / ' + value)
        return rows

    def capture(self, name):
        self.act('screenshot',self.root + '/' + name + '.png')
        self.product.collect(self.mode)

    def field(self, index, value):
        self.act('field',str(index)); self.act('key','a','command')
        if value:
            self.act('type',value)
        else:
            self.act('key','delete')

    def focus(self, name):
        facts = json.loads(self.act('focus'))
        (self.out / (name + '-focus.json')).write_text(json.dumps(facts,ensure_ascii=False,indent=2) + '\n')
        return facts

    def initial(self):
        self.act('size','1200','850'); self.act('nav','Device')
        rows = self.expect('device-initial','No ports have been listed or opened')
        # Flutter's unfocused semantics proxies may have empty AXValue. Read the
        # actual focused native text input instead of treating the proxy as text.
        for index, value in enumerate(['5','15','0']):
            self.act('field',str(index))
            assert self.focus('default-' + str(index))['value'] == value
        self.expect('device-no-selection','Selected port: None')
        self.capture('device-initial')
        self.field(0,'0'); self.expect('invalid-request','Use decimal integers')
        self.field(0,'5'); self.field(2,'15000'); self.expect('invalid-startup','Use decimal integers')
        self.field(2,'0'); self.act('nav','Drafts'); self.act('nav','Device')
        self.expect('navigation-return','Selected port: None')

    def _require_passive_ble(self):
        if self.product.state['products'][self.mode].get('verifyPassiveBle') is not True:
            raise ValueError('Launch a fresh fixture with --verify-passive-ble')

    def ble_passive(self):
        self._require_passive_ble()
        for _ in range(20):
            try:
                self.expect('ble-offline-ready', 'Storage ready')
                break
            except ValueError as error:
                readiness = error
        else:
            raise ValueError('BLE fixture did not become ready: ' + str(readiness))
        self.act('size', '1200', '850')
        self.act('nav', 'Device')
        self.act('click', 'Connection: USB')
        self.expect('ble-mode-menu', 'BLE')
        self.capture('ble-mode-menu')
        self.act('click', 'BLE')
        self.expect('ble-initial', 'Bluetooth scanning starts only when you choose Scan.')
        self.expect('ble-selection', 'Selected Bluetooth device: None')
        self.capture('ble-initial')
        self.act('nav', 'Drafts')
        self.act('nav', 'Device')
        self.expect('ble-navigation-return', 'Connection: BLE')

        self.act('size', '800', '600')
        frame = json.loads(self.act('geometry'))['window']
        (self.out / 'ble-compact-window.json').write_text(json.dumps(frame, indent=2) + '\n')
        self.capture('ble-compact')
        controls = {'Scan': True, 'Stop scan': False, 'Check device': False, 'Cancel check': False}
        observed = {}
        for index in range(5):
            for row in self.state(f'ble-compact-controls-{index}'):
                if row['role'] != 'AXButton' or 'enabled' not in row:
                    continue
                for label in controls:
                    if label in (row['title'], row['description'], row['value']):
                        observed[label] = row['enabled']
            if observed.keys() == controls.keys():
                break
            self.act('scroll', '-5')
        if observed.get('Scan') is not True or any(
            observed.get(label) is True for label, enabled in controls.items() if not enabled
        ):
            raise ValueError(f'Unexpected passive BLE controls: {observed}')
        self.capture('ble-compact-check')
        # Some guest AX snapshots do not expose the captions of disabled Flutter
        # controls. Keep the missing entries explicit for screenshot review and
        # comparison with the Flutter semantics test.
        (self.out / 'ble-compact-control-states.json').write_text(
            json.dumps({label: observed.get(label) for label in controls}, indent=2) + '\n'
        )

    def ble_passive_quit(self):
        self._require_passive_ble()
        self.act('size', '1200', '850')
        self.act('nav', 'Drafts')
        self.act('click', 'New')
        for index, value in enumerate(('BLE VM fixture', 'Saved during normal Quit')):
            self.act('field', str(index))
            self.act('key', 'a', 'command')
            self.act('paste-owned', value)
            if self.focus(f'ble-quit-field-{index}')['value'] != value:
                raise ValueError('Owned draft input did not reach the focused field')
        self.act('key', 'q', 'command')
        self.expect('ble-quit-choice', 'Leave this draft?')
        self.act('click', 'Continue editing')
        self.expect('ble-quit-continued', 'Storage ready')
        self.act('key', 'q', 'command')
        self.expect('ble-save-quit', 'Leave this draft?')
        self.act('click', 'Save')
        for _ in range(50):
            try:
                self.product.settled(self.mode)
                break
            except (ValueError, subprocess.CalledProcessError) as error:
                last = error
                time.sleep(0.1)
        else:
            raise ValueError('BLE fixture Quit did not settle: ' + str(last))
        reopened = subprocess.check_output([
            '/usr/bin/sqlite3', '-readonly', str(self.out / 'fixture/meshchan.sqlite'),
            'PRAGMA quick_check; PRAGMA user_version; SELECT title, body FROM stored_drafts;',
        ], text=True)
        (self.out / 'ble-sqlite-reopen.txt').write_text(reopened)
        if reopened.splitlines() != ['ok', '1', 'BLE VM fixture|Saved during normal Quit']:
            raise ValueError('Independently reopened fixture did not contain the saved draft')

    def preedit(self, target):
        if target == 'diagnostic':
            self.act('nav','Diagnostics'); self.act('click','notProvided'); self.act('click','Text (UTF-8)'); self.field(0,'')
        elif target == 'device':
            self.act('nav','Device'); self.field(0,'5')
        else:
            self.act('nav','Drafts'); self.act('click','New')
            self.field(0,'vm' + self.mode.lower()); self.field(1,'')
        original = self.focus(target + '-before')
        assert original['sourceID'] in ['com.apple.keylayout.US','com.apple.keylayout.ABC']
        self.product.state['products'][self.mode][target + 'OriginalSource'] = original['sourceID']
        self.product.save()
        self.act('key','space','control')
        self.act('type','zhongwen')
        self.focus(target + '-preedit'); self.state(target + '-preedit')
        self.capture(target + '-preedit')
        print('REVIEW_REQUIRED: inspect original screenshot and focused-field JSON before continuing')

    def defer(self, target, action):
        if target == 'diagnostic' and action == 'operation': self.act('pointer','ping')
        elif target == 'diagnostic' and action == 'content': self.act('pointer','text')
        elif target == 'diagnostic' and action == 'start': self.act('pointer','Start and record')
        elif action == 'navigation': self.act('nav','Drafts' if target in ['device','diagnostic'] else 'Device')
        elif action == 'quit': self.act('key','q','command')
        elif target == 'draft' and action == 'save': self.act('pointer','Save')
        else: raise ValueError('Unsupported composing action')
        rows = self.state(target + '-deferred-' + action)
        assert not any(r.get('title','').startswith('Leave this') or r.get('value','').startswith('Leave this') for r in rows)
        assert not any('Dismiss menu' in r.get(k,'') for r in rows for k in ['title','value','description'])
        assert any('zhong' in r['value'] for r in rows if r['role'] in ['AXTextField','AXTextArea'])
        self.focus(target + '-deferred-' + action)
        self.capture(target + '-deferred-' + action)

    def commit(self, target):
        before = self.focus(target + '-before-commit')
        assert before['sourceID'] == 'com.apple.inputmethod.SCIM.ITABC'
        self.act('key','space')
        expected = '5中文' if target == 'device' else '中文'
        facts = self.focus(target + '-committed')
        assert facts['value'] == expected, facts
        with (self.out / 'visual-reviews.jsonl').open('a') as stream:
            stream.write(json.dumps({'target':target,'preeditImage':target + '-preedit.png','reviewedBeforeSpace':True,'focusPID':facts['focusOwnerPID'],'timeUtc':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime())}) + '\n')
        self.state(target + '-committed'); self.capture(target + '-committed')
        self.act('key','space','control')
        restored = self.focus(target + '-restored')
        assert restored['sourceID'] == self.product.state['products'][self.mode][target + 'OriginalSource']
        if target == 'device':
            self.expect('device-committed-invalid','Use decimal integers'); self.field(0,'5')
        elif target == 'diagnostic':
            self.act('nav','Device'); self.act('nav','Diagnostics'); self.act('field','0')
            assert self.focus('diagnostic-navigation-retained')['value'] == '中文'
            self.expect('diagnostic-no-port','Selected session port: None')
            self.act('click','Preview parameters'); self.expect('diagnostic-preview-rejected','invalid_input')
        else:
            self.act('key','s','command'); self.expect('draft-saved','Saved')

    def diagnostic_quit(self, choice):
        if choice not in ['Save','Discard']:
            raise ValueError('Choose Save or Discard')
        self.act('click','ping'); self.act('click','Finite Responder')
        self.expect('respond-choice','respond')
        self.act('click','respond'); self.act('click','PING'); self.act('field','0')
        assert self.focus('ping-return')['value'] == '中文'
        self.act('nav','Drafts'); self.act('click','New')
        self.field(0,'diagnosticgui'); self.field(1,'abc')
        self.act('key','q','command'); self.expect('dirty-continue','Leave this draft?')
        self.capture('dirty-continue'); self.act('click','Continue editing')
        self.expect('continued-offline','Storage ready')
        assert self.focus('continued-content')['value'] == 'abc'
        self.act('key','q','command'); self.expect('dirty-' + choice,'Leave this draft?')
        self.capture('dirty-' + choice); self.act('click',choice)
        for _ in range(50):
            try:
                self.product.settled(self.mode)
                return
            except (ValueError,subprocess.CalledProcessError) as error:
                last = error; time.sleep(0.1)
        raise ValueError('Diagnostic navigation quit did not settle: ' + str(last))

    def quit_decision(self, choice):
        # Actual Latin input after source restoration proves the source is usable.
        self.act('field','1'); self.act('key','right','command'); self.act('type','abc')
        assert self.focus('dirty-' + choice)['value'] == '中文abc'
        self.act('key','q','command'); self.expect('quit-' + choice,'Leave this draft?')
        self.capture('quit-' + choice)
        self.act('click',choice)
        if choice == 'Continue editing':
            self.expect('quit-continued','Storage ready')
            self.undo_suffix()
        else:
            for _ in range(50):
                try:
                    self.product.settled(self.mode)
                    return
                except (ValueError, subprocess.CalledProcessError) as error:
                    # No extra UI input or shutdown retry while actual close settles.
                    last = error; time.sleep(0.1)
            raise ValueError('Quit did not settle: ' + str(last))

    def undo_suffix(self):
        # Key delivery crosses Flutter's Undo grouping interval. Preserve and
        # inspect each real group instead of assuming three letters form one.
        for index in range(4):
            value = self.focus('undo-after-continue-' + str(index))['value']
            if value == '中文': return
            assert value in ['中文a','中文ab','中文abc'], value
            if index < 3: self.act('key','z','command')
        raise ValueError('Undo did not reach the saved Chinese body')

    def discard(self):
        self.act('nav','Drafts'); self.act('click','New')
        self.field(0,'vmdiscard'); self.field(1,'abc')
        assert self.focus('discard-dirty')['value'] == 'abc'
        self.act('key','q','command'); self.expect('quit-Discard','Leave this draft?')
        self.capture('quit-Discard'); self.act('click','Discard')
        for _ in range(50):
            try:
                self.product.settled(self.mode); return
            except (ValueError,subprocess.CalledProcessError) as error:
                last = error; time.sleep(0.1)
        raise ValueError('Discard quit did not settle: ' + str(last))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--config',required=True); p.add_argument('--evidence',required=True)
    p.add_argument('mode',choices=MODES)
    p.add_argument('stage',choices=['initial','preedit','defer','commit','quit','discard','diagnostic-quit','ble-passive','ble-passive-quit'])
    p.add_argument('value',nargs='?'); p.add_argument('action',nargs='?')
    p.add_argument('--visual-confirmed',action='store_true')
    args = p.parse_args()
    scenario = Scenario(Product(args.config,args.evidence),args.mode)
    if args.stage == 'initial': scenario.initial()
    elif args.stage == 'preedit': scenario.preedit(args.value)
    elif args.stage == 'defer': scenario.defer(args.value,args.action)
    elif args.stage == 'commit':
        if not args.visual_confirmed: p.error('View original preedit image and focus JSON first; then pass --visual-confirmed')
        scenario.commit(args.value)
    elif args.stage == 'quit': scenario.quit_decision(args.value)
    elif args.stage == 'discard': scenario.discard()
    elif args.stage == 'diagnostic-quit': scenario.diagnostic_quit(args.value)
    elif args.stage == 'ble-passive': scenario.ble_passive()
    elif args.stage == 'ble-passive-quit': scenario.ble_passive_quit()


if __name__ == '__main__': main()
