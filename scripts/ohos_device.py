"""Verify a signed product HAP locally. Only explicit actions touch a device."""
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import yaml
from build_ohos import ROOT, verify_hap
from ohos_native import find_ndk

BUNDLE = 'com.ronglexie.guoapp'


def product_identity():
    version = yaml.safe_load((ROOT / 'pubspec.yaml').read_text('utf-8'))['version']
    name, code = version.split('+')
    return BUNDLE, name, int(code)


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def verify_signature(hap, directory):
    jar = find_ndk().parent / 'toolchains/lib/hap-sign-tool.jar'
    if not jar.is_file():
        raise SystemExit(f'Missing SDK signature verifier {jar}')
    chain = directory / 'chain.cer'
    profile = directory / 'profile.p7b'
    # Keep the extracted provisioning profile and certificate chain private.
    result = subprocess.run(['java', '-jar', jar, 'verify-app', '-inFile', hap,
                             '-outCertChain', chain, '-outProfile', profile],
                            capture_output=True, check=False, timeout=120, cwd=directory)
    if result.returncode:
        if b'signature not found' in (result.stdout + result.stderr).lower():
            raise SystemExit('HAP signature not found')
        raise SystemExit(f'Verify-app failed (exit {result.returncode})')
    if not all(f.is_file() and f.stat().st_size > 0 for f in (chain, profile)):
        raise SystemExit('Missing certificate chain or provisioning profile')
    return sha256(chain)


def hdc(*args):
    result = subprocess.run(['hdc', *args], capture_output=True, check=False, timeout=180,
                            encoding='utf-8', errors='replace')
    if result.returncode or result.stderr.strip():
        raise SystemExit(f'HDC command failed (exit {result.returncode})')
    return result.stdout.strip()


def select_target(requested):
    targets = [line for line in hdc('list', 'targets').splitlines() if line.strip()]
    if not targets or targets == ['[Empty]']:
        raise SystemExit('No HDC target connected')
    if any(not re.fullmatch(r'[\w.:][\w.:-]*', key) for key in targets):
        raise SystemExit('Unexpected HDC target list')
    if requested is None and len(targets) == 1:
        return targets[0]
    if requested not in targets:
        raise SystemExit('Use --target to select one connected HDC target')
    return requested


def installed_version(target):
    dump = hdc('-t', target, 'shell', 'bm', 'dump', '-n', BUNDLE)
    if re.fullmatch(r'error: failed to get information(?: and the parameters may be wrong)?\.?', dump, re.IGNORECASE):
        return None
    prefix, brace, body = dump.partition('{')
    if not brace or prefix.strip() not in ('', BUNDLE, BUNDLE + ':'):
        raise SystemExit('Unknown bm dump response')
    try:
        info = json.loads(brace + body)
    except ValueError:
        raise SystemExit('Invalid bm dump JSON') from None
    versions = set()
    for obj in (info, info.get('applicationInfo')):
        if not isinstance(obj, dict):
            continue
        name = obj.get('bundleName', obj.get('name'))
        if name is None:
            continue
        if name != BUNDLE:
            raise SystemExit('Unexpected installed bundle identity')
        code = obj.get('versionCode')
        if code is not None:
            if type(code) is not int or code <= 0:
                raise SystemExit('Invalid installed versionCode')
            versions.add(code)
    if len(versions) == 1:
        return versions.pop()
    raise SystemExit('Cannot establish installed product identity and version')


def confirm_absent(target):
    # A failed single-bundle lookup can also mean that Bundle Manager is down.
    # Filter on the device. Do not transfer other installed application names.
    query = (
        'bm dump -a | (state=unknown; while read -r row; do case "$row" in '
        '"ID: "[0-9]*:) state=header ;; '
        f'{BUNDLE}) echo present; exit ;; '
        '"") ;; *[!a-zA-Z0-9_.-]*) echo unknown; exit ;; '
        '*) if [ "$state" = header ]; then state=absent; fi ;; '
        'esac; done; echo "$state")'
    )
    state = hdc('-t', target, 'shell', query)
    if state == 'present':
        raise SystemExit('Product is already listed as installed')
    if state != 'absent':
        raise SystemExit('Cannot confirm fresh install from installed bundle list')


def device_action(args, hap, code):
    target = select_target(args.target)
    before = installed_version(target)
    if args.install:
        if before is not None:
            raise SystemExit('Already installed. Use --upgrade for an older version.')
        confirm_absent(target)
    if args.upgrade and (before is None or before >= code):
        raise SystemExit('Upgrade requires a lower installed versionCode')
    if args.install or args.upgrade:
        flags = ['-r'] if args.upgrade else []
        output = hdc('-t', target, 'install', *flags, str(hap))
        # hdc can prefix the actual Bundle Manager result with the HAP path.
        installed = re.search(r'(?:^|msg:\s*)install bundle successfully\.?\s*$', output, re.IGNORECASE | re.MULTILINE)
        if re.search(r'\b(?:fail(?:ed|ure)?|error)\b', output, re.IGNORECASE) or not installed:
            raise SystemExit('HDC did not confirm installation')
        after = installed_version(target)
    else:
        after = before
    if after != code:
        raise SystemExit(f'Installed versionCode {after} differs from expected {code}')
    print(f'Installed versionCode {before} -> {after}')
    if args.start:
        launch = hdc('-t', target, 'shell', 'aa', 'start', '-a', 'EntryAbility', '-b', BUNDLE)
        if not re.fullmatch(r'start ability successfully\.?', launch, re.IGNORECASE):
            raise SystemExit('HDC did not confirm ability launch')
        time.sleep(3)
        pid = hdc('-t', target, 'shell', 'pidof', BUNDLE)
        if not re.fullmatch(r'[1-9]\d*', pid):
            raise SystemExit('No live product process three seconds after launch')
        print(f'EntryAbility launch accepted, PID {pid} at +3s')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('hap', type=Path)
    parser.add_argument('--signer-sha256', help='SHA-256 of the verified certificate chain')
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument('--install', action='store_true', help='Fresh install only')
    actions.add_argument('--upgrade', action='store_true', help='Replace an older installed version')
    parser.add_argument('--start', action='store_true', help='Launch and check the process')
    parser.add_argument('--target', help='Exact connected target ID')
    args = parser.parse_args(argv)
    if args.upgrade and not args.signer_sha256:
        parser.error('Supply the previous release --signer-sha256 for upgrades')
    if args.signer_sha256 is not None and not re.fullmatch(r'[a-fA-F0-9]{64}', args.signer_sha256):
        parser.error('Invalid --signer-sha256')
    if not args.hap.is_file() or args.hap.suffix.lower() != '.hap':
        parser.error('Expected an existing signed .hap file')
    identity = product_identity()
    with tempfile.TemporaryDirectory(prefix='guoapp_verify_') as tmp:
        directory = Path(tmp).resolve()
        # Verify and deploy the same snapshot even when DevEco rebuilds the source file.
        hap = directory / 'product.hap'
        shutil.copyfile(args.hap, hap)
        signer = verify_signature(hap, directory)
        if args.signer_sha256 and signer != args.signer_sha256.lower():
            raise SystemExit('Certificate chain SHA-256 mismatch')
        verify_hap(directory, hap, identity)
        print('HAP SHA-256', sha256(hap))
        print('Certificate chain SHA-256', signer)
        if args.install or args.upgrade or args.start:
            device_action(args, hap, identity[2])


if __name__ == '__main__':
    try:
        main()
    except (OSError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error)) from None
