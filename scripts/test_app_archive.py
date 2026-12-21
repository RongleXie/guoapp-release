"""Exercise public multi-platform archive planning without calling GitHub."""
import hashlib, os, unittest
from pathlib import Path
from unittest.mock import patch
import app_archive as app
SHA='a'*40; UP='00f2c5d6651f09ce65471e0720a8d72c92006b80'
ENV={'GITHUB_EVENT_NAME':'workflow_dispatch','GITHUB_REF':'refs/heads/main','GITHUB_SHA':SHA,'GH_REPO':app.gh.REPO,'GITHUB_REPOSITORY':app.gh.REPO}
class AppArchiveTest(unittest.TestCase):
    def setUp(self):
        self.snap=patch.object(app.gh,'snapshot',return_value=(SHA,'2.5.67+261',UP)); self.snap.start(); self.addCleanup(self.snap.stop)
        self.info=app.plan(ENV)
        self.h=patch.object(app.gh,'releases',return_value=[]); self.h.start(); self.addCleanup(self.h.stop)
        self.t=patch.object(app.gh,'tag_target',return_value=None); self.t.start(); self.addCleanup(self.t.stop)
    def test_plan(self):
        self.assertEqual(self.info['tag'],f'app-pre-v2.5.67-261-{SHA}'); self.assertEqual(len(app.packages(self.info)),11); self.assertIn('altstore.json',app.packages(self.info))
    def test_validate(self):
        digests={n:'sha256:'+'1'*64 for n in app.packages(self.info)}; digests['SHA256SUMS']='sha256:'+hashlib.sha256(app.checksums(digests)).hexdigest()
        rel={'tag_name':self.info['tag'],'target_commitish':SHA,'draft':False,'prerelease':True,'assets':[{'name':n,'size':1,'state':'uploaded','digest':d} for n,d in digests.items()]}
        self.assertEqual(app.validate(self.info,rel,SHA),digests)
        with self.assertRaises(SystemExit): app.validate(self.info,dict(rel,prerelease=False),SHA)
    def test_no_private_refs(self):
        raw=(Path(__file__).resolve().parents[1]/'.github/workflows/build.yml').read_text('utf-8')
        self.assertNotIn('feat/ohos-poc',raw); self.assertNotIn('schedule:',raw)
    def test_publish_requires_confirmation(self):
        with patch.dict(os.environ,PUBLISH_RELEASE='false',EXPECTED_TAG=self.info['tag']):
            with self.assertRaises(SystemExit): app.publish(self.info)
if __name__=='__main__': unittest.main()
