"""Build an isolated Flutter OHOS smoke-test app, leaving the product untouched."""
import argparse
import json
import re
import shutil
import subprocess
from pathlib import Path

from build_ohos import CORE, add_stage_option, build_stage, package_hap
from ohos_native import build_ohos_core

ROOT = Path(__file__).resolve().parents[1]
POC = ROOT / 'scripts/ohos/poc'
BUNDLE = 'com.ronglexie.guoapp_poc'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--offline', action='store_true', help='Use cached Dart packages')
    add_stage_option(parser)
    args = parser.parse_args()
    flutter = shutil.which('flutter')
    if not flutter:
        parser.error('Add Flutter OHOS to PATH')
    version = re.search(r'^version: ([0-9.]+)[+]([0-9]+)',
                        (ROOT / 'pubspec.yaml').read_text(encoding='utf-8'), re.MULTILINE)
    if not version:
        parser.error('Expected a version with a numeric build number')
    name, code = version.groups()
    build_ohos_core(ROOT)
    with build_stage(keep=args.keep_stage, poc=True) as project:
        build_poc(project, args, flutter, name, code)


def build_poc(project, args, flutter, name, code):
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
    output = ROOT / 'build/ohos/guoapp-poc-unsigned.hap'
    package_hap(project, (BUNDLE, name, int(code)), output, product=False, mode='debug')


if __name__ == '__main__':
    main()
