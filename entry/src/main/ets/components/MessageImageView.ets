/**
 * 消息里的一张图：按宿主给的宽高先占位（不跳），取回后显示；点开交给页面的灯箱。
 */
import { MessageImage } from '../common/Models';
import { loadImageUri } from '../common/ImageLoader';
import { FontSize, Radius, Size } from '../common/Design';
import { T } from '../common/I18n';

@Component
export struct MessageImageView {
  @Prop sessionId: string = '';
  @Prop image: MessageImage = {};
  /** 多图并排时用小方图。 */
  @Prop compact: boolean = false;
  @State uri: string = '';
  @State failed: boolean = false;
  onOpen: (uri: string) => void = (uri: string) => {
  };

  aboutToAppear(): void {
    void this.load();
  }

  private async load(): Promise<void> {
    this.failed = false;
    try {
      this.uri = await loadImageUri(this.sessionId, this.image);
    } catch (e) {
      this.failed = true;
    }
  }

  private boxWidth(): number {
    if (this.compact) {
      return Size.THUMB;
    }
    const w: number = this.image.width ? this.image.width : 0;
    const h: number = this.image.height ? this.image.height : 0;
    if (w > 0 && h > 0) {
      return w >= h ? Size.IMAGE_MAX : Math.max(48, Math.round(Size.IMAGE_MAX * w / h));
    }
    return Size.IMAGE_MAX;
  }

  private boxHeight(): number {
    if (this.compact) {
      return Size.THUMB;
    }
    const w: number = this.image.width ? this.image.width : 0;
    const h: number = this.image.height ? this.image.height : 0;
    if (w > 0 && h > 0) {
      return h >= w ? Size.IMAGE_MAX : Math.max(48, Math.round(Size.IMAGE_MAX * h / w));
    }
    return 160;
  }

  build() {
    Stack() {
      if (this.uri) {
        Image(this.uri)
          .width('100%')
          .height('100%')
          .objectFit(this.compact ? ImageFit.Cover : ImageFit.Contain)
      } else if (this.failed) {
        Text(T('image_failed_to_load_tap_to_retry'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .textAlign(TextAlign.Center)
          .padding(8)
      } else {
        LoadingProgress()
          .width(24)
          .height(24)
          .color($r('app.color.text_tertiary'))
      }
    }
    .width(this.boxWidth())
    .height(this.boxHeight())
    .backgroundColor($r('app.color.bg_subtle'))
    .borderRadius(Radius.COMPACT)
    .clip(true)
    .onClick(() => {
      if (this.uri) {
        this.onOpen(this.uri);
      } else if (this.failed) {
        void this.load();
      }
    })
  }
}
