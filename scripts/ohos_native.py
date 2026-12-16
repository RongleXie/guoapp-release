"""Build the ARM64 HarmonyOS core in isolation. See docs/ohos.md."""
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

TRIPLE = 'aarch64-linux-ohos'


def find_ndk():
    sdk = os.getenv('HOS_SDK_HOME') or os.getenv('DEVECO_SDK_HOME')
    if not sdk:
        raise SystemExit('请设置 HOS_SDK_HOME 指向 DevEco Studio 的 sdk 目录。')
    for prefix in ['default/openharmony/native', 'openharmony/native', '']:
        ndk = (Path(sdk) / prefix).resolve()
        if (ndk / 'sysroot').is_dir() and (ndk / 'llvm/bin').is_dir():
            return ndk
    raise SystemExit('未找到 OpenHarmony native SDK')


def verify_library(llvm, library):
    info = subprocess.check_output([llvm / 'llvm-readelf', '-h', '-d', '--dyn-syms',
                                    '--wide', library], text=True)
    if not all(re.search(pattern, info) for pattern in
               [r'Class:\s+ELF64', r'Machine:\s+AArch64', r'Type:\s+DYN']):
        raise SystemExit('动态库不是 ARM64 ELF64 DYN')
    for name in ['DuanjuRequest', 'DuanjuFree']:
        if not re.search(r'FUNC\s+GLOBAL\s+DEFAULT\s+\d+\s+' + name + r'\s*$', info, re.MULTILINE):
            raise SystemExit('缺失导出符号 ' + name)
    needed = re.findall(r'NEEDED.*?\[(.*?)\]', info)
    if {'liblog.so', 'libandroid.so', 'libc.so.6'}.intersection(needed):
        raise SystemExit('发现不兼容的动态库依赖 ' + str(needed))
    print('ELF64 AArch64 | DuanjuRequest + DuanjuFree |', needed)
    return needed


def build_ohos_core(root):
    native = root / 'native'
    ndk = find_ndk()
    llvm = ndk / 'llvm/bin'
    go = shutil.which('go')
    if not go:
        raise SystemExit('未找到 Go')
    goroot, version = subprocess.check_output([go, 'env', 'GOROOT', 'GOVERSION'],
                                              cwd=native, text=True).splitlines()
    print(version, ndk, flush=True)
    target = root / 'ohos/entry/libs/arm64-v8a/libduanju_core.so'
    work = native / 'build/ohos'
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        stage = Path(tmp)
        # Keep the existing Go TLS ABI but use musl instead of bionic.
        original = Path(goroot) / 'src/runtime/cgo/gcc_android.c'
        if not original.is_file():
            raise SystemExit('当前 Go 版本不支持此 overlay')
        overlay = stage / 'overlay.json'
        overlay.write_text(json.dumps({'Replace': {
            str(original): str(root / 'scripts/ohos/gcc_android_ohos.c')
        }}), encoding='utf-8')
        clang = llvm / ('clang.exe' if os.name == 'nt' else 'clang')
        flags = ['-target', TRIPLE, '--sysroot=' + str(ndk / 'sysroot'), '-D__MUSL__']
        # Go's Android linker adds -llog even though this target does not use it.
        subprocess.run([clang, *flags, '-x', 'c', '-c', '-', '-o', 'empty.o'],
                       input=b'/* no Android logging */\n', cwd=stage, check=True)
        subprocess.run([llvm / 'llvm-ar', 'rcs', 'liblog.a', 'empty.o'], cwd=stage, check=True)
        cc = subprocess.list2cmdline([str(clang), *flags]).replace('\\', '/')
        env = dict(os.environ, GOOS='android', GOARCH='arm64', CGO_ENABLED='1', CC=cc,
                   CGO_LDFLAGS='-Wl,-z,max-page-size=16384 "-L' + stage.as_posix() + '"',
                   CGO_LDFLAGS_ALLOW=r'-Wl,-z,max-page-size=16384')
        library = stage / target.name
        subprocess.run([go, 'build', '-mod=readonly', '-trimpath', '-buildmode=c-shared',
                        '-ldflags=-s -w', '-tags=netgo,openharmony_compat',
                        '-overlay=' + str(overlay), '-o', library, './bridge'],
                       cwd=native, env=env, check=True)
        verify_library(llvm, library)
        target.parent.mkdir(parents=True, exist_ok=True)
        library.replace(target)
        print(target)
