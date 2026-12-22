import { common } from '@kit.AbilityKit';
import window from '@ohos.window';
import settings from '@ohos.settings';
import { MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

// Device controls used by the Flutter playback gesture layer. HarmonyOS does
// not expose the Android `duanju/device` implementation, so register this
// small bridge on the real application engine. Volume remains a player-level
// control in Dart because changing the system media stream is not available
// through this app's Stage API.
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
      const current = await this.mainWindow();
      switch (call.method) {
        case 'getBrightness':
          result.success(await this.gestureBrightness(current));
          return;
        case 'setBrightness': {
          const value = Number(call.argument('brightness'));
          if (!Number.isFinite(value)) {
            result.error('invalid_arg', 'Missing brightness value', null);
            return;
          }
          await current.setWindowBrightness(Math.min(Math.max(value, 0.01), 1));
          result.success(true);
          return;
        }
        case 'resetBrightness':
          await current.setWindowBrightness(-1);
          result.success(true);
          return;
        default:
          result.notImplemented();
      }
    } catch (error) {
      result.error('device', 'HarmonyOS device control failed', (error as Error).message);
    }
  }

  private async gestureBrightness(current: window.Window): Promise<number> {
    const brightness = current.getWindowProperties().brightness;
    if (Number.isFinite(brightness) && brightness >= 0) return brightness;
    // A window value of -1 follows the system. Seed the gesture from the
    // persisted system slider instead of letting Dart clamp -1 to zero.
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
      // Settings may be unavailable while the display is transitioning.
    }
    return 0.5;
  }
}
