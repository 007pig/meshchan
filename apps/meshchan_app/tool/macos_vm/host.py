#!/usr/bin/env python3
"""Meshchan VM UI harness; host orchestration emits no GUI input events."""
import argparse
import contextlib
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tarfile
import tempfile
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
SKILL = REPO / '.agents/skills/macos-vm-gui-testing/scripts'
spec = importlib.util.spec_from_file_location('meshchan_vm', SKILL / 'vm.py')
vm_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vm_module)
q = shlex.quote
MODES = ['Debug','Release','DebugDiscard','ReleaseDiscard','DebugDevice','ReleaseDevice']


def verify_passive_ble_reports(reports):
    observations = [
        report for report in reports
        if report.get('verification') == 'meshchan.ble.passive.2c2'
    ]
    if [report.get('stage') for report in observations] != ['registered', 'offlineReady', 'beforeQuit']:
        raise ValueError('Expected passive BLE observations at registration, offline readiness, and Quit')
    for report in observations:
        if (
            report.get('passed') is not True
            or report.get('state') != 'uninitialized'
            or report.get('authorization') != 'unknown'
            or any(
                type(report.get(key)) is not int or report[key] != 0
                for key in ('centralAllocations', 'peripheralAllocations')
            )
        ):
            raise ValueError('Passive BLE observation did not confirm both manager counts at zero')
    return observations


class Product:
    def __init__(self, config, evidence):
        self.vm = vm_module.VM(config)
        if self.vm.root != '/Users/' + self.vm.c['user'] + '/utm-ui-isolation':
            raise ValueError('Meshchan product runner requires the default dedicated guest_root before launching an owner')
        self.out = Path(evidence).resolve()
        self.out.mkdir(parents=True, exist_ok=True)
        self.state_path = self.out / 'session.json'
        self.state = json.loads(self.state_path.read_text()) if self.state_path.exists() else {'products': {}}

    def save(self):
        with tempfile.TemporaryDirectory(dir=self.out, prefix='.session-') as temporary:
            pending = Path(temporary) / self.state_path.name
            pending.write_text(json.dumps(self.state, indent=2) + '\n', encoding='utf-8')
            pending.replace(self.state_path)

    def upload(self, entries, destination):
        with tempfile.TemporaryFile(dir=self.out) as stream:
            with tarfile.open(fileobj=stream, mode='w') as archive:
                for source, name in entries:
                    archive.add(source, arcname=name)
            stream.seek(0)
            self.vm.remote('set -e\nmkdir -p ' + q(destination) + '\n/usr/bin/tar -xf - -C ' + q(destination), stdin=stream, timeout=180)

    def prepare(self):
        if 'run' in self.state:
            raise ValueError('This evidence directory already has a run; reuse it or choose a new directory')
        driver = self.out / 'meshchan-ui'
        subprocess.run(['xcrun', 'swiftc', '-module-cache-path', str(self.out / 'module-cache'), str(HERE / 'MeshchanUI.swift'), '-o', str(driver)], check=True)
        subprocess.run(['codesign', '--force', '--sign', '-', str(driver)], check=True)
        self.vm.remote('test ! -d ' + q(self.vm.root + '/active.lock'), timeout=10)
        self.upload([(SKILL / 'guest.sh','guest.sh'), (SKILL / 'stop-guest.sh','stop-guest.sh'), (HERE / 'product.sh','product.sh'), (driver,'product-bin/meshchan-ui')], self.vm.root)
        capture = io.StringIO()
        with contextlib.redirect_stdout(capture):
            self.vm.start('product')
        self.state['run'] = capture.getvalue().strip()
        self.save()
        print(self.state['run'])

    def job(self, script, *, timeout=20):
        if type(timeout) is not int or not 1 <= timeout <= 180:
            raise ValueError('Guest job timeout must be between 1 and 180 seconds')
        run = self.vm.runpath(self.state['run'])
        job = str(time.time_ns())
        # The queue is private to this explicit GUI-session executor run.
        self.vm.remote('set -e\ntest ! -f ' + q(run + '/exit-code') + '\ncat > ' + q(run + '/queue/' + job + '.tmp') + '\nmv ' + q(run + '/queue/' + job + '.tmp') + ' ' + q(run + '/queue/' + job + '.sh'), input='set -euo pipefail\n' + script + '\n', text=True, timeout=10)
        reply = run + '/replies/' + job
        reply_exit = q(reply + '.exit')
        try:
            # The guest writes the receipt directly. Wait for a complete line.
            result = self.vm.remote(f'''for attempt in {{1..{timeout * 10}}}; do
    if test -f {reply_exit} && IFS= read -r job_code < {reply_exit}; then
        cat {q(reply + '.stdout')}
        cat {q(reply + '.stderr')} >&2
        exit "$job_code"
    fi
    sleep 0.1
done
echo "Job response pending; do not resend input" >&2
exit 75
''', capture_output=True, text=True, timeout=timeout+5)
        except subprocess.CalledProcessError as error:
            raise ValueError('Guest command failed: ' + error.stderr.strip()) from None
        return result.stdout

    def launch(self, mode, app, fixture_source=None, *, verify_passive_ble=False):
        if mode in self.state['products']:
            raise ValueError('Mode already launched; use a new run for another fixture')
        product = self.vm.root + '/products/' + self.state['run'] + '-' + mode
        app = Path(app).resolve()
        subprocess.run(['codesign','--verify','--deep','--strict','--all-architectures',str(app)], check=True)
        binary_hash = hashlib.sha256((app / 'Contents/MacOS/Meshchan').read_bytes()).hexdigest()
        self.vm.remote('test ! -e ' + q(product), timeout=10)
        self.upload([(app,'Meshchan.app')], product)
        if fixture_source is not None:
            fixture_source = Path(fixture_source).resolve()
            if not fixture_source.is_dir():
                raise ValueError('A closed owned fixture directory is required')
            self.upload([(fixture_source, 'fixture')], product)
        # The full app, cwd, owner directory, output and drivers are outside Documents.
        arguments = ['--data-dir=' + product + '/fixture']
        if verify_passive_ble:
            arguments.append('--meshchan-ble-passive-check')
        script = f'''mkdir -p {q(product + '/fixture')} {q(product + '/cwd')}
cd {q(product + '/cwd')}
/usr/bin/codesign --verify --deep --strict --all-architectures {q(product + '/Meshchan.app')}
{shlex.join([product + '/Meshchan.app/Contents/MacOS/Meshchan', *arguments])} > {q(product + '/app.stdout')} 2> {q(product + '/app.stderr')} < /dev/null &
echo $!'''
        pid = int(self.job(script).strip())
        self.state['products'][mode] = {'root':product,'pid':pid,'sourceApp':str(app),'executableSha256':binary_hash}
        if verify_passive_ble:
            self.state['products'][mode]['verifyPassiveBle'] = True
        self.save()
        for _ in range(50):
            try:
                self.act(mode, ['activate'])
                break
            except (ValueError, subprocess.CalledProcessError):
                time.sleep(0.2)
        else:
            raise ValueError('Fixture did not become available; inspect its existing logs before retrying')
        print(json.dumps(self.state['products'][mode]))

    def act(self, mode, args):
        product = self.state['products'][mode]
        root = product['root']
        argv = [self.vm.root + '/product-bin/meshchan-ui', str(product['pid']), *args]
        verification = '1' if product.get('verifyPassiveBle') else '0'
        return self.job('\n'.join([
            'export MESHCHAN_VM_PRODUCT_ROOT=' + q(root),
            'export MESHCHAN_GUI_FIXTURE=' + q(root + '/fixture'),
            'export MESHCHAN_VM_BLE_PASSIVE=' + verification,
            shlex.join(argv),
        ]))

    def collect(self, mode):
        product = self.state['products'][mode]
        root = product['root']
        # Screenshots/logs can be collected while live; a database is never a
        # live-owner snapshot. Closed fixtures are collected only after OS exit.
        pid = int(product['pid'])
        process = self.vm.remote('if /bin/ps -p ' + str(pid) + ' -o pid= >/dev/null; then echo live; else echo closed; fi', capture_output=True, text=True, timeout=10)
        exclude_fixture = process.stdout.strip() != 'closed' or bool(getattr(process, 'stderr', '').strip())
        target = self.out / mode
        target.mkdir(exist_ok=True)
        with tempfile.TemporaryFile(dir=self.out) as stream:
            self.vm.remote('/usr/bin/tar -cf - -C ' + q(root) + ' --exclude=Meshchan.app' + (' --exclude=fixture' if exclude_fixture else '') + ' .', stdout=stream, timeout=60)
            stream.seek(0)
            with tarfile.open(fileobj=stream) as archive:
                archive.extractall(target, filter='data')
        print(target)

    def settled(self, mode):
        product = self.state['products'][mode]
        # Never query closed application UI, and never kill an owner to produce PASS.
        self.vm.remote('test -z "$(/bin/ps -p ' + str(product['pid']) + ' -o pid=)"', timeout=10)
        self.collect(mode)
        reports = [json.loads(s) for s in (self.out / mode / 'app.stdout').read_text().splitlines() if s.startswith('{')]
        if not reports or not all(reports[-1].get(k) is True for k in ['resourcesReleased','workerExited']) or any(reports[-1].get(k) != 0 for k in ['pendingRequests','receivePorts']):
            raise ValueError('Normal resource/worker shutdown receipt missing')
        if product.get('verifyPassiveBle'):
            if reports[-1].get('quitPhase') != 'ready' or reports[-1].get('workerWasSpawned') is not True:
                raise ValueError('Passive BLE verification did not close an offline-ready runtime')
            product['passiveBle'] = verify_passive_ble_reports(reports)
        product['shutdown'] = reports[-1]
        self.save()
        print(json.dumps(reports[-1]))

    def finish(self):
        for mode in self.state['products']:
            self.settled(mode)
        self.vm.remote('touch ' + q(self.vm.runpath(self.state['run']) + '/finish'), timeout=10)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--config', required=True)
    p.add_argument('--evidence', required=True)
    sub = p.add_subparsers(dest='command', required=True)
    sub.add_parser('prepare')
    launch = sub.add_parser('launch'); launch.add_argument('mode', choices=MODES); launch.add_argument('app'); launch.add_argument('--fixture-source', type=Path)
    launch.add_argument('--verify-passive-ble', action='store_true')
    action = sub.add_parser('action'); action.add_argument('mode', choices=MODES); action.add_argument('args', nargs='+')
    for command in ['collect','settled']:
        mode = sub.add_parser(command); mode.add_argument('mode',choices=MODES)
    sub.add_parser('finish')
    args = p.parse_args()
    product = Product(args.config,args.evidence)
    if args.command == 'prepare': product.prepare()
    elif args.command == 'launch': product.launch(args.mode,args.app,args.fixture_source,verify_passive_ble=args.verify_passive_ble)
    elif args.command == 'action': print(product.act(args.mode,args.args),end='')
    elif args.command == 'collect': product.collect(args.mode)
    elif args.command == 'settled': product.settled(args.mode)
    elif args.command == 'finish': product.finish()


if __name__ == '__main__':
    try:
        main()
    except (ValueError,OSError,subprocess.SubprocessError) as error:
        print('ERROR: ' + str(error),file=sys.stderr)
        sys.exit(1)
