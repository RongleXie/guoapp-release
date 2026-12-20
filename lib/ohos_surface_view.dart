import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show debugPrint;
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

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeFocus(
        child: OhosView(
          viewType: 'duanju/ohos_surface_view',
          creationParams: const <String, Object>{},
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            debugPrint('GUOAPP_SURFACE: platform view created id=$id');
            _viewId = id;
          },
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        ),
      ),
    );
  }
}
