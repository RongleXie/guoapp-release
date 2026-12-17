# Research: 公开发行差异反向同步审查（2.5.66+260）

- Query: 检查私有 feat/ohos-poc=e662cce 与公开发行候选 rc7、公开库 a005b03 的差异，判断哪些改动应反向同步到私有库，再决定是否基于 2.5.66+260 生成公开候选。
- Scope: mixed（本地私有库、公开候选目录、GitHub 公开发行库）
- Date: 2026-12-16

## Findings

### 1. 私有库同步状态

- 私有鸿蒙适配分支为 e662cce，版本 2.5.66+260，已推送到 RongleXie/guoapp/feat/ohos-poc。
- 私有 main 与上游同步到 b65be680，版本同为 2.5.66+260。
- 工作区只有未跟踪的 发行维护方案.md，没有冲突、签名材料或私有路径进入代码提交。
- 默认 Go、openharmony_compat Go、鸿蒙 go vet 和鸿蒙发布相关 Python 测试已通过。
- 上游远程随后已推进到 645a06d，包含 2.5.67+261 及 TV、扫码推送、遥控、备份 URI 等变更。该批提交尚未进入 e662cce，不能混入本轮公开候选。

### 2. 公开库与 rc7 的基线已经过期

- 公开库 main 和两个预发布仍指向 a005b03，来源版本 2.5.64+258。
- rc7 的元数据固定为上游 00f2c5d、私有源 f38ce90、基线 2058bc9。
- rc7 不能作为 2.5.66+260 的增量补丁，也不能直接复用其 PUBLIC_SOURCE.json、清单摘要、Release 说明或构建产物。
- 新候选必须以 e662cce 对应的三方关系重新生成，并重新扫描、构建、核验和发布。旧 Release 应永久保留。

### 3. 应反向同步到私有库的通用改动

#### 3.1 RemoteSwitch.check 的测试源注入

公开 rc7 在 lib/remote_switch.dart 增加了可选 sources 参数，并把请求循环改成 sources ?? urls。公开测试通过注入本地夹具继续覆盖合并、缓存、超时和恢复逻辑。

这项改动不改变生产默认行为，因为默认仍使用 urls。它解决公开发行测试不能访问上游远程开关地址时的测试隔离问题，也让私有 CI 可以使用本地 HTTP 夹具。建议将该 API 和对应测试改动反向同步到私有库，然后让公开导出直接继承这项通用测试性改进。

需要注意：私有 e662cce 已包含更晚的 SharedPreferences 超时处理和启动退避逻辑，不能把 rc7 的旧版 remote_switch.dart 整文件覆盖回来。应在当前版本上小范围加入 sources 参数，并为现有测试补充显式夹具。

#### 3.2 公开归档脚本暴露出的可复用契约

公开库的 app_archive.py、ohos_publish.py、test_app_archive.py 和 test_ohos_publish.py 是发行库专用工具。它们的摘要校验、重复标签保护、同提交归档和许可证清单契约可以作为私有发布流程的参考，但不应直接写入共享业务代码，也不应把公开仓库身份写进私有默认配置。

### 4. 应继续留在公开发行覆盖层的改动

以下内容是公开发行政策，不应反向同步到私有开发源：

- lib/crash_reporter.dart 把 _configUrl 清空，阻止公开快照向上游崩溃服务上报。
- lib/remote_switch.dart 把默认 urls 置空，防止公开快照被上游远程开关控制。
- native/core/module_cloud_update.go 清空默认模块更新源，避免公开包从上游自动拉取模块。
- native/core/app_update.go 将公开默认项目地址改为 RongleXie/guoapp-release，并清空公开默认更新清单源。
- 公开测试中的本地夹具替换、native/core/public_release_test.go、PUBLIC_SOURCE.json、公开 README、公开工作流、归档脚本和 Release 元数据。

这些覆盖层属于发行身份和供应链边界。写回私有库会破坏开发库的上游更新能力、测试远程开关能力或内部模块更新流程。

### 5. 旧公开覆盖层与新私有代码的兼容风险

- rc7 的公开测试仍引用 nativeUsageServers 和 reportUsage。这些符号已被上游 9916d95 及后续同步删除，私有 e662cce 中不存在。新候选不能复用 rc7 的旧 public_release_test.go，必须根据当前代码重写公开隔离断言，重点验证默认更新清单为空、项目地址为发行库、模块源为空和崩溃配置为空。
- rc7 的 prepare.py 把 DEV、BASE、HEAD 和若干源代码片段写死在 2.5.64+258。该脚本不应直接用于 2.5.66+260。需要更新为当前三方提交关系，并重新审查 adapt() 的精确替换锚点。
- prepare.py 的严格替换策略是安全门禁。若当前 remote_switch.dart、app_update.go 或模块更新代码发生结构漂移，应让导出失败并更新导出器，不要放宽为模糊替换或整文件覆盖。

### 6. 公开同步与发布建议

1. 先在私有库加入 RemoteSwitch.check(sources: ...) 的通用测试注入，并运行 Dart、Go 和鸿蒙脚本测试。
2. 固定公开候选上游为 b65be680 对应的 2.5.66+260，暂不合入 645a06d 的 2.5.67+261。
3. 更新外部候选生成器的基线、私有源和上游提交，生成新的 rcN，不覆盖 rc7。
4. 重新执行逐文件一致性、私有路径、凭据、签名材料、远程地址和许可证扫描。
5. 先推送公开库 main，手动运行 publish_release=false 做全平台和鸿蒙构建验证。
6. 两套构建均成功并且附件摘要一致后，再运行 publish_release=true，分别创建唯一的全平台和鸿蒙预发布标签。
7. Actions 额度耗尽时，不要反复重跑。应等待重置或使用经审查的自托管 Runner，并保留构建证据。

## Caveats / Not Found

- 未发现公开库存在需要回写到私有业务代码的安全修复。公开库当前唯一值得共享的代码级改进是 RemoteSwitch.check 的可选测试源注入。
- 未对 2.5.67+261 的上游变更做功能合入或兼容性评估。本轮公开候选只能基于已经验证的 e662cce / b65be680。
- 当前公开构建仍受 GitHub Actions 计费周期额度限制。发布前必须实时确认 runner 是否可分配，不能以旧版本成功运行代替新提交验证。
- 本研究未修改业务代码、公开仓库、工作流或签名配置。
