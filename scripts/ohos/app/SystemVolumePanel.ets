import { common } from '@kit.AbilityKit';
import { AVVolumePanel } from '@kit.AudioKit';

@Component
export struct SystemVolumePanel {
  private context = getContext(this) as common.UIAbilityContext;
  @State private level: number = -1;

  aboutToAppear(): void {
    this.context.eventHub.on('EVENT_SET_SYSTEM_VOLUME', (value: number) => {
      this.level = value;
    });
  }

  aboutToDisappear(): void {
    this.context.eventHub.off('EVENT_SET_SYSTEM_VOLUME');
  }

  build() {
    // Keep the extension mounted from page creation. The initial branch has
    // no volumeLevel, so startup keeps the user's current system volume.
    Stack() {
      if (this.level >= 0) {
        AVVolumePanel({ volumeLevel: this.level })
      } else {
        AVVolumePanel()
      }
    }
      .width(0)
      .height(0)
      .hitTestBehavior(HitTestMode.None)
  }
}
