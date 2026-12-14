# 执行顺序

- [ ] 依赖 P0 的构建接口，设备验收可集中在 P5 联测。
- [ ] Go overlay 只在构建期生效。检查最终 HAP 内核心库、版本和 ELF，设备压力验证列入 P5。
- [ ] 执行验证并留存结果。python -B scripts/build_ohos_poc.py --offline、go test -tags=openharmony_compat ./core -run TestHarmony
- [ ] 对照基线复核失败项，在任务内记录证据和遗留项。
