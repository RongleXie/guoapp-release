import { FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common, WantAgent, wantAgent } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

// PlaybackSession and MusicPlayer own playback. AVSession only publishes their
// state and routes transport commands back through the existing Flutter channel.
export class MediaControls implements MethodCallHandler {
  private readonly context: common.UIAbilityContext;
  private readonly channel: MethodChannel;
  private session?: avSession.AVSession;
  private launch?: WantAgent;
  private running: boolean = false;
  private previous: boolean = false;
  private next: boolean = false;
  private disposed: boolean = false;
  private pending: Promise<void> = Promise.resolve();

  constructor(context: common.UIAbilityContext, engine: FlutterEngine) {
    this.context = context;
    this.channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'duanju/media');
    this.channel.setMethodCallHandler(this);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'update' && call.method !== 'clear') {
      result.notImplemented();
      return;
    }
    // Avoid concurrent create/start/stop when the owner changes or is released.
    this.pending = this.pending.then(async () => {
      if (this.disposed) return;
      try {
        if (call.method === 'clear') {
          await this.clear();
        } else {
          await this.update(call);
        }
        if (!this.disposed) result.success(null);
      } catch (error) {
        await this.releaseSafely();
        if (!this.disposed) result.error('media_session', 'Media session update failed', (error as Error).message);
      }
    });
  }

  private command(session: avSession.AVSession, name: string, position?: number): void {
    if (this.disposed || this.session !== session) return;
    const args = new Map<string, Object>();
    args.set('command', name);
    if (position !== undefined) args.set('positionMs', position);
    this.channel.invokeMethod('command', args);
  }

  private async create(): Promise<avSession.AVSession> {
    const info = this.context.abilityInfo;
    this.launch = await wantAgent.getWantAgent({
      wants: [{ bundleName: info.bundleName, abilityName: info.name }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 1,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
    const session = await avSession.createAVSession(this.context, 'guoapp', 'audio');
    this.session = session;
    session.on('play', () => this.command(session, 'play'));
    session.on('pause', () => this.command(session, 'pause'));
    session.on('stop', () => this.command(session, 'pause'));
    session.on('seek', (time: number) => this.command(session, 'seek', time));
    await session.setLaunchAbility(this.launch);
    await session.activate();
    return session;
  }

  private async update(call: MethodCall): Promise<void> {
    const playing = call.argument('active') === true && call.argument('playing') === true;
    const background = playing && call.argument('remote') === false;
    if (!background) await this.stop();
    const session = this.session ?? await this.create();
    const previous = call.argument('hasPrevious') === true;
    const next = call.argument('hasNext') === true;
    if (previous !== this.previous) {
      if (previous) session.on('playPrevious', () => this.command(session, 'previous'));
      else session.off('playPrevious');
      this.previous = previous;
    }
    if (next !== this.next) {
      if (next) session.on('playNext', () => this.command(session, 'next'));
      else session.off('playNext');
      this.next = next;
    }
    const title = call.argument('title') as string;
    const subtitle = call.argument('subtitle') as string;
    await session.setAVMetadata({
      assetId: title + '/' + subtitle,
      title: title,
      artist: subtitle,
      duration: Math.max(0, call.argument('durationMs') as number)
    });
    await session.setAVPlaybackState({
      state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      speed: call.argument('rate') as number,
      position: { elapsedTime: Math.max(0, call.argument('positionMs') as number), updateTime: Date.now() }
    });
    if (background && !this.running && !this.disposed && this.launch) {
      try {
        await backgroundTaskManager.startBackgroundRunning(this.context,
          backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, this.launch);
        this.running = true;
      } catch (error) {
        // The system can deny a continuous task. Keep foreground controls alive
        // and retry on the next playback state change.
        console.warn('Background audio task unavailable');
      }
    }
  }

  private async stop(): Promise<void> {
    if (!this.running) return;
    await backgroundTaskManager.stopBackgroundRunning(this.context);
    this.running = false;
  }

  private async clear(): Promise<void> {
    try {
      await this.stop();
    } finally {
      const session = this.session;
      this.previous = false;
      this.next = false;
      this.launch = undefined;
      if (session) {
        await session.destroy();
        this.session = undefined;
      }
    }
  }

  private async releaseSafely(): Promise<void> {
    try {
      await this.clear();
    } catch (error) {
      console.warn('Media session cleanup failed');
    }
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    this.channel.setMethodCallHandler(null);
    this.pending = this.pending.then(() => this.releaseSafely());
  }
}
