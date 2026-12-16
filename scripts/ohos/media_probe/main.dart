import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

const _channel = MethodChannel('guoapp/media_probe');
const _timeout = Duration(seconds: 15);

Future<String> _sample() async {
  final path = await _channel.invokeMethod<String>('path');
  if (path == null || !path.startsWith('/') || !path.endsWith('/probe.mp4')) {
    throw StateError('无效的样本路径');
  }
  final data = await rootBundle.load('assets/probe.mp4');
  await File(path).writeAsBytes(Uint8List.sublistView(data), flush: true);
  return path;
}

void main() => runApp(const MaterialApp(home: ProbePage()));

class ProbePage extends StatefulWidget {
  const ProbePage({super.key, this.sample = _sample});
  final Future<String> Function() sample;

  @override
  State<ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<ProbePage> {
  final _results = <String>[];
  late final AppLifecycleListener _lifecycle;
  Completer<String>? _stop;
  int? _texture;
  bool _blocked = false;
  String _status = '请选择播放器';

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () => _finish('切至后台'),
      onPause: () => _finish('切至后台'),
    );
  }

  void _finish(String reason) {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete(reason);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _finish('退出页面');
    super.dispose();
  }

  Future<void> _run(bool mpv) async {
    if (_stop != null || _blocked) return;
    final engine = mpv ? 'MPV' : 'AVPlayer';
    final stop = _stop = Completer<String>();
    setState(() => _status = '正在加载样本');
    Player? player;
    StreamSubscription<String>? errors;
    bool prepared = false;
    Timer? timer;
    final clock = Stopwatch();
    String? milestone;
    String outcome = '已停止';
    try {
      final path = await widget.sample().timeout(_timeout);
      if (stop.isCompleted) return;
      setState(() => _status = '$engine 准备中');
      clock.start();
      final int? id;
      VideoController? controller;
      if (mpv) {
        MediaKit.ensureInitialized();
        player = Player(
          configuration: const PlayerConfiguration(
            bufferSize: 32 * 1024 * 1024,
            logLevel: MPVLogLevel.error,
          ),
        );
        errors = player.stream.error.listen((_) => _finish('播放错误'));
        controller = VideoController(player);
        final platform = await controller.platform.future.timeout(_timeout);
        id = platform.id.value;
      } else {
        prepared = true;
        id = await _channel.invokeMethod<int>('prepare').timeout(_timeout);
      }
      if (stop.isCompleted) return;
      if (id == null || id < 0) throw StateError('无效的纹理编号');
      setState(() => _texture = id);
      await WidgetsBinding.instance.endOfFrame.timeout(_timeout);
      if (stop.isCompleted) return;
      final Future<void> signal;
      if (controller != null) {
        // The pinned OHOS backend completes this after applying videoParams
        // to the surface. It does not signal presentation on the display.
        signal = Future.wait<void>([
          controller.player.open(Media(path)),
          controller.waitUntilFirstFrameRendered,
        ], eagerError: true);
      } else {
        signal = _channel.invokeMethod<void>('play');
      }
      await Future.any<void>([signal, stop.future]).timeout(_timeout);
      if (stop.isCompleted) return;
      final event = mpv ? '视频尺寸就绪' : '开始渲染';
      milestone = '$event ${clock.elapsedMilliseconds} ms';
      setState(() => _status = '$engine · $milestone');
      timer = Timer(const Duration(seconds: 12), () => _finish('定时停止'));
      await stop.future;
    } on TimeoutException {
      outcome = '等待超时';
    } catch (error) {
      outcome = '失败（${error.runtimeType}）';
    } finally {
      timer?.cancel();
      if (stop.isCompleted) outcome = await stop.future;
      if (mounted) {
        setState(() {
          _texture = null;
          _status = '正在释放 $engine';
        });
      }
      clock.reset();
      String release = '未创建播放器';
      try {
        if (prepared || player != null) {
          await Future.wait<void>([
            if (errors != null) errors.cancel(),
            if (player != null) player.dispose(),
            if (prepared) _channel.invokeMethod<void>('release'),
          ]).timeout(_timeout);
          release = '释放返回 ${clock.elapsedMilliseconds} ms';
        }
      } catch (error) {
        if (prepared &&
            error is PlatformException &&
            error.code == 'playback') {
          outcome = '播放错误';
          release = '播放器已提前释放';
        } else {
          _blocked = true;
          release = '释放未确认，请重启应用';
        }
      }
      if (mounted) {
        setState(() {
          _stop = null;
          _status = release;
          _results.insert(
            0,
            [engine, ?milestone, outcome, release].join(' · '),
          );
          if (_results.length > 20) _results.removeLast();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _stop == null && !_blocked;
    return Scaffold(
      appBar: AppBar(title: const Text('鸿蒙播放对照')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: Colors.black,
                child: _texture == null ? null : Texture(textureId: _texture!),
              ),
            ),
            const SizedBox(height: 12),
            Text(_status, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              children: [
                FilledButton(
                  onPressed: ready ? () => _run(false) : null,
                  child: const Text('AVPlayer'),
                ),
                FilledButton(
                  onPressed: ready ? () => _run(true) : null,
                  child: const Text('MPV'),
                ),
                OutlinedButton(
                  onPressed: _stop == null ? null : () => _finish('手动停止'),
                  child: const Text('停止'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '同一段本地视频，时长 12 秒。计时从创建播放器前开始。AVPlayer 记录开始渲染回调，MPV 记录打开文件和视频尺寸设置完成。两者触发点不同，实际首帧请用录屏确认。',
            ),
            const Divider(),
            for (final result in _results)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(result),
              ),
          ],
        ),
      ),
    );
  }
}
