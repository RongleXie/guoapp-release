"""Run with python -B scripts/test_ohos_device.py. No physical device is used."""
import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import ohos_device as device

UNSIGNED = device.ROOT / 'build/ohos/guoapp-release-unsigned.hap'
PIN = 'a' * 64
ABSENT = 'error: failed to get information'
INSTALLED = 'AppMod install path:product.hap msg:install bundle successfully.\nAppMod finish'
STARTED = 'start ability successfully.'


def bundle(code):
    return device.BUNDLE + ':\n' + json.dumps({
        'applicationInfo': {'bundleName': device.BUNDLE, 'versionCode': code},
    })


class DeviceGateTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.hap = Path(tmp.name) / 'mock.hap'
        self.hap.write_bytes(b'test')
        self.code = device.product_identity()[2]
        self.hdc = self.mock('hdc')
        self.verify = self.mock('verify_hap')
        self.mock('time')

    def mock(self, name):
        p = patch.object(device, name)
        self.addCleanup(p.stop)
        return p.start()

    def run_gate(self, *args):
        with patch.object(device, 'verify_signature', return_value=PIN), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            device.main([str(self.hap), *args])

    def test_default_verification_is_local(self):
        self.run_gate()
        self.hdc.assert_not_called()
        directory, snapshot, identity = self.verify.call_args.args
        self.assertEqual(identity, device.product_identity())
        self.assertNotEqual(snapshot, self.hap)
        self.assertFalse(directory.exists())

    @unittest.skipUnless(UNSIGNED.is_file() and shutil.which('java') and
                         (os.getenv('HOS_SDK_HOME') or os.getenv('DEVECO_SDK_HOME')),
                         'Build the unsigned release HAP and configure DevEco SDK + Java')
    def test_sdk_rejects_actual_unsigned_release(self):
        with self.assertRaisesRegex(SystemExit, 'signature not found'):
            device.main([str(UNSIGNED), '--install', '--start'])
        self.verify.assert_not_called()
        self.hdc.assert_not_called()

    def test_missing_verification_outputs_rejected(self):
        with patch.object(device, 'find_ndk', return_value=Path('sdk/native')), \
                patch.object(Path, 'is_file', return_value=True), \
                patch.object(device.subprocess, 'run') as run, \
                patch.object(Path, 'stat') as stat:
            run.return_value.returncode = 0
            stat.return_value.st_size = 0
            with self.assertRaisesRegex(SystemExit, 'Missing certificate'):
                device.verify_signature(self.hap, self.hap.parent)

    def test_target_required_for_ambiguous_or_unknown_devices(self):
        for output, key in [('[Empty]', None), ('one\ntwo', None), ('one', 'two'),
                            ('[Fail] Connect failed', None)]:
            self.hdc.return_value = output
            with self.subTest(output=output), self.assertRaises(SystemExit):
                device.select_target(key)

    def test_first_install_and_start(self):
        self.hdc.side_effect = ['one\ntwo', ABSENT + ' and the parameters may be wrong.',
                                'absent', INSTALLED, bundle(self.code), STARTED, '123']
        self.run_gate('--target', 'two', '--install', '--start')
        calls = [c.args for c in self.hdc.call_args_list]
        self.assertTrue(all(c[:2] == ('-t', 'two') for c in calls[1:]))
        self.assertEqual(calls[2][2], 'shell')
        self.assertIn('bm dump -a |', calls[2][3])
        self.assertIn(device.BUNDLE, calls[2][3])
        self.assertEqual(calls[3][2], 'install')
        self.assertNotIn('-r', calls[3])
        self.assertEqual(calls[-1][-2:], ('pidof', device.BUNDLE))

    def test_lookup_failure_does_not_establish_absence(self):
        for listing in [ABSENT, '', 'present', 'unknown', 'absent\nerror: disconnected']:
            self.hdc.reset_mock()
            self.hdc.side_effect = ['one', ABSENT, listing]
            with self.subTest(listing=listing), self.assertRaises(SystemExit):
                self.run_gate('--install')
            self.assertEqual(self.hdc.call_count, 3)

    def test_conflicting_dump_fields_are_rejected(self):
        for name, code in [('other', 1), (device.BUNDLE, 2), (device.BUNDLE, True)]:
            self.hdc.return_value = json.dumps({
                'name': name, 'versionCode': code,
                'applicationInfo': {'bundleName': device.BUNDLE, 'versionCode': 1},
            })
            with self.subTest(name=name, code=code), self.assertRaises(SystemExit):
                device.installed_version('one')

    def test_first_install_refuses_existing_or_unknown_state(self):
        for output in [bundle(self.code), 'error: transport failure', 'invalid',
                       '{"name":"other", "versionCode":1}', '{broken']:
            self.hdc.reset_mock()
            self.hdc.side_effect = ['one', output]
            with self.subTest(output=output), self.assertRaises(SystemExit):
                self.run_gate('--install')
            self.assertEqual(self.hdc.call_count, 2)

    def test_upgrade_needs_matching_signer(self):
        for args in [[], ['--signer-sha256', 'x'], ['--signer-sha256', 'b' * 64]]:
            with self.subTest(args=args), self.assertRaises(SystemExit):
                self.run_gate('--upgrade', *args)
        self.hdc.assert_not_called()

    def test_upgrade_requires_older_version_and_postcheck(self):
        for output in [[ABSENT], [bundle(self.code)], [bundle(self.code + 1)],
                       [bundle(self.code - 1), 'install failed, success count: 0'],
                       [bundle(self.code - 1), 'unsuccessful', bundle(self.code)],
                       [bundle(self.code - 1), 'uninstall bundle successfully.', bundle(self.code)],
                       [bundle(self.code - 1), INSTALLED, bundle(self.code - 1)]]:
            self.hdc.side_effect = ['one', *output]
            with self.subTest(output=output), self.assertRaises(SystemExit):
                self.run_gate('--upgrade', '--signer-sha256', PIN)

    def test_upgrade_replaces_without_uninstall(self):
        self.hdc.side_effect = ['one', bundle(self.code - 1), INSTALLED, bundle(self.code)]
        self.run_gate('--upgrade', '--signer-sha256', PIN.upper())
        self.assertEqual(self.hdc.call_args_list[2].args[2:4], ('install', '-r'))
        self.assertEqual(self.hdc.call_count, 4)

    def test_start_requires_matching_version_and_live_process(self):
        for output in [[ABSENT], [bundle(self.code - 1)], [bundle(self.code), 'failed'],
                       [bundle(self.code), 'start ability unsuccessful.', '123'],
                       [bundle(self.code), STARTED, '']]:
            self.hdc.side_effect = ['one', *output]
            with self.subTest(output=output), self.assertRaises(SystemExit):
                self.run_gate('--start')


if __name__ == '__main__':
    unittest.main()
