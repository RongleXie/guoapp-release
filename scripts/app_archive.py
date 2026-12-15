"""Plan and publish immutable, private multi-platform archives."""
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
    event = env['GITHUB_EVENT_NAME']
    sha = env['GITHUB_SHA']
    if (event not in ('schedule', 'workflow_dispatch')
            or env['GITHUB_REPOSITORY'] != gh.REPO or env['GH_REPO'] != gh.REPO
            or env['GITHUB_REF'] != 'refs/heads/feat/ohos-poc'
            or not re.fullmatch('[0-9a-f]{40}', sha) or gh.git('rev-parse', 'HEAD') != sha
            or gh.api('')['private'] is not True):
        raise SystemExit('Expected a private app build on feat/ohos-poc at the event SHA')
    version = gh.parse_version(gh.git('show', 'HEAD:pubspec.yaml'))
    if not isinstance(version, str):
        raise SystemExit('Missing app version')
    kind = 'pre-release' if event == 'schedule' else env['INPUT_RELEASE_TYPE']
    platforms = 'all' if event == 'schedule' else env['INPUT_PLATFORMS']
    if kind not in ('pre-release', 'release') or platforms not in ('all', 'android-mobile'):
        raise SystemExit('Unsupported release type or platforms')
    preview = kind == 'pre-release'
    prefix = 'app-pre-v' if preview else 'app-v'
    scope = '-android-mobile' if platforms != 'all' else ''
    tag = f"{prefix}{version.replace('+', '-')}{scope}-{sha}"
    now = datetime.now(timezone(timedelta(hours=8)))
    build_number = gh.version_code(version) * 1000 + now.timetuple().tm_yday
    return {
        'tag': tag, 'version': version, 'platforms': platforms, 'release_type': kind, 'sha': sha,
        'suffix': f'-pre.{sha[:12]}' if preview else '',
        'channel': f'pre-release · {now:%Y%m%d} · {sha[:12]}' if preview else '',
        'ios_build_number': str(build_number) if preview else '',
    }


def packages(info):
    version = info['version'] + info['suffix']
    names = {f'guoapp-{version}-{abi}.apk' for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64')}
    if info['platforms'] == 'all':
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
    preview = info['release_type'] == 'pre-release'
    if (release['tag_name'] != info['tag'] or release['target_commitish'] != info['sha']
            or target != (None if draft else info['sha']) or release['draft'] is not draft
            or (not draft and release['prerelease'] is not preview)):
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
    if info['platforms'] == 'all':
        source = directory / 'altstore.json'
        channel = 'nightly' if info['release_type'] == 'pre-release' else 'stable'
        subprocess.run([sys.executable, 'scripts/altstore_source.py', '--channel', channel,
                        '--ipa', directory, '--tag', tag, '--repository', gh.REPO,
                        '--output', source, '--description', changes], check=True)
        # Stable's upstream default follows Latest, which is reserved for HarmonyOS.
        data = json.loads(source.read_bytes())
        data['sourceURL'] = f'https://github.com/{gh.REPO}/releases/download/{tag}/altstore.json'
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


def publish(info):
    if os.environ.get('PLAN_ONLY') == 'true' or os.environ['EXPECTED_TAG'] != info['tag']:
        raise SystemExit('Plan-only run or inconsistent archive tag')
    cert = os.environ['ANDROID_CERT']
    if not re.fullmatch('[0-9a-f]{64}', cert):
        raise SystemExit('Missing verified Android certificate fingerprint')
    preview = info['release_type'] == 'pre-release'
    tag, sha = info['tag'], info['sha']
    files, digests, changes = prepare_files(info, Path('release'))
    title = f"糖果 {info['version']} · {info['release_type']} · {info['platforms']} · {sha[:12]}"
    signing = ('Android 使用一次性测试签名，无法直接覆盖其他签名的安装包。'
               if preview else 'Android 已核对正式签名。')
    run = os.environ['GITHUB_RUN_ID']
    notes = (f"{changes}\n\n## 私有构建\n\n{signing}\n\nAndroid 证书 SHA-256 `{cert}`\n\n"
             f"提交 `{sha}` · [运行 {run}](https://github.com/{gh.REPO}/actions/runs/{run})")
    if info['platforms'] == 'all':
        notes += '\n\niOS 包未签名。安装前请核对各平台附件和 SHA256SUMS。'
    gh.create_draft(tag, sha, title, notes, files)
    drafts = [r for r in gh.releases() if r['tag_name'] == tag]
    if (len(drafts) != 1 or validate(info, drafts[0], gh.tag_target(tag), draft=True) != digests):
        raise SystemExit('Uploaded draft differs from the candidate')
    endpoint = f"releases/{drafts[0]['id']}"
    subprocess.run(['gh', 'api', '--silent', '-X', 'PATCH', f'repos/{gh.REPO}/{endpoint}',
                    '-F', 'draft=false', '-F', f'prerelease={str(preview).lower()}',
                    '-f', 'make_latest=false'], check=True)
    if validate(info, gh.api(endpoint), gh.tag_target(tag)) != digests:
        raise SystemExit('Published digests differ from the draft')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('plan', 'publish'))
    args = parser.parse_args()
    info = plan(os.environ)
    exists = archived(info)
    if args.command == 'plan':
        dry = os.environ.get('PLAN_ONLY') == 'true'
        action = '归档已核验，跳过' if exists else '仅预检' if dry else '开始构建'
        summary = f"多平台构建 · {action}\n\n目标标签 `{info['tag']}`\n\n提交 `{info['sha']}`"
        print(summary)
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as output:
            print(summary, file=output)
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            print(f'should_build={str(not dry and not exists).lower()}', file=output)
            for name, value in info.items():
                print(f'{name}={value}', file=output)
    elif not exists:
        publish(info)
    else:
        print('Existing archive verified. Skipping publication.')


if __name__ == '__main__':
    main()
