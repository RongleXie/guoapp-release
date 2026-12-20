import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../v3/v3_tokens.dart';
import '../widgets/contained_slider.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';
import '../widgets/tv_focus_sections.dart';

/// 正在播放页：封面、同步歌词、进度与播放控制。返回不停止播放（后台继续）。
class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key, required this.store, required this.music});

  final LocalStore store;
  final MusicStore music;

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  final _lyricScroll = ScrollController();
  // 首焦/停止后落点（296 P1）：此前播放页零初始焦点，点
  // 停止后整页换空态、无可聚焦控件，方向键全死。
  final _playFocus = FocusNode(debugLabel: 'music-player-play');
  final _emptyFocus = FocusNode(debugLabel: 'music-player-empty');
  final _nodes = <String, FocusNode>{};

  FocusNode _node(String id) =>
      _nodes.putIfAbsent(id, () => FocusNode(debugLabel: 'music-player-$id'));
  var _hadSong = false;

  bool get _remote {
    final form = AppScope.formFactorOf(context);
    // PC 全套照 TV：方向键段表同样生效（键盘模式）。
    return AppScope.tvLayoutOf(context) || form == FormFactor.pad;
  }
  int _lastLyricIndex = -1;
  double? _seeking;

  MusicPlayer get _player => MusicPlayer.instance;

  @override
  void dispose() {
    _lyricScroll.dispose();
    _playFocus.dispose();
    _emptyFocus.dispose();
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  String _clock(Duration value) {
    final minutes = value.inMinutes;
    final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _followLyric(int index) {
    if (index < 0 || index == _lastLyricIndex) return;
    _lastLyricIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_lyricScroll.hasClients) return;
      final target = (index * 36.0 - 72).clamp(
        0.0,
        _lyricScroll.position.maxScrollExtent,
      );
      unawaited(
        _lyricScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (!_remote) return KeyEventResult.ignored;
      // 显式分区：头行（收藏/队列）→ 进度滑杆（左右调
      // 进度、上下逃逸）→ 控制行（模式/上一首/播放/下一
      // 首/停止）；左边缘交外层。
      return tvSectionPageKey(context, event, leftEdgeIgnored: true);
    },
    child: Scaffold(
    backgroundColor: V3.bgPrimary,
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([_player, widget.music]),
        builder: (context, _) {
          final song = _player.current;
          if (song == null) {
            // 停止后空态落点：焦点停空态文字，方向/返回
            // 都有出口，不掉 scope 全死。只在有歌→无歌
            // 跃迁且焦点悬空时还焦，进页无歌靠 autofocus。
            if (_hadSong) {
              _hadSong = false;
              if (_remote) refocusIfLost(_emptyFocus);
            }
            return Column(
              children: [
                PageHeader(title: tr('正在播放')),
                Expanded(
                  child: Center(
                    child: FocusRing(
                      radius: 12,
                      scale: 1,
                      child: Focus(
                        focusNode: _emptyFocus,
                        autofocus: _remote,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                            tr('还没有在播放的歌曲'),
                            style: const TextStyle(color: V3.textTertiary),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          }
          _hadSong = true;
          final lyricIndex = _player.lyricIndex;
          _followLyric(lyricIndex);
          final duration = _player.duration;
          final position = _seeking != null
              ? Duration(
                  milliseconds: (_seeking! * duration.inMilliseconds).round(),
                )
              : _player.position;
          final favorite = widget.music.isFavorite(song);
          return Column(
            children: [
              PageHeader(
                title: tr('正在播放'),
                actions: [
                  IconButton(
                    focusNode: _node('favorite'),
                    icon: Icon(
                      favorite ? Icons.favorite : Icons.favorite_border,
                      color: favorite ? V3.accentSolid : V3.textSecondary,
                    ),
                    onPressed: () => widget.music.toggleFavorite(song),
                  ),
                  IconButton(
                    focusNode: _node('queue'),
                    icon: const Icon(
                      Icons.queue_music,
                      color: V3.textSecondary,
                    ),
                    onPressed: () => _showQueue(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: song.img.isEmpty
                    ? Container(
                        width: 220,
                        height: 220,
                        color: V3.bgCard,
                        child: const Icon(
                          Icons.music_note,
                          size: 72,
                          color: V3.textTertiary,
                        ),
                      )
                    : Image.network(
                        song.img,
                        width: 220,
                        height: 220,
                        fit: BoxFit.cover,
                        cacheWidth: 660,
                        errorBuilder: (_, _, _) => Container(
                          width: 220,
                          height: 220,
                          color: V3.bgCard,
                          child: const Icon(
                            Icons.music_note,
                            size: 72,
                            color: V3.textTertiary,
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    Text(
                      song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        song.singer,
                        if (song.albumName.isNotEmpty) song.albumName,
                        song.platformName,
                        if (_player.qualityUsed.isNotEmpty) _player.qualityUsed,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: V3.textTertiary,
                        fontSize: 13,
                      ),
                    ),
                    if (_player.error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _player.error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(child: _lyrics(lyricIndex)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: V3.accentSolid,
                        thumbColor: V3.accentSolid,
                        inactiveTrackColor: V3.bgTertiary,
                      ),
                      // 裸 Slider 上下键原生调进度，遥控焦点困在
                      // 进度条上到不了收藏/队列/播放控制（283
                      // 自审 P0 同类）。套 ContainedSlider 与其
                      // 他播放进度条同款：上下移焦、左右调进度，
                      // FocusRing 让遥控焦点可见。
                      child: FocusRing(
                        radius: 12,
                        scale: 1,
                        child: ContainedSlider(
                          slider: Slider(
                            value: duration.inMilliseconds <= 0
                                ? 0
                                : (position.inMilliseconds /
                                          duration.inMilliseconds)
                                      .clamp(0.0, 1.0),
                            // 时长未就绪拦拖动保焦，不禁用正聚焦滑杆。
                            onChanged: duration.inMilliseconds <= 0
                                ? (_) {}
                                : (value) => setState(() => _seeking = value),
                            onChangeEnd: (value) {
                              setState(() => _seeking = null);
                              unawaited(
                                _player.seek(
                                  Duration(
                                    milliseconds:
                                        (value * duration.inMilliseconds)
                                            .round(),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _clock(position),
                          style: const TextStyle(
                            color: V3.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          _clock(duration),
                          style: const TextStyle(
                            color: V3.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          focusNode: _node('mode'),
                          icon: Icon(switch (_player.mode) {
                            MusicPlayMode.sequence => Icons.repeat,
                            MusicPlayMode.shuffle => Icons.shuffle,
                            MusicPlayMode.repeatOne => Icons.repeat_one,
                          }, color: V3.textSecondary),
                          tooltip: switch (_player.mode) {
                            MusicPlayMode.sequence => tr('顺序播放'),
                            MusicPlayMode.shuffle => tr('随机播放'),
                            MusicPlayMode.repeatOne => tr('单曲循环'),
                          },
                          onPressed: _player.cycleMode,
                        ),
                        IconButton(
                          focusNode: _node('previous'),
                          iconSize: 40,
                          icon: const Icon(
                            Icons.skip_previous,
                            color: V3.textPrimary,
                          ),
                          onPressed: () => unawaited(_player.previous()),
                        ),
                        IconButton(
                          focusNode: _playFocus,
                          autofocus: _remote,
                          iconSize: 64,
                          icon: _player.loading
                              ? const SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                  ),
                                )
                              : Icon(
                                  _player.playing
                                      ? Icons.pause_circle_filled
                                      : Icons.play_circle_filled,
                                  color: V3.accentSolid,
                                ),
                          // loading 期拦动作保焦，不禁用正聚焦钮。
                          onPressed: _player.loading
                              ? () {}
                              : () => unawaited(_player.toggle()),
                        ),
                        IconButton(
                          focusNode: _node('next'),
                          iconSize: 40,
                          icon: const Icon(
                            Icons.skip_next,
                            color: V3.textPrimary,
                          ),
                          onPressed: () => unawaited(_player.next()),
                        ),
                        IconButton(
                          focusNode: _node('stop'),
                          icon: const Icon(
                            Icons.stop_circle_outlined,
                            color: V3.textSecondary,
                          ),
                          tooltip: tr('停止'),
                          onPressed: () => unawaited(_player.stop()),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
    ),
  );

  Widget _lyrics(int activeIndex) {
    final lines = _player.lyrics;
    if (lines.isEmpty) {
      return Center(
        child: Text(
          _player.lyricText.isEmpty ? tr('暂无歌词') : _player.lyricText,
          textAlign: TextAlign.center,
          style: const TextStyle(color: V3.textTertiary, height: 1.6),
        ),
      );
    }
    return ListView.builder(
      controller: _lyricScroll,
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      itemCount: lines.length,
      itemBuilder: (context, index) {
        final active = index == activeIndex;
        return SizedBox(
          height: 36,
          child: Center(
            child: Text(
              lines[index].text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: active ? V3.textPrimary : V3.textTertiary,
                fontSize: active ? 16 : 14,
                fontWeight: active ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
        );
      },
    );
  }

  void _showQueue(BuildContext context) {
    // 队列底单落点（残留 P1 弹窗）：限高可滚、当前项预滚
    // + autofocus、方向键本单内逐格走。
    final form = AppScope.formFactorOf(context);
    final remote =
        AppScope.tvLayoutOf(context) || form == FormFactor.pad;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: V3.bgCard,
      builder: (context) => _QueueSheet(player: _player, remote: remote),
    );
  }
}

/// 播放队列底单（296 P1）：此前 ListenableBuilder 听整个
/// player，进度每秒 tick 就重建列表且新建 ScrollController
/// （initialScrollOffset 回当前曲），浏览中滚动被重置、
/// 正聚焦行被拆焦点掉 scope。现控制器只建一次，tick 只
/// 在队列/当前下标真变化时重建，行带稳定 key。
class _QueueSheet extends StatefulWidget {
  const _QueueSheet({required this.player, required this.remote});

  final MusicPlayer player;
  final bool remote;

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  late final _scroll = ScrollController(
    initialScrollOffset: widget.player.index.clamp(0, 1 << 30) * 64.0,
  );
  late var _queue = widget.player.queue;
  late var _index = widget.player.index;
  final _emptyFocus = FocusNode(debugLabel: 'music-queue-empty');

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_onPlayerChanged);
  }

  void _onPlayerChanged() {
    // 进度 tick 不重建：队列引用与当前下标都没变就跳过，
    // 滚动位置与正聚焦行原样保留。
    if (identical(widget.player.queue, _queue) &&
        widget.player.index == _index) {
      return;
    }
    if (mounted) {
      setState(() {
        _queue = widget.player.queue;
        _index = widget.player.index;
      });
      // 队列被清空正聚焦行被拆：落底单空态不悬空；底单是
      // 模态，下层播放页空态 autofocus 也会抢，下一帧把
      // 焦点拉回底单内。
      if (_queue.isEmpty && widget.remote) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // 再延一帧：下层空态 autofocus 在本帧末才落焦，
          // 同帧请求会被它盖掉。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _emptyFocus.context?.mounted == true) {
              _emptyFocus.requestFocus();
            }
          });
        });
      }
    }
  }

  @override
  void dispose() {
    widget.player.removeListener(_onPlayerChanged);
    _scroll.dispose();
    _emptyFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.7,
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => widget.remote
            ? remotePageKey(context, event)
            : KeyEventResult.ignored,
        child: _queue.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: FocusRing(
                  radius: 12,
                  scale: 1,
                  child: Focus(
                    focusNode: _emptyFocus,
                    autofocus: widget.remote,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        tr('队列里还没有歌曲'),
                        style: const TextStyle(color: V3.textTertiary),
                      ),
                    ),
                  ),
                ),
              )
            : ListView.builder(
                controller: _scroll,
                itemExtent: 64,
                itemCount: _queue.length,
                itemBuilder: (context, index) {
            final song = _queue[index];
            final active = index == _index;
            return ListTile(
              key: ValueKey('queue-$index-${song.key}'),
              // 只遥控形态抢焦（302 F）：手机/PC 打开队列
              // 不该把焦点（键盘/读屏）拽到当前曲行。
              autofocus: widget.remote && active,
              leading: Icon(
                active ? Icons.equalizer : Icons.music_note,
                color: active ? V3.accentSolid : V3.textTertiary,
              ),
              title: Text(
                song.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? V3.accentSolid : V3.textPrimary,
                ),
              ),
              subtitle: Text(
                song.singer,
                style: const TextStyle(color: V3.textTertiary, fontSize: 12),
              ),
              onTap: () {
                Navigator.pop(context);
                unawaited(widget.player.playQueue(_queue, index));
              },
            );
          },
        ),
      ),
    ),
  );
}
