# 执行顺序

- [x] 使用原项目历史。
- [x] 核对 origin/main、upstream HEAD 与 8f3c0d3，保持继承的 Actions 关闭。
- [x] 执行验证并留存结果。gh repo view RongleXie/guoapp --json visibility,isFork、git ls-remote upstream HEAD、flutter --version
- [x] 对照基线复核失败项，在任务内记录证据和遗留项。

## 复核记录
2026-12-14 核验 RongleXie/guoapp PRIVATE、isFork=false、Actions 关闭。origin/main 和 upstream HEAD 均为 8f3c0d3。Flutter OHOS 9b4e3db8、Dart 3.14.0、Go 1.27.3。首个验证包 SHA256 为 B5012AF58FC1E5C197AAFB713A2024DAB515BBAB9E9F66EC8940888EC0C2945A。
