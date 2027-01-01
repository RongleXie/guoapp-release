"""Exercise public HarmonyOS release decisions without calling GitHub."""
import os, subprocess, unittest
from unittest.mock import patch
import ohos_publish as publish
CURRENT='2.5.67+261'; COMMIT='a'*40; UPSTREAM='5e2d430f2d23806739fae308854d63b5e40d4451'; DIGEST='c'*64
ENV={'GITHUB_EVENT_NAME':'workflow_dispatch','GITHUB_REF':'refs/heads/main','GITHUB_SHA':COMMIT,'GH_REPO':publish.REPO,'GITHUB_REPOSITORY':publish.REPO}
class SnapshotTest(unittest.TestCase):
    def setUp(self):
        self.git=patch.object(publish,'git',side_effect=lambda *a: COMMIT if a[0]=='rev-parse' else (f'version: {CURRENT}' if 'pubspec.yaml' in a[0] else '{"upstream":"jiaguoliang2022/guoapp","commit":"'+UPSTREAM+'","version":"'+CURRENT+'"}')); self.git.start(); self.addCleanup(self.git.stop)
        self.api=patch.object(publish,'api',return_value={'full_name':publish.REPO,'private':False,'visibility':'public'}); self.api.start(); self.addCleanup(self.api.stop)
        self.up=patch.object(publish,'upstream_version',return_value=CURRENT); self.up.start(); self.addCleanup(self.up.stop)
    def test_snapshot_and_tag(self):
        self.assertEqual(publish.snapshot(ENV),(COMMIT,CURRENT,UPSTREAM))
        self.assertTrue(publish.snapshot(ENV)[1]=='2.5.67+261')
    def test_guards(self):
        for k,v in [('GITHUB_EVENT_NAME','schedule'),('GITHUB_REF','refs/heads/feat/ohos-poc'),('GH_REPO','another/repo')]:
            with self.subTest(k=k), self.assertRaises(SystemExit): publish.snapshot({**ENV,k:v})
        with patch.object(publish,'api',return_value={'full_name':publish.REPO,'private':True,'visibility':'private'}):
            with self.assertRaises(SystemExit): publish.snapshot(ENV)
    def test_confirmation(self):
        with patch.dict(os.environ,PUBLISH_RELEASE='false'):
            with self.assertRaises(SystemExit): publish.require_confirmation('ohos-pre-x')
        with patch.dict(os.environ,PUBLISH_RELEASE='true',EXPECTED_TAG='ohos-pre-x'): publish.require_confirmation('ohos-pre-x')

    def test_playback_preview_allows_only_manual_runs(self):
        env = {**ENV, 'GITHUB_REF': 'refs/heads/public/ohos-playback-init'}
        self.assertEqual(publish.snapshot(env), (COMMIT, CURRENT, UPSTREAM))
        with self.assertRaises(SystemExit):
            publish.snapshot({**env, 'GITHUB_EVENT_NAME': 'push'})

    def test_main_preserves_push_and_manual_runs(self):
        for event in ('push', 'workflow_dispatch'):
            with self.subTest(event=event):
                self.assertEqual(publish.snapshot({**ENV, 'GITHUB_EVENT_NAME': event}),
                                 (COMMIT, CURRENT, UPSTREAM))

    def test_other_branches_and_tags_are_rejected(self):
        refs = ('refs/heads/feature', 'refs/heads/public/other',
                'refs/heads/public/ohos-playback-init-extra',
                'refs/tags/main', 'refs/tags/public/ohos-playback-init',
                'refs/pull/1/merge', '')
        for event in ('push', 'workflow_dispatch'):
            for ref in refs:
                with self.subTest(event=event, ref=ref), self.assertRaises(SystemExit):
                    publish.snapshot({**ENV, 'GITHUB_EVENT_NAME': event, 'GITHUB_REF': ref})

    def test_other_events_are_rejected_on_allowed_branches(self):
        for event in ('schedule', 'pull_request', 'pull_request_target', 'workflow_call', ''):
            for ref in ('refs/heads/main', 'refs/heads/public/ohos-playback-init'):
                with self.subTest(event=event, ref=ref), self.assertRaises(SystemExit):
                    publish.snapshot({**ENV, 'GITHUB_EVENT_NAME': event, 'GITHUB_REF': ref})

    def test_playback_preview_preserves_provenance_checks(self):
        env = {**ENV, 'GITHUB_REF': 'refs/heads/public/ohos-playback-init'}
        for key, value in (('GITHUB_REPOSITORY', 'other/repo'), ('GH_REPO', 'other/repo'),
                           ('GITHUB_SHA', 'a' * 39), ('GITHUB_SHA', 'A' * 40)):
            with self.subTest(key=key, value=value), self.assertRaises(SystemExit):
                publish.snapshot({**env, key: value})
        with patch.object(publish, 'git', return_value='b' * 40):
            with self.assertRaises(SystemExit):
                publish.snapshot(env)
        for field, value in (('full_name', 'other/repo'), ('private', True),
                             ('visibility', 'private')):
            repo = {'full_name': publish.REPO, 'private': False, 'visibility': 'public'}
            with self.subTest(field=field), \
                    patch.object(publish, 'api', return_value={**repo, field: value}):
                with self.assertRaises(SystemExit):
                    publish.snapshot(env)
        with patch.object(publish, 'upstream_version', return_value='9.9.9+999'):
            with self.assertRaises(SystemExit):
                publish.snapshot(env)

class PublishTest(unittest.TestCase):
    def test_upstream_version_uses_optional_workflow_token(self):
        class Response:
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def read(self): return f'version: {CURRENT}\n'.encode()

        with patch.dict(os.environ, {'GH_TOKEN': 'test-token'}), \
                patch.object(publish.urllib.request, 'urlopen', return_value=Response()) as open_url:
            self.assertEqual(publish.upstream_version(UPSTREAM), CURRENT)
        request = open_url.call_args.args[0]
        self.assertEqual(request.get_header('Authorization'), 'Bearer test-token')
        with patch.dict(os.environ, {'GH_TOKEN': ''}), \
                patch.object(publish.urllib.request, 'urlopen', return_value=Response()) as open_url:
            self.assertEqual(publish.upstream_version(UPSTREAM), CURRENT)
        self.assertIsNone(open_url.call_args.args[0].get_header('Authorization'))

    def test_version_and_notes(self):
        self.assertEqual(publish.parse_version(f'name: guoapp\nversion: {CURRENT}\n'),CURRENT); self.assertEqual(publish.version_code(CURRENT),261)
        self.assertEqual(publish.changelog('## 2.5.67+2610\nx\n## 2.5.67+261\n\n- x\n',CURRENT).strip(),'- x')
        notes=publish.release_notes(CURRENT,UPSTREAM,COMMIT,'123','2026-12-16T00:00:00Z',DIGEST,'- x')
        for v in (CURRENT,UPSTREAM,COMMIT,'未签名'): self.assertIn(v,notes)
    def test_create_draft_retry(self):
        err=subprocess.CompletedProcess([],1,stderr='HTTP 500 (GitHub)')
        with patch.object(publish.subprocess,'run',side_effect=[err,subprocess.CompletedProcess([],0)]) as run, patch.object(publish.time,'sleep'), patch.object(publish,'releases',return_value=[]), patch.object(publish,'tag_target',return_value=None):
            publish.create_draft('ohos-pre-x',COMMIT,'t','n',['f']); self.assertEqual(run.call_count,2)
    def test_check_existing(self):
        self.assertFalse(publish.check_existing(None,None,COMMIT))
        assets=[{'name':n,'state':'uploaded','size':1,'digest':'sha256:'+DIGEST} for n in publish.ASSETS]
        rel={'target_commitish':COMMIT,'draft':False,'prerelease':True,'assets':assets}
        self.assertTrue(publish.check_existing(rel,COMMIT,COMMIT))
        with self.assertRaises(SystemExit): publish.check_existing(dict(rel,draft=True),COMMIT,COMMIT)

    def test_public_publication_stays_disabled(self):
        with patch.object(publish.subprocess, 'run') as run:
            with self.assertRaises(SystemExit):
                publish.publish({})
            run.assert_not_called()


class PreviewWorkflowTest(unittest.TestCase):
    def setUp(self):
        self.text = (publish.ROOT / '.github/workflows/ohos.yml').read_text('utf-8')
        self.workflow = publish.yaml.load(self.text, Loader=publish.yaml.BaseLoader)
        self.job = self.workflow['jobs']['build']

    def test_exact_branch_and_event_contract(self):
        self.assertEqual(set(self.workflow['on']), {'workflow_call', 'workflow_dispatch'})
        expected = """
            ((github.event_name == 'workflow_dispatch' &&
              (github.ref == 'refs/heads/main' ||
               github.ref == 'refs/heads/public/ohos-pip-lifecycle' ||
               github.ref == 'refs/heads/public/ohos-playback-init')) ||
             (github.event_name == 'push' && github.ref == 'refs/heads/main')) &&
            github.repository == 'RongleXie/guoapp-release' &&
            github.event.repository.visibility == 'public'
        """
        self.assertEqual(' '.join(self.job['if'].split()), ' '.join(expected.split()))

    def test_diagnostics_remain_opt_in_on_the_pip_branch(self):
        option = self.workflow['on']['workflow_dispatch']['inputs']['pip_diagnostics']
        self.assertEqual(option['type'], 'boolean')
        self.assertEqual(option['required'], 'false')
        self.assertEqual(option['default'], 'false')
        self.assertEqual(self.job['env']['OHOS_PIP_DIAGNOSTICS'],
                         "${{ github.event_name == 'workflow_dispatch' && "
                         "inputs.pip_diagnostics == true && 'true' || 'false' }}")
        preview = next(step for step in self.job['steps'] if step.get('id') == 'preview')
        self.assertNotIn('if', preview)
        guard = """
            if [[ "$OHOS_PIP_DIAGNOSTICS" == true ]]; then
              if [[ "$GITHUB_EVENT_NAME" != workflow_dispatch ||
                    "$GITHUB_REF" != refs/heads/public/ohos-pip-lifecycle ||
                    "$GITHUB_REPOSITORY" != RongleXie/guoapp-release ]]; then
                echo 'PiP diagnostics require the dedicated manual HarmonyOS preview.' >&2
                exit 1
              fi
              suffix='-pip-diagnostics'
            fi
        """
        self.assertIn(' '.join(guard.split()), ' '.join(preview['run'].split()))
        self.assertIn("suffix=''", preview['run'])
        artifact = next(step for step in self.job['steps']
                        if step.get('uses', '').startswith('actions/upload-artifact@'))
        self.assertEqual(artifact['with']['name'],
                         'guoapp-ohos-arm64-${{ github.sha }}${{ steps.preview.outputs.artifact_suffix }}')

    def test_read_only_public_build_contract(self):
        self.assertEqual(self.workflow['permissions'], {'contents': 'read'})
        self.assertNotIn('permissions', self.job)
        self.assertEqual(set(self.workflow['jobs']), {'build'})
        self.assertEqual(self.workflow['env']['GH_REPO'], publish.REPO)
        self.assertNotIn('secrets.', self.text)
        plan = next(step for step in self.job['steps'] if step.get('id') == 'plan')
        self.assertEqual(plan['env'], {'GH_TOKEN': '${{ github.token }}'})
        self.assertTrue(plan['run'].endswith('scripts/ohos_publish.py plan'))
        actions = [step['uses'].split('@')[0] for step in self.job['steps'] if 'uses' in step]
        self.assertEqual(actions, ['actions/checkout', 'actions/setup-go', 'actions/upload-artifact'])

if __name__=='__main__': unittest.main()


