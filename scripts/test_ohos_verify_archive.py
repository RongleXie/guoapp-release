"""Exercise archive verification without network access or a device."""
import hashlib
import json
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import Mock, patch

import ohos_publish as publish
import ohos_verify_archive as audit

COMMIT = 'a' * 40
UPSTREAM = 'b' * 40
VERSION = '2.5.57+251'
HAP = b'fake hap'
DIGEST = hashlib.sha256(HAP).hexdigest()


def asset(data):
    return {'size': len(data), 'digest': 'sha256:' + hashlib.sha256(data).hexdigest()}


class ArchiveTest(unittest.TestCase):
    def test_source_pinned_even_when_checked_out_version_moves(self):
        spec = f'version: {VERSION}'
        with patch.object(publish, 'git', side_effect=[UPSTREAM, UPSTREAM, spec, spec]) as git:
            self.assertEqual(audit.source_version(COMMIT, UPSTREAM[:7]), (VERSION, UPSTREAM))
        self.assertEqual(git.call_args_list[2].args, ('show', f'{COMMIT}:pubspec.yaml'))
        with patch.object(publish, 'git', side_effect=[UPSTREAM, 'c' * 40]), self.assertRaises(SystemExit):
            audit.source_version(COMMIT, UPSTREAM)
        with (patch.object(publish, 'git', side_effect=[UPSTREAM, UPSTREAM, spec, 'version: 2.5.56+250']),
              self.assertRaises(SystemExit)):
            audit.source_version(COMMIT, UPSTREAM)
        for revision in ('HEAD', '--help', COMMIT[:7]):
            with self.assertRaises(SystemExit):
                audit.source_version(revision, UPSTREAM)

    def test_requires_successful_private_ohos_push(self):
        run = {'id': 20, 'head_sha': COMMIT, 'event': 'push', 'status': 'completed',
               'conclusion': 'success', 'run_started_at': '2026-12-15T11:48:00Z',
               'updated_at': '2026-12-15T12:01:00Z', 'path': '.github/workflows/ohos.yml',
               'head_branch': 'feat/ohos-poc', 'repository': {'full_name': publish.REPO, 'private': True}}
        artifact = {'name': f'guoapp-ohos-arm64-{COMMIT}', 'expired': False,
                    'digest': 'sha256:' + DIGEST, 'created_at': '2026-12-15T12:00:30Z'}
        result = {'total_count': 1, 'artifacts': [artifact]}
        with patch.object(audit, 'metadata', side_effect=[run, result]):
            self.assertEqual(audit.check_run(20, COMMIT), artifact)
        old = dict(artifact, created_at='2026-12-15T11:40:28Z')
        rerun = {'total_count': 2, 'artifacts': [old, artifact]}
        with patch.object(audit, 'metadata', side_effect=[run, rerun]):
            self.assertEqual(audit.check_run(20, COMMIT), artifact)
        for invalid in [dict(rerun, total_count=3), dict(rerun, artifacts=[artifact, artifact]),
                        dict(result, artifacts=[old])]:
            with patch.object(audit, 'metadata', side_effect=[run, invalid]), self.assertRaises(SystemExit):
                audit.check_run(20, COMMIT)
        for change in ({'head_sha': UPSTREAM}, {'conclusion': 'failure'}, {'head_branch': 'main'},
                       {'event': 'workflow_dispatch'}, {'path': 'other.yml'},
                       {'repository': {'full_name': publish.REPO, 'private': False}}):
            with (self.subTest(change=change), patch.object(audit, 'metadata', return_value={**run, **change}),
                  self.assertRaises(SystemExit)):
                audit.check_run(20, COMMIT)
        for change in ({'expired': True}, {'name': 'other'}, {'digest': None}):
            changed = dict(result, artifacts=[dict(artifact, **change)])
            with patch.object(audit, 'metadata', side_effect=[run, changed]), self.assertRaises(SystemExit):
                audit.check_run(20, COMMIT)

    def test_notes_reference_original_run_and_exact_changelog(self):
        tag = f'ohos-v{VERSION}-{COMMIT[:7]}'
        body = publish.release_notes(VERSION, UPSTREAM, COMMIT, '20', '2026-12-15T10:00:00+00:00',
                                     DIGEST, 'changes')
        assets = [dict(name=name, state='uploaded', **asset(HAP)) for name in publish.ASSETS]
        release = {'tag_name': tag, 'target_commitish': COMMIT, 'body': body, 'assets': assets}
        with (patch.object(audit, 'metadata', return_value=release),
              patch.object(publish, 'tag_target', return_value=COMMIT),
              patch.object(publish, 'verify_archive') as verify,
              patch.object(publish, 'git', return_value=f'## {VERSION}\nchanges') as git):
            self.assertEqual(audit.check_release(20, COMMIT, UPSTREAM, VERSION)[0], tag)
            verify.assert_called_once()
            git.assert_called_once_with('show', f'{COMMIT}:CHANGELOG.md')
            with self.assertRaisesRegex(SystemExit, 'notes'):
                audit.check_release(21, COMMIT, UPSTREAM, VERSION)
            release['body'] = body.replace('changes', 'other')
            with self.assertRaisesRegex(SystemExit, 'notes'):
                audit.check_release(20, COMMIT, UPSTREAM, VERSION)

    def test_zip_digest_and_both_hap_digests(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'artifact.zip'
            for checksum, extra in [(DIGEST, False), ('0' * 64, False), (DIGEST, True)]:
                with zipfile.ZipFile(path, 'w') as archive:
                    archive.writestr(publish.HAP, HAP)
                    archive.writestr('SHA256SUMS', f'{checksum}  {publish.HAP}\n')
                    if extra:
                        archive.writestr('other.txt', b'')
                artifact = {'size_in_bytes': path.stat().st_size, 'digest': 'sha256:' + audit.sha256(path)}
                if checksum != DIGEST or extra:
                    with self.assertRaises(SystemExit):
                        audit.unpack(path, artifact, asset(HAP), root)
                    continue
                audit.unpack(path, artifact, asset(HAP), root)
                self.assertEqual((root / publish.HAP).read_bytes(), HAP)
                with self.assertRaisesRegex(SystemExit, 'HAP'):
                    audit.unpack(path, artifact, asset(b'bad data'), root)
                with self.assertRaisesRegex(SystemExit, 'ZIP'):
                    audit.unpack(path, dict(artifact, digest='sha256:' + DIGEST), asset(HAP), root)

    def test_recreate_archived_inventory_and_licenses(self):
        files = {name: b'license' for name in publish.ASSETS - {'SHA256SUMS', publish.HAP}}
        files['inventory.json'] = b'{"signatureVerified":false}\n'
        assets = {name: asset(data) for name, data in files.items()}

        def write(source, candidate, revision):
            self.assertEqual(revision, COMMIT)
            self.assertEqual((source / 'scripts/ohos/app/pubspec.lock').read_bytes(), b'original')
            for name, data in files.items():
                (candidate / name).write_bytes(data.replace(b'\n', b'\r\n'))

        with (patch.object(audit.subprocess, 'check_output', return_value=b'original') as git,
              patch.object(audit, 'write_inventory', side_effect=write)):
            with tempfile.TemporaryDirectory() as tmp:
                self.assertEqual(audit.reproduce(Path(tmp), COMMIT, assets), json.loads(files['inventory.json']))
            for call in git.call_args_list:
                self.assertTrue(call.args[0][2].startswith(COMMIT + ':'))
            assets['GO-LICENSE'] = asset(b'changed')
            with tempfile.TemporaryDirectory() as tmp, self.assertRaisesRegex(SystemExit, 'GO-LICENSE'):
                audit.reproduce(Path(tmp), COMMIT, assets)

    def test_retry_transport_only(self):
        failure = subprocess.CalledProcessError(1, ['gh'], stderr=b'signed url')
        with patch.object(audit.time, 'sleep'), patch.object(audit.sys, 'stderr'):
            read = Mock(side_effect=[failure, 1])
            read.__name__ = 'read'
            self.assertEqual(audit.retry(read), 1)
            op = Mock(side_effect=failure)
            op.__name__ = 'download'
            with self.assertRaisesRegex(SystemExit, r'failed after retries \(download\)'):
                audit.retry(op)
            self.assertEqual(op.call_count, 4)
            op = Mock(side_effect=SystemExit('Archived checksums differ'))
            with self.assertRaisesRegex(SystemExit, 'checksums differ'):
                audit.retry(op)
            op.assert_called_once()


if __name__ == '__main__':
    unittest.main()
