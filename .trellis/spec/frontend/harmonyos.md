# Flutter OHOS 与 ArkTS

## 1. 适用范围

修改共享 Dart、选择器、播放会话或窗口时检查普通 Flutter 和生成的 Stage。原生模板、鸿蒙依赖与独立锁文件位于 `scripts/ohos/app`。

## 2. 接口

| 通道 | 调用与回调 |
| --- | --- |
| `guoapp/ohos/documents` | `select({multiple: bool, suffixes: List<String>}) → List<String>` 和 `save({name: String, bytes: Uint8List}) → String?` |
| `duanju/media` | Dart 调用 `update`、`clear`，ArkTS 回调 `command` |
| `guoapp/ohos/pip` | 回调 `pictureInPicturePending`、`pictureInPictureChanged`、`pictureInPictureAction`，Dart 调用 `OhosVideoSurface.switchTo(NativePlayer? player, String? surface)` |

## 3. 数据契约

单选上限 1，多选上限 9，返回应用缓存副本路径。保存时写入全部字节并同步到文件，Dart 只接受 file URI。目录选择接口返回 null，合并使用应用文档目录。画中画复用当前播放器，串行保存和恢复原有 wid 与 vo。

## 4. 错误处理

| 条件 | 预期行为 |
| --- | --- |
| 选择或保存取消 | 空列表或 null，不提示成功 |
| 并发打开选择器 | 返回 `busy` |
| 文件名或扩展名非法、读写失败 | 返回 `document_io`，选择失败清理已创建的缓存目录 |
| 后台任务被拒 | 保留前台播放控制 |
| 输出面无效或读回不一致 | 报错并尝试恢复原输出，播放器销毁后避免继续写入 |

## 5. 示例

正常路径为导入 ZIP 后回到模块列表。取消时保留原状态。异常路径包括选错后缀、画中画切换中退出和恢复失败后再次收到停止事件。

## 6. 测试断言

生成工程运行 `flutter test --no-pub test/ohos_picker_test.dart test/ohos_video_surface_test.dart test/download_converter_test.dart`，核对选择与取消、通道异常、输出面读回、恢复和释放。设置 `--dart-define=GUOAPP_FFMPEG_SMOKE=true` 运行 `test/ohos_download_media_test.dart`，检查两段 2 秒视频合并后的双轨与总时长。真机检查系统选择器、后台控制、切集和小窗返回后的画面。

## 7. 常见错误与修正

只等待 MPV 属性写入完成可能漏掉原生拒绝。切换后回读 wid 与 vo，失败时恢复原纹理。直接拼接时间基不同的 MP4 与 HLS 转换结果会造成时长偏差。鸿蒙新转换统一设置 `-video_track_timescale 90000`，旧文件单独检查。
