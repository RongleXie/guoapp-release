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
  private pending: Promise<void> = Promise.resolve();
  private autoStartTimer?: number;

  constructor(context: common.UIAbilityContext, engine: FlutterEngine) {
    this.context = context;
    this.channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'guoapp/ohos/pip');
    this.channel.setMethodCallHandler(this);
    VideoWindow.current = this;
  }

  static attach(surface: XComponentController): void {
    if (VideoWindow.surface && VideoWindow.surface !== surface) VideoWindow.current?.release();
    VideoWindow.surface = surface;
    VideoWindow.current?.channel.invokeMethod('refresh', null);
  }

  static detach(surface: XComponentController): void {
    if (VideoWindow.surface !== surface) return;
    VideoWindow.surface = undefined;
    VideoWindow.current?.release();
    VideoWindow.current?.channel.invokeMethod('refresh', null);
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
      this.listen(created, surface);
    }
    const controller = this.controller;
    controller.updateContentSize(width, height);
    if (call.method === 'enterPictureInPicture') {
      // Prefer the mobile path: the UIAbility leaves foreground and the
      // system starts PiP automatically. Keep explicit start as fallback for
      // devices or settings that reject background transitions.
      let backgroundRequested = false;
      try {
        controller.setAutoStartEnabled(true);
        await this.context.moveAbilityToBackground();
        backgroundRequested = true;
        this.autoStartTimer = setTimeout(() => {
          this.autoStartTimer = undefined;
          if (controller !== this.controller || this.active) return;
          // Settings can disable automatic PiP without rejecting the
          // background transition. Recover with the explicit path.
          controller.setAutoStartEnabled(false);
          controller.startPiP().catch((error: Error) => {
            console.warn('PiP auto start did not produce a window', error);
          });
        }, 1500);
      } catch (error) {
        if (this.autoStartTimer !== undefined) {
          clearTimeout(this.autoStartTimer);
          this.autoStartTimer = undefined;
        }
        controller.setAutoStartEnabled(false);
        console.warn('PiP auto background start unavailable, using manual start', error);
        await controller.startPiP();
      }
      if (controller !== this.controller) {
        await controller.stopPiP().catch(() => {});
        result.error('pip', 'PiP surface detached', null);
        return;
      }
      status.set('requested', true);
      status.set('backgroundRequested', backgroundRequested);
      result.success(status);
    } else if (call.method === 'updatePictureInPicture') {
      controller.setAutoStartEnabled(call.argument('autoEnter') === true);
      controller.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        call.argument('playing') === true ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_PREVIOUS, call.argument('hasPrevious') === true);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_NEXT, call.argument('hasNext') === true);
      result.success(null);
    } else {
      result.notImplemented();
    }
  }

  private listen(controller: PiPWindow.PiPController, surface: XComponentController): void {
    controller.on('stateChange', (state: PiPWindow.PiPState) => {
      if (controller !== this.controller) return;
      if (state === PiPWindow.PiPState.ABOUT_TO_START) {
        if (this.autoStartTimer !== undefined) {
          clearTimeout(this.autoStartTimer);
          this.autoStartTimer = undefined;
        }
        this.channel.invokeMethod('pictureInPicturePending', null);
      } else if (state === PiPWindow.PiPState.STARTED) {
        this.changed(true, surface.getXComponentSurfaceId());
      } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
        this.changed(false, '');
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
    const data = new Map<string, Object>();
    data.set('active', active);
    data.set('surface', surface);
    this.channel.invokeMethod('pictureInPictureChanged', data);
  }

  private async release(): Promise<void> {
    if (this.autoStartTimer !== undefined) {
      clearTimeout(this.autoStartTimer);
      this.autoStartTimer = undefined;
    }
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
