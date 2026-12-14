# state-management

播放器状态归 PlaybackSession。偏好沿用 shared_preferences，核心状态经 repository.initialize 加载。避免在 build 中重复初始化。

## LocalStore 用户设置的写入顺序

### 适用范围

搜索记录和播放偏好共用 `users/<用户 ID>/settings.json`。修改任一字段时都要保留同一用户已写入的其余字段。

### 入口

`rememberSearch(text, {source})`、`forgetSearch(query)` 和 `clearRecentSearches()` 返回 `Future<void>`。普通用户偏好走 `_userSetting(key, value)`。

### 写入约定

入队前保存当前用户的 epoch。进入队列后复核用户和锁定状态，使用最新数据计算变更。只在队列内调用 `_saveUserSetting`。合并字段后先等待 `_write` 成功，再替换 `_userSettings`，最后通知监听者。搜索词去掉首尾空白后最多 80 个 Unicode 码点，按搜索键去重，最近的 100 条优先。

### 异常处理

| 条件 | 行为 |
| --- | --- |
| 新增时为空、超长、无痕、锁定或用户已切换 | 跳过写入和通知 |
| 删除或清空时锁定或用户已切换 | 抛出 StateError，不改动当前用户 |
| 要删除的词不存在 | 跳过写入和通知 |
| 写入失败并抛错 | 向调用者传递失败，内存仍保留上次成功的内容，不通知 |

### 典型用例

连续新增甲、乙，删除甲，再保存 1.5 倍速。清空记录后再次调整倍速。分别重新打开存储，核对搜索记录与倍速。

### 回归断言

`test/local_store_test.dart` 验证每次通知的列表快照、重开后的乙和清空后的空列表。模拟新增、删除、清空在落盘前失败，确认没有通知，重开仍能读到原记录。

### 常见错误与修正

只写文件就通知，下一次保存倍速会从旧内存重新生成整个文件，覆盖刚写入的搜索列表。统一调用 `_saveUserSetting` 可以让后续排队的修改读到上一次成功的结果。
