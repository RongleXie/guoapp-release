import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../widgets/contained_slider.dart';
import '../widgets/explicit_zone_focus.dart';
import '../widgets/focus_ring.dart';
import '../widgets/tv_focus_sections.dart';
import 'playback_sheets.dart';
import 'player_surface.dart' show formatClock;

bool get castSupported => !Platform.isIOS;

Future<void> startCast(BuildContext context, PlaybackSession session) async {
  session.pause();
  final navigator = Navigator.of(context);
  // 还焦：设备表/投屏页关掉后回开它的钮（TV 底栏投屏钮等），
  // 不掉 scope 让遥控失联；只记开表前的真实焦点。
  final opener = FocusManager.instance.primaryFocus;
  void restoreOpener() {
    if (opener == null || opener is FocusScopeNode) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (focusNodeAttached(opener) && opener.canRequestFocus) {
        opener.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
  CastDevice? picked;
  await showPlayerSheet(
    context,
    (context) => _CastDevices(
      repository: session.repository,
      onPick: (device) {
        picked = device;
        Navigator.pop(context);
      },
    ),
  );
  final device = picked;
  if (device == null || !navigator.mounted) {
    restoreOpener();
    return;
  }
  final result = await navigator.push<(int, double, bool)>(
    MaterialPageRoute(
      builder: (_) => CastPage(session: session, device: device),
    ),
  );
  restoreOpener();
  if (result == null) return;
  final (index, position, resumeLocal) = result;
  if (resumeLocal) {
    // 投屏失败回退：直接在本机接着播，不让用户自己再点播放。
    unawaited(session.play(index, position: position));
  } else if (index != session.index ||
      (position - session.currentPosition).abs() > 2) {
    unawaited(session.play(index, position: position, playWhenReady: false));
  }
}

class _CastDevices extends StatefulWidget {
  const _CastDevices({required this.repository, required this.onPick});
  final AppRepository repository;
  final ValueChanged<CastDevice> onPick;

  @override
  State<_CastDevices> createState() => _CastDevicesState();
}

class _CastDevicesState extends State<_CastDevices> {
  List<CastDevice> _devices = const [];
  bool _searching = false;
  String? _error;
  // TV/pad 显式段表节点：头行[重新搜索,关闭] → 设备逐行。
  // 此前零节点零首焦，搜索中刷新钮禁用、设备行靠几何遍历。
  final _refreshFocus = FocusNode(debugLabel: 'cast-refresh');
  final _closeFocus = FocusNode(debugLabel: 'cast-close');
  final _deviceNodes = <String, FocusNode>{};

  // 节点认设备 id 不认下标：重新搜索设备序变化时焦点
  // 随设备走，不串到占原下标的另一台。
  FocusNode _deviceNode(CastDevice device) => _deviceNodes.putIfAbsent(
    device.id,
    () => FocusNode(debugLabel: 'cast-device-${device.id}'),
  );

  bool get _remote {
    final form = AppScope.formFactorOf(context);
    return form == FormFactor.television || form == FormFactor.pad;
  }

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 首搜不能放 initState：_search 同步经 _land 读 _remote
    // （AppScope/MediaQuery 依赖），initState 里 dependOn
    // 抛断言且搜索根本不启动（设备表永远搜不到）。
    // didChangeDependencies 依赖变化会重入，守卫只首搜一次，
    // 重新搜索走刷新钮。
    if (_started) return;
    _started = true;
    unawaited(_search());
  }

  @override
  void dispose() {
    _refreshFocus.dispose();
    _closeFocus.dispose();
    for (final node in _deviceNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// 搜索换批后落焦：焦点悬空或还停刷新钮（搜索期首焦）
  /// 时落目标；用户已自行落到关闭/设备行时不抢。
  void _land(FocusNode target, {bool fromDeviceRow = false}) {
    if (!_remote) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null &&
          primary is! FocusScopeNode &&
          primary != _refreshFocus &&
          !(fromDeviceRow && _deviceNodes.values.contains(primary))) {
        return;
      }
      if (focusNodeAttached(target) && target.canRequestFocus) {
        target.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _search() async {
    if (_searching) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    // 列表换成搜索中时设备行卸载：正聚焦设备行先落刷新钮。
    _land(_refreshFocus, fromDeviceRow: true);
    try {
      final devices = await widget.repository.castDevices();
      if (mounted) setState(() => _devices = devices);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    if (mounted) setState(() => _searching = false);
    // 首焦：有设备落首台，空态/失败落重新搜索。
    if (mounted) {
      _land(
        _error == null && _devices.isNotEmpty
            ? _deviceNode(_devices.first)
            : _refreshFocus,
      );
    }
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (!_remote) return KeyEventResult.ignored;
      final result = tvNodeTableKey(event, [
        [_refreshFocus, _closeFocus],
        if (!_searching && _error == null)
          for (final device in _devices) [_deviceNode(device)],
      ]);
      return result == KeyEventResult.ignored
          ? remotePageKey(context, event)
          : result;
    },
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(child: Text(tr('选择投屏设备'), style: sheetTitle)),
            FocusRing(
              radius: 999,
              child: IconButton(
                focusNode: _refreshFocus,
                autofocus: _remote,
                // 搜索中保焦拦动作不禁用，图标换转圈示 busy。
                onPressed: _searching ? () {} : _search,
                icon: _searching
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                tooltip: tr('重新搜索'),
              ),
            ),
            FocusRing(
              radius: 999,
              child: IconButton(
                focusNode: _closeFocus,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
                tooltip: tr('关闭'),
              ),
            ),
          ],
        ),
        Expanded(
          child: _searching
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 16,
                    children: [
                      const CircularProgressIndicator(),
                      Text(tr('正在搜索同一 Wi-Fi 下的电视或盒子…')),
                    ],
                  ),
                )
              : _error != null
              ? _message(_error!)
              : _devices.isEmpty
              ? _message(
                  tr(
                    '没有找到可投屏的设备。\n请确认电视或盒子已开机，并且和本机连着同一个 Wi-Fi，然后重新搜索。',
                  ),
                )
              : ListView(
                  children: [
                    for (final device in _devices)
                      ListTile(
                        key: ValueKey(device.id),
                        focusNode: _deviceNode(device),
                        leading: const Icon(Icons.tv_rounded),
                        title: Text(device.name),
                        onTap: () => widget.onPick(device),
                      ),
                  ],
                ),
        ),
      ],
    ),
  );
}

class CastPage extends StatefulWidget {
  const CastPage({super.key, required this.session, required this.device});
  final PlaybackSession session;
  final CastDevice device;

  @override
  State<CastPage> createState() => _CastPageState();
}

class _CastPageState extends State<CastPage> {
  late int _index = widget.session.index;
  Timer? _timer;
  Future<void> _pending = Future.value();
  String _state = 'loading';
  String? _error;
  double? _drag;
  double _position = 0;
  double _duration = 0;
  int _ticks = 0;
  int _failures = 0;
  bool _busy = false;
  bool _started = false;
  bool _played = false;
  bool _polling = false;
  bool _leaving = false;
  bool _intent = true;
  // TV/pad 显式节点：返回/进度/上一集/播放/下一集/音量/
  // 重连/本机播放逐个登记，方向键走分区表；条件行（音量
  // 行、重连钮）卸载致焦点悬空时自救回播放钮。
  final _nodes = <String, FocusNode>{};
  bool _pageHadFocus = false;

  FocusNode _node(String id) =>
      _nodes.putIfAbsent(id, () => FocusNode(debugLabel: 'cast-page-$id'));

  bool get _remote {
    final form = AppScope.formFactorOf(context);
    return form == FormFactor.television || form == FormFactor.pad;
  }

  PlaybackSession get _session => widget.session;
  List<Episode> get _episodes => _session.detail.episodes;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _play(_index, position: _session.currentPosition);
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final node in _nodes.values) {
      node.dispose();
    }
    MediaControls.instance.release(this);
    if (!_leaving) {
      unawaited(
        _session.repository.castControl('stop').catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  void _play(int index, {double position = 0}) {
    if (_busy || _leaving) return;
    setState(() {
      _busy = true;
      _started = false;
      _played = false;
      _error = null;
      _index = index;
      _position = position;
      _duration = 0;
      _state = 'loading';
      _intent = true;
    });
    _syncMedia();
    _pending = () async {
      try {
        await _session.repository.castPlay(
          widget.device,
          _session.detail.drama,
          _episodes[index],
          quality: _session.quality,
          position: position,
        );
        _started = true;
      } catch (error) {
        _error = '$error';
      }
      _busy = false;
      if (mounted) {
        setState(() {});
        _syncMedia();
      }
    }();
  }

  void _syncMedia() {
    final episode = _episodes[_index];
    MediaControls.instance.update(
      this,
      MediaState(
        title: _session.detail.drama.title,
        subtitle: '${episode.title} · ${widget.device.name}',
        artwork: _session.repository.knownCover(_session.detail.drama) ?? '',
        active: _intent && !_leaving && (_busy || _started),
        playing: !_busy && _state == 'playing',
        position: Duration(milliseconds: (_position * 1000).round()),
        duration: Duration(milliseconds: (_duration * 1000).round()),
        rate: 1,
        hasPrevious: _index > 0,
        hasNext: _index + 1 < _episodes.length,
        remote: true,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (!mounted || !_started || _busy || _leaving) return;
    switch (command) {
      case MediaCommand.play:
        _setPlaying(true);
      case MediaCommand.pause:
        _setPlaying(false);
      case MediaCommand.toggle:
        _setPlaying(_state != 'playing');
      case MediaCommand.next:
        if (_index + 1 < _episodes.length) _play(_index + 1);
      case MediaCommand.previous:
        if (_index > 0) _play(_index - 1);
      case MediaCommand.seek:
        if (position == null || _duration <= 0) return;
        setState(() => _position = position.inMilliseconds / 1000);
        unawaited(_control('seek', position: _position));
    }
  }

  void _setPlaying(bool playing) {
    _intent = playing;
    _syncMedia();
    unawaited(_control(playing ? 'resume' : 'pause'));
  }

  Future<void> _poll() async {
    if (!_started || _busy || _polling || _leaving) return;
    _polling = true;
    try {
      final status = await _session.repository.castStatus();
      if (!mounted || _busy || _leaving) return;
      _failures = 0;
      var ended = false;
      if (status.state == 'playing' || status.state == 'paused') {
        _played = true;
        if (status.state == 'playing' && _state != 'playing') _intent = true;
        _position = status.position;
        if (status.duration > 0) _duration = status.duration;
        if (++_ticks % 5 == 0) _save();
      } else if (status.state == 'stopped' && _played) {
        _played = false;
        ended = _duration > 0 && _position >= _duration - 5;
        if (ended) _position = _duration;
        _save();
      }
      setState(() {
        _state = status.state;
        _error = null;
      });
      if (ended && _index + 1 < _episodes.length) {
        _play(_index + 1);
      } else {
        if (ended) _intent = false;
        _syncMedia();
      }
    } catch (error) {
      if (mounted && !_busy && ++_failures >= 3) {
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _save() {
    if (_position < .1) return;
    unawaited(
      _session.store
          .saveWatch(
            WatchEntry(
              drama: _session.repository.catalogUpdates.current(
                _session.detail.drama,
              ),
              episode: _episodes[_index].number,
              position: _position,
              duration: _duration,
              updatedAt: DateTime.now(),
            ),
            quiet: true,
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _control(String command, {double position = 0}) async {
    try {
      await _session.repository.castControl(command, position: position);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _exit({bool resumeLocal = false}) async {
    if (_leaving) return;
    setState(() => _leaving = true);
    _timer?.cancel();
    _save();
    final navigator = Navigator.of(context);
    await _pending;
    try {
      await _session.repository.castControl('stop');
    } catch (_) {}
    if (mounted) navigator.pop((_index, _position, resumeLocal));
  }

  String get _label {
    if (_leaving) return tr('正在结束投屏…');
    if (_busy) return tr('正在连接「{0}」…', [widget.device.name]);
    if (!_started) return tr('投屏没有成功');
    return switch (_state) {
      'playing' => tr('正在播放'),
      'paused' => tr('已暂停'),
      'loading' => tr('电视正在加载…'),
      _ => tr('已停止'),
    };
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: playerTheme(context),
    child: Builder(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final active = _started && !_busy && !_leaving;
        final seekable = active && _duration > 0;
        final max = _duration > 0 ? _duration : 1.0;
        final shown = (_drag ?? _position).clamp(0.0, max);
        final muted = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
        if (_remote) {
          rescueZoneFocus(
            context,
            pageHadFocus: _pageHadFocus,
            target: () => _node('play'),
            deferred: true,
          );
        }
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_exit());
          },
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (focused) {
              if (focused) _pageHadFocus = true;
            },
            onKeyEvent: (_, event) {
              if (!_remote) return KeyEventResult.ignored;
              final result = tvSectionKey(context, event);
              return result == KeyEventResult.ignored
                  ? remotePageKey(context, event)
                  : result;
            },
            child: Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  focusNode: _node('back'),
                  onPressed: _exit,
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: MaterialLocalizations.of(
                    context,
                  ).backButtonTooltip,
                ),
                title: Text(tr('投屏')),
              ),
              body: SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: Column(
                        spacing: 12,
                        children: [
                          Icon(
                            Icons.cast_connected_rounded,
                            size: 56,
                            color: colors.primary,
                          ),
                          Text(
                            widget.device.name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '${_session.detail.drama.title} · ${_episodes[_index].title}',
                            textAlign: TextAlign.center,
                          ),
                          Text(_label, style: muted),
                          if (_error case final error?)
                            Text(
                              error,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colors.error),
                            ),
                          // 裸 Slider 上下左右全吞调值困焦：套
                          // ContainedSlider 后上下逃逸移焦、
                          // 左右仍调进度（与 audio/播放页同口径）。
                          ContainedSlider(
                            slider: Slider(
                              focusNode: _node('progress'),
                              value: shown,
                              max: max,
                              onChanged: seekable
                                  ? (value) => setState(() => _drag = value)
                                  : null,
                              onChangeEnd: (value) {
                                setState(() {
                                  _drag = null;
                                  _position = value;
                                });
                                unawaited(_control('seek', position: value));
                              },
                            ),
                          ),
                          Text(
                            '${formatClock(Duration(milliseconds: (shown * 1000).round()))} / ${formatClock(Duration(milliseconds: (_duration * 1000).round()))}',
                            style: muted.copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            spacing: 16,
                            children: [
                              IconButton(
                                focusNode: _node('previous'),
                                // 不可用保焦拦动作不禁用，灰色示状态。
                                onPressed: !_busy && !_leaving && _index > 0
                                    ? () => _play(_index - 1)
                                    : () {},
                                icon: const Icon(Icons.skip_previous_rounded),
                                iconSize: 32,
                                color: !_busy && !_leaving && _index > 0
                                    ? null
                                    : colors.onSurfaceVariant,
                                tooltip: tr('上一集'),
                              ),
                              if (_started || _busy)
                                IconButton.filled(
                                  focusNode: _node('play'),
                                  autofocus: _remote,
                                  onPressed: active
                                      ? () => _setPlaying(_state != 'playing')
                                      : () {},
                                  icon: Icon(
                                    _state == 'playing'
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                  iconSize: 40,
                                  tooltip: _state == 'playing'
                                      ? tr('暂停')
                                      : tr('播放'),
                                )
                              else
                                IconButton.filled(
                                  focusNode: _node('play'),
                                  autofocus: _remote,
                                  onPressed: _leaving
                                      ? () {}
                                      : () => _play(_index, position: _position),
                                  icon: const Icon(Icons.refresh_rounded),
                                  iconSize: 40,
                                  tooltip: tr('重试'),
                                ),
                              IconButton(
                                focusNode: _node('next'),
                                onPressed:
                                    !_busy &&
                                        !_leaving &&
                                        _index + 1 < _episodes.length
                                    ? () => _play(_index + 1)
                                    : () {},
                                icon: const Icon(Icons.skip_next_rounded),
                                iconSize: 32,
                                color:
                                    !_busy &&
                                        !_leaving &&
                                        _index + 1 < _episodes.length
                                    ? null
                                    : colors.onSurfaceVariant,
                                tooltip: tr('下一集'),
                              ),
                            ],
                          ),
                          if (_started && !_busy)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 8,
                              children: [
                                IconButton(
                                  focusNode: _node('volume-down'),
                                  onPressed: _leaving
                                      ? () {}
                                      : () => unawaited(_control('volumeDown')),
                                  icon: const Icon(Icons.volume_down_rounded),
                                  tooltip: tr('电视音量减小'),
                                ),
                                IconButton(
                                  focusNode: _node('volume-up'),
                                  onPressed: _leaving
                                      ? () {}
                                      : () => unawaited(_control('volumeUp')),
                                  icon: const Icon(Icons.volume_up_rounded),
                                  tooltip: tr('电视音量增大'),
                                ),
                                if (_error != null && _failures >= 3)
                                  TextButton.icon(
                                    focusNode: _node('reconnect'),
                                    onPressed: _leaving
                                        ? () {}
                                        : () =>
                                              _play(_index, position: _position),
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: Text(tr('重新连接')),
                                  ),
                              ],
                            ),
                          // 结束投屏只走左上返回键，不再重复放按钮。
                          if (!_started && !_busy)
                            FilledButton(
                              focusNode: _node('local'),
                              onPressed: _leaving
                                  ? () {}
                                  : () => _exit(resumeLocal: true),
                              child: Text(tr('改在本机播放')),
                            ),
                          Text(
                            Platform.isAndroid
                                ? tr(
                                    '投屏期间可以切到后台或熄屏，但不要从最近任务里划掉应用：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。',
                                  )
                                : tr('投屏期间请保持应用运行：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。'),
                            textAlign: TextAlign.center,
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
