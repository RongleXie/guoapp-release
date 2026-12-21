"""Collect reproducible OHOS playback diagnostics over a fixed window.

Only explicit sampling actions contact a device. The parser is pure so the
decision rules remain testable without HDC.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import time
from pathlib import Path

BUNDLE = 'com.ronglexie.guoapp'
TEXTURE_ERROR = re.compile(
    r'ohos_external_texture\.cpp\(488\).*ret\s*=\s*(\d+)'
)
DIRTY_ERROR = re.compile(r'there is no dirty buffer(?: ready)?')
RELEASE_ERROR = re.compile(r'ReleaseBuffer failed:\s*(\d+)')
CRASH_HINTS = ('cppcrash', 'faultlogger', 'Fatal signal')


def parse_errors(text: str) -> dict[str, int]:
    """Count playback texture and BufferQueue errors in one log buffer."""
    texture: dict[str, int] = {}
    dirty = 0
    release: dict[str, int] = {}
    crash = 0
    for line in text.splitlines():
        texture_match = TEXTURE_ERROR.search(line)
        if texture_match:
            texture[texture_match.group(1)] = texture.get(texture_match.group(1), 0) + 1
        if DIRTY_ERROR.search(line):
            dirty += 1
        release_match = RELEASE_ERROR.search(line)
        if release_match:
            release[release_match.group(1)] = release.get(release_match.group(1), 0) + 1
        if any(hint in line for hint in CRASH_HINTS):
            crash += 1
    return {
        'texture': texture,
        'textureTotal': sum(texture.values()),
        'noDirtyBuffer': dirty,
        'releaseFailed': release,
        'releaseFailedTotal': sum(release.values()),
        'crashHints': crash,
    }


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def parse_pid(text: str) -> int | None:
    values = {int(value) for value in re.findall(r'\d+', text or '')}
    if len(values) != 1:
        return None
    return values.pop()


def hdc_command(target: str | None, *args: str, hdc: str = 'hdc') -> str:
    command = [hdc]
    if target:
        command += ['-t', target]
    command += list(args)
    result = subprocess.run(command, capture_output=True, check=False, timeout=30,
                            encoding='utf-8', errors='replace')
    if result.returncode:
        raise SystemExit(f'HDC failed ({result.returncode}): {" ".join(args)}')
    return result.stdout


def run_action(target: str | None, action: str, hdc: str = 'hdc') -> str:
    """Run one explicit transition action between log watermarks."""
    if action == 'enter-playback':
        # Detail page shows a large clickable episode card above metadata.
        steps = [('uitest', 'uiInput', 'click', '660', '520', '0')]
    elif action == 'switch-episode':
        # Show player controls, then use the centered next-episode hotspot.
        steps = [
            ('uitest', 'uiInput', 'click', '1380', '660', '0'),
            ('uitest', 'uiInput', 'click', '2100', '900', '0'),
        ]
    else:
        raise ValueError(f'unknown action: {action}')
    for step in steps:
        hdc_command(target, 'shell', *step, hdc=hdc)
    return ' + '.join(' '.join(step) for step in steps)


def collect(target: str | None, output: Path, seconds: int, hdc: str = 'hdc',
            action: str | None = None) -> dict[str, object]:
    started = time.time()
    pid_text = hdc_command(target, 'shell', 'pidof', BUNDLE, hdc=hdc)
    pid = parse_pid(pid_text)
    if pid is None:
        raise SystemExit('Cannot identify exactly one application process')

    before = hdc_command(target, 'shell', 'hilog', '-x', '-P', str(pid), '-L', 'E', hdc=hdc)
    before_stats = parse_errors(before)
    action_log = None
    if action:
        action_log = run_action(target, action, hdc=hdc)
    time.sleep(seconds)
    after = hdc_command(target, 'shell', 'hilog', '-x', '-P', str(pid), '-L', 'E', hdc=hdc)
    after_stats = parse_errors(after)

    # hilog does not expose a safe device-side cursor here. The fixed-wall-clock
    # sample records both buffers, while the delta gives a conservative lower
    # bound when the ring buffer retains every line.
    snapshot = output / 'hilog-before.txt'
    snapshot.write_text(before, encoding='utf-8')
    (output / 'hilog-after.txt').write_text(after, encoding='utf-8')
    report = {
        'bundle': BUNDLE,
        'pid': pid,
        'seconds': seconds,
        'startedAt': started,
        'action': action,
        'actionLog': action_log,
        'before': before_stats,
        'after': after_stats,
        'delta': {
            key: after_stats[key] - before_stats[key]
            for key in ('textureTotal', 'noDirtyBuffer', 'releaseFailedTotal', 'crashHints')
        },
    }
    (output / 'sample.json').write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8'
    )
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--target', help='HDC target key')
    parser.add_argument('--hdc', default='hdc', help='Path to hdc executable')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--seconds', type=int, default=60)
    parser.add_argument('--action', choices=('enter-playback', 'switch-episode'))
    args = parser.parse_args()
    if args.seconds < 1:
        parser.error('--seconds must be positive')
    args.output.mkdir(parents=True, exist_ok=True)
    print(json.dumps(collect(args.target, args.output, args.seconds, hdc=args.hdc,
                             action=args.action),
                     ensure_ascii=False))


if __name__ == '__main__':
    main()