"""Offline checks for the read-only HarmonyOS upstream monitor."""
import base64
import copy
import hashlib
import io
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import yaml

import ohos_upstream as monitor
from ohos_publish import ASSETS


def identity(code):
    return f'{code:07x}' + 'a' * 33


def version(code):
    return f'2.5.{code - 194}+{code}'


def release(code, target):
    return {'tag_name': f'ohos-v{version(code)}-{target[:7]}', 'target_commitish': target,
            'draft': False, 'prerelease': False,
            'assets': [{'name': name, 'size': 1, 'digest': 'sha256:' + 'f' * 64,
                        'state': 'uploaded'} for name in ASSETS]}


class MonitorTest(unittest.TestCase):
    def setUp(self):
        self.upstream = self.mirror = self.common = identity(250)
        self.ohos = identity(1250)
        self.history = [250, 249, 248]
        self.codes = {identity(n): n for n in self.history}
        self.codes.update({identity(n + 1000): n for n in [240, *self.history]})
        self.releases = [release(n, identity(n + 1000)) for n in self.history]
        self.releases.append(release(240, identity(1240)))
        self.bases = {}

    def api(self, repo, path):
        if path.startswith('git/ref/heads/'):
            target = (self.upstream if repo == monitor.UPSTREAM else
                      self.mirror if path.endswith('/main') else self.ohos)
            return {'ref': 'refs/' + path[8:], 'object': {'type': 'commit', 'sha': target}}
        if path.startswith('compare/'):
            base, head = path.split('/')[1].split('?')[0].split('...')
            common = self.bases.get((base, head), self.common if base == self.mirror
                                    and repo == monitor.REPO else base)
            return {'merge_base_commit': {'sha': common}, 'ahead_by': 1,
                    'behind_by': int(base != common),
                    'status': 'ahead' if common == base else 'diverged'}
        if path.startswith('contents/pubspec.yaml?ref='):
            code = self.codes[path.split('=')[1]]
            contents = base64.b64encode(f'version: {version(code)}'.encode()).decode()
            return {'encoding': 'base64', 'content': contents}
        if path.startswith('commits?'):
            self.assertIn('path=pubspec.yaml', path)
            return [{'sha': identity(code)} for code in self.history]
        if path.startswith('releases?'):
            return self.releases
        if path in ('git/matching-refs/tags/ohos-v', 'git/matching-refs/tags/v'):
            prefix = path.split('/')[-1]
            return [{'ref': 'refs/tags/' + r['tag_name'],
                     'object': {'type': 'commit', 'sha': r['target_commitish']}}
                    for r in self.releases if r['tag_name'].startswith(prefix)]
        raise AssertionError(path)

    def check(self, status, *args):
        with patch.object(monitor, 'api', self.api), redirect_stdout(io.StringIO()) as output:
            self.assertEqual(monitor.main(list(args)), status, output.getvalue())
        return output.getvalue()

    def test_current_with_branch_only_commit_and_legacy_archive(self):
        self.ohos = identity(2000)
        self.codes[self.ohos] = 250
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'check.md'
            output = self.check(0, '--output', str(report))
            self.assertEqual(report.read_text(encoding='utf-8'), output)
            self.assertIn('已同步', output)
            self.assertIn('240、248、249、250', output)

    def test_intermediate_upstream_version(self):
        self.history[:0] = [252, 251]
        self.upstream = identity(252)
        self.codes.update({identity(252): 252, identity(251): 251})
        output = self.check(1)
        self.assertIn('待快进', output)
        self.assertLess(output.index('待逐版同步并归档 2.5.57+251'),
                        output.index('待逐版同步并归档 2.5.58+252'))

    def test_same_version_update_moves_through_all_stages(self):
        self.upstream = identity(800)
        self.codes[self.upstream] = 250
        self.assertIn('同版本新增提交', self.check(1))
        self.mirror = self.upstream
        self.assertIn('鸿蒙分支待合并', self.check(1))
        self.bases[(self.mirror, self.ohos)] = self.common
        self.common = self.mirror
        self.ohos = identity(2001)
        self.codes[self.ohos] = 250
        self.assertIn('现有归档未覆盖', self.check(1))
        self.releases.append(release(250, self.ohos))
        self.assertIn('已同步', self.check(0))

    def test_draft_and_prerelease_do_not_cover_intermediate_gap(self):
        self.releases[1]['draft'] = True
        self.releases.append(dict(release(249, identity(2249)), prerelease=True))
        self.assertIn('缺少正式 Release 2.5.55+249', self.check(1))

    def test_damaged_archive_or_invalid_target(self):
        self.releases[1]['assets'].pop()
        self.assertIn('七份附件异常', self.check(2))
        self.releases[1]['target_commitish'] = 'main'
        self.assertIn('提交号无效', self.check(2))

    def test_archive_commit_has_different_pubspec(self):
        self.codes[identity(1249)] = 248
        self.assertIn('与实际构建提交的版本不符', self.check(2))

    def unified_release(self, code=250):
        item = dict(tag_name='v' + version(code).replace('+', '-'),
                    target_commitish=identity(code + 1000), draft=False, prerelease=False)
        digests = {name: hashlib.sha256(name.encode()).hexdigest()
                   for name in monitor.unified.asset_names(version(code)) - {'SHA256SUMS'}}
        digests['SHA256SUMS'] = hashlib.sha256(monitor.unified.checksum_bytes(digests)).hexdigest()
        item['assets'] = [dict(name=name, digest='sha256:' + value, size=1,
                               state='uploaded', id=index)
                          for index, (name, value) in enumerate(digests.items())]
        return item

    def test_unified_release_covers_current_version_with_legacy_history(self):
        self.releases[0] = self.unified_release()
        output = self.check(0)
        self.assertIn('248、249、250', output)
        self.assertNotIn('缺少正式 Release', output)

    def test_unified_release_rejects_missing_duplicate_or_invalid_assets(self):
        item = self.unified_release()
        for assets in (item['assets'][:-1], item['assets'] + [item['assets'][0]]):
            self.releases[0] = dict(item, assets=assets)
            self.assertIn('18 份附件或摘要异常', self.check(2))
        self.releases[0] = copy.deepcopy(item)
        self.releases[0]['assets'][0]['digest'] = 'sha256:' + '0' * 64
        with patch.object(monitor.unified, 'api', return_value=b'invalid sums'):
            self.assertIn('18 份附件或摘要异常', self.check(2))

    def test_unrelated_formal_v_tags_are_ignored_and_do_not_cover_missing_versions(self):
        for tag in ('vendor-library', 'v2.5.56', 'v2.5.56-invalid'):
            self.releases.append(dict(self.unified_release(), tag_name=tag, target_commitish='main'))
        self.check(0)
        self.releases[0] = dict(self.unified_release(), tag_name='v2.5.56-invalid')
        self.assertIn('缺少正式 Release 2.5.56+250', self.check(1))

    def test_unified_release_rejects_wrong_source_version(self):
        self.releases[0] = self.unified_release()
        self.ohos = identity(2250)
        self.codes[self.ohos] = 250
        self.codes[identity(1250)] = 249
        self.assertIn('与实际构建提交的版本不符', self.check(2))

    def test_diverged_upstream(self):
        self.upstream = identity(251)
        self.bases[(self.mirror, self.upstream)] = identity(249)
        self.assertIn('已分叉', self.check(2))

    def test_ambiguous_history(self):
        self.history.remove(249)
        self.assertIn('不连续', self.check(2))

    def test_concurrent_update(self):
        with patch.object(monitor, 'heads', side_effect=[
                (self.upstream, self.mirror, self.ohos), (identity(251), self.mirror, self.ohos)]):
            self.assertIn('分支发生变化', self.check(2))

    def test_network_failure_only_uses_get_and_hides_transport_details(self):
        failure = subprocess.CalledProcessError(1, 'private-url', stderr=b'private-url')
        with patch.object(subprocess, 'check_output', side_effect=failure) as run, \
                patch.object(monitor.time, 'sleep'), redirect_stdout(io.StringIO()) as output:
            self.assertEqual(monitor.main([]), 2)
        self.assertEqual(run.call_count, 3)
        self.assertEqual(run.call_args.args[0][:4], ['gh', 'api', '--method', 'GET'])
        self.assertIn('核验未完成', output.getvalue())
        self.assertNotIn('private-url', output.getvalue())

    def test_installation_token_denial_only_falls_back_for_public_upstream(self):
        error = subprocess.CalledProcessError(1, 'gh', stderr=b'Resource not accessible by integration')
        with patch.object(subprocess, 'check_output', side_effect=error), \
                patch.object(monitor.time, 'sleep'), \
                patch.object(monitor.urllib.request, 'urlopen', return_value=io.BytesIO(b'[]')) as get:
            self.assertEqual(monitor.api(monitor.UPSTREAM, 'commits'), [])
            with self.assertRaises(monitor.Incomplete):
                monitor.api(monitor.REPO, 'commits')
        get.assert_called_once_with('https://api.github.com/repos/jiaguoliang2022/guoapp/commits',
                                    timeout=45)

    def test_workflow_is_read_only_and_limited_to_private_ohos_branch(self):
        workflows = Path(__file__).resolve().parents[1] / '.github/workflows'

        def load(name):
            return yaml.load((workflows / name).read_text('utf-8'), Loader=yaml.BaseLoader)

        workflow = load('ohos-upstream.yml')
        self.assertEqual(workflow['permissions'], {'contents': 'read'})
        self.assertEqual(set(workflow['on']), {'schedule', 'workflow_dispatch'})
        self.assertEqual(workflow['on']['schedule'], [{'cron': '17 1 * * *'}])
        job = workflow['jobs']['check']
        build = load('ohos.yml')['jobs']['build']
        self.assertIn("github.repository == 'RongleXie/guoapp'", job['if'])
        self.assertIn("github.ref == 'refs/heads/feat/ohos-poc'", job['if'])
        self.assertNotIn('ENABLE_PRIVATE_BUILDS', job['if'])
        self.assertIn('ENABLE_PRIVATE_BUILDS', build['if'])
        checkout = next(step['uses'] for step in build['steps']
                        if step.get('uses', '').startswith('actions/checkout@'))
        self.assertEqual(job['steps'][0]['uses'], checkout)
        self.assertEqual(job['steps'][0]['with']['persist-credentials'], 'false')
        self.assertIn('--output "$GITHUB_STEP_SUMMARY"', job['steps'][-1]['run'])


if __name__ == '__main__':
    unittest.main()
