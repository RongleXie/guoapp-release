#!/usr/bin/env bash
# Run on a fresh GitHub-hosted Linux x64 runner, from the repository root.
set -euo pipefail

pip_build_args=()
case "${OHOS_PIP_DIAGNOSTICS:-false}" in
  false) ;;
  true)
    if [[ "${GITHUB_EVENT_NAME:-}" != workflow_dispatch ||
          "${GITHUB_REF:-}" != refs/heads/public/ohos-pip-lifecycle ||
          "${GITHUB_REPOSITORY:-}" != RongleXie/guoapp-release ]]; then
      echo 'PiP diagnostics require a manual public HarmonyOS preview build' >&2
      exit 1
    fi
    pip_build_args+=(--pip-diagnostics)
    ;;
  *)
    echo 'OHOS_PIP_DIAGNOSTICS must be true or false' >&2
    exit 1
    ;;
esac

work=$(mktemp -d "${RUNNER_TEMP:?}/guoapp-ci.XXXXXXXX")
export PUB_CACHE="$work/pub-cache"
export FLUTTER_ROOT="$work/flutter"
export HOS_SDK_HOME="$work/command-line-tools/sdk"
export DEVECO_SDK_HOME="$HOS_SDK_HOME"
export OHOS_NDK_HOME="$HOS_SDK_HOME/default/openharmony"
export PATH="$FLUTTER_ROOT/bin:$work/command-line-tools/bin:$work/command-line-tools/tool/node/bin:$PATH"
export GIT_TERMINAL_PROMPT=0
# GitCode occasionally truncates the end of a large pack stream. Keep the
# transport on HTTP/1.1 and serialize requests so a retry can reuse the same
# PUB_CACHE instead of starting another parallel transfer.
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=http.version
export GIT_CONFIG_VALUE_0=HTTP/1.1
export GIT_CONFIG_KEY_1=http.maxRequests
export GIT_CONFIG_VALUE_1=1

download() {
  curl --fail --location --silent --show-error --retry 3 --connect-timeout 30 \
    --output "$2" "$1"
  printf '%s  %s\n' "$3" "$2" | sha256sum --check -
}

echo '::group::HarmonyOS command line tools'
# Verify both release parts before streaming them into tar. Avoid a second 2 GB archive.
sdk_url=https://github.com/ErBWs/ohos-sdk/releases/download/26.0.0.821/ohos-sdk-linux-amd64.tar.gz
download "$sdk_url.aa" "$work/sdk.aa" 4321eb328558169e9531594139910a42b1c88057fb09f852be85ff2487e6adbc
download "$sdk_url.ab" "$work/sdk.ab" 26e9ae251e761fbc9ec4e7ad780b5b291130e7824af2324167530941e11ad592
cat "$work/sdk.aa" "$work/sdk.ab" | tar -xz -C "$work"
rm -- "$work/sdk.aa" "$work/sdk.ab"
test -x "$OHOS_NDK_HOME/native/llvm/bin/clang"
command -v hvigorw
command -v ohpm
git lfs version
go version
python3 -m venv "$work/venv"
export PATH="$work/venv/bin:$PATH"
python3 -m pip install --no-cache-dir PyYAML==6.0.2
echo '::endgroup::'

echo '::group::Flutter OHOS 3.50.0 preview'
revision=9b4e3db89ed77afbfe625e074e78b70e4c6d928e
git init -q "$FLUTTER_ROOT"
git -C "$FLUTTER_ROOT" remote add origin https://gitcode.com/CPF-Flutter/flutter_flutter.git
git -C "$FLUTTER_ROOT" fetch --depth=1 --no-tags origin "$revision"
git -C "$FLUTTER_ROOT" checkout -q -b oh-3.50.0-preview "$revision"
# Flutter derives its framework version from local tags on this shallow clone.
git -C "$FLUTTER_ROOT" tag 3.50.0 "$revision"
flutter --version
echo '::endgroup::'

echo '::group::Locked Flutter plugins and native media libraries'
# Resolve the same manifest and local path packages without touching the root lockfile.
# Pub clones Git checkouts from a local mirror, so give Git LFS the upstream URL explicitly.
deps="$work/deps"
mkdir -p "$deps/packages"
cp -R scripts/ohos/app/{pubspec.yaml,pubspec.lock,file_picker,ffmpeg} "$deps/"
cp -R packages/{shared_preferences_windows,media_kit_libs_windows_video} "$deps/packages/"
pub_get_with_retry() {
  local attempt
  for attempt in 1 2 3; do
    echo "Resolving OHOS Git dependencies (attempt $attempt/3)"
    if (cd "$deps" && GIT_LFS_SKIP_SMUDGE=1 flutter pub get --enforce-lockfile); then
      return 0
    fi
    if [[ "$attempt" != 3 ]]; then
      echo "Pub dependency resolution failed; retrying after 15 seconds" >&2
      sleep 15
    fi
  done
  return 1
}
pub_get_with_retry
ffmpeg="$PUB_CACHE/git/ohos_ffmpeg_kit-74c2fda161913d1161771a0fbc8cf51ba6bcdd16"
git -C "$ffmpeg" -c lfs.url=https://gitcode.com/CPF-ApplicationTPC/ohos_ffmpeg_kit.git/info/lfs \
  lfs pull --include=flutter/flutter/ohos/har/ohos_ffmpeg_kit.har
# Reuse the production digest check before committing resources to Go and Hvigor.
PYTHONPATH=scripts python3 -B -c 'from build_ohos import Path, check_plugins; import sys; check_plugins(Path(sys.argv[1]))' "$deps"
mpv="$PUB_CACHE/git/media-kit-33bb9f4b7aa6ec3ea205de3a2570d5c19e658526/libs/ohos/media_kit_libs_ohos/ohos/src/main/cpp"
download https://github.com/mpv-ohos/libmpv-ohos-build/releases/download/20260715/libmpv_aarch64.zip \
  "$mpv/libmpv_aarch64.zip" ac8b176dc4c86f4772d62ff530762ec187c3c46383bf2d476870d17dad806e5b
echo '::endgroup::'

python3 -B scripts/build_ohos.py --release --offline "${pip_build_args[@]}"
cd build/ohos
sha256sum guoapp-release-unsigned.hap | tee SHA256SUMS
cd ../..
# Keep the SDK location available after this script exits for candidate inventory checks.
printf '%s\n' "HOS_SDK_HOME=$HOS_SDK_HOME" >> "$GITHUB_ENV"
printf '%s\n' "DEVECO_SDK_HOME=$DEVECO_SDK_HOME" >> "$GITHUB_ENV"
printf '%s\n' "OHOS_NDK_HOME=$OHOS_NDK_HOME" >> "$GITHUB_ENV"
