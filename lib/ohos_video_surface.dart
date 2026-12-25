import 'dart:async';

import 'package:media_kit/media_kit.dart';

/// Move the existing MPV output to PiP without reopening the stream.
class OhosVideoSurface {
  NativePlayer? _player;
  String? _texture;
  String? _output;
  String? _bound;
  _SurfaceRequest? _queued;
  bool _running = false;
  int _revision = 0;

  Future<void> switchTo(NativePlayer? player, String? surface) {
    final request = _SurfaceRequest(++_revision, player, surface);
    if (surface != null && identical(player, _player) && _bound == surface) {
      request.complete();
      return request.future;
    }
    final previous = _queued;
    _queued = request;
    previous?.complete();
    if (!_running) {
      _running = true;
      scheduleMicrotask(() => unawaited(_drain()));
    }
    return request.future;
  }

  Future<void> _drain() async {
    while (true) {
      final request = _queued;
      if (request == null) break;
      _queued = null;
      if (request.revision != _revision) {
        request.complete();
        continue;
      }
      try {
        await _apply(request);
        request.complete();
      } catch (error, stackTrace) {
        request.completeError(error, stackTrace);
      }
    }
    _running = false;
  }

  Future<void> _apply(_SurfaceRequest request) async {
    final player = request.player;
    final surface = request.surface;
    if (request.revision != _revision) return;
    if (surface == null || !identical(player, _player)) {
      await _restore();
    }
    if (surface == null || request.revision != _revision) return;
    if (player == null ||
        player.disposed ||
        (int.tryParse(surface) ?? 0) <= 0) {
      await _restore();
      throw StateError('Invalid PiP surface');
    }
    if (_bound == surface && identical(player, _player)) return;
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
    if (request.revision != _revision) return;
    try {
      await _bind(player, surface, _output!);
      _bound = surface;
    } catch (_) {
      await _restore();
      rethrow;
    }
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

class _SurfaceRequest {
  _SurfaceRequest(this.revision, this.player, this.surface);

  final int revision;
  final NativePlayer? player;
  final String? surface;
  final _completion = Completer<void>();

  Future<void> get future => _completion.future;

  void complete() {
    if (!_completion.isCompleted) _completion.complete();
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (!_completion.isCompleted) _completion.completeError(error, stackTrace);
  }
}
