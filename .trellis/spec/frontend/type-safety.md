# type-safety

参考 lib/core_bridge.dart 中 _nativeRequest 使用 try/finally。toNativeUtf8() 配 malloc.free，原生输出配 DuanjuFree。通道响应须检查 null、类型和平台异常。
