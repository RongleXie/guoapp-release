"""Offline tests for public run selection and pinned candidate retrieval."""
import hashlib
import io
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import verified_candidate as verified


def archive_bytes(first='asset0', count=18, mode=stat.S_IFREG):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, 'w') as archive:
        member = zipfile.ZipInfo(first)
        member.external_attr = (mode | 0o644) << 16
        archive.writestr(member, b'contents')
        for index in range(1, count):
            archive.writestr(f'asset{index}', b'data')
    return stream.getvalue()


class VerifiedCandidateTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.output = Path(tmp.name) / 'private-candidate'
        sha = 'a' * 40
        name = f'private-candidate-{sha}'
        self.env = dict(GITHUB_REPOSITORY=verified.PUBLIC, GITHUB_REF='refs/heads/main',
                        GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_SHA='b' * 40,
                        PUBLISH_RELEASE='true', GITHUB_OUTPUT=str(self.output))
        self.inputs = dict(VERIFIED_RUN_ID='42', VERIFIED_PUBLIC_SHA=sha, VERIFIED_ARTIFACT=name)
        repo = dict(id=17, full_name=verified.PUBLIC, private=False)
        self.run_info = dict(id=42, head_sha=sha, head_branch='main', path=verified.WORKFLOW,
                             event='push', status='completed', conclusion='success',
                             repository=repo, head_repository=repo.copy(),
                             run_started_at='2025-01-02T01:00:00Z', updated_at='2025-01-02T01:30:00Z')
        self.blob = archive_bytes()
        self.item = dict(id=53, name=name, expired=False, expires_at='2099-01-01T00:00:00Z',
                         created_at='2025-01-02T01:29:00Z', size_in_bytes=len(self.blob),
                         digest='sha256:' + hashlib.sha256(self.blob).hexdigest(),
                         workflow_run=dict(id=42, head_sha=sha, head_branch='main',
                                           repository_id=17, head_repository_id=17))
        self.pins = dict(VERIFIED_ARTIFACT_ID='53', VERIFIED_ARTIFACT_DIGEST=self.item['digest'])
        self.listing = dict(total_count=2, artifacts=[dict(name='other'), self.item])

    def resolve(self):
        with patch.object(verified, 'metadata', side_effect=[self.run_info, self.listing]):
            return verified.resolve({**self.env, **self.inputs})

    def test_no_inputs_select_full_workflow_without_api(self):
        for event, publish in [('push', 'false'), ('workflow_dispatch', 'false'),
                               ('workflow_dispatch', 'true')]:
            env = dict(self.env, GITHUB_EVENT_NAME=event, PUBLISH_RELEASE=publish)
            with self.subTest(event=event, publish=publish), patch.dict(os.environ, env, clear=True), \
                    patch('sys.argv', ['script', 'plan']), patch.object(verified, 'metadata') as api:
                verified.main()
                api.assert_not_called()
                self.assertEqual(self.output.read_text(), 'reuse=false\nartifact_id=\nartifact_digest=\n')
                self.output.unlink()

    def test_plan_selects_original_public_commit_and_outputs_pins(self):
        self.run_info['event'] = 'workflow_dispatch'
        with patch.dict(os.environ, {**self.env, **self.inputs}), patch('sys.argv', ['script', 'plan']), \
                patch.object(verified, 'metadata', side_effect=[self.run_info, self.listing]) as api:
            verified.main()
        self.assertEqual([call.args[0] for call in api.call_args_list],
                         ['runs/42', 'runs/42/artifacts?per_page=100'])
        self.assertEqual(self.output.read_text(), 'reuse=true\nartifact_id=53\nartifact_digest='
                         + self.item['digest'] + '\n')

    def test_bad_inputs_never_select_full_build(self):
        for key, value in ([(key, '') for key in self.inputs] + [
                ('VERIFIED_RUN_ID', ' '), ('VERIFIED_RUN_ID', '0'), ('VERIFIED_RUN_ID', '42/3'),
                ('VERIFIED_PUBLIC_SHA', 'abc'), ('VERIFIED_ARTIFACT', 'private-candidate-' + 'b' * 40),
                ('GITHUB_EVENT_NAME', 'push'), ('PUBLISH_RELEASE', 'false'),
                ('GITHUB_REPOSITORY', 'fork/repo'), ('GITHUB_REF', 'refs/heads/dev'),
                ('GITHUB_SHA', 'abc'), ('GITHUB_EVENT_NAME', 'pull_request')]):
            with self.subTest(key=key, value=value), self.assertRaises(SystemExit), \
                    patch.object(verified, 'metadata', side_effect=AssertionError):
                verified.resolve({**self.env, **self.inputs, key: value})

    def test_wrong_run_provenance_or_result(self):
        for key, value in [('id', 43), ('head_sha', 'c' * 40), ('head_branch', 'dev'),
                           ('event', 'pull_request'), ('path', '.github/workflows/build.yml'),
                           ('status', 'queued'), ('conclusion', 'failure'), ('head_repository', None),
                           ('head_repository', dict(self.run_info['repository'], full_name='fork/repo')),
                           ('repository', dict(self.run_info['repository'], private=True))]:
            with self.subTest(key=key), patch.dict(self.run_info, {key: value}), self.assertRaises(SystemExit):
                self.resolve()

    def test_missing_duplicate_or_truncated_candidates(self):
        for items, total in [([], 0), ([self.item, self.item], 2), ([self.item], 5), ([None], 1)]:
            self.listing = dict(total_count=total, artifacts=items)
            with self.subTest(total=total), self.assertRaises(SystemExit):
                self.resolve()

    def test_bad_artifact_metadata(self):
        for key, value in [('id', 0), ('id', True), ('digest', None), ('digest', 'sha256:123'),
                           ('size_in_bytes', 0), ('expired', True), ('expires_at', '2020-01-01T00:00:00Z'),
                           ('expires_at', 'unknown'), ('created_at', '2025-01-01T01:29:00Z'),
                           ('workflow_run', dict(self.item['workflow_run'], id=43)),
                           ('workflow_run', dict(self.item['workflow_run'], head_repository_id=99)),
                           ('workflow_run', dict(self.item['workflow_run'], head_sha='d' * 40))]:
            with self.subTest(key=key), patch.dict(self.item, {key: value}), self.assertRaises(SystemExit):
                self.resolve()

    def test_failed_api_does_not_emit_plan(self):
        for response in [b'not JSON', subprocess.CalledProcessError(1, 'gh')]:
            with patch.dict(os.environ, {**self.env, **self.inputs}), patch('sys.argv', ['script', 'plan']), \
                    patch('subprocess.check_output', side_effect=[response]), self.assertRaises(SystemExit):
                verified.main()
            self.assertFalse(self.output.exists())

    def test_download_pinned_zip(self):
        def fetch(args, **kwargs):
            self.assertEqual(args, ['gh', 'api', f'repos/{verified.PUBLIC}/actions/artifacts/53/zip'])
            kwargs['stdout'].write(self.blob)

        with patch('subprocess.run', side_effect=fetch):
            verified.download(self.pins, self.resolve(), self.output)
        self.assertEqual(len(list(self.output.iterdir())), 18)
        self.assertEqual((self.output / 'asset0').read_bytes(), b'contents')
        with patch('subprocess.run', side_effect=AssertionError), self.assertRaises(SystemExit):
            verified.download(self.pins, self.item, self.output)

    def test_download_requires_both_original_pins(self):
        for pins in [{}, dict(self.pins, VERIFIED_ARTIFACT_ID='99'),
                     dict(self.pins, VERIFIED_ARTIFACT_DIGEST='sha256:' + '0' * 64)]:
            with patch('subprocess.run', side_effect=AssertionError), self.assertRaises(SystemExit):
                verified.download(pins, self.item, self.output)

    def test_truncated_or_tampered_download(self):
        for blob in [self.blob[:-1], b'X' + self.blob[1:]]:
            with patch('subprocess.run', side_effect=lambda *a, **kw: kw['stdout'].write(blob)), \
                    self.assertRaisesRegex(SystemExit, 'SHA-256 mismatch'):
                verified.download(self.pins, self.item, self.output)
            self.assertFalse(self.output.exists())

    def test_unsafe_or_incomplete_zip_leaves_no_output(self):
        for blob in [archive_bytes('../outside'), archive_bytes('dir/file'), archive_bytes('dir\\file'),
                     archive_bytes('C:outside'), archive_bytes('ASSET1'), archive_bytes(count=17),
                     archive_bytes(count=19), archive_bytes(mode=stat.S_IFLNK), archive_bytes(mode=stat.S_IFIFO)]:
            with self.assertRaises(SystemExit):
                verified.extract(io.BytesIO(blob), self.output)
            self.assertEqual(list(self.output.parent.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
