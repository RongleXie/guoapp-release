import json
import tempfile
import unittest
import unittest.mock
from pathlib import Path

import build_ohos


PINNED_OLD = '''      this.w = width;
      this.h = height;
      this.textureRegistry.setTextureBufferSize(this.id, width, height);'''


PINNED_NEW = '''      if (!force && this.w !== width) {
        this.textureRegistry.notifyTextureResizing(this.id, width, height);
      }

      this.w = width;
      this.h = height;
      this.textureRegistry.setTextureBufferSize(this.id, width, height);'''


def write_package(project: Path, source: str) -> Path:
    dart_tool = project / '.dart_tool'
    dart_tool.mkdir(parents=True)
    package_root = project / 'packages' / 'media_kit_video'
    target_dir = package_root / 'ohos/src/main/ets/com/alexmercerind/media_kit_video'
    target_dir.mkdir(parents=True)
    target = target_dir / 'VideoOutput.ets'
    target.write_text(source, encoding='utf-8')
    (dart_tool / 'package_config.json').write_text(json.dumps({
        'packages': [
            {'name': 'media_kit_video', 'rootUri': package_root.as_uri()},
        ],
    }), encoding='utf-8')
    return target


class ApplyMediaKitPatchTest(unittest.TestCase):
    def test_applies_resize_handshake_before_buffer_size(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            target = write_package(project, 'export class VideoOutput {\n'
                '  setSurfaceSize(width: number, height: number, force: boolean = false): void {\n'
                '    try {\n'
                + PINNED_OLD + '\n'
                '    } catch (e) {\n'
                '    }\n'
                '  }\n'
                '}\n')
            returned = build_ohos.apply_media_kit_patch(project)
            self.assertEqual(returned, target)
            text = target.read_text(encoding='utf-8')
            self.assertIn(PINNED_NEW, text)
            self.assertLess(text.index('this.w !== width'),
                            text.index('notifyTextureResizing'))
            self.assertLess(text.index('notifyTextureResizing'),
                            text.index('setTextureBufferSize'))

    def test_idempotent_when_handshake_already_present(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            target = write_package(project, PINNED_NEW + '\n')
            self.assertEqual(build_ohos.apply_media_kit_patch(project), target)
            self.assertEqual(target.read_text(encoding='utf-8'), PINNED_NEW + '\n')

    def test_rejects_unexpected_pinned_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            write_package(project, 'unexpected source')
            with self.assertRaises(SystemExit) as ctx:
                build_ohos.apply_media_kit_patch(project)
            self.assertIn('does not match pinned patch', str(ctx.exception))

    def test_requires_patch_manifest_to_mention_handshake(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            write_package(project, PINNED_OLD + '\n')
            real_read_text = Path.read_text
            def fake_read_text(self, *args, **kwargs):
                if self.name.endswith('.patch') and self.parent.name == 'ohos_patches':
                    return 'unrelated pinned diff'
                return real_read_text(self, *args, **kwargs)
            with unittest.mock.patch.object(Path, 'read_text', fake_read_text):
                with self.assertRaises(SystemExit) as ctx:
                    build_ohos.apply_media_kit_patch(project)
            self.assertIn('missing resize handshake', str(ctx.exception))


if __name__ == '__main__':
    unittest.main()
