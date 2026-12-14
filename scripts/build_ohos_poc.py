"""Build an isolated Flutter OHOS smoke-test app, leaving the product untouched."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

from ohos_native import build_ohos_core, find_ndk, verify_library

ROOT = Path(__file__).resolve().parents[1]
POC = ROOT / 'scripts/ohos/poc'
BUNDLE = 'com.ronglexie.guoapp_poc'
CORE = 'libs/arm64-v8a/libduanju_core.so'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--offline', action='store_true', help='Use cached Dart packages')
    args = parser.parse_args()
    flutter = shutil.which('flutter')
    if not flutter:
        parser.error('Add Flutter OHOS to PATH')
    version = re.search(r'^version: ([0-9.]+)[+]([0-9]+)',
                        (ROOT / 'pubspec.yaml').read_text(encoding='utf-8'), re.M)
    if not version:
        parser.error('Expected a version with a numeric build number')
    name, code = version.groups()
    build_ohos_core(ROOT)
    project = Path(tempfile.mkdtemp(prefix='guoapp_poc_'))
    print('Stage project:', project, flush=True)

    def run(*cmd):
        subprocess.run([flutter, *cmd], check=True, cwd=project)

    run('create', '--no-pub', '--platforms=ohos', '--project-name', 'guoapp_poc',
        '--org', 'com.ronglexie', '.')
    manifest = (POC / 'pubspec.yaml').read_text(encoding='utf-8')
    (project / 'pubspec.yaml').write_text(manifest + f'\nversion: {name}+{code}\n', encoding='utf-8')
    for file in ['pubspec.lock', 'lib/main.dart', 'analysis_options.yaml']:
        shutil.copyfile(POC / file, project / file)
    ohos = project / 'ohos'
    # The smoke app has no on-device Hypium tests or external OHPM packages.
    package = ohos / 'oh-package.json5'
    metadata = json.loads(package.read_text(encoding='utf-8'))
    metadata.pop('devDependencies', None)
    package.write_text(json.dumps(metadata, indent=2), encoding='utf-8')
    app = ohos / 'AppScope/app.json5'
    config = json.loads(app.read_text(encoding='utf-8'))
    config['app'].update(versionName=name, versionCode=int(code), bundleName=BUNDLE)
    app.write_text(json.dumps(config, indent=2), encoding='utf-8')
    shutil.copyfile(POC / 'EntryAbility.ets', ohos / 'entry/src/main/ets/entryability/EntryAbility.ets')
    target = ohos / 'entry' / CORE
    target.parent.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(ROOT / 'ohos/entry' / CORE, target)
    run('pub', 'get', '--enforce-lockfile', *(['--offline'] if args.offline else []))
    run('build', 'hap', '--debug', '--no-codesign', '--no-pub', '--target-platform', 'ohos-arm64')
    hap = ohos / 'entry/build/default/outputs/default/entry-default-unsigned.hap'
    with zipfile.ZipFile(hap) as z:
        app = json.loads(z.read('module.json'))['app']
        if (app['bundleName'], app['versionName'], app['versionCode']) != (BUNDLE, name, int(code)):
            raise SystemExit(f'Unexpected HAP metadata: {app}')
        if 'libs/arm64-v8a/libflutter.so' not in z.namelist() or z.testzip() is not None:
            raise SystemExit('Missing ARM64 Flutter engine or invalid HAP')
        # Hvigor can strip the library. Verify the packaged ELF itself.
        packaged = project / 'packaged.so'
        packaged.write_bytes(z.read(CORE))
        verify_library(find_ndk() / 'llvm/bin', packaged)
    output = ROOT / 'build/ohos/guoapp-poc-unsigned.hap'
    output.parent.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(hap, output)
    print(output)


if __name__ == '__main__':
    main()
