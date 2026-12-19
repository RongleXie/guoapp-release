# HarmonyOS playback texture check evidence

检查时间：2026-12-19  
分支：`feat/ohos-poc`，HEAD：`36e64bd`  
任务分支成果已通过合并提交同步。工作区：干净。

## 复核范围

- PRD、design、implement、research、evidence。
- 提交 `9d6226d` 至 `36e64bd` 的文档、脚本和测试变更。
- 新增采样器 `scripts/ohos_playback_sample.py` 与配套测试。
- 真机对照和严格稳态采样的数据、结论与限制。
- 源码研究文档中的 Flutter OHOS 引擎引用和行号。

## 门禁复跑

| 检查 | 结果 |
| --- | --- |
| `go vet ./core` | 通过 |
| `go test ./core -count=1` | 通过（15.975s） |
| `go test -tags=openharmony_compat ./core -count=1` | 通过（15.199s） |
| `scripts/test_ohos_playback_sample.py` | 6/6 通过 |
| `scripts/test_ohos_hap.py` | 13/13 通过 |
| `scripts/test_ohos_device.py` | 12/12 通过 |
| `scripts/test_ohos_upstream.py` | 16/16 通过 |
| `git diff --check` | 通过 |

## 结论

1. `ret=40601000` 已记录到 Flutter OHOS 引擎外部纹理源码路径，并区分了“启动/切换窗口爆发”和“稳定播放为 0”的证据边界。
2. 新增测试是纯静态解析与窗口增量逻辑，无业务播放行为变更，符合 OHOS-only 最小影响要求。
3. 四组首轮对照数据、截屏哈希、错误计数和限制说明完整。
4. 当前不能标记验收的项与 PRD 一致：Flutter 门禁待环境、最小 HAP 与严格分窗口复测待做、最终 OHOS-only 修复待按切换窗口证据设计。
5. PRD 中“修复后的基础播放没有持续增长的 BufferQueue 错误”已有稳态 60 秒增量 0 证据，但还需切换窗口复测确认边界。

检查结果：通过，带明确剩余验收项。可以进入下一阶段切换窗口复测或派发新的实现任务。
