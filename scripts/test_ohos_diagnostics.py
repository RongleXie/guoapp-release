"""Verify opt-in PiP diagnostics without a device, SDK downloads or credentials."""
import contextlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zipfile

import build_ohos as build
import ohos_diagnostics as diagnostics

BASH = shutil.which('bash')
if not BASH and os.name == 'nt' and shutil.which('git'):
    candidate = Path(shutil.which('git')).parent.parent / 'bin/bash.exe'
    if candidate.is_file():
        BASH = str(candidate)


class DiagnosticPackageTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.hap = Path(tmp.name) / 'test.hap'

    def write_hap(self, data=b'ordinary app'):
        with zipfile.ZipFile(self.hap, 'w') as archive:
            archive.writestr(diagnostics.APP_LIBRARY, data)

    def test_binary_marker_is_the_source_of_truth(self):
        for active in (False, True):
            with self.subTest(active=active):
                self.write_hap(diagnostics.PIP_MARKER if active else b'ordinary app')
                self.assertEqual(diagnostics.hap_pip_diagnostics(self.hap), active)

    def test_formal_release_rejects_binary_even_with_missing_or_false_report(self):
        self.write_hap(b'app' + diagnostics.PIP_MARKER)
        for report in ({}, {'diagnostics': {'ohosPipRestoreMarker': False}},
                       {'diagnostics': {'ohosPipRestoreMarker': True}}):
            with self.subTest(report=report), self.assertRaises(SystemExit):
                diagnostics.verify_release_diagnostics(report, self.hap)

    def test_formal_release_preserves_ordinary_legacy_compatibility(self):
        self.write_hap()
        for report in ({}, {'diagnostics': {'ohosPipRestoreMarker': False}}):
            with self.subTest(report=report):
                diagnostics.verify_release_diagnostics(report, self.hap)

    def test_malformed_or_mismatched_inventory_rejected(self):
        self.write_hap()
        for field in (None, True, {}, {'ohosPipRestoreMarker': True},
                      {'ohosPipRestoreMarker': 0},
                      {'ohosPipRestoreMarker': False, 'other': False}):
            with self.subTest(field=field), self.assertRaises(SystemExit):
                diagnostics.verify_release_diagnostics({'diagnostics': field}, self.hap)

    def test_unreadable_missing_or_duplicate_library_is_not_a_production_package(self):
        for payload in ('corrupt', 'missing', 'duplicate'):
            with self.subTest(payload=payload):
                if payload == 'corrupt':
                    self.hap.write_bytes(b'invalid zip')
                else:
                    with zipfile.ZipFile(self.hap, 'w') as archive:
                        if payload == 'duplicate':
                            archive.writestr(diagnostics.APP_LIBRARY, b'app')
                            with self.assertWarns(UserWarning):
                                archive.writestr(diagnostics.APP_LIBRARY, b'app2')
                with self.assertRaises(SystemExit):
                    diagnostics.hap_pip_diagnostics(self.hap)


class DiagnosticBuildTest(unittest.TestCase):
    def test_build_passes_define_only_with_explicit_opt_in(self):
        with (patch.object(build, 'configure', return_value=('bundle', '1', 1)),
              patch.object(build, 'stage_app'), patch.object(build, 'flutter'),
              patch.object(build, 'check_plugins'), patch.object(build, 'package_hap') as package):
            for enabled in (False, True):
                with self.subTest(enabled=enabled):
                    build.build_app(Path('stage'), SimpleNamespace(
                        offline=True, check=False, release=True, pip_diagnostics=enabled))
                    extra = package.call_args.args[3:]
                    flag = '--dart-define=GUOAPP_OHOS_PIP_DIAGNOSTICS=true'
                    self.assertEqual(flag in extra, enabled)

    def test_cli_defaults_off_and_accepts_explicit_flag(self):
        with tempfile.TemporaryDirectory() as tmp:
            @contextlib.contextmanager
            def stage(**kwargs):
                yield Path(tmp)

            with (patch.object(build, 'prepare_bundled_modules'),
                  patch.object(build, 'build_ohos_core'),
                  patch.object(build, 'build_stage', side_effect=stage),
                  patch.object(build, 'build_app') as app):
                for flags in ([], ['--pip-diagnostics']):
                    with self.subTest(flags=flags), patch.object(sys, 'argv', ['build_ohos.py', *flags]):
                        build.main()
                        self.assertEqual(app.call_args.args[1].pip_diagnostics, bool(flags))

    @unittest.skipUnless(BASH, 'Bash unavailable')
    def test_ci_diagnostics_are_restricted_before_any_download(self):
        prefix = (build.ROOT / 'scripts/ci_ohos.sh').read_text('utf-8').split('work=$(mktemp', 1)[0]
        script = prefix + "\nprintf '%s\\n' \"${pip_build_args[*]}\"\n"
        base = dict(os.environ, GITHUB_EVENT_NAME='workflow_dispatch',
                    GITHUB_REF='refs/heads/public/ohos-pip-lifecycle',
                    GITHUB_REPOSITORY='RongleXie/guoapp-release')
        for value in ('', 'false', 'true'):
            with self.subTest(value=value):
                run = subprocess.run([BASH, '-c', script], env=dict(base, OHOS_PIP_DIAGNOSTICS=value),
                                     capture_output=True, text=True, timeout=15)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(run.stdout.strip(), '--pip-diagnostics' if value == 'true' else '')
        for overrides in (dict(OHOS_PIP_DIAGNOSTICS='yes'),
                          dict(OHOS_PIP_DIAGNOSTICS='true', GITHUB_EVENT_NAME='push'),
                          dict(OHOS_PIP_DIAGNOSTICS='true', GITHUB_REF='refs/heads/main'),
                          dict(OHOS_PIP_DIAGNOSTICS='true', GITHUB_REPOSITORY='other/repo')):
            with self.subTest(overrides=overrides):
                run = subprocess.run([BASH, '-c', script], env={**base, **overrides},
                                     capture_output=True, text=True, timeout=15)
                self.assertNotEqual(run.returncode, 0)


if __name__ == '__main__':
    unittest.main()
