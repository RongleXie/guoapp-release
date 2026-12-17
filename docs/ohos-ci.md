# 在 GitHub Actions 构建和获取鸿蒙包

## 当前发行方式

从 2.5.67+261 起，客户端安装包统一保存在私有仓库 `RongleXie/guoapp` 的正式 Release。Android 手机和 TV、Windows、macOS、Linux、iOS 与 HarmonyOS 使用同一个版本标签，例如 `v2.5.67-261`。历史版本保留。

公开仓库 `RongleXie/guoapp-release` 负责已审查源码的构建。后续自动发行使用统一工作流，客户端与鸿蒙构建必须来自同一公开提交，并且全部平台及质量检查成功。公开库不再新增安装包 Release。工作流入口、专用凭据与重跑方式见[私有统一发行说明](private-release.md)。

私有工程的旧客户端、鸿蒙工作流仅保留为显式启用的构建诊断入口，不再分别创建客户端或鸿蒙 Release。日常同步先进入私有分支，通过审查后导出公开快照。公开导出仍须排除私有历史、Trellis、设备信息和签名材料。

## 查找与校验附件

在私有仓库的 Releases 中按版本查找。访问与下载需要具有该仓库权限的账号。统一 Release 包含 18 个附件，其中鸿蒙安装包命名为 `guoapp-<版本+构建号>-ohos-arm64-unsigned.hap`，清单命名为 `ohos-inventory.json`，另附四份 `ohos-` 开头的许可文件。

`SHA256SUMS` 列出其余 17 个附件的摘要。下载后可在 PowerShell 中校验全部附件。输出目录使用新建空目录，避免混入旧版文件。

~~~powershell
$releaseRepo = 'RongleXie/guoapp'
$releaseTag = 'v2.5.67-261'
$releaseOutput = Join-Path $env:TEMP ('guoapp-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $releaseOutput | Out-Null
gh release download $releaseTag --repo $releaseRepo --dir $releaseOutput
if ($LASTEXITCODE) { throw '附件下载失败' }
$releaseChecks = @(Get-Content -LiteralPath (Join-Path $releaseOutput 'SHA256SUMS'))
if ($releaseChecks.Count -ne 17) { throw '附件清单不完整' }
$releaseNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($releaseLine in $releaseChecks) {
    if ($releaseLine -notmatch '^([a-f0-9]{64})  ([A-Za-z0-9_][A-Za-z0-9_.+-]*)$') {
        throw '无效校验行'
    }
    $releaseDigest, $releaseName = $Matches[1], $Matches[2]
    if (-not $releaseNames.Add($releaseName)) { throw '校验清单包含重复附件' }
    $releaseActual = (Get-FileHash -LiteralPath (Join-Path $releaseOutput $releaseName) -Algorithm SHA256).Hash
    if ($releaseActual -ne $releaseDigest) { throw ('摘要不匹配 ' + $releaseName) }
}
Write-Output $releaseOutput
~~~

正式 Release 表示版本归档完成。Android 使用临时测试签名，iOS IPA 和鸿蒙 HAP 未签名。鸿蒙安装前需在本机完成匹配设备与应用身份的签名和验签，详见[构建与设备验收](ohos.md)。云构建通过不能代替真机播放、升级、数据保留和回滚验收。

## 临时产物与失败重跑

仅验证运行在公开库 Actions 中提供临时 Artifact，具体名称与保留期见统一发行说明。自动发行失败时，先检查质量门禁、平台构建、汇总校验或跨库权限对应的失败步骤。修复后重跑原提交，或以新提交重新验证。不得通过删除历史 Release、强推标签或覆盖已有附件处理冲突。

同一提交重复构建可能得到不同字节。核对已发布版本时，以原 Release 的附件、原摘要和构建来源为准。校验 ZIP Artifact 的摘要后，还需解压并核对内部文件摘要。

旧版 `ohos-v...` 与 `app-pre-v...` 标签继续保留作历史记录。它们使用当时各自的命名和清单格式，不适用统一 Release 的 18 附件计数。

## 上游巡检与发行边界

`feat/ohos-poc` 仍是私有默认分支，`main` 保留上游同步职责。上游检测保持只读，合并、冲突解决与公开源码审查仍按维护流程执行。统一自动发行在已审查快照进入公开库后工作。

既有 Apple 与 Linux libmpv 依赖工作流用于构建依赖，保留其专用用途。它们的依赖附件与应用客户端正式 Release 分开管理。自动发行不安装设备、不上传应用市场，也不处理签名密码或证书。