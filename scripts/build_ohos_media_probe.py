"""Build the isolated AVPlayer Texture / MPV comparison app and its local clip."""
import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path

import yaml
from build_ohos import (
    APP,
    ARM64,
    CORE,
    ROOT,
    add_stage_option,
    build_stage,
    check_plugins,
    configure,
    flutter,
    package_hap,
    stage_app,
)
from ohos_native import build_ohos_core

PROBE = ROOT / 'scripts/ohos/media_probe'
BUNDLE = 'com.ronglexie.guoapp_media_probe'
CLIP = 'assets/probe.mp4'
INDEX = """import { common } from '@kit.AbilityKit';
import { FlutterPage } from '@ohos/flutter_ohos';

const storage = LocalStorage.getShared();
@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext;
  @LocalStorageLink('viewId') viewId: string = '';

  build() {
    Column() {
      FlutterPage({ viewId: this.viewId })
    }
  }

  onBackPress(): boolean {
    this.context.eventHub.emit('EVENT_BACK_PRESS');
    return true;
  }
}
"""


def generate_clip(target):
    subprocess.run([
        'ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-n',
        '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=24',
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000',
        '-t', '12', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-g', '24',
        '-af', 'volume=0.15', '-c:a', 'aac', '-movflags', '+faststart', target,
    ], check=True)


def stage_probe(project):
    stage_app(project)
    shutil.copyfile(PROBE / 'main.dart', project / 'lib/main.dart')
    shutil.copyfile(PROBE / 'probe_test.dart', project / 'test/probe_test.dart')
    main = project / 'ohos/entry/src/main'
    ability = main / 'ets/entryability'
    shutil.copyfile(PROBE / 'EntryAbility.ets', ability / 'EntryAbility.ets')
    (main / 'ets/pages/Index.ets').write_text(INDEX, 'utf-8')
    for filename in ['VideoWindow.ets', 'MediaControls.ets']:
        (ability / filename).unlink()
    module = main / 'module.json5'
    config = json.loads(module.read_text('utf-8'))
    config['module']['abilities'][0].pop('backgroundModes', None)
    config['module']['requestPermissions'] = [
        p for p in config['module']['requestPermissions']
        if p['name'] != 'ohos.permission.KEEP_BACKGROUND_RUNNING'
    ]
    module.write_text(json.dumps(config, indent=2), 'utf-8')
    for base in [main, project / 'ohos/AppScope']:
        labels = base / 'resources/base/element/string.json'
        data = json.loads(labels.read_text('utf-8'))
        for item in data['string']:
            if item['name'] in ('app_name', 'EntryAbility_label'):
                item['value'] = '媒体播放对照'
        labels.write_text(json.dumps(data, ensure_ascii=False, indent=2), 'utf-8')
    manifest = project / 'pubspec.yaml'
    pubspec = yaml.safe_load(manifest.read_text('utf-8'))
    pubspec['flutter']['assets'] = [CLIP]
    manifest.write_text(yaml.safe_dump(pubspec, allow_unicode=True, sort_keys=False), 'utf-8')
    generate_clip(project / CLIP)


def verify_probe(hap, clip):
    with zipfile.ZipFile(hap) as archive:
        module = json.loads(archive.read('module.json'))['module']
        if any(p['name'] == 'ohos.permission.KEEP_BACKGROUND_RUNNING'
               for p in module.get('requestPermissions', [])) or any(
                'audioPlayback' in a.get('backgroundModes', []) for a in module['abilities']):
            raise SystemExit('Unexpected background playback in media probe')
        if ARM64 + 'libmpv.so' not in archive.namelist():
            raise SystemExit('Missing ARM64 libmpv.so')
        data = archive.read('resources/rawfile/flutter_assets/' + CLIP)
        if not data or data != clip.read_bytes():
            raise SystemExit('Unexpected media probe asset')
        bytecode = b''.join(archive.read(p) for p in archive.namelist() if p.endswith('.abc'))
        for marker in [b'guoapp/media_probe', b'MediaKitVideoPlugin', b'MediaKitLibsOhosPlugin']:
            if marker not in bytecode:
                raise SystemExit(f'Missing media probe registration: {marker}')
        for marker in [b'guoapp/ohos/documents', b'guoapp/ohos/pip', b'duanju/media']:
            if marker in bytecode:
                raise SystemExit(f'Unexpected product channel: {marker}')
        print('Probe clip SHA-256:', hashlib.sha256(data).hexdigest())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--offline', action='store_true', help='Use cached Dart packages')
    parser.add_argument('--check', action='store_true', help='Analyze and test the comparison app')
    add_stage_option(parser)
    args = parser.parse_args()
    if not shutil.which('ffmpeg'):
        parser.error('Add ffmpeg with libx264 and AAC to PATH')
    if not (ROOT / 'ohos/entry' / CORE).is_file():
        build_ohos_core(ROOT)
    with build_stage(keep=args.keep_stage) as project:
        build_probe(project, args, parser)


def build_probe(project, args, parser):
    identity = configure(project, APP, BUNDLE)
    stage_probe(project)
    flutter(project, 'pub', 'get', '--enforce-lockfile', *(['--offline'] if args.offline else []))
    check_plugins(project)
    if args.check:
        dart = shutil.which('dart')
        if not dart:
            parser.error('Add Flutter OHOS Dart to PATH')
        subprocess.run([dart, 'analyze', 'lib/main.dart', 'test/probe_test.dart'], cwd=project, check=True)
        flutter(project, 'test', '--no-pub', 'test/probe_test.dart')
    output = ROOT / 'build/ohos/guoapp-media-probe-unsigned.hap'
    output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        candidate = Path(temp) / output.name
        package_hap(project, identity, candidate, product=False, mode='debug')
        verify_probe(candidate, project / CLIP)
        candidate.replace(output)
    print(output)


if __name__ == '__main__':
    main()
