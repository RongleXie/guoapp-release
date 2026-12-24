# 私有统一发行

已审查源码在公开库 RongleXie/guoapp-release 使用 GitHub Actions 托管运行器构建。正式 Release 保存在私有库 RongleXie/guoapp。所有客户端与鸿蒙包汇总到同一个版本。公开库不创建应用 Release，公开源码、构建日志和短期 Artifact 仍可见。

## 一次性配置

在公开库 Actions Secrets 设置 PRIVATE_RELEASE_TOKEN。使用只授权私有库 RongleXie/guoapp 的 fine-grained personal access token，授予 Contents 读写和 Metadata 读取权限。不要复制本机 gh 登录令牌。

PRIVATE_SOURCE_SHA 仓库变量是可选项。每轮发布可以在工作流的 private_source_sha 输入中提供完整私有提交 SHA。只有配置了变量时，才可省略该输入。来源 SHA 必须与公开快照版本相同，并包含 PUBLIC_SOURCE.json 中固定的上游提交。

私有库的旧全平台构建工作流默认关闭，只有显式开启 ENABLE_PRIVATE_BUILDS 后才允许手动运行。正式 Release 由公开库工作流统一创建。

## 每轮发布

将审查后的公开快照推送到 main，并更新 PUBLIC_SOURCE.json 和 pubspec.yaml。推送只启动全平台验证。它会运行分析、Flutter 与 Go 测试、各平台构建、Android 启动冒烟、HarmonyOS HAP 构建和资产校验，成功后上传一天有效的候选 Artifact，名称由 private-candidate- 和公开提交的完整 SHA 组成，不会创建 Release。

验证通过后，从公开库 Actions 手动运行 Build all clients and publish privately。设置 publish_release=true、private_source_sha、verified_run_id、verified_public_sha 和 verified_artifact，复用刚才成功验证的 Artifact。Artifact 名称按 private-candidate- 加 verified_public_sha 输入值组成。这样只发布已验证候选，不会重新构建所有平台。

若不提供 verified_run_id、verified_public_sha 和 verified_artifact，发布工作流会再次构建客户端和鸿蒙包。正常发布应优先复用成功验证的运行，避免重复消耗额度和产生不同运行的产物混用。

每个正式标签使用 v<版本>-<构建号>，例如 v2.6.17-311。归档包含 Android 手机与 TV 的 APK、Windows 安装包、iOS IPA、macOS DMG、Linux AppImage、HarmonyOS HAP、AltStore 配置、鸿蒙清单、SHA256SUMS 和许可证文件。历史版本保留，重复运行只核验已有归档，不覆盖附件。

## 校验与故障处理

发布前核对验证运行状态、公开提交、私有来源 SHA、标签目标、18 个附件名称、远端摘要和鸿蒙清单。客户端与鸿蒙产物必须来自同一个公开提交和同一次验证运行。公开库不会创建应用 Release。

私有发布先创建草稿并核对远端附件摘要，再将其转为正式版。任一构建、来源或摘要校验失败都停止发行。若网络故障留下草稿、孤立标签或不完整附件，先检查远端状态，不覆盖冲突，也不删除历史版本。

Android 使用临时测试证书，不能覆盖其他证书签名的安装包。iOS IPA 与 HarmonyOS HAP 未签名。Release 归档不代表完成商店签名或鸿蒙真机验收。私有附件需要具备私有库访问权限的账号，AltStore 或 SideStore 也必须支持私有附件认证。

运行 python -B scripts/test_private_release.py 验证发行逻辑。公开快照还应运行归档和鸿蒙构建测试，并检查工作流结构与 git diff --check。
