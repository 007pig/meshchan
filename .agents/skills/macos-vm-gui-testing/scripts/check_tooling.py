#!/usr/bin/env python3
"""Offline checks for guest identity guards, review timeout and result validation."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.dont_write_bytecode = True
import vm

class ToolingChecks(unittest.TestCase):
    def key_config(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        key = root / 'identity'
        key.touch(mode=0o600)
        (root / 'known_hosts').touch()
        path = root / 'config.json'
        path.write_text(json.dumps(dict(
            host='192.0.2.1', user='test', uuid='00000000-0000-0000-0000-000000000000',
            known_hosts=str(root / 'known_hosts'), runtime_dir=str(root / 'runtime'),
            evidence_dir=str(root / 'evidence'), guest_root='/Users/test/probe',
            identity_file=str(key), utm_name='test-guest')))
        return path

    def test_up_preserves_pin_across_dhcp_changes(self):
        guest = vm.VM(self.key_config())
        for state in ('started', 'paused', 'stopped'):
            with self.subTest(state=state), patch.object(vm, 'call') as call, \
                    patch.object(vm.subprocess, 'run') as run, contextlib.redirect_stdout(io.StringIO()):
                call.return_value.stdout = state
                run.side_effect = [subprocess.CompletedProcess([], 0, '192.0.2.2\n'),
                                   subprocess.CompletedProcess([], 0)]
                guest.up()
                self.assertEqual(call.call_count, 1 if state == 'started' else 2)
                if state != 'started':
                    self.assertEqual(call.call_args.args[0], ['utmctl', 'start', 'test-guest'])
                command = run.call_args.args[0]
                for option in ('HostName=192.0.2.2', 'HostKeyAlias=192.0.2.1',
                               'StrictHostKeyChecking=yes', 'BatchMode=yes'):
                    self.assertIn(option, command)
                self.assertIn('IOConsoleLocked', command[-1])

    def test_up_retries_address_and_ssh_timeouts(self):
        guest = vm.VM(self.key_config())
        address = subprocess.CompletedProcess([], 0, '192.0.2.2')
        with patch.object(vm, 'call') as call, patch.object(vm.subprocess, 'run') as run, \
                patch.object(vm.time, 'sleep') as sleep, contextlib.redirect_stdout(io.StringIO()):
            call.return_value.stdout = 'started'
            run.side_effect = [subprocess.TimeoutExpired('utmctl', 10), address,
                               subprocess.TimeoutExpired('ssh', 15), address,
                               subprocess.CompletedProcess([], 0)]
            guest.up()
            self.assertEqual(call.call_count, 1)
            self.assertEqual(sleep.call_count, 2)
            self.assertEqual([c.args[0][0] for c in run.call_args_list],
                             ['utmctl', 'utmctl', 'ssh', 'utmctl', 'ssh'])

    def test_up_does_not_retry_failed_guard_after_timeout(self):
        guest = vm.VM(self.key_config())
        with patch.object(vm, 'call') as call, patch.object(vm.subprocess, 'run') as run, \
                patch.object(vm.time, 'sleep') as sleep:
            call.return_value.stdout = 'started'
            run.side_effect = [subprocess.TimeoutExpired('utmctl', 10),
                               subprocess.CompletedProcess([], 0, '192.0.2.2'),
                               subprocess.CompletedProcess([], 1)]
            with self.assertRaisesRegex(ValueError, 'guest identity'):
                guest.up()
            sleep.assert_called_once_with(2)

    def test_up_bounds_repeated_timeouts(self):
        guest = vm.VM(self.key_config())
        elapsed = 0

        def advance(seconds):
            nonlocal elapsed
            elapsed += seconds
            self.assertLessEqual(elapsed, 90)

        def probe(args, *, timeout, **kwargs):
            if args[0] == 'utmctl':
                advance(2)
                return subprocess.CompletedProcess([], 0, '192.0.2.2')
            advance(timeout)
            raise subprocess.TimeoutExpired('ssh', timeout)

        with patch.object(vm, 'call') as call, patch.object(vm.subprocess, 'run', probe), \
                patch.object(vm.time, 'monotonic', lambda: elapsed), patch.object(vm.time, 'sleep', advance):
            call.return_value.stdout = 'started'
            with self.assertRaisesRegex(ValueError, 'unavailable after startup'):
                guest.up()
            self.assertEqual(elapsed, 90)

    def test_up_refuses_unknown_state_and_authentication_failure(self):
        guest = vm.VM(self.key_config())
        with patch.object(vm, 'call') as call, patch.object(vm.subprocess, 'run') as run:
            call.return_value.stdout = 'starting'
            with self.assertRaisesRegex(ValueError, 'changing state'):
                guest.up()
            run.assert_not_called()
            call.return_value.stdout = 'started'
            run.side_effect = [subprocess.CompletedProcess([], 0, '192.0.2.2'),
                               subprocess.CompletedProcess([], 255, stderr=b'Permission denied')]
            with self.assertRaisesRegex(ValueError, 'pinned key'):
                guest.up()
            self.assertEqual(run.call_count, 2)

    def test_key_cannot_fall_back_to_password(self):
        path = self.key_config()
        data = json.loads(path.read_text())
        data['credentials_file'] = 'unused'
        path.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, 'one authentication'):
            vm.VM(path)

    def test_missing_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / 'config.json'
            config.write_text('{}')
            with self.assertRaisesRegex(ValueError, 'Missing configuration'):
                vm.VM(config)

    def test_invalid_stage(self):
        result = subprocess.run([sys.executable, str(vm.HERE / 'vm.py'), 'run', 'unknown'], capture_output=True)
        self.assertEqual(result.returncode, 2)

    def test_private_askpass_and_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            credentials = root / 'credentials.json'
            credentials.write_text(json.dumps({'password':'disposable-test-value'}))
            credentials.chmod(0o600)
            import os
            env = dict(os.environ, MESHCHAN_VM_PYTHON=sys.executable,
                       MESHCHAN_VM_CREDENTIALS=str(credentials))
            result = subprocess.run([str(vm.HERE / 'askpass.sh'),'Guest password:'], env=env,capture_output=True,text=True)
            self.assertEqual(result.stdout,'disposable-test-value\n')
            self.assertEqual(result.returncode,0)
            for prompt in ['Host key verification?', 'Key passphrase:']:
                result = subprocess.run([str(vm.HERE / 'askpass.sh'),prompt],env=env,capture_output=True)
                self.assertNotEqual(result.returncode,0)
                self.assertEqual(result.stdout,b'')
            credentials.chmod(0o644)
            result = subprocess.run([str(vm.HERE / 'askpass.sh'),'Guest password:'],env=env,capture_output=True)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual(result.stdout,b'')

    def test_private_credential_identity_before_authentication(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'known_hosts').touch()
            credential_path = root / 'credentials.json'
            credential_path.write_text(json.dumps({'host':'192.0.2.2','user':'test','uuid':'00000000-0000-0000-0000-000000000000','password':'disposable-test-value'}))
            credential_path.chmod(0o600)
            config = dict(host='192.0.2.1',user='test',uuid='00000000-0000-0000-0000-000000000000',known_hosts=str(root/'known_hosts'),runtime_dir=str(root/'runtime'),evidence_dir=str(root/'evidence'),guest_root='/Users/test/probe',credentials_file=str(credential_path))
            (root / 'config.json').write_text(json.dumps(config))
            with patch.object(vm,'call') as call:
                with self.assertRaisesRegex(ValueError,'must match'):
                    vm.VM(root / 'config.json').connect()
            call.assert_not_called()

    def test_product_cannot_pass_textedit_verifier(self):
        with tempfile.TemporaryDirectory() as tmp:
            run = Path(tmp) / '20260101T000000Z-product-123'
            run.mkdir()
            (run / 'exit-code').write_text('0\n')
            with self.assertRaisesRegex(ValueError,'product runner'):
                vm.verify(run)

    def test_vm_hardware_entrypoint_retired_before_connection(self):
        source = vm.HERE.parents[3] / 'apps/meshchan_app/tool/macos_vm/scenario.py'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            result = subprocess.run([
                sys.executable,str(source),'--config',str(root/'MISSING-CONFIG'),
                '--evidence',str(root/'evidence'),'DebugDevice','check',
                '--port','/dev/cu.com.redhat.spice.01',
            ],capture_output=True,text=True)
            self.assertEqual(result.returncode,2)
            self.assertIn('invalid choice',result.stderr)
            self.assertFalse((root/'evidence').exists())

    def test_product_custom_root_rejected_before_owner_or_evidence(self):
        import importlib.util
        source = vm.HERE.parents[3] / 'apps/meshchan_app/tool/macos_vm/host.py'
        spec = importlib.util.spec_from_file_location('product_ui',source)
        product = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(product)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root/'known_hosts').touch()
            config = dict(host='192.0.2.1',user='test',uuid='00000000-0000-0000-0000-000000000000',known_hosts=str(root/'known_hosts'),runtime_dir=str(root/'runtime'),evidence_dir=str(root/'evidence'),guest_root='/Users/test/custom')
            (root/'config.json').write_text(json.dumps(config))
            with self.assertRaisesRegex(ValueError,'before launching an owner'):
                product.Product(root/'config.json',root/'evidence')
            self.assertFalse((root/'evidence').exists())

    def test_native_helpers_refuse_host(self):
        if BUILD is None:
            self.skipTest('Pass build directory to exercise native guards')
        for relative in ['bin/key-input', 'bin/place-window', 'pinyin-bin/ime-inspect', 'UTMUIProbe.app/Contents/MacOS/UTMUIProbe']:
            result = subprocess.run([str(Path(BUILD) / relative), 'reset'], capture_output=True)
            self.assertEqual(result.returncode, 65, relative)

    def test_guest_scripts_refuse_wrong_identity(self):
        for script in ['guest.sh', 'pinyin.sh', 'stop-guest.sh']:
            result = subprocess.run(['bash', str(vm.HERE / script), '00000000-0000-0000-0000-000000000000', 'baseline'], capture_output=True)
            self.assertEqual(result.returncode, 65, script)

    def test_remote_guard_covers_compound_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'known_hosts').touch()
            config = {'host':'192.0.2.1', 'user':'test', 'uuid':'00000000-0000-0000-0000-000000000000', 'known_hosts':str(root / 'known_hosts'), 'runtime_dir':str(root / 'runtime'), 'evidence_dir':str(root / 'evidence'), 'guest_root':'/Users/test/probe'}
            (root / 'config.json').write_text(json.dumps(config))
            client = vm.VM(root / 'config.json')
            sentinel = root / 'MUST_NOT_EXIST'
            with patch.object(vm, 'call') as call:
                client.remote('true; touch ' + str(sentinel))
            command = call.call_args.args[0][-1]
            result = subprocess.run(['bash', '-c', command], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(sentinel.exists())
            with self.assertRaises(ValueError):
                client.runpath('../escape')

    def test_preedit_review_timeout_without_commit(self):
        source = (vm.HERE / 'pinyin.sh').read_text()
        function = source.split('review_gate() {',1)[1].split('\nsw_vers',1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            # Accelerate the wait without changing its control flow.
            script = 'run="$1"\nsleep() { :; }\nreview_gate() {' + function + '\nreview_gate zhongwen\n'
            result = subprocess.run(['bash', '-c', script, 'test', tmp], capture_output=True)
            self.assertEqual(result.returncode, 78)
            self.assertTrue((Path(tmp) / 'ready-zhongwen').exists())
            self.assertFalse((Path(tmp) / 'commit-zhongwen').exists())
            self.assertFalse((Path(tmp) / 'actual.txt').exists())

    def test_independent_saved_text_verification(self):
        with tempfile.TemporaryDirectory() as tmp:
            run = Path(tmp) / '20260101T000000Z-baseline-123'
            run.mkdir()
            (run / 'exit-code').write_text('0\n')
            (run / 'actual.txt').write_text(''.join(f'VM-baseline-{i:03d}\n' for i in range(1,4)))
            for name in ['start','middle','end']:
                (run / (name + '.png')).write_bytes(b'\x89PNG\r\n\x1a\n')
            for i in range(1,4):
                (run / f'focus-{i}.json').write_text('{"focusVerified":true}')
            with contextlib.redirect_stdout(io.StringIO()):
                vm.verify(run)
            (run / 'actual.txt').write_text('injected or missing content\n')
            with self.assertRaisesRegex(ValueError, 'Actual saved text'):
                vm.verify(run)
            (run / 'exit-code').write_text('143')
            with self.assertRaisesRegex(ValueError, 'interrupted'):
                vm.verify(run)

if __name__ == '__main__':
    BUILD = sys.argv[1] if len(sys.argv) > 1 else None
    # Keep build path for the native test; unittest receives no positional path.
    unittest.main(argv=[sys.argv[0]], verbosity=2)
