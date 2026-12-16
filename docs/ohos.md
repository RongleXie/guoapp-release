# 糖果 HarmonyOS 开发与验收

当前同步基线为上游 `2058bc9`（2.5.63+257），鸿蒙合并提交 `5b39b05`。私有 `main` 镜像上游原样，鸿蒙代码在默认分支 `feat/ohos-poc`。鸿蒙上暂不显示 WebDAV 配置，因 Stage 锁文件没有 OHOS 安全凭据插件，不能安全保存 WebDAV 密码。独立私有库 `RongleXie/guoapp` 的默认分支为 `feat/ohos-poc`，`main` 保留上游原样。九个工作流已启用，其中同步与巡检任务只读。已归档 240、248、249、250、251、252、253 七个未签名 ARM64 HAP，257 尚未完成云端构建验收。客户端全平台 Release 仍未创建，iOS 缺少匹配当前提交的 Artifact。详见[历史包下载与复核](ohos-ci.md)和[主机回归与真机进度](../.trellis/tasks/12-14-ohos-release/evidence.md)。

## 从哪个目录开发和签名

| 用途 | 位置 | 操作 |
| --- | --- | --- |
| 维护源码和同步 GitHub | `git rev-parse --show-toplevel` 输出的目录 | 修改 lib、native 和 scripts，在这里执行构建脚本 |
| 维护鸿蒙模板 | `scripts/ohos/app/` | 修改 ArkTS、适配包、独立 pubspec 与锁文件 |
| 本次 Flutter 副本 | 脚本打印的 `Stage project`，通常位于 `%TEMP%/guoapp_<随机串>` | 调试或签名时用 `--keep-stage` 保留 |
| DevEco 签名 | 上一行目录下的 `ohos/` | 打开含 AppScope、entry 和 build-profile.json5 的目录 |
| 本地构建产物 | 源码根目录下的 `build/ohos/` | 核验包名、版本和摘要，不提交 HAP |

正式包、FFI 验证包和媒体对照包每次构建都会新建一个 Stage。脚本默认在成功或失败退出时回收本次临时工程，保留仓库 `build/ohos/` 下的产物。失败后目录里可能仍有上一次的 HAP，使用前核对本次退出状态和包摘要。强制终止进程或文件被占用可能留下临时目录。

**需要在 DevEco 中签名或保留失败现场时，启动构建前加 `--keep-stage`。** 例如执行 `python -B scripts/build_ohos.py --release --keep-stage` 或 `python -B scripts/build_ohos_poc.py --keep-stage`。等待脚本结束后，打开日志所示工程的 `ohos/` 子目录。仓库根目录的 `ohos/` 只存放中间产物。临时副本不会跟随源码更新，后续构建也不会清理此前保留的副本。请单独保管签名材料，避免系统清理临时目录时丢失。

## 构建

Windows 上，正式应用的 Stage 和 Pub 缓存需要在同一盘符上，否则 Hvigor 可能报 00303231，指出插件 srcPath 无法转为相对路径。源码仓库仍可放在其他盘。构建脚本先检查系统临时目录，再考虑本地应用数据目录下的 Temp 和 Pub 缓存旁的 guoapp-temp。自定义 PUB_CACHE 时使用绝对路径。以构建日志输出的 Stage project 为准。

Windows 已验证 Python 3.10、PyYAML、Go 1.27.3、DevEco Native SDK 26.0.1.130、Flutter OHOS oh-3.50.0-preview 提交 `9b4e3db89ed77afbfe625e074e78b70e4c6d928e` 和 Dart 3.14.0。浅克隆若被识别为 0.0.0-unknown，本次只在该提交的本地 SDK 副本加 3.50.0 标签并重新生成 bin/cache/flutter.version.json，实际仍为预览版。不要推送 SDK 标签。安装 Git LFS 并确认固定版本的 FFmpeg HAR 已完整下载。

将 `$dev` 与 `$flutterOhos` 设为 DevEco Studio 和 Flutter OHOS 根目录，在仓库根目录执行。

~~~powershell
$env:HOS_SDK_HOME = "$dev/sdk"
$env:DEVECO_SDK_HOME = "$dev/sdk"
$env:JAVA_HOME = "$dev/jbr"
$env:Path = "$flutterOhos/bin;$dev/tools/ohpm/bin;$dev/tools/hvigor/bin;$dev/tools/node;$dev/sdk/default/openharmony/toolchains;$dev/jbr/bin;$env:Path"
flutter --version
python -B scripts/build_ohos.py
python -B scripts/build_ohos.py --release
python -B scripts/build_ohos_poc.py
~~~

三个命令分别生成 `guoapp-debug-unsigned.hap`、`guoapp-release-unsigned.hap` 和 `guoapp-poc-unsigned.hap`。仅构建核心可用 `python -B scripts/build_native.py --platform ohos`。`--offline` 仅控制 Dart 依赖解析，首次获取 Go、Flutter 和 OHPM 组件仍需联网。正式入口的 `--check` 在打包前运行分析与全量测试，遇到现存失败会停止，当前产物与回归测试分开执行。

## 实现与核验

1. 使用真实 `lib/main.dart`，从根 pubspec 读取版本，独立锁定插件。默认内置 `bundled-modules/hongguo`，显式指定 `BUNDLED_MODULES` 可替换默认集合。Go 采用 android/arm64 编译和 musl overlay，`openharmony_compat` 隔离 Android 更新包、Python 和外部内核。变更工具链后复查 TLS 兼容层和线程行为。
2. 固定 ErBWs/media-kit 提交 `33bb9f4b7aa6ec3ea205de3a2570d5c19e658526`，FFmpeg Kit 提交 `74c2fda161913d1161771a0fbc8cf51ba6bcdd16`，核验 HAR 的 SHA-256。播放复用 MPV，AVSession 负责系统控制，独立 XComponent 承接画中画。合并默认写入应用文档目录的“合并视频”。外部导出、历史异构文件和真机编解码仍待验收。
3. 打包后核对 ZIP 完整性、身份、构建模式、权限、后台音频、八项插件和文档、媒体、画中画三个通道。检查引擎、Go FFI 导出、MPV ABI 与动态依赖及 FFmpeg NAPI。Release 还需包含 libapp.so 并关闭调试。详见[前端接口](../.trellis/spec/frontend/harmonyos.md)和[原生检查](../.trellis/spec/backend/harmonyos.md)。

## 在同一台手机上对照 AVPlayer Texture 和 MPV

仓库中的 [对照页和原生入口](../scripts/ohos/media_probe/) 使用单独的包名 `com.ronglexie.guoapp_media_probe`。正式应用继续使用 MPV。先按上文准备工具链，再把支持 libx264 和 AAC 的 FFmpeg 加入 PATH。首次解析 Dart 依赖时去掉 `--offline`。

~~~powershell
python -B scripts/test_ohos_media_probe.py -v
python -B scripts/build_ohos_media_probe.py --offline --check --keep-stage
~~~

脚本生成 12 秒的本地测试图和音频，运行页面测试，再检查 `build/ohos/guoapp-media-probe-unsigned.hap` 内的样本、ARM64 库、插件和通道。需要真机时，另行打开这次输出的 Stage 下的 `ohos/`，用对照包自己的身份在 DevEco 配置调试签名。保留正式工程的签名配置。正式应用安装脚本仅接受 `com.ronglexie.guoapp`。固定版本的 media-kit 会拒绝模拟器。

1. 使用同一台 ARM64 手机、同一份签名对照包和同一段缓存 MP4。记录系统版本、包摘要和样本摘要。两种播放器分别做首次和重复播放，轮换测试顺序。首次 MPV 运行包含初始化开销。
2. 每轮选一种播放器。页面从创建前开始计时，排除样本写入时间。AVPlayer 记录 `startRenderFrame` 回调，MPV 记录文件打开且输出面尺寸设置完成。两者触发点不同。用同一帧率录屏，按点击到首个可见测试图的帧数和录屏帧率估算出画耗时，单独记录黑屏、无声和超时。
3. 分别验证手动停止、收到回调 12 秒后自动停止、切后台和重播。记录释放调用耗时和停止前后相同时间间隔的进程内存，观察多轮后内存是否持续增长、音频是否残留。出现“释放未确认”时保留记录并重启应用。
4. 本地样本只能对照渲染与释放。正式应用仍需在真实站源上检查 MP4、HLS、切集、系统控制和画中画。详见[验收记录](../.trellis/tasks/12-14-ohos-release/evidence.md)。

## 生成本地 Release 候选清单

在干净的源码副本中完成 Release 构建，保留该副本的 `build/ohos/guoapp-release-unsigned.hap`。在运行检查工具的仓库根目录执行以下命令。将 `$source` 指向构建时的 Git 根目录，默认使用当前脚本所属仓库。每次给出新的输出目录，避免替换已核验的文件。

~~~powershell
python -B scripts/test_ohos_release.py -v
python -B scripts/ohos_release.py --source $source --output build/ohos/rc-local-001
~~~

工具核对包名、版本、Release 配置和全部 ARM64 动态库，再将包内 Go 核心的提交与源码 HEAD 比对。输出包括 HAP 副本、`inventory.json`、四份现有许可或声明文本和 `SHA256SUMS`。清单中 `revisionScope` 仅指向 Go 核心。Flutter 与 ArkTS 的来源仍需结合构建记录核实。锁文件摘要取自指定源码目录。清单不执行验签，签名完成后按下一节重新验签并记录新摘要。

## 签名、安装与升级

签名前可运行 `python -B scripts/test_ohos_hap.py -v` 检查打包脚本。正式包构建和本地验签都会对 libs/arm64-v8a 内的各个动态库检查 ELF64、AArch64、DYN 和直接依赖。所有依赖必须由该 ABI 的包内文件或 Native SDK 的系统库满足。libc++_shared.so 必须随正式包提供。其他 ABI 中的同名库不能补足 ARM64 依赖。目标设备仍需验证实际加载与解码。

在 DevEco 打开本次通过 `--keep-stage` 保留的正式工程的 `ohos/` 子目录。核对 `AppScope/app.json5` 中的 `com.ronglexie.guoapp`、版本和设备，使用本机匹配的调试签名生成 signed HAP。构建脚本显式禁用签名，重新运行脚本会创建新工程。保管好签名配置、证书、私钥和口令，全部留在本机。

在源码根目录把 `$hap` 设为签名包路径。默认仅在本地校验 SDK 签名、证书链和包内容。设备操作使用同一份验签快照。多台设备时追加 `--target` 和目标标识。

~~~powershell
python -B scripts/test_ohos_device.py -v
python -B scripts/ohos_device.py $hap
hdc list targets
python -B scripts/ohos_device.py $hap --install --start
~~~

首次安装会确认设备中没有该应用。启动后校验版本及 3 秒时的进程，仍要检查首屏和日志。将上版校验输出的证书链 SHA-256 留作升级比对。下一版使用相同应用身份、更高的 versionCode 和对应版本的源码，在备份并核对测试数据后执行。

~~~powershell
python -B scripts/ohos_device.py $nextHap --upgrade --signer-sha256 $previousSigner --start
~~~

## 真机放行和回滚

- 单独签名验证包 `com.ronglexie.guoapp_poc`，在验证页执行串行 1000 次、并发 4 路各 250 次，记录内存、崩溃与异常。正式包安装脚本限定正式包名。
- 正式应用检查冷启、路径、版本、偏好、取消和文件往返、DNS、HTTPS、断网恢复、首页搜索、详情与播放。检查 MP4/HLS、跳转、切集、历史、缓存补片、下载合并、后台控制和小窗返回。与 AVPlayer Texture 对照首帧和资源释放。
- 升级前记录偏好、收藏、播放位置和下载状态，升级后逐项复核。保留上个可用提交、构建环境和已验签产物。出现回归时暂停分发，保留现场，评估数据格式兼容性后用稳定代码、原签名和更高版本号制作修复包。先在测试机验证备份恢复和覆盖升级，避免卸载清空数据。
- 全量回归仍有失败。独立发行前还需完成真机稳定性、升级与回滚演练，复核媒体库、模块及内容分发授权。当前没有公开发行授权。
