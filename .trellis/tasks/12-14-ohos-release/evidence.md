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

## 设备进度

复核保留的 DevEco 工程时，仓库 `lib` 下的 Dart 文件和 `scripts/ohos/app` 顶层 ArkTS 文件共 230 个与副本逐字节一致。该工程的未签名 HAP 仍对应原表中的 `4EAC6927…`，适合继续调试。签名后的验收记录须标明实际使用的工程与包摘要，不能沿用干净复构建的 `10c7db90…`。

HDC 曾连接 ARM64 手机 SUP-AL90，系统 7.0.0.111，API 26。使用单包查询和设备端过滤复核，检查时正式应用未安装。复构建时 HDC 显示无设备，尚缺匹配的签名包。未执行安装、启动、FFI 压力、播放、系统交互、升级或回滚。后续记录签名包摘要、系统、版本、首屏、路径与文件往返、网络恢复、音视频结果、内存和升级前后数据。设备标识、证书、配置和原始日志保留在本机。
