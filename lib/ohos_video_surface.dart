import 'dart:async';

import 'package:media_kit/media_kit.dart';

/// Move the existing MPV output to PiP without reopening the stream.
class OhosVideoSurface {
  OhosVideoSurface({this.onTrace});

  final void Function(String)? onTrace;
  NativePlayer? _player;
  String? _texture;
  String? _output;
  String? _bound;
  _SurfaceRequest? _queued;
  bool _running = false;
  int _revision = 0;

  Future<void> switchTo(NativePlayer? player, String? surface) {
    final request = _SurfaceRequest(++_revision, player, surface);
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
      var failed = false;
      try {
        await _apply(request);
        request.complete();
      } catch (error, stackTrace) {
        failed = true;
        request.completeError(error, stackTrace);
      }
      request.trace(onTrace, failed, request.revision != _revision);
    }
    _running = false;
  }

  Future<void> _apply(_SurfaceRequest request) async {
    final player = request.player;
    final surface = request.surface;
    if (request.revision != _revision) return;
    if (surface == null || !identical(player, _player)) {
      await _restore(request);
    }
    if (surface == null || request.revision != _revision) return;
    if (player == null ||
        player.disposed ||
        (int.tryParse(surface) ?? 0) <= 0) {
      await _restore(request);
      throw StateError('Invalid PiP surface');
    }
    // Only deduplicate here, after any in-flight bind has updated _bound.
    if (_bound == surface && identical(player, _player)) return;
    if (_player == null) {
      // If STOPPED supersedes the snapshot, no property has changed. Saving
      // this stale pair would force a full vo teardown just to restore it.
      request.begin('originalWid');
      final texture = await player.getProperty('wid');
      if (request.revision != _revision) return;
      request.begin('originalVo');
      final output = await player.getProperty('vo');
      if (request.revision != _revision) return;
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
      await _bind(request, player, surface, _output!);
      _bound = surface;
    } catch (_) {
      await _restore(request);
      rethrow;
    }
  }

  Future<void> _restore(_SurfaceRequest request) async {
    final player = _player;
    if (player == null) return;
    _bound = null;
    // Preserve the original texture if a live player rejects restoration.
    // A later STOPPED event can retry without treating the PiP surface as home.
    if (!player.disposed) {
      await _bind(request, player, _texture!, _output!);
    }
    _player = null;
    _texture = null;
    _output = null;
  }

  Future<void> _bind(
    _SurfaceRequest request,
    NativePlayer player,
    String surface,
    String output,
  ) async {
    try {
      request.begin('disable');
      await player.setProperty('vo', 'null');
      request.begin('writeWid');
      await player.setProperty('wid', surface);
    } finally {
      request.begin('enable');
      if (!player.disposed) await player.setProperty('vo', output);
    }
    // NativePlayer.setProperty discards mpv_set_property_string's return code.
    request.begin('readWid');
    if (await player.getProperty('wid') != surface) {
      throw StateError('MPV rejected video output');
    }
    request.begin('readVo');
    if (await player.getProperty('vo') != output) {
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
  final _times = StringBuffer();
  final _watch = Stopwatch()..start();
  String _step = 'queue';

  void begin(String step) {
    _times.write(' $_step=${_watch.elapsedMicroseconds}');
    _watch.reset();
    _step = step;
  }

  // Property readback verifies routing only. It does not signal a frame.
  void trace(void Function(String)? log, bool failed, bool superseded) {
    if (log == null) return;
    final result = failed
        ? 'failed'
        : superseded
        ? 'superseded'
        : 'ok';
    begin('done');
    try {
      log(
        '[GuoPiP] mpv request=$revision '
        '${surface == null ? 'restore' : 'bind'} $result us$_times',
      );
    } catch (_) {
      // A logging failure must not strand the next queued restore.
    }
  }

  Future<void> get future => _completion.future;

  void complete() {
    if (!_completion.isCompleted) _completion.complete();
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (!_completion.isCompleted) _completion.completeError(error, stackTrace);
  }
}
