# 糖果 HarmonyOS 开发与验收

开发基线为 2.5.41+235，独立私有库 RongleXie/guoapp 的 main 保留上游历史。鸿蒙工作在 feat/ohos-poc 上推进，upstream 只用于读取。继承的 Actions 已关闭。任务树见 [.trellis](../.trellis/tasks/12-14-ohos/implement.md)。

## 构建环境

Windows 验证组合为 Python 3.10、Go 1.27.3、DevEco Studio Native SDK 26.0.1.130、Flutter OHOS oh-3.50.0-preview 提交 9b4e3db8、Dart 3.14.0。浅克隆若被识别为 0.0.0-unknown，仅在该提交的本地 SDK 副本加 3.50.0 标签并重新生成 bin/cache/flutter.version.json。标签用于依赖求解，实际仍为预览版。不要推送 SDK 标签。

```powershell
$env:HOS_SDK_HOME = "$dev/sdk"
$env:DEVECO_SDK_HOME = "$dev/sdk"
$env:JAVA_HOME = "$dev/jbr"
$env:Path = "$flutterOhos/bin;$dev/tools/ohpm/bin;$dev/tools/hvigor/bin;$dev/tools/node;$dev/sdk/default/openharmony/toolchains;$dev/jbr/bin;$env:Path"
flutter --version
python -B scripts/build_native.py --platform ohos
python -B scripts/build_ohos_poc.py
```

先把 $dev 和 $flutterOhos 设成 DevEco Studio 与 Flutter OHOS 根目录。验证包脚本会重建核心，单独构建核心可省略。已缓存 Dart 包后可加 --offline，首次获取 Go、Flutter 与 OHPM 组件仍需联网。

## 产物与边界

验证包 build/ohos/guoapp-poc-unsigned.hap 使用独立入口和包名 com.ronglexie.guoapp_poc。构建脚本打印临时 Stage 目录，保留供 DevEco 导入与本地签名。脚本从根清单同步版本，检查 ZIP、元数据、引擎和最终 ARM64 动态库。Go 用 android/arm64 编译并通过 overlay 适配 musl，业务由 openharmony_compat 标记识别为 ohos，排除 Android 更新包、Python 和外部内核。工具链变动后复查 TLS 兼容层。

在 native 下运行 go test ./core -run '^TestDefaultPlatform$' -count=1 和 go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=1。Windows 全量测试基线与分支同有 13 项 Catvod 失败，包含本地路径和 Type4。主机测试无法验证目标系统的 TLS、加载器和线程运行。

## 真机放行条件

1. hdc list targets 确认 ARM64 设备。在 DevEco 本机签名，记录系统、版本、包名及产物校验值。签名配置、证书与口令不入库。
2. 验证页检查沙箱与平台，串行 1000 次、4 路各 250 次并发，检查异常退出、内存、日志。失败时保留设备记录，禁止以构建成功替代。
3. 产品包检查冷启、偏好、备份恢复、文件选择取消、模块搜索和详情、断网恢复、MP4/HLS、切集、后台与历史、下载合并。对照 AVPlayer Texture，记录首帧与资源释放。
4. 同一签名和应用身份覆盖升级，核验用户数据与回滚方案，再核对各平台回归、授权及分发渠道。未经单独授权不公开发布。
