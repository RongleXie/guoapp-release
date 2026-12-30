"""Assemble every client and publish one immutable private release."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import NoReturn
from urllib.parse import quote

import yaml

from altstore_source import ICON_PATH, read_info
from app_build import app
from ohos_diagnostics import declared_pip_diagnostics, verify_release_diagnostics

ROOT = Path(__file__).resolve().parents[1]
PUBLIC = 'RongleXie/guoapp-release'
PRIVATE = 'RongleXie/guoapp'
PRIVATE_BRANCH = 'feat/ohos-poc'
UPSTREAM = 'jiaguoliang2022/guoapp'
BUNDLE = 'com.ronglexie.guoapp'
HAP = 'guoapp-release-unsigned.hap'
LICENSES = {'LICENSE', 'GO-LICENSE', 'Flutter-NOTICES.txt', 'Emoji-LICENSE.txt'}
SHA = r'[0-9a-f]{40}'
DIGEST = r'[0-9a-f]{64}'


def fail(message) -> NoReturn:
    raise SystemExit(message)


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, encoding='utf-8').strip()


def api(path, *, binary=False):
    args = ['gh', 'api']
    if binary:
        args += ['-H', 'Accept: application/octet-stream']
    data = subprocess.check_output([*args, f'repos/{PRIVATE}/{path}'.rstrip('/')])
    return data if binary else json.loads(data)


def version_from(text):
    data = yaml.safe_load(text)
    value = data.get('version') if isinstance(data, dict) else None
    if not isinstance(value, str) or not re.fullmatch(r'[0-9]+[.][0-9]+[.][0-9]+[+][1-9][0-9]*', value):
        fail('Invalid app version')
    return value


def changelog(text, version):
    """Return the changelog section for one exact application version."""
    sections = re.split(r'^##[ \t]+(.*)$', text, flags=re.MULTILINE)
    entries = [body.strip() for title, body in zip(sections[1::2], sections[2::2])
               if title.strip() == version]
    if len(entries) != 1 or not entries[0]:
        fail(f'Expected one non-empty CHANGELOG.md entry for {version}')
    return entries[0]


def snapshot_changes(info):
    try:
        text = git('show', info['sha'] + ':CHANGELOG.md')
    except subprocess.CalledProcessError:
        fail('Cannot read CHANGELOG.md at the public candidate commit')
    return changelog(text, info['version'])


def release_notes(info, meta, changes, run_id, verified_run_id=''):
    runs = f'https://github.com/{PUBLIC}/actions/runs/'
    trace = (f'- [验证与构建记录]({runs}{verified_run_id})\n- [发布记录]({runs}{run_id})'
             if verified_run_id else f'- [构建与发布记录]({runs}{run_id})')
    return (
        f'## 更新内容\n\n{changes.strip()}\n\n'
        '## 平台与验证\n\n'
        '- Android 手机与 Android TV、Windows、iOS、macOS、Linux 和 HarmonyOS ARM64 统一归档。\n'
        '- 本轮公开验证已通过 Dart analyze、Go 测试与 vet、Flutter 测试分片、各平台构建、Android 冒烟、HarmonyOS HAP 构建和资产摘要校验。\n'
        '- HarmonyOS 包为 ARM64 Release HAP，当前未签名，ohos-inventory.json 和 SHA256SUMS 随包提供。\n\n'
        '## 构建追溯\n\n'
        f'- 上游提交：{info["upstream"]}\n'
        f'- 私有源码提交：{info["private_sha"]}\n'
        f'- 公开构建提交：{info["sha"]}\n'
        f'- Android 证书 SHA-256：{meta["android_cert"]}\n'
        f'{trace}\n\n'
        '## 安装与签名限制\n\n'
        '- Android 使用临时测试签名，不能覆盖其他证书签名的安装。\n'
        '- iOS IPA 与 HarmonyOS HAP 未签名，需要使用对应平台的签名或侧载流程。\n'
        '- 下载需要私有库权限，AltStore 客户端还需支持访问私有附件。'
    )


def snapshot(sha):
    version = version_from(git('show', sha + ':pubspec.yaml'))
    source = json.loads(git('show', sha + ':PUBLIC_SOURCE.json'))
    if (not isinstance(source, dict) or source.get('upstream') != UPSTREAM
            or source.get('version') != version or not isinstance(source.get('commit'), str)
            or not re.fullmatch(SHA, source['commit'])):
        fail('Public snapshot provenance differs from the app version')
    private = source.get('private')
    if (not isinstance(private, dict) or private.get('repository') != PRIVATE
            or private.get('branch') != PRIVATE_BRANCH or not isinstance(private.get('commit'), str)
            or not re.fullmatch(SHA, private['commit'])):
        fail('Invalid private repository, branch or commit in PUBLIC_SOURCE.json')
    return dict(version=version, sha=sha, upstream=source['commit'],
                private_sha=private['commit'], tag='v' + version.replace('+', '-'))


def context(env):
    head = env.get('GITHUB_SHA', '')
    publishing = env.get('PUBLISH_RELEASE') == 'true'
    reused = env.get('REUSED_PUBLIC_SHA', '')
    if (env.get('GITHUB_REPOSITORY') != PUBLIC
            or env.get('GITHUB_EVENT_NAME') not in ('push', 'workflow_dispatch')
            or env.get('GITHUB_REF') != 'refs/heads/main'
            or not re.fullmatch(SHA, head) or git('rev-parse', 'HEAD') != head):
        fail('Expected the public main workflow at its event commit')
    if publishing and env.get('GITHUB_EVENT_NAME') != 'workflow_dispatch':
        fail('Only a manual workflow can publish a release')
    if reused:
        if not publishing or not re.fullmatch(SHA, reused):
            fail('Reuse requires manual publication and a complete public SHA')
        try:
            if git('cat-file', '-t', reused) != 'commit':
                fail('Expected a public candidate commit')
        except subprocess.CalledProcessError:
            fail('Reused public commit is not available in the checkout')
    info = snapshot(reused or head)
    # Workflow maintenance can move main without changing the reviewed source.
    if reused and reused != head:
        if snapshot(head) != dict(info, sha=head):
            fail('Candidate release source differs from the current public snapshot')
        # A stale manifest must not mask an application or build change after verification.
        allowed = {'CHANGELOG.md', 'docs/private-release.md', '.github/workflows/private-release.yml',
                   'scripts/private_release.py', 'scripts/test_private_release.py',
                   'scripts/verified_candidate.py', 'scripts/test_verified_candidate.py'}
        changed = git('diff', '--no-renames', '--name-only', '-z', reused, head, '--')
        if changed and set(changed.rstrip('\0').split('\0')) - allowed:
            fail('Public source or build inputs changed since verification')
    if publishing and env.get('PRIVATE_SOURCE_SHA') != info['private_sha']:
        fail('PRIVATE_SOURCE_SHA must match PUBLIC_SOURCE.json private.commit')
    return info


def private_source(info):
    if not os.environ.get('GH_TOKEN') or not os.environ.get('PRIVATE_SOURCE_SHA'):
        fail('Configure PRIVATE_RELEASE_TOKEN and PRIVATE_SOURCE_SHA before publication')
    if os.environ.get('PUBLISH_RELEASE') != 'true' or info != context(os.environ):
        fail('Publication requires the reviewed public snapshot and private source')
    repo = api('')
    if not isinstance(repo, dict) or repo.get('full_name') != PRIVATE or repo.get('private') is not True:
        fail('Release destination must be the private RongleXie/guoapp repository')
    sha = info['private_sha']
    source = api(f'contents/pubspec.yaml?ref={sha}')
    if not isinstance(source, dict) or version_from(base64.b64decode(source['content'])) != info['version']:
        fail('Private source version differs from the public build')
    comparison = api(f'compare/{info["upstream"]}...{sha}')
    if (not isinstance(comparison, dict) or comparison.get('status') not in ('ahead', 'identical')
            or comparison.get('merge_base_commit', {}).get('sha') != info['upstream']):
        fail('Pinned upstream is not an ancestor of the private release source')
    branch = api(f'compare/{sha}...{quote(PRIVATE_BRANCH, safe="")}')
    if (not isinstance(branch, dict) or branch.get('status') not in ('ahead', 'identical')
            or branch.get('merge_base_commit', {}).get('sha') != sha):
        fail('Private release source is not on the reviewed private branch')


def app_names(version):
    names = {f'guoapp-{version}-{abi}.apk' for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64')}
    names |= {f'guoapp-tv-{version}-{abi}.apk' for abi in ('arm64-v8a', 'armeabi-v7a')}
    names |= {f'guoapp-{version}-{name}' for name in ('windows-x64.zip',
              'windows-x64-setup.exe', 'ios-unsigned.ipa', 'macos-universal.dmg',
              'linux-x86_64.AppImage')}
    return names


def asset_names(version):
    return (app_names(version) | {'altstore.json', 'SHA256SUMS',
            f'guoapp-{version}-ohos-arm64-unsigned.hap', 'ohos-inventory.json'}
            | {'ohos-' + name for name in LICENSES})


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def checksum_bytes(digests):
    return ''.join(f'{value}  {name}\n' for name, value in sorted(digests.items())
                   if name != 'SHA256SUMS').encode()


def checked_files(directory, names):
    files = list(directory.iterdir())
    if ({p.name for p in files} != names or any(p.is_symlink() or not p.is_file()
            or not p.stat().st_size for p in files)):
        fail(f'Incomplete or unexpected assets in {directory.name}')
    return {p.name: digest(p) for p in files}


def verify_sums(directory, digests):
    lines = (directory / 'SHA256SUMS').read_text('utf-8').splitlines()
    if sorted(lines) != sorted(checksum_bytes(digests).decode().splitlines()):
        fail('Asset checksum mismatch')


def verify_inventory(report, info, hap_digest):
    if declared_pip_diagnostics(report) is True:
        fail('HarmonyOS PiP diagnostic packages cannot be formally released')
    if (report.get('gitCommit') != info['sha'] or report.get('sha256') != hap_digest
            or report.get('identity') != [BUNDLE, info['version'].split('+')[0],
                                        int(info['version'].split('+')[1])]
            or report.get('goVcsModified') is not False
            or report.get('signatureVerified') is not False
            or report.get('mode') != 'release' or report.get('hap') != HAP):
        fail('HarmonyOS inventory differs from this build')


def verify_ipa(info, directory):
    metadata = read_info(directory / f'guoapp-{info["version"]}-ios-unsigned.ipa')
    version, build = info['version'].split('+')
    if (metadata.get('CFBundleShortVersionString') != version
            or str(metadata.get('CFBundleVersion', '')) != build
            or metadata.get('CFBundleIdentifier') != app.bundle_identifier):
        fail('iOS package identity or embedded version differs from this release')


def app_metadata(info, directory):
    cert = os.environ.get('ANDROID_CERT', '')
    if not re.fullmatch(DIGEST, cert):
        fail('Missing verified Android certificate fingerprint')
    sums = checked_files(directory, app_names(info['version']) | {'altstore.json', 'SHA256SUMS'})
    verify_sums(directory, sums)
    verify_ipa(info, directory)
    (directory / 'build-metadata.json').write_text(json.dumps(dict(
        sha=info['sha'], version=info['version'], android_cert=cert,
        upstream=info['upstream']), indent=2) + '\n', encoding='utf-8')


def private_icon(info):
    return f'https://raw.githubusercontent.com/{PRIVATE}/{info["private_sha"]}/{ICON_PATH}'


def private_altstore(info, output):
    verify_ipa(info, output)
    ipa = output / f'guoapp-{info["version"]}-ios-unsigned.ipa'
    subprocess.run([sys.executable, str(ROOT / 'scripts/altstore_source.py'),
                    '--channel', 'stable', '--ipa', str(ipa), '--tag', info['tag'],
                    '--repository', PRIVATE, '--output', str(output / 'altstore.json')], check=True)
    path = output / 'altstore.json'
    data = json.loads(path.read_bytes())
    data['sourceURL'] = f'https://github.com/{PRIVATE}/releases/download/{info["tag"]}/altstore.json'
    data['name'] = '糖果 私有发行'
    data['identifier'] = 'com.ronglexie.guoapp.private'
    data['apps'][0]['developerName'] = 'RongleXie'
    data['iconURL'] = data['apps'][0]['iconURL'] = private_icon(info)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def assemble(info, app, ohos, output):
    app_digests = checked_files(app, app_names(info['version']) |
                                {'altstore.json', 'SHA256SUMS', 'build-metadata.json'})
    meta = json.loads((app / 'build-metadata.json').read_bytes())
    if (meta.get('sha') != info['sha'] or meta.get('version') != info['version']
            or meta.get('upstream') != info['upstream']
            or not re.fullmatch(DIGEST, str(meta.get('android_cert', '')))):
        fail('Client metadata differs from this build')
    verify_sums(app, {k: v for k, v in app_digests.items() if k != 'build-metadata.json'})
    ohos_digests = checked_files(ohos, LICENSES | {HAP, 'inventory.json', 'SHA256SUMS'})
    verify_sums(ohos, ohos_digests)
    report = json.loads((ohos / 'inventory.json').read_bytes())
    verify_inventory(report, info, ohos_digests[HAP])
    verify_release_diagnostics(report, ohos / HAP)
    if output.exists() or output.is_symlink():
        fail('Choose a new unified output directory')
    output.mkdir(parents=True)
    for name in app_names(info['version']):
        shutil.copyfile(app / name, output / name)
    for name in LICENSES:
        shutil.copyfile(ohos / name, output / ('ohos-' + name))
    inventory = json.loads((ohos / 'inventory.json').read_bytes())
    inventory['clientBuild'] = meta
    (output / 'ohos-inventory.json').write_text(json.dumps(inventory, indent=2) + '\n', encoding='utf-8')
    shutil.copyfile(ohos / HAP, output / f'guoapp-{info["version"]}-ohos-arm64-unsigned.hap')
    private_altstore(info, output)
    sums = {p.name: digest(p) for p in output.iterdir()}
    (output / 'SHA256SUMS').write_bytes(checksum_bytes(sums))
    checked_files(output, asset_names(info['version']))
    return meta


def tag_target(tag):
    refs = api(f'git/matching-refs/tags/{tag}')
    if not isinstance(refs, list):
        fail('Expected a list of matching tag refs')
    matches = [r for r in refs if r['ref'] == 'refs/tags/' + tag]
    if not matches:
        return None
    target = matches[0]['object']
    if target['type'] == 'tag':
        annotated = api('git/tags/' + target['sha'])
        if not isinstance(annotated, dict):
            fail('Expected an annotated tag object')
        target = annotated['object']
    if target['type'] != 'commit':
        fail('Expected a release tag targeting a commit')
    return target['sha']


def releases():
    pages = json.loads(subprocess.check_output(['gh', 'api', '--paginate', '--slurp',
                      f'repos/{PRIVATE}/releases?per_page=100']))
    return [release for page in pages for release in page]


def existing(tag):
    matches = [r for r in releases() if r['tag_name'] == tag]
    if len(matches) > 1:
        fail('Multiple releases share this version')
    return matches[0] if matches else None


def is_latest(info):
    code = int(info['version'].split('+')[1])
    for release in releases():
        if release.get('draft') or release.get('prerelease'):
            continue
        match = re.fullmatch(r'v[0-9]+[.][0-9]+[.][0-9]+-([1-9][0-9]*)', release['tag_name'])
        legacy = re.fullmatch(r'ohos-v[0-9]+[.][0-9]+[.][0-9]+[+]([1-9][0-9]*)-[0-9a-f]{7}',
                              release['tag_name'])
        candidate = match or legacy
        if candidate and int(candidate[1]) >= code:
            return False
    return True


def archived(info, release, target, *, draft=False):
    if release is None and target is None:
        return False
    if (not release or release.get('tag_name') != info['tag']
            or release.get('target_commitish') != info['private_sha']
            or release.get('draft') is not draft
            or (not draft and release.get('prerelease') is not False)
            or target != (None if draft else info['private_sha'])):
        fail('Conflicting release, draft or target, inspect without overwriting')
    assets = release.get('assets', [])
    names = {a['name']: a for a in assets}
    if (len(names) != len(assets) or set(names) != asset_names(info['version'])
            or any(a.get('state') != 'uploaded' or a.get('size', 0) <= 0 for a in assets)):
        fail('Incomplete or duplicate archived assets')
    digests = {}
    for name, asset in names.items():
        value = asset.get('digest') or ''
        if re.fullmatch('sha256:' + DIGEST, value):
            digests[name] = value[7:]
        else:
            data = api(f'releases/assets/{asset["id"]}', binary=True)
            digests[name] = hashlib.sha256(data).hexdigest()
    if digests['SHA256SUMS'] != hashlib.sha256(checksum_bytes(digests)).hexdigest():
        # Older releases used a different line order. Verify the original bytes
        # and the complete parsed set without rewriting the archive.
        data = api(f'releases/assets/{names["SHA256SUMS"]["id"]}', binary=True)
        if (hashlib.sha256(data).hexdigest() != digests['SHA256SUMS']
                or sorted(data.decode('utf-8').splitlines())
                != sorted(checksum_bytes(digests).decode().splitlines())):
            fail('Archived SHA256SUMS differs from asset digests')
    return digests


def publish(info, directory):
    private_source(info)
    if archived(info, existing(info['tag']), tag_target(info['tag'])):
        print('Existing private release verified, skipping publication')
        return
    digests = checked_files(directory, asset_names(info['version']))
    verify_sums(directory, digests)
    verify_ipa(info, directory)
    report = json.loads((directory / 'ohos-inventory.json').read_bytes())
    verify_inventory(report, info, digests[f'guoapp-{info["version"]}-ohos-arm64-unsigned.hap'])
    verify_release_diagnostics(report, directory / f'guoapp-{info["version"]}-ohos-arm64-unsigned.hap')
    meta = report.get('clientBuild', {})
    if (meta.get('sha') != info['sha'] or meta.get('version') != info['version']
            or meta.get('upstream') != info['upstream']
            or not re.fullmatch(DIGEST, str(meta.get('android_cert', '')))):
        fail('Client certificate or source metadata is missing from the unified candidate')
    data = json.loads((directory / 'altstore.json').read_bytes())
    prefix = f'https://github.com/{PRIVATE}/releases/download/{info["tag"]}/'
    ipa = f'guoapp-{info["version"]}-ios-unsigned.ipa'
    if (data.get('sourceURL') != prefix + 'altstore.json'
            or data.get('website') != f'https://github.com/{PRIVATE}'
            or data.get('iconURL') != private_icon(info)
            or data['apps'][0].get('iconURL') != private_icon(info)
            or data['apps'][0]['downloadURL'] != prefix + quote(ipa, safe='')
            or data['apps'][0]['versions'][0]['downloadURL'] != prefix + quote(ipa, safe='')
            or data['apps'][0]['versions'][0]['sha256'] != digests[ipa]):
        fail('AltStore does not point to the verified private release')
    verified_run = os.environ.get('VERIFIED_RUN_ID', '')
    if (bool(os.environ.get('REUSED_PUBLIC_SHA')) != bool(verified_run)
            or verified_run and not re.fullmatch(r'[1-9][0-9]*', verified_run)):
        fail('Expected a verified build run ID only for a reused candidate')
    notes = release_notes(info, meta, snapshot_changes(info), os.environ['GITHUB_RUN_ID'], verified_run)
    files = [str(directory / name) for name in sorted(digests)]
    subprocess.run(['gh', 'release', 'create', info['tag'], '--repo', PRIVATE, '--draft',
                    '--target', info['private_sha'], '--title', f'糖果 {info["version"]} 私有版',
                    '--notes', notes, *files], check=True)
    draft = existing(info['tag'])
    if draft is None or archived(info, draft, tag_target(info['tag']), draft=True) != digests:
        fail('Uploaded draft differs from the verified candidate')
    subprocess.run(['gh', 'api', '--silent', '-X', 'PATCH',
                    f'repos/{PRIVATE}/releases/{draft["id"]}', '-F', 'draft=false',
                    '-F', 'prerelease=false', '-f',
                    'make_latest=' + str(is_latest(info)).lower()], check=True)
    if archived(info, existing(info['tag']), tag_target(info['tag'])) != digests:
        fail('Published release differs from the verified draft')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('plan', 'app-metadata', 'assemble', 'publish'))
    parser.add_argument('--app', type=Path, default=Path('app-candidate'))
    parser.add_argument('--ohos', type=Path, default=Path('ohos-candidate'))
    parser.add_argument('--output', type=Path, default=Path('private-candidate'))
    parser.add_argument('--directory', type=Path, help='Client assets for app-metadata only')
    args = parser.parse_args()
    if args.directory is not None and args.command != 'app-metadata':
        parser.error('--directory applies only to app-metadata. Use --output for the unified candidate')
    info = context(os.environ)
    if args.command == 'plan':
        skip = False
        if os.environ.get('PUBLISH_RELEASE') == 'true':
            private_source(info)
            skip = bool(archived(info, existing(info['tag']), tag_target(info['tag'])))
        if not skip:
            snapshot_changes(info)
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as handle:
            for name, value in dict(info, should_build=str(not skip).lower()).items():
                print(f'{name}={value}', file=handle)
        action = 'reuse' if os.environ.get('REUSED_PUBLIC_SHA') else 'build'
        print(f'{info["tag"]} ' + ('already verified, skipping builds' if skip else f'ready to {action}'))
    elif args.command == 'app-metadata':
        app_metadata(info, args.directory or Path('release'))
    elif args.command == 'assemble':
        assemble(info, args.app, args.ohos, args.output)
    elif os.environ.get('PUBLISH_RELEASE') != 'true':
        fail('Publication was not requested')
    else:
        publish(info, args.output)


if __name__ == '__main__':
    main()
