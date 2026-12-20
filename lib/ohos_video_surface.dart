import 'dart:async';

import 'package:media_kit/media_kit.dart';

/// Move the existing MPV output to PiP without reopening the stream.
class OhosVideoSurface {
  OhosVideoSurface({this.direct = false});

  /// Whether this instance owns a direct ArkTS XComponent binding and has no
  /// media-kit TextureRegistry controller to restore.
  final bool direct;

  NativePlayer? _player;
  String? _texture;
  String? _output;
  String? _bound;
  Future<void> _pending = Future.value();

  Future<void> switchTo(NativePlayer? player, String? surface) {
    print('GUOAPP_SURFACE: switchTo begin surface=$surface');
    final operation = _pending.then((_) async {
      if (surface == null || !identical(player, _player)) {
        await _restore();
      }
      if (surface == null) return;
      if (player == null ||
          player.disposed ||
          (int.tryParse(surface) ?? 0) <= 0) {
        await _restore();
        throw StateError('Invalid PiP surface');
      }
      if (_bound == surface) return;
      if (_player == null) {
        final texture = await player.getProperty('wid');
        final output = await player.getProperty('vo');
        final hasTexture = (int.tryParse(texture) ?? 0) > 0 &&
            output.isNotEmpty &&
            output != 'null';
        if (!direct && !hasTexture) {
          throw StateError('Video output is not ready');
        }
        print('GUOAPP_SURFACE: saved texture=$texture output=$output');
        _player = player;
        _texture = direct && !hasTexture ? '0' : texture;
        _output = direct && !hasTexture ? 'gpu-next' : output;
      }
      try {
        print('GUOAPP_SURFACE: bind surface=$surface output=${_output!}');
        await _bind(player, surface, _output!);
        _bound = surface;
        print('GUOAPP_SURFACE: bind success wid=${await player.getProperty('wid')} vo=${await player.getProperty('vo')}');
      } catch (_) {
        await _restore();
        rethrow;
      }
    });
    _pending = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _restore() async {
    final player = _player;
    if (player == null) return;
    print('GUOAPP_SURFACE: restore');
    _bound = null;
    // Preserve the original texture if a live player rejects restoration.
    // A later STOPPED event can retry without treating the PiP surface as home.
    if (!player.disposed) {
      await _bind(player, _texture!, _output!);
    }
    _player = null;
    _texture = null;
    _output = null;
  }

  Future<void> _bind(NativePlayer player, String surface, String output) async {
    try {
      await player.setProperty('vo', 'null');
      await player.setProperty('wid', surface);
      if (_texture == '0') {
        await player.setProperty('hwdec', 'auto');
        await player.setProperty('vid', 'auto');
        await player.setProperty('force-window', 'yes');
      }
    } finally {
      if (!player.disposed) await player.setProperty('vo', output);
    }
    // NativePlayer.setProperty discards mpv_set_property_string's return code.
    if (await player.getProperty('wid') != surface ||
        await player.getProperty('vo') != output) {
      throw StateError('MPV rejected video output');
    }
  }
}
