"""Inventory a local Release HAP. Only the Go core carries the checked Git revision."""
import argparse
import gzip
import hashlib
import json
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path

import yaml
from build_ohos import ARM64, CORE, ROOT, verify_hap
from ohos_device import BUNDLE, sha256
from ohos_diagnostics import hap_pip_diagnostics

HAP = 'guoapp-release-unsigned.hap'
ASSETS = 'resources/rawfile/flutter_assets/'


def clean_revision(source):
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=source, encoding='utf-8').strip()

    if Path(git('rev-parse', '--show-toplevel')).resolve() != source:
        raise SystemExit('--source must be the Git worktree root')
    if git('status', '--porcelain', '--untracked-files=all'):
        raise SystemExit('Release inventory requires a clean source checkout')
    return git('rev-parse', '--verify', 'HEAD')


def go_dependencies(core, revision):
    lines = subprocess.check_output(['go', 'version', '-m', core], encoding='utf-8').splitlines()
    settings = [line[7:] for line in lines if line.startswith('\tbuild\t')]
    for key, value in {'GOARCH': 'arm64', '-tags': 'netgo,openharmony_compat',
                       'vcs.revision': revision, 'vcs.modified': 'false'}.items():
        if [item for item in settings if item.startswith(key + '=')] != [f'{key}={value}']:
            raise SystemExit(f'Unexpected Go build metadata for {key}')
    return [line.split('\t')[2:] for line in lines if line.startswith('\tdep\t')]


def write_inventory(source, candidate, revision, *, allow_pip_diagnostics=False):
    version = yaml.safe_load((source / 'pubspec.yaml').read_text('utf-8'))['version']
    name, code = version.split('+')
    identity = BUNDLE, name, int(code)
    hap = candidate / HAP
    shutil.copyfile(source / 'build/ohos' / HAP, hap)
    diagnostics = hap_pip_diagnostics(hap)
    if diagnostics and not allow_pip_diagnostics:
        raise SystemExit('PiP diagnostic packages require --allow-pip-diagnostics for a preview')
    dependencies = verify_hap(source, hap, identity, mode='release')
    libraries = {}
    with zipfile.ZipFile(hap) as archive:
        app = json.loads(archive.read('module.json'))['app']
        for filename, needed in sorted(dependencies.items()):
            path = ARM64 + filename
            data = archive.read(path)
            libraries[path] = {'sha256': hashlib.sha256(data).hexdigest(),
                               'bytes': len(data), 'needed': needed}
        core = candidate.parent / 'libduanju_core.so'
        core.write_bytes(archive.read(CORE))
        modules = go_dependencies(core, revision)
        (candidate / 'Flutter-NOTICES.txt').write_bytes(gzip.decompress(archive.read(ASSETS + 'NOTICES.Z')))
        (candidate / 'Emoji-LICENSE.txt').write_bytes(archive.read(ASSETS + 'assets/danmaku_emoji/LICENSE'))
    for path in [source / 'LICENSE', source / 'scripts/ohos/GO-LICENSE']:
        shutil.copyfile(path, candidate / path.name)
    report = {
        'gitCommit': revision, 'goVcsModified': False, 'revisionScope': CORE,
        'identity': identity, 'mode': app['buildMode'], 'signatureVerified': False,
        'sdk': app['compileSdkVersion'], 'hap': hap.name, 'sha256': sha256(hap),
        'goDependencies': modules, 'arm64Libraries': libraries,
        'pubspecLockSha256': sha256(source / 'scripts/ohos/app/pubspec.lock'),
        'diagnostics': {'ohosPipRestoreMarker': diagnostics},
    }
    (candidate / 'inventory.json').write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n', 'utf-8')


def package_candidate(source, output, *, allow_pip_diagnostics=False):
    source = source.resolve()
    if output.exists() or output.is_symlink():
        raise SystemExit('Choose a new output directory')
    revision = clean_revision(source)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        candidate = Path(tmp) / 'candidate'
        candidate.mkdir()
        write_inventory(source, candidate, revision, allow_pip_diagnostics=allow_pip_diagnostics)
        paths = sorted(candidate.iterdir())
        checks = candidate / 'SHA256SUMS'
        checks.write_text(''.join(f'{sha256(p)}  {p.name}\n' for p in paths), 'utf-8', newline='\n')
        if checks.read_text('utf-8').splitlines() != [f'{sha256(p)}  {p.name}' for p in paths]:
            raise SystemExit('Candidate SHA256SUMS mismatch')
        candidate.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=ROOT, help='Clean checkout containing build/ohos')
    parser.add_argument('--output', type=Path, required=True, help='New local candidate directory')
    parser.add_argument('--allow-pip-diagnostics', action='store_true',
                        help='Allow an instrumented PiP preview, never a formal release')
    args = parser.parse_args()
    package_candidate(args.source, args.output, allow_pip_diagnostics=args.allow_pip_diagnostics)
    print(args.output / 'inventory.json')


if __name__ == '__main__':
    main()
