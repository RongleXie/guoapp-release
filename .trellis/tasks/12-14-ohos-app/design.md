# 设计与风险

以 lib/main.dart 为入口，独立锁定 OHOS 插件，复用根 assets 和 packages，按 operatingSystem 选择 FFI。

平台差异集中在适配层。若新增回归，回退该阶段的分支提交并复验上一阶段。
