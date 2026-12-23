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
        parity = {**ENV, 'GITHUB_REF': 'refs/heads/public/ohos-device-parity'}
        self.assertEqual(publish.snapshot(parity), (COMMIT, CURRENT, UPSTREAM))
        with self.assertRaises(SystemExit):
            publish.snapshot({**parity, 'GITHUB_EVENT_NAME': 'push'})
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
if __name__=='__main__': unittest.main()


