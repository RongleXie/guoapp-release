"""Plan and publish immutable multi-platform previews."""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import ohos_publish as gh


def plan(env):
    sha, version, upstream = gh.snapshot(env)
    tag = f"app-pre-v{version.replace('+', '-')}-{sha}"
    now = datetime.now(timezone(timedelta(hours=8)))
    build_number = gh.version_code(version) * 1000 + now.timetuple().tm_yday
    return {
        'tag': tag, 'version': version, 'sha': sha, 'upstream': upstream,
        'suffix': f'-pre.{sha[:12]}',
        'channel': f'pre-release · {now:%Y%m%d} · {sha[:12]}',
        'ios_build_number': str(build_number),
    }


def packages(info):
    version = info['version'] + info['suffix']
    names = {f'guoapp-{version}-{abi}.apk' for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64')}
    names.update(f'guoapp-tv-{version}-{abi}.apk' for abi in ('arm64-v8a', 'armeabi-v7a'))
    names.update(f'guoapp-{version}-{name}' for name in (
        'windows-x64.zip', 'windows-x64-setup.exe', 'ios-unsigned.ipa',
        'macos-universal.dmg', 'linux-x86_64.AppImage'))
    names.add('altstore.json')
    return names


def checksums(digests):
    return ''.join(f'{digest[7:]}  {name}\n' for name, digest in sorted(digests.items())
                   if name != 'SHA256SUMS').encode('utf-8')


def validate(info, release, target, *, draft=False):
    if (release['tag_name'] != info['tag'] or release['target_commitish'] != info['sha']
            or target != (None if draft else info['sha']) or release['draft'] is not draft
            or release['prerelease'] is not True):
        raise SystemExit('Conflicting tag, draft or target. Inspect manually.')
    assets = release['assets']
    digests = {a['name']: a['digest'] for a in assets}
    if (len(assets) != len(digests) or set(digests) != packages(info) | {'SHA256SUMS'}
            or any(a['state'] != 'uploaded' or a['size'] <= 0
                   or not re.fullmatch('sha256:[0-9a-f]{64}', a['digest'] or '') for a in assets)
            or digests['SHA256SUMS'] != 'sha256:' + hashlib.sha256(checksums(digests)).hexdigest()):
        raise SystemExit('Unexpected package names, upload state or digest')
    return digests


def archived(info):
    tag = info['tag']
    matches = [r for r in gh.releases() if r['tag_name'] == tag]
    target = gh.tag_target(tag)
    if not matches and target is None:
        return False
    if len(matches) != 1:
        raise SystemExit('Orphan tag or duplicate release. Inspect manually.')
    validate(info, matches[0], target)
    return True


def prepare_files(info, directory):
    tag = info['tag']
    changes = gh.changelog(gh.git('show', 'HEAD:CHANGELOG.md'), info['version'])
    original = list(directory.iterdir())
    if ({p.name for p in original} != packages(info) - {'altstore.json'}
            or any(p.is_symlink() or not p.is_file() or not p.stat().st_size for p in original)):
        raise SystemExit('Incomplete or unexpected app packages')
    source = directory / 'altstore.json'
    subprocess.run([sys.executable, 'scripts/altstore_source.py', '--channel', 'nightly',
                    '--ipa', directory, '--tag', tag, '--repository', gh.REPO,
                    '--output', source, '--description', changes], check=True)
    data = json.loads(source.read_bytes())
    data.update(name='糖果 独立预发布', identifier='com.ronglexie.guoapp.preview',
                subtitle='独立构建，iOS 安装包未签名')
    data['apps'][0].update(developerName='RongleXie', subtitle=data['subtitle'])
    source.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    files = sorted(directory.iterdir())
    if ({p.name for p in files} != packages(info)
            or any(p.is_symlink() or not p.is_file() or not p.stat().st_size for p in files)):
        raise SystemExit('Incomplete or unexpected app packages')
    digests = {p.name: 'sha256:' + gh.sha256(p) for p in files}
    sums = directory / 'SHA256SUMS'
    sums.write_bytes(checksums(digests))
    digests[sums.name] = 'sha256:' + gh.sha256(sums)
    return [*files, sums], digests, changes


def verify(info):
    if os.environ.get('EXPECTED_TAG') != info['tag']:
        raise SystemExit('Unexpected preview tag')
    cert = os.environ['ANDROID_CERT']
    if not re.fullmatch('[0-9a-f]{64}', cert):
        raise SystemExit('Missing verified Android certificate fingerprint')
    return prepare_files(info, Path('release'))


def publish(info):
    tag, sha = info['tag'], info['sha']
    gh.require_confirmation(tag)
    files, digests, changes = verify(info)
    title = f"糖果 {info['version']} · 预发布 · {sha[:12]}"
    run = os.environ['GITHUB_RUN_ID']
    notes = (f"{changes}\n\n## 独立预发布\n\n"
             "Android 使用一次性测试签名，无法直接覆盖其他签名的安装包。"
             "iOS 包未签名。安装前请核对各平台附件和 SHA256SUMS。\n\n"
             f"Android 证书 SHA-256 `{os.environ['ANDROID_CERT']}`\n\n"
             f"上游 `{info['upstream']}` · 提交 `{sha}` · "
             f"[运行 {run}](https://github.com/{gh.REPO}/actions/runs/{run})")
    gh.create_draft(tag, sha, title, notes, files)
    drafts = [r for r in gh.releases() if r['tag_name'] == tag]
    if (len(drafts) != 1 or validate(info, drafts[0], gh.tag_target(tag), draft=True) != digests):
        raise SystemExit('Uploaded draft differs from the candidate')
    published = gh.publish_draft(drafts[0]['id'])
    if validate(info, published, gh.tag_target(tag)) != digests:
        raise SystemExit('Published digests differ from the draft')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('plan', 'verify', 'publish'))
    args = parser.parse_args()
    info = plan(os.environ)
    exists = archived(info)
    if args.command == 'plan':
        action = '归档已核验，跳过' if exists else '开始构建'
        summary = f"多平台构建 · {action}\n\n目标标签 `{info['tag']}`\n\n提交 `{info['sha']}`"
        print(summary)
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as output:
            print(summary, file=output)
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            print(f'should_build={str(not exists).lower()}', file=output)
            for name, value in info.items():
                print(f'{name}={value}', file=output)
    elif args.command == 'verify':
        verify(info)
    elif not exists:
        publish(info)
    else:
        print('Existing archive verified. Skipping publication.')


if __name__ == '__main__':
    main()
