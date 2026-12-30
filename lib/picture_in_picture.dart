import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'app_language.dart';
import 'ohos_video_surface.dart';
import 'window_on_top.dart';

typedef MiniWindowFrame = ({double left, double top, double extent});

typedef IOSPictureInPicturePlayback = ({
  Player player,
  int generation,
  bool acceptingFrames,
  bool opened,
  bool failed,
  bool playing,
  bool autoEnter,
  bool continues,
  Duration position,
  Duration duration,
  double rate,
});

/// 桌面主窗最小尺寸（315）：原 960×640 小窗缩不下去，
/// 与全屏观感接近；降到 720×480 让小窗真小，栅格随宽
/// 减列重排（pcTvGridColumns），不挤压。
const desktopMinimumSize = Size(720, 480);
const _miniExtent = 480.0;
const _miniTrayHintKey = 'miniTrayHintShown';

double _clampRatio(double aspectRatio) =>
    aspectRatio.isFinite && aspectRatio > 0
    ? aspectRatio.clamp(1 / 2.39, 2.39)
    : 16 / 9;

Map<String, int> _ratio(double aspectRatio) {
  final ratio = _clampRatio(aspectRatio);
  return ratio >= 1
      ? {'width': (1000 * ratio).round(), 'height': 1000}
      : {'width': 1000, 'height': (1000 / ratio).round()};
}

Size _miniSize(double ratio, double extent) =>
    ratio >= 1 ? Size(extent, extent / ratio) : Size(extent * ratio, extent);

class PictureInPicture extends ChangeNotifier {
  PictureInPicture._({bool? ohos})
    : _ohos = ohos ?? Platform.operatingSystem == 'ohos' {
    if (!_system) return;
    _channel.setMethodCallHandler(_handle);
    _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
    unawaited(_status());
  }

  @visibleForTesting
  PictureInPicture.forHarmonyOSTest() : this._(ohos: true);

  static final instance = PictureInPicture._();
  static const _iosChannel = MethodChannel('duanju/ios_pip');
  static const _ohosChannel = MethodChannel('guoapp/ohos/pip');
  late final _surface = OhosVideoSurface(onTrace: traceOhos);
  void Function(String)? _ohosTrace;
  NativePlayer? _nativePlayer;
  String? _surfaceId;
  NativePlayer? _surfacePlayer;
  Future<void>? _surfaceFuture;
  bool _surfaceReady = false;
  bool _nativeStarted = false;
  int _windowSequence = 0;
  int _closedWindowSequence = 0;
  int _surfaceRevision = 0;
  int _statusRevision = 0;
  bool _restoring = false;
  bool _restoreFailed = false;
  Completer<void>? _ohosEntry;
  AppLifecycleListener? _lifecycle;
  final bool _ohos;

  bool get _ios => !_ohos && defaultTargetPlatform == TargetPlatform.iOS;
  bool get _system =>
      _ohos || _ios || defaultTargetPlatform == TargetPlatform.android;
  MethodChannel get _channel => _ohos
      ? _ohosChannel
      : _ios
      ? _iosChannel
      : AppDevice.channel;

  void Function(String action)? onAction;
  Future<Duration?> Function(int generation, Duration offset)? onSeek;
  void Function(String message)? onDiagnostic;
  bool _supported = false;
  bool _iosPossible = false;
  bool _active = false;
  bool _pending = false;
  bool _leaving = false;
  bool _window = false;
  bool _windowPassthrough = false;
  // Home/桌面切换会先分发 hidden/paused，再到原生 PiP 的
  // ABOUT_TO_START。自动入口在这段窗口内必须保持 PlaybackSession
  // 前台，否则播放页会先 pause，并把 autoEnter 写回 false。
  // 该保护不计入 shown，因此原生确认前不会提前显示黑色占位。
  bool _autoEntryProtection = false;
  Timer? _autoEntryProtectionTimer;
  bool _autoEnter = false;
  double? _windowRatio;
  Timer? _timer;
  Timer? _ohosPendingTimer;
  Map<String, Object>? _sent;
  IOSPictureInPicturePlayback? _iosSent;
  DateTime? _iosSentAt;
  int _iosUpdate = 0;
  ({Rect bounds, bool maximized, bool fullScreen})? _macRestore;

  bool get available => _ohos
      ? _supported && _nativePlayer != null
      : switch (defaultTargetPlatform) {
          TargetPlatform.android => _supported,
          TargetPlatform.iOS => _supported && (_iosPossible || _active),
          TargetPlatform.windows ||
          TargetPlatform.macOS ||
          TargetPlatform.linux => true,
          _ => false,
        };

  bool get shown => _active || _pending || _window || _restoreFailed;
  bool get leaving => _leaving;
  bool get window => _window;
  bool get windowPassthrough => _windowPassthrough;

  bool get active => _active || _ios && _pending;
  bool get systemWindowActive => _active;

  bool get isHarmonyOS => _ohos;
  bool get restoreFailed => _restoreFailed;

  // Timing probes must never fail a bind, restore, or framework callback.
  void traceOhos(String message) {
    try {
      _ohosTrace?.call(message);
    } catch (_) {
      // The system logger can be unavailable during window transitions.
    }
  }

  @visibleForTesting
  void handleLifecycleForTesting(AppLifecycleState state) =>
      _lifecycleChanged(state);

  // A manual request can background the ability before ABOUT_TO_START.
  // Protect playback intent here, but don't hide the page until confirmed.
  bool get keepsPlaybackVisible => _ohos
      ? _ohosEntry != null ||
            _pending ||
            _active ||
            _leaving ||
            _autoEntryProtection
      : active;

  /// The Flutter PiP video view is only used by platforms whose system PiP
  /// consumes the Flutter video surface. HarmonyOS owns the video through the
  /// ArkUI XComponent Surface instead.
  bool shouldRenderFlutterPipOverlay({required bool shown, bool? harmonyOS}) =>
      shown && !(harmonyOS ?? _ohos);

  Future<void> _status() async {
    final revision = ++_statusRevision;
    try {
      final query = _channel.invokeMapMethod<String, dynamic>(
        'pictureInPictureStatus',
      );
      final status = _ohos
          ? await query.timeout(const Duration(seconds: 2))
          : await query;
      if (_ohos && revision != _statusRevision) return;
      _supported = status?['supported'] == true;
      _iosPossible = status?['possible'] == true;
      if (_ohos && _nativePlayer != null) {
        if ((status?['active'] == true || status?['nativeStarting'] == true) &&
            !_acceptOhosWindow(status?['windowSequence'])) {
          return;
        }
        if (status?['active'] == true) {
          // The ability has come back AND the system requested expansion.
          // Restore during the animation. STOPPED still owns native cleanup.
          if (status?['returning'] == true) {
            if (!_restoring &&
                !_restoreFailed &&
                (_surfaceId != null || _pending)) {
              traceOhos('[GuoPiP] dart foreground restore');
              await _switchSurface(null);
            }
            return;
          }
          await _ohosStarted(status?['surface']);
          return;
        }
        if (status?['starting'] == true) {
          // Manual start sets starting before startPiP has been accepted.
          if (status?['nativeStarting'] == true) {
            await _ohosPending(status);
          } else if (_ohosEntry == null) {
            _setPending();
          }
          return;
        }
        // Older hosts omit starting. Do not infer a rejected request from
        // active=false alone while the system is still starting the window.
        final stopped =
            _pending &&
            !_restoring &&
            _ohosEntry == null &&
            status?['starting'] == false;
        if (status?['active'] == false &&
            ((_nativeStarted && _surfaceId != null) || stopped)) {
          _sent = null;
          await _switchSurface(null);
          return;
        }
      }
      // 回前台对账：系统展开画中画后若状态回调丢失，
      // 以原生真实状态为准退出小窗视图，别停在无控件画面。
      if (!_ohos && !_ios && _active && status?['active'] == false) {
        _setActive(false);
        return;
      }
    } catch (_) {
      if (_ohos && revision != _statusRevision) return;
      if (!_active && _ohosPendingTimer == null) _supported = false;
    }
    notifyListeners();
  }

  bool _acceptOhosWindow(Object? sequence, {bool terminal = false}) {
    // Old hosts have no sequence. Native ownership and revision guards still
    // protect that protocol; new hosts can additionally reject late windows.
    if (sequence is! int || sequence <= 0) return true;
    if (sequence < _windowSequence || sequence <= _closedWindowSequence) {
      return false;
    }
    if (sequence > _windowSequence) {
      _windowSequence = sequence;
      _active = false;
      _nativeStarted = false;
      _surfaceReady = false;
      _surfaceFuture = null;
      ++_surfaceRevision;
    }
    if (terminal) _closedWindowSequence = sequence;
    return true;
  }

  Future<void> _ohosPending(Object? arguments) async {
    final values = arguments is Map ? arguments : null;
    final cancelled = values?['cancelled'] == true;
    final window = values?['windowSequence'];
    if (!_acceptOhosWindow(window, terminal: cancelled)) {
      return;
    }
    traceOhos(
      '[GuoPiP] dart window=${window is int ? window : '-'} pending cancelled=$cancelled',
    );
    if (cancelled) {
      _nativeStarted = false;
      _autoEnter = false;
      _sent = null;
      await _switchSurface(null);
      return;
    }
    // STARTED may beat a repeated pending callback across a platform refresh.
    if (_nativeStarted) return;
    _setPending();
    final surface = values?['surface'];
    if (surface is String && (int.tryParse(surface) ?? 0) > 0) {
      await _switchSurface(surface);
    }
  }

  Future<void> _ohosStarted(Object? surface) async {
    if (_nativePlayer == null) return;
    _nativeStarted = true;
    if (surface is! String || (int.tryParse(surface) ?? 0) <= 0) {
      // The XComponent may be temporarily detached during STARTED.
      _setPending();
      return;
    }
    if (surface != _surfaceId || !_surfaceReady) {
      await _switchSurface(surface);
    } else {
      _setActive(true);
    }
  }

  void _stopOhosWindow() {
    _sent = null;
    _autoEnter = false;
    _nativeStarted = false;
    _closedWindowSequence = _windowSequence;
    unawaited(
      _ohosChannel
          .invokeMethod<void>('stopPictureInPicture')
          .catchError(
            (Object error) => onDiagnostic?.call('OHOS PiP stop: $error'),
          ),
    );
  }

  Future<void> _switchSurface(String? id) {
    final player = _nativePlayer;
    if (id != null &&
        id == _surfaceId &&
        identical(player, _surfacePlayer) &&
        _surfaceFuture != null) {
      return _surfaceFuture!;
    }
    final completion = Completer<void>();
    _surfacePlayer = player;
    _surfaceFuture = completion.future;
    unawaited(
      _applySurface(player, id).then(
        (_) => completion.complete(),
        onError: (Object error, StackTrace stack) =>
            completion.completeError(error, stack),
      ),
    );
    return completion.future;
  }

  Future<void> _applySurface(NativePlayer? player, String? id) async {
    final revision = ++_surfaceRevision;
    final elapsed = Stopwatch()..start();
    // A prepared output is not a system STARTED confirmation. Keep the
    // bounded startup watch until both signals have arrived.
    if (id == null) {
      _nativeStarted = false;
      _endOhosWatch();
    }
    _surfaceId = id;
    _surfaceReady = false;
    _restoring = id == null;
    _restoreFailed = false;
    if (id != null && !_active && !_pending) {
      _pending = true;
      notifyListeners();
    }
    // OhosVideoSurface retains the original wid/vo on failure. Retry only
    // restoration. A newer STARTED or clear invalidates this whole sequence.
    for (final ms in const [0, 150, 300]) {
      if (ms != 0) {
        await Future<void>.delayed(Duration(milliseconds: ms));
      }
      if (revision != _surfaceRevision) return;
      try {
        await _surface.switchTo(player, id).timeout(const Duration(seconds: 5));
        if (revision == _surfaceRevision) {
          _surfaceReady = id != null;
          if (id == null || _nativeStarted) {
            _setActive(id != null);
          } else {
            notifyListeners();
          }
          traceOhos(
            '[GuoPiP] dart revision=$revision '
            '${id == null ? 'restored' : 'bound'} elapsedMs=${elapsed.elapsedMilliseconds}',
          );
        }
        return;
      } catch (error) {
        if (revision != _surfaceRevision) return;
        onDiagnostic?.call(
          'OHOS PiP ${id == null ? 'restore' : 'bind'}: $error',
        );
        if (id != null) {
          _stopOhosWindow();
          return _switchSurface(null);
        }
        // A timed-out write is still queued in MPV. Don't stack retries
        // behind it. Let the user retry or leave the playback page.
        if (error is TimeoutException) break;
      }
    }
    _restoring = false;
    _active = false;
    _pending = false;
    _leaving = false;
    _restoreFailed = true;
    notifyListeners();
  }

  Future<void> retryRestore() async {
    if (!_restoreFailed) return;
    _pending = true;
    await _switchSurface(null);
  }

  Future<Object?> _handle(MethodCall call) async {
    final arguments = call.arguments;
    switch (call.method) {
      case 'refresh':
        _sent = null;
        await _status();
      case 'pictureInPictureDiagnostic':
        if (arguments is String) onDiagnostic?.call(arguments);
      case 'pictureInPictureChanged':
        final active = arguments is Map && arguments['active'] == true;
        if (_ohos) {
          final window = arguments is Map ? arguments['windowSequence'] : null;
          if (!_acceptOhosWindow(window, terminal: !active)) return null;
          traceOhos(
            '[GuoPiP] dart window=${window is int ? window : '-'} changed active=$active',
          );
          ++_statusRevision;
          if (active) {
            await _ohosStarted(arguments['surface']);
          } else if (_nativePlayer != null) {
            _nativeStarted = false;
            // STOPPED/ERROR releases the native controller even if it arrives
            // before ABOUT_TO_START or after the protection has expired.
            final wasArmed = _autoEnter;
            _autoEnter = false;
            _sent = null;
            // Early restore may still be reading back the original output.
            // Its completion will notify listeners to configure a new host.
            if (_restoring || _restoreFailed) return null;
            if (shown || _ohosEntry != null) {
              await _switchSurface(null);
            } else if (_autoEntryProtection) {
              _endAutoEntryProtection();
            } else if (wasArmed) {
              notifyListeners();
            }
          }
        } else {
          _setActive(active);
        }
      case 'pictureInPicturePending':
        if (_ohos && _nativePlayer == null) return null;
        if (_ohos) {
          await _ohosPending(arguments);
        } else if (_ios) {
          _setPending();
        } else {
          _pending = true;
          notifyListeners();
        }
      case 'pictureInPicturePossible':
        final possible = arguments == true;
        if (_iosPossible == possible) return null;
        _iosPossible = possible;
        notifyListeners();
      case 'pictureInPictureAction':
        if (arguments case {'action': final String action}) {
          onAction?.call(action);
        }
      case 'pictureInPictureSeek':
        if (arguments case {
          'generation': final int generation,
          'offset': final int offset,
        } when _ios) {
          final position = await onSeek?.call(
            generation,
            Duration(microseconds: offset),
          );
          return position?.inMicroseconds;
        }
    }
    return null;
  }

  void handleDesktopCall(MethodCall call) {
    switch (call.method) {
      case 'miniPassthroughChanged':
        final enabled = call.arguments == true;
        if (_windowPassthrough == enabled) return;
        _windowPassthrough = enabled;
        notifyListeners();
      case 'miniWindowExitRequested':
        if (_window) onAction?.call('exitMini');
    }
  }

  void _setPending() {
    if (_ohos) {
      if (_pending && _ohosPendingTimer != null) return;
      // Mark the transition before ending the pre-native protection. The
      // protection callback notifies listeners, and those listeners must see
      // shown=true so the playback session cannot pause between ABOUT_TO_START
      // and the pending state update.
      _pending = true;
      _endAutoEntryProtection();
      ++_statusRevision;
      ++_surfaceRevision;
      _leaving = false;
      _restoring = false;
      _restoreFailed = false;
      _watchOhosEntry();
    }
    _pending = true;
    _timer?.cancel();
    if (!_ohos) {
      _timer = Timer(const Duration(seconds: 2), () {
        if (!_pending) return;
        _pending = false;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _watchOhosEntry() {
    if (_ohosPendingTimer != null) return;
    var reading = false;
    _ohosPendingTimer = Timer.periodic(const Duration(seconds: 2), (
      timer,
    ) async {
      if (reading) return;
      reading = true;
      final query = _status();
      final revision = _statusRevision;
      await query;
      reading = false;
      if (!timer.isActive || timer.tick < 8 || revision != _statusRevision) {
        return;
      }
      onDiagnostic?.call('OHOS PiP: start timed out');
      _stopOhosWindow();
      await _switchSurface(null);
    });
  }

  void _endOhosWatch() {
    ++_statusRevision;
    _ohosEntry?.complete();
    _ohosEntry = null;
    _ohosPendingTimer?.cancel();
    _ohosPendingTimer = null;
  }

  void _endAutoEntryProtection() {
    if (!_autoEntryProtection && _autoEntryProtectionTimer == null) return;
    _autoEntryProtection = false;
    _autoEntryProtectionTimer?.cancel();
    _autoEntryProtectionTimer = null;
    notifyListeners();
  }

  void _protectAutomaticEntry() {
    if (!_ohos || !_autoEnter || _nativePlayer == null || shown) return;
    if (_autoEntryProtection) return;
    // Invalidate a capability/status query that started before Home. Its
    // inactive result must not cancel this protection before the native
    // ABOUT_TO_START callback arrives.
    ++_statusRevision;
    _autoEntryProtection = true;
    _autoEntryProtectionTimer = Timer(const Duration(seconds: 4), () {
      _autoEntryProtectionTimer = null;
      if (_autoEntryProtection && !_pending && !_active) {
        _autoEntryProtection = false;
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void _setActive(bool active) {
    _timer?.cancel();
    if (_ohos) {
      _endOhosWatch();
      _endAutoEntryProtection();
    }
    _restoring = false;
    _leaving = _active && !active;
    _active = active;
    _pending = false;
    if (_leaving) {
      _timer = Timer(const Duration(milliseconds: 700), () {
        _leaving = false;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _lifecycleChanged(AppLifecycleState state) {
    if (_ios || state == AppLifecycleState.inactive) return;
    if (_ohos) {
      if (state == AppLifecycleState.resumed) {
        _endAutoEntryProtection();
        unawaited(_status());
      } else if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused) {
        _protectAutomaticEntry();
      }
      return;
    }
    if (state == AppLifecycleState.resumed && _active) {
      // 已回前台却还记着小窗：向原生对账，展开后恢复播放页控件。
      unawaited(_status());
      return;
    }
    if (!_pending) return;
    _pending = false;
    notifyListeners();
  }

  void update({
    Player? player,
    required double aspectRatio,
    required bool playing,
    required bool hasPrevious,
    required bool hasNext,
    required bool autoEnter,
    void Function(String)? onOhosTrace,
  }) {
    if (_ohos) {
      _ohosTrace = onOhosTrace;
      if (!autoEnter) {
        _autoEnter = false;
        _endAutoEntryProtection();
      }
      final native = player?.platform;
      if (native is! NativePlayer || native.disposed) {
        clear();
        return;
      }
      if (_nativePlayer != native) {
        _nativePlayer = native;
        if (_surfaceId != null) unawaited(_switchSurface(_surfaceId));
      }
    }
    if (!_system || _ios || !_supported) return;
    final next = <String, Object>{
      ..._ratio(aspectRatio),
      'playing': playing,
      'hasPrevious': hasPrevious,
      'hasNext': hasNext,
      'autoEnter': autoEnter,
      if (_ohos) 'traceEnabled': _ohosTrace != null,
    };
    if (mapEquals(next, _sent)) return;
    // Only a dispatched update can arm automatic entry. A temporary detach
    // may report unsupported while the existing controller is still armed.
    if (_ohos) _autoEnter = autoEnter;
    _sent = next;
    unawaited(
      _channel.invokeMethod<void>('updatePictureInPicture', next).catchError((
        Object _,
      ) {
        if (!_ohos || !identical(_sent, next)) return;
        _autoEnter = false;
        // Keep the failed payload during synchronous listener updates so
        // they cannot immediately retry it or lose a newer configuration.
        _endAutoEntryProtection();
        if (identical(_sent, next)) _sent = null;
      }),
    );
  }

  bool _shouldCoalesceIOSUpdate(
    IOSPictureInPicturePlayback previous,
    IOSPictureInPicturePlayback next,
    DateTime now,
  ) {
    if (previous == next) return true;
    if (!identical(previous.player, next.player) ||
        previous.generation != next.generation ||
        previous.acceptingFrames != next.acceptingFrames ||
        previous.opened != next.opened ||
        previous.failed != next.failed ||
        previous.playing != next.playing ||
        previous.autoEnter != next.autoEnter ||
        previous.continues != next.continues ||
        previous.duration != next.duration ||
        previous.rate != next.rate ||
        next.rate <= 0) {
      return false;
    }
    final sentAt = _iosSentAt;
    if (sentAt == null) return false;
    final elapsed = now.difference(sentAt);
    if (elapsed >= const Duration(seconds: 1)) return false;
    if (next.position < previous.position) return false;
    final expectedMicros =
        previous.position.inMicroseconds +
        (elapsed.inMicroseconds * next.rate).round();
    return (next.position.inMicroseconds - expectedMicros).abs() < 200000;
  }

  void updateIOS(IOSPictureInPicturePlayback? playback) {
    if (!_ios || !_supported) return;
    if (playback == null) {
      clear();
      return;
    }
    final now = DateTime.now();
    if (_iosSent case final previous?
        when _shouldCoalesceIOSUpdate(previous, playback, now)) {
      return;
    }
    _iosSent = playback;
    _iosSentAt = now;
    unawaited(_sendIOSPlayback(playback, ++_iosUpdate));
  }

  Future<void> _sendIOSPlayback(
    IOSPictureInPicturePlayback playback,
    int revision,
  ) async {
    try {
      final handle = await playback.player.handle;
      if (_iosUpdate != revision) return;
      await _iosChannel.invokeMethod<void>('updatePictureInPicture', {
        'handle': handle,
        'generation': playback.generation,
        'acceptingFrames': playback.acceptingFrames,
        'opened': playback.opened,
        'failed': playback.failed,
        'playing': playback.playing,
        'autoEnter': playback.autoEnter,
        'continues': playback.continues,
        'position': playback.position.inMicroseconds,
        'duration': playback.duration.inMicroseconds,
        'rate': playback.rate,
      });
    } catch (_) {}
  }

  void clear() {
    _ohosTrace = null;
    if (_ohos &&
        _nativePlayer == null &&
        _sent == null &&
        _surfaceId == null &&
        _ohosEntry == null &&
        !_pending &&
        !_restoreFailed &&
        _ohosPendingTimer == null) {
      return;
    }
    _timer?.cancel();
    _pending = false;
    if (_ohos) {
      _endAutoEntryProtection();
      ++_surfaceRevision;
      _endOhosWatch();
      _active = false;
      _leaving = false;
      _restoring = false;
      _restoreFailed = false;
      _nativePlayer = null;
      _surfacePlayer = null;
      _surfaceFuture = null;
      _surfaceReady = false;
      _nativeStarted = false;
      _closedWindowSequence = _windowSequence;
      _autoEnter = false;
      _sent = null;
      _surfaceId = null;
      unawaited(
        _surface.switchTo(null, null).catchError((Object error) {
          onDiagnostic?.call('OHOS PiP clear: $error');
        }),
      );
    } else if (_ios) {
      if (_iosSent == null) return;
      _iosSent = null;
      _iosSentAt = null;
      _iosUpdate++;
    } else {
      if (_sent == null) return;
      _sent = null;
    }
    unawaited(
      _channel
          .invokeMethod<void>('updatePictureInPicture')
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    ++_statusRevision;
    _lifecycle?.dispose();
    if (_system) _channel.setMethodCallHandler(null);
    clear();
    super.dispose();
  }

  Future<void> enter(double aspectRatio, {MiniWindowFrame? frame}) async {
    if (_ios && _active) {
      await _iosChannel
          .invokeMethod<void>('stopPictureInPicture')
          .catchError((Object _) {});
      return;
    }
    if (shown || !available) return;
    if (_system) {
      return _enterSystem(aspectRatio);
    }
    final ratio = _clampRatio(aspectRatio);
    _window = true;
    _windowPassthrough = false;
    _windowRatio = ratio;
    notifyListeners();
    await WidgetsBinding.instance.endOfFrame;
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final preferences = await SharedPreferences.getInstance();
        final showHint = preferences.getBool(_miniTrayHintKey) != true;
        await AppDevice.channel.invokeMethod<void>('setMiniWindow', {
          'enabled': true,
          'aspect': ratio,
          'alwaysOnTop': miniWindowOnTop.value,
          'passthroughLabel': tr('鼠标穿透'),
          'exitLabel': tr('退出小窗'),
          if (showHint) ...{
            'trayHintTitle': tr('小窗播放'),
            'trayHintBody': tr('可在右下角任务栏托盘图标中开关鼠标穿透或退出小窗'),
          },
          if (frame != null) ...{
            'left': frame.left.round(),
            'top': frame.top.round(),
            'extent': frame.extent.round(),
          },
        });
        if (showHint) {
          await preferences.setBool(_miniTrayHintKey, true);
        }
      } else {
        await _enterMac(ratio, frame);
      }
    } catch (_) {
      _window = false;
      _windowPassthrough = false;
      notifyListeners();
    }
  }

  Future<void> _enterSystem(double aspectRatio) async {
    if (_ohos) {
      if (_ohosEntry != null) return;
      final entry = _ohosEntry = Completer<void>();
      ++_statusRevision;
      _watchOhosEntry();
      unawaited(_requestOhosEntry(aspectRatio, entry));
      return entry.future;
    }
    if (_ios) {
      _setPending();
    } else {
      _timer?.cancel();
      _pending = true;
      notifyListeners();
    }
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'enterPictureInPicture',
        _ratio(aspectRatio),
      );
      if (status?['active'] == true || status?['requested'] == true) {
        if (!_ios && _pending) _setPending();
        return;
      }
    } catch (_) {}
    _pending = false;
    notifyListeners();
  }

  Future<void> _requestOhosEntry(
    double aspectRatio,
    Completer<void> entry,
  ) async {
    try {
      final status = await _ohosChannel.invokeMapMethod<String, dynamic>(
        'enterPictureInPicture',
        {..._ratio(aspectRatio), 'traceEnabled': _ohosTrace != null},
      );
      if (_ohosEntry != entry) return;
      if (status?['active'] == true || status?['requested'] == true) {
        _ohosEntry = null;
        entry.complete();
        _setPending();
        return;
      }
    } catch (error) {
      if (_ohosEntry != entry) return;
      onDiagnostic?.call('OHOS PiP enter: $error');
    }
    _sent = null;
    if (_surfaceId != null) {
      _stopOhosWindow();
      await _switchSurface(null);
    } else {
      _setActive(false);
    }
  }

  Future<void> _enterMac(double ratio, MiniWindowFrame? frame) async {
    final fullScreen = await windowManager.isFullScreen();
    if (fullScreen) {
      await windowManager.setFullScreen(false);
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    final maximized = await windowManager.isMaximized();
    _macRestore = (
      bounds: await windowManager.getBounds(),
      maximized: maximized,
      fullScreen: fullScreen,
    );
    if (maximized) await windowManager.unmaximize();
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.setMinimumSize(const Size(120, 120));
    await windowManager.setAlwaysOnTop(true);
    await windowManager.setAspectRatio(ratio);
    final size = _miniSize(ratio, frame?.extent ?? _miniExtent);
    if (frame != null) {
      await windowManager.setBounds(
        Rect.fromLTWH(frame.left, frame.top, size.width, size.height),
      );
    } else {
      await windowManager.setSize(size);
      await windowManager.setAlignment(Alignment.bottomRight);
    }
  }

  void resize(double aspectRatio) {
    final ratio = _clampRatio(aspectRatio);
    if (!_window || ratio == _windowRatio) return;
    _windowRatio = ratio;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(
        AppDevice.channel
            .invokeMethod<void>('setMiniWindow', {
              'enabled': true,
              'aspect': ratio,
            })
            .catchError((Object _) {}),
      );
      return;
    }
    unawaited(() async {
      try {
        final size = await windowManager.getSize();
        await windowManager.setAspectRatio(ratio);
        await windowManager.setSize(
          _miniSize(ratio, math.max(size.width, size.height)),
        );
      } catch (_) {}
    }());
  }

  Future<MiniWindowFrame?> exit() async {
    if (!_window) return null;
    MiniWindowFrame? frame;
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final values = await AppDevice.channel.invokeMapMethod<String, dynamic>(
          'setMiniWindow',
          {'enabled': false},
        );
        if (values case {
          'left': final int left,
          'top': final int top,
          'extent': final int extent,
        }) {
          frame = (
            left: left.toDouble(),
            top: top.toDouble(),
            extent: extent.toDouble(),
          );
        }
      } else {
        frame = await _exitMac();
      }
    } catch (_) {}
    await applyWindowOnTop();
    await WidgetsBinding.instance.endOfFrame;
    _window = false;
    _windowPassthrough = false;
    _windowRatio = null;
    notifyListeners();
    return frame;
  }

  Future<MiniWindowFrame> _exitMac() async {
    final bounds = await windowManager.getBounds();
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setAspectRatio(0);
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.setMinimumSize(desktopMinimumSize);
    if (_macRestore case final restore?) {
      await windowManager.setBounds(restore.bounds);
      if (restore.maximized) await windowManager.maximize();
      if (restore.fullScreen) await windowManager.setFullScreen(true);
    }
    _macRestore = null;
    return (
      left: bounds.left,
      top: bounds.top,
      extent: math.max(bounds.width, bounds.height),
    );
  }
}
