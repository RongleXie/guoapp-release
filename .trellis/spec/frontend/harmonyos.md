# Flutter OHOS 与 ArkTS

## 1. 适用范围

修改共享 Dart、选择器、播放会话或窗口时检查普通 Flutter 和生成的 Stage。原生模板、鸿蒙依赖与独立锁文件位于 `scripts/ohos/app`。

AVPlayer 与 MPV 对照仅用于 `scripts/ohos/media_probe/` 生成的独立 Debug 包。对照包不得注册下表中的正式应用通道或声明后台音频模式与长时任务权限。

## 2. 接口

| 通道 | 调用与回调 |
| --- | --- |
| `guoapp/ohos/documents` | `select({multiple: bool, suffixes: List<String>}) → List<String>` 和 `save({name: String, bytes: Uint8List}) → String?` |
| `duanju/media` | Dart 调用 `update`、`clear`，ArkTS 回调 `command` |
| `guoapp/ohos/pip` | 回调 `pictureInPicturePending`、`pictureInPictureChanged`、`pictureInPictureAction`，Dart 调用 `OhosVideoSurface.switchTo(NativePlayer? player, String? surface)` |
| `duanju/device` | Dart 调用 `getBrightness() → double`、`setBrightness({brightness: double}) → void`、`resetBrightness() → void`、`volume() → double`、`setVolume({volume: double}) → void`；ArkTS 使用当前 Stage 窗口读写亮度，系统媒体音量通过 `AudioVolumeManager` 读取、`AVVolumePanel` 写入 |
对照应用独占 `guoapp/media_probe`。无参调用依次为 `path() → String`、`prepare() → int`、`play() → void`、`release() → void`。MPV 仅调用 path，播放器与输出面由 media-kit 管理。

## Scenario: HarmonyOS 播放页亮度与音量手势

### 1. Scope / Trigger

- 横屏全屏播放启用了 `swipeLevels` 时，左侧纵向拖动调节窗口亮度，右侧纵向拖动调节系统媒体音量。
- HarmonyOS 非 TV 形态显示移动端播放“手势与操作”设置，可以关闭亮度/音量手势或启用上下滑动切集；TV 形态不显示移动端手势选项。
- Android/iOS/HarmonyOS 都通过 `duanju/device` 或等价通道调整系统媒体音量。桌面平台与电视形态不启用触屏滑动层。

### 2. Signatures

- Flutter `AppDevice.brightness() → Future<double?>`、`setBrightness(double) → Future<void>`、`resetBrightness() → Future<void>`。
- Flutter `AppDevice.volume() → Future<double?>`、`setVolume(double) → Future<void>`。
- ArkTS `DeviceControls.onMethodCall` 通过 `MethodChannel('duanju/device')` 处理 `getBrightness`、`setBrightness`、`resetBrightness`、`volume`、`setVolume`。
- ArkTS `SystemVolumePanel` 通过 `eventHub` 接收 `EVENT_SET_SYSTEM_VOLUME`，并把 `AVVolumePanel.volumeLevel` 更新为设备整数音量档位。

### 3. Contracts

- `getBrightness` 返回 0–1 的窗口亮度。若窗口亮度为 `-1`（跟随系统），先读取系统 `SCREEN_BRIGHTNESS_STATUS` 并按 255 归一化；读取失败时返回 0.5 作为手势初值，不能将 `-1` 直接传到 Dart 后夹为 0。
- `setBrightness` 接收 `{brightness: number}`，限制在 0.01–1 并应用到当前 Stage 窗口。退出播放页面调用 `resetBrightness`，以 `-1` 恢复系统亮度。
- `volume` 通过 `AudioVolumeManager.getVolumeByStream(audio.StreamUsage.STREAM_USAGE_MOVIE)` 读取系统媒体音量，并归一化为 0–1。
- `setVolume` 接收 `{volume: number}`，归一化到 0–1 后换算为设备整数音量档位，并通过 `AVVolumePanel` 写入系统媒体音量。
- `AVVolumePanel` 只作为驱动件，不作为可见 UI。必须 `width(0).height(0).hitTestBehavior(HitTestBehavior.None)`，不得影响播放层布局和手势命中。
- 新增 ArkTS 文件必须加入 `scripts/build_ohos.py` 的 `APP_ETS_FILES` Stage 复制清单，否则生成工程的 `EntryAbility.ets` 会找不到实现类。

### 4. Validation & Error Matrix

| 条件 | 预期行为 |
| --- | --- |
| 目标平台为 Android/iOS | 保持既有系统亮度/音量处理 |
| 目标平台为 HarmonyOS | 竖向手势回调已注册，亮度走 `duanju/device`，音量走 `AudioVolumeManager` + `AVVolumePanel` |
| 窗口亮度跟随系统 | 用系统亮度设置作为初值；读取失败时用 0.5，释放时恢复 `-1` |
| ArkTS 通道不存在或音频 API 报错 | Dart 保持安全失败，不崩溃；HAP 构建和设备验收不能宣称通过 |
| `AVVolumePanel` 未挂载或尺寸非 0 | 手势可能不生效或覆盖播放 UI，HAP 构建和真机验收不能宣称通过 |
| 新 ArkTS 文件未加入 Stage 清单 | Stage 合成测试失败，阻止发布 |

### 5. Good / Base / Bad Cases

- Good: 从亮度 0.7 起手，短距离上滑后亮度在当前位置继续上升，退出播放页恢复系统亮度。
- Base: 系统亮度设置不可读时从 0.5 起调，仍能平滑工作；音量从系统当前媒体音量起调。
- Bad: 把窗口亮度 `-1` 直接传入 Dart，或未挂载 `AVVolumePanel` 就调用 `setVolume`，都会造成亮度骤降或手势悄然失效。

### 6. Tests Required

- `test/swipe_controls_test.dart` 断言 HarmonyOS 与 Android/iOS 启用滑动层，桌面平台默认不启用。
- `test/settings_batch292c_test.dart` 断言非 TV HarmonyOS 可见移动端手势设置，TV 形态保持隐藏，搜索筛选与实际设置组一致。
- `scripts/test_ohos_stage.py` 断言 `DeviceControls.ets`、`SystemVolumePanel.ets` 与其他正式入口 ArkTS 文件一同复制到 Stage。
- 修改 ArkTS 桥接后运行 `python -B scripts/test_ohos_stage.py`、`flutter test --no-pub test/swipe_controls_test.dart`，并执行实际 HarmonyOS Stage/HAP 构建和真机亮度、音量调节验证。

### 7. Wrong vs Correct

#### Wrong

```dart
if (AppDevice.isHarmonyOS) {
  _session.setVolume(next * 100); // 只是播放器增益，不是系统媒体音量
}
```

#### Correct

```dart
unawaited(AppDevice.setVolume(next)); // HarmonyOS 由 DeviceControls 驱动 AVVolumePanel
```

## 3. 数据契约

对照页将打包样本写入以 `/probe.mp4` 结尾的应用缓存绝对路径。两种播放互斥。AVPlayer 每轮持有一个文件描述符和一个纹理。prepare 返回非负纹理编号，Flutter 挂载 Texture 并完成一帧后才能 play。后台清理与显式 release 共享同一次释放结果，旧实例回调不得完成下一轮请求。

单选上限 1，多选上限 9，返回应用缓存副本路径。保存时写入全部字节并同步到文件，Dart 只接受 file URI。目录选择接口返回 null，合并使用应用文档目录。画中画复用当前播放器，串行保存和恢复原有 wid 与 vo。

## 4. 错误处理

| 条件 | 预期行为 |
| --- | --- |
| 选择或保存取消 | 空列表或 null，不提示成功 |
| 并发打开选择器 | 返回 `busy` |
| 文件名或扩展名非法、读写失败 | 返回 `document_io`，选择失败清理已创建的缓存目录 |
| 后台任务被拒 | 保留前台播放控制 |
| 输出面无效或读回不一致 | 报错并尝试恢复原输出，播放器销毁后避免继续写入 |
| 对照页后台或已有请求、调用顺序不符 | ArkTS 分别返回 `busy` 或 `state` |
| 对照页 prepare 或 play 超过 10 秒 | ArkTS 关闭播放器，未完成的请求收到 `timeout`。Dart 对关键异步步骤另设 15 秒上限 |
| 首帧回调后 AVPlayer 出错且已释放 | release 返回 `playback`，报告播放错误并允许重试 |
| 原生释放超过 5 秒或清理失败 | 保留失败状态，后续 release 仍返回 `release`，页面禁止重播 |

## 5. 示例

对照页正常播放收到回调后 12 秒自动停止。手动停止后可换播放器。回调前切后台时清理旧纹理，恢复前台后忽略迟到回调。非法纹理编号应直接释放，跳过 play。

正常路径为导入 ZIP 后回到模块列表。取消时保留原状态。异常路径包括选错后缀、画中画切换中退出和恢复失败后再次收到停止事件。

## 6. 测试断言

运行 `python -B scripts/build_ohos_media_probe.py --offline --check` 和 `python -B scripts/test_ohos_media_probe.py`。检查互斥、重播、后台中断、异常与释放失败，以及包内 MPV、样本一致性、通道隔离和后台权限。页面测试应使用手机尺寸或滚动到结果行，避免 ListView 尚未构建屏幕外的记录。

生成工程运行 `flutter test --no-pub test/ohos_picker_test.dart test/ohos_video_surface_test.dart test/download_converter_test.dart`，核对选择与取消、通道异常、输出面读回、恢复和释放。设置 `--dart-define=GUOAPP_FFMPEG_SMOKE=true` 运行 `test/ohos_download_media_test.dart`，检查两段 2 秒视频合并后的双轨与总时长。真机检查系统选择器、后台控制、切集和小窗返回后的画面。

## 7. 常见错误与修正

固定版本的 OHOS media-kit 在视频尺寸写入输出面后完成 `waitUntilFirstFrameRendered`。直接与 AVPlayer 的 `startRenderFrame` 相减会混用不同事件。使用同一设备的录屏核对实际出画，独立采样进程内存确认释放趋势。

只等待 MPV 属性写入完成可能漏掉原生拒绝。切换后回读 wid 与 vo，失败时恢复原纹理。直接拼接时间基不同的 MP4 与 HLS 转换结果会造成时长偏差。鸿蒙新转换统一设置 `-video_track_timescale 90000`，旧文件单独检查。
