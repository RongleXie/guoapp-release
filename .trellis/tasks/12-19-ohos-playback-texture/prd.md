# HarmonyOS playback texture stability

## Goal

修复鸿蒙 Flutter 外部纹理在基础播放中周期性出现的 Buffer 消费异常，并用同一剧集完成增强功能对照验证，形成可回归的真机证据。

## Background

Mate 70 Air / HarmonyOS 7.0.0.111 / 2.5.84+278 已确认：

- 指定剧集可以正常横屏播放。
- 播放期间 Flutter 鸿蒙外部纹理反复失败。
- 错误位于 `ohos_external_texture.cpp(488)`。
- 错误内容为 `OH_NativeImage_AcquireNativeWindowBuffer() failed or buffer is null, ret = 40601000`。
- 伴随 `no dirty buffer`、`cache not find the buffer` 和 `ReleaseBuffer failed`。

当前不应先调整补帧或画质增强参数，也不应直接重做主播放原生 XComponent。

## Requirements

1. 保持 `ErBWs/media-kit` 固定依赖 `33bb9f4b7aa6ec3ea205de3a2570d5c19e658526`，先建立可审查的本地研究副本。
2. 定位 Flutter 外部纹理 `ret=40601000` 的触发条件，覆盖：
   - Buffer 生产消费节奏。
   - `SurfaceTextureEntry` 生命周期。
   - `setTextureBufferSize` 时机。
   - 横竖屏、切集、暂停恢复和页面切换。
3. 修复必须最小化，不改变 Android、iOS、Windows、macOS 和 Linux 播放行为。
4. 新增或调整鸿蒙专项脚本测试，保证 Surface 生命周期决策可静态回归。
5. 真机验证使用固定剧集“天道余途：苍途问道”，横屏播放，完成四组对照：
   - 基线：补帧关，画质增强关。
   - 增强：补帧关，画质增强开。
   - 补帧：补帧开，画质增强关。
   - 全开：补帧开，画质增强开。
6. 对照至少记录截屏差分、`ret=40601000` 频率、BufferQueue 错误频率、主观卡顿和 CPU、GPU、内存、温度。

## Acceptance criteria

- [ ] `ret=40601000` 根因或明确不可修边界有记录。
- [ ] 鸿蒙外部纹理修复只影响 OHOS 路径。
- [ ] 本地鸿蒙专项脚本测试通过。
- [ ] Flutter analyze 和相关测试通过。
- [ ] Go core 常规与 openharmony_compat 检查通过。
- [ ] 真机生成可安装 HAP 并完成基线播放。
- [ ] 四组对照数据写入任务 evidence.md。
- [ ] 修复后的基础播放没有持续增长的 BufferQueue 错误。
- [ ] 若纹理问题无法完全消除，明确降级策略和实验能力边界。

## Constraints

- 不修改上游业务播放逻辑。
- 不提交签名材料、设备序列号或私有视频内容。
- 不直接覆盖旧 Release。
- 不在修复前开放鸿蒙补帧或画质增强默认能力。
