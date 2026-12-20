import { FlutterAbility, FlutterEngine, MethodChannel, MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker, fileUri } from '@kit.CoreFileKit';
import hilog from '@ohos.hilog';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { MediaControls } from './MediaControls';
import { VideoWindow } from './VideoWindow';
import { OhosSurfaceViewFactory } from './OhosSurfaceView';
import { PlatformViewRegistry } from '@ohos/flutter_ohos';

class Documents implements MethodCallHandler {
  private busy: boolean = false;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    if (this.busy) {
      result.error('busy', 'Document picker already active', null);
      return;
    }
    this.busy = true;
    try {
      if (call.method === 'select') {
        result.success(await this.select(call.argument('multiple') as boolean, call.argument('suffixes') as string[]));
      } else if (call.method === 'save') {
        result.success(await this.save(call.argument('name') as string, call.argument('bytes') as Uint8Array));
      } else {
        result.notImplemented();
      }
    } catch (error) {
      result.error('document_io', 'Document operation failed', (error as Error).message);
    } finally {
      this.busy = false;
    }
  }

  private async select(multiple: boolean, suffixes: string[]): Promise<string[]> {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = multiple ? 9 : 1;
    const filter = suffixes.join(',');
    if (filter.length > 0 && filter.length <= 100) {
      options.fileSuffixFilters = [filter];
    }
    const uris = await new picker.DocumentViewPicker(this.context).select(options);
    const paths: string[] = [];
    const directories: string[] = [];
    try {
      for (const uri of uris) {
        const name = new fileUri.FileUri(uri).name;
        if (!name || name === '.' || name === '..' || name.includes('/')) {
          throw new Error('Invalid file name');
        }
        if (suffixes.length && !suffixes.some((ext: string) => name.toLowerCase().endsWith(ext.toLowerCase()))) {
          throw new Error('Unexpected extension');
        }
        const source = await fs.open(uri, fs.OpenMode.READ_ONLY);
        try {
          const directory = await fs.mkdtemp(this.context.cacheDir + '/guoapp-');
          directories.push(directory);
          const path = directory + '/' + name;
          await fs.copyFile(source.fd, path);
          paths.push(path);
        } finally {
          await fs.close(source);
        }
      }
    } catch (error) {
      for (const directory of directories) {
        try {
          await fs.rmdir(directory);
        } catch (_) {
          console.warn('Failed to clean up document cache');
        }
      }
      throw error as Error;
    }
    return paths;
  }

  private async save(name: string, bytes: Uint8Array): Promise<string | null> {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [name];
    const uris = await new picker.DocumentViewPicker(this.context).save(options);
    if (uris.length === 0) return null;
    const target = await fs.open(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      const count = await fs.write(target.fd, bytes.slice().buffer);
      if (count !== bytes.byteLength) throw new Error('Incomplete write');
      await fs.fsync(target.fd);
    } finally {
      await fs.close(target);
    }
    return uris[0];
  }
}

export default class EntryAbility extends FlutterAbility {
  private documents?: MethodChannel;
  private media?: MediaControls;
  private pip?: VideoWindow;

  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine);
    GeneratedPluginRegistrant.registerWith(engine);
    this.documents = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'guoapp/ohos/documents');
    this.documents.setMethodCallHandler(new Documents(this.context));
    this.media = new MediaControls(this.context, engine);
    this.pip = new VideoWindow(this.context, engine);
    const surfaceChannel = new MethodChannel(
      engine.getDartExecutor().getBinaryMessenger(),
      'duanju/ohos/surface',
    );
    const registry = engine.getPlatformViewsController()?.getRegistry();
    if (registry) {
      hilog.error(0x0000, 'GUOAPP_SURFACE', 'register view factory');
      (registry as PlatformViewRegistry).registerViewFactory(
        'duanju/ohos_surface_view',
        new OhosSurfaceViewFactory(surfaceChannel),
      );
    }
  }

  cleanUpFlutterEngine(engine: FlutterEngine): void {
    this.pip?.dispose();
    this.media?.dispose();
    this.documents?.setMethodCallHandler(null);
    super.cleanUpFlutterEngine(engine);
  }
}
