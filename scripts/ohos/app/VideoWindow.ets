import { common } from '@kit.AbilityKit';
import { PiPWindow } from '@kit.ArkUI';
import { FlutterEngine, MethodCall, MethodChannel, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

// The single Stage UIAbility owns one surface. The engine can attach first.
export class VideoWindow implements MethodCallHandler {
  private static surface?: XComponentController;
  private static current?: VideoWindow;
  private channel: MethodChannel;
  private context: common.UIAbilityContext;
  private controller?: PiPWindow.PiPController;
  private active: boolean = false;
  private starting: boolean = false;
  private surfaceDetached: boolean = false;
  private playing: boolean = true;
  private pending: Promise<void> = Promise.resolve();

  constructor(context: common.UIAbilityContext, engine: FlutterEngine) {
    this.context = context;
    this.channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'guoapp/ohos/pip');
    this.channel.setMethodCallHandler(this);
    VideoWindow.current = this;
  }

  static attach(surface: XComponentController): void {
    VideoWindow.surface = surface;
    if (VideoWindow.current) VideoWindow.current.surfaceDetached = false;
    VideoWindow.current?.channel.invokeMethod('refresh', null);
  }

  static detach(surface: XComponentController): void {
    if (VideoWindow.surface !== surface) return;
    VideoWindow.surface = undefined;
    const current = VideoWindow.current;
    if (current && (current.active || current.starting)) {
      current.surfaceDetached = true;
      current.channel.invokeMethod('pictureInPictureDiagnostic', 'OHOS PiP surface temporarily detached');
    } else {
      current?.release();
    }
    current?.channel.invokeMethod('refresh', null);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.pending = this.pending.then(async () => {
      try {
        await this.handle(call, result);
      } catch (error) {
        result.error('pip', 'Picture in picture unavailable', (error as Error).message);
      }
    });
  }

  private async handle(call: MethodCall, result: MethodResult): Promise<void> {
    const surface = VideoWindow.surface;
    const supported = VideoWindow.current === this && surface !== undefined && PiPWindow.isPiPEnabled();
    const status = new Map<string, Object>();
    status.set('supported', supported);
    status.set('active', this.active);
    if (this.active && surface !== undefined) {
      status.set('surface', surface.getXComponentSurfaceId());
    } else if (this.active && this.surfaceDetached) {
      status.set('surfaceDetached', true);
    }
    if (call.method === 'pictureInPictureStatus') {
      result.success(status);
      return;
    }
    if (call.method === 'stopPictureInPicture' || (call.method === 'updatePictureInPicture' && !call.args)) {
      await this.release();
      result.success(null);
      return;
    }
    if (!supported || !surface) {
      result.error('pip', 'PiP surface not available', null);
      return;
    }
    const width = call.argument('width') as number;
    const height = call.argument('height') as number;
    if (!this.controller) {
      const created = await PiPWindow.create({
        context: this.context, componentController: surface,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
        contentWidth: width, contentHeight: height,
        controlGroups: [PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT]
      });
      if (surface !== VideoWindow.surface || VideoWindow.current !== this) {
        await created.stopPiP().catch(() => {});
        result.error('pip', 'PiP surface detached', null);
        return;
      }
      this.controller = created;
      this.listen(created);
    }
    const controller = this.controller;
    controller.updateContentSize(width, height);
    if (call.method === 'enterPictureInPicture') {
      // Start PiP immediately so the system window does not wait for the
      // background transition. Moving the UIAbility out of the foreground is
      // best effort and happens after the native PiP request.
      this.starting = true;
      try {
        controller.setAutoStartEnabled(false);
        controller.updatePiPControlStatus(
          PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
          this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE,
        );
        await controller.startPiP();
        this.context.moveAbilityToBackground().catch((error: Error) => {
          console.warn('PiP background transition unavailable', error);
        });
      } catch (error) {
        console.warn('PiP immediate start unavailable, retrying after background request', error);
        try {
          controller.setAutoStartEnabled(true);
          await this.context.moveAbilityToBackground();
          controller.setAutoStartEnabled(false);
          await controller.startPiP();
        } catch (fallbackError) {
          this.starting = false;
          await this.release();
          throw new Error((fallbackError as Error).message ?? 'PiP fallback start failed');
        }
      }
      if (controller !== this.controller) {
        await controller.stopPiP().catch(() => {});
        result.error('pip', 'PiP surface detached', null);
        return;
      }
      status.set('requested', true);
      status.set('backgroundRequested', true);
      result.success(status);
    } else if (call.method === 'updatePictureInPicture') {
      this.playing = call.argument('playing') === true;
      controller.setAutoStartEnabled(call.argument('autoEnter') === true);
      controller.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_PREVIOUS, call.argument('hasPrevious') === true);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_NEXT, call.argument('hasNext') === true);
      result.success(null);
    } else {
      result.notImplemented();
    }
  }

  private listen(controller: PiPWindow.PiPController): void {
    controller.on('stateChange', (state: PiPWindow.PiPState) => {
      if (controller !== this.controller) return;
      if (state === PiPWindow.PiPState.ABOUT_TO_START) {
        this.channel.invokeMethod('pictureInPicturePending', null);
      } else if (state === PiPWindow.PiPState.STARTED) {
        this.starting = false;
        this.changed(true, VideoWindow.surface?.getXComponentSurfaceId() ?? '');
      } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
        this.starting = false;
        this.surfaceDetached = false;
        this.changed(false, '');
        this.release();
      }
    });
    controller.on('controlEvent', (event: PiPWindow.ControlEventParam) => {
      if (controller !== this.controller) return;
      let action = '';
      if (event.controlType === PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE) {
        action = event.status === PiPWindow.PiPControlStatus.PLAY ? 'play' : 'pause';
      } else if (event.controlType === PiPWindow.PiPControlType.VIDEO_NEXT) {
        action = 'next';
      } else if (event.controlType === PiPWindow.PiPControlType.VIDEO_PREVIOUS) {
        action = 'previous';
      }
      const args = new Map<string, string>();
      args.set('action', action);
      if (action) this.channel.invokeMethod('pictureInPictureAction', args);
    });
  }

  private changed(active: boolean, surface: string): void {
    this.active = active;
    if (active && surface.length === 0) return;
    const data = new Map<string, Object>();
    data.set('active', active);
    data.set('surface', surface);
    this.channel.invokeMethod('pictureInPictureChanged', data);
  }

  private async release(): Promise<void> {
    this.starting = false;
    this.surfaceDetached = false;
    const controller = this.controller;
    this.controller = undefined;
    if (!controller) return;
    try {
      controller.setAutoStartEnabled(false);
      controller.off('stateChange');
      controller.off('controlEvent');
    } catch (_) {
      console.warn('PiP window already closed');
    }
    await controller.stopPiP().catch(() => {});
    if (this.active) this.changed(false, '');
  }

  dispose(): void {
    if (VideoWindow.current === this) VideoWindow.current = undefined;
    this.release();
    this.channel.setMethodCallHandler(null);
  }
}
