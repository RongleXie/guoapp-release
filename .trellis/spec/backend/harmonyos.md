# HarmonyOS 核心、打包与安装

## 1. 适用范围

修改 Go 目标平台、模块请求、媒体缓存、原生依赖、打包或设备脚本时执行。主机测试覆盖业务逻辑，目标设备负责加载、线程和网络实测。

## 2. 接口

- `python -B scripts/build_ohos.py [--offline] [--release] [--check]` 构建正式入口，`scripts/build_ohos_poc.py` 构建 FFI 验证包。
- `verify_hap(project, hap, identity, product=True, *, mode=None, check_stage=False)` 校验解包内容。`identity` 由包名、版本名和整数版本号组成。
- `python -B scripts/ohos_device.py <hap> [--target ID] [--install | --upgrade] [--start] [--signer-sha256 HEX]` 只接受正式应用。

## 3. 数据与环境

环境变量见 [构建说明](../../../docs/ohos.md)。从根 pubspec.yaml 取版本。未指定 `BUNDLED_MODULES` 时内置 hongguo。Go 以 android/arm64 编译，通过 overlay 和 `openharmony_compat` 适配运行时，业务平台为 ohos。最终 ELF 提供 `DuanjuRequest` 与 `DuanjuFree`。验签、内容检查与安装共用本地快照。

## 4. 错误处理

| 条件 | 预期行为 |
| --- | --- |
| HTTP 502 | 返回失败和错误信息，无业务数据，服务恢复后可重试 |
| 缓存缺片 | 补齐对应分片，保留其他有效内容 |
| 版本冲突、缺库、插件缺失、未签名 | 阻止相应构建或部署步骤 |
| 单包查询失败 | 设备端复核安装列表，状态未知时停止首次安装 |
| 多设备未指定目标、升级缺上版证书链摘要或版本未递增 | 停止操作，保留已有应用 |

## 5. 示例

无操作参数时只在主机验签。首次安装需确认包不存在。升级传上版已核验的证书链 SHA-256，与新包一致且已装版本更低才执行替换。仅启动时核对已装版本，不能据此断言设备二进制与本地包完全一致。

## 6. 测试断言

在 native 下执行 `go vet -tags=openharmony_compat ./core` 和 `go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=10`，检查平台隔离、初始化、模块安装、代理字节、恢复、缓存与释放。在根目录执行 `python -B scripts/test_ohos_device.py -v`，覆盖失败响应、签名缺失、目标歧义、版本、安装确认及启动后 PID。真机额外验证 FFI 压力、HTTPS、冷启动和升级数据。

## 7. 常见错误与修正

按 GOOS 判断业务平台会打开 Android 专用功能，应读取 AppPlatform。只检查构建前的 .so 会漏掉打包差异，应检查最终 HAP 内的导出与 NEEDED。HDC 返回码为零时还要核对命令文本、版本与进程。
