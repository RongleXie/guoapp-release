 # 鸿蒙端 60 帧补帧与画质增强可行方案

## 1. 结论

当前工程的 60 帧补帧和画质增强来自 MPV 参数组合，不是独立 AI 插帧模型，也不是鸿蒙原生超分能力。鸿蒙端直接复用参数的可行性较低。真机体验差通常由硬件解码回退、Surface 与 Flutter Texture 中转、GPU 后处理缺失、帧时钟不同步和设备温控共同造成。

当前建议先保证稳定播放，再逐级开放增强。鸿蒙默认开启基础播放，60 帧补帧和高成本画质增强默认关闭，只有通过能力探测的设备显示实验功能，掉帧或温度超阈值时自动降级。

## 2. 其他平台的真实实现

### 2.1 60 帧补帧

lib/playback_session.dart 开启补帧时向 MPV 写入 video-sync=display-resample、interpolation=yes、tscale=mitchell、display-fps-override=60。关闭时恢复 audio 同步和 interpolation=no。它依赖 MPV 时间轴插值、真实显示刷新率、播放器时钟和 GPU 后端。工程内没有 RIFE、DAIN、FILM、光流估计或 NPU 插帧模型。

### 2.2 画质增强

开启时使用 lanczos 缩放、mitchell 下采样、sigmoid upscaling、deband 和 sharpen。这属于高质量缩放、去色带和轻度锐化，不是真正的 AI 超分。

### 2.3 自动降级

lib/interpolation_guard.dart 按播放位置和 MPV 掉帧计数采样。连续窗口掉帧率超过阈值时关闭本次播放补帧，状态区分 off、unavailable、active 和 degraded。鸿蒙端必须能正确读取 MPV 属性和掉帧计数。

## 3. 鸿蒙端风险

当前链路为 Flutter 播放控制、Dart media_kit、鸿蒙适配、Stage/XComponent、Surface 或纹理桥接、解码和系统合成。

主要风险包括硬件解码回退、CPU RGBA 转换、Flutter Texture 中转、Surface 重建、VSync 与音频时钟不同步、MPV GPU 后端不完整、1080p 或 4K 增强带来的内存带宽压力和温控降频。

## 4. 分层方案

基础播放层优先硬件解码，失败时记录软件回退，使用原生 XComponent 或 Surface 直出，Flutter 只负责控制层和状态层，处理 Surface 生命周期和音视频时钟。

轻量增强层只开放基础缩放和轻度锐化。720p 可试用，1080p 默认关闭插帧，4K 默认关闭全部增强。暂不启用 deband、sigmoid upscaling 和高成本滤镜。

实验增强层只对能力探测通过的设备开放 MPV interpolation、display-resample 和高质量缩放。

真正 30 到 60 运动补偿需要单独建设 GPU Shader 或 Vulkan compute、运动估计、遮挡处理、帧缓存、异步推理和 NPU 模型，不能把当前 MPV 参数称为 AI 插帧。

## 5. 能力探测

开启增强前记录设备型号、系统版本、真实刷新率、实际解码器、hwdec-current、vo、gpu-api、interpolation 实际值、输出帧率、掉帧、重复帧、解码耗时、渲染耗时、CPU、GPU、内存和温度。

UI 必须区分不可用、已降级、软件处理、硬件处理和已启用，不能只根据偏好开关显示已开启。

## 6. 真机测试矩阵

使用同一设备、同一视频和同一网络测试五组：基础硬解、软件解码、硬解加补帧、硬解加画质增强、硬解加综合增强。每组连续播放至少十分钟，记录首帧、平均帧率、掉帧、解码和渲染耗时、CPU/GPU、内存、温度、音画同步、切后台和旋转恢复。

## 7. 实施顺序

P0：默认关闭补帧和高成本增强，确认硬件解码、原生 Surface、VSync、帧率统计和自动降级。

P1：减少 CPU RGBA 拷贝和 Flutter Texture 中转，使用原生 Surface 直出，处理 Surface 生命周期和音视频时钟。

P2：按设备白名单开放轻量锐化和缩放，限制分辨率和帧率，设置掉帧和温度阈值。

P3：单独评估 GPU Shader、Vulkan compute、NPU 模型和运动估计管线，完成视觉质量、功耗和连续播放验收后再开放。

## 8. 验收门槛

- 1080p 连续播放 30 分钟无持续增长掉帧。
- 音画同步偏差小于 80ms。
- Surface 重建和切后台恢复成功率 100%。
- 硬件解码状态可确认。
- 60Hz 设备输出帧率稳定。
- 温度和功耗没有持续异常上升。
- 人物边缘、字幕和快速运动没有明显重影。
- 失败时自动降级到基础播放。

## 9. 最终建议

鸿蒙端当前应优先交付硬件解码、原生 Surface 和稳定播放。60 帧补帧和高成本画质增强继续作为实验能力，默认关闭并按设备能力开放。基础链路稳定后，再建设鸿蒙 GPU 和 NPU 后处理方案。
# 鸿蒙端 60 帧补帧与画质增强可行方案

## 0. GitHub 参考仓库审查

### 0.1 XHXYT/guoapp_ohos

仓库地址：https://github.com/XHXYT/guoapp_ohos

这是当前检索到的最接近本项目路线的公开仓库。它包含 Flutter 鸿蒙工程、Stage Ability、XComponent、媒体控制、PiP 和播放器 Surface 相关代码。可以参考其鸿蒙工程组织、Flutter Engine 注册、ArkTS 与 Dart 通道、Surface 生命周期和 HAP 构建方式。

该仓库没有发现完整的 RIFE、DAIN、FILM、光流估计、NPU 插帧、Vulkan compute 插帧或 AI 超分管线，不能直接解决 60 帧补帧和画质增强问题。

### 0.2 media_kit、MPV 与 OpenHarmony 示例

当前项目和参考仓库都可以借鉴 media_kit、MPV、OpenHarmony AVPlayer 和 XComponent 的基础播放链路。公开示例主要覆盖基础解码、播放控制和 Surface 展示，没有形成通用的鸿蒙 MPV GPU Render Context、DMA-BUF 零拷贝、原生视频纹理共享或真正运动补偿插帧方案。

### 0.3 GitHub 检索结论

目前没有发现同时具备 HarmonyOS 真机、硬件视频解码、原生 Surface 直出、GPU 后处理、60fps 运动补偿和 AI 超分的成熟公开仓库。商业播放器的 MEMC、AI 插帧和超分多为厂商或闭源实现。

因此本项目应参考 XHXYT/guoapp_ohos 的鸿蒙桥接方式，参考当前项目的 MPV 参数和掉帧降级逻辑，使用 OpenHarmony 原生媒体示例验证硬解和 Surface，不能直接复制某个现成开源仓库获得完整增强能力。

## 0.4 参考价值对照

| 参考对象 | 可以复用 | 不能直接解决 |
| --- | --- | --- |
| XHXYT/guoapp_ohos | Stage、XComponent、Surface、PiP、Flutter 桥接、HAP 结构 | GPU 插帧、AI 超分、NPU 推理、MPV 高级后处理 |
| media_kit/MPV | 播放器 API、MPV 属性、状态回读、滤镜参数 | 鸿蒙设备驱动、原生 Surface 共享和零拷贝 |
| OpenHarmony AVPlayer 示例 | 硬解、原生播放 Surface、生命周期和系统媒体能力 | MPV 插帧算法、跨设备 GPU 后处理 |
| 当前项目 | 播放偏好、MPV 参数、掉帧保护、自动降级 | 鸿蒙完整 GPU/NPU 后处理链路 |
