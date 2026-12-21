import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from unittest.mock import patch

import app_archive as app
import yaml

SHA = 'a' * 40
ENV = {
    'GITHUB_EVENT_NAME': 'schedule', 'GITHUB_REF': 'refs/heads/feat/ohos-poc',
    'GITHUB_SHA': SHA, 'GH_REPO': app.gh.REPO, 'GITHUB_REPOSITORY': app.gh.REPO,
    'INPUT_RELEASE_TYPE': 'release', 'INPUT_PLATFORMS': 'android-mobile',
}


class AppArchiveTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.object(app.gh, 'git', side_effect=lambda *args:
                            SHA if args[0] == 'rev-parse' else 'version: 2.5.59+253'))
        self.api = stack.enter_context(patch.object(app.gh, 'api', return_value={'private': True}))
        self.info = app.plan(ENV)
        self.history = stack.enter_context(patch.object(app.gh, 'releases', return_value=[]))
        self.target = stack.enter_context(patch.object(app.gh, 'tag_target', return_value=None))

    def release(self, info):
        digests = {name: 'sha256:' + '1' * 64 for name in app.packages(info)}
        digests['SHA256SUMS'] = 'sha256:' + hashlib.sha256(app.checksums(digests)).hexdigest()
        return {
            'id': 42, 'tag_name': info['tag'], 'target_commitish': SHA, 'draft': False,
            'prerelease': info['release_type'] == 'pre-release',
            'assets': [{'name': n, 'size': 1, 'state': 'uploaded', 'digest': d}
                       for n, d in digests.items()],
        }

    def test_schedule_and_manual_are_isolated(self):
        self.assertEqual(self.info['tag'], f'app-pre-v2.5.59-253-{SHA}')
        self.assertEqual(len(app.packages(self.info)), 11)
        mobile = app.plan(dict(ENV, GITHUB_EVENT_NAME='workflow_dispatch'))
        self.assertEqual(mobile['tag'], f'app-v2.5.59-253-android-mobile-{SHA}')
        self.assertEqual(len(app.packages(mobile)), 3)
        self.assertEqual(mobile['suffix'], '')
        self.assertNotEqual(app.plan(dict(ENV, GITHUB_EVENT_NAME='workflow_dispatch',
                                          INPUT_PLATFORMS='all'))['tag'], self.info['tag'])

    def test_upstream_supplement_and_android_scope_are_rejected(self):
        for value in ('supplement',):
            with self.subTest(release_type=value), self.assertRaises(SystemExit):
                app.plan({**ENV, 'GITHUB_EVENT_NAME': 'workflow_dispatch',
                          'INPUT_RELEASE_TYPE': value})
        for value in ('android',):
            with self.subTest(platforms=value), self.assertRaises(SystemExit):
                app.plan({**ENV, 'GITHUB_EVENT_NAME': 'workflow_dispatch',
                          'INPUT_PLATFORMS': value})
        raw = (Path(__file__).resolve().parents[1] / '.github/workflows/build.yml').read_text('utf-8')
        self.assertNotIn('- supplement', raw)
        self.assertNotIn('- android\n', raw)

    def test_event_repository_branch_and_commit_guards(self):
        for key, value in [('GITHUB_EVENT_NAME', 'push'), ('GITHUB_REF', 'refs/heads/main'),
                           ('GH_REPO', 'another/repo'), ('GITHUB_SHA', 'b' * 40)]:
            with self.subTest(key=key), self.assertRaises(SystemExit):
                app.plan({**ENV, key: value})
        self.api.return_value = {'private': False}
        with self.assertRaises(SystemExit):
            app.plan(ENV)

    def test_dry_run_cannot_build_or_publish(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(sys, 'argv', ['app', 'plan']):
            output = Path(temp) / 'out'
            with patch.dict(os.environ, **ENV, PLAN_ONLY='true', GITHUB_OUTPUT=str(output),
                            GITHUB_STEP_SUMMARY=str(Path(temp) / 'summary')):
                app.main()
                self.assertIn('should_build=false', output.read_text('utf-8').splitlines())
                with self.assertRaises(SystemExit):
                    app.publish(self.info)

    def test_remote_errors_do_not_count_as_missing(self):
        self.history.side_effect = subprocess.CalledProcessError(1, 'gh')
        with self.assertRaises(subprocess.CalledProcessError):
            app.archived(self.info)

    def test_skip_only_complete_archives(self):
        self.assertFalse(app.archived(self.info))
        self.target.return_value = SHA
        with self.assertRaises(SystemExit):
            app.archived(self.info)
        release = self.release(self.info)
        self.history.return_value = [release]
        self.assertTrue(app.archived(self.info))
        for change in [{'draft': True}, {'prerelease': False}, {'target_commitish': 'b' * 40},
                       {'assets': release['assets'][:-1]}]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                app.validate(self.info, {**release, **change}, SHA)
        with self.assertRaises(SystemExit):
            app.validate(self.info, release, 'b' * 40)
        release['assets'][0]['digest'] = 'sha256:' + '0' * 64
        with self.assertRaises(SystemExit):
            app.archived(self.info)

    def test_only_fresh_verified_draft_can_be_published_without_latest(self):
        published = self.release(self.info)
        draft = dict(published, draft=True, prerelease=False)
        self.history.return_value = [draft]
        self.target.side_effect = [None, SHA]
        self.api.return_value = published
        digests = {a['name']: a['digest'] for a in published['assets']}
        with patch.dict(os.environ, EXPECTED_TAG=self.info['tag'], PLAN_ONLY='false',
                        ANDROID_CERT='1' * 64, GITHUB_RUN_ID='1'), \
                patch.object(app, 'prepare_files', return_value=([], digests, 'changes')), \
                patch.object(app.gh, 'create_draft') as create, patch('subprocess.run') as run:
            app.publish(self.info)
            create.assert_called_once()
            run.assert_called_once()
            self.assertIn('make_latest=false', run.call_args.args[0])
            self.assertIn('prerelease=true', run.call_args.args[0])
            self.assertIn(f'repos/{app.gh.REPO}/releases/42', run.call_args.args[0])

    def test_no_external_notifications_or_rolling_release(self):
        raw = (app.gh.ROOT / '.github/workflows/build.yml').read_text('utf-8')
        jobs = yaml.safe_load(raw)['jobs']
        self.assertNotIn('release', jobs)
        self.assertIn("vars.ENABLE_PRIVATE_BUILDS == 'true'", jobs['prepare']['if'])
        self.assertIn("github.event_name == 'workflow_dispatch'", jobs['prepare']['if'])
        for forbidden in ('--clobber', 'delete-asset', 'git push', 'TELEGRAM_BOT_TOKEN',
                          'SYNC_TOKEN', 'app-pre-release', '--force'):
            self.assertNotIn(forbidden, raw)
        for name, job in jobs.items():
            if name != 'prepare':
                self.assertIn("needs.prepare.outputs.should_build == 'true'", job['if'])
            for step in job['steps']:
                uses = step.get('uses', 'actions/')
                if not uses.startswith('actions/'):
                    self.assertRegex(uses, '@[a-f0-9]{40}$')


if __name__ == '__main__':
    unittest.main()
