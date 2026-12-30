"""Run with python -B scripts/test_ohos_release.py. No device or signing data needed."""
import gzip
import json
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import ohos_release as release
from ohos_diagnostics import APP_LIBRARY, PIP_MARKER

HEAD = 'f' * 40
GO_INFO = (f'\tbuild\tvcs.revision={HEAD}\n\tbuild\tvcs.modified=false\n'
           '\tbuild\t-tags=netgo,openharmony_compat\n\tbuild\tGOARCH=arm64\n'
           '\tdep\tmodule\tv1.0.0\th1:example\n')


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name).resolve()
        self.output = self.source / 'out'
        (self.source / 'pubspec.yaml').write_text('version: 9.8.7+654', 'utf-8')
        self.lock = self.source / 'scripts/ohos/app/pubspec.lock'
        self.lock.parent.mkdir(parents=True)
        self.lock.write_bytes(b'fixture lock')
        (self.source / 'LICENSE').write_bytes(b'license')
        (self.source / 'scripts/ohos/GO-LICENSE').write_bytes(b'go license')
        self.hap = self.source / 'build/ohos' / release.HAP
        self.hap.parent.mkdir(parents=True)
        with zipfile.ZipFile(self.hap, 'w') as z:
            z.writestr('module.json', json.dumps({'app': {'buildMode': 'release', 'compileSdkVersion': '26'}}))
            z.writestr(release.CORE, b'core')
            z.writestr(APP_LIBRARY, b'app')
            z.writestr(release.ASSETS + 'NOTICES.Z', gzip.compress(b'notices'))
            z.writestr(release.ASSETS + 'assets/danmaku_emoji/LICENSE', b'emoji')
        cmd = patch.object(release.subprocess, 'check_output')
        self.addCleanup(cmd.stop)
        self.command = cmd.start()
        self.command.side_effect = [str(self.source), '', HEAD, GO_INFO]
        verify = patch.object(release, 'verify_hap', return_value={'libduanju_core.so': ['libc.so']})
        self.addCleanup(verify.stop)
        self.verify = verify.start()

    def test_candidate_uses_selected_checkout_and_checksums(self):
        release.package_candidate(self.source, self.output)
        self.assertEqual(self.verify.call_args.args[2], (release.BUNDLE, '9.8.7', 654))
        self.assertEqual(self.verify.call_args.kwargs['mode'], 'release')
        info = json.loads((self.output / 'inventory.json').read_text('utf-8'))
        self.assertEqual(info['gitCommit'], HEAD)
        self.assertEqual(info['revisionScope'], release.CORE)
        self.assertFalse(info['signatureVerified'])
        self.assertEqual(info['diagnostics'], {'ohosPipRestoreMarker': False})
        self.assertEqual(info['pubspecLockSha256'], release.sha256(self.lock))
        self.assertEqual(info['sha256'], release.sha256(self.hap))
        self.assertEqual(info['goDependencies'], [['module', 'v1.0.0', 'h1:example']])
        self.assertEqual(info['arm64Libraries'][release.CORE]['needed'], ['libc.so'])
        self.assertEqual((self.output / 'Flutter-NOTICES.txt').read_bytes(), b'notices')
        self.assertEqual((self.output / 'Emoji-LICENSE.txt').read_bytes(), b'emoji')
        lines = (self.output / 'SHA256SUMS').read_text('utf-8').splitlines()
        files = ['inventory.json', release.HAP, 'LICENSE', 'GO-LICENSE', 'Flutter-NOTICES.txt', 'Emoji-LICENSE.txt']
        self.assertCountEqual(lines, [f'{release.sha256(self.output / f)}  {f}' for f in files])

    def test_dirty_checkout_rejected(self):
        self.command.side_effect = [str(self.source), '?? untracked']
        with self.assertRaisesRegex(SystemExit, 'clean source'):
            release.package_candidate(self.source, self.output)
        self.verify.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_diagnostic_hap_is_rejected_by_default_before_inventory(self):
        self.replace_app(PIP_MARKER)
        with self.assertRaisesRegex(SystemExit, '--allow-pip-diagnostics'):
            release.package_candidate(self.source, self.output)
        self.verify.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_explicit_preview_records_binary_diagnostics_and_preserves_seven_assets(self):
        self.replace_app(PIP_MARKER)
        release.package_candidate(self.source, self.output, allow_pip_diagnostics=True)
        report = json.loads((self.output / 'inventory.json').read_text('utf-8'))
        self.assertEqual(report['diagnostics'], {'ohosPipRestoreMarker': True})
        self.assertEqual(len(list(self.output.iterdir())), 7)

    def replace_app(self, data):
        with zipfile.ZipFile(self.hap) as archive:
            files = {entry.filename: archive.read(entry) for entry in archive.infolist()}
        files[APP_LIBRARY] = data
        with zipfile.ZipFile(self.hap, 'w') as archive:
            for name, value in files.items():
                archive.writestr(name, value)

    def test_nested_source_directory_rejected(self):
        with self.assertRaisesRegex(SystemExit, 'Git worktree root'):
            release.package_candidate(self.source / 'scripts', self.output)
        self.verify.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_existing_directory_preserved(self):
        self.output.mkdir()
        with self.assertRaisesRegex(SystemExit, 'new output'):
            release.package_candidate(self.source, self.output)
        self.assertEqual(list(self.output.iterdir()), [])

    def test_incorrect_metadata_leaves_no_candidate(self):
        previous = self.output.parent / 'libduanju_core.so'
        previous.write_bytes(b'keep')
        original_files = set(self.output.parent.iterdir())
        for before, after in [(HEAD, HEAD + '0'), ('false', 'true'), ('arm64', 'amd64'),
                              ('netgo,openharmony_compat', 'netgo'), ('vcs.revision', 'missing')]:
            with self.subTest(before=before):
                self.command.side_effect = [str(self.source), '', HEAD, GO_INFO.replace(before, after)]
                with self.assertRaisesRegex(SystemExit, 'Go build metadata'):
                    release.package_candidate(self.source, self.output)
                self.assertFalse(self.output.exists())
                self.assertEqual(previous.read_bytes(), b'keep')
                self.assertEqual(set(self.output.parent.iterdir()), original_files)

    def test_corrupt_checksum_readback_rejected(self):
        with (patch.object(release, 'write_inventory'),
              patch.object(Path, 'read_text', return_value='corrupt'),
              self.assertRaisesRegex(SystemExit, 'SHA256SUMS')):
            release.package_candidate(self.source, self.output)
        self.assertFalse(self.output.exists())


if __name__ == '__main__':
    unittest.main()
