# 鸿蒙分支上游同步方案

当前已同步基线为上游 `2058bc9`（2.5.63+257），鸿蒙分支提交 `5b39b05`。私有镜像 `main` 保持上游原样。后续每轮从此基线记录提交号并保留逐版验证。同一版本可能有多笔后续修复，每轮同步都要记录选定的提交号。详见[历次验收记录](../.trellis/tasks/12-14-ohos-release/evidence.md)和[构建、发布与历史包下载](ohos-ci.md)。

## 1. 仓库结构

| 层级 | 远程和分支 | 处理原则 |
| --- | --- | --- |
| 上游层 | `upstream/main`（`jiaguoliang2022/guoapp`） | 只读取，不推送 |
| 基线层 | `RongleXie/guoapp` 的 `main` | 干净镜像上游正式版本 |
| 适配层 | `RongleXie/guoapp` 的 `feat/ohos-poc` | 鸿蒙适配、CI 和发版功能 |
| 同步层 | 临时同步分支 | 合并上游新版本并处理冲突 |

`main` 只保留上游历史与基线代码。`feat/ohos-poc` 包含完整上游历史和鸿蒙提交。

## 2. 同步频率

- 小版本或文档更新可每两到四周集中处理。需要逐版留档时，每个构建号都要单独合入和推送，确认本版 Release 发布成功后再推下一版。
- 播放、下载、代理或数据存储的修复应尽快同步，并单独验证。
- 鸿蒙无关的平台代码只记录差异，留待后续统一同步。
- 每日自动合入会把鸿蒙平台判断和路径差异累积到构建阶段，处理成本高。

## 3. 标准流程

### 3.1 更新基线层

先获取远程状态并确认本地和远端一致。

~~~powershell
git fetch upstream main
git fetch origin main feat/ohos-poc
git rev-parse upstream/main main feat/ohos-poc origin/main origin/feat/ohos-poc
~~~

一次推送只构建最终提交，跳过的中间版本不会自动补发。先列出版本变动，再用完整日志检查同一版本的后续修复。例如 250 在 `6ec3957` 提升版本号，这一轮选定的基线是包含后续修复的 `ee5f551`。核对目标版本后再快进基线。

~~~powershell
git log --first-parent --oneline main..upstream/main -- pubspec.yaml
git log --first-parent --oneline main..upstream/main
$target = git rev-parse --verify --end-of-options "$(Read-Host '输入本轮选定的上游提交号')^{commit}"
if ($LASTEXITCODE) { throw '找不到目标提交' }
git merge-base --is-ancestor $target upstream/main
if ($LASTEXITCODE) { throw '目标提交不在上游主线历史中' }
git show "${target}:pubspec.yaml" | Select-String '^version:'
~~~

确认构建号正确后，在同一 PowerShell 窗口执行。

~~~powershell
git merge-base --is-ancestor main $target
if ($LASTEXITCODE) { throw '基线存在分歧' }
git update-ref refs/heads/main $target (git rev-parse main)
if ($LASTEXITCODE) { throw '本地基线更新失败' }
git push origin main
~~~

这一步只更新基线层。快进失败时，先确认 `main` 是否有本地新提交，再决定处理方式。

### 3.2 开独立同步工作区

从鸿蒙分支新建工作区和临时分支。

~~~powershell
git worktree add -b sync/upstream-<version> F:\tmp\guoapp-sync-<code> feat/ohos-poc
~~~

同步分支只用于本次合并。处理完成并推到鸿蒙分支后，删除工作区和临时分支。

### 3.3 合并并处理冲突

~~~powershell
git -C F:\tmp\guoapp-sync-<code> merge --no-commit --no-ff $target
~~~

冲突处理原则如下。

- 优先保留上游新业务逻辑。
- 只补鸿蒙必需的平台判断、文件路径、后台权限和音频播放适配。
- 文件级覆盖 `lib` 或 `native/core` 会丢失鸿蒙适配，合并冲突需要逐段处理。
- Android 与 iOS 专属实现留在各自平台构建中，鸿蒙构建只接入跨平台逻辑。
- 测试失败时先调整测试口径，正式安全校验保持原规则。

249 自动合并成功。核对 `lib/ui/player/playback_page.dart`，确保画中画更新仍传入 `player: session.audio ? null : session.player`。248 的两处历史冲突处理如下。

| 文件 | 保留内容 |
| --- | --- |
| `lib/local_store.dart` | 保留鸿蒙队列写入修复，避免最近搜索被后续设置覆盖 |
| `native/core/module_catvod.go` | 保留 `AppPlatform` 判断，并删除未使用的 `runtime` 导入 |

### 3.4 本地验证

在同步工作区执行以下检查。

~~~powershell
Set-Location F:\tmp\guoapp-sync-<code>\native
go vet -tags=openharmony_compat ./core
go test ./core -count=1
go test -tags=openharmony_compat ./core -count=1
~~~

~~~powershell
Set-Location F:\tmp\guoapp-sync-<code>
& F:\tmp\guoapp-flutter-ohos\bin\flutter.bat pub get
& F:\tmp\guoapp-flutter-ohos\bin\flutter.bat analyze --no-pub --no-fatal-infos lib test
& F:\tmp\guoapp-flutter-ohos\bin\flutter.bat test --no-pub test/local_store_test.dart test/core_bridge_test.dart
~~~

依赖解析会改动根目录锁文件。提交前确认差异只来自上游新依赖。普通测试工具的版本变化只保留在本地验证环节。鸿蒙独立锁文件位于 `scripts/ohos/app/pubspec.lock`，根目录测试结果应与该文件分开提交。

### 3.5 处理已知失败

区分三类结果。

| 类别 | 处理 |
| --- | --- |
| 合并引入 | 当前同步内修复 |
| 上游已有 | 在上游干净副本复现并记录，不在本轮扩围 |
| 测试口径变化 | 调整测试以匹配新规则，正式安全规则保持不变 |

已知失败包括 Windows 路径斜杠期望、CatVod 本地脚本分类和 Mihomo 单飞计数。`TestHarmonySourceRoundTrip` 因上游禁止模块声明本机 IP 失败，保留正式校验。后续需要给测试服务换成可声明的域名或测试专用入口。鸿蒙专有用例应与上一版鸿蒙分支对照，通用用例应与相同上游提交对照。

### 3.6 提交同步合并

提交前至少完成以下检查。

- 没有冲突标记残留。
- `git diff --check` 通过。
- 版本号来自根 `pubspec.yaml`。
- 鸿蒙核心初始化、下载和播放计划测试通过。
- 失败项已经用上游干净副本复现或有独立解释。

提交信息遵守仓库钩子要求。标题使用 `feat(ohos):` 或 `fix(ci):` 等类型，正文每行不超过 72 个字符。

### 3.7 合入鸿蒙分支

验证通过后，先在同步工作区提交合并，再回到主工作区合入同步分支并推送。

~~~powershell
git -C F:\tmp\guoapp-sync-<code> commit -m "feat(ohos): merge upstream <version> into HarmonyOS"
git merge --no-ff sync/upstream-<version> -m "feat(ohos): sync upstream <version>"
git push origin feat/ohos-poc
~~~

同步收尾包括以下内容。

- 删除临时同步工作区。
- 删除临时同步分支。
- 删除上游对照工作区。
- 确认 `main` 和 `origin/main` 均等于选定的上游提交，另记此后上游的变化。
- 确认 `feat/ohos-poc` 与远端一致且工作区干净。

## 4. 云端验证

完成私有 `feat/ohos-poc` 同步后，先审查并导出无私有历史的公开快照，再在公开库使用[私有统一发行流程](private-release.md)。客户端和鸿蒙均在公开库构建，私有旧工作流默认停用，并保留显式启用的诊断入口。

完成同步后下载该次 Artifact，至少核对以下内容。

- 包名和版本与根 `pubspec.yaml` 一致。
- 包内 SHA-256 与 `SHA256SUMS` 一致。
- HAP ZIP 完整性通过。
- ARM64 动态库数量和导出检查通过。
- 新版本核对统一 Release 标签指向绑定的私有源提交，18 份附件齐全，鸿蒙 inventory 和客户端元数据来自同一公开提交。相同版本重跑应核验并保留原归档。

用公开运行记录的 `headSha` 对照包内 Go 核心提交，另行记录私有源提交与公开上游基线。两种仓库的提交号不同，不能互相替代。

## 5. 历史记录

本节保留各轮同步当时的结果。2026 年 12 月 17 日已归档至 `2.5.67+261`，统一正式版位于私有库。下面旧轮次中的待办描述反映当时状态。

| 日期 | 上游基线 | 鸿蒙合并点 | 云端运行 | Release |
| --- | --- | --- | --- | --- |
| 2026-12-15 | `bebb81e`（2.5.54+248） | `4f9dd69` | `49478580680` 成功 | [248 原包补发](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.54%2B248-4f9dd69) |
| 2026-12-15 | `7b7582b`（2.5.55+249） | `5217320` | `49491687088` 成功 | [249 原包补发](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.55%2B249-5217320) |
| 2026-12-15 | `ee5f551`（2.5.56+250） | `9f644b4` | [49512660048](https://github.com/RongleXie/guoapp/actions/runs/49512660048) 成功 | [250 自动发布](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.56%2B250-9f644b4) |
| 2026-12-15 | `db46623`（2.5.57+251） | `9fc177e` | [49529576793](https://github.com/RongleXie/guoapp/actions/runs/49529576793) 成功 | [251 自动发布](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.57%2B251-9fc177e) |
| 2026-12-15 | `b021cfb`（2.5.58+252） | `af79d99` | [49544600418](https://github.com/RongleXie/guoapp/actions/runs/49544600418) 成功 | [252 自动发布](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.58%2B252-af79d99) |
| 2026-12-15 | `de8af3a`（2.5.59+253） | `5026c43` | [49551854463](https://github.com/RongleXie/guoapp/actions/runs/49551854463) 成功 | [253 自动发布](https://github.com/RongleXie/guoapp/releases/tag/ohos-v2.5.59%2B253-5026c43) |

253 发布后同版本后续修复已合入至 `7d3dc7d`，属于后续提交，不替代原 253 标签。该提交同版构建仅上传一天期 Artifact，没有创建新 Release。公开上游已升至 2.5.60+254，需另开同步轮次。

| 2026-12-16 | 7468f00（2.5.61+255） | e03b49c | [49672614201](https://github.com/RongleXie/guoapp/actions/runs/49672614201) runner 未分配 | 尚无 255 鸿蒙 Release |

255 合入后需要云端重新构建、验包和检查 Release。客户端四个平台 Artifact 仍来自 65c1401，不能代表 255。独立 iOS 工作流和 Ubuntu/macOS 作业当前均在 runner 分配前失败，完整客户端 Release 待 runner 恢复后继续。
| 2026-12-16 | 2058bc9（2.5.63+257） | 5b39b05 | [49689890399](https://github.com/RongleXie/guoapp/actions/runs/49689890399) runner 未分配 | 尚无 257 鸿蒙 Release |

257 合入后需要云端重新构建、验包和检查 Release。客户端四个平台 Artifact 仍来自 65c1401，不能代表 257。独立 iOS 工作流和 Ubuntu/macOS 作业当前均在 runner 分配前失败，完整客户端 Release 待 Actions 额度或运行器恢复后继续。

| 日期 | 上游基线 | 私有适配提交 | 公开云端运行 | 私有正式版 |
| --- | --- | --- | --- | --- |
| 2026-12-17 | `5e2d430`（2.5.67+261） | `9f6deed` | 客户端 `49945736064`、鸿蒙 `49967151103` 成功 | [261 统一正式版](https://github.com/RongleXie/guoapp/releases/tag/v2.5.67-261)，18 份附件 |

后续每轮同步在本表新增一行，并同步更新 `docs/ohos.md` 的基线说明和证据记录。

## 6. 发版关系

- 临时产物按统一工作流设置保留。全部客户端和鸿蒙通过后，在私有 Releases 中长期归档。
- 已审查公开快照进入 `main` 后触发统一发行，手动仅验证模式不发布。私有源 SHA 与公开版本、上游基线必须一致。
- 已有完整版本核验通过后跳过。发现标签错位、遗留草稿或附件不全时保留现场并检查，禁止覆盖上传或删除标签。
- 新 Release 标签由版本和构建号组成，例如 `v2.5.67-261`。旧 `ohos-v...` 标签保持原状。
- 云端产物仍未签名。本机签名、验签和真机验收保持独立。

## 7. 仓库边界

- 本仓库保持独立私有仓库形态，通过远程映射同步上游。
- 鸿蒙分支只接收已经在同步分支验证过的合并结果。
- 不用自动合并代替人工冲突处理。
- 已有 Release 与同标签产物保持不变，新版本使用新标签。
- 签名材料、证书和口令只保留在本机，不进入仓库。
