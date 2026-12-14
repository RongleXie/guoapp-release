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

## 未签名 ARM64 产物

| 文件 | SHA-256 |
| --- | --- |
| guoapp-debug-unsigned.hap | `9C5C95160AA2BE537BF67E7F4D70DA4ABAF3E06D62C71069F96E804D9963EF02` |
| guoapp-release-unsigned.hap | `4EAC6927EBDF01EA1B408BC0EF6147D5E143E4E43DEAC9A575F6FBB3ECAFD912` |
| guoapp-poc-unsigned.hap | `18D8178C998DDE054E3373D421A6512686B9D6963333D41D63D594EE177E1D7D` |

解包确认三者版本均为 2.5.46+240。正式包名为 `com.ronglexie.guoapp`，验证包名为 `com.ronglexie.guoapp_poc`。签名后须重新计算文件摘要。

## 设备进度

HDC 已连接 ARM64 手机 SUP-AL90，系统 7.0.0.111，API 26。使用单包查询和设备端过滤复核，检查时正式应用未安装。尚缺匹配的签名包，未执行安装、启动、FFI 压力、播放、系统交互、升级或回滚。后续记录签名包摘要、系统、版本、首屏、路径与文件往返、网络恢复、音视频结果、内存和升级前后数据。设备标识、证书、配置和原始日志保留在本机。
