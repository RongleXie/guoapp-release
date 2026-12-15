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

对照应用独占 `guoapp/media_probe`。无参调用依次为 `path() → String`、`prepare() → int`、`play() → void`、`release() → void`。MPV 仅调用 path，播放器与输出面由 media-kit 管理。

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
