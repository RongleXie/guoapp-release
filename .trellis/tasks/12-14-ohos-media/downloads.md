# P4 下载、缓存和合并核验

2026 年 12 月 14 日，Windows amd64 主机，2.5.46+240 代码，Flutter OHOS 独立锁文件，Go 1.27.3，FFmpeg 9.0.2。构建包中使用的 ARM64 库仍需在鸿蒙设备调用。

## 已修复的差异

1. 解包 ARM64 Release HAP，核对 libavformat.so.60、libffmpegkit.so.5、libffmpegkit.so.5.6.0 与 libffmpegkit_napi.so 的选项字符串。libavformat.so.60 含 allowed_extensions 与 video_track_timescale，四个文件均未发现 extension_picky。鸿蒙 HLS 转换保留本地协议白名单及 allowed_extensions，去掉当前库未提供的 extension_picky。其他平台沿用原参数。
2. 合成两段 2 秒 H.264 + AAC 视频，经 MP4 与 HLS 两条转换路径输出。视频时间基分别为 1/12288 与 1/90000，直接 concat 流复制后时长达到 28.436116 秒，触发应用完整性校验。新下载在鸿蒙统一设置 -video_track_timescale 90000，复测时长 4.066576 秒，音频与视频轨均存在。原有下载文件保持原状。该修复覆盖新转换的文件，既有异构文件与其他编码需单独测试。

## 复验命令和结果

在 native 目录运行以下命令。

~~~powershell
gofmt -l core/download_harmony_test.go core/platform_harmony_test.go core/source_harmony_test.go
go vet -tags=openharmony_compat ./core
go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=10
~~~

格式与 vet 通过，四项主测试连续十轮通过。TestHarmonyDownloadMedia 使用本机回环 HTTP 服务，检查 MP4、HLS 首次下载、离线播放列表重写、缓存字节、重复请求时的缓存复用、缺失文件识别及仅补下缺失分片。此组 HTTP 载荷为固定测试字节。

在已完成依赖解析并复制 scripts/ohos/app/test 的隔离 Flutter 工程运行以下命令。主机 PATH 需要含带 libx264 的 ffmpeg 及 ffprobe，常规测试默认跳过依赖外部命令的用例。

~~~powershell
dart analyze lib/download_converter.dart test/download_converter_test.dart test/ohos_download_media_test.dart
flutter test --no-pub --dart-define=GUOAPP_FFMPEG_SMOKE=true --reporter expanded test/ohos_download_media_test.dart test/download_converter_test.dart test/download_merge_test.dart test/merge_queue_test.dart test/download_overview_test.dart test/download_export_test.dart
~~~

上述静态分析无问题。合计 30 项通过。额外检查 merge_queue、merge_actions 和 ffmpeg 适配目录，仅 merge_actions.dart 现有 Material 导入产生一条弃用提示。真实视频测试用 DownloadConverter.arguments 与 DownloadMerge.arguments 生成参数，调用主机 FFmpeg 和 FFprobe，逐个核验视频、音频与时长，保留 0.3 秒容差。其余单元测试验证转换参数、队列、取消及失败路径。测试中旧凭据清理会记录 Flutter binding 未初始化的日志，未影响断言。

## 待设备验收

鸿蒙合并输出默认在应用文档目录的「合并视频」中。确认实际存储位置、可访问性和重名处理。通过真实 FFmpegKit 与 FFprobeKit 执行 MP4、HLS、纯音频及跨集拼接，检查进度、取消、后台暂停、前台恢复、临时文件清理及合并成品播放。此处未验证用户可见的外部文件导出，也未运行 ARM64 编解码。
