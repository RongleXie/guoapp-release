# 执行顺序

- [ ] 依赖 P2 的构建接口，设备验收可集中在 P5 联测。
- [ ] 在 Go 核心用本地测试服务覆盖正常与异常响应，设备复测 DNS、HTTPS、断网与恢复，保持 TLS 验证。
- [ ] 执行验证并留存结果。go test -tags=openharmony_compat ./core -run TestHarmony、真机联网与离线切换
- [ ] 对照基线复核失败项，在任务内记录证据和遗留项。
