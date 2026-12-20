import { Any, MethodCall, MethodCallHandler, MethodChannel, MethodResult, PlatformViewFactory, StandardMessageCodec } from '@ohos/flutter_ohos';
import hilog from '@ohos.hilog';
import PlatformView, { Params } from '@ohos/flutter_ohos/src/main/ets/plugin/platform/PlatformView';
import common from '@ohos.app.ability.common';


class OhosSurfaceRegistry {
  private static readonly surfaceIds = new Map<number, string>();

  static set(viewId: number, surfaceId: string): void {
    if (viewId < 0 || !surfaceId) return;
    OhosSurfaceRegistry.surfaceIds.set(viewId, surfaceId);
  }

  static get(viewId: number): string | null {
    return OhosSurfaceRegistry.surfaceIds.get(viewId) ?? null;
  }

  static remove(viewId: number): void {
    OhosSurfaceRegistry.surfaceIds.delete(viewId);
  }
}

class OhosSurfaceHandler implements MethodCallHandler {
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'getSurface') {
      const viewId = call.argument('viewId') as number;
      const surfaceId = OhosSurfaceRegistry.get(viewId);
      hilog.error(0x0000, 'GUOAPP_SURFACE', 'getSurface viewId=' + viewId + ' surfaceId=' + surfaceId);
      result.success(surfaceId);
      return;
    }
    result.notImplemented();
  }
}
@Component
struct OhosSurfaceComponent {
  private controller: XComponentController = new XComponentController();
  viewId: number = -1;
  onSurfaceId: (viewId: number, surfaceId: string) => void = () => {};

  build() {
    XComponent({
      id: `guoapp_surface_${this.viewId}`,
      type: XComponentType.TEXTURE,
      controller: this.controller,
    })
      .onLoad(() => {
        const surfaceId = this.controller.getXComponentSurfaceId();
        hilog.error(0x0000, 'GUOAPP_SURFACE', 'xcomponent load viewId=' + this.viewId + ' surfaceId=' + surfaceId);
        this.onSurfaceId(this.viewId, surfaceId);
      })
      .onDestroy(() => {})
  }
}

@Builder
function ohosSurfaceBuilder(params: Params) {
  OhosSurfaceComponent({
    viewId: (params.platformView as OhosSurfaceView).getViewId(),
    onSurfaceId: (viewId: number, surfaceId: string) => (params.platformView as OhosSurfaceView).emitSurfaceId(surfaceId),
  })
}

export class OhosSurfaceView extends PlatformView {
  private readonly viewId: number;
  private readonly channel?: MethodChannel;

  constructor(context: common.Context, viewId: number, args: Any, channel?: MethodChannel) {
    super();
    this.viewId = viewId;
    this.channel = channel;
  }

  getViewId(): number {
    return this.viewId;
  }

  emitSurfaceId(surfaceId: string): void {
    hilog.error(0x0000, 'GUOAPP_SURFACE', 'emit surface viewId=' + this.viewId + ' surfaceId=' + surfaceId);
    OhosSurfaceRegistry.set(this.viewId, surfaceId);
    if (!surfaceId) return;
    this.channel?.invokeMethod('surfaceReady', {
      viewId: this.viewId,
      surfaceId: surfaceId,
    });
  }

  getView(): WrappedBuilder<[Params]> {
    return new WrappedBuilder(ohosSurfaceBuilder);
  }

  dispose(): void {
    OhosSurfaceRegistry.remove(this.viewId);
    this.channel?.invokeMethod('surfaceDisposed', { viewId: this.viewId });
  }
}

export class OhosSurfaceViewFactory extends PlatformViewFactory {
  private readonly channel?: MethodChannel;

  constructor(channel?: MethodChannel) {
    super(StandardMessageCodec.INSTANCE);
    this.channel = channel;
    this.channel?.setMethodCallHandler(new OhosSurfaceHandler());
  }

  create(context: common.Context, viewId: number, args: Any): PlatformView {
    hilog.error(0x0000, 'GUOAPP_SURFACE', 'factory create viewId=' + viewId);
    return new OhosSurfaceView(context, viewId, args, this.channel);
  }
}
