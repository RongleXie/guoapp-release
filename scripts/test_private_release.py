"""Verify unified private releases without GitHub writes."""
import base64
import copy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import private_release as release
from ohos_diagnostics import APP_LIBRARY, PIP_MARKER
import yaml

SHA = 'a' * 40
WORKFLOW_SHA = 'e' * 40
PRIVATE_SHA = 'b' * 40
UPSTREAM = 'c' * 40
VERSION = '2.5.67+261'
INFO = dict(sha=SHA, private_sha=PRIVATE_SHA, upstream=UPSTREAM, version=VERSION, tag='v2.5.67-261')
ENV = dict(GITHUB_SHA=SHA, GITHUB_REPOSITORY=release.PUBLIC,
           GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_REF='refs/heads/main',
           PRIVATE_SOURCE_SHA=PRIVATE_SHA, PUBLISH_RELEASE='true')
REUSE_ENV = dict(ENV, GITHUB_SHA=WORKFLOW_SHA, REUSED_PUBLIC_SHA=SHA, VERIFIED_RUN_ID='321')
SOURCE = dict(upstream=release.UPSTREAM, version=VERSION, commit=UPSTREAM,
              private=dict(repository=release.PRIVATE, branch='feat/ohos-poc', commit=PRIVATE_SHA))


class PrivateReleaseTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.head = SHA
        self.sources = {SHA: SOURCE, WORKFLOW_SHA: SOURCE}

    def source_git(self, *args):
        if args[0] == 'rev-parse':
            return self.head
        if args[0] == 'diff':
            return getattr(self, 'changed', 'scripts/private_release.py\0CHANGELOG.md\0')
        if args[0] == 'cat-file':
            if args[-1] not in self.sources:
                raise subprocess.CalledProcessError(1, args)
            return 'commit'
        sha, path = args[-1].split(':')
        if path == 'pubspec.yaml':
            return f'version: {VERSION}'
        if path == 'CHANGELOG.md':
            if sha == WORKFLOW_SHA:
                return f'## {VERSION}\n- later workflow notes'
            return f'## {VERSION}\n- verified changelog item\n## 2.5.66+260\nold'
        self.assertEqual(path, 'PUBLIC_SOURCE.json')
        return json.dumps(self.sources[sha])

    def test_changelog_selects_exact_version_section(self):
        text = 'header\n## 2.5.66+260\nold\n## 2.5.67+261\n- TV focus fixes\n- desktop layout\n## 2.5.68+262\nnew'
        self.assertEqual(release.changelog(text, VERSION), '- TV focus fixes\n- desktop layout')
        for bad in ['## 2.5.66+260\nold', f'## {VERSION}\n  \n## 2.5.66+260\nold', text + '\n' + text]:
            with self.subTest(bad=bad), self.assertRaisesRegex(SystemExit, 'CHANGELOG.md'):
                release.changelog(bad, VERSION)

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
                               ('GITHUB_EVENT_NAME', 'pull_request'), ('GITHUB_EVENT_NAME', 'push'),
                               ('GITHUB_REPOSITORY', release.PRIVATE), ('PRIVATE_SOURCE_SHA', 'main')]:
                with self.subTest(key=key), self.assertRaises(SystemExit):
                    release.context({**ENV, key: value})

    def test_manifest_requires_reviewed_private_repository_branch_commit_and_upstream(self):
        bad_private = [None, {}, dict(SOURCE['private'], repository=release.PUBLIC),
                       dict(SOURCE['private'], branch='main'), dict(SOURCE['private'], commit='abc'),
                       dict(SOURCE['private'], commit=123)]
        for bad in [dict(SOURCE, private=item) for item in bad_private] + [
                dict(SOURCE, upstream=release.PRIVATE), dict(SOURCE, version='2.5.68+262'),
                dict(SOURCE, commit='abc'), None]:
            self.sources[SHA] = bad
            with self.subTest(bad=bad), patch.object(release, 'git', side_effect=self.source_git), \
                    self.assertRaises(SystemExit):
                release.context(ENV)

    def test_verification_uses_manifest_even_with_missing_or_stale_variable_without_private_access(self):
        for stale in [None, 'main', 'd' * 40]:
            env = dict(ENV, GITHUB_EVENT_NAME='push', PUBLISH_RELEASE='false',
                       GITHUB_OUTPUT=str(self.root / 'outputs'))
            if stale is None:
                del env['PRIVATE_SOURCE_SHA']
            else:
                env['PRIVATE_SOURCE_SHA'] = stale
            with self.subTest(stale=stale), patch.dict(os.environ, env, clear=True), \
                    patch.object(release, 'git', side_effect=self.source_git), \
                    patch.object(release, 'api') as api, patch.object(sys, 'argv', ['release', 'plan']):
                release.main()
                api.assert_not_called()
                self.assertIn('private_sha=' + PRIVATE_SHA, (self.root / 'outputs').read_text('utf-8'))
                del os.environ['PUBLISH_RELEASE']
                self.assertEqual(release.context(os.environ), INFO)

    def test_same_version_wrong_private_commit_stops_plan_and_publish_before_private_access(self):
        for pin in ['', 'd' * 40]:
            env = dict(ENV, PRIVATE_SOURCE_SHA=pin, GH_TOKEN='test-placeholder')
            for command in ('plan', 'publish'):
                with self.subTest(pin=pin, command=command), patch.dict(os.environ, env, clear=True), \
                        patch.object(release, 'git', side_effect=self.source_git), \
                        patch.object(sys, 'argv', ['release', command]), patch.object(release, 'api') as api, \
                        self.assertRaisesRegex(SystemExit, 'PRIVATE_SOURCE_SHA'):
                    release.main()
                api.assert_not_called()
        with patch.dict(os.environ, dict(ENV, GH_TOKEN='test-placeholder'), clear=True), \
                patch.object(release, 'git', side_effect=self.source_git), \
                patch.object(release, 'api') as api, self.assertRaisesRegex(SystemExit, 'reviewed'):
            release.publish(dict(INFO, private_sha='d' * 40), self.root)
        api.assert_not_called()

    def test_reuse_rejects_changes_to_source_even_with_identical_manifest(self):
        self.head = WORKFLOW_SHA
        with patch.object(release, 'git', side_effect=self.source_git):
            for name in ('lib/main.dart', '.github/workflows/build.yml', 'scripts/build_ohos.py'):
                self.changed = 'docs/private-release.md\0' + name + '\0'
                with self.subTest(name=name), self.assertRaisesRegex(SystemExit, 'build inputs'):
                    release.context(REUSE_ENV)

    def test_reuse_requires_event_checkout_and_same_reviewed_source(self):
        with patch.object(release, 'git', side_effect=self.source_git):
            with self.assertRaisesRegex(SystemExit, 'event commit'):
                release.context(REUSE_ENV)
            self.head = WORKFLOW_SHA
            self.assertEqual(release.context(REUSE_ENV), INFO)
            for changes in [dict(PUBLISH_RELEASE='false'), dict(REUSED_PUBLIC_SHA='abc'),
                            dict(REUSED_PUBLIC_SHA='d' * 40)]:
                with self.subTest(changes=changes), self.assertRaises(SystemExit):
                    release.context({**REUSE_ENV, **changes})
            for changes in [dict(commit='d' * 40), dict(private=dict(SOURCE['private'], commit='d' * 40))]:
                self.sources[WORKFLOW_SHA] = {**SOURCE, **changes}
                with self.subTest(changes=changes), self.assertRaisesRegex(SystemExit, 'snapshot'):
                    release.context(REUSE_ENV)

    @patch.dict(os.environ, dict(ENV, GH_TOKEN='test-placeholder'), clear=True)
    @patch.object(release, 'git')
    def test_private_binding_and_ancestry(self, git):
        git.side_effect = self.source_git
        responses = [dict(full_name=release.PRIVATE, private=True),
                     dict(content=base64.b64encode(f'version: {VERSION}'.encode()).decode()),
                     dict(status='ahead', merge_base_commit=dict(sha=UPSTREAM)),
                     dict(status='ahead', merge_base_commit=dict(sha=PRIVATE_SHA))]
        with patch.object(release, 'api', side_effect=responses) as api:
            release.private_source(INFO)
            self.assertIn(PRIVATE_SHA, api.call_args_list[1].args[0])
            self.assertEqual(api.call_args_list[3].args[0], f'compare/{PRIVATE_SHA}...feat%2Fohos-poc')
        for index, bad in [(0, dict(full_name=release.PRIVATE, private=False)),
                           (0, dict(full_name=release.PUBLIC, private=True)),
                           (1, dict(content=base64.b64encode(b'version: 2.5.68+262').decode())),
                           (2, dict(status='diverged', merge_base_commit=dict(sha='d' * 40))),
                           (3, dict(status='ahead', merge_base_commit=dict(sha='d' * 40))),
                           (3, dict(status='behind', merge_base_commit=dict(sha=PRIVATE_SHA)))]:
            changed = copy.deepcopy(responses)
            changed[index] = bad
            with self.subTest(index=index), patch.object(release, 'api', side_effect=changed), \
                    self.assertRaises(SystemExit):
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
        with zipfile.ZipFile(ohos / release.HAP, 'w') as archive:
            archive.writestr('libs/arm64-v8a/libapp.so', b'app')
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
        self.assertIn('/RongleXie/guoapp/' + PRIVATE_SHA + '/', data['iconURL'])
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

    def test_diagnostic_packages_and_mismatched_reports_cannot_be_assembled(self):
        app, ohos = self.fixture()
        path = ohos / 'inventory.json'
        report = json.loads(path.read_bytes())
        for binary, field in ((PIP_MARKER, None),
                              (PIP_MARKER, {'ohosPipRestoreMarker': False}),
                              (PIP_MARKER, {'ohosPipRestoreMarker': True}),
                              (b'app', {'ohosPipRestoreMarker': True}),
                              (b'app', {'ohosPipRestoreMarker': 0})):
            with self.subTest(binary=binary, field=field):
                with zipfile.ZipFile(ohos / release.HAP, 'w') as archive:
                    archive.writestr(APP_LIBRARY, binary)
                changed = dict(report, sha256=release.digest(ohos / release.HAP))
                if field is not None:
                    changed['diagnostics'] = field
                path.write_text(json.dumps(changed), encoding='utf-8')
                (ohos / 'SHA256SUMS').write_bytes(release.checksum_bytes(
                    {p.name: release.digest(p) for p in ohos.iterdir() if p.name != 'SHA256SUMS'}))
                with self.assertRaisesRegex(SystemExit, 'diagnostic'):
                    release.assemble(INFO, app, ohos, self.root / 'blocked')
                self.assertFalse((self.root / 'blocked').exists())

    def test_publish_rechecks_actual_binary_despite_a_false_diagnostic_report(self):
        app, ohos = self.fixture()
        output = self.root / 'all'
        release.assemble(INFO, app, ohos, output)
        hap = output / f'guoapp-{VERSION}-ohos-arm64-unsigned.hap'
        with zipfile.ZipFile(hap, 'w') as archive:
            archive.writestr(APP_LIBRARY, PIP_MARKER)
        report_path = output / 'ohos-inventory.json'
        report = json.loads(report_path.read_bytes())
        report.update(sha256=release.digest(hap), diagnostics={'ohosPipRestoreMarker': False})
        report_path.write_text(json.dumps(report), encoding='utf-8')
        (output / 'SHA256SUMS').write_bytes(release.checksum_bytes(
            {p.name: release.digest(p) for p in output.iterdir() if p.name != 'SHA256SUMS'}))
        with (patch.object(release, 'private_source'),
              patch.object(release, 'existing', return_value=None),
              patch.object(release, 'tag_target', return_value=None),
              patch.object(release, 'api') as api,
              self.assertRaisesRegex(SystemExit, 'diagnostic')):
            release.publish(INFO, output)
        api.assert_not_called()

    def test_public_ohos_diagnostics_are_opt_in_and_keep_the_default_artifact_name(self):
        if not (release.ROOT / '.github/workflows/private-release.yml').exists():
            self.skipTest('Public workflow is checked in the public checkout')
        data = yaml.load((release.ROOT / '.github/workflows/ohos.yml').read_text('utf-8'),
                         Loader=yaml.BaseLoader)
        option = data['on']['workflow_dispatch']['inputs']['pip_diagnostics']
        self.assertEqual(option['type'], 'boolean')
        self.assertEqual(option['default'], 'false')
        job = data['jobs']['build']
        self.assertIn('inputs.pip_diagnostics == true', job['env']['OHOS_PIP_DIAGNOSTICS'])
        preview = next(step for step in job['steps'] if step.get('id') == 'preview')
        for guard in ('workflow_dispatch', 'refs/heads/public/ohos-pip-lifecycle',
                      'RongleXie/guoapp-release', "suffix=''", "suffix='-pip-diagnostics'"):
            self.assertIn(guard, preview['run'])
        candidate = next(step for step in job['steps'] if step.get('name') == 'Verify all seven unsigned preview assets')
        self.assertIn('--allow-pip-diagnostics', candidate['run'])
        self.assertIn('OHOS_PIP_DIAGNOSTICS', candidate['run'])
        upload = next(step for step in job['steps'] if step.get('uses', '').startswith('actions/upload-artifact@'))
        self.assertEqual(upload['with']['name'],
                         'guoapp-ohos-arm64-${{ github.sha }}${{ steps.preview.outputs.artifact_suffix }}')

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

    def test_reuse_publishes_candidate_notes_and_both_runs_via_verified_private_draft(self):
        app, ohos = self.fixture()
        out = self.root / 'all'
        release.assemble(INFO, app, ohos, out)
        digests = {p.name: release.digest(p) for p in out.iterdir()}
        draft = dict(id=12, tag_name=INFO['tag'], target_commitish=PRIVATE_SHA,
                     draft=True, prerelease=False, assets=[dict(name=name,
                     digest='sha256:' + value, state='uploaded', size=1)
                     for name, value in digests.items()])
        final = {**draft, 'draft': False}
        self.head = WORKFLOW_SHA
        with patch.object(release, 'private_source'), \
                patch.object(release, 'git', side_effect=self.source_git), \
                patch.object(release, 'existing', side_effect=[None, draft, final]), \
                patch.object(release, 'releases', return_value=[dict(
                    tag_name='v2.5.68-262', draft=False, prerelease=False)]), \
                patch.object(release, 'tag_target', side_effect=[None, None, PRIVATE_SHA]), \
                patch.dict(os.environ, dict(REUSE_ENV, GITHUB_RUN_ID='123'), clear=True), \
                patch.object(sys, 'argv', ['release', 'publish', '--output', str(out)]), \
                patch.object(release.subprocess, 'run') as run:
            release.main()
            create, publish = [call.args[0] for call in run.call_args_list]
            self.assertIn(release.PRIVATE, create)
            self.assertIn('--draft', create)
            notes = create[create.index('--notes') + 1]
            self.assertIn('d' * 64, notes)
            self.assertIn('verified changelog item', notes)
            self.assertNotIn('later workflow notes', notes)
            self.assertIn('/actions/runs/321', notes)
            self.assertIn('/actions/runs/123', notes)
            self.assertIn(SHA, notes)
            self.assertNotIn(WORKFLOW_SHA, notes)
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

    def test_plan_skips_existing_release_before_builds_or_fresh_notes(self):
        old, _ = self.archived_fixture()
        outputs = self.root / 'outputs'
        self.head = WORKFLOW_SHA
        with patch.dict(os.environ, dict(REUSE_ENV, GITHUB_OUTPUT=str(outputs)), clear=True), \
                patch.object(release, 'git', side_effect=self.source_git), \
                patch.object(sys, 'argv', ['release', 'plan']), patch.object(release, 'private_source') as check, \
                patch.object(release, 'existing', return_value=old), \
                patch.object(release, 'tag_target', return_value=PRIVATE_SHA), \
                patch.object(release, 'snapshot_changes') as notes:
            release.main()
        check.assert_called_once_with(INFO)
        notes.assert_not_called()
        self.assertIn('should_build=false', outputs.read_text('utf-8'))

    def test_workflow_requires_both_builds_and_limits_token_jobs(self):
        workflow = release.ROOT / '.github/workflows/private-release.yml'
        if not workflow.exists():
            self.skipTest('Public workflow is checked in the public checkout')
        data = yaml.load(workflow.read_text('utf-8'), Loader=yaml.BaseLoader)
        inputs = data['on']['workflow_dispatch']['inputs']
        for name in ('verified_run_id', 'verified_public_sha', 'verified_artifact'):
            self.assertEqual(inputs[name]['type'], 'string')
        self.assertEqual(set(data['jobs']['assemble']['needs']), {'plan', 'clients', 'harmonyos'})
        self.assertIn('success()', data['jobs']['publish']['if'])
        self.assertIn("inputs.publish_release == true", data['jobs']['publish']['if'])
        self.assertIn('reuse_publish', data['jobs'])
        reuse = data['jobs']['reuse_publish']
        self.assertIn("needs.plan.outputs.reuse == 'true'", reuse['if'])
        self.assertIn('inputs.publish_release == true', reuse['if'])
        self.assertIn('python -B scripts/verified_candidate.py download', json.dumps(reuse))
        self.assertNotIn('actions/download-artifact', json.dumps(reuse))
        self.assertIn('VERIFIED_RUN_ID', json.dumps(data))
        self.assertIn('REUSED_PUBLIC_SHA', json.dumps(data))
        for job in ('clients', 'harmonyos', 'assemble', 'publish'):
            self.assertIn("needs.plan.outputs.reuse == 'false'", data['jobs'][job]['if'])
        downloads = [step['with'] for step in data['jobs']['assemble']['steps']
                     if step.get('uses', '').startswith('actions/download-artifact@')]
        self.assertEqual({step['name'] for step in downloads},
                         {'verified-app-${{ github.sha }}', 'guoapp-ohos-arm64-${{ github.sha }}'})
        self.assertTrue(all('run-id' not in step for step in downloads))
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
