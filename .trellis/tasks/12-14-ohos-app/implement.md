# 执行顺序

- [ ] 依赖 P1 的构建接口，设备验收可集中在 P5 联测。
- [ ] 以 lib/main.dart 为入口，独立锁定 OHOS 插件，复用根 assets 和 packages，按 operatingSystem 选择 FFI。
- [ ] 执行验证并留存结果。flutter analyze、flutter test、python -B scripts/build_ohos.py、真机重启与文件往返
- [ ] 对照基线复核失败项，在任务内记录证据和遗留项。
