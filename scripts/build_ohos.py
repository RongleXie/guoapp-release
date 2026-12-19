"""Build the real Flutter application in an isolated OHOS Stage project."""
import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlparse
from urllib.request import url2pathname

from app_build import app, prepare_bundled_modules
from ohos_native import TRIPLE, build_ohos_core, find_ndk, verify_library

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'scripts/ohos/app'
ARM64 = 'libs/arm64-v8a/'
CORE = ARM64 + 'libduanju_core.so'
SHARED_OBJECT = re.compile(r'[a-zA-Z0-9_+.-]+\.so(?:\.\d+)*')
FFMPEG_SHA = '556e6cf865780b200a1e6bab36716675ad6d9dcff72c6a12f59ce3c7ef5c7f09'


def create_stage(*, poc=False):
    parents = [Path(tempfile.gettempdir())]
    if os.name == 'nt':
        # Hvigor resolves Pub plugins relative to the Stage (00303231 across drives).
        local = os.environ.get('LOCALAPPDATA')
        pub = os.environ.get('PUB_CACHE')
        if local:
            parents.append(Path(local) / 'Temp')
            pub = pub or str(Path(local) / 'Pub/Cache')
        if not pub or not Path(pub).is_absolute():
            raise SystemExit('Set PUB_CACHE to an absolute Windows directory')
        cache = Path(pub).resolve()
        parents.append(cache.parent / 'guoapp-temp')
        parents = [p for p in parents if p.resolve().drive.casefold() == cache.drive.casefold()]
    for parent in parents:
        if parent.resolve().is_relative_to(ROOT):
            continue
        try:
            parent.mkdir(parents=True, exist_ok=True)
            prefix = 'guoapp_poc_' if poc else 'guoapp_'
            return Path(tempfile.mkdtemp(prefix=prefix, dir=parent))
        except OSError:
            continue
    raise SystemExit('Set TEMP and TMP to a writable directory outside the repository '
                     'on the same drive as the Pub cache')


def add_stage_option(parser):
    parser.add_argument('--keep-stage', action='store_true',
                        help='Keep the temporary Stage project for DevEco signing or debugging, even on failure')


def _windows_stage_path(project):
    # OHPM dependency paths can exceed MAX_PATH on the Windows build host.
    path = str(project)
    if path.startswith('\\\\?\\'):
        return path
    if path.startswith('\\\\'):
        return '\\\\?\\UNC\\' + path[2:]
    return '\\\\?\\' + path


def _remove_windows_tree(path):
    # OHPM and Node link directories into shared caches. Remove only the link.
    with os.scandir(path) as entries:
        for entry in entries:
            attrs = entry.stat(follow_symlinks=False).st_file_attributes
            if not attrs & stat.FILE_ATTRIBUTE_DIRECTORY:
                os.unlink(entry.path)
            elif attrs & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                os.rmdir(entry.path)
            else:
                _remove_windows_tree(entry.path)
    os.rmdir(path)


@contextmanager
def build_stage(*, keep=False, poc=False):
    project = create_stage(poc=poc)
    original = project.lstat()
    try:
        print('Stage project:', project, flush=True)
        yield project
    finally:
        if keep:
            print('Kept Stage project:', project, flush=True)
        else:
            try:
                current = project.lstat()
                if (not stat.S_ISDIR(current.st_mode) or not os.path.samestat(original, current)
                        or getattr(current, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
                    raise OSError('Stage directory was replaced')
                if os.name == 'nt':
                    _remove_windows_tree(_windows_stage_path(project))
                else:
                    shutil.rmtree(project)
            except OSError as error:
                print(f'Warning: could not clean Stage project {project}: {error}', file=sys.stderr)


def flutter(project, *args):
    tool = shutil.which('flutter')
    if not tool:
        raise SystemExit('Add Flutter OHOS to PATH')
    subprocess.run([tool, *args], check=True, cwd=project)


def read_json5(path):
    source = path.read_text('utf-8')
    return json.loads(re.sub(r',\s*([}\]])', r'\1', source))


def configure(project, source, bundle):
    import yaml
    version = yaml.safe_load((ROOT / 'pubspec.yaml').read_text('utf-8'))['version']
    name, code = version.split('+')
    flutter(project, 'create', '--no-pub', '--platforms=ohos', '--project-name',
            bundle.split('.')[-1], '--org', bundle.rsplit('.', 1)[0], '.')
    manifest = (source / 'pubspec.yaml').read_text('utf-8')
    (project / 'pubspec.yaml').write_text(manifest + f'\nversion: {version}\n', 'utf-8')
    shutil.copyfile(source / 'pubspec.lock', project / 'pubspec.lock')
    ohos = project / 'ohos'
    package = ohos / 'oh-package.json5'
    metadata = read_json5(package)
    metadata.pop('devDependencies', None)
    if source == APP:
        # Match the ABI recorded in the native FFmpeg HAR.
        metadata.setdefault('dependencies', {})['@ohos/aki'] = '1.2.25'
        metadata.setdefault('overrides', {})['@ohos/aki'] = '1.2.25'
    package.write_text(json.dumps(metadata, indent=2), 'utf-8')
    config = ohos / 'AppScope/app.json5'
    data = read_json5(config)
    data['app'].update(versionName=name, versionCode=int(code), bundleName=bundle,
                       vendor='RongleXie')
    config.write_text(json.dumps(data, indent=2), 'utf-8')
    profile = ohos / 'build-profile.json5'
    # The pinned Flutter template uses trailing commas in flow collections.
    build = read_json5(profile)
    options = build['app']['products'][0].setdefault('buildOption', {})
    options.setdefault('strictMode', {})['useNormalizedOHMUrl'] = True
    profile.write_text(json.dumps(build, indent=2), 'utf-8')
    entry = ohos / 'entry/src/main/module.json5'
    module = read_json5(entry)
    ability = module['module']['abilities'][0]
    ability['backgroundModes'] = ['audioPlayback']
    permissions = module['module'].setdefault('requestPermissions', [])
    for permission in ['ohos.permission.INTERNET', 'ohos.permission.KEEP_BACKGROUND_RUNNING']:
        if permission not in {p['name'] for p in permissions}:
            permissions.append({'name': permission})
    entry.write_text(json.dumps(module, indent=2), 'utf-8')
    ets = ohos / 'entry/src/main/ets'
    for filename in ['EntryAbility.ets', 'MediaControls.ets', 'VideoWindow.ets']:
        shutil.copyfile(APP / filename, ets / 'entryability' / filename)
    shutil.copyfile(APP / 'Index.ets', ets / 'pages/Index.ets')
    target = ohos / 'entry' / CORE
    target.parent.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(ROOT / 'ohos/entry' / CORE, target)
    return bundle, name, int(code)


def stage_app(project):
    for name in ['lib', 'test', 'assets', 'packages/shared_preferences_windows',
                 'packages/media_kit_libs_windows_video']:
        shutil.copytree(ROOT / name, project / name, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns('.dart_tool', 'build', '.git'))
    for name in ['file_picker', 'ffmpeg']:
        shutil.copytree(APP / name, project / name)
    shutil.copytree(APP / 'test', project / 'test', dirs_exist_ok=True)
    generated_test = project / 'test/widget_test.dart'
    if generated_test.is_file():
        generated_test.unlink()
    shutil.copyfile(ROOT / 'analysis_options.yaml', project / 'analysis_options.yaml')
    icon = ROOT / 'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png'
    for base, filename in [('AppScope', 'app_icon.png'), ('entry/src/main', 'icon.png')]:
        resources = project / 'ohos' / base / 'resources/base'
        shutil.copyfile(icon, resources / 'media' / filename)
        strings = resources / 'element/string.json'
        data = json.loads(strings.read_text('utf-8'))
        for item in data['string']:
            if item['name'] in ('app_name', 'EntryAbility_label'):
                item['value'] = app.display_name
        strings.write_text(json.dumps(data, indent=2, ensure_ascii=False), 'utf-8')


def apply_media_kit_patch(project):
    """Apply the pinned OHOS resize handshake before packaging and testing."""
    package = json.loads((project / '.dart_tool/package_config.json').read_text('utf-8'))
    root = Path(url2pathname(urlparse(
        next(item['rootUri'] for item in package['packages'] if item['name'] == 'media_kit_video')
    ).path))
    target = root / 'ohos/src/main/ets/com/alexmercerind/media_kit_video/VideoOutput.ets'
    source = target.read_text('utf-8')
    patch = (ROOT / 'scripts/ohos_patches/media-kit-video-ohos-resize-handshake.patch').read_text('utf-8')
    old = '''      this.w = width;
      this.h = height;
      this.textureRegistry.setTextureBufferSize(this.id, width, height);'''
    new = '''      if (!force && this.w !== width) {
        this.textureRegistry.notifyTextureResizing(this.id, width, height);
      }

      this.w = width;
      this.h = height;
      this.textureRegistry.setTextureBufferSize(this.id, width, height);'''
    if new in source:
        return target
    if old not in source:
        raise SystemExit(f'Media Kit OHOS source does not match pinned patch: {target}')
    if new in patch or old in patch:
        raise SystemExit('OHOS patch file must describe the pinned diff, not inline source')
    print('Applying media-kit OHOS resize handshake:', target)
    if 'notifyTextureResizing' not in patch:
        raise SystemExit('OHOS patch manifest is missing resize handshake')
    target.write_text(source.replace(old, new), encoding='utf-8', newline='\n')
    if 'notifyTextureResizing' not in target.read_text(encoding='utf-8'):
        raise SystemExit('media-kit resize handshake failed to apply')
    print('Applied media-kit OHOS resize handshake:', target)
    return target


def check_plugins(project):
    config = json.loads((project / '.dart_tool/package_config.json').read_text('utf-8'))
    packages = {p['name']: p['rootUri'] for p in config['packages']}
    ffmpeg = Path(url2pathname(urlparse(packages['ffmpeg_kit_flutter']).path))
    har = ffmpeg / 'ohos/har/ohos_ffmpeg_kit.har'
    if not har.is_file() or hashlib.sha256(har.read_bytes()).hexdigest() != FFMPEG_SHA:
        raise SystemExit(f'Check Git LFS checkout of pinned FFmpeg HAR: {har}')


def verify_mpv_symbols(info):
    if not re.search(r'SONAME.*\[libmpv\.so\]', info):
        raise SystemExit('Unexpected libmpv SONAME')
    for symbol in ['mpv_create', 'mpv_initialize', 'mpv_command', 'mpv_wait_event',
                   'mpv_terminate_destroy']:
        if not re.search(r'FUNC\s+GLOBAL\s+DEFAULT\s+\d+\s+' + symbol + r'$', info, re.MULTILINE):
            raise SystemExit(f'Missing libmpv export: {symbol}')


def library_dependencies(llvm, library, name):
    if ARM64 + name == CORE:
        return verify_library(llvm, library)
    flags = ['--dyn-syms'] if name == 'libmpv.so' else []
    info = subprocess.check_output([llvm / 'llvm-readelf', '-h', '-d', '--wide',
                                    *flags, library], text=True)
    if not all(re.search(pattern, info) for pattern in
               [r'Class:\s+ELF64\b', r'Machine:\s+AArch64\b', r'Type:\s+DYN\b']):
        raise SystemExit(f'Expected AArch64 ELF64 DYN: {name}')
    if name == 'libmpv.so':
        verify_mpv_symbols(info)
    return re.findall(r'NEEDED.*?\[(.*?)\]', info)


def verify_arm64_libraries(archive, names):
    ndk = find_ndk()
    llvm = ndk / 'llvm/bin'
    # Match exact target names even when the host filesystem is case insensitive.
    system = {p.name for p in (ndk / 'sysroot/usr/lib' / TRIPLE).iterdir()
              if SHARED_OBJECT.fullmatch(p.name) and p.is_file()}
    system.discard('libc++_shared.so')
    dependencies = {}
    with tempfile.TemporaryDirectory() as tmp:
        library = Path(tmp) / 'packaged.so'
        for name in sorted(names):
            with archive.open(ARM64 + name) as source, library.open('wb') as target:
                shutil.copyfileobj(source, target)
            dependencies[name] = library_dependencies(llvm, library, name)
            for dep in dependencies[name]:
                if dep not in names and dep not in system:
                    raise SystemExit(f'Unresolved {name} dependency: {dep}')
    return dependencies


def verify_hap(project, hap, identity, product=True, *, mode=None, check_stage=False):
    with zipfile.ZipFile(hap) as z:
        manifest = json.loads(z.read('module.json'))
        metadata = manifest['app']
        if tuple(metadata[k] for k in ('bundleName', 'versionName', 'versionCode')) != identity:
            raise SystemExit(f'Unexpected HAP metadata: {metadata}')
        if len(set(z.namelist())) != len(z.namelist()):
            raise SystemExit('Duplicate entries in HAP')
        names = {p[len(ARM64):] for p in z.namelist() if p.startswith(ARM64) and p != ARM64}
        for name in names:
            if not SHARED_OBJECT.fullmatch(name):
                raise SystemExit(f'Invalid ARM64 library name: {name}')
        actual_mode = metadata.get('buildMode')
        if mode is not None and actual_mode != mode:
            raise SystemExit(f'Expected {mode} HAP, got {actual_mode}')
        required = {'libflutter.so', 'libduanju_core.so'}
        if product:
            required.update(['libmpv.so', 'libffmpegkit_napi.so', 'libc++_shared.so'])
            if actual_mode == 'release':
                required.add('libapp.so')
                if metadata.get('debug') is not False:
                    raise SystemExit('Release HAP is debuggable')
            module = manifest['module']
            permissions = {p['name'] for p in module['requestPermissions']}
            missing = {'ohos.permission.INTERNET', 'ohos.permission.KEEP_BACKGROUND_RUNNING'} - permissions
            if missing:
                raise SystemExit(f'Missing permissions: {missing}')
            if not any(a['name'] == 'EntryAbility' and 'audioPlayback' in a.get('backgroundModes', [])
                       for a in module['abilities']):
                raise SystemExit('Missing EntryAbility background audio mode')
        if required - names or z.testzip() is not None:
            raise SystemExit(f'Invalid HAP or missing libraries: {required - names}, got {names}')
        dependencies = verify_arm64_libraries(z, names)
        if product:
            bytecode = b''.join(z.read(p) for p in z.namelist() if p.endswith('.abc'))
            registrant = project / 'ohos/entry/src/main/ets/plugins/GeneratedPluginRegistrant.ets'
            source = registrant.read_text('utf-8') if check_stage else None
            for plugin in ['FFmpegKitFlutterPlugin', 'MediaKitLibsOhosPlugin',
                           'MediaKitVideoPlugin', 'UrlLauncherPlugin', 'WakelockPlugin',
                           'PackageInfoPlugin', 'PathProviderPlugin', 'SharedPreferencesPlugin']:
                if (source is not None and f'add(new {plugin}())' not in source) or plugin.encode() not in bytecode:
                    raise SystemExit(f'Missing registered OHOS plugin: {plugin}')
            for channel in [b'guoapp/ohos/documents', b'duanju/media', b'guoapp/ohos/pip']:
                if channel not in bytecode:
                    raise SystemExit(f'Missing HarmonyOS channel: {channel}')
        print(identity, sorted(names))
        return dependencies


def package_hap(project, identity, output, *extra, product=True, mode='debug'):
    flutter(project, 'build', 'hap', '--' + mode, '--no-codesign', '--no-pub',
            '--target-platform', 'ohos-arm64', *extra)
    hap = project / 'ohos/entry/build/default/outputs/default/entry-default-unsigned.hap'
    verify_hap(project, hap, identity, product, mode=mode, check_stage=True)
    output.parent.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(hap, output)
    print(output)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--offline', action='store_true', help='Use cached Dart packages')
    parser.add_argument('--release', action='store_true')
    parser.add_argument('--check', action='store_true', help='Analyze and test before packaging')
    add_stage_option(parser)
    args = parser.parse_args()
    # prepare_bundled_modules already loads BUNDLED_MODULES.
    explicit = any(item.strip() for item in os.environ.get('BUNDLED_MODULES', '').split(','))
    prepare_bundled_modules([] if explicit else ['bundled-modules/hongguo'])
    build_ohos_core(ROOT)
    with build_stage(keep=args.keep_stage) as project:
        build_app(project, args)


def build_app(project, args):
    identity = configure(project, APP, 'com.ronglexie.guoapp')
    stage_app(project)
    flutter(project, 'pub', 'get', '--enforce-lockfile', *(['--offline'] if args.offline else []))
    check_plugins(project)
    apply_media_kit_patch(project)
    if args.check:
        flutter(project, 'analyze', '--no-pub', '--no-fatal-infos', 'lib', 'test', 'file_picker', 'ffmpeg')
        flutter(project, 'test', '--no-pub')
    mode = 'release' if args.release else 'debug'
    package_hap(project, identity, ROOT / f'build/ohos/guoapp-{mode}-unsigned.hap',
                *app.flutter_arguments, mode=mode)


if __name__ == '__main__':
    main()
