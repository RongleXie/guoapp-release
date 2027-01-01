"""Exercise public HarmonyOS release decisions without calling GitHub."""
import json
import os, subprocess, unittest
from pathlib import Path
import shutil
import tempfile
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

class PrioritySnapshotTest(unittest.TestCase):
    def setUp(self):
        self.env = {**ENV, 'GITHUB_REF': 'refs/heads/public/ohos-priority-features'}
        self.manifest = {
            'upstream': publish.UPSTREAM, 'commit': UPSTREAM, 'version': CURRENT,
            'private': {
                'repository': 'RongleXie/guoapp',
                'branch': 'integrate/ohos-priority-features',
                'commit': 'b' * 40, 'patch': None,
            },
        }

        def read_git(*args):
            if args == ('rev-parse', 'HEAD'):
                return COMMIT
            if args == ('show', 'HEAD:pubspec.yaml'):
                return f'version: {CURRENT}'
            if args == ('show', 'HEAD:PUBLIC_SOURCE.json'):
                return json.dumps(self.manifest)
            raise AssertionError(f'Unexpected Git read {args}')

        git_patch = patch.object(publish, 'git', side_effect=read_git)
        self.addCleanup(git_patch.stop)
        self.git = git_patch.start()
        api_patch = patch.object(publish, 'api', return_value={
            'full_name': publish.REPO, 'private': False, 'visibility': 'public',
        })
        self.addCleanup(api_patch.stop)
        self.api = api_patch.start()
        upstream_patch = patch.object(publish, 'upstream_version', return_value=CURRENT)
        self.addCleanup(upstream_patch.stop)
        self.upstream = upstream_patch.start()

    def test_priority_preview_allows_only_manual_runs(self):
        self.assertEqual(publish.snapshot(self.env), (COMMIT, CURRENT, UPSTREAM))
        for event in ('push', 'schedule', 'pull_request', 'pull_request_target',
                      'workflow_call', ''):
            with self.subTest(event=event), self.assertRaises(SystemExit):
                publish.snapshot({**self.env, 'GITHUB_EVENT_NAME': event})

    def test_priority_preview_requires_exact_private_source(self):
        original = self.manifest['private']
        invalid = [None, '', [], {}]
        for key, value in (
            ('repository', 'other/repo'), ('repository', 'RongleXie/guoapp-release'),
            ('branch', 'feat/ohos-poc'),
            ('branch', 'integrate/ohos-priority-features-extra'),
            ('commit', None), ('commit', 123), ('commit', 'b' * 39),
            ('commit', 'B' * 40), ('commit', 'b' * 41), ('patch', 'uncommitted'),
        ):
            invalid.append({**original, key: value})
        for source in invalid:
            with self.subTest(source=source), self.assertRaises(SystemExit):
                self.manifest['private'] = source
                publish.snapshot(self.env)
        self.manifest.pop('private')
        with self.assertRaises(SystemExit):
            publish.snapshot(self.env)

    def test_priority_preview_rejects_diagnostics(self):
        for value in ('', 'false'):
            with self.subTest(value=value):
                self.assertEqual(publish.snapshot({**self.env, 'OHOS_PIP_DIAGNOSTICS': value}),
                                 (COMMIT, CURRENT, UPSTREAM))
        for value in ('true', 'TRUE', 'yes'):
            with self.subTest(value=value), self.assertRaises(SystemExit):
                publish.snapshot({**self.env, 'OHOS_PIP_DIAGNOSTICS': value})

    def test_priority_preview_preserves_provenance_guards(self):
        for key, value in (
            ('GITHUB_REPOSITORY', 'other/repo'), ('GH_REPO', 'other/repo'),
            ('GITHUB_SHA', 'a' * 39), ('GITHUB_SHA', 'A' * 40),
        ):
            with self.subTest(key=key, value=value), self.assertRaises(SystemExit):
                publish.snapshot({**self.env, key: value})
        self.git.return_value = 'c' * 40
        previous = self.git.side_effect
        self.git.side_effect = None
        with self.assertRaises(SystemExit):
            publish.snapshot(self.env)
        self.git.side_effect = previous
        for key, value in (('full_name', 'other/repo'), ('private', True),
                           ('visibility', 'private')):
            self.api.return_value = {
                'full_name': publish.REPO, 'private': False, 'visibility': 'public', key: value,
            }
            with self.subTest(key=key), self.assertRaises(SystemExit):
                publish.snapshot(self.env)
        self.api.return_value = {
            'full_name': publish.REPO, 'private': False, 'visibility': 'public',
        }
        self.upstream.return_value = '9.9.9+999'
        with self.assertRaises(SystemExit):
            publish.snapshot(self.env)

    def test_approximate_refs_and_tags_are_rejected(self):
        for ref in ('refs/heads/public/other',
                    'refs/heads/public/ohos-priority-features-extra',
                    'refs/tags/public/ohos-priority-features',
                    'refs/tags/main', 'refs/pull/1/merge', ''):
            with self.subTest(ref=ref), self.assertRaises(SystemExit):
                publish.snapshot({**self.env, 'GITHUB_REF': ref})

    def test_main_keeps_legacy_manifest_and_events(self):
        self.manifest.pop('private')
        for event in ('workflow_dispatch', 'push'):
            with self.subTest(event=event):
                self.assertEqual(publish.snapshot({**ENV, 'GITHUB_EVENT_NAME': event}),
                                 (COMMIT, CURRENT, UPSTREAM))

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
               github.ref == 'refs/heads/public/ohos-priority-features')) ||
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
        self.assertIn('$GITHUB_REF" != refs/heads/public/ohos-pip-lifecycle', preview['run'])
        self.assertIn("suffix='-pip-diagnostics'", preview['run'])

    def test_read_only_build_and_exact_artifact_contract(self):
        self.assertEqual(self.workflow['permissions'], {'contents': 'read'})
        self.assertNotIn('permissions', self.job)
        self.assertEqual(set(self.workflow['jobs']), {'build'})
        self.assertEqual(self.workflow['env']['GH_REPO'], publish.REPO)
        self.assertNotIn('secrets.', self.text)
        plan = next(step for step in self.job['steps'] if step.get('id') == 'plan')
        self.assertEqual(plan['env'], {'GH_TOKEN': '${{ github.token }}'})
        self.assertTrue(plan['run'].endswith('scripts/ohos_publish.py plan'))
        checkout = next(step for step in self.job['steps']
                        if step.get('uses', '').startswith('actions/checkout@'))
        self.assertEqual(checkout['with']['persist-credentials'], 'false')
        artifact = next(step for step in self.job['steps']
                        if step.get('uses', '').startswith('actions/upload-artifact@'))
        self.assertEqual(artifact['with']['name'],
                         'guoapp-ohos-arm64-${{ github.sha }}${{ steps.preview.outputs.artifact_suffix }}')
        self.assertEqual(artifact['with']['retention-days'], '1')
        self.assertEqual(len(publish.ASSETS), 7)

    def test_priority_diagnostic_guards_before_downloads(self):
        bash = shutil.which('bash')
        if not bash and os.name == 'nt' and shutil.which('git'):
            candidate = Path(shutil.which('git')).parent.parent / 'bin/bash.exe'
            if candidate.is_file():
                bash = str(candidate)
        if not bash:
            self.skipTest('Bash unavailable')
        preview = next(step for step in self.job['steps'] if step.get('id') == 'preview')
        ci_prefix = (publish.ROOT / 'scripts/ci_ohos.sh').read_text('utf-8').split('work=$(mktemp', 1)[0]
        base = dict(os.environ, GITHUB_EVENT_NAME='workflow_dispatch',
                    GITHUB_REF='refs/heads/public/ohos-priority-features',
                    GITHUB_REPOSITORY=publish.REPO)
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / 'github-output'
            # Git Bash accepts forward-slash Windows paths in redirections.
            base['GITHUB_OUTPUT'] = output.as_posix()
            for script_name, script in (('workflow', preview['run']), ('ci-prefix', ci_prefix)):
                for value in ('false', 'true'):
                    with self.subTest(script=script_name, value=value):
                        result = subprocess.run(
                            [bash, '-c', script],
                            env=dict(base, OHOS_PIP_DIAGNOSTICS=value),
                            capture_output=True, text=True, timeout=15,
                        )
                        if value == 'false':
                            self.assertEqual(result.returncode, 0, result.stderr)
                        else:
                            self.assertNotEqual(result.returncode, 0)


if __name__=='__main__': unittest.main()


