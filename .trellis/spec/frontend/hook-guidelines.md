# hook-guidelines

参考 lib/main.dart 的 AppLifecycleListener 和 dispose。异步返回后先检查 mounted 再调用 setState。
