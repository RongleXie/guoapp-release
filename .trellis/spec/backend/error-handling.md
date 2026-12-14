# error-handling

NativeRequest 处理 JSON，成功检查 ok 与 data，失败保留 error。参考 platform_harmony_test.go 的 nativeEnvelope 解码。禁止将解析失败当成功。
