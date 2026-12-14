# 执行顺序

- [x] 复用播放会话，锁定 MPV 与 FFmpeg，检查 ARM64 依赖，接入系统媒体控制与画中画。
- [x] 验证输出面切换、缓存补片和转换合并。见[媒体测试](downloads.md)和[全量对照](../12-14-ohos-release/evidence.md)。
- [ ] 真机播放 MP4/HLS，检查跳转、切集、历史、下载与合并、后台音频和画中画。对照 AVPlayer Texture 的首帧和资源释放。
