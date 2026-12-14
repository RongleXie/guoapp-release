# 执行顺序

- [ ] 依赖 P3 的构建接口，设备验收可集中在 P5 联测。
- [ ] 复用 PlaybackSession，固定 ErBWs MPV 依赖，核验 ARM64 库。与 AVPlayer Texture 对照首帧、资源释放及前后台。
- [ ] 执行验证并留存结果。flutter test、解包检查 libmpv、真机播放与前后台循环
- [ ] 对照基线复核失败项，在任务内记录证据和遗留项。
