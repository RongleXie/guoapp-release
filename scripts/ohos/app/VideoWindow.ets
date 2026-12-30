import { common } from '@kit.AbilityKit';
import { PiPWindow } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterEngine, MethodCall, MethodChannel, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

// The single Stage UIAbility owns one surface. The engine can attach first.
export class VideoWindow implements MethodCallHandler {
  private static readonly validSurfaceId: RegExp = new RegExp('^[1-9][0-9]*$');
  private static surface?: XComponentController;
  private static current?: VideoWindow;
  private static nextWindowSequence: number = 0;
  private channel: MethodChannel;
  private context: common.UIAbilityContext;
  private controller?: PiPWindow.PiPController;
  private windowSequence: number = 0;
  private exitRevision: number = 0;
  private stopRevision: number = 0;
  private traceEnabled: boolean = false;
  private active: boolean = false;
  private inBackground: boolean = false;
  private returned: boolean = false;
  private restoreRequested: boolean = false;
  private starting: boolean = false;
  private nativeStarting: boolean = false;
  private cancelledStart: boolean = false;
  private autoStartEnabled: boolean = false;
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
    VideoWindow.current?.channel.invokeMethod('refresh', null);
  }

  static detach(surface: XComponentController): void {
    if (VideoWindow.surface !== surface) return;
    VideoWindow.surface = undefined;
    const current = VideoWindow.current;
    if (current && (current.active || current.starting || current.autoStartEnabled)) {
      current.channel.invokeMethod('pictureInPictureDiagnostic', 'OHOS PiP surface temporarily detached');
    } else {
      current?.release();
    }
    current?.channel.invokeMethod('refresh', null);
  }

  private static surfaceId(): string {
    // XComponent may be attached before its backing Surface is readable.
    try {
      const id = VideoWindow.surface?.getXComponentSurfaceId() ?? '';
      return VideoWindow.validSurfaceId.test(id) ? id : '';
    } catch (_) {
      return '';
    }
  }

  // Either event may come first. Neither an advisory by itself nor an
  // ordinary return to the app is sufficient to take the live PiP surface.
  private returning(): boolean {
    return this.active && this.returned && this.restoreRequested;
  }

  background(): void {
    const cancelled = this.returning();
    this.inBackground = true;
    this.returned = false;
    this.restoreRequested = false;
    if (cancelled) this.channel.invokeMethod('refresh', null);
  }

  foreground(): void {
    if (!this.inBackground) return;
    this.inBackground = false;
    this.returned = this.active;
    if (this.returning()) this.channel.invokeMethod('refresh', null);
  }

  private owns(controller: PiPWindow.PiPController): boolean {
    return VideoWindow.current === this && controller === this.controller;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const stopping = call.method === 'stopPictureInPicture' ||
      (call.method === 'updatePictureInPicture' && !call.args);
    // Invalidate earlier starts at enqueue time. Native exit advisories only
    // affect the current controller, not a new start queued after this stop.
    if (stopping) {
      this.exitRevision++;
      this.stopRevision++;
    }
    const stopRevision = this.stopRevision;
    this.pending = this.pending.then(async () => {
      try {
        if (stopping) {
          await this.release();
          result.success(null);
        } else {
          await this.handle(call, result, stopRevision);
        }
      } catch (error) {
        result.error('pip', 'Picture in picture unavailable', (error as Error).message);
      }
    });
  }

  private async handle(call: MethodCall, result: MethodResult, stopRevision: number): Promise<void> {
    const surface = VideoWindow.surface;
    const supported = VideoWindow.current === this && surface !== undefined && PiPWindow.isPiPEnabled();
    const status = new Map<string, Object>();
    status.set('supported', supported);
    status.set('active', this.active);
    if (call.method === 'pictureInPictureStatus') {
      const id = VideoWindow.surfaceId();
      status.set('starting', this.starting);
      status.set('nativeStarting', this.nativeStarting);
      status.set('windowSequence', this.windowSequence);
      status.set('returning', this.returning());
      status.set('surfaceDetached', id.length === 0);
      if ((this.active || this.nativeStarting) && id.length > 0) status.set('surface', id);
      result.success(status);
      return;
    }
    if (stopRevision !== this.stopRevision || (call.method === 'enterPictureInPicture' && this.returning())) {
      result.error('pip', 'PiP request cancelled', null);
      return;
    }
    this.traceEnabled = call.argument('traceEnabled') === true;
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
      if (surface !== VideoWindow.surface || VideoWindow.current !== this || stopRevision !== this.stopRevision) {
        await created.stopPiP().catch(() => {});
        result.error('pip', 'PiP surface detached', null);
        return;
      }
      this.controller = created;
      this.windowSequence = ++VideoWindow.nextWindowSequence;
      this.listen(created);
    }
    const controller = this.controller;
    controller.updateContentSize(width, height);
    if (call.method === 'enterPictureInPicture') {
      const backgroundRequested = await this.start(controller);
      if (!this.owns(controller)) {
        result.error('pip', 'PiP surface detached', null);
        return;
      }
      status.set('requested', true);
      status.set('backgroundRequested', backgroundRequested);
      result.success(status);
    } else if (call.method === 'updatePictureInPicture') {
      this.playing = call.argument('playing') === true;
      this.autoStartEnabled = call.argument('autoEnter') === true;
      controller.setAutoStartEnabled(this.autoStartEnabled);
      controller.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_PREVIOUS, call.argument('hasPrevious') === true);
      controller.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_NEXT, call.argument('hasNext') === true);
      result.success(null);
    } else {
      result.notImplemented();
    }
  }

  private trace(state?: PiPWindow.PiPState): void {
    if (!this.traceEnabled) return;
    try {
      if (state === undefined) {
        hilog.info(0, 'GuoPiP', '[GuoPiP] native window=%{public}d manual', this.windowSequence);
      } else {
        hilog.info(0, 'GuoPiP', '[GuoPiP] native window=%{public}d state=%{public}d', this.windowSequence, state);
      }
    } catch (_) {
      // A diagnostic failure must not interrupt native state delivery.
    }
  }

  private async start(controller: PiPWindow.PiPController): Promise<boolean> {
    if (this.nativeStarting || this.active) return false;
    if (this.cancelledStart) throw new Error('PiP start is closing');
    // A restore/close may precede resolution of startPiP, while the controller
    // is still ours. Only cancel this request's background move and retry.
    const revision = this.exitRevision;
    this.starting = true;
    this.autoStartEnabled = false;
    this.trace();
    try {
      controller.setAutoStartEnabled(false);
      controller.updatePiPControlStatus(
        PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE,
      );
      await controller.startPiP();
      if (!this.owns(controller) || revision !== this.exitRevision) return false;
      this.context.moveAbilityToBackground().catch((error: Error) => {
        console.warn('PiP background transition unavailable', error);
      });
      return true;
    } catch (error) {
      if (!this.owns(controller) || revision !== this.exitRevision) return false;
      console.warn('PiP immediate start unavailable, retrying after background request', error);
      try {
        this.autoStartEnabled = true;
        controller.setAutoStartEnabled(true);
        try {
          await this.context.moveAbilityToBackground();
        } finally {
          if (this.owns(controller)) {
            this.autoStartEnabled = false;
            controller.setAutoStartEnabled(false);
          }
        }
        // Backgrounding may have already triggered ABOUT_TO_START. A second
        // startPiP during that interval is rejected by the system.
        if (this.owns(controller) && revision === this.exitRevision && !this.active && !this.nativeStarting) {
          await controller.startPiP();
        }
        return true;
      } catch (fallbackError) {
        if (!this.owns(controller) || revision !== this.exitRevision) return true;
        await this.release();
        throw new Error((fallbackError as Error).message ?? 'PiP fallback start failed');
      }
    }
  }

  private listen(controller: PiPWindow.PiPController): void {
    controller.on('stateChange', (state: PiPWindow.PiPState) => {
      if (!this.owns(controller)) return;
      this.trace(state);
      if (state === PiPWindow.PiPState.ABOUT_TO_START) {
        // System auto-entry does not call enterPictureInPicture first.
        this.returned = false;
        this.restoreRequested = false;
        this.nativeStarting = true;
        this.cancelledStart = false;
        this.starting = true;
        const pending = new Map<string, Object>();
        pending.set('windowSequence', this.windowSequence);
        const surface = VideoWindow.surfaceId();
        if (surface.length > 0) pending.set('surface', surface);
        this.channel.invokeMethod('pictureInPicturePending', pending);
      } else if (state === PiPWindow.PiPState.STARTED) {
        if (this.cancelledStart) {
          this.release();
          return;
        }
        this.nativeStarting = false;
        this.starting = false;
        this.changed(true, VideoWindow.surfaceId());
      } else if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE || state === PiPWindow.PiPState.ABOUT_TO_STOP) {
        // Keep ownership and playback intent until STOPPED or ERROR.
        this.exitRevision++;
        if (!this.active && this.nativeStarting) {
          this.cancelledStart = true;
          this.nativeStarting = false;
          this.starting = false;
          const pending = new Map<string, Object>();
          pending.set('windowSequence', this.windowSequence);
          pending.set('cancelled', true);
          this.channel.invokeMethod('pictureInPicturePending', pending);
        }
        if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE && this.active && !this.restoreRequested) {
          this.restoreRequested = true;
          if (this.returning()) this.channel.invokeMethod('refresh', null);
        }
      } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
        this.starting = false;
        this.changed(false, '');
        this.release(state === PiPWindow.PiPState.STOPPED);
      }
    });
    controller.on('controlEvent', (event: PiPWindow.ControlEventParam) => {
      if (!this.owns(controller)) return;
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
    if (active && surface.length === 0) {
      this.channel.invokeMethod('refresh', null);
      return;
    }
    const data = new Map<string, Object>();
    data.set('windowSequence', this.windowSequence);
    data.set('active', active);
    data.set('surface', surface);
    this.channel.invokeMethod('pictureInPictureChanged', data);
  }

  private async release(alreadyStopped: boolean = false): Promise<void> {
    // Capture this window's state before stopPiP yields to a new controller.
    const notify = this.active || this.starting;
    this.active = false;
    this.returned = false;
    this.restoreRequested = false;
    this.starting = false;
    this.nativeStarting = false;
    this.cancelledStart = false;
    this.autoStartEnabled = false;
    this.traceEnabled = false;
    const controller = this.controller;
    this.controller = undefined;
    if (!controller) return;
    try {
      controller.off('stateChange');
      controller.off('controlEvent');
      controller.setAutoStartEnabled(false);
    } catch (_) {
      console.warn('PiP window already closed');
    }
    if (alreadyStopped) return;
    try {
      await controller.stopPiP();
    } catch (_) {
      // STOPPED and ERROR can arrive after the system has closed the window.
    }
    if (notify && VideoWindow.current === this && !this.controller) this.changed(false, '');
  }

  dispose(): void {
    if (VideoWindow.current === this) VideoWindow.current = undefined;
    this.release();
    this.channel.setMethodCallHandler(null);
  }
}
