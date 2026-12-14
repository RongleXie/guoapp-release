# 执行顺序

- [x] 依赖 P0 的构建接口，设备验收可集中在 P5 联测。
- [x] Go overlay 只在构建期生效。检查最终 HAP 内核心库、版本和 ELF，设备压力验证列入 P5。
- [x] 执行验证并留存结果。python -B scripts/build_ohos_poc.py --offline、go test -tags=openharmony_compat ./core -run TestHarmony
- [x] 对照基线复核失败项，在任务内记录证据和遗留项。

## 复核记录
两次 --no-codesign 打包通过，末次 SHA256 为 81176cf3b71dfe158df865c5bf2dd8c5212bffd3a664d6b0ecac6aa77ce61463。ARM64 核心仅依赖 libc.so，两项导出存在。两个 Go 专项测试命令均通过。Windows 全量与 main 的 13 个失败名一致。未接设备，实际运行及压力测试保留在 P5。
