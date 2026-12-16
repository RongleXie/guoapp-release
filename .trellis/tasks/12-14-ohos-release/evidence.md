# 2.5.46+240 构建与验收记录

2026 年 12 月 14 日，Windows amd64。上游基线 2bf1191，应用集成 e1aa749，Go 回归 55a7f30。构建步骤和设备命令见[开发说明](../../../docs/ohos.md)。

## Flutter 全量测试

| 主机运行环境 | 通过 | 跳过 | 失败 | 基线以外的失败用例 |
| --- | ---: | ---: | ---: | ---: |
| 普通 Flutter 3.50.3 上游基线 | 474 | 5 | 44 | — |
| 普通 Flutter 3.50.3 鸿蒙分支 | 483 | 5 | 43 | 0 |
| Flutter OHOS 3.50.0 预览版隔离工程 | 491 | 6 | 43 | 0 |

普通 Flutter 两次使用相同的临时锁文件，重解析 8 项依赖，仓库根锁文件未改动。基线主运行有 43 项失败，单独补跑 explore_page_test.dart 中的 desktop mode switches tabs and back without key or controller conflicts，10 分钟后超时，合计 44 项。去除临时目录前缀后，按测试文件与用例全名逐条比对失败记录。分支两套环境的 43 项失败同名，均出现在基线中。基线 resource_settings_editor_test.dart 的 system proxy monitor pauses polling in background and resumes on foreground 本轮未复现。尚不能认定该问题已修复。

按文件统计，android_spiders 11 项、explore_feed 7 项、local_store 6 项、incognito_browse 和 local_store_access 各 4 项、explore_page 和 window_resize 各 3 项、follow_list、glass_button、module_export、playback_session、smart_load 各 1 项。两组全量测试均未通过。

## 独立验证

- OHOS 静态分析 152 条 info，无 warning 或 error。文件选择器 8 项通过，画中画新增 7 项用例。主机 FFmpeg 与 FFprobe 下载合并相关测试共 30 项通过。详见[媒体记录](../12-14-ohos-media/downloads.md)。
- Go vet 通过。合入下载用例后，4 项 Harmony 测试连续十轮通过。普通与兼容模式全量各有 13 项既有 Catvod 失败。详见[站源记录](../12-14-ohos-data/evidence.md)。
- 设备脚本 12 项通过。真实 SDK 拒绝未签名 Release。首次安装、启动及升级的成功路径用模拟响应覆盖。
- 打包检查 13 项、候选清单 6 项通过。合计 31 项 Python 测试通过。6 个改动脚本的 Ruff 与 Pyright 检查通过。

## 未签名 ARM64 产物

| 文件 | SHA-256 |
| --- | --- |
| guoapp-debug-unsigned.hap | `9C5C95160AA2BE537BF67E7F4D70DA4ABAF3E06D62C71069F96E804D9963EF02` |
| guoapp-release-unsigned.hap | `4EAC6927EBDF01EA1B408BC0EF6147D5E143E4E43DEAC9A575F6FBB3ECAFD912` |
| guoapp-poc-unsigned.hap | `18D8178C998DDE054E3373D421A6512686B9D6963333D41D63D594EE177E1D7D` |

解包确认三者版本均为 2.5.46+240。正式包名为 `com.ronglexie.guoapp`，验证包名为 `com.ronglexie.guoapp_poc`。签名后须重新计算文件摘要。

## 已提交源码的复构建

原表记录的是提交前的产物。原 Release 的 Go 元数据包含 ac6ffef 和 vcs.modified=true。为使后续签名包能够追溯到源码，另取 7ba61ef72b03959e41d4d95040bb833c87f2e191 干净副本，保留原产物并重新运行离线 Release 构建。解包后对 libduanju_core.so 运行 go version -m，确认 vcs.revision 与该提交完全一致，vcs.modified=false，GOARCH 为 arm64，标签为 netgo,openharmony_compat。复构建前后工作树均为空。

新未签名 Release 共 123529574 字节，SHA-256 为 `10c7db90c7bae8140cdbd9b28b505a372a30f64d16d67dde5445c6a6be91a6f0`。与原包逐项比较，变化的成员为 ets/modules.abc、libapp.so 和 libduanju_core.so。保留两个摘要供区分。仅在本地 build/ohos/rc-2.5.46-240-7ba61ef 保存该 HAP、20 项 Go 模块依赖与 16 个 ARM64 文件的清单、现有许可文本和 SHA256SUMS。清单已回读校验，媒体组件及站源的分发授权尚待单独核实。

跨盘复测时系统临时目录位于 F 盘，Pub 缓存位于 C 盘。原脚本在处理 FFmpeg 插件时触发 Hvigor 00303231。修改后在保留同一跨盘设置的情况下自动选用 C 盘临时工程，复用上述核心成功构建 Debug。对真实 Debug、Release 和验证包分别检验了 15、16 和 2 个 ARM64 动态库。临时副本移除 libavcodec.so.60 后，检查明确报告 libavdevice.so.60 缺少该依赖。未修改原始签名工程。

验证包构建已接入共用打包与校验函数。使用新版脚本、7ba61ef 独立副本的源码和离线 Dart 依赖重新构建 Debug 验证包，包名和版本与原验证包一致，包内 Flutter 与 Go 两个 ARM64 库通过检查。新包 SHA-256 为 `0ec3f67d4c94772154ec70288b4f3d2600e996c2383016e1d9b90d8251abe994`。原工程和原有产物均保留。

## 候选清单和媒体文件复核

使用 `scripts/ohos_release.py` 对 7ba61ef 干净副本执行独立复核。新目录 `build/ohos/rc-audit-7ba61ef` 内 6 个文件的 SHA-256 均经独立回读。与原清单比对，HAP、16 个库的大小、摘要及直接依赖、20 项 Go 模块、版本和锁文件摘要均一致。新清单使用 `revisionScope` 限定为 Go 核心，`signatureVerified=false` 表示未验签。

| 输入 | SHA-256 | 与候选包的比对 |
| --- | --- | --- |
| FFmpeg Kit 74c2fda 的 `ohos_ffmpeg_kit.har` | `556e6cf865780b200a1e6bab36716675ad6d9dcff72c6a12f59ce3c7ef5c7f09` | 11 个 ARM64 文件逐一匹配，包含 C++ 运行库和 FFmpeg Kit 的两个版本化文件名 |
| media-kit 33bb9f4 的 CMake 指定的 `libmpv_aarch64.zip`，发布标记 20260715 | `ac8b176dc4c86f4772d62ff530762ec187c3c46383bf2d476870d17dad806e5b` | 压缩包仅含 `libmpv.so`，其摘要与 HAP 内文件一致，均为 `672e98d497199a89e20893979ecec686dee1113bbe1b609c9a9266aa1679bd32` |

FFmpeg HAR 内的 `package/oh-package.json5` 写有 MIT，`package/LICENSE` 为 LGPL v3。锁定仓库的 `ohos/src/main/cpp/doc/ffmpeg-kit/README.OpenSource` 标注 LGPL-2.0。三处说明可能涉及不同组件，须逐项确认适用范围。MPV 压缩包中没有许可文本，需另核对对应构建所用源码、编译选项及声明。公开分发前还须复核站源和渠道授权。文件一致性检查只能确认本次成品使用的字节。

### 同一候选包中的两组 FFmpeg

对照时还核对了 7ba61ef 候选包中各个 ELF 的版本、配置和许可字符串。两组组件需分别登记。

| 用途 | 二进制证据 | 对应构建信息 |
| --- | --- | --- |
| 下载与合并 | libavcodec、libavdevice、libavfilter、libavformat、libavutil、libswresample、libswscale 七个独立动态库均有 LGPL 2.1 或更高版本标记，多处可见 FFmpeg cd9d8e8 | 与上表 FFmpeg Kit HAR 内文件逐一匹配，封装层和 NAPI 声明仍待核实 |
| MPV 播放 | libmpv.so 内有 FFmpeg n8.0、六项 LGPL 3 或更高版本标记及 mpv v0.41.0-dev-g6edeee00a | 上游 scripts/ffmpeg.sh 启用静态构建、version3 和 ohcodec，scripts/mpv.sh 设定 -Dgpl=false，与包内配置一致 |

GitHub 仓库 mpv-ohos/libmpv-ohos-build 的 20260715 发布标签与成功构建 29397317561 均指向 `1bab837e662ffa47ce51efd0720d3ed7c4988944`。发布附件摘要与本地 ZIP 一致。download/deps-version.sh 引用 FFmpeg n8.0 和 ErBWs/mpv 的 feat-ohos-0.41.0 分支。包内版本短哈希在该仓库解析为 `6edeee00a07b9b76f197aa71eee3d029fb090de4`。复查时应保留相应补丁和完整源码版本，单靠分支名无法复现原输入。上述证据用于定位构建来源，尚需确认实际分发所需的声明、源码和授权。

## 独立媒体对照包

执行 `python -B scripts/build_ohos_media_probe.py --offline --check` 完成全流程。在同一 Stage 同步格式化后的最终源码后，再次运行分析、页面测试、Hvigor 打包与验包。Dart 格式检查通过，分析有 2 条 Material 导入弃用提示。两个新增 Python 文件通过 Ruff 和 Pyright。主机用例包括以下内容。

- 5 项 Flutter 测试模拟 AVPlayer 通道，覆盖互斥与定时重播、非法纹理、后台中断、渲染后播放错误、超时与释放失败。初次测试时默认横屏视口未构建结果行，采用 390×844 竖屏复测通过。未执行真实解码。
- 4 项 Python 测试检查正常样本及拒绝后台模式或权限、正式通道、错误样本和缺失 MPV。与原有 31 项合计 35 项通过。

最终 `guoapp-media-probe-unsigned.hap` 为 `com.ronglexie.guoapp_media_probe` 2.5.46+240 Debug，共 230068543 字节，SHA-256 为 `40c8965f5d74f925e07d008a52607e002e210468a3ed185063ef66d743a8aaba`。包内 15 个 ARM64 动态库通过检查，libmpv.so 摘要与上表相同。仅声明 INTERNET 权限，无后台音频模式。ArkTS 字节码包含对照通道和两个媒体插件，未发现正式文档、画中画或媒体控制通道。

FFprobe 确认测试视频为 H.264、640×360、24 fps，音频为 AAC，双轨均为 12 秒。HAP 内样本与构建输入逐字节一致，SHA-256 为 `3eacf6bbbe04e62aaa762c84f3d47d4b9a9666783f34add87231da7407e04f0d`。待依照[同机对照步骤](../../../docs/ohos.md)完成实测。当前没有可用于比较两种播放器出画速度或内存回收的设备数据。

## Windows 主机 FFI 与实际媒体联测

从干净副本 7ba61ef 的 native 目录编译主机 DLL。Go 1.27.3、Zig 0.13.0 的 Windows GNU C 编译器，构建参数为 `go build -mod=readonly -trimpath -buildmode=c-shared -ldflags="-s -w" -tags=netgo,openharmony_compat -o duanju_core.dll ./bridge`。Go 元数据为 windows/amd64、vcs.modified=false，DLL 的 SHA-256 为 `cbc608c441801c76761e83aa76c8a8b0688e28441acc32f8fda85cf6687b355a`。核对过该版本与 d7625b7 的 native 跟踪文件无差异。测试程序和 DLL 留在仓库外。

用 Dart 3.14.0 和 ffi 2.2.0 复用 [验证页](../../../scripts/ohos/poc/lib/main.dart) 的 Core、initialize、exercise 和 Isolate 调用。主机改用临时数据目录、DLL 和 amd64 断言。初始化返回核心 0.2.17、一个站源、业务平台 ohos，Mihomo 不可用。每轮重新检查初始化与平台，再串行读取 1000 次 resourceSettings，随后 4 个 Isolate 各读 250 次。输入由 Dart 释放，输出由 DuanjuFree 释放。两次独立进程共完成 52 万次压力调用，计数不含初始化和恢复检查。

| 进程 | 轮数 | 单轮最短 / 中位 / 最长，毫秒 | 初始 / 末轮 / 空闲 5 秒 / 峰值 RSS，MiB |
| --- | ---: | --- | --- |
| 短测 | 10 | 63 / 73 / 157 | 179.45 / 209.24 / 208.98 / 218.41 |
| 加长测试 | 250 | 38 / 60.5 / 268 | 178.73 / 58.02 / 57.75 / 228.30 |

两个进程均正常退出，无超时。每个进程结束前及长测每 25 轮提交一次 invalidProbeAction，共 12 次。每次必须收到“不支持的应用操作”，随后读取设置成功。长测第 100 轮 RSS 为 211.75 MiB，第 125 轮为 51.86 MiB。RSS 覆盖整个进程，受系统工作集变化影响，不能据此排除泄漏。此处未覆盖鸿蒙 ARM64 的 TLS、动态加载、沙箱路径或设备内存压力。

### Goja 站源到播放代理

使用同一 DLL，通过 Python ctypes 调用 DuanjuRequest 和 DuanjuFree。在临时数据目录安装本地双集 Goja 样例，读取列表和详情。第一集为媒体对照包的原始 MP4，第二集用 FFmpeg 复制音视频流，生成 6 个两秒 TS 分片和 VOD 播放列表。源站与 Go 代理使用不同的回环端口。

按 MP4、HLS、MP4、HLS 顺序执行四次 resolve。每次核对代理端口、会话和实际字节。MP4 共 1291887 字节，HLS 六个分片均经过代理并与源文件逐字节一致。主机 FFmpeg 通过代理同时解码视频和音频，每次从头解码得到 288 帧，从第 6 秒起解码得到 144 帧。四次 release 都返回 true，最后卸载测试模块。此项验证代理输出可解码，手机播放器切集、拖动、出画、声音和历史记录仍需单独验收。

### 双集下载、离线重启与合并

本机联测包 `build/ohos/guoapp-ohos-device-fixture.zip` 共 2607076 字节，SHA-256 为 `835e801f45b88bc9bb2137a54c425aa95368dd12fed01bfbf5c7fd05cae7a19b`。该文件仅留在构建目录。包内有使用说明、Python 回环服务、可导入的 ohoslocaltest 模块、MP4 和 HLS。解压至空目录后独立启动服务，逐一读取 MP4、播放列表和 6 个分片，内容与磁盘文件一致。另验证 MP4 第 128 至 383 字节的范围请求返回 206 和正确字节。

1. 通过同一主机 DLL 安装样例，读取列表。将回环服务切换为返回 HTTP 502，确认搜索“鸿蒙样例 & 1”访问服务并失败。恢复服务、调用 resetNetwork 并重试同一关键词，确认在线搜索结果与列表标识相同，详情含两集。
2. 通过 enqueueDownloads 一次加入两集，等待两个任务进入 converting。调用 beginConversion，采用 [转换器](../../../lib/download_converter.dart) 中的鸿蒙参数执行主机 FFmpeg 转封装，测量时长后调用 finishConversion。两项均为 completed，时长分别为 12.000 和 12.032 秒。
3. 关闭回环服务并退出进程，以相同目录重新初始化。核对安装标识不变、样例站源仍在、两个任务 ID 与完成状态均保留。通过 localPlayback 获取本地成品，FFprobe 分别读取 288 帧视频和 563、564 帧音频。
4. 对两个下载成品执行 concat 流复制，完整解码音视频通过。合并后 24.053333 秒，视频 576 帧、时间基 1/90000，音频 1128 帧、时间基 1/48000。

本次覆盖同版本主机进程重启。HDC 反向转发、手机文件选择器、FFmpeg Kit、实际断网恢复、签名升级后的数据保留仍待真机验证。

## 239 到 240 的升级演练准备

在仓库外以 d7625b7 为基础，将上游 2bf1191 的四处产品变更还原到 1590990 的状态，涉及 playback_preferences.dart、playback_session.dart、settings_sections.dart 和 pubspec.yaml。保留鸿蒙画中画入口。使用 `python -B scripts/build_ohos.py --offline --release` 生成 2.5.45+239。此版本仅用于演练，未曾作为本项目的正式鸿蒙版发行。

| 产物 | 字节 | SHA-256 |
| --- | ---: | --- |
| guoapp-upgrade-baseline-239-unsigned.hap | 123544902 | 4a28064c6a6fcc036a5095bd4c5375af0aefa78b1a597aa044cdff4406968da2 |
| 首次构建的 guoapp-release-unsigned.hap，240 | 123561286 | 4eac6927ebdf01ea1b408bc0ef6147d5e143e4e43deac9a575f6fbb3ecafd912 |

两份 HAP 与各自 Stage 产物摘要相符。包名均为 com.ronglexie.guoapp，Release，debug=false。module.json 的 app 部分仅版本号和版本名变化，module 部分一致。入口为 entry / EntryAbility，保留后台音频、网络及后台运行权限。8 个插件、3 个通道和 16 个 ARM64 库检查通过。所有库的直接依赖相同，14 个库逐字节一致，libapp.so 与 libduanju_core.so 有差异。两包 Go 元数据均为 vcs.modified=true，分别记录 d7625b7 与 ac6ffef。上述比较无签名证据。

### 播放偏好与回滚风险

在独立 Flutter OHOS 测试工程载入两版实际 PlaybackPreferences，依赖按锁文件离线解析。14 项现有测试与 2 项跨版本测试通过。239 保存的倍速、清晰度、弹幕过滤、后台播放、自动画中画、音量增强和跳过片头片尾等偏好由 240 读取后，序列化结果与原数据一致。新增的 frameInterpolation60 和 qualityEnhance 默认关闭。

在 240 开启两个新选项并交给 239 读取，公共字段保留。239 重新序列化后丢弃这两个选项，240 再次读取时恢复为关闭。回滚演练应保留 240 原始备份，单独核对两项设置。真机升级前，两个版本各用自身源码的 scripts/ohos_device.py 验签，使用同一签名身份与递增版本号。已安装 240 的设备跳过 239 首装，保留现有数据。

### 2026 年 12 月 15 日存储回归

旧版新增、删除或清空搜索记录后只更新了文件。随后保存倍速时，旧的内存快照覆盖了搜索记录。一次复现中，settings.json 中的列表为空，上一份 .bak 仍有“鸿蒙样例”。修复后先完成写入，再更新内存并通知。已经覆盖的记录无法通过此改动自动恢复。

在 Windows 的 Flutter OHOS 隔离工程中，模拟 SharedPreferences 初始化状态并使用真实 LocalFiles 目录。六个独立进程按 239 写入、240 升级和导入、240 重开、239 读取并修改、240 恢复、240 最终重开运行，全部通过。239 最后写入搜索词以避开旧缺陷。核对了收藏、第二集进度 6.25/12 秒、深色主题、倍速、后台播放、弹幕过滤和搜索记录。239 改写后两项新偏好回到关闭，导入原 240 备份后恢复开启。拒绝 schema=999 的备份后原数据不变。主机缺少旧凭据清理插件，未验证该功能。这次演练不包括真机安装升级。

使用仓库 test/flutter_test_config.dart 初始化站源。local_store.dart 与 local_store_test.dart 静态分析通过，搜索专项 4 项通过。对 local_store、incognito_browse、local_store_access 三组测试，d7625b7 对照为 55 通过、14 失败，修复后 60 通过、11 失败。按文件和用例名核对，单条删除、100 条搜索备份和重置设置保留记录三项恢复通过。新增两项通过，剩余 11 项在对照中均可复现。未重新运行全量套件。

恢复 Pub 缓存时按锁文件重新检出长路径中断的依赖，复核 FFmpeg HAR 和 MPV ZIP 的 SHA-256。独立构建的 `guoapp-storage-240-unsigned.hap` 共 123561153 字节，SHA-256 为 `3640cc11752a25ee9408b1e681a5ca2d008652e09ba00e33581ec4979402afab`。Release 包标识、16 个 ARM64 库及直接依赖、插件和通道均通过检查。新 Stage 的 230 个 Dart 和 ArkTS 文件中有 11 个仅换行符不同。两个 240 包版本号相同，不能作为递增版本升级对。

## 2026 年 12 月 15 日 GitHub Actions 云构建

私有库 RongleXie/guoapp 仅启用鸿蒙工作流，六个继承的工作流均为 disabled_manually。main 为上游 bebb81e（2.5.54+248）。推送到 feat/ohos-poc 后自动执行，构建步骤与下载命令见[云构建说明](../../../docs/ohos-ci.md)。以下时间使用北京时间。

首轮 [49341427733](https://github.com/RongleXie/guoapp/actions/runs/49341427733) 在下载 Go 模块时因磁盘不足而中止。修复只在 GitHub 托管的 Linux 虚拟机上运行，检出源码前释放闲置工具空间。未删除本机工程。

[49343953570](https://github.com/RongleXie/guoapp/actions/runs/49343953570) 对应 fd98c2626fc7080cd38063ba7e8491d2b9ddc4b8。任务从 01:09:05 至 01:21:23，共 12 分 18 秒，其中构建与校验用时 10 分 35 秒。根分区可用空间从 13G 增至 35G。云端检查通过，正式 Release 包为 com.ronglexie.guoapp 2.5.46+240，含 16 个 ARM64 库。Go 核心导出 DuanjuRequest、DuanjuFree，直接依赖 libc.so。正式打包检查还覆盖插件注册、三条平台通道、权限及后台音频声明。

| 对象 | SHA-256 |
| --- | --- |
| GitHub 产物 16785673665，ZIP 共 123550968 字节 | `3ba274bb0c1ebad8ef46204d51561187909304dd368a752edc92f355a3caf5c6` |
| 运行日志中的 guoapp-release-unsigned.hap | `8014dd59626cb84e3f4b7ce9cdfaaf33620768348877aab02594280fafed676f` |

产物保留一天，接口返回的到期时间为 2026 年 12 月 16 日 01:21:04。工作流没有签名、发布或安装步骤。该次运行没有执行 Flutter 和 Go 全量测试。

本机只保存了 `build/ohos/cloud-49343953570/` 下的 HAP 和 SHA256SUMS。原始 ZIP 的长度与摘要匹配 GitHub 产物接口。HAP 共 123550594 字节，摘要与清单及日志一致。独立运行 verify_hap 复核正式包、16 个 ARM64 动态库及直接依赖、8 个插件和 3 个通道。Go 元数据确认提交 fd98c26、工作树干净、20 项模块依赖及目标标签。与本机存储修复版比较，16 个 ARM64 库中只有 libapp.so 和 libduanju_core.so 摘要不同。另有 armeabi-v7a 和 x86_64 两个目录，各只有 libaki_jsbind.so 与 libc++_shared.so，不具备完整运行条件。验收范围限 ARM64。

### 工具预检修复后的复跑

Bash 合并查询两个命令时，只命中任意一个就可能返回成功。拆开检查 hvigorw 和 ohpm，验证两者齐全时通过，缺任意一个或全部缺失时均停止。actionlint、bash -n 和 35 项 Python 脚本测试通过。

[49419032168](https://github.com/RongleXie/guoapp/actions/runs/49419032168) 对应 a80a67b0ec5bdf12cd2493c33d8f76da99cb11a6。任务从 07:24:45 至 07:34:34，共 9 分 49 秒。云端再次从 13G 释放至 35G 可用空间，通过打包、16 个 ARM64 库及导出检查并上传。与上次成功运行相比，仅更新预检脚本及构建规范，应用版本相同。两次产物各自核对摘要，不能作为递增版本升级对。

| 对象 | SHA-256 |
| --- | --- |
| GitHub 产物 16824450987，ZIP 共 123550968 字节 | `d5432fb2a67036b9f5450fd68cb84dcc8c77b31fac16f89687800e7026b18c5e` |
| 运行日志中的 guoapp-release-unsigned.hap | `60bf2486dcba25fe9a511a4ffaef28255fe3aa95e1ba210a3857725694566d1e` |

本次通过运行日志及产物接口复核，云端到期时间为 2026 年 12 月 16 日 07:34:12。仅下载前一次成功运行的包进行本机交叉验证。

## 设备进度

旧 DevEco 工程的 230 个文件在存储修复前与当时源码逐字节一致。其未签名 HAP 仍对应原表中的 `4EAC6927…`，缺少搜索记录修复。验证修复时选用存储回归一节的新 Stage 或已核验的云端包。签名后的验收记录须标明实际使用的工程或运行编号与包摘要。

HDC 曾连接 ARM64 手机 SUP-AL90，系统 7.0.0.111，API 26。使用单包查询和设备端过滤复核，检查时正式应用未安装。复构建时 HDC 显示无设备，尚缺匹配的签名包。尚未在手机上执行安装、启动、FFI 压力、播放、系统交互、升级或回滚。后续记录签名包摘要、系统、版本、首屏、路径与文件往返、网络恢复、音视频结果、内存和升级前后数据。设备标识、证书、配置和原始日志保留在本机。

## 2026 年 12 月 15 日上游 2.5.54+248 同步

基线为上游 `bebb81e`，鸿蒙合并点为 `4f9dd69`。`lib/local_store.dart` 保留最近搜索队列写入修复，`native/core/module_catvod.go` 继续使用 `AppPlatform` 并删除未使用的 `runtime` 导入。Go 静态检查、Dart 分析、核心初始化及下载测试通过。Windows 路径、CatVod 脚本和 Mihomo 单飞用例在上游复现。`TestHarmonySourceRoundTrip` 因模块声明本机 IP 失败，保留正式校验。云端运行 `49478580680` 成功生成 123994942 字节的未签名 HAP，真机验收待完成。

## 2026 年 12 月 15 日上游 2.5.55+249 同步

本轮锁定 `7b7582b`，私有 `main` 从 `bebb81e` 快进 4 笔。独立工作区合并为 `dab7e97`，鸿蒙分支合并点为 `5217320`。共 46 个文件，涵盖红果 1.0.14 两级榜单、日历刷新、界面调整和 0.01 倍速步进。无冲突，画中画仍传递播放器，两个锁文件均保持不变。验包期间上游已推进至 250，后续提交留给下一轮。

| 检查 | 结果 |
| --- | --- |
| Flutter 分析 | 153 条信息提示，无警告和错误 |
| Flutter 测试 | 7 个文件共 98 项，87 项通过。核心桥接、剧集数据流、剧集合并、榜单和播放偏好五个文件全部通过 |
| 存储、日历 | 3 项测试尝试关闭内置红果，另有 3 项日历测试各超时 10 分钟，随后停止余下 5 项。干净上游 `7b7582b` 复现 3 项存储失败和首项日历超时，其余两项超时未独立复验 |
| Go 专项 | `go vet -tags=openharmony_compat ./core` 通过。平台、初始化、MP4/HLS 下载、离线播放、回环重连和预加载等专项通过 |
| Go 全量 | 默认模式失败 15 项，干净上游复现相同 15 项。鸿蒙兼容模式失败 18 项，多出的两个 Python 站点支持断言及 `TestHarmonySourceRoundTrip` 在 248 鸿蒙分支复现。保留平台限制及模块地址校验 |

云端运行 `49491687088` 由 `5217320` 的推送触发，构建成功。只上传未签名 HAP 和摘要，跳过创建 Release。未执行真机安装、升级或播放验收。

| 下载复核对象 | 字节数 | SHA-256 |
| --- | ---: | --- |
| Artifact `16855459549` 的 ZIP | 124033940 | `bf1fb0e6a8e8d92a6df41edefc1c2a1c81164245cba26e7c7a84b3716ff34ca0` |
| `guoapp-release-unsigned.hap` | 124033566 | `6a05605545c699e8ace3e7d92d572013eacbec9ab3e5a32a9fc0b2238ed80f43` |

ZIP 摘要与 GitHub 记录一致，HAP 摘要与 `SHA256SUMS` 及构建日志一致。以本机 SDK 复核 `com.ronglexie.guoapp` 的 `2.5.55+249` Release 包，ZIP 完整性、16 个 ARM64 库及依赖、Go 与 MPV 导出、插件和通道均通过。Go 核心的 `vcs.revision` 为 `5217320e4dc4a5a632072258e4282af31a38caa4`，`vcs.modified=false`，标签为 `netgo,openharmony_compat`。

## 2026 年 12 月 15 日历史版本补发

在私有仓库依次补发两个原始 HAP。248 取自运行 `49478580680`，249 使用运行 `49491687088` 的本机核验副本。按各自构建提交生成清单与许可，草稿中的七个附件逐一核对 SHA-256 后发布。再用自动发布脚本只读核对两个标签指向、远端摘要、`SHA256SUMS` 及 `inventory.json`，检查通过。保留已有 240。

| Release 标签 | 原始未签名 HAP 的 SHA-256 |
| --- | --- |
| `ohos-v2.5.54+248-4f9dd69` | `5bc7785b5a13c2f3442f2ce254d6eeb6051eda8cc5655ae8eedad6c7c5fb8efb` |
| `ohos-v2.5.55+249-5217320` | `6a05605545c699e8ace3e7d92d572013eacbec9ab3e5a32a9fc0b2238ed80f43` |

## 2026 年 12 月 15 日自动归档与上游 2.5.56+250 同步

同版本推送的对照运行 [49505897475](https://github.com/RongleXie/guoapp/actions/runs/49505897475) 对应 `1c4672f`，版本仍为 249。构建成功并上传一天期 Artifact，跳过 Release 步骤，保留 249 的原始归档。

私有 `main` 快进至 `ee5f551`。独立工作区合并为 `799692c`，鸿蒙分支合并点为 `9f644b4`，两个提交的文件树一致。合并涉及 56 个文件，无冲突。清理了上游 `docs/index.html` 的行尾空白。保留模块包 128 MiB 限制、画中画播放器绑定和 Go 的 `AppPlatform` 判断。依赖解析产生的根锁文件临时变动已还原。

| 检查 | 结果 |
| --- | --- |
| Flutter 分析 | 153 条信息提示，无警告和错误 |
| Flutter 测试 | 10 个文件共 110 项，107 项通过。3 项内置红果开关测试与 249 已知失败一致。本轮未重跑日历超时用例 |
| Go 专项 | `go vet -tags=openharmony_compat ./core` 通过。榜单、平台、下载、播放等 11 项重跑全部通过。`TestPlaybackReopensUnreachableLoopback` 首次因重连前后地址相同失败，单独重复 20 次均通过，根因未确定 |
| Go 全量 | 默认模式失败 15 项，鸿蒙兼容模式失败 18 项，两份失败清单均与 249 一致 |

推送 `9f644b4432ea1c3168238d5f0e319aeb3c1dba56` 触发 [49512660048](https://github.com/RongleXie/guoapp/actions/runs/49512660048)。云端任务耗时 14 分 17 秒，完成打包、上传、版本判断和七份附件校验，自动发布 [ohos-v2.5.56+250-9f644b4](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.56%2B250-9f644b4)。标签指向构建提交，发布后为 Latest。中文说明与 `CHANGELOG.md` 的 250 小节一致，包含上游和鸿蒙提交、运行编号、构建时间、摘要与未签名提示。

| 下载复核对象 | 字节数 | SHA-256 |
| --- | ---: | --- |
| Artifact `16866346842` 的 ZIP | 124052652 | `464b28d17acd0f870d8a4f772f978d2d9fb306d422ebe63699a7f107f0d27e24` |
| `guoapp-release-unsigned.hap` | 124052278 | `f50e1e7fd305d839dedd36d3f1e598d9ed5831a04e7f91cf5d78d6ab20db5ce3` |

本机下载远端清单时曾间歇失败，重试后 `tag_target`、`check_existing` 和 `verify_archive` 全部通过。七份附件均为 uploaded，Release 清单中的六条摘要与 GitHub 一致。下载的 Artifact ZIP 通过完整性及摘要检查，HAP 与两个来源的 `SHA256SUMS` 均相符。

本机 SDK 复核 `com.ronglexie.guoapp` 的 `2.5.56+250` Release 包通过。16 个 ARM64 库的大小、摘要和直接依赖、20 项 Go 依赖及鸿蒙锁文件摘要与 `inventory.json` 一致。Go 核心提交与构建提交相同，`vcs.modified=false`。发布前后对照 240、248 和 249，三版的目标提交、发布时间、附件数量和 HAP 摘要均未改变。本轮未签名，未安装或进行真机验收。

## 2026 年 12 月 15 日 251、252 与 253 逐版归档

| 版本 | 上游提交 | 鸿蒙构建提交 | 云端运行 | 原包复核 |
| --- | --- | --- | --- | --- |
| 2.5.57+251 | `db4662316dd65f55ce1a6739605b487e461cb25e` | `9fc177e99670659be060f93bf2b3d4556a957347` | `49529576793` | Artifact 与 HAP 摘要、七份附件、16 个 ARM64 库、20 项 Go 依赖均通过。首次创建草稿遇到 GitHub HTTP 500，确认无残留后重跑成功。 |
| 2.5.58+252 | `b021cfb679e017eff00906b3ab5e16d3d02fe88a` | `af79d99f027039a37d8d1748ad443de02ede36bf` | `49544600418` | 自动发布后下载复核通过，七份附件和依赖清单与构建提交一致。 |
| 2.5.59+253 | `de8af3ab0fc6dd4ece0a0b02eab0152cc040582b` | `5026c43d0c7d50b755ec68e4b67747e340841971` | `49551854463` | Artifact `16886390848`，ZIP 大小 124258380 字节，SHA-256 为 `cafd10bbf9f88e6cb735ac1435543db102d2af6b81ef88be7e26ec318bd1eda2`。未签名 HAP 大小 124258006 字节，SHA-256 为 `a87e08935d1055d16533861fb1510715f77fbb2dd97b6777642dd23e814d129c`。通过 `scripts/ohos_verify_archive.py` 下载原 Artifact 并重建清单与许可摘要。 |

253 发布后，上游同版本新增五笔修复并合入至 `40606ea`。私有 `main` 已原样快进到该提交，原 253 Release 和标签保持不变。公开上游随后继续推进到 `3c61988`，包含播放手势、剧评与红果 1.0.15、诊断及工作流变化，等待下一轮人工审阅后合并。

## 2026 年 12 月 15 日自动化与回归进展

- 私有库默认分支已切换为 `feat/ohos-poc`，`main` 继续作为上游原样镜像。每日巡检在默认分支运行，只读报告待处理状态。
- 六个继承工作流已启用。两个同步任务改为只读核对，多平台构建按提交独立归档，Apple 与 Linux 依赖构建保留手动触发且不覆盖已有资产，运行器抢不到时自动重跑的任务保留原触发方式。
- 多平台预检运行 `49575103360` 成功，目标标签计划为 `app-pre-v2.5.59-253-3dc790fe...`，未实际构建或发布多平台包。
- Go 回归修复后，默认模式 228 通过、2 跳过、0 失败，鸿蒙兼容模式 231 通过、2 跳过、0 失败。两种模式的 `go vet` 均通过。
- Flutter 云回归先发现鸿蒙依赖与测试口径问题，修复后全量结果收敛到单个封面节流定时器用例。补时钟推进后，运行 `49585250590` 通过静态分析，734 项通过、8 项跳过、0 项失败。
- 当前没有连接鸿蒙设备，未完成签名安装、启动、播放、后台播放、画中画、升级和回滚验收，不能据此宣称真机通过。

## 2026 年 12 月 15 日同步至上游 7d3dc7d 与发布判断

- 合入范围为 `40606ea` 之后至 `7d3dc7d` 的 13 笔上游提交，仍为 2.5.59+253。内容包括播放手势、剧评、诊断证据、红果模块 1.0.15 和榜单口径调整。
- 三处冲突已处理。工作流保留私有分支规划、独立标签和不可变归档，同时吸收上游只拉五平台安装包的校验。上游新增的安卓先行与补资产入口不进入私有解析器，相关入口已从可选项移除并补回归测试。
- Go 更新清单拆分后，鸿蒙清单与统计通道继续保持禁用。普通平台的官方清单兜底和统计分离逻辑保留，鸿蒙兼容标签下只跳过不适用于该平台的用例。
- 本地验证通过。归档测试 8 项通过，鸿蒙脚本测试 70 项通过、1 项按环境跳过。Go 默认与鸿蒙兼容全量测试均通过，兼容模式静态检查通过。
- 鸿蒙同版构建运行 `49602929173` 成功，仅上传一天期 Artifact，未创建新 Release，判断为不需要为该同版后续提交另发鸿蒙 Release。
- Flutter 全量云回归运行 `49603160656` 通过静态分析和 776 项测试，8 项跳过、0 项失败。
- 多平台仅预检运行 `49603151374` 成功，目标标签为 `app-pre-v2.5.59-253-3f10ae7188c61a54d6dec5f17dc751d65a49315e`，没有实际构建或发布。
- 私有库没有 Android 正式签名 Secrets 和仓库变量，因此本轮不发布正式多平台包。配置正式签名后可对同一提交单独运行正式发布。
- 公开上游已升至 2.5.60+254 的 `ea188ce`，包含 WebDAV 同步和 75 个文件变化，需另开同步轮次，不能与本轮 253 构建混用。
## 2026 年 12 月 16 日同步上游 2.5.60+254

- 上游目标提交为 `ea188ce0fff538ac30911d6e59c8c0679f56c6ca`，版本 `2.5.60+254`。独立同步工作树合并提交为 `20a9c9edaca2f7118fa8bcad92df94402d893353`，已原子推送到私有 `main` 和 `feat/ohos-poc`。
- 本轮引入 WebDAV 云同步、局域网换机迁移、同步信封校验、冲突裁决、图片缓存分档、榜单缓存和播放器调整。Go 默认模式与 `openharmony_compat` 模式全量测试均通过，归档脚本 8 项测试通过。
- 鸿蒙安全边界：`scripts/ohos/app/pubspec.lock` 的 `flutter_secure_storage` 为 10.3.4，且没有 OHOS 实现。当前鸿蒙启动流程不接 WebDAV 自动同步，设置页也隐藏 WebDAV 卡片，防止密码写入普通偏好或明文文件。Android、iOS、Windows、macOS、Linux 保留系统凭据库实现。
- 本机 Flutter OHOS 3.35.7 无法解析 `google_mlkit_translation 0.15.1` 的 Flutter >=3.44 要求，因此未完成本地 Dart/Stage 编译。CI 推送运行 `49668359288` 在 `ubuntu-24.04` 准备作业 `runner_id=0`、零步骤失败。
- 全平台客户端 Artifact 仍沿用提交 `65c1401` 的 Android、Windows、Linux、macOS 成功产物。当前提交没有匹配的 iOS Artifact，不能创建完整客户端 Release。独立 iOS 工作流运行 `49659858349` 使用 `macos-14`，同样零步骤取消。

## 2026 年 12 月 16 日同步上游 2.5.60+254

- 上游目标提交 ea188ce0fff538ac30911d6e59c8c0679f56c6ca，版本 2.5.60+254。独立同步树合并提交 20a9c9edaca2f7118fa8bcad92df94402d893353，已原子推送到私有 main 和 feat/ohos-poc。
- 引入 WebDAV 同步、局域网换机迁移、同步信封冲突裁决、图片缓存分档和播放器更新。默认 Go 与 openharmony_compat 全量测试通过；归档脚本 8 项测试通过。
- 鸿蒙安全边界：scripts/ohos/app/pubspec.lock 中 flutter_secure_storage 锁定 10.3.4，Stage 未包含 OHOS 凭据插件。本轮鸿蒙启动不接 WebDAV 自动同步，设置页隐藏 WebDAV 卡片，避免密码降级到普通偏好或明文文件。
- 鸿蒙本地 Dart 验证未完成：可用 OHOS Flutter 为 3.35.7，低于 google_mlkit_translation 0.15.1 要求的 3.44；Pub cache 也缺少 flutter_lints 6.0.0。

## 2026 年 12 月 16 日全客户端发布状态

- 最新已完成多平台构建 Artifact 来自提交 65c140178b190783ee313c14ec4f4e481e4446e2，Android、Windows、Linux、macOS、Android mapping 和模拟器冒烟 Artifact 均未过期。Flutter 四分片、Go、签名核验、四个平台构建及 Android 模拟器冒烟全部通过。该提交早于 254，不能代表 254。
- 上游 iOS Artifact 属于提交 3c61988，与当前目标提交不同，未复用。
- iOS 单独工作流运行 49656699982、49658616239、49659550197、49659858349 全部在 runner 分配前零步骤失败或取消。
- 多平台准备作业 49650451775、49652100202、49654558099、49655583288 均显示 runner_id=0、无 runner 名称、无步骤。GitHub Actions 权限启用正常，但 Ubuntu/macOS 托管 runner 均无法分配。
- 当前没有已发布的全客户端 Release。现有成功 Artifact 继续保留，不用错误版本的 iOS 包补齐。

## 2026 年 12 月 16 日同步上游 2.5.61+255

- 上游提交 7468f008f6e9f42fba2a0636e79b0eb79d1d302c，版本 2.5.61+255；鸿蒙同步提交 e03b49c737a4deebb434d84af99f2131760b67c7。已原子推送私有 main 镜像和 feat/ohos-poc。
- 变更包括拒绝慢站导致的请求队列无限增长、封顶目录更新缓存、低内存播放器降档、模块导出可取消进度、拼音搜索守卫及搜索联想字面高亮。
- 默认 Go 与 openharmony_compat Go 全量测试通过，go vet 两种构建标签通过，归档脚本 8 项测试通过。Flutter/HarmonyOS Stage 未运行，唯一可用本机 OHOS SDK 为 3.35.7，低于项目依赖要求。
- 推送触发 OHOS 构建运行 49672614201，prepare/build job 未获得 runner，steps 为空。此前全平台发布成功产物仍是较早提交 65c1401，不能代表本版本。

## 2026 年 12 月 16 日同步上游 2.5.63+257 与发布判断

- 上游目标提交为 `2058bc9aa34c2da0eeb3005022fc5550c1cb42ed`，版本 `2.5.63+257`，包含 256 的启动稳定性与远程开关，以及 257 的网络恢复判定修复。鸿蒙同步提交为 `5b39b0506d868aab7beca5ed63e16e797264aac7`，已原子推送私有 `main` 和 `feat/ohos-poc`。
- 本地验证通过。Go 默认与 `openharmony_compat` 全量测试均通过，两种标签的 `go vet` 通过；归档脚本 8 项、鸿蒙脚本 71 项（1 项按环境跳过）、下载页脚本 2 项通过。
- 远程开关会访问上游公开配置并缓存明确停用结论。鸿蒙端与普通端使用同一启动判定，配置不可用时放行；二进制没有新增本地凭据写入。
- 推送触发的鸿蒙构建运行 `49689890399` 在作业开始前失败，步骤为空。当前提交未生成鸿蒙 Artifact，也没有新的客户端 Release。
- GitHub Actions 月度额度已耗尽时，托管运行器返回 `runner_id=0`，重复重跑不能恢复。应等待计费周期重置或增加额度后再运行云构建与发布。