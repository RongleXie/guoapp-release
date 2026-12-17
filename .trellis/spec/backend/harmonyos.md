# HarmonyOS 核心、打包与安装

当前应用发行遵循[私有统一发行](private-release.md)。下面的独立鸿蒙发布命令和 `ohos-v...` 记录仅用于理解旧版本。新版本由公开库统一构建、校验并发布到私有库，不再自动创建独立鸿蒙 Release。设备签名与真机验收契约继续适用。

## 1. 适用范围

同步内置红果模块或榜单时，一并检查模块声明、Go 序列化和 Dart 旧缓存兼容性。

修改 Go 目标平台、模块请求、媒体缓存、原生依赖、打包或设备脚本时执行。主机测试覆盖业务逻辑，目标设备负责加载、线程和网络实测。

私有库 `RongleXie/guoapp` 的 `feat/ohos-poc` 推送按 [.github/workflows/ohos.yml](../../../.github/workflows/ohos.yml) 的路径过滤。只有 GitHub 托管 Linux 虚拟机在检出前释放预装工具空间，保留本机与自托管机器的工具链。

## 2. 接口

- `python -B -X utf8 scripts/ohos_upstream.py [--output 文件.md]` 只读检查分支、版本与归档元数据。
- `python -B -X utf8 scripts/ohos_verify_archive.py --run ID --commit 完整SHA --upstream 上游SHA` 仅用于旧独立鸿蒙发行，在 Artifact 有效期内复核原包。统一发行改用私有统一脚本的 18 附件校验与原公开运行来源。

- 榜单经 `native/core/provider_rankings.go` 传到 `lib/ranking_models.dart`，分别调用 `RankingBoard.fromJson`、`RankingItem.fromJson` 与 `groupRankingBoards`。

- 云端执行 `bash scripts/ci_ohos.sh`，最后调用 `python3 -B scripts/build_ohos.py --release --offline`。按[下载说明](../../../docs/ohos-ci.md)获取产物。默认分支未包含该工作流时，用 `gh run rerun <run-id> -R RongleXie/guoapp` 重跑原提交。
- `python3 -B scripts/ohos_publish.py plan` 根据推送前的 `BEFORE_SHA`、`GITHUB_SHA`、`GITHUB_EVENT_NAME` 和 `PUBLISH_RELEASE` 写入 `GITHUB_OUTPUT`。发布时先用 `scripts/ohos_release.py` 准备候选目录，再执行 `python3 -B scripts/ohos_publish.py publish`。`RELEASE_NOTES` 为可选补充文字。

- `python -B scripts/build_ohos.py [--offline] [--release] [--check] [--keep-stage]` 构建正式入口，`scripts/build_ohos_poc.py [--keep-stage]` 构建 FFI 验证包，`scripts/build_ohos_media_probe.py [--offline] [--check] [--keep-stage]` 构建媒体对照包。
- 验证包使用 `package_hap(..., product=False, mode='debug')`，保留全量 ARM64 检查，跳过正式应用专属插件、通道与权限检查。
- `verify_hap(project, hap, identity, product=True, *, mode=None, check_stage=False)` 校验解包内容。`identity` 由包名、版本名和整数版本号组成。返回以 ARM64 库文件名为键、直接依赖列表为值的映射，供候选清单复用。
- `python -B scripts/ohos_release.py [--source DIR] --output NEW_DIR` 从干净源码副本生成本地候选清单。仅校验 Go 核心的提交来源，验签由设备脚本完成。
- `python -B scripts/ohos_device.py <hap> [--target ID] [--install | --upgrade] [--start] [--signer-sha256 HEX]` 只接受正式应用。

## 3. 数据与环境

私有默认分支为 `feat/ohos-poc`，镜像始终显式指定 `main`。上游巡检用 `GH_TOKEN` 和 `contents: read`，每日 UTC 01:17 或手动触发，输出到 `GITHUB_STEP_SUMMARY`。从 +248 起检查连续归档，不写分支、标签或 Release。

发布需要完整 Git 历史与 `origin/main`。自动归档要求推送前的提交为祖先，构建号递增且版本等于当前提交和基线分支共同祖先的版本。手动发布要求勾选 `publish_release`。标签使用 `ohos-v<版本>+<构建号>-<七位提交号>`。只在私有仓库的鸿蒙分支发布，签名材料留在本机。

榜单的 `group`、`groupName` 和榜单项的 `metricType` 为可选字符串。Go 使用 `omitempty`，Dart 缺省为空串。指标原文保留在 `metric`。

云端在 `RUNNER_TEMP` 下隔离 `PUB_CACHE`、`FLUTTER_ROOT` 和 SDK。锁定 Flutter OHOS 提交与插件依赖，核对 SDK 分卷、FFmpeg HAR 和 MPV ZIP 摘要。产物 `guoapp-ohos-arm64-<完整提交号>` 仅含 `guoapp-release-unsigned.hap` 和 `SHA256SUMS`，保留一天。签名与验签在本机完成。

Windows 上 `create_stage()` 在仓库外新建与 Pub 缓存同盘的目录，避免 Hvigor 错误 00303231。显式 PUB_CACHE 使用绝对路径，默认缓存位于 LOCALAPPDATA 下的 Pub/Cache。不要覆盖开发者已签名的旧工程。`build_stage(keep=args.keep_stage) 默认回收本次新建的 Stage，`--keep-stage` 才保留。云端构建默认回收。签名构建先加 `--keep-stage`，待构建结束后再打开打印的 `Stage project` 下的 `ohos/` 配置签名。仓库产物位于 `build/ohos/`，与 Stage 回收互不影响。Stage 根目录身份变化时不删除替换目录，清理失败只警告，不遮蔽原始构建异常。

环境变量见 [构建说明](../../../docs/ohos.md)。从根 pubspec.yaml 取版本。未指定 `BUNDLED_MODULES` 时内置 hongguo。Go 以 android/arm64 编译，通过 overlay 和 `openharmony_compat` 适配运行时，业务平台为 ohos。最终 ELF 提供 `DuanjuRequest` 与 `DuanjuFree`。验签、内容检查与安装共用本地快照。

## 4. 错误处理

| 条件 | 预期行为 |
| --- | --- |
| 同标签不同目标、孤立标签、遗留草稿或附件不全 | 停止发布，保留原记录 |
| 同一提交重跑且历史归档完整 | 核对原始清单、远端附件摘要与版本，跳过上传 |
| 创建草稿返回 HTTP 500、502、503 或 504 | 分别等待 5 秒、10 秒后重新读取 Release 和标签，仅在两者均不存在时重试，总计最多三次。查询失败则停止 |
| 巡检返回 0、1、2 | 分别表示已同步、待处理、核验失败。1 有报告时发出警告，2 使工作流失败 |
| 自动发布验包发现同名产物 | 按成功尝试起止时间筛选，匹配数不等于一或已过期即失败 |
| 缺少分组名 | 使用分组标识。空榜单返回空列表 |
| 缺少指标类型 | 兼容旧缓存，`isUpcoming` 为假 |
| HTTP 502 | 返回失败和错误信息，无业务数据，服务恢复后可重试 |
| 云端磁盘耗尽 | 对比检出前两次 `df -h /`，区分空间不足与依赖下载失败 |
| 依赖或成品摘要不符 | 停止使用该文件，核对运行号、提交号和下载来源 |
| 缓存缺片 | 补齐对应分片，保留其他有效内容 |
| 版本冲突、缺库、插件缺失、未签名 | 阻止相应构建或部署步骤 |
| ARM64 库架构不符、依赖只存在于其他 ABI、包内缺少 C++ 运行库 | 拒绝正式包。逐库按区分大小写的文件名匹配本 ABI 或目标 SDK 的系统库 |
| 单包查询失败 | 设备端复核安装列表，状态未知时停止首次安装 |
| 多设备未指定目标、升级缺上版证书链摘要或版本未递增 | 停止操作，保留已有应用 |

## 5. 示例

251 的首次尝试已上传 ZIP，随后创建草稿失败。原运行重跑成功产生第二份 ZIP。用成功尝试的产物 ID 验证 ZIP，解包复算 HAP 和其余附件的摘要。重复构建成功但跳过发布时，若字节不同就不能用新包证明旧包。

249 升到 250 时自动发布。250 的日常修改只上传保留一天的 Artifact，鸿蒙专项修复可手动生成独立标签。单独修改文档不触发打包。

存在 `all` 和 `human` 分组时按声明顺序显示并隐藏 `legacy`。仅有旧榜或未分组榜单时保留单组。把所有旧榜一律过滤会丢失旧入口。

修改 `lib/` 下的源码会触发打包。只更新文档时跳过。下载已过期时重跑指定提交，重新记录该次 HAP 的摘要。

无操作参数时只在主机验签。首次安装需确认包不存在。升级传上版已核验的证书链 SHA-256，与新包一致且已装版本更低才执行替换。仅启动时核对已装版本，不能据此断言设备二进制与本地包完全一致。

## 6. 测试断言

执行 `python -B -X utf8 -m unittest discover -s scripts -p "test_ohos*.py"`。覆盖同版本补丁、归档缺口、权限错误、重复尝试、摘要不符及草稿冲突。用私有分支手动触发 `ohos-upstream.yml` 验证令牌权限和任务摘要。

运行 `python -B scripts/test_ohos_publish.py -v`，检查自动与手动触发、中文说明、重复归档、冲突拒绝及 Latest 选择。真实发布还需比对 Git 标签、构建提交与七份附件，包括 HAP、`SHA256SUMS`、`inventory.json` 和四份许可或声明文件。

运行 `flutter test --no-pub test/ranking_models_test.dart`，核对两级分组顺序、旧缓存回退、空列表与预约指标。

工作流变更执行 `actionlint .github/workflows/ohos.yml` 和 `bash -n scripts/ci_ohos.sh`。核对运行分支、提交、任务结果和产物过期时间。下载后使用 `verify_hap(ROOT, hap, product_identity(), mode='release', check_stage=False)` 复核成品。云端生成工程时仍需 `check_stage=True`。

运行 `python -B scripts/test_ohos_hap.py -v`。检查 Windows 临时目录跨盘回退、FFmpeg 版本化文件名、错误架构及跨 ABI 缺库拒绝。每个 ARM64 动态库只调用一次 llvm-readelf，临时文件独立于签名工程。改动解析逻辑时，另用真实包副本去掉 libavcodec.so.60，确认报告缺失依赖。

在 native 下执行 `go vet -tags=openharmony_compat ./core` 和 `go test -tags=openharmony_compat ./core -run '^TestHarmony' -count=10`，检查平台隔离、初始化、模块安装、代理字节、恢复、缓存与释放。在根目录执行 `python -B scripts/test_ohos_device.py -v`，覆盖失败响应、签名缺失、目标歧义、版本、安装确认及启动后 PID。真机额外验证 FFI 压力、HTTPS、冷启动和升级数据。

运行 `python -B scripts/test_ohos_release.py -v`。覆盖指定源码目录、工作树改动、Go 标签与提交不匹配、已有目录保护和校验文件回读。真实候选需比对包内库摘要与构建依赖，记录媒体组件的来源与许可差异。

## 7. 常见错误与修正

同一运行的多个 ZIP 可能同名同大小。直接取第一项会误选失败尝试的附件。应固定成功尝试的时间范围，再核验 ZIP、HAP 及原提交生成的清单。

同一提交重建可能产生不同字节。核对旧归档时读取旧清单和原附件摘要，禁止用新产物替换。禁止按分支取消旧构建，避免连续推送漏发版本。

从展示文案猜测预约状态会受文案变更影响。榜单项应使用 `metricType == 'expect'` 判断，榜单入口使用 `RankingBoard.isSubscribe`。

GitHub 产物的 `digest` 对应 ZIP，直接与 HAP 比较会误报。用原始 ZIP 核对 `digest`，解压后用 `SHA256SUMS` 和运行日志核对 HAP。下载到指定目录时使用 `gh run download --name`，使用通配模式时留意额外的产物子目录。

按 GOOS 判断业务平台会打开 Android 专用功能，应读取 AppPlatform。只检查构建前的 .so 会漏掉打包差异，应检查最终 HAP 内的导出与 NEEDED。HDC 返回码为零时还要核对命令文本、版本与进程。
