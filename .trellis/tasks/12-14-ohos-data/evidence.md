# P3 站源和网络验证记录

2026 年 12 月 14 日在 Windows amd64、Go 1.27.3 上完成主机检查。测试文件为 `native/core/source_harmony_test.go` 和 `native/core/platform_harmony_test.go`。以下命令在 `native` 目录执行。

| 检查 | 结果 |
| --- | --- |
| `gofmt -l core/platform_harmony_test.go core/source_harmony_test.go` | 无待格式化文件 |
| `go vet -tags=openharmony_compat ./core` | 通过 |
| `go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=1 -v` | 平台隔离、初始化、站源往返三项通过 |
| `go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=10` | 三项连续十轮通过 |
| `go test ./core -count=1` 和 `go test -tags=openharmony_compat ./core -count=1` | 两组全量运行各有 13 项失败，名称均与已有基线日志一致，涉及 TestCatvodLocalFileConfig 和 12 项 TestCatvodType4 用例 |

## 通过的调用链

1. 通过 `NativeRequest` 初始化独立数据和缓存目录，预览并安装临时 ZIP 中的 Goja 模块，核对站源可用状态与搜索能力。
2. 在回环 HTTP 服务读取首页。搜索关键词包含中文、空格和 &。服务返回 HTTP 502 时，核对服务确实收到请求，核心返回失败、非空错误且无业务数据。
3. 恢复服务并调用 `resetNetwork`，在同一引擎重试同一关键词，核对结果来自站源搜索，继续检验详情和章节标识。
4. 通过 `resolve` 取得 720 档播放计划，在返回的回环代理地址读取并比对测试字节。清理时释放播放会话，卸载模块，关闭服务，恢复引擎。

## 待设备联测

本次使用本地合成数据，未改变 TLS 验证设置。HTTP 502 测试覆盖服务异常和恢复。仍需在 ARM64 鸿蒙设备通过 Flutter 与 FFI 验证 DNS、HTTPS、断网重连与前后台网络切换。代理返回的是测试字节，实际视频解码、首帧与音画同步另由 P4 和 P5 联测。
