import 'dart:async';

import 'package:media_kit/media_kit.dart';

/// Move the existing MPV output to PiP without reopening the stream.
class OhosVideoSurface {
  NativePlayer? _player;
  String? _texture;
  String? _output;
  String? _bound;
  Future<void> _pending = Future.value();

  Future<void> switchTo(NativePlayer? player, String? surface) {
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
        if ((int.tryParse(texture) ?? 0) <= 0 ||
            output.isEmpty ||
            output == 'null') {
          throw StateError('Video output is not ready');
        }
        _player = player;
        _texture = texture;
        _output = output;
      }
      try {
        await _bind(player, surface, _output!);
        _bound = surface;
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
