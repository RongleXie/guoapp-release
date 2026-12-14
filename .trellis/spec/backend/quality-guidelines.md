# quality-guidelines

运行 gofmt 和 go test ./core，同时测试 -tags=openharmony_compat。例见 TestDefaultPlatform 与 TestHarmonyPlatform。Go 编译目标和 AppPlatform 分开。核对最终 HAP 的导出符号和 NEEDED。
