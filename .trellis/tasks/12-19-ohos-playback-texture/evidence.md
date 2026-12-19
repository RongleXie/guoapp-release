# HarmonyOS playback texture evidence

## 2026-12-19 增强功能首轮对照

设备：HUAWEI Mate 70 Air（SUP-AL90），HarmonyOS 7.0.0.111，arm64  
包：`com.ronglexie.guoapp` 2.5.84 / build 278，调试安装  
固定路径：从首页“继续观看”进入“天道余途：苍途问道”，自动续播指定剧集。  
采集方式：启动播放后先截屏 A，等待约 10 秒截屏 B；按应用 PID 读取系统 ERROR 缓冲。  

文件目录：`F:\tmp\guoapp-device\contrast`

### 配置与结果

| 组别 | 补帧 | 画质增强 | 进程 PID | 截屏 A SHA256 | 截屏 B SHA256 | `ret=40601000` | `no dirty buffer` | `ReleaseBuffer failed` |
| --- | ---: | ---: | ---: | --- | --- | ---: | ---: | ---: |
| 基线 | 关 | 关 | 30519 | `92E05099CC649073C5937A6732B796BEF1BDE841B2D7CB91650EA83AA97557B9` | `CDFBA68B5A9A211591608CF6165C4969BAB6BBA532CFB49202E7DE944D16AD81` | 701 | 13 | 1 |
| 增强 | 关 | 开 | 43272 | `3CC272B364CED4EADFD7B870994BA64C1EB846EC1C20CA5444C3B1649168563D` | `FE983A372842848CE6E9726E766922783060A0D82888EDF7772EE9F12F6A14DE` | 582 | 10 | 4 |
| 补帧 | 开 | 关 | 45044 | `B47EC2431EC2BA0A82BC5B993A6CCB51709C8E2354BE6D9616B540A97BF7FC8B` | `CFBEE4E3F309ABDBBA1AAC209E98BC85D31AA29722F0091C4E1270AA803A6C0D` | 491 | 12 | 4 |
| 全开 | 开 | 开 | 47721 | `7AFAD1816C83311446123E50C87B3F74F71D89E79833287466079782224FB044` | `EA8B1D4E13A701F31CE73ACE9E8AFDDC83E13D50EA1523C067B7FD8D72F07D0C` | 494 | 17 | 3 |

每组截屏 A 与 B 的 SHA256 均不同，说明四组画面都在变化，播放链路没有完全停止。日志计数是按应用 PID 读取的累计 ERROR 缓冲，不是严格 10 秒窗口计数，因此横向比较应视为首轮筛查结果。

### 关键观察

1. 基线也出现大量 `ret=40601000`，证明错误来自 Flutter OHOS 外部纹理消费链路，不是补帧或画质增强参数单独造成。
2. 开启增强或补帧后错误计数没有出现单调恶化，首轮数据不足以判定负载叠加是主因。
3. `no dirty buffer` 和 `ReleaseBuffer failed` 与源码中的丢帧保护路径一致，进一步支持“生产消费节奏错位时安全丢帧”的解释。
4. 采样期间最后一次进程消失记录出现在设置与播放切换流程后；后续为对照强制重启并继续，当前无系统 faultlog 可读，因此不能把那次退出定性为 cppcrash。

### 结论与下一步

1. `ret=40601000` 是 Flutter OHOS 引擎外部纹理的周期性丢帧保护，当前版本基础播放仍可用。
2. 需要做更严格的固定窗口复测：每组清空/记录日志水位，采集精确 60 秒或 120 秒数据。
3. 需要补充主观录屏、卡顿时间轴、CPU/GPU、内存和温度。
4. 在精确复测确认增强导致显著劣化之前，不建议先动引擎；优先完成严格对照和调用时序审查。

## 2026-12-19 全开配置严格 60 秒复测

配置：补帧开 + 画质增强开。  
播放状态：从首页进入指定剧集第 807 集，点击播放确认画面后执行采样。  
采样器：`scripts/ohos_playback_sample.py`，提交 `4b5bae3`。  
PID：57535。输出目录：`F:\tmp\guoapp-device\contrast\strict-all-on`。

| 指标 | 采样前缓冲累计 | 60 秒后累计 | 60 秒增量 |
| --- | ---: | ---: | ---: |
| `ret=40601000` | 399 | 399 | 0 |
| `no dirty buffer` | 6 | 6 | 0 |
| `ReleaseBuffer failed` | 0 | 0 | 0 |
| 崩溃提示 | 0 | 0 | 0 |

结论：

1. `ret=40601000` 不是持续每帧错误。此前累计计数主要来自启动、切集和 Surface 重建阶段。
2. 播放进入稳定态后，60 秒内没有任何新增外部纹理获取失败。
3. 这把修复目标从“播放中持续错误”修正为“启动和切换窗口内的 Surface 生命周期抖动”。
4. 后续应采集进入播放前 60 秒和切集前后 60 秒的严格窗口，而不是播放中稳态窗口。

## 2026-12-19 本轮静态与脚本验证

| 检查 | 结果 | 说明 |
| --- | --- | --- |
| `go vet ./core` | 通过 | 无输出即成功 |
| `go test ./core -count=1` | 通过 | 约 12.1s |
| `go test -tags=openharmony_compat ./core -count=1` | 通过 | 约 10.6s |
| `scripts/test_ohos_playback_sample.py` | 6/6 通过 | 新增固定窗口采样器回归 |
| `scripts/test_ohos_hap.py` | 13/13 通过 | 既有 HAP 结构回归 |
| `scripts/test_ohos_device.py` | 12/12 通过 | 既有设备门禁回归 |
| `scripts/test_ohos_upstream.py` | 16/16 通过 | 既有上游巡检回归 |
| `git diff --check` | 通过 | 本轮所有提交前检查 |
| Flutter analyze/test | 未执行 | 当前 PATH 只有独立 Dart，Flutter OHOS SDK 本机不可用；待主会话环境补齐后复跑 |

结论：本轮新增脚本与 Go 门禁全部通过。Flutter 门禁未引入回归风险（无 Flutter 代码改动），但按任务验收仍需在可用环境补跑。
