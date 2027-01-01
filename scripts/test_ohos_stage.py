"""Exercise Stage ownership and cleanup without running Flutter or touching the SDK."""
import contextlib
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import build_ohos as build
import build_ohos_media_probe as probe
import build_ohos_poc as poc


class StageLifecycleTest(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        stack.enter_context(patch.object(tempfile, 'gettempdir', return_value=str(self.root)))
        stack.enter_context(patch.dict(os.environ, PUB_CACHE=str(self.root / 'Pub')))
        stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.errors = stack.enter_context(contextlib.redirect_stderr(io.StringIO()))

    def test_device_controls_arkts_is_included_in_generated_stage(self):
        source = self.root / 'app'
        target = self.root / 'stage/entry/src/main/ets/entryability'
        source.mkdir()
        target.mkdir(parents=True)
        names = ['EntryAbility.ets', 'DeviceControls.ets', 'SystemVolumePanel.ets', 'MediaControls.ets', 'VideoWindow.ets']
        for name in names:
            (source / name).write_text(name, encoding='utf-8')
        build.copy_app_ets(source, target)
        self.assertEqual({path.name for path in target.iterdir()}, set(names))

    def test_device_controls_contains_platform_parity_channels(self):
        source = (build.APP / 'DeviceControls.ets').read_text(encoding='utf-8')
        for method in ['battery', 'deviceMemory', 'lowMemoryDevice', 'systemProxy']:
            with self.subTest(method=method):
                self.assertIn("case '%s'" % method, source)
        for module in ['@ohos.batteryInfo', '@ohos.hidebug', '@ohos.net.connection']:
            with self.subTest(module=module):
                self.assertIn(module, source)
        self.assertIn('result.success(null)', source)

    def test_default_network_snapshot_uses_sdk_and_matching_permission(self):
        source = (build.APP / 'DeviceControls.ets').read_text(encoding='utf-8')
        self.assertIn('networkId: number', source)
        self.assertIn('networkId: networkId', source)
        self.assertEqual(source.count('connection.getDefaultNetSync().netId'), 2)
        self.assertIn('Number.isInteger(networkId)', source)
        self.assertIn('throw new Error', source)
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory)
            stage = project / 'ohos'
            (stage / 'AppScope').mkdir(parents=True)
            (stage / 'entry/src/main/ets/pages').mkdir(parents=True)
            (stage / 'AppScope/app.json5').write_text('{"app":{}}', encoding='utf-8')
            (stage / 'build-profile.json5').write_text(
                '{"app":{"products":[{}]}}', encoding='utf-8')
            (stage / 'entry/src/main/module.json5').write_text(
                '{"module":{"abilities":[{}]}}', encoding='utf-8')
            (stage / 'oh-package.json5').write_text('{}', encoding='utf-8')
            with patch.object(shutil, 'copyfile'), patch.object(build, 'copy_app_ets'), \
                    patch.object(build, 'flutter'):
                build.configure(project, build.APP, 'com.example.guoapp')
                build.configure(project, build.APP, 'com.example.guoapp')
            config = build.read_json5(stage / 'entry/src/main/module.json5')
            permissions = [item['name'] for item in config['module']['requestPermissions']]
            self.assertEqual(permissions.count('ohos.permission.GET_NETWORK_INFO'), 1)

    def test_system_volume_panel_is_mounted_before_first_write(self):
        source = (build.APP / 'SystemVolumePanel.ets').read_text(encoding='utf-8')
        self.assertIn('@State private level: number = -1', source)
        self.assertIn('AVVolumePanel({ volumeLevel: this.level })', source)
        self.assertIn('AVVolumePanel()', source)
        self.assertIn('if (this.level >= 0)', source)
        self.assertIn('.width(0)', source)
        self.assertIn('.height(0)', source)

    @unittest.skipUnless(shutil.which('node') is not None, 'Node unavailable for the PiP controller simulation')
    def test_pip_controller_lifecycle(self):
        script = build.ROOT / 'scripts/ohos/test_video_window.mjs'
        run = subprocess.run(['node', str(script)], capture_output=True, encoding='utf-8', timeout=20)
        if run.returncode == 77:
            self.skipTest('Node lacks stripTypeScriptTypes')
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_pip_prefers_immediate_start_with_background_fallback(self):
        source = (build.APP / 'VideoWindow.ets').read_text(encoding='utf-8')
        self.assertIn('controller.setAutoStartEnabled(false)', source)
        self.assertIn('this.context.moveAbilityToBackground()', source)
        self.assertIn('backgroundRequested', source)
        self.assertIn('await controller.startPiP()', source)
        self.assertIn('PiP immediate start unavailable', source)
        self.assertIn('surface temporarily detached', source)
        self.assertIn('VideoWindow.surface?.getXComponentSurfaceId()', source)
        self.assertIn('await this.release()', source)
        self.assertIn('this.release();', source)
        self.assertIn("throw new Error((fallbackError as Error).message", source)
        self.assertNotIn('setTimeout(() =>', source)
        self.assertLess(
            source.index('await controller.startPiP()'),
            source.index('this.context.moveAbilityToBackground()'),
        )

    def test_pip_foreground_and_background_reach_the_window_and_flutter(self):
        source = (build.APP / 'EntryAbility.ets').read_text(encoding='utf-8')
        for event in ('foreground', 'background'):
            name = 'on' + event.capitalize()
            body = source.split(f'{name}(): void {{', 1)[1].split('}', 1)[0]
            self.assertIn(f'this.pip?.{event}()', body)
            self.assertIn(f'super.{name}()', body)

    def test_pip_background_does_not_pause_harmonyos_session(self):
        player = build.ROOT / 'lib/ui/player'
        source = (player / 'playback_page.dart').read_text(encoding='utf-8')
        callback = source.split('void _pipChanged()', 1)[1].split('void _closeRoutesAbove()', 1)[0]
        self.assertIn(
            '_session.setForeground(playerVisible(WidgetsBinding.instance.lifecycleState));',
            ''.join(callback.split()).replace(',)', ')'),
        )
        for page in ('landscape_player_page.dart', 'portrait_player_page.dart'):
            with self.subTest(page=page):
                self.assertIn('_session.setForeground(playerVisible(state))', (player / page).read_text(encoding='utf-8'))

    def test_pip_restore_keeps_playback_visible_during_leaving_transition(self):
        source = (build.ROOT / 'lib/ui/player/mini_player.dart').read_text(encoding='utf-8')
        self.assertIn('PictureInPicture.instance.keepsPlaybackVisible', source)
        pip = (build.ROOT / 'lib/picture_in_picture.dart').read_text(encoding='utf-8')
        policy = pip.split('bool get keepsPlaybackVisible', 1)[1].split(';', 1)[0]
        for flag in ('_ohos', '_pending', '_active', '_leaving'):
            self.assertIn(flag, policy)

    def test_surface_switch_queue_keeps_latest_target(self):
        source = (build.ROOT / 'lib/ohos_video_surface.dart').read_text(encoding='utf-8')
        self.assertIn('_SurfaceRequest? _queued;', source)
        self.assertIn('previous?.complete();', source)
        self.assertIn('request.revision != _revision', source)

    def test_pip_status_rebinds_after_surface_reload(self):
        source = (build.ROOT / 'lib/picture_in_picture.dart').read_text(encoding='utf-8')
        self.assertIn("await _ohosStarted(status?['surface'])", source)
        self.assertRegex(source, r'surface != _surfaceId[^{}]+\{\s*await _switchSurface\(surface\);')

    def test_device_memory_uses_one_total_memory_source(self):
        source = (build.APP / 'DeviceControls.ets').read_text(encoding='utf-8')
        self.assertEqual(source.count('hidebug.getSystemMemInfo()'), 1)
        self.assertIn('Number(memory.totalMem) * 1024', source)
        self.assertIn('total > 0 && total <= 3 * 1024 * 1024 * 1024', source)

    def test_default_removes_only_its_own_stage(self):
        existing = self.root / 'guoapp_existing'
        existing.mkdir()
        output = self.root / 'package.hap'
        with build.build_stage() as project:
            self.assertEqual(project.parent, self.root)
            asset = project / 'ohos/entry/build'
            asset.mkdir(parents=True)
            (asset / 'file').touch()
            output.write_bytes(b'package')
        self.assertFalse(project.exists())
        self.assertTrue(existing.is_dir())
        self.assertEqual(output.read_bytes(), b'package')

    def test_failure_obeys_keep_flag_and_preserves_original_exception(self):
        for keep in [False, True]:
            with self.subTest(keep=keep), self.assertRaisesRegex(SystemExit, 'build error'):
                with build.build_stage(keep=keep) as project:
                    (project / 'marker').touch()
                    raise SystemExit('build error')
            self.assertEqual((project / 'marker').is_file(), keep)

    def test_replaced_stage_is_left_alone_even_on_failure(self):
        with self.assertRaisesRegex(RuntimeError, 'original'):
            with build.build_stage() as project:
                project.rename(self.root / 'old')
                project.mkdir()
                (project / 'unrelated').touch()
                raise RuntimeError('original')
        self.assertTrue((project / 'unrelated').exists())
        self.assertIn('Stage directory was replaced', self.errors.getvalue())

    def test_shared_cache_link_and_long_path(self):
        cache = self.root / 'Pub'
        cache.mkdir()
        marker = cache / 'marker'
        marker.touch()
        with build.build_stage() as project:
            link = project / 'oh_modules'
            if os.name == 'nt':
                import _winapi
                _winapi.CreateJunction(str(cache), str(link))
                project = Path(build._windows_stage_path(project))
            else:
                link.symlink_to(cache, target_is_directory=True)
            nested = project / ('a' * 150) / ('b' * 150)
            nested.mkdir(parents=True)
            (nested / 'payload').touch()
        self.assertTrue(marker.exists())
        self.assertFalse(project.exists(), self.errors.getvalue())

    def test_all_build_entry_points_keep_only_when_requested(self):
        for module, callback in [(build, 'build_app'), (probe, 'build_probe'), (poc, 'build_poc')]:
            for flags in [[], ['--keep-stage']]:
                with self.subTest(module=module.__name__, flags=flags), contextlib.ExitStack() as stack:
                    stack.enter_context(patch.object(sys, 'argv', [module.__name__, *flags]))
                    stack.enter_context(patch.object(build, 'prepare_bundled_modules'))
                    stack.enter_context(patch.object(module, 'build_ohos_core'))
                    stack.enter_context(patch.object(build.shutil, 'which', return_value='tool'))
                    run = stack.enter_context(patch.object(module, callback))
                    module.main()
                    run.assert_called_once()
                    project = run.call_args.args[0]
                    self.assertEqual(project.is_dir(), bool(flags))
                    if module is poc:
                        self.assertTrue(project.name.startswith('guoapp_poc_'))


if __name__ == '__main__':
    unittest.main()
