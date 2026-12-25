"""Pin and retrieve one verified candidate from the public release workflow."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import zipfile

PUBLIC = 'RongleXie/guoapp-release'
WORKFLOW = '.github/workflows/private-release.yml'
SHA = r'[0-9a-f]{40}'
EVENTS = ('push', 'workflow_dispatch')


def metadata(path):
    try:
        data = subprocess.check_output(['gh', 'api', f'repos/{PUBLIC}/actions/{path}'],
                                       stderr=subprocess.PIPE, timeout=60)
        return json.loads(data)
    except (OSError, subprocess.SubprocessError, ValueError):
        raise SystemExit(f'Cannot read GitHub Actions metadata for {path}') from None


def timestamp(value):
    return datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=timezone.utc)


def candidate(run_id, sha, name):
    path = f'runs/{run_id}'
    run = metadata(path)
    try:
        repo = run['repository']
        head = run['head_repository']
        if (run['id'] != run_id or run['head_sha'] != sha or run['head_branch'] != 'main'
                or run['path'] != WORKFLOW or run['event'] not in EVENTS
                or run['status'] != 'completed' or run['conclusion'] != 'success'
                or repo['full_name'] != PUBLIC or head['full_name'] != PUBLIC
                or repo['private'] is not False or head['private'] is not False
                or repo['id'] != head['id']):
            raise SystemExit('Expected a successful public main release workflow for the verified SHA')

        listing = metadata(path + '/artifacts?per_page=100')
        items = listing['artifacts']
        if not isinstance(items, list) or listing['total_count'] != len(items):
            raise SystemExit('Incomplete workflow artifact listing')
        matches = [item for item in items if item['name'] == name]
        if len(matches) != 1:
            raise SystemExit('Expected exactly one matching workflow candidate')
        item = matches[0]
        source = item['workflow_run']
        # A rerun keeps its run ID and can leave artifacts from a failed attempt.
        if (source['id'] != run_id or source['head_sha'] != sha or source['head_branch'] != 'main'
                or source['repository_id'] != repo['id'] or source['head_repository_id'] != head['id']
                or not timestamp(run['run_started_at']) <= timestamp(item['created_at'])
                <= timestamp(run['updated_at'])):
            raise SystemExit('Candidate did not originate from the successful workflow attempt')
        if item['expired'] is not False or timestamp(item['expires_at']) <= datetime.now(timezone.utc):
            raise SystemExit('Verified candidate has expired')
        if (type(item['id']) is not int or item['id'] <= 0
                or type(item['size_in_bytes']) is not int or item['size_in_bytes'] <= 0
                or not re.fullmatch(r'sha256:[0-9a-f]{64}', item['digest'])):
            raise SystemExit('Invalid candidate artifact ID, size or SHA-256 digest')
        return item
    except (KeyError, TypeError, ValueError):
        raise SystemExit('Missing or malformed GitHub Actions run or artifact metadata') from None


def resolve(env):
    event = env.get('GITHUB_EVENT_NAME')
    publish = env.get('PUBLISH_RELEASE')
    if (env.get('GITHUB_REPOSITORY') != PUBLIC or env.get('GITHUB_REF') != 'refs/heads/main'
            or not re.fullmatch(SHA, env.get('GITHUB_SHA', '')) or event not in EVENTS
            or publish not in ('true', 'false') or (event == 'push' and publish == 'true')):
        raise SystemExit('Expected a public main workflow with manual publication only')
    run_id = env.get('VERIFIED_RUN_ID', '')
    sha = env.get('VERIFIED_PUBLIC_SHA', '')
    name = env.get('VERIFIED_ARTIFACT', '')
    if not (run_id or sha or name):
        return None
    if event != 'workflow_dispatch' or publish != 'true':
        raise SystemExit('Candidate reuse requires manual publication')
    if (not re.fullmatch(r'[1-9][0-9]{0,19}', run_id) or not re.fullmatch(SHA, sha)
            or name != f'private-candidate-{sha}'):
        raise SystemExit('Supply the verified run ID, full public SHA and matching candidate name together')
    return candidate(int(run_id), sha, name)


def extract(stream, output):
    with zipfile.ZipFile(stream) as archive, tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        members = archive.infolist()
        if len(members) != 18 or len({m.filename.lower() for m in members}) != 18:
            raise SystemExit('Expected exactly 18 distinct candidate files')
        staging = Path(tmp) / 'candidate'
        staging.mkdir()
        for member in members:
            # ZIP writers may omit the Unix file type. Reject links and special files.
            if (member.filename != member.orig_filename or not member.file_size
                    or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_+.-]*', member.filename)
                    or member.filename.endswith('.') or member.external_attr & 0x10
                    or stat.S_IFMT(member.external_attr >> 16) not in (0, stat.S_IFREG)):
                raise SystemExit('Expected flat regular candidate files')
            with archive.open(member) as src, (staging / member.filename).open('xb') as dst:
                shutil.copyfileobj(src, dst)
        if os.path.lexists(output):
            raise SystemExit('Refusing to overwrite the candidate directory')
        staging.rename(output)


def download(env, item, output):
    if (not item or env.get('VERIFIED_ARTIFACT_ID') != str(item['id'])
            or env.get('VERIFIED_ARTIFACT_DIGEST') != item['digest']):
        raise SystemExit('Candidate ID or digest differs from the verified plan')
    if os.path.lexists(output):
        raise SystemExit('Refusing to overwrite the candidate directory')
    endpoint = f"repos/{PUBLIC}/actions/artifacts/{item['id']}/zip"
    with tempfile.TemporaryFile() as stream:
        try:
            subprocess.run(['gh', 'api', endpoint], check=True, stdout=stream,
                           stderr=subprocess.PIPE, timeout=1200)
        except (OSError, subprocess.SubprocessError):
            raise SystemExit('Cannot download the verified candidate ZIP') from None
        stream.seek(0)
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
        if stream.tell() != item['size_in_bytes'] or 'sha256:' + digest.hexdigest() != item['digest']:
            raise SystemExit('Candidate ZIP size or SHA-256 mismatch')
        try:
            extract(stream, output)
        except (zipfile.BadZipFile, RuntimeError, OSError):
            raise SystemExit('Cannot extract the verified candidate ZIP') from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('plan', 'download'))
    args = parser.parse_args()
    item = resolve(os.environ)
    if args.command == 'download':
        download(os.environ, item, Path('private-candidate'))
    else:
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            print('reuse=' + ('true' if item else 'false'), file=output)
            print('artifact_id=' + (str(item['id']) if item else ''), file=output)
            print('artifact_digest=' + (item['digest'] if item else ''), file=output)


if __name__ == '__main__':
    main()
