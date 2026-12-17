# 私有统一发行

## 1. 适用范围

应用正式 Release 保存在 `RongleXie/guoapp`。公开库 `RongleXie/guoapp-release` 构建经过审查的无私有历史快照，统一工作流等待客户端与鸿蒙全部通过后发行。公开快照更新仍需审查，上游合并保持人工确认。

## 2. 入口与职责

公开 `.github/workflows/private-release.yml` 响应 `main` 推送与手动运行，调用只构建的 `build.yml` 和 `ohos.yml`。手动 `publish_release=false` 进行全平台验证和汇总，不创建 Release。

私有 `scripts/ohos_upstream.py` 的归档巡检同时识别旧 `ohos-v...` 与新 `v<version>-<build>` 标签，新格式复用统一发行的附件和摘要验证。巡检仍只读，不执行构建或修复。

共享 `scripts/private_release.py` 负责预检、统一候选生成、已有版本校验和发布。修改命令参数后须同时更新 `docs/private-release.md`、工作流和行为测试。

## 3. 数据与权限契约

- 目标仓库固定为 `RongleXie/guoapp`，API 返回的仓库身份与 `private=true` 均须核对。
- 标签为 `v<version>-<build>`，例如 `v2.5.67-261`，目标使用固定完整私有提交 SHA。
- `PRIVATE_SOURCE_SHA` 由公开仓库变量提供，可由手动输入 `private_source_sha` 显式指定。私有版本必须与公开 `PUBLIC_SOURCE.json` 及根 pubspec 一致，公开清单中的上游提交必须属于该私有提交历史。
- `PRIVATE_RELEASE_TOKEN` 是专用 fine-grained PAT，仅授予私有目标仓库 Contents 读写，限定在预检与发布作业使用。构建作业不继承该凭据。本机 gh 登录令牌不得复制为公开库 Secret。
- 客户端汇总 Artifact 为 `verified-app-<public SHA>`，包含 10 个平台二进制、AltStore、原始摘要和 `build-metadata.json`。元数据记录公开 SHA、版本、上游与 Android 证书摘要。
- IPA 的 `Info.plist` 必须同时满足 `CFBundleShortVersionString` 等于版本名、`CFBundleVersion` 等于构建号、`CFBundleIdentifier` 等于 `app_build.app.bundle_identifier`，当前为 `com.guoapp.app`。元数据生成、统一汇总和最终发布均执行该检查，不能复用鸿蒙的包名。
- 鸿蒙 Artifact 为 `guoapp-ohos-arm64-<public SHA>`，包含原始 HAP、inventory、摘要和四份许可。inventory 的 `gitCommit` 必须等于客户端公开 SHA。
- 统一候选为 `private-candidate-<public SHA>`，恰好 18 份附件。包名移除构建预发布后缀，统一保留版本与构建号。HAP 使用 `guoapp-<version+build>-ohos-arm64-unsigned.hap`，清单及许可加 `ohos-` 前缀。`SHA256SUMS` 包含其余 17 份附件。
- 私有 AltStore 的源地址、IPA 下载、项目地址和图标引用应绑定私有仓库，下载使用固定版本标签。访问需要仓库权限，不承诺第三方更新器具备私有鉴权能力。

## 4. 校验与错误矩阵

| 条件 | 行为 |
| --- | --- |
| 任一必需平台、Dart 分析、Go/Flutter 测试或 Android 启动冒烟失败 | 阻止发行 |
| 两个构建公开 SHA 不同、版本不同、元数据缺失或摘要不符 | 拒绝汇总 |
| IPA 包内版本、构建号或 iOS 应用 ID 不匹配 | 拒绝元数据生成、汇总和发布 |
| 发布凭据缺失、目标公开、私有 SHA 无效或版本来源不一致 | 在昂贵构建前停止发布模式 |
| 仅验证模式没有跨库凭据 | 运行公开构建与汇总，不访问私有仓库进行写入 |
| 同版本已有完整正式版且摘要有效 | 跳过构建与发布，保留原版本和原附件 |
| 同标签不同目标、孤立标签、遗留草稿或附件缺失 | 停止并保留记录供核查 |
| 草稿上传与本地候选摘要不一致 | 保持草稿，不转正式 |
| 网络查询失败 | 明确失败，不将其视为版本不存在 |

## 5. 使用情形

新版本公开快照与私有源绑定完成后，推送公开 `main` 自动启动统一发行。先完成各平台及质量门禁，再发布到私有目标。

工作流维护改动使用手动仅验证模式，能够验证同提交全平台构建和 18 附件集合。`2.5.67+261` 已存在正式版，不覆盖该版本测试上传。

错误情形包括客户端来自提交 A 而 HAP 来自提交 B，或通过删除旧标签绕过冲突。应复核原运行与固定提交，再使用新的正确版本。

## 6. 必需测试

执行 `python -B -m unittest discover -s scripts -p 'test_private_release.py'`，覆盖私有目标、版本与上游绑定、错误 SHA、缺包、多包、摘要篡改、IPA 包内身份及版本、AltStore 私有链接、已有版本跳过与冲突拒绝。同时执行客户端和鸿蒙归档脚本测试。

工作流执行 actionlint，检查所有平台与质量作业均为汇总的依赖。公开工作流不得保留独立 `contents: write` 发布作业，构建作业不得接收专用私有令牌。修改导出覆盖层后，逐文件核对公开库及共享脚本一致性。

云验证必须记录运行 ID、公开 SHA、私有源 SHA、作业结果和最终附件摘要。若缺少凭据，只能报告仅验证结果，不能宣称自动跨库发行已通过。

## 7. 常见错误与修正

用客户端或鸿蒙单独成功的运行判定整版完成，会漏掉另一个平台的失败。正确方式是统一工作流中两个可复用流程都成功后，再核对同提交来源与附件。

`gh release view` 的结构化输出可能没有资产 `digest`。使用 REST Release API 读取服务端 SHA-256，并结合原始摘要文件校验，不能据 CLI 的空字段判断服务器没有摘要。

巡检只把完整匹配 `v<major>.<minor>.<patch>-<build>` 的统一标签纳入应用归档。依赖工作流产生的其他 `v*` 标签不属于应用版本，也不能补足应用归档覆盖。既有 `ohos-v...` 命名空间仍严格检查。
