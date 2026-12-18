# Flutter OHOS 外部纹理 40601000 根因审查

审查对象：

- Flutter OHOS SDK：`oh-3.50.0-preview`
- Flutter 仓库固定提交：`9b4e3db89ed77afbfe625e074e78b70e4c6d928e`
- OHOS 引擎固定提交：`d55dc4bdf08dd31de6cb88fd8e56c8bccea7656b`
- 引擎源码位置：`F:\tmp\flutter_flutter-ohos\engine\src\flutter\shell\platform\ohos`

## 错误对应源码

真机日志：

```text
ohos_external_texture.cpp(488)
OH_NativeImage_AcquireNativeWindowBuffer() failed or buffer is null, ret = 40601000
```

对应 `ohos_external_texture.cpp` 的 `GetConsumerNativeBuffer()`：

- 第 470–491 行：当 `producer_has_frame_` 为 true 时消费帧。
- 第 483 行调用 `OH_NativeImage_AcquireNativeWindowBuffer()`。
- 第 485–490 行：buffer 为空或返回值非零时记录 ERROR，然后执行：

```cpp
now_paint_frame_seq_num_ = (int64_t)now_new_frame_seq_num_;
```

这一行是引擎的帧序号重同步：消费者拿不到缓冲时放弃这一帧，等待生产者下一次回调。

## 引擎已知注释

`platform_view_ohos.cpp` 第 888–895 行的注释直接提到同类问题：

> Non-Vulkan backends (GL Skia and software) keep the pre-windowing baseline: the token root (OhosEmbedderRootSurface) is Impeller-only — GetContext() is hardcoded nullptr and its frames never MakeCurrent the GL context, so TLHC external textures (OHOSExternalTextureGL) fail to bind and the RS texture-export chain breaks (AcquireNativeWindowBuffer 40601000 loop; WebView renders blank).

说明 `40601000` 循环是 Flutter OHOS 引擎在特定窗口化/GPU 后端组合下的已知故障模式。该注释描述的修复思路是：非 Vulkan 后端直接返回空 embedder，让 raster 使用主窗口 GPU surface。

## 帧消费状态机

`MarkNewFrameAvailable()`（第 213–277 行）：

1. `now_new_frame_seq_num_++`，标记生产者有新帧。
2. 查询 `GET_BUFFERQUEUE_SIZE`。
3. 若消费者落后超过 `max_jank_frame`，主动 acquire 并释放旧帧（slow-consumer skip）。
4. 这里的 acquire 也可能失败并记录同类错误，随后同样把 `now_paint_frame_seq_num_` 重同步到 `now_new_frame_seq_num_`。

`GetConsumerNativeBuffer()`（第 470–584 行）：

1. 消费一帧并更新 `last_native_window_buffer_`。
2. 若落后超过 `MAX_DELAYED_FRAMES`（3），继续跳帧。
3. 尺寸变化场景有 `size_change_buffer_` 保护，避免拉伸画面。
4. 失败路径不会崩溃，只会丢帧并重同步。

## 判定

真机播放期间周期性出现 `ret=40601000` 属于：

1. 引擎层已知的外部纹理 acquire 失败模式。
2. 播放器生产者（MPV wid 输出）与 Flutter raster 消费节奏不匹配时的丢帧保护。
3. 伴随 `No surface available`（Impeller Vulkan 主表面短暂不可用）时更明显。

它不是 `media_kit`鸿蒙 VideoOutput.ets 的直接 bug：该层只做 `registerTexture`、`getSurfaceId`、`setTextureBufferSize`，实际 acquire 在引擎内。

## 修复方向（按优先级）

1. **应用侧缓解（最小改动）**
   - media_kit `VideoOutput.ets` 初始 1x1 buffer 在收到视频尺寸后立即调整，已有逻辑保留；避免重复 `setTextureBufferSize`（已有 w/h 判断）。
   - 播放页避免非必要重建 Texture（已通过 visible 控制，保留）。
2. **引擎侧补丁（需要自建 engine 或等待上游）**
   - 参考 `platform_view_ohos.cpp` 已有注释的思路，确认当前 Vulkan 后端在主窗口/embedder 切换时是否复现 `40601000 loop`。
   - 如复现，考虑对非 Impeller/Vulkan 路径沿用“返回空 embedder”的修复，或对 `GetConsumerNativeBuffer` 失败增加退避，避免每帧打 ERROR。
3. **验收口径**
   - 这些错误是丢帧保护，不是崩溃。判断是否影响体验应结合：截屏差分、主观卡顿、掉帧率。若错误频率高但画面流畅，可视为可接受噪声；若伴随明显卡顿，需要引擎级修复。

## 后续行动

1. 记录本轮结论并提交。
2. 下一轮若继续修复，选择引擎 fork 补丁或应用侧缓解，需单独评估自建引擎成本。
3. 先完成四组增强对照，确认当前错误频率在补帧/画质增强下的变化，再决定是否值得动引擎。
