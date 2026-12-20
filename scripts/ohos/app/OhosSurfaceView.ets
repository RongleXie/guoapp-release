import { Any, MethodChannel, PlatformViewFactory, StandardMessageCodec } from '@ohos/flutter_ohos';
import hilog from '@ohos.hilog';
import PlatformView, { Params } from '@ohos/flutter_ohos/src/main/ets/plugin/platform/PlatformView';
import common from '@ohos.app.ability.common';

@Component
struct OhosSurfaceComponent {
  private controller: XComponentController = new XComponentController();
  viewId: number = -1;
  onSurfaceId: (viewId: number, surfaceId: string) => void = () => {};

  build() {
    XComponent({
      id: `guoapp_surface_${this.viewId}`,
      type: XComponentType.SURFACE,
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
    this.channel?.invokeMethod('surfaceDisposed', { viewId: this.viewId });
  }
}

export class OhosSurfaceViewFactory extends PlatformViewFactory {
  private readonly channel?: MethodChannel;

  constructor(channel?: MethodChannel) {
    super(StandardMessageCodec.INSTANCE);
    this.channel = channel;
  }

  create(context: common.Context, viewId: number, args: Any): PlatformView {
    hilog.error(0x0000, 'GUOAPP_SURFACE', 'factory create viewId=' + viewId);
    return new OhosSurfaceView(context, viewId, args, this.channel);
  }
}
