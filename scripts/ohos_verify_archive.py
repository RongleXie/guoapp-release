"""Verify a private HarmonyOS push archive against its original Actions artifact."""
import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import time
import zipfile
from datetime import datetime
from pathlib import Path

import ohos_publish as publish
from ohos_release import HAP, ROOT, sha256, write_inventory


def retry(operation, *args):
    """Retry transport errors only. Never echo redirected download URLs."""
    for attempt in range(4):
        try:
            return operation(*args)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, json.JSONDecodeError):
            pass
        except SystemExit as error:
            # verify_archive already retries each small asset three times.
            if not str(error).startswith('Cannot read archived '):
                raise
        if attempt < 3:
            print(f'Retrying GitHub read ({operation.__name__}, attempt {attempt + 2}/4)',
                  file=sys.stderr)
            time.sleep(2 ** attempt)
    raise SystemExit(f'GitHub read failed after retries ({operation.__name__})')


def metadata(path):
    data = subprocess.check_output(['gh', 'api', f'repos/{publish.REPO}/{path}'],
                                   stderr=subprocess.PIPE, timeout=60)
    return json.loads(data)


def source_version(commit, upstream):
    if not re.fullmatch('[a-f0-9]{40}', commit) or not re.fullmatch('[a-f0-9]{7,40}', upstream):
        raise SystemExit('Provide a full build SHA and a 7-40 digit upstream SHA')
    upstream = publish.git('rev-parse', '--verify', f'{upstream}^{{commit}}')
    if publish.git('merge-base', commit, upstream) != upstream:
        raise SystemExit('Upstream revision is not part of this build')
    version = publish.parse_version(publish.git('show', f'{commit}:pubspec.yaml'))
    if version != publish.parse_version(publish.git('show', f'{upstream}:pubspec.yaml')):
        raise SystemExit('Build and upstream versions differ')
    return version, upstream


def check_run(run, commit):
    path = f'actions/runs/{run}'
    action = retry(metadata, path)
    if (action['id'] != run or action['head_sha'] != commit or action['event'] != 'push'
            or action['status'] != 'completed' or action['conclusion'] != 'success'
            or action['path'] != '.github/workflows/ohos.yml'
            or action['head_branch'] != 'feat/ohos-poc'
            or action['repository']['full_name'] != publish.REPO
            or action['repository']['private'] is not True):
        raise SystemExit('Expected a successful private HarmonyOS push for the supplied commit')
    result = retry(metadata, path + '/artifacts?per_page=100')
    if result['total_count'] != len(result['artifacts']):
        raise SystemExit('Incomplete artifact listing')
    # Re-runs keep the run ID and may leave older, identically named artifacts.
    # GitHub returns these timestamps in UTC ISO 8601 at second precision.
    current = [item for item in result['artifacts']
               if action['run_started_at'] <= item['created_at'] <= action['updated_at']]
    if len(current) != 1:
        raise SystemExit('Expected exactly one artifact from the successful attempt')
    artifact = current[0]
    if (artifact['name'] != f'guoapp-ohos-arm64-{commit}' or artifact['expired']
            or not re.fullmatch('sha256:[a-f0-9]{64}', artifact.get('digest') or '')):
        raise SystemExit('Original Actions artifact expired or invalid')
    return artifact


def check_release(run, commit, upstream, version):
    tag = f'ohos-v{version}-{commit[:7]}'
    release = retry(metadata, f'releases/tags/{tag}')
    if (release['tag_name'] != tag
            or not publish.check_existing(release, retry(publish.tag_target, tag), commit)):
        raise SystemExit('Release tag mismatch')
    assets = {asset['name']: asset for asset in release['assets']}
    retry(publish.verify_archive, assets, commit, version)
    notes = release['body'].replace('\r\n', '\n').strip()
    timestamp = re.search(r'^- 构建时间 (\S+)，\[Actions 运行 ', notes, re.MULTILINE)
    if not timestamp or datetime.fromisoformat(timestamp[1].replace('Z', '+00:00')).tzinfo is None:
        raise SystemExit('Missing build time')
    changes = publish.changelog(publish.git('show', f'{commit}:CHANGELOG.md'), version)
    expected = publish.release_notes(version, upstream, commit, str(run), timestamp[1],
                                     assets[HAP]['digest'][7:], changes)
    if notes != expected:
        raise SystemExit('Published notes differ from the build and changelog')
    return tag, assets


def download(artifact, path):
    endpoint = f"repos/{publish.REPO}/actions/artifacts/{artifact['id']}/zip"
    with path.open('wb') as output:
        subprocess.run(['gh', 'api', endpoint], stdout=output, stderr=subprocess.PIPE,
                       timeout=1200, check=True)


def unpack(path, artifact, asset, output):
    if (path.stat().st_size != artifact['size_in_bytes']
            or 'sha256:' + sha256(path) != artifact['digest']):
        raise SystemExit('Artifact ZIP size or SHA-256 mismatch')
    with zipfile.ZipFile(path) as archive:
        if (sorted(archive.namelist()) != sorted([HAP, 'SHA256SUMS'])
                or archive.getinfo(HAP).file_size != asset['size']
                or archive.getinfo('SHA256SUMS').file_size > 512):
            raise SystemExit('Unexpected artifact contents')
        expected = archive.read('SHA256SUMS').decode('utf-8').strip()
        # Reading both entries through EOF also checks their ZIP CRCs.
        hap = Path(archive.extract(HAP, output))
    digest = sha256(hap)
    if expected != f'{digest}  {HAP}' or 'sha256:' + digest != asset['digest']:
        raise SystemExit('Artifact HAP does not match its checksum or Release')


def reproduce(directory, commit, assets):
    # Materialize only the four inputs needed by write_inventory at the build SHA.
    for name in ('pubspec.yaml', 'scripts/ohos/app/pubspec.lock', 'LICENSE', 'scripts/ohos/GO-LICENSE'):
        target = directory / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(subprocess.check_output(['git', 'show', f'{commit}:{name}'], cwd=ROOT))
    candidate = directory / 'candidate'
    candidate.mkdir()
    # Runs verify_hap (including SDK/ELF checks) and go_dependencies with the pinned SHA.
    write_inventory(directory, candidate, commit)
    for name in publish.ASSETS - {'SHA256SUMS', HAP}:
        data = (candidate / name).read_bytes()
        if name == 'inventory.json':
            # The original runner writes LF, including on a Windows audit host.
            data = data.replace(b'\r\n', b'\n')
        if (len(data) != assets[name]['size']
                or 'sha256:' + hashlib.sha256(data).hexdigest() != assets[name]['digest']):
            raise SystemExit(f'Local reproduction differs from archived {name}')
    return json.loads((candidate / 'inventory.json').read_bytes())


def verify(run, commit, upstream):
    version, upstream = source_version(commit, upstream)
    print(f'Checking {version} push {run} and Release metadata', flush=True)
    artifact = check_run(run, commit)
    tag, assets = check_release(run, commit, upstream, version)
    with tempfile.TemporaryDirectory(prefix='guoapp-audit-') as work:
        directory = Path(work)
        path = directory / 'artifact.zip'
        print(f"Downloading artifact {artifact['id']} ({artifact['size_in_bytes']} bytes)", flush=True)
        retry(download, artifact, path)
        unpack(path, artifact, assets[HAP], directory / 'build/ohos')
        path.unlink()
        print('Reproducing inventory and license digests from the original HAP', flush=True)
        report = reproduce(directory, commit, assets)
    print(f'Verified {tag} | upstream {upstream} | commit {commit} | run {run}')
    print(f"Artifact {artifact['id']} | {artifact['size_in_bytes']} bytes | {artifact['digest']}")
    print(f"Unsigned HAP | {assets[HAP]['size']} bytes | {assets[HAP]['digest']}")
    print(f"{len(assets)} assets | {len(report['arm64Libraries'])} ARM64 libraries | "
          f"{len(report['goDependencies'])} Go dependencies | Go revision verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', required=True, type=int)
    parser.add_argument('--commit', required=True, help='Full HarmonyOS build SHA')
    parser.add_argument('--upstream', required=True, help='Upstream SHA (7-40 digits)')
    args = parser.parse_args()
    try:
        verify(args.run, args.commit, args.upstream)
    except (KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError,
            zipfile.BadZipFile) as error:
        raise SystemExit(f'Archive check failed ({type(error).__name__})') from None


if __name__ == '__main__':
    main()
