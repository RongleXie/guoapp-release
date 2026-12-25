# 私有统一发行操作说明

公开仓库 `RongleXie/guoapp-release` 构建已审查的源码快照。每个版本的 18 份附件归档到私有仓库 `RongleXie/guoapp` 的同一条正式 Release。公开源码、构建日志与短期 Artifact 仍可公开访问。请勿在其中包含凭据、签名私钥或设备资料。

## 选择运行方式

入口为公开仓库 `main` 上的 `private-release.yml`。推送仅做验证，手动勾选 `publish_release` 才允许写入私有仓库。

| 使用场景 | 输入 | 实际执行 |
| --- | --- | --- |
| 首次验证新版本 | 推送修改了 `PUBLIC_SOURCE.json` 或根 `pubspec.yaml` 的公开 `main` | 自动执行一次全平台验证，成功后保留统一候选一天 |
| 手动验证 | `publish_release=false`，三个 `verified_*` 输入全空 | 与自动验证相同。已有有效候选时避免重复运行 |
| 复用候选发布 | `publish_release=true`，私有 SHA 和三项复用输入齐全 | 预检后只运行 `reuse_publish`，跳过客户端、鸿蒙、汇总和普通发布 |
| 明确选择重新构建并发布 | `publish_release=true`，提供私有 SHA，三个 `verified_*` 输入全空 | 检查私有归档后，必要时重新构建并发布。临时 Android 签名可能变化 |

只改工作流、脚本和文档不会自动构建。`build.yml` 和 `ohos.yml` 的单项运行无法提供统一候选。已有完整正式归档且目标及摘要匹配时，发布预检跳过后续作业。复用参数残缺、指定的候选过期、来源或摘要不符时直接失败，避免自动回退到重建。

## 凭据与来源

1. 在公开库 Actions Secrets 设置 `PRIVATE_RELEASE_TOKEN`。使用仅选择私有库的 fine-grained PAT，授予 Contents 读写及随附的 Metadata 读取权限。该凭据限正式发布预检与发布步骤，公开候选查询和下载使用本仓只读令牌。仅验证不需要私有凭据。
2. 从**原验证提交**的 `PUBLIC_SOURCE.json` 读取 `private.commit`，将完整 40 位 SHA 填入 `private_source_sha`。可以保留仓库变量 `PRIVATE_SOURCE_SHA` 作为后备，显式输入优先。无需长期固定仓库变量。
3. 清单必须指向 `RongleXie/guoapp` 的 `feat/ohos-poc`，该分支包含固定提交，且固定提交包含清单中的上游提交。公开和私有版本均须匹配清单。同版本其他 SHA 会被拒绝。维护提交前移不改变原候选的私有来源。

## 推荐的复用步骤

等推送对应的唯一验证运行完成，记录成功运行号、公开完整 SHA、候选 ID、ZIP 摘要及到期时间。在同时获取了公开和私有提交的维护工作区中，替换示例中的运行号和两个 SHA 后执行。

~~~powershell
$run = '已核对的公开验证运行号'
$publicSha = '原验证运行的完整公开提交'
$privateSha = '对应清单中的完整私有提交'
$repo = 'RongleXie/guoapp-release'
gh run view $run --repo $repo --json headSha,headBranch,conclusion,workflowName
gh api "repos/$repo/actions/runs/$run/artifacts?per_page=100" --jq '.artifacts[] | [.id,.name,.digest,.expired,.expires_at]'
~~~

确认候选来自该运行且未到期，手动发起一次复用。不要省略任一 `verified_*` 输入。

~~~powershell
gh workflow run private-release.yml --repo $repo --ref main `
  -f publish_release=true -f "private_source_sha=$privateSha" `
  -f "verified_run_id=$run" -f "verified_public_sha=$publicSha" `
  -f "verified_artifact=private-candidate-$publicSha"
~~~

预检按仓库、工作流、分支、成功尝试时间、完整 SHA 和唯一候选名称定位 Artifact。下载前重新核对 ID 与 SHA-256，下载后复算 ZIP 大小和摘要。公开 `main` 若前移，仅允许发行工作流、发行脚本与测试、发行操作说明和更新日志的维护差异。应用代码、平台构建脚本或来源变更需重新验证。所有下载和汇总在公开 Actions 内完成。

## 验收与故障处理

- 核对验证运行与发布运行，确认复用发布中 `clients`、`harmonyos`、`assemble`、`publish` 均跳过。版本说明使用原验证提交 `CHANGELOG.md` 的对应版本小节，同时记录原构建与发布运行、提交和 Android 证书。
- 标签为 `v<版本>-<构建号>`，目标为固定私有 SHA。附件包括手机和 TV 的五个 APK、Windows ZIP 与安装程序、IPA、DMG、AppImage、HAP、AltStore、鸿蒙清单、四份许可及 `SHA256SUMS`。核对摘要表恰好覆盖其余 17 份文件。
- 校验 IPA 的 `com.guoapp.app`、版号和构建号，鸿蒙 `com.ronglexie.guoapp`、版本、未签名状态、HAP 摘要及统一元数据。AltStore 下载指向私有固定标签。私有附件访问需要授权。Android 为临时测试签名，IPA、HAP 未签名，构建成功不代表通过真机验收。
- 上传草稿后比对远端摘要，再转正式并复查。遇到孤立标签、遗留草稿、缺包、目标或摘要冲突时停止，核实后处理。保留既有正式版本及全部附件。
- 修改发行逻辑后，在公开工作树分别运行 `python -B -m unittest discover -s scripts -p test_private_release.py`、`test_verified_candidate.py`、`test_app_archive.py` 和 `test_ohos_publish.py` 对应的测试，另用 actionlint 检查三个工作流。
