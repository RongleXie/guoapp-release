"""Check isolation of the media comparison HAP without Flutter or a device."""
import io
import json
import unittest
import zipfile
from unittest.mock import Mock

import build_ohos_media_probe as probe


class MediaProbeTest(unittest.TestCase):
    def verify(self, *, permission='', mode='', channel='', clip=b'video', mpv=True):
        module = {
            'abilities': [{'backgroundModes': [mode] if mode else []}],
            'requestPermissions': [{'name': permission}] if permission else [],
        }
        package = io.BytesIO()
        with zipfile.ZipFile(package, 'w') as archive:
            archive.writestr('module.json', json.dumps({'module': module}))
            archive.writestr('resources/rawfile/flutter_assets/assets/probe.mp4', clip)
            archive.writestr('ets/modules.abc', 'guoapp/media_probe MediaKitVideoPlugin '
                             'MediaKitLibsOhosPlugin ' + channel)
            if mpv:
                archive.writestr('libs/arm64-v8a/libmpv.so', b'mpv')
        sample = Mock()
        sample.read_bytes.return_value = b'video'
        probe.verify_probe(package, sample)

    def test_isolated_clip(self):
        self.verify()

    def test_rejects_background_access(self):
        with self.assertRaisesRegex(SystemExit, 'background playback'):
            self.verify(permission='ohos.permission.KEEP_BACKGROUND_RUNNING')
        with self.assertRaisesRegex(SystemExit, 'background playback'):
            self.verify(mode='audioPlayback')

    def test_rejects_product_channels(self):
        for name in ['guoapp/ohos/documents', 'guoapp/ohos/pip', 'duanju/media']:
            with self.subTest(channel=name), self.assertRaisesRegex(SystemExit, 'product channel'):
                self.verify(channel=name)

    def test_rejects_changed_clip_or_missing_player(self):
        with self.assertRaisesRegex(SystemExit, 'probe asset'):
            self.verify(clip=b'other')
        with self.assertRaisesRegex(SystemExit, 'libmpv'):
            self.verify(mpv=False)


if __name__ == '__main__':
    unittest.main()
