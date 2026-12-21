"""Verify unified private releases without GitHub writes."""
import base64
import copy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import private_release as release
import yaml

SHA = 'a' * 40
PRIVATE_SHA = 'b' * 40
UPSTREAM = 'c' * 40
VERSION = '2.5.67+261'
INFO = dict(sha=SHA, private_sha=PRIVATE_SHA, upstream=UPSTREAM, version=VERSION, tag='v2.5.67-261')
ENV = dict(GITHUB_SHA=SHA, GITHUB_REPOSITORY=release.PUBLIC,
           GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_REF='refs/heads/main',
           PRIVATE_SOURCE_SHA=PRIVATE_SHA)


class PrivateReleaseTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def source_git(self, *args):
        if args[0] == 'rev-parse':
            return SHA
        if args[-1] == SHA + ':pubspec.yaml':
            return f'version: {VERSION}'
        if args[-1] == SHA + ':CHANGELOG.md':
            return f'## {VERSION}\n- verified changelog item\n## 2.5.66+260\nold'
        return json.dumps(dict(upstream=release.UPSTREAM, version=VERSION, commit=UPSTREAM))

    def test_changelog_selects_exact_version_section(self):
        text = 'header\n## 2.5.66+260\nold\n## 2.5.67+261\n- TV focus fixes\n- desktop layout\n## 2.5.68+262\nnew'
        self.assertEqual(release.changelog(text, VERSION), '- TV focus fixes\n- desktop layout')
        self.assertIn(VERSION, release.changelog('## 2.5.66+260\nold', VERSION))

    def test_release_notes_include_changes_platforms_and_trace(self):
        info = dict(version='2.5.67+261', upstream='c' * 40,
                    private_sha='b' * 40, sha='a' * 40)
        meta = {'android_cert': 'd' * 64}
        notes = release.release_notes(info, meta, '- TV focus fixes', '12345')
        self.assertIn('## 更新内容', notes)
        self.assertIn('- TV focus fixes', notes)
        self.assertIn('## 平台与验证', notes)
        self.assertIn('## 构建追溯', notes)
        self.assertIn('https://github.com/RongleXie/guoapp-release/actions/runs/12345', notes)
        self.assertIn('## 安装与签名限制', notes)

    def test_context_version_target_and_guards(self):
        with patch.object(release, 'git', side_effect=self.source_git):
            self.assertEqual(release.context(ENV), INFO)
            for key, value in [('GITHUB_SHA', 'x'), ('GITHUB_REF', 'refs/heads/other'),
                               ('GITHUB_EVENT_NAME', 'pull_request'),
                               ('GITHUB_REPOSITORY', release.PRIVATE), ('PRIVATE_SOURCE_SHA', 'main')]:
                with self.subTest(key=key), self.assertRaises(SystemExit):
                    release.context({**ENV, key: value})

    def test_private_binding_and_ancestry(self):
        responses = [dict(full_name=release.PRIVATE, private=True),
                     dict(content=base64.b64encode(f'version: {VERSION}'.encode()).decode()),
                     dict(status='ahead', merge_base_commit=dict(sha=UPSTREAM))]
        with patch.dict(os.environ, GH_TOKEN='test-placeholder'), \
                patch.object(release, 'api', side_effect=responses) as api:
            release.private_source(INFO)
            self.assertIn(PRIVATE_SHA, api.call_args_list[1].args[0])
        for index, bad in [(0, dict(full_name=release.PRIVATE, private=False)),
                           (1, dict(content=base64.b64encode(b'version: 2.5.68+262').decode())),
                           (2, dict(status='diverged', merge_base_commit=dict(sha='d' * 40)))]:
            changed = copy.deepcopy(responses)
            changed[index] = bad
            with self.subTest(index=index), patch.dict(os.environ, GH_TOKEN='test-placeholder'), \
                    patch.object(release, 'api', side_effect=changed), self.assertRaises(SystemExit):
                release.private_source(INFO)
        with patch.dict(os.environ, GH_TOKEN=''), self.assertRaises(SystemExit):
            release.private_source(INFO)

    def fixture(self):
        app, ohos = self.root / 'app', self.root / 'ohos'
        app.mkdir()
        ohos.mkdir()
        for name in release.app_names(VERSION) | {'altstore.json'}:
            (app / name).write_bytes(name.encode())
        ipa = app / f'guoapp-{VERSION}-ios-unsigned.ipa'
        with zipfile.ZipFile(ipa, 'w') as archive:
            archive.writestr('Payload/Runner.app/Info.plist', plistlib.dumps(dict(
                CFBundleShortVersionString='2.5.67', CFBundleVersion='261',
                CFBundleIdentifier='com.guoapp.app')))
        (app / 'SHA256SUMS').write_bytes(release.checksum_bytes(
            {p.name: release.digest(p) for p in app.iterdir()}))
        with patch.dict(os.environ, ANDROID_CERT='d' * 64):
            release.app_metadata(INFO, app)
        for name in release.LICENSES | {release.HAP}:
            (ohos / name).write_bytes(name.encode())
        report = dict(gitCommit=SHA, sha256=release.digest(ohos / release.HAP),
                      identity=[release.BUNDLE, '2.5.67', 261], mode='release', hap=release.HAP,
                      signatureVerified=False, goVcsModified=False)
        (ohos / 'inventory.json').write_text(json.dumps(report), encoding='utf-8')
        (ohos / 'SHA256SUMS').write_bytes(release.checksum_bytes(
            {p.name: release.digest(p) for p in ohos.iterdir()}))
        return app, ohos

    def test_assemble_18_assets_private_altstore_and_checksums(self):
        app, ohos = self.fixture()
        out = self.root / 'all'
        release.assemble(INFO, app, ohos, out)
        self.assertEqual(len(list(out.iterdir())), 18)
        self.assertEqual({p.name for p in out.iterdir()}, release.asset_names(VERSION))
        release.verify_sums(out, {p.name: release.digest(p) for p in out.iterdir()})
        data = json.loads((out / 'altstore.json').read_bytes())
        self.assertIn('/RongleXie/guoapp/releases/download/v2.5.67-261/', data['sourceURL'])
        self.assertIn('/RongleXie/guoapp/releases/', data['apps'][0]['downloadURL'])
        self.assertNotIn(release.PUBLIC, json.dumps(data))
        with self.assertRaises(SystemExit):
            release.assemble(INFO, app, ohos, out)

    def test_mismatched_build_commit_or_version_blocks_assembly(self):
        app, ohos = self.fixture()
        for key, value in [('sha', 'e' * 40), ('version', '2.5.68+262'),
                           ('upstream', 'f' * 40), ('android_cert', '')]:
            path = app / 'build-metadata.json'
            original = path.read_bytes()
            data = json.loads(original)
            data[key] = value
            path.write_text(json.dumps(data))
            with self.subTest(key=key), self.assertRaises(SystemExit):
                release.assemble(INFO, app, ohos, self.root / 'all')
            path.write_bytes(original)

    def test_missing_or_tampered_platform_blocks_assembly(self):
        app, ohos = self.fixture()
        apk = next(app.glob('*.apk'))
        apk.write_bytes(b'tampered')
        with self.assertRaises(SystemExit):
            release.assemble(INFO, app, ohos, self.root / 'all')
        apk.unlink()
        with self.assertRaises(SystemExit):
            release.assemble(INFO, app, ohos, self.root / 'all')

    def test_ipa_embedded_identity_and_version_block_assembly_even_with_valid_checksums(self):
        app, ohos = self.fixture()
        ipa = app / f'guoapp-{VERSION}-ios-unsigned.ipa'
        metadata = dict(CFBundleShortVersionString='2.5.67', CFBundleVersion='261',
                        CFBundleIdentifier='com.guoapp.app')
        for key, value in [('CFBundleShortVersionString', '2.5.68'),
                           ('CFBundleVersion', '262'),
                           ('CFBundleIdentifier', 'com.other.application')]:
            with zipfile.ZipFile(ipa, 'w') as archive:
                archive.writestr('Payload/Runner.app/Info.plist',
                                 plistlib.dumps({**metadata, key: value}))
            (app / 'SHA256SUMS').write_bytes(release.checksum_bytes(
                {p.name: release.digest(p) for p in app.iterdir()
                 if p.name != 'build-metadata.json'}))
            with self.subTest(key=key), self.assertRaisesRegex(SystemExit, 'iOS package identity'):
                release.assemble(INFO, app, ohos, self.root / key)

    def test_hap_identity_source_and_unsigned_mode_checked(self):
        app, ohos = self.fixture()
        report = json.loads((ohos / 'inventory.json').read_bytes())
        for key, value in [('gitCommit', 'e' * 40), ('signatureVerified', True),
                           ('goVcsModified', True), ('mode', 'debug'),
                           ('identity', [release.BUNDLE, '2.5.66', 260]), ('sha256', 'f' * 64)]:
            with self.subTest(key=key), self.assertRaises(SystemExit):
                release.verify_inventory({**report, key: value}, INFO, report['sha256'])

    def archived_fixture(self):
        digests = {name: hashlib.sha256(name.encode()).hexdigest()
                   for name in release.asset_names(VERSION) - {'SHA256SUMS'}}
        digests['SHA256SUMS'] = hashlib.sha256(release.checksum_bytes(digests)).hexdigest()
        return dict(tag_name=INFO['tag'], target_commitish=PRIVATE_SHA, draft=False,
                    prerelease=False, assets=[dict(name=name, digest='sha256:' + value,
                    state='uploaded', size=1, id=index)
                    for index, (name, value) in enumerate(digests.items())]), digests

    def test_legacy_release_is_verified_without_binary_downloads(self):
        old, digests = self.archived_fixture()
        with patch.object(release, 'api') as api:
            self.assertEqual(release.archived(INFO, old, PRIVATE_SHA), digests)
            api.assert_not_called()
        self.assertFalse(release.archived(INFO, None, None))

    def test_conflicting_draft_target_incomplete_duplicate_and_tampered_rejected(self):
        old, _ = self.archived_fixture()
        for change in [dict(draft=True), dict(prerelease=True), dict(target_commitish=SHA),
                       dict(assets=old['assets'][:-1]), dict(assets=old['assets'] + [old['assets'][0]])]:
            with self.subTest(change=list(change)), self.assertRaises(SystemExit):
                release.archived(INFO, {**old, **change}, PRIVATE_SHA)
        bad = copy.deepcopy(old)
        bad['assets'][0]['digest'] = 'sha256:' + '0' * 64
        with patch.object(release, 'api', return_value=b'tampered'), self.assertRaises(SystemExit):
            release.archived(INFO, bad, PRIVATE_SHA)
        with self.assertRaises(SystemExit):
            release.archived(INFO, None, PRIVATE_SHA)

    def test_legacy_checksum_order_is_preserved_and_verified(self):
        old, digests = self.archived_fixture()
        data = ('\n'.join(reversed(release.checksum_bytes(digests).decode().splitlines())) + '\n').encode()
        sums = next(a for a in old['assets'] if a['name'] == 'SHA256SUMS')
        sums['digest'] = 'sha256:' + hashlib.sha256(data).hexdigest()
        with patch.object(release, 'api', return_value=data):
            self.assertTrue(release.archived(INFO, old, PRIVATE_SHA))

    def test_publish_uses_private_draft_then_verified_formal_release(self):
        app, ohos = self.fixture()
        out = self.root / 'all'
        release.assemble(INFO, app, ohos, out)
        digests = {p.name: release.digest(p) for p in out.iterdir()}
        draft = dict(id=12, tag_name=INFO['tag'], target_commitish=PRIVATE_SHA,
                     draft=True, prerelease=False, assets=[dict(name=name,
                     digest='sha256:' + value, state='uploaded', size=1)
                     for name, value in digests.items()])
        final = {**draft, 'draft': False}
        with patch.object(release, 'private_source'), \
                patch.object(release, 'git', side_effect=self.source_git), \
                patch.object(release, 'existing', side_effect=[None, draft, final]), \
                patch.object(release, 'releases', return_value=[dict(
                    tag_name='v2.5.68-262', draft=False, prerelease=False)]), \
                patch.object(release, 'tag_target', side_effect=[None, None, PRIVATE_SHA]), \
                patch.dict(os.environ, GITHUB_RUN_ID='123'), \
                patch.object(release.subprocess, 'run') as run:
            release.publish(INFO, out)
            create, publish = [call.args[0] for call in run.call_args_list]
            self.assertIn(release.PRIVATE, create)
            self.assertIn('--draft', create)
            self.assertIn('d' * 64, create[create.index('--notes') + 1])
            self.assertIn('verified changelog item', create[create.index('--notes') + 1])
            self.assertIn('draft=false', publish)
            self.assertIn('prerelease=false', publish)
            self.assertIn('make_latest=false', publish)

    def test_latest_uses_build_number_and_ignores_unrelated_or_unpublished_releases(self):
        items = [dict(tag_name=tag, draft=False, prerelease=False) for tag in
                 ('v2.5.66-260', 'ohos-v2.5.66+260-abcdef0', 'v99.0.0', 'vendor-library')]
        items += [dict(tag_name='v2.5.68-262', draft=True, prerelease=False),
                  dict(tag_name='v2.5.69-263', draft=False, prerelease=True)]
        with patch.object(release, 'releases', return_value=items):
            self.assertTrue(release.is_latest(INFO))
        for tag in ('v2.5.68-262', 'ohos-v2.5.68+262-abcdef0', INFO['tag']):
            with self.subTest(tag=tag), patch.object(release, 'releases', return_value=[
                    dict(tag_name=tag, draft=False, prerelease=False)]):
                self.assertFalse(release.is_latest(INFO))

    def test_public_altstore_url_blocks_publish_before_upload(self):
        app, ohos = self.fixture()
        out = self.root / 'all'
        release.assemble(INFO, app, ohos, out)
        path = out / 'altstore.json'
        data = json.loads(path.read_bytes())
        data['apps'][0]['versions'][0]['downloadURL'] = 'https://github.com/other/repo/releases/download/file'
        path.write_text(json.dumps(data), encoding='utf-8')
        (out / 'SHA256SUMS').write_bytes(release.checksum_bytes(
            {p.name: release.digest(p) for p in out.iterdir()}))
        with patch.object(release, 'private_source'), patch.object(release, 'existing', return_value=None), \
                patch.object(release, 'tag_target', return_value=None), \
                patch.object(release.subprocess, 'run') as run, self.assertRaises(SystemExit):
            release.publish(INFO, out)
        run.assert_not_called()

    def test_rerun_skips_publication_without_upload(self):
        old, _ = self.archived_fixture()
        with patch.object(release, 'private_source'), patch.object(release, 'existing', return_value=old), \
                patch.object(release, 'tag_target', return_value=PRIVATE_SHA), \
                patch.object(release.subprocess, 'run') as run:
            release.publish(INFO, self.root / 'not-required')
            run.assert_not_called()

    def test_workflow_requires_both_builds_and_limits_token_jobs(self):
        workflow = release.ROOT / '.github/workflows/private-release.yml'
        if not workflow.exists():
            self.skipTest('Public workflow is checked in the public checkout')
        data = yaml.load(workflow.read_text('utf-8'), Loader=yaml.BaseLoader)
        self.assertEqual(set(data['jobs']['assemble']['needs']), {'plan', 'clients', 'harmonyos'})
        self.assertIn('success()', data['jobs']['publish']['if'])
        self.assertIn("inputs.publish_release == true", data['jobs']['publish']['if'])
        self.assertIn('reuse_publish', data['jobs'])
        reuse = data['jobs']['reuse_publish']
        self.assertIn('actions/download-artifact@v4', json.dumps(reuse))
        self.assertIn('run-id', json.dumps(reuse))
        self.assertEqual(data['permissions']['actions'], 'read')
        self.assertEqual(set(data['jobs']['publish']['needs']), {'plan', 'clients', 'harmonyos', 'assemble'})
        for job in ('clients', 'harmonyos', 'assemble'):
            self.assertNotIn('PRIVATE_RELEASE_TOKEN', json.dumps(data['jobs'][job]))
        app = yaml.load((release.ROOT / '.github/workflows/build.yml').read_text('utf-8'), Loader=yaml.BaseLoader)
        self.assertIn('workflow_call', app['on'])
        self.assertIn('smoke-android', app['jobs']['verify']['needs'])
        self.assertIn('macos', app['jobs']['verify']['needs'])
        self.assertNotIn('release', app['jobs'])
        ohos = yaml.load((release.ROOT / '.github/workflows/ohos.yml').read_text('utf-8'), Loader=yaml.BaseLoader)
        self.assertNotIn('release', ohos['jobs'])


if __name__ == '__main__':
    unittest.main()
