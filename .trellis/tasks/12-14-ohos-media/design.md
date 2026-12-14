# 设计与风险

复用 PlaybackSession，固定 ErBWs MPV 依赖，核验 ARM64 库。与 AVPlayer Texture 对照首帧、资源释放及前后台。

平台差异集中在适配层。若新增回归，回退该阶段的分支提交并复验上一阶段。
