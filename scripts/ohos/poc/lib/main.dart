import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class Core {
  final library = DynamicLibrary.open('libduanju_core.so');
  late final request = library
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)
      >('DuanjuRequest');
  late final release = library
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('DuanjuFree');

  Map<String, dynamic> call(
    String action, [
    Map<String, String> args = const {},
  ]) {
    final input = jsonEncode({'action': action, ...args}).toNativeUtf8();
    try {
      final result = request(input);
      if (result == nullptr) throw StateError('$action 返回空指针');
      try {
        final envelope =
            jsonDecode(result.toDartString()) as Map<String, dynamic>;
        if (envelope['ok'] != true)
          throw StateError('$action ${envelope['error']}');
        return envelope['data'] as Map<String, dynamic>;
      } finally {
        release(result);
      }
    } finally {
      malloc.free(input);
    }
  }
}

String initialize(List<String> paths) {
  final core = Core();
  final data = core.call('initialize', {
    'directory': '${paths[0]}/guoapp',
    'cache': '${paths[1]}/guoapp',
  });
  final status = core.call('mihomoStatus');
  if (status['platform'] != 'ohos' ||
      status['supported'] != false ||
      status['arch'] != 'arm64') {
    throw StateError('平台隔离检查失败');
  }
  core.call('resourceSettings');
  return 'ohos · arm64\n核心 ${data['version']} · 站源 ${(data['sources'] as List).length} 个\n初始化和设置读取成功';
}

void exercise(int count) {
  final core = Core();
  for (var i = 0; i < count; i++) {
    core.call('resourceSettings');
  }
}

Future<String> probe(bool stress) async {
  final paths = await const MethodChannel(
    'guoapp/poc',
  ).invokeListMethod<String>('paths');
  if (paths == null ||
      paths.length != 2 ||
      paths.any((p) => !p.startsWith('/'))) {
    throw StateError('无法读取沙箱路径');
  }
  final report = await Isolate.run(() => initialize(paths));
  if (!stress) return report;
  await Isolate.run(() => exercise(1000));
  await Future.wait(List.generate(4, (_) => Isolate.run(() => exercise(250))));
  return '$report\n串行 1000 次、并发 4 × 250 次通过';
}

void main() => runApp(
  MaterialApp(
    theme: ThemeData(colorSchemeSeed: const Color(0xff00675c)),
    home: const ProbePage(),
  ),
);

class ProbePage extends StatefulWidget {
  const ProbePage({super.key});
  @override
  State<ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<ProbePage> {
  Future<String> task = probe(false);
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('GuoApp · 鸿蒙核心验证')),
    body: FutureBuilder<String>(
      future: task,
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              !ready
                  ? '检测中…'
                  : snapshot.hasError
                  ? '检测失败'
                  : '检测通过',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 16),
            SelectableText(
              !ready
                  ? '正在调用 Go 核心'
                  : snapshot.data ?? snapshot.error.toString(),
            ),
            const SizedBox(height: 32),
            FilledButton(
              onPressed: ready
                  ? () => setState(() => task = probe(false))
                  : null,
              child: const Text('重新检测'),
            ),
            OutlinedButton(
              onPressed: ready && !snapshot.hasError
                  ? () => setState(() => task = probe(true))
                  : null,
              child: const Text('测试 2000 次 FFI 调用'),
            ),
          ],
        );
      },
    ),
  );
}
