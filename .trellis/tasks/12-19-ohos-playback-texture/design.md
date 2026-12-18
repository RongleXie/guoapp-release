# Design

## Current output path

```text
MPV / hwdec=auto
    ↓
vo=gpu-next
    ↓
OhosVideoController wid
    ↓
Flutter TextureRegistry.SurfaceTextureEntry
    ↓
SurfaceTexture / NativeImage consumer
    ↓
Flutter Texture
```

问题集中在最后一层 `OH_NativeImage_AcquireNativeWindowBuffer()` 周期性失败。修复对象是鸿蒙 `media_kit_video` 外部纹理和 Flutter TextureRegistry 的生产消费契约。

## Investigation plan

1. 从 `ErBWs/media-kit` 固定提交建立只读审查副本。
2. 检查：
   - `media_kit_video/ohos/src/main/ets/.../VideoOutput.ets`
   - Flutter OHOS `SurfaceTextureEntry`
   - `setTextureBufferSize`
   - `ohos_external_texture.cpp`
   - MPV `wid` 绑定、尺寸更新和销毁路径
3. 用本地最小 HAP 打点记录：
   - buffer request/flush/acquire/release
   - texture resize
   - surface recreation
   - PiP 切换
4. 根据结果分类为上游 fork bug、Flutter OHOS texture 契约问题、工程调用时序问题或设备固有限制。

## Fix strategy

优先在鸿蒙实现内处理：

- 失败时安全跳帧，不阻塞渲染线程。
- 保持 buffer 请求、flush 和 release 顺序。
- 尺寸变化时先完成旧 buffer 排空再调整。
- 重建 Surface 时避免旧 Texture 持续消费。
- 保留现有主页面 Flutter Texture 方案，不先改 XComponent。

工程侧只做诊断和调用时序修正，不重复引入平台分支逻辑。

## Validation

- 静态：鸿蒙专项 Python 测试、Flutter analyze/test、Go core 与 openharmony_compat。
- 真机：同一剧集四组对照，固定采集窗口和错误频率。
- 回归：PiP、切集、旋转、暂停恢复、后台回前台。
