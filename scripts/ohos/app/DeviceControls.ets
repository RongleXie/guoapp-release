import { common } from '@kit.AbilityKit';
import window from '@ohos.window';
import settings from '@ohos.settings';
import { audio } from '@kit.AudioKit';
import batteryInfo from '@ohos.batteryInfo';
import hidebug from '@ohos.hidebug';
import connection from '@ohos.net.connection';
import { MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

interface SystemProxyResult {
  http: string;
  https: string;
  bypass: Array<string>;
  pac: boolean;
  networkId: number;
}

export class DeviceControls implements MethodCallHandler {
  private readonly context: common.UIAbilityContext;
  private current?: window.Window;
  private totalMemoryBytes: number = 0;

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
        case 'battery': {
          const batteryLevel = Number(batteryInfo.batterySOC);
          if (!Number.isFinite(batteryLevel) || batteryLevel < 0 || batteryLevel > 100) {
            result.success(null);
            return;
          }
          const chargeState = batteryInfo.chargingStatus;
          result.success({
            level: Math.round(batteryLevel),
            charging: chargeState === batteryInfo.BatteryChargeState.ENABLE ||
              chargeState === batteryInfo.BatteryChargeState.FULL
          });
          return;
        }
        case 'deviceMemory':
          result.success(this.systemMemoryBytes());
          return;
        case 'lowMemoryDevice':
          result.success(this.isLowMemoryDevice());
          return;
        case 'systemProxy':
          result.success(await this.systemProxy());
          return;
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

  private systemMemoryBytes(): number {
    if (this.totalMemoryBytes > 0) return this.totalMemoryBytes;
    const memory = hidebug.getSystemMemInfo();
    const total = Number(memory.totalMem) * 1024;
    if (Number.isFinite(total) && total > 0) this.totalMemoryBytes = total;
    return this.totalMemoryBytes;
  }

  private isLowMemoryDevice(): boolean {
    const total = this.systemMemoryBytes();
    return total > 0 && total <= 3 * 1024 * 1024 * 1024;
  }

  private async systemProxy(): Promise<SystemProxyResult> {
    const networkId = connection.getDefaultNetSync().netId;
    const proxy = await connection.getDefaultHttpProxy();
    if (!Number.isInteger(networkId) || networkId < 0 ||
      connection.getDefaultNetSync().netId !== networkId) {
      throw new Error('Default network changed while reading its proxy');
    }
    const host = String(proxy.host ?? '').trim();
    const port = Number(proxy.port);
    const formattedHost = host.includes(':') && !host.startsWith('[')
      ? '[' + host + ']'
      : host;
    const address = host.length > 0 && Number.isFinite(port) && port > 0
      ? 'http://' + formattedHost + ':' + Math.trunc(port)
      : '';
    let pac = false;
    try {
      pac = connection.getPacFileUrl().trim().length > 0;
    } catch (_) {
    }
    return {
      http: address,
      https: address,
      bypass: proxy.exclusionList ?? [],
      pac: pac,
      networkId: networkId
    };
  }
}
