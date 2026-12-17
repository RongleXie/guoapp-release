"""Read-only upstream, HarmonyOS branch and Release check using authenticated gh."""
import argparse
import base64
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

import yaml
import private_release as unified

from ohos_publish import REPO, VERSION, check_existing, parse_version, version_code

UPSTREAM = 'jiaguoliang2022/guoapp'
BRANCH = 'feat/ohos-poc'
FIRST_CODE = 248  # Continuous archives start here. Build 240 predates the policy.


class Incomplete(Exception):
    """A safe diagnostic that may be included in a local report."""


def api(repo, path):
    public_read = False
    for attempt in range(3):
        try:
            if public_read:
                # The Actions installation token can be scoped to the private repository.
                with urllib.request.urlopen(f'https://api.github.com/repos/{UPSTREAM}/{path}',
                                            timeout=45) as response:
                    return json.load(response)
            data = subprocess.check_output(
                ['gh', 'api', '--method', 'GET', f'repos/{repo}/{path}'],
                stderr=subprocess.PIPE, timeout=45)
            return json.loads(data)
        except subprocess.CalledProcessError as error:
            if repo == UPSTREAM and b'Resource not accessible by integration' in (error.stderr or b''):
                public_read = True
        except (subprocess.TimeoutExpired, json.JSONDecodeError, urllib.error.URLError, TimeoutError):
            pass
        if attempt < 2:
            time.sleep(2 ** attempt)
    raise Incomplete(f'无法读取 {repo} 的 {path.split("/")[0]} 数据，请检查网络与 gh 授权。')


def sha(value):
    if not re.fullmatch('[0-9a-f]{40}', value):
        raise Incomplete('提交号无效。')
    return value


def heads():
    def read(repo, branch):
        ref = api(repo, f'git/ref/heads/{branch}')
        if ref['ref'] != f'refs/heads/{branch}' or ref['object']['type'] != 'commit':
            raise Incomplete('分支引用不匹配。')
        return sha(ref['object']['sha'])

    return read(UPSTREAM, 'main'), read(REPO, 'main'), read(REPO, BRANCH)


def compare(repo, base, head):
    if base == head:
        return base, 0, 0
    data = api(repo, f'compare/{base}...{head}?per_page=1')
    common = sha(data['merge_base_commit']['sha'])
    ahead, behind = data['ahead_by'], data['behind_by']
    if (data['status'] not in ('ahead', 'diverged') or ahead <= 0 or behind < 0
            or (data['status'] == 'ahead') != (behind == 0)
            or (common == base) != (behind == 0) or common == head):
        raise Incomplete(f'{repo} 的提交关系异常，请核对 {base[:7]} 和 {head[:7]}。')
    return common, ahead, behind


def version(repo, commit):
    data = api(repo, f'contents/pubspec.yaml?ref={commit}')
    if data['encoding'] != 'base64':
        raise Incomplete('无法解析 pubspec.yaml。')
    return parse_version(base64.b64decode(data['content']).decode('utf-8'))


def pages(repo, path):
    separator = '&' if '?' in path else '?'
    for number in range(1, 101):
        page = api(repo, f'{path}{separator}per_page=100&page={number}')
        if not isinstance(page, list):
            raise Incomplete('GitHub 分页数据格式异常。')
        yield from page
        if len(page) < 100:
            return
    raise Incomplete('历史记录过长，未完成分页。')


def versions(upstream):
    # Only actual pubspec changes establish a version. Commit subjects may describe fixes.
    history = []
    for entry in pages(UPSTREAM, f'commits?sha={upstream}&path=pubspec.yaml'):
        item = version(UPSTREAM, sha(entry['sha']))
        code = version_code(item)
        if history and item == history[-1]:
            continue
        if history and code != version_code(history[-1]) - 1:
            raise Incomplete(f'上游构建号不连续或重复，请核对 {item} 附近的版本历史。')
        history.append(item)
        if code == FIRST_CODE:
            return history[::-1]
    raise Incomplete(f'未能追溯到连续归档起点 +{FIRST_CODE}。')


def archives():
    refs = (api(REPO, 'git/matching-refs/tags/ohos-v')
            + api(REPO, 'git/matching-refs/tags/v'))
    tags = {}
    for ref in refs:
        target = ref['object']
        if target['type'] == 'tag':
            target = api(REPO, 'git/tags/' + target['sha'])['object']
        if target['type'] == 'commit':
            tags[ref['ref']] = target['sha']
    result = {}
    for release in pages(REPO, 'releases'):
        tag = release['tag_name']
        unified_tag = re.fullmatch(r'v([0-9]+[.][0-9]+[.][0-9]+)-([1-9][0-9]*)', tag)
        if (release['draft'] or release['prerelease']
                or not (tag.startswith('ohos-v') or unified_tag)):
            continue
        commit = sha(release['target_commitish'])
        if tag.startswith('ohos-v'):
            match = re.fullmatch(rf'ohos-v({VERSION})-([0-9a-f]{{7}})', tag)
            if not match or commit[:7] != match[2]:
                raise Incomplete('鸿蒙 Release 标签与构建提交不匹配。')
            release_version = match[1]
            try:
                check_existing(release, tags.get('refs/tags/' + tag), commit)
            except SystemExit:
                raise Incomplete(f'{tag} 的标签、目标提交或七份附件异常。') from None
        else:
            release_version = unified_tag[1] + '+' + unified_tag[2]
            info = dict(version=release_version, tag=tag, private_sha=commit)
            try:
                unified.archived(info, release, tags.get('refs/tags/' + tag))
            except (SystemExit, subprocess.SubprocessError):
                raise Incomplete(f'{tag} 的标签、目标提交、18 份附件或摘要异常。') from None
        if version(REPO, commit) != release_version:
            raise Incomplete(f'{tag} 与实际构建提交的版本不符。')
        result.setdefault(release_version, []).append(commit)
    return result


def inspect_upstream():
    upstream, mirror, ohos = heads()
    _, new_count, private_only = compare(UPSTREAM, mirror, upstream)
    if private_only:
        raise Incomplete('私有 main 与公开上游已分叉，请人工核对历史。')
    common, _, pending = compare(REPO, mirror, ohos)
    history = versions(upstream)
    latest, current = version(UPSTREAM, upstream), version(REPO, ohos)
    mirrored = latest if mirror == upstream else version(REPO, mirror)
    integrated = mirrored if common == mirror else version(REPO, common)
    if (latest != history[-1] or current != integrated or mirrored not in history
            or current not in history or version_code(current) > version_code(mirrored)):
        raise Incomplete('分支版本与上游历史或合并基线不符，请核对 pubspec.yaml。')
    releases = archives()
    if any(v not in history and version_code(v) >= FIRST_CODE for v in releases):
        raise Incomplete('已发布的鸿蒙版本与上游版本历史不匹配。')
    todo = []
    if new_count:
        kind = '同版本新增提交' if latest == mirrored else '新版本'
        todo.append(f'私有 main 待快进 {new_count} 个提交（{kind}）。')
    if pending:
        kind = '同版本新增提交' if current == mirrored else '新版本'
        todo.append(f'鸿蒙分支待合并私有 main 的 {pending} 个提交（{kind}）。')
    for item in history:
        if version_code(item) > version_code(current):
            todo.append(f'待逐版同步并归档 {item}。')
        elif item not in releases:
            todo.append(f'缺少正式 Release {item}，请检查构建进度与归档记录。')
    if current in releases:
        # A branch-only commit (for example documentation) does not change the upstream base.
        for target in releases[current]:
            _, _, off_branch = compare(REPO, target, ohos)
            if off_branch:
                raise Incomplete('当前版本的 Release 未包含在鸿蒙分支历史中。')
            source = common if target == ohos else compare(REPO, mirror, target)[0]
            if source == common:
                break
        else:
            todo.append(f'{current} 已合入同版本上游更新，现有归档未覆盖 {common[:7]}，请复核是否补发。')
    if heads() != (upstream, mirror, ohos):
        raise Incomplete('检查期间分支发生变化，请重新运行。')
    lines = [
        f'- 公开上游 main　{latest}（{upstream[:7]}）',
        f'- 私有镜像 main　{mirrored}（{mirror[:7]}）',
        f'- 鸿蒙 {BRANCH}　{current}（{ohos[:7]}），合入上游至 {common[:7]}',
        '- 已归档构建号　' + ('、'.join(str(n) for n in sorted(map(version_code, releases))) or '无'),
        f'- 从 +{FIRST_CODE} 起检查连续归档，兼容历史鸿蒙及统一版本标签，核对提交、附件与统一摘要。',
    ]
    if todo:
        lines.extend(['', '## 待处理', '', *('- ' + item for item in todo)])
    return int(bool(todo)), '\n'.join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, help='另存 UTF-8 Markdown 报告')
    args = parser.parse_args(argv)
    try:
        status, details = inspect_upstream()
    except Incomplete as error:
        status, details = 2, str(error)
    except (KeyError, TypeError, AttributeError, ValueError, OSError, SystemExit, yaml.YAMLError):
        status, details = 2, '请检查 gh 是否可用，以及 GitHub 数据和版本格式是否有效。'
    result = ('已同步', '待处理', '核验未完成')[status]
    timestamp = datetime.now(timezone.utc).isoformat(timespec='seconds')
    report = f'# 鸿蒙上游巡检 · {result}\n\n{timestamp}\n\n{details}\n'
    print(report, end='')
    if args.output:
        try:
            args.output.write_text(report, encoding='utf-8')
        except OSError:
            print('无法写入报告，请检查输出路径。', file=sys.stderr)
            return 2
    return status


if __name__ == '__main__':
    sys.exit(main())
