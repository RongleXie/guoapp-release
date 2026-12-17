# 私有统一发行

已审查源码在公开库 `RongleXie/guoapp-release` 使用标准 GitHub 托管运行器构建。正式 Release 保存在私有库 `RongleXie/guoapp`。所有客户端与鸿蒙包汇总为同一个版本，公开库不再创建新 Release。源码、构建日志和临时 Artifact 在公开库仍公开可见，私有 Release 仅限制正式归档的访问权限。

## 一次性配置

在公开库的 Actions Secrets 设置 `PRIVATE_RELEASE_TOKEN`。使用仅选择私有库 `RongleXie/guoapp` 的 fine-grained personal access token，授予 Contents 读写和自动附带的 Metadata 读取权限，设置合理有效期。不要复制本机 gh 登录令牌。这个 Secret 只供预检和最终发布步骤使用，构建作业不接收它。

在公开库的 Actions Variables 设置 `PRIVATE_SOURCE_SHA`，值为本次已审查并推送的私有适配提交完整 SHA。每次导出新公开快照前更新它，确认其 pubspec 版本与快照相同，而且包含 PUBLIC_SOURCE.json 中记录的上游提交。跨仓库版本或祖先关系不符会停止发行。

公开库允许 Actions 使用工作流中已有的 Actions。私有库无需启用全平台构建，旧构建仅在显式设置 `ENABLE_PRIVATE_BUILDS=true` 后才能手动运行，而且不会单独发布 Release。

## 日常使用

将完成审查的新版本快照推送到公开库 main 后，`Build all clients and publish privately` 自动执行验证构建。推送事件不会直接创建正式 Release。验证通过后，手动运行同一工作流并打开 `publish_release`，才会发布到私有库。预检会检查同版本私有归档，完整时跳过构建。客户端与鸿蒙构建、全平台分析、Go 测试、Flutter 测试和 Android 启动冒烟全部通过后才允许发布。

手动选择该工作流时，默认关闭 `publish_release`。此模式不需要跨库凭据，会构建和汇总全部平台，仅上传一天有效的 `private-candidate-<提交SHA>` Artifact。勾选 `publish_release` 才会发布到私有库，`private_source_sha` 可在本次运行覆盖仓库变量。

如果某次 `publish_release=false` 已经完整通过，可直接复用该次运行的候选，不必重新构建。手动运行时同时填写 `publish_release=true`、`private_source_sha`、`verified_run_id`、`verified_public_sha` 和 `verified_artifact`。例如运行号为 `50049268751`、公开提交为 `7f9ed4af500106d5afd83206e18e100e429da8cb` 时，Artifact 名称为 `private-candidate-7f9ed4af500106d5afd83206e18e100e429da8cb`。复用作业会在公开 Actions 中下载并重新校验候选，然后发布到私有库，不会把文件下载到维护者电脑，也不会重新运行客户端和鸿蒙构建。

每个正式标签使用 `v<版本>-<构建号>`，例如 `v2.5.67-261`。每个版本包含 18 个附件，包括 Android 手机与 TV 的五个 APK，Windows ZIP 与 EXE，iOS IPA，macOS DMG，Linux AppImage，鸿蒙 HAP，AltStore，鸿蒙清单与四个许可文件，以及统一的 SHA256SUMS。历史版本保留，重复运行只核验已有归档，不覆盖附件。

## 校验与故障处理

汇总时客户端元数据与鸿蒙清单都必须指向同一公开提交。鸿蒙清单验证包名、版本、Release 模式、未签名状态和 HAP 摘要。`ohos-inventory.json` 的 `clientBuild` 同时保留客户端提交、版本、上游来源和 Android 证书指纹。所有附件复算摘要，AltStore 的下载地址固定为私有目标版本。

先创建草稿并核对远端附件摘要，再发布正式版。任一构建或验证失败都停止发行。若网络错误留下草稿、孤立标签或不完整附件，后续运行会停止并报告冲突，维护者应核实远端状态后决定如何处理。脚本不删除历史或覆盖冲突。

Android 使用每次构建的临时测试证书，不能直接覆盖其他证书签名的安装包。iOS IPA 与鸿蒙 HAP 未签名。正式 Release 状态不代表完成商店签名或鸿蒙真机验收。私有附件需要有权限的账号，AltStore 或 SideStore 还需支持私有附件认证，不能承诺匿名订阅更新。

运行 `python -B -m unittest discover -s scripts -p test_private_release.py -v` 验证发行逻辑。公开库另运行原有 app_archive 和 ohos_publish 测试，并用 actionlint 检查三个工作流。
