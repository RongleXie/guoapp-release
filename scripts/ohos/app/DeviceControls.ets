import { common } from '@kit.AbilityKit';
import window from '@ohos.window';
import settings from '@ohos.settings';
import { audio } from '@kit.AudioKit';
import { MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

export class DeviceControls implements MethodCallHandler {
  private readonly context: common.UIAbilityContext;
  private current?: window.Window;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private async mainWindow(): Promise<window.Window> {
    if (!this.current) this.current = await window.getLastWindow(this.context);
    return this.current;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'getBrightness': {
          const current = await this.mainWindow();
          result.success(await this.gestureBrightness(current));
          return;
        }
        case 'setBrightness': {
          const value = Number(call.argument('brightness'));
          if (!Number.isFinite(value)) {
            result.error('invalid_arg', 'Missing brightness value', null);
            return;
          }
          const current = await this.mainWindow();
          await current.setWindowBrightness(Math.min(Math.max(value, 0.01), 1));
          result.success(true);
          return;
        }
        case 'resetBrightness': {
          const current = await this.mainWindow();
          await current.setWindowBrightness(-1);
          result.success(true);
          return;
        }
        case 'volume':
          result.success(this.systemVolumeFraction());
          return;
        case 'setVolume': {
          const value = Number(call.argument('volume'));
          if (!Number.isFinite(value)) {
            result.error('invalid_arg', 'Missing volume value', null);
            return;
          }
          this.context.eventHub.emit(
            'EVENT_SET_SYSTEM_VOLUME',
            this.volumeLevelFor(Math.min(Math.max(value, 0), 1))
          );
          result.success(true);
          return;
        }
        default:
          result.notImplemented();
      }
    } catch (error) {
      result.error('device', 'HarmonyOS device control failed', (error as Error).message);
    }
  }

  private volumeManager(): audio.AudioVolumeManager {
    return audio.getAudioManager().getVolumeManager();
  }

  private systemVolumeFraction(): number {
    const manager = this.volumeManager();
    const usage = audio.StreamUsage.STREAM_USAGE_MOVIE;
    const min = manager.getMinVolumeByStream(usage);
    const max = manager.getMaxVolumeByStream(usage);
    if (max <= min) return 0;
    const current = manager.getVolumeByStream(usage);
    return Math.min(Math.max((current - min) / (max - min), 0), 1);
  }

  private volumeLevelFor(fraction: number): number {
    const manager = this.volumeManager();
    const usage = audio.StreamUsage.STREAM_USAGE_MOVIE;
    const min = manager.getMinVolumeByStream(usage);
    const max = manager.getMaxVolumeByStream(usage);
    if (max <= min) return min;
    return Math.round(min + fraction * (max - min));
  }

  private async gestureBrightness(current: window.Window): Promise<number> {
    const brightness = current.getWindowProperties().brightness;
    if (Number.isFinite(brightness) && brightness >= 0) return brightness;
    try {
      const raw = await settings.getValue(
        this.context,
        settings.display.SCREEN_BRIGHTNESS_STATUS
      );
      const systemValue = Number(raw);
      if (Number.isFinite(systemValue)) {
        return Math.min(Math.max(systemValue / 255, 0.01), 1);
      }
    } catch (_) {
    }
    return 0.5;
  }
}
