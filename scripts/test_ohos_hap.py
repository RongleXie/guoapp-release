"""Run with python -B scripts/test_ohos_hap.py. No SDK or device required."""
import contextlib
import io
import json
import os
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import build_ohos as build

HEADER = 'Class: ELF64\nMachine: AArch64\nType: DYN (Shared object file)\n'
IDENTITY = ('com.example.test', '1.0', 1)


@unittest.skipUnless(os.name == 'nt', 'Windows drive selection')
class StageDirectoryTest(unittest.TestCase):
    def choose(self, temp, pub='', *, writable=True):
        env = {'LOCALAPPDATA': 'C:/User/Local', 'PUB_CACHE': pub}
        with patch.dict(os.environ, env), patch.object(build, 'ROOT', Path('F:/repo')), \
                patch.object(tempfile, 'gettempdir', return_value=temp), \
                patch.object(Path, 'resolve', lambda path: path), patch.object(Path, 'mkdir'), \
                patch.object(tempfile, 'mkdtemp', return_value='unused') as create:
            if not writable:
                create.side_effect = PermissionError
            build.create_stage()
            create.assert_called_once()
            return create.call_args.kwargs['dir']

    def test_same_drive_keeps_default_temp(self):
        self.assertEqual(self.choose('c:/tmp'), Path('C:/tmp'))

    def test_default_cache_uses_local_temp_across_drives(self):
        self.assertEqual(self.choose('F:/tmp'), Path('C:/User/Local/Temp'))

    def test_explicit_cache_overrides_default_and_avoids_repo(self):
        for temp in ['C:/tmp', 'F:/repo', 'F:/repo/.tmp']:
            with self.subTest(temp=temp):
                self.assertEqual(self.choose(temp, 'F:/Data/Pub'), Path('F:/Data/guoapp-temp'))

    def test_unwritable_or_unsafe_paths_report_remedy(self):
        with self.assertRaisesRegex(SystemExit, 'TEMP and TMP'):
            self.choose('F:/tmp', writable=False)
        with self.assertRaisesRegex(SystemExit, 'TEMP and TMP'):
            self.choose('F:/repo', 'F:/repo/Cache')
        with self.assertRaisesRegex(SystemExit, 'PUB_CACHE'):
            self.choose('F:/tmp', 'relative/path')


def elf(*needed, symbols=(), soname=''):
    text = HEADER + ''.join(f'(NEEDED) Shared library: [{dep}]\n' for dep in needed)
    if soname:
        text += f'(SONAME) Library soname: [{soname}]\n'
    return text + ''.join(f'FUNC GLOBAL DEFAULT 1 {symbol}\n' for symbol in symbols)


class PackageTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.system = self.root / 'sysroot/usr/lib' / build.TRIPLE
        self.system.mkdir(parents=True)
        for name in ['libc.so', 'libc++_shared.so']:
            (self.system / name).touch()
        self.libraries = {
            'libflutter.so': elf('libc.so'),
            'libduanju_core.so': elf('libc.so', symbols=['DuanjuRequest', 'DuanjuFree']),
            'libffmpegkit_napi.so': elf('libffmpegkit.so.5'),
            'libffmpegkit.so.5': elf('libavcodec.so.60', soname='libffmpegkit.so.5'),
            'libavcodec.so.60': elf('libc++_shared.so'),
            'libc++_shared.so': elf('libc.so'),
        }

    def verify(self, *, product=False, bytecode=b'', check_stage=False):
        # Store the expected readelf text in each fixture to exercise the actual
        # ZIP member selection, extraction and parsing without a toolchain.
        def readelf(args, *, text):
            return args[-1].read_text('utf-8')

        manifest = {
            'app': dict(zip(['bundleName', 'versionName', 'versionCode'], IDENTITY)),
            'module': {
                'requestPermissions': [{'name': 'ohos.permission.' + name}
                                       for name in ['INTERNET', 'KEEP_BACKGROUND_RUNNING', 'GET_NETWORK_INFO']],
                'abilities': [{'name': 'EntryAbility', 'backgroundModes': ['audioPlayback']}],
            },
        }
        hap = self.root / 'test.hap'
        with zipfile.ZipFile(hap, 'w') as archive:
            archive.writestr('module.json', json.dumps(manifest))
            archive.writestr('ets/modules.abc', bytecode)
            for name, content in self.libraries.items():
                archive.writestr(build.ARM64 + name, content)
            archive.writestr('libs/x86_64/libavcodec.so.60', elf())
        with patch.object(build, 'find_ndk', return_value=self.root), \
                patch.object(build.subprocess, 'check_output', side_effect=readelf) as inspect, \
                contextlib.redirect_stdout(io.StringIO()):
            dependencies = build.verify_hap(self.root, hap, IDENTITY, product=product, check_stage=check_stage)
            self.assertEqual(inspect.call_count, len(self.libraries))
            return dependencies

    def test_versioned_alias_and_no_project_overwrite(self):
        self.libraries['libffmpegkit.so.5.6.0'] = self.libraries['libffmpegkit.so.5']
        previous = self.root / 'packaged.so'
        previous.write_bytes(b'keep')
        dependencies = self.verify()
        self.assertEqual(set(dependencies), set(self.libraries))
        self.assertEqual(dependencies['libduanju_core.so'], ['libc.so'])
        self.assertEqual(dependencies['libffmpegkit.so.5.6.0'], ['libavcodec.so.60'])
        self.assertEqual(previous.read_bytes(), b'keep')

    def test_transitive_dependency_in_another_abi_does_not_count(self):
        del self.libraries['libavcodec.so.60']
        with self.assertRaisesRegex(SystemExit, 'libffmpegkit.so.5 dependency: libavcodec.so.60'):
            self.verify()

    def test_shared_cpp_runtime_must_be_bundled(self):
        del self.libraries['libc++_shared.so']
        with self.assertRaisesRegex(SystemExit, r'dependency: libc\+\+_shared.so'):
            self.verify()

    def test_abi_checked_even_for_unreferenced_libraries(self):
        for value, wrong in [('ELF64', 'ELF32'), ('AArch64', 'ARM'), ('DYN', 'EXEC')]:
            with self.subTest(wrong=wrong), self.assertRaisesRegex(SystemExit, 'libextra.so'):
                self.libraries['libextra.so'] = HEADER.replace(value, wrong)
                self.verify()

    def test_invalid_member_names(self):
        for name in ['../lib.so', r'..\lib.so', 'C:lib.so', 'sub/lib.so']:
            with self.subTest(name=name), self.assertRaisesRegex(SystemExit, 'Invalid ARM64'):
                self.libraries[name] = elf()
                self.verify()
            del self.libraries[name]

    def test_dependency_must_be_an_exact_name(self):
        for name in ['../aarch64-linux-ohos/libc.so', 'LIBC.SO', str(self.system / 'libc.so')]:
            with self.subTest(name=name), self.assertRaisesRegex(SystemExit, 'libflutter.so dependency'):
                self.libraries['libflutter.so'] = elf(name)
                self.verify()

    def test_go_dependencies_and_exports(self):
        self.libraries['libduanju_core.so'] = elf('libunknown.so', symbols=['DuanjuRequest', 'DuanjuFree'])
        with self.assertRaisesRegex(SystemExit, 'libduanju_core.so dependency'):
            self.verify()
        self.libraries['libduanju_core.so'] = elf(symbols=['DuanjuRequest'])
        with self.assertRaisesRegex(SystemExit, 'DuanjuFree'):
            self.verify()

    def test_product_mpv_checks(self):
        self.libraries['libmpv.so'] = elf(soname='other.so')
        with self.assertRaisesRegex(SystemExit, 'SONAME'):
            self.verify(product=True)
        self.libraries['libmpv.so'] = elf(soname='libmpv.so')
        with self.assertRaisesRegex(SystemExit, 'mpv_create'):
            self.verify(product=True)

    def test_product_registration_and_standalone_verification(self):
        self.libraries['libmpv.so'] = elf(soname='libmpv.so', symbols=[
            'mpv_create', 'mpv_initialize', 'mpv_command', 'mpv_wait_event', 'mpv_terminate_destroy',
        ])
        plugins = ['FFmpegKitFlutterPlugin', 'MediaKitLibsOhosPlugin', 'MediaKitVideoPlugin',
                   'UrlLauncherPlugin', 'WakelockPlugin', 'PackageInfoPlugin',
                   'PathProviderPlugin', 'SharedPreferencesPlugin']
        channels = ['guoapp/ohos/documents', 'duanju/media',
                    'guoapp/ohos/pip', 'duanju/device']
        bytecode = '\0'.join(plugins + channels).encode()
        # The device gate verifies a HAP snapshot without a Stage project.
        self.verify(product=True, bytecode=bytecode)
        registrant = self.root / 'ohos/entry/src/main/ets/plugins/GeneratedPluginRegistrant.ets'
        registrant.parent.mkdir(parents=True)
        source = '\n'.join(f'plugins.add(new {name}());' for name in plugins)
        registrant.write_text(source, encoding='utf-8')
        self.verify(product=True, bytecode=bytecode, check_stage=True)
        for name in [plugins[-1], channels[-1]]:
            with self.subTest(name=name), self.assertRaisesRegex(SystemExit, name):
                self.verify(product=True, bytecode=bytecode.replace(name.encode(), b''), check_stage=True)
        registrant.write_text(source.replace(plugins[0], 'OtherPlugin'), encoding='utf-8')
        with self.assertRaisesRegex(SystemExit, plugins[0]):
            self.verify(product=True, bytecode=bytecode, check_stage=True)


if __name__ == '__main__':
    unittest.main()
