# 在 GitHub Actions 构建鸿蒙 ARM64 包

私有仓库 `RongleXie/guoapp` 的 [HarmonyOS ARM64 Release](../.github/workflows/ohos.yml) 在 GitHub 托管的 Ubuntu 上运行。推送到 `feat/ohos-poc` 时，改动涉及 Flutter 代码、Go 核心、资源、鸿蒙依赖或构建脚本才会自动打包。完整路径见工作流的 `on.push.paths`。只更新文档时跳过。连续推送会取消同分支上仍在进行的旧构建。

## 获取安装包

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

默认分支 `main` 保留上游版本，尚未包含本工作流。手动重建已有提交请在原运行记录选择 Re-run all jobs，或执行 `gh run rerun $runId -R $repo`。重跑使用原提交。需要打包新代码时，将相关变更推送到鸿蒙分支。

运行失败时执行 `gh run view $runId -R $repo --log-failed`。依次检查工具链下载、Git LFS、Pub 锁文件、Go 交叉编译、Hvigor 与包校验。下载内容校验失败时保留校验条件，核对依赖来源和版本。私有库的构建使用账户 Actions 额度。

## 发布范围

云端只构建未签名的 Release HAP，不自动部署或修改版本号。手动触发时勾选 `publish_release`，工作流会在构建和候选清单校验通过后创建正式 GitHub Release。它不会自动签名、安装或推送到应用市场。构建通过只证明编译和包检查通过，真机播放、升级和回滚需要单独验收。切换云构建不会清除本机已有工程。清理旧目录前请确认是否含有签名配置、未同步的源码或需要保留的测试数据。

## 手动发布 Release

1. 在仓库 Actions 中打开 `HarmonyOS ARM64 Release`，点击 `Run workflow`，分支选择 `feat/ohos-poc`，勾选 `publish_release`。发布说明留空则使用 GitHub 默认说明。
2. 工作流从根 `pubspec.yaml` 读取版本，标签形如 `ohos-v2.5.46+240-dcecf54`。同一版本和短提交号再次发布会因标签已存在而失败，避免覆盖历史产物。
3. Release 附件包括未签名 HAP、`SHA256SUMS`、`inventory.json` 和四份许可文件。`inventory.json` 记录 Go 核心提交、ARM64 库摘要、锁文件摘要和未验签状态。
4. 下载附件核对 `SHA256SUMS` 后在本机签名，再用同一附件验签。不要直接把未签名 HAP 当成可安装的正式包分发。
