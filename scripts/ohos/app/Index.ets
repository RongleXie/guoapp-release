import { common } from '@kit.AbilityKit';
import { FlutterPage } from '@ohos/flutter_ohos';
import { VideoWindow } from '../entryability/VideoWindow';
import { SystemVolumePanel } from '../entryability/SystemVolumePanel';

const storage = LocalStorage.getShared();

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext;
  @LocalStorageLink('viewId') viewId: string = '';
  private surface: XComponentController = new XComponentController();

  build() {
    Stack() {
      XComponent({ id: 'guoapp_pip', type: XComponentType.SURFACE, controller: this.surface })
        .width('100%').height('100%')
        .onLoad(() => VideoWindow.attach(this.surface))
        .onDestroy(() => VideoWindow.detach(this.surface))
      FlutterPage({ viewId: this.viewId })
      SystemVolumePanel()
    }.width('100%').height('100%')
  }

  onBackPress(): boolean {
    this.context.eventHub.emit('EVENT_BACK_PRESS');
    return true;
  }
}
