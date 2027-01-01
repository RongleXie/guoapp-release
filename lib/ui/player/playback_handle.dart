import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import '../../android_exo_player.dart';
import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../crash_reporter.dart';
import '../../current_playback.dart';
import '../../ios_mpv_queue_player.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';

bool _mediaKitInitialized = false;

@visibleForTesting
void Function(String? libmpv)? debugMediaKitInitializer;

@visibleForTesting
void resetMediaKitInitialization() => _mediaKitInitialized = false;

String? _bundledLinuxLibmpv() {
  final libDir = path.join(path.dirname(Platform.resolvedExecutable), 'lib');
  for (final name in const ['libmpv.so', 'libmpv.so.2', 'libmpv.so.1']) {
    final candidate = path.join(libDir, name);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void ensureMediaKitInitialized() {
  if (_mediaKitInitialized) return;
  final libmpv = Platform.isLinux ? _bundledLinuxLibmpv() : null;
  final initialize = debugMediaKitInitializer;
  if (initialize != null) {
    initialize(libmpv);
  } else {
    MediaKit.ensureInitialized(libmpv: libmpv);
  }
  _mediaKitInitialized = true;
}

void _disposeFailedPlayer(Player player) {
  unawaited(
    Future<void>.sync(player.dispose).catchError((
      Object error,
      StackTrace stack,
    ) {
      CrashReporter.record(error, stack, source: 'playback-init-cleanup');
    }),
  );
}

Player _mpvPlayer() {
  ensureMediaKitInitialized();
  final configuration = PlayerConfiguration(
    bufferSize: (AppDevice.lowMemory ? 16 : 32) * 1024 * 1024,
    logLevel: Platform.isIOS && !kReleaseMode
        ? MPVLogLevel.v
        : MPVLogLevel.error,
  );
  return Player(
    configuration: configuration,
    platformPlayer: Platform.isIOS
        ? IOSMpvQueuePlayer(configuration: configuration)
        : null,
  );
}

Player _exoPlayer({required bool software, required bool lowMemory}) {
  final configuration = const PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
    ),
  );
}

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    bool television = false,
    bool preview = false,
  }) {
    final preferences = store.playbackPreferences;
    final decoder = preferences.televisionDecoder;
    final useExoPlayer =
        Platform.isAndroid &&
        preferences.androidEngine == AndroidPlayerEngine.exoplayer;
    Player? main;
    Player? standby;
    try {
      if (useExoPlayer) {
        main = _exoPlayer(
          software: decoder == TelevisionDecoder.software,
          lowMemory: television || AppDevice.lowMemory,
        );
      } else {
        main = _mpv(decoder);
        standby = preopen && !AppDevice.lowMemory && !Platform.isIOS
            ? _mpv(decoder)
            : null;
      }
      session = PlaybackSession(
        repository: repository,
        store: store,
        detail: detail,
        player: main,
        standby: standby,
        nativeFallback: useExoPlayer ? () => _mpv(decoder) : null,
        index: index,
        position: position,
        autoplay: autoplay,
        preview: preview,
      );
    } catch (_) {
      if (main != null) _disposeFailedPlayer(main);
      if (standby != null) _disposeFailedPlayer(standby);
      _videos.clear();
      rethrow;
    }
    // 预开（autoplay=false）与刷一刷预览句柄不抢占
    // CurrentPlayback：停靠会话仍是外部指令的目标。
    // 预开句柄等用户真正点播 start() 时再注册。
    session.onEngaged = () => CurrentPlayback.register(session);
    if (autoplay && !preview) CurrentPlayback.register(session);
  }

  PlaybackHandle.forSession(this.session);

  @visibleForTesting
  static Player Function()? debugCreatePlayer;

  @visibleForTesting
  static VideoController Function(
    Player player, {
    required VideoControllerConfiguration configuration,
  })?
  debugCreateVideoController;

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController? video(Player player) => _videos[player];

  Player _mpv(TelevisionDecoder decoder) {
    final player = (debugCreatePlayer ?? _mpvPlayer)();
    final configuration =
        Platform.isAndroid && decoder == TelevisionDecoder.hardwareDirect
        ? const VideoControllerConfiguration(
            vo: 'mediacodec_embed',
            hwdec: 'mediacodec',
          )
        : VideoControllerConfiguration(
            enableHardwareAcceleration:
                !Platform.isIOS ||
                decoder == TelevisionDecoder.optimized ||
                decoder == TelevisionDecoder.hardwareDirect,
          );
    try {
      _videos[player] = (debugCreateVideoController ?? VideoController.new)(
        player,
        configuration: configuration,
      );
    } catch (_) {
      _disposeFailedPlayer(player);
      rethrow;
    }
    return player;
  }

  void dispose() {
    CurrentPlayback.unregister(session);
    session.dispose();
  }
}
