# Research: 公开候选 2.5.67+261 导出方案

- Query: 评估当前私有适配代码导出为新的无历史公开候选（rc8）的兼容性，并识别公开覆盖层需要更新的最小范围。
- Scope: internal
- Date: 2026-12-16

## Findings

### 1. 私有同步基线与候选输入

当前工作区的代码基线分成三个状态，不能把索引中的未提交合入当作发行提交。

- 私有适配分支已提交版本为 `e662cce`，版本 `2.5.66+260`。
- 私有 `main` 已推进到上游提交 `b65be680`。
- 上游最新为 `5e2d430f2d23806739fae308854d63b5e40d4451`，版本 `2.5.67+261`。
- 当前工作区曾出现上游合入后的已暂存改动，包含远程配置、TV 推送、备份 URI、焦点和滑杆等变更。公开导出必须基于最终提交的完整 SHA，不得基于临时索引或脏工作区。

用现有 `prepare.py` 在内存中把 `DEV=e662cce`、`BASE=b65be680`、`HEAD=5e2d430` 代入测试，三方合并成功，得到 963 个候选文件、212 个省略路径，合并文件为 `lib/local_store.dart` 和 `lib/ui/settings/settings_sections.dart`。这说明导出器的三方合并逻辑能够处理本轮上游变化。

### 2. `prepare.py` 必须更新的常量

现有文件 `F:/iProgramming/iProjects/temp/hongguotv/guoapp-public-review/prepare.py` 仍固定为 rc7 的三方输入：

- `DEV` 仍是 `f38ce909`。
- `BASE` 仍是 `2058bc9`。
- `HEAD` 仍是 `00f2c5d`。

生成 rc8 前必须把它们改为最终私有适配提交、共同基线和上游 `5e2d430`。建议在私有合入提交完成后使用：

- `DEV=<最终 feat/ohos-poc 合入提交>`。若最终合入提交只记录了私有适配与上游 2.5.66+260，则可使用 `e662cce`。
- `BASE=b65be680f97045ea51e4f90db421b203eaf4ce2f`。
- `HEAD=5e2d430f2d23806739fae308854d63b5e40d4451`。

使用前必须确认 `git merge-base DEV HEAD` 等于 `BASE`，并重新生成 `rc8/review.json`、`files.tsv` 和 `omitted.txt`。旧 rc7 的清单摘要和 2.5.64+258 元数据不能复用。

### 3. 发行覆盖层的必要更新

现有覆盖层位置为 `guoapp-public-review/overlay/`。以下内容不应反向同步到私有开发库，而应继续留在公开候选生成流程中。

1. `overlay/native/core/public_release_test.go` 需要更新。它仍调用 `nativeUsageServers` 和 `engine.reportUsage`，但上游 2.5.66+260 已删除匿名统计实现，当前私有源码中这两个符号不存在。若不更新，rc8 公开候选的 Go 测试会编译失败。应删除统计相关断言，只保留 `nativeEffectiveProjectURL`、空更新源和模块云默认关闭检查。
2. `overlay/README.md` 需要更新版本和来源说明。当前仍写着上游 `00f2c5d`、版本 `2.5.64+258`，并保留匿名使用统计说明。应改为上游 `5e2d430`、版本 `2.5.67+261`，按公开版本真实功能更新变更说明，并删除已经由上游移除的匿名统计描述。
3. `overlay/.github/workflows/build.yml`、`ohos.yml`、`scripts/app_archive.py`、`scripts/ohos_publish.py` 的职责仍是公开发行覆盖层。当前候选生成器能成功加载这些文件，未发现因 2.5.67+261 版本字段变化而必须改动的接口。发布脚本继续要求公开仓库、手动触发、唯一标签、完整清单和预发布。
4. `overlay/test/remote_switch_test.dart` 仍是必要覆盖层。它为公开版禁用远程开关后的 `RemoteSwitch.check` 注入测试源，避免空默认源导致原上游测试无法访问夹具。该改动属于公开测试适配，不应回写私有默认端点。
5. `overlay/native/core/public_release_test.go` 与 `prepare.py` 的隔离规则必须同时更新。`prepare.py` 仍会清空崩溃上报、远程开关、模块更新和应用更新默认源，并将应用更新项目地址改为 `RongleXie/guoapp-release`。这些隔离是公开发行策略，不能直接改私有库默认行为。

### 4. 新版本安全审查重点

上游 2.5.67+261 引入 TV 配对、局域网配置推送、远程页面协议、备份 URI 和更多设置焦点逻辑。公开候选必须新增以下审查：

- 扫描局域网服务是否绑定过宽地址、是否把配置或凭据写入日志、是否允许未经确认的远程写入。
- 检查 `lib/remote/remote_*` 与 `lib/ui/mine/vod_config_loader.dart` 的导入、导出和监听生命周期，确保公开候选未带本机路径、测试地址或设备标识。
- 检查 `lib/local_store.dart` 的备份 URI 类型迁移是否兼容旧备份，检查鸿蒙分支是否仍绕过不支持的凭据存储。
- 检查 TV/手机双向推送在 HarmonyOS 上是否被错误启用。公开候选需要保留平台判断和失败回退，不应因共享 Dart 合并而把 Android/TV 专属 API 带入鸿蒙 Stage。
- 扫描新版本 `CHANGELOG.md`、README 和工作流中的上游仓库、私有路径、令牌、签名材料和本机目录。

### 5. 公开库同步和构建顺序

建议顺序如下：

1. 先完成私有 `feat/ohos-poc` 对上游 2.5.67+261 的合入，提交并推送，确保工作区干净。
2. 更新 `prepare.py` 的 `DEV/BASE/HEAD`，更新覆盖层中的 `public_release_test.go` 和 README，生成新的 `rc8`。
3. 运行 `prepare.py rc8 --verify`，检查候选文件、清单 SHA-256、省略清单和公开安全扫描。
4. 用 rc8 的源码快照逐文件更新公开库 `main`，不要直接把私有仓库历史推送到公开库。
5. 先运行全平台和鸿蒙工作流的 `publish_release=false` 验证。两个工作流的产物必须来自同一公开提交。
6. 验证通过后，再分别运行 `publish_release=true`，创建新的全平台和鸿蒙预发布。旧的 2.5.64+258 Release 和标签保持不变。
7. 发布后核对 Release 标签指向、附件数量、`SHA256SUMS`、`inventory.json`、上游提交和完整候选清单。

### 6. 当前结论

导出器的三方合并能力对 2.5.67+261 基本可用，公开候选不需要把公开专用隔离逻辑反向写入私有库。必须先提交私有同步结果，再更新候选生成器常量和至少一个过时的公开测试覆盖层文件。README 和发行说明也必须随版本更新。完成这些修改后才能生成 rc8 并触发公开云构建。

## Files found

- `F:/iProgramming/iProjects/temp/hongguotv/guoapp-public-review/prepare.py` — 固定三方提交并执行无历史导出、公开隔离和覆盖层替换。
- `F:/iProgramming/iProjects/temp/hongguotv/guoapp-public-review/overlay/native/core/public_release_test.go` — 公开更新、模块云隔离回归，但仍引用已删除的匿名统计符号。
- `F:/iProgramming/iProjects/temp/hongguotv/guoapp-public-review/overlay/test/remote_switch_test.dart` — 公开版远程开关测试源注入。
- `F:/iProgramming/iProjects/temp/hongguotv/guoapp-public-review/overlay/README.md` — 公开库说明，目前仍是 2.5.64+258 旧文案。
- `.trellis/spec/backend/harmonyos.md` — 鸿蒙构建、候选、签名和发布门禁。
- `.trellis/spec/frontend/harmonyos.md` — Flutter/ArkTS 平台边界和真机验收要求。

## Code patterns

- `prepare.py:13-15` 固定 `DEV/BASE/HEAD`，候选生成必须更新。
- `prepare.py:97-169` 通过严格替换清空公开默认远程端点，并保留显式配置路径。
- `prepare.py:192-198` 将覆盖层文件替换进候选，覆盖层不是私有开发源。
- `native/core/app_update.go:94-100` 私有鸿蒙默认更新源保持禁用，公开版适配后会清空所有默认源。
- `lib/remote_switch.dart:171-176` 私有版本仍有上游双源，公开版覆盖为空列表并通过 `sources` 注入测试。
- `native/core/module_cloud_update.go:58-61` 私有版本仍使用上游默认模块源，公开版覆盖为空列表。

## External references

无外部资料。本研究基于本地仓库、公开候选生成器和公开覆盖层。

## Related specs

- `.trellis/spec/backend/harmonyos.md`
- `.trellis/spec/frontend/harmonyos.md`
- `.trellis/spec/guides/index.md`

## Caveats / Not Found

- 本研究没有提交私有同步、修改 `prepare.py` 或更新公开库。
- `prepare.py rc8 --verify` 不能在候选目录不存在时单独完成，必须先创建新的 rc8 目录或使用独立的内存构建检查。
- 公开 Actions 额度和 runner 状态可能随计费周期变化，实际发布前仍需重新查询。
