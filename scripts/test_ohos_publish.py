"""Exercise HarmonyOS release decisions without calling GitHub."""
import hashlib
import json
import os
import unittest
from typing import Any
from unittest.mock import patch

import ohos_publish as publish


PREVIOUS = '2.5.55+249'
CURRENT = '2.5.56+250'
COMMIT = 'a' * 40
UPSTREAM = 'b' * 40
DIGEST = 'c' * 64


class PublishTest(unittest.TestCase):
    def test_version_comes_from_manifest(self):
        version = publish.parse_version(f'name: guoapp\nversion: {CURRENT}\n')
        self.assertEqual(version, CURRENT)
        self.assertEqual(publish.version_code(version), 250)
        for text in ('name: guoapp', 'version: 2.5.56', 'version: 2.5.56+250-extra'):
            with self.subTest(text=text), self.assertRaises(SystemExit):
                publish.parse_version(text)

    def test_push_requires_new_upstream_version(self):
        self.assertTrue(publish.should_publish('push', PREVIOUS, CURRENT, CURRENT, False))
        for before, current, upstream in [
            (None, CURRENT, CURRENT),
            (CURRENT, CURRENT, CURRENT),
            (CURRENT, PREVIOUS, PREVIOUS),
            (PREVIOUS, CURRENT, PREVIOUS),
            (PREVIOUS, '2.5.56+249', '2.5.56+249'),
        ]:
            with self.subTest(before=before, current=current, upstream=upstream):
                self.assertFalse(publish.should_publish('push', before, current, upstream, False))

    def test_manual_fix_requires_opt_in(self):
        event = 'workflow_dispatch'
        self.assertFalse(publish.should_publish(event, None, CURRENT, CURRENT, False))
        self.assertTrue(publish.should_publish(event, None, CURRENT, CURRENT, True))

    def test_chinese_notes_select_exact_version_and_identify_build(self):
        log = '## 2.5.56+2500\n未来版本\n## 2.5.56+250\n\n- 保留刷新前的数据\n\n## 2.5.55+249\n旧版'
        changes = publish.changelog(log, CURRENT)
        self.assertEqual(changes.strip(), '- 保留刷新前的数据')
        timestamp = '2026-12-15T08:00:00Z'
        notes = publish.release_notes(CURRENT, UPSTREAM, COMMIT, '123', timestamp,
                                      DIGEST, changes, '补充说明')
        for value in (CURRENT, UPSTREAM, COMMIT, 'actions/runs/123', timestamp, DIGEST,
                      changes, '补充说明', '未签名'):
            self.assertIn(value, notes)

    def test_latest_never_moves_backwards(self):
        history = [
            {'tag_name': 'unrelated'},
            {'tag_name': 'ohos-v2.5.58+252-ccccccc', 'draft': True},
            {'tag_name': 'ohos-v2.5.57+251-bbbbbbb', 'prerelease': True},
            {'tag_name': 'ohos-v2.5.55+249-aaaaaaa'},
        ]
        self.assertTrue(publish.is_latest(CURRENT, history))
        self.assertFalse(publish.is_latest(PREVIOUS, history))
        self.assertFalse(publish.is_latest('2.5.54+248', history))


class ExistingReleaseTest(unittest.TestCase):
    def setUp(self):
        self.assets: list[dict[str, Any]] = [
            dict(name=name, state='uploaded', size=100, digest='sha256:' + DIGEST)
            for name in ('guoapp-release-unsigned.hap', 'SHA256SUMS', 'inventory.json',
                         'Flutter-NOTICES.txt', 'Emoji-LICENSE.txt', 'LICENSE', 'GO-LICENSE')
        ]
        self.release = dict(target_commitish=COMMIT, draft=False, prerelease=False,
                            assets=self.assets)

    def test_skip_only_complete_release_for_same_commit(self):
        self.assertFalse(publish.check_existing(None, None, COMMIT))
        self.assertTrue(publish.check_existing(self.release, COMMIT, COMMIT))

    def test_repeat_checks_original_archive_without_writing(self):
        tag = 'ohos-v2.5.56+250-aaaaaaa'
        self.release['tag_name'] = tag
        info = dict(publish='true', tag=tag, version=CURRENT, commit=COMMIT)
        files = {a['name']: a for a in self.assets}
        report = json.dumps(dict(gitCommit=COMMIT, sha256=DIGEST,
                                 identity=[publish.BUNDLE, '2.5.56', 250])).encode()
        files['inventory.json'].update(id=1, digest='sha256:' + hashlib.sha256(report).hexdigest())
        checks = ''.join(f"{a['digest'][7:]}  {a['name']}\n"
                         for a in self.assets if a['name'] != 'SHA256SUMS').encode()
        files['SHA256SUMS'].update(id=2, digest='sha256:' + hashlib.sha256(checks).hexdigest())
        with (patch.dict(os.environ, GH_REPO=publish.REPO),
              patch.object(publish, 'api', return_value={'private': True}),
              patch.object(publish, 'tag_target', return_value=COMMIT),
              patch.object(publish, 'releases', return_value=[self.release]),
              patch.object(publish.subprocess, 'check_output', side_effect=[checks, report, checks]) as read,
              patch.object(publish.subprocess, 'run') as write):
            publish.publish(info)
            self.assertEqual(read.call_count, 2)
            files[publish.HAP]['digest'] = 'sha256:' + 'd' * 64
            with self.assertRaises(SystemExit):
                publish.publish(info)
            write.assert_not_called()

    def test_orphan_tag_or_conflicting_release_rejected(self):
        for release, target in [
            (None, COMMIT), (self.release, None), (self.release, UPSTREAM),
            (dict(self.release, target_commitish=UPSTREAM), COMMIT),
            (dict(self.release, draft=True), COMMIT),
            (dict(self.release, prerelease=True), COMMIT),
        ]:
            with self.subTest(target=target, release=release), self.assertRaises(SystemExit):
                publish.check_existing(release, target, COMMIT)

    def test_incomplete_or_damaged_attachments_rejected(self):
        for field, value in [('state', 'started'), ('size', 0), ('digest', 'sha256:bad'),
                             ('name', 'LICENSE')]:
            with self.subTest(field=field), self.assertRaises(SystemExit):
                assets = [dict(self.assets[0], **{field: value}), *self.assets[1:]]
                publish.check_existing(dict(self.release, assets=assets), COMMIT, COMMIT)
        with self.assertRaises(SystemExit):
            publish.check_existing(dict(self.release, assets=self.assets[1:]), COMMIT, COMMIT)


if __name__ == '__main__':
    unittest.main()
