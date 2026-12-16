"""Verify public snapshot provenance and archive unsigned HarmonyOS previews."""
import argparse
import hashlib
import json
import os
import re
import subprocess
import time
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

import yaml

from ohos_release import BUNDLE, HAP, ROOT, sha256

REPO = 'RongleXie/guoapp-release'
UPSTREAM = 'jiaguoliang2022/guoapp'
ASSETS = {HAP, 'inventory.json', 'SHA256SUMS', 'LICENSE', 'GO-LICENSE',
          'Flutter-NOTICES.txt', 'Emoji-LICENSE.txt'}
VERSION = r'[0-9]+\.[0-9]+\.[0-9]+\+[1-9][0-9]*'


def version_code(version):
    if not isinstance(version, str) or not re.fullmatch(VERSION, version):
        raise SystemExit('Invalid pubspec version')
    return int(version.split('+')[1])


def parse_version(text):
    data = yaml.safe_load(text)
    version = data.get('version') if isinstance(data, dict) else None
    version_code(version)
    return version


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, encoding='utf-8').strip()


def upstream_version(commit):
    # Use the workflow token for GitHub API rate limits. It is scoped to the
    # public read needed here and is never forwarded to the source repository.
    url = f'https://api.github.com/repos/{UPSTREAM}/contents/pubspec.yaml?ref={commit}'
    headers = {'Accept': 'application/vnd.github.raw+json'}
    token = os.environ.get('GH_TOKEN', '').strip()
    if token:
        headers['Authorization'] = f'Bearer {token}'
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=45) as response:
        return parse_version(response.read().decode('utf-8'))


def snapshot(env):
    commit = env['GITHUB_SHA']
    if (env.get('GITHUB_EVENT_NAME') != 'workflow_dispatch'
            or env.get('GITHUB_REF') != 'refs/heads/main'
            or env.get('GITHUB_REPOSITORY') != REPO or env.get('GH_REPO') != REPO
            or not re.fullmatch('[a-f0-9]{40}', commit) or git('rev-parse', 'HEAD') != commit):
        raise SystemExit('Expected a manual run on main at the workflow commit')
    repo = api('')
    if (repo.get('full_name') != REPO or repo.get('private') is not False
            or repo.get('visibility') != 'public'):
        raise SystemExit('Expected the public preview repository')
    version = parse_version(git('show', 'HEAD:pubspec.yaml'))
    manifest = json.loads(git('show', 'HEAD:PUBLIC_SOURCE.json'))
    if (not isinstance(manifest, dict) or manifest.get('upstream') != UPSTREAM
            or manifest.get('version') != version or not isinstance(manifest.get('commit'), str)
            or not re.fullmatch('[a-f0-9]{40}', manifest['commit'])
            or upstream_version(manifest['commit']) != version):
        raise SystemExit('Snapshot and upstream versions do not agree')
    return commit, version, manifest['commit']


def plan():
    commit, version, upstream = snapshot(os.environ)
    return {'version': version, 'upstream': upstream,
            'tag': f'ohos-pre-v{version}-{commit}', 'commit': commit}


def require_confirmation(tag):
    if os.environ.get('PUBLISH_RELEASE') != 'true' or os.environ.get('EXPECTED_TAG') != tag:
        raise SystemExit('Missing manual confirmation or inconsistent preview tag')


def publish_draft(release_id):
    subprocess.run(['gh', 'api', '--silent', '-X', 'PATCH', f'repos/{REPO}/releases/{release_id}',
                    '-F', 'draft=false', '-F', 'prerelease=true', '-f', 'make_latest=false'],
                   check=True)
    return api(f'releases/{release_id}')


def check_existing(release, tag_sha, commit):
    if release is None and tag_sha is None:
        return False
    if (not release or tag_sha != commit or release.get('target_commitish') != commit
            or release.get('draft') is not False or release.get('prerelease') is not True):
        raise SystemExit('Conflicting tag, draft or Release target. Inspect manually.')
    assets = release.get('assets', [])
    if (len(assets) != len(ASSETS) or {a['name'] for a in assets} != ASSETS
            or any(a.get('state') != 'uploaded' or a.get('size', 0) <= 0
                   or not re.fullmatch('sha256:[a-f0-9]{64}', a.get('digest') or '')
                   for a in assets)):
        raise SystemExit('Incomplete Release assets. Inspect manually.')
    return True


def changelog(text, version):
    sections = re.split(r'^##[ \t]+(.+?)\s*$', text, flags=re.MULTILINE)
    for title, body in zip(sections[1::2], sections[2::2]):
        if title.strip() == version and body.strip():
            return body.strip()
    return f'同步上游 {version}，详细改动见下方源码提交。'


def release_notes(version, upstream, commit, run_id, built_at, digest, changes, extra=''):
    if extra.strip():
        changes += '\n\n## 鸿蒙补充说明\n\n' + extra.strip()
    return f"""## 更新内容

{changes}

## 构建记录

- 上游版本 {version}，[上游提交 {upstream[:7]}](https://github.com/jiaguoliang2022/guoapp/commit/{upstream})
- [鸿蒙提交 {commit[:7]}](https://github.com/{REPO}/commit/{commit})
- 构建时间 {built_at}，[Actions 运行 {run_id}](https://github.com/{REPO}/actions/runs/{run_id})
- HAP SHA-256 {digest}

ARM64 HAP 未签名。安装前请在本机签名并验签，真机验收需另行完成。"""


def api(path):
    endpoint = f'repos/{REPO}' + (f'/{path}' if path else '')
    return json.loads(subprocess.check_output(['gh', 'api', endpoint]))


def releases():
    pages = subprocess.check_output(['gh', 'api', '--paginate', '--slurp',
                                     f'repos/{REPO}/releases?per_page=100'])
    return [release for page in json.loads(pages) for release in page]


def tag_target(tag):
    refs = api(f'git/matching-refs/tags/{tag}')
    return next((r['object']['sha'] for r in refs if r['ref'] == 'refs/tags/' + tag), None)


def verify_archive(assets, commit, version):
    # Rebuilding the same commit need not produce identical bytes. Check the
    # original manifest against GitHub's digests, never against the new HAP.
    def read(name):
        for _ in range(3):
            try:
                data = subprocess.check_output(
                    ['gh', 'api', '-H', 'Accept: application/octet-stream',
                     f"repos/{REPO}/releases/assets/{assets[name]['id']}"], stderr=subprocess.PIPE)
            except subprocess.CalledProcessError:
                continue
            if 'sha256:' + hashlib.sha256(data).hexdigest() != assets[name]['digest']:
                raise SystemExit(f'Invalid archived {name} digest')
            return data
        raise SystemExit(f'Cannot read archived {name}')

    sums = read('SHA256SUMS').decode('utf-8').splitlines()
    if sorted(sums) != sorted(f"{assets[n]['digest'][7:]}  {n}" for n in ASSETS - {'SHA256SUMS'}):
        raise SystemExit('Archived checksums differ from GitHub asset digests')
    report = json.loads(read('inventory.json'))
    if (report['gitCommit'] != commit or report['sha256'] != assets[HAP]['digest'][7:]
            or report['identity'] != [BUNDLE, version.split('+')[0], version_code(version)]):
        raise SystemExit('Archived Release metadata mismatch')


def create_draft(tag, commit, title, notes, files):
    """Retry a temporary create failure only when GitHub recorded no state."""
    command = ['gh', 'release', 'create', tag, '--draft', '--prerelease', '--target', commit,
               '--title', title, '--notes', notes, *files]
    for attempt in range(3):
        result = subprocess.run(command, check=False, stderr=subprocess.PIPE, encoding='utf-8')
        if result.returncode == 0:
            return
        status = re.search(r'\bHTTP (500|502|503|504)\b', result.stderr)
        if not status or attempt == 2:
            raise SystemExit(f'Cannot create {tag} draft. Inspect the Release and tag before retrying. '
                             + (status[0] if status else f'gh exit {result.returncode}'))
        time.sleep(5 * (attempt + 1))
        # A server error may arrive after the draft or some assets were saved.
        if any(r['tag_name'] == tag for r in releases()) or tag_target(tag) is not None:
            raise SystemExit(f'Found remote state for {tag} after create failure. Inspect manually.')
        print(f'::warning::{status[0]} creating {tag}. No draft or tag found, retrying.')


def publish(info):
    tag, version, commit = info['tag'], info['version'], info['commit']
    require_confirmation(tag)
    matches = [r for r in releases() if r['tag_name'] == tag]
    if len(matches) > 1:
        raise SystemExit('Multiple archives match the requested tag')
    existing = matches[0] if matches else None
    if check_existing(existing, tag_target(tag), commit):
        assert existing is not None
        verify_archive({a['name']: a for a in existing['assets']}, commit, version)
        print(f'{tag} already archived and verified. Skipping publication.')
        return

    candidate = Path(os.environ['RUNNER_TEMP']) / 'guoapp-release-candidate'
    files = [candidate / n for n in sorted(ASSETS)]
    if ({p.name for p in candidate.iterdir()} != ASSETS
            or any(f.is_symlink() or not f.is_file() or not f.stat().st_size for f in files)):
        raise SystemExit('Incomplete or unexpected HarmonyOS assets')
    digests = {f.name: 'sha256:' + sha256(f) for f in files}
    sums = (candidate / 'SHA256SUMS').read_text('utf-8').splitlines()
    if sorted(sums) != sorted(f"{digests[n][7:]}  {n}" for n in ASSETS - {'SHA256SUMS'}):
        raise SystemExit('Candidate checksum mismatch')
    report = json.loads((candidate / 'inventory.json').read_text('utf-8'))
    if (report['gitCommit'] != commit or report['sha256'] != digests[HAP][7:]
            or report.get('goVcsModified') is not False or report.get('signatureVerified') is not False
            or report.get('mode') != 'release' or report.get('hap') != HAP
            or report['identity'] != [BUNDLE, version.split('+')[0], version_code(version)]):
        raise SystemExit('Candidate metadata differs from this build')
    notes = release_notes(version, info['upstream'], commit, os.environ['GITHUB_RUN_ID'],
                          datetime.now(timezone.utc).isoformat(timespec='seconds'), report['sha256'],
                          changelog((ROOT / 'CHANGELOG.md').read_text('utf-8'), version),
                          os.environ.get('RELEASE_NOTES', ''))
    create_draft(tag, commit, f'HarmonyOS {version} 预发布 ({commit[:7]})', notes, files)
    drafts = [r for r in releases() if r['tag_name'] == tag]
    if len(drafts) != 1:
        raise SystemExit('Expected one fresh draft')
    draft = drafts[0]
    if (draft['draft'] is not True or draft['prerelease'] is not True
            or draft['target_commitish'] != commit or tag_target(tag) is not None
            or len(draft['assets']) != len(ASSETS)
            or any(a['state'] != 'uploaded' or a['size'] <= 0 for a in draft['assets'])
            or {a['name']: a['digest'] for a in draft['assets']} != digests):
        raise SystemExit('Draft target or uploaded assets differ. Inspect manually.')
    published = publish_draft(draft['id'])
    check_existing(published, tag_target(tag), commit)
    if (published['tag_name'] != tag
            or {a['name']: a['digest'] for a in published['assets']} != digests):
        raise SystemExit('Published assets differ from the draft')
    print(f'::warning::{tag} archived. HAP is unsigned. Sign locally before installation.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('plan', 'publish'))
    args = parser.parse_args()
    info = plan()
    if args.command == 'publish':
        publish(info)
    else:
        print(info)
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            for key, value in info.items():
                print(f'{key}={value}', file=output)


if __name__ == '__main__':
    main()
