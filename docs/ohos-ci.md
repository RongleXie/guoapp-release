# 在 GitHub Actions 构建鸿蒙 ARM64 包

私有仓库 `RongleXie/guoapp` 的 [HarmonyOS ARM64 Release](../.github/workflows/ohos.yml) 在 GitHub 托管的 Ubuntu 上运行。推送到 `feat/ohos-poc` 时，改动涉及 Flutter 代码、Go 核心、资源、鸿蒙依赖或构建脚本才会自动打包。完整路径见工作流的 `on.push.paths`。只更新文档时跳过。不同提交独立构建，避免后续推送取消前一版归档。

| 场景 | 构建成功后的结果 |
| --- | --- |
| 合入新的上游版本，根版本与上游基线一致，构建号相对推送前递增 | 上传一天期 Artifact 并自动发布私有 Release |
| 同版本日常推送、未勾选发布的手动运行 | 仅上传 Artifact |
| 手动勾选 `publish_release` | 允许同一版本的不同鸿蒙提交分别归档 |
| 完整 Release 的同一提交重跑 | 保留已有标签、说明和全部附件 |
| 构建、验包或发布校验失败 | 停止相应步骤，保留历史版本 |

## 查找历史版本

从 [Releases](https://github.com/RongleXie/guoapp/releases) 按版本号选择归档。`Latest` 只标记一个版本，历史版本保留各自的标签。标签指向构建时的鸿蒙提交，可从该标签下载源码。每版附带未签名 HAP、`SHA256SUMS`、`inventory.json` 和四份许可或声明文件。版本说明列出更新内容、上游基线、鸿蒙提交、构建时间、Actions 运行和 HAP 摘要。

以下命令将 249 的附件下载到单独目录，校验清单列出的六份文件，并交叉核对 HAP、清单和 Git 标签。

~~~powershell
$repo = 'RongleXie/guoapp'
$tag = 'ohos-v2.5.55+249-5217320'
$out = Join-Path $env:TEMP $tag
gh release download $tag -R $repo --dir $out
if ($LASTEXITCODE) { throw '下载失败。请检查标签、权限及输出目录是否已有同名文件' }
$checks = @(Get-Content -LiteralPath (Join-Path $out 'SHA256SUMS'))
if ($checks.Count -ne 6) { throw '附件清单不完整' }
foreach ($line in $checks) {
    if ($line -notmatch '^([a-f0-9]{64})  ([A-Za-z0-9_-][A-Za-z0-9_.-]*)$') { throw '无效校验行' }
    $expected, $name = $Matches[1], $Matches[2]
    $actual = (Get-FileHash -LiteralPath (Join-Path $out $name) -Algorithm SHA256).Hash
    if ($actual -ne $expected) { throw "摘要不匹配 $name" }
}
$info = Get-Content -LiteralPath (Join-Path $out 'inventory.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$commit = gh api "repos/$repo/commits/$tag" --jq .sha
$hap = Join-Path $out 'guoapp-release-unsigned.hap'
if ($LASTEXITCODE -or $commit -ne $info.gitCommit -or (Get-FileHash -LiteralPath $hap).Hash -ne $info.sha256) { throw '源码或 HAP 与清单不符' }
~~~

历史包用于复查构建和定位回归。设备回滚前核实数据与签名兼容性，参见[升级与回滚](ohos.md)。不要把旧版本直接覆盖到保存重要数据的设备。

## 获取临时构建包

1. 在私有仓库的 Actions 中打开对应提交的运行记录，确认分支和提交号。
2. 构建成功后，在 Artifacts 下载 `guoapp-ohos-arm64-<完整提交号>`。保留期为 1 天。临时 Stage、SDK、Pub 缓存和签名资料不随产物上传。
3. 解压后核对 `guoapp-release-unsigned.hap` 与 `SHA256SUMS`。核对通过后再用本机签名工具签名，签名包需另行验签。详见[设备验收](ohos.md)。

使用已登录的 GitHub CLI，也可以在 PowerShell 中按运行编号下载并核验。

~~~powershell
$repo = 'RongleXie/guoapp'
gh run list -R $repo --branch feat/ohos-poc --limit 10
$runId = Read-Host '输入成功运行的编号'
$out = Join-Path $env:TEMP "ohos-artifact-$runId"
$sha = gh run view $runId -R $repo --json headSha --jq .headSha
if ($LASTEXITCODE) { throw '找不到运行记录' }
gh run download $runId -R $repo --name "guoapp-ohos-arm64-$sha" --dir $out
if ($LASTEXITCODE) { throw '下载失败，请核对权限和产物有效期' }
$sum = Get-Content -LiteralPath (Join-Path $out 'SHA256SUMS') -Raw
if ($sum.Trim() -notmatch '^([0-9a-f]{64})  guoapp-release-unsigned[.]hap$') { throw '校验文件格式异常' }
$expected = $Matches[1]
$hap = Join-Path $out 'guoapp-release-unsigned.hap'
if ((Get-FileHash -LiteralPath $hap -Algorithm SHA256).Hash -ne $expected) { throw '摘要不一致' }
Write-Output $hap
~~~

## 重跑与排错

私有库默认分支已设为 `feat/ohos-poc`，`main` 仍原样保留上游版本。每日定时任务因此运行在鸿蒙分支，并可通过 Actions 页面手动触发。手动重建已有提交请在原运行记录选择 Re-run all jobs，或执行 `gh run rerun $runId -R $repo`。重跑使用原提交。需要打包新代码时，将相关变更推送到鸿蒙分支。

运行失败时执行 `gh run view $runId -R $repo --log-failed`。依次检查工具链下载、Git LFS、Pub 锁文件、Go 交叉编译、Hvigor 与包校验。下载内容校验失败时保留校验条件，核对依赖来源和版本。私有库的构建使用账户 Actions 额度。Actions 月度额度耗尽后，GitHub 会在作业开始前返回 runner_id=0 且无步骤，不能通过重复重跑恢复；应等待计费周期重置或增加额度，并避免继续触发构建。

## 发布范围

私有 Release 用于长期归档。工作流不自动删除旧版、不修改版本号、不签名、不安装或推送到应用市场。构建通过只证明编译和包检查通过，真机播放、升级和回滚需要单独验收。

## 手动发布 Release

1. 在支持手动触发的仓库中，选择 `feat/ohos-poc`，勾选 `publish_release`。`release_notes` 填写可选补充文字。请确认选择的是默认分支 `feat/ohos-poc`；从 `main` 手动运行时不会找到鸿蒙发布工作流。
2. 工作流从根 `pubspec.yaml` 读取版本，标签形如 `ohos-v2.5.54+248-4f9dd69`。同名标签指向不同提交、孤立标签或附件不完整时先核实记录，禁止覆盖原有文件。
3. Release 附件包括未签名 HAP、`SHA256SUMS`、`inventory.json` 和四份许可文件。`inventory.json` 记录 Go 核心提交、ARM64 库摘要、锁文件摘要和未验签状态。
4. 下载附件核对 `SHA256SUMS` 后在本机签名，再用同一附件验签。不要直接把未签名 HAP 当成可安装的正式包分发。

## 每日巡检与云回归

- `HarmonyOS upstream check` 每天北京时间 09:17 只读核对公开上游、私有 `main`、鸿蒙分支和连续 Release 归档。发现待处理项时只写任务摘要并给出警告，不合并、不推送。
- `Sync upstream` 与 `Sync hongguo module` 已启用并改为只读核对，分别比较两个公开上游历史和红果模块清单，不写回 `main`，不执行模块代码。
- `HarmonyOS Flutter checks` 可手动运行。默认运行重点文件，`full=true` 运行全量测试。环境会复制 `scripts/ohos/app` 的独立锁定依赖和鸿蒙专用测试，并追加根工程版本号。
- 多平台 `Build app packages` 已启用。定时预发布和手动发布均按完整提交生成独立标签，校验完整附件与摘要后才发布，不再覆盖滚动预发布，也不会把鸿蒙 Release 设为 Latest。
- Apple 与 Linux libmpv 依赖构建保留手动触发。勾选发布时只上传新资产，不覆盖已有附件。
