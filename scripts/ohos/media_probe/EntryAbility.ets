import { FlutterAbility, FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult,
  SurfaceTextureEntry, TextureRegistry } from '@ohos/flutter_ohos';
import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';

// One AVPlayer and one texture per run. A late callback must never complete a later run.
class MediaProbe implements MethodCallHandler {
  private registry: TextureRegistry;
  private path: string;
  private player?: media.AVPlayer;
  private creating?: Promise<media.AVPlayer>;
  private texture?: SurfaceTextureEntry;
  private file?: fs.File;
  private pending?: MethodResult;
  private timer: number = -1;
  private closing?: Promise<boolean>;
  private cleanupFailed: boolean = false;
  private playbackFailed: boolean = false;
  private playing: boolean = false;
  foreground: boolean = true;

  constructor(registry: TextureRegistry, path: string) {
    this.registry = registry;
    this.path = path;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    if (call.method === 'path') {
      result.success(this.path);
    } else if (call.method === 'release') {
      if (!await this.close()) result.error('release', 'AVPlayer cleanup failed or timed out', null);
      else if (this.playbackFailed) result.error('playback', 'AVPlayer failed after starting', null);
      else result.success(null);
    } else if (call.method !== 'prepare' && call.method !== 'play') {
      result.notImplemented();
    } else if (!this.foreground || this.pending || this.closing || this.cleanupFailed) {
      result.error('busy', 'Probe unavailable', null);
    } else if (call.method === 'prepare' && !this.creating) {
      this.playbackFailed = false;
      this.wait(result);
      try {
        this.creating = media.createAVPlayer();
        const player = await this.creating;
        if (this.pending !== result) return;
        this.player = player;
        this.open(player);
      } catch (_) {
        if (this.pending === result) this.close('create');
      }
    } else if (call.method === 'play' && this.player && !this.playing) {
      this.wait(result);
      this.playing = true;
      try {
        await this.player.play();
      } catch (_) {
        if (this.pending === result) this.close('play');
      }
    } else {
      result.error('state', 'Expected prepare, play, release in order', null);
    }
  }

  private wait(result: MethodResult): void {
    this.pending = result;
    this.timer = setTimeout(() => {
      if (this.pending === result) this.close('timeout');
    }, 10000);
  }

  private takeResult(): MethodResult | undefined {
    clearTimeout(this.timer);
    const result = this.pending;
    this.pending = undefined;
    return result;
  }

  private open(player: media.AVPlayer): void {
    this.file = fs.openSync(this.path, fs.OpenMode.READ_ONLY);
    const texture = this.registry.registerTexture(this.registry.getTextureId());
    this.texture = texture;
    player.on('error', () => {
      if (player !== this.player) return;
      this.playbackFailed = this.playing && !this.pending;
      this.close('player');
    });
    player.on('stateChange', async (state: media.AVPlayerState) => {
      if (state !== 'initialized' || player !== this.player) return;
      try {
        player.surfaceId = texture.getSurfaceId().toString();
        await player.prepare();
        if (player !== this.player) return;
        if (player.width <= 0 || player.height <= 0) throw new Error('Missing video track');
        this.registry.setTextureBufferSize(texture.getTextureId(), player.width, player.height);
        this.takeResult()?.success(texture.getTextureId());
      } catch (_) {
        if (player === this.player) this.close('prepare');
      }
    });
    // This callback reports delivery to the display module, not physical scanout.
    player.on('startRenderFrame', () => {
      if (player === this.player && this.playing) this.takeResult()?.success(null);
    });
    player.fdSrc = { fd: this.file.fd };
  }

  close(reason: string = 'cancelled'): Promise<boolean> {
    if (this.closing) return this.closing;
    // Background cleanup may have completed before Dart asks for the result.
    if (this.cleanupFailed) return Promise.resolve(false);
    this.player = undefined;
    this.playing = false;
    this.takeResult()?.error(reason, 'AVPlayer probe interrupted', null);
    this.closing = this.free().finally(() => { this.closing = undefined; });
    return this.closing;
  }

  private async free(): Promise<boolean> {
    let ok = true;
    let timer = -1;
    try {
      if (this.creating) {
        // Even if creation finishes after timeout, release that exact instance.
        const released = this.creating.then((player: media.AVPlayer) => player.release());
        const timeout = new Promise<void>((resolve, reject) => {
          timer = setTimeout(() => reject(new Error('Release timeout')), 5000);
        });
        await Promise.race([released, timeout]);
      }
    } catch (_) {
      ok = false;
    } finally {
      clearTimeout(timer);
      this.creating = undefined;
      try { this.texture?.release(); } catch (_) { ok = false; }
      this.texture = undefined;
      try { if (this.file) fs.closeSync(this.file); } catch (_) { ok = false; }
      this.file = undefined;
    }
    this.cleanupFailed = !ok;
    return ok;
  }
}

export default class EntryAbility extends FlutterAbility {
  private probe?: MediaProbe;
  private channel?: MethodChannel;

  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine);
    GeneratedPluginRegistrant.registerWith(engine);
    this.probe = new MediaProbe(engine.getFlutterRenderer(), this.context.cacheDir + '/probe.mp4');
    this.channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'guoapp/media_probe');
    this.channel.setMethodCallHandler(this.probe);
  }

  onForeground(): void {
    super.onForeground();
    if (this.probe) this.probe.foreground = true;
  }

  onBackground(): void {
    if (this.probe) {
      this.probe.foreground = false;
      this.probe.close('background');
    }
    super.onBackground();
  }

  cleanUpFlutterEngine(engine: FlutterEngine): void {
    this.channel?.setMethodCallHandler(null);
    this.probe?.close('detached');
    this.probe = undefined;
    this.channel = undefined;
    super.cleanUpFlutterEngine(engine);
  }
}
