import 'dart:async' show unawaited;

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Bridge to the native OHOS `XComponent` used by the MPV direct surface
/// prototype.
class OhosSurfaceView extends StatefulWidget {
  const OhosSurfaceView({required this.onSurface, super.key});

  final ValueChanged<String> onSurface;

  @override
  State<OhosSurfaceView> createState() => _OhosSurfaceViewState();
}

class _OhosSurfaceViewState extends State<OhosSurfaceView> {
  static const _channel = MethodChannel('duanju/ohos/surface');

  int? _viewId;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_handle);
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _handle(MethodCall call) async {
    if (call.method != 'surfaceReady') return;
    final args = Map<String, Object?>.from(call.arguments as Map);
    if ((args['viewId'] as num?)?.toInt() != _viewId) return;
    final surfaceId = args['surfaceId'];
    if (surfaceId is String && surfaceId.isNotEmpty) {
      widget.onSurface(surfaceId);
    }
  }


  Future<void> _requestSurface(int viewId) async {
    for (var attempt = 0; attempt < 50; attempt++) {
      try {
        final surfaceId = await _channel.invokeMethod<String>(
          'getSurface',
          <String, Object>{'viewId': viewId},
        );
        print('GUOAPP_SURFACE: getSurface attempt=$attempt id=$surfaceId');
        if (surfaceId != null && surfaceId.isNotEmpty) {
          widget.onSurface(surfaceId);
          return;
        }
      } catch (error) {
        print('GUOAPP_SURFACE: getSurface failed attempt=$attempt error=$error');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeFocus(
        child: OhosView(
          viewType: 'duanju/ohos_surface_view',
          creationParams: const <String, Object>{},
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            print('GUOAPP_SURFACE: platform view created id=$id');
            _viewId = id;
            unawaited(_requestSurface(id));
          },
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        ),
      ),
    );
  }
}
