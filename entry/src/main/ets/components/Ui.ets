/**
 * 1.0.6 共享界面组件（对齐安卓 1.0.9 的设计系统：靛蓝主色、卡片、语义色提示条、空状态、状态药丸、命令框）。
 * 颜色全部取资源（base / dark 两套），亮暗切换自动生效。
 */
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText } from '../common/Util';
import { kindColor, kindGlyph } from '../common/MobileChannels';
import { T } from '../common/I18n';

/** 分组小标题。 */
@Component
export struct SectionTitle {
  @Prop text: string = '';

  build() {
    Text(this.text)
      .fontSize(FontSize.COMPACT)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.section_text'))
      .width('100%')
      .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.SECTION, bottom: Space.S })
  }
}

/** 提示条：tone = info / ok / warn / error。可带一个操作按钮。 */
@Component
export struct InfoBanner {
  @Prop text: string = '';
  @Prop tone: string = 'info';
  @Prop actionText: string = '';
  onAction: () => void = () => {
  };

  private fg(): ResourceColor {
    if (this.tone === 'ok') {
      return $r('app.color.success');
    }
    if (this.tone === 'warn') {
      return $r('app.color.warning');
    }
    if (this.tone === 'error') {
      return $r('app.color.danger');
    }
    return $r('app.color.info');
  }

  private bgc(): ResourceColor {
    if (this.tone === 'ok') {
      return $r('app.color.success_surface');
    }
    if (this.tone === 'warn') {
      return $r('app.color.warning_surface');
    }
    if (this.tone === 'error') {
      return $r('app.color.danger_surface');
    }
    return $r('app.color.info_surface');
  }

  private glyph(): string {
    if (this.tone === 'ok') {
      return '✓';
    }
    if (this.tone === 'warn') {
      return '!';
    }
    if (this.tone === 'error') {
      return '×';
    }
    return 'i';
  }

  build() {
    Column() {
      Row() {
        Text(this.glyph())
          .fontSize(FontSize.CAPTION)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.fg())
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
          .borderRadius(9)
          .border({ width: 1.5, color: this.fg() })
          .margin({ right: Space.S, top: 1 })
        Text(this.text)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Top)
      .width('100%')

      if (this.actionText) {
        Row() {
          Blank()
          Button(this.actionText)
            .fontSize(FontSize.COMPACT)
            .height(30)
            .fontColor(this.fg())
            .backgroundColor(Color.Transparent)
            .onClick(() => {
              this.onAction();
            })
        }
        .width('100%')
      }
    }
    .padding(Space.M)
    .backgroundColor(this.bgc())
    .borderRadius(Radius.ROW)
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
  }
}

/** 空状态：圆形图标 + 标题 + 说明。 */
@Component
export struct EmptyState {
  @Prop glyph: string = '·';
  @Prop title: string = '';
  @Prop text: string = '';

  build() {
    Column() {
      Text(this.glyph)
        .fontSize(26)
        .fontColor($r('app.color.accent'))
        .width(64)
        .height(64)
        .textAlign(TextAlign.Center)
        .borderRadius(32)
        .backgroundColor($r('app.color.accent_surface'))
      if (this.title) {
        Text(this.title)
          .fontSize(FontSize.TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .margin({ top: Space.M })
          .textAlign(TextAlign.Center)
      }
      if (this.text) {
        Text(this.text)
          .fontSize(FontSize.COMPACT)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: Space.XS })
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: Space.XXL, right: Space.XXL, top: Space.XXL, bottom: Space.L })
    .alignItems(HorizontalAlign.Center)
  }
}

/** 状态药丸：tone = ok / bad / neutral。 */
@Component
export struct StatusChip {
  @Prop text: string = '';
  @Prop tone: string = 'neutral';

  private fg(): ResourceColor {
    if (this.tone === 'ok') {
      return $r('app.color.success');
    }
    if (this.tone === 'bad') {
      return $r('app.color.danger');
    }
    return $r('app.color.text_secondary');
  }

  private bgc(): ResourceColor {
    if (this.tone === 'ok') {
      return $r('app.color.success_surface');
    }
    if (this.tone === 'bad') {
      return $r('app.color.danger_surface');
    }
    return $r('app.color.field');
  }

  build() {
    Row() {
      Circle({ width: 6, height: 6 }).fill(this.fg()).margin({ right: Space.XS })
      Text(this.text).fontSize(FontSize.CAPTION).fontColor(this.fg()).maxLines(1)
    }
    .padding({ left: Space.S, right: Space.S, top: 3, bottom: 3 })
    .borderRadius(Radius.CHIP)
    .backgroundColor(this.bgc())
  }
}

/** 小标签（Beta / 2FA / profile 名…）。 */
@Component
export struct Tag {
  @Prop text: string = '';

  build() {
    Text(this.text)
      .fontSize(FontSize.MICRO)
      .fontColor($r('app.color.accent'))
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .borderRadius(Radius.BADGE)
      .backgroundColor($r('app.color.accent_surface'))
  }
}

/**
 * 「AI 生成」显式标识（1.1.1 合规：《人工智能生成合成内容标识办法》/ GB 45438—2025）。
 * 紧挨在 AI 回复、AI 摘要、AI 结论等内容上方持续显示，文字含「AI」与「生成」两要素；不提供关闭开关。
 */
@Component
export struct AiTag {
  build() {
    Text(T('ai_tag'))
      .fontSize(FontSize.CAPTION)
      .fontColor($r('app.color.text_secondary'))
      .padding({ left: 6, right: 6, top: 1, bottom: 1 })
      .borderRadius(Radius.BADGE)
      .border({ width: 1, color: $r('app.color.card_border') })
      .backgroundColor($r('app.color.field'))
      .accessibilityText(T('ai_tag_a11y'))
  }
}

/** 命令框：等宽可选中 + 明显的「复制命令」按钮。 */
@Component
export struct CmdBox {
  @Prop cmd: string = '';

  build() {
    Column() {
      Text(this.cmd)
        .fontSize(FontSize.SECTION)
        .fontFamily(MONO_FONT)
        .fontColor($r('app.color.text_primary'))
        .copyOption(CopyOptions.LocalDevice)
        .width('100%')
      Row() {
        Blank()
        Button(T('copy_command'))
          .fontSize(FontSize.SECTION)
          .height(28)
          .fontColor($r('app.color.accent'))
          .backgroundColor($r('app.color.accent_surface'))
          .onClick(() => {
            copyText(this.cmd, T('command_copied'));
          })
      }
      .width('100%')
      .margin({ top: Space.S })
    }
    .padding(Space.M)
    .backgroundColor($r('app.color.code_bg'))
    .border({ width: 1, color: $r('app.color.code_border') })
    .borderRadius(Radius.CONTROL)
    .margin({ left: Space.PAGE, right: Space.PAGE, top: Space.XS, bottom: Space.XS })
  }
}

/** 消息通道类型徽标：品牌色淡底 + 短字。 */
@Component
export struct KindBadge {
  @Prop kind: string = '';
  @Prop badgeSize: number = 40;

  build() {
    Stack() {
      Rect({ width: this.badgeSize, height: this.badgeSize })
        .radius(this.badgeSize * 0.3)
        .fill(kindColor(this.kind))
        .fillOpacity(0.14)
      Text(kindGlyph(this.kind))
        .fontSize(this.badgeSize * 0.42)
        .fontWeight(FontWeight.Bold)
        .fontColor(kindColor(this.kind))
    }
    .width(this.badgeSize)
    .height(this.badgeSize)
  }
}

/** 页顶栏：菜单（可选）+ 返回 + 标题（可带副标题）+ 右侧文字按钮。 */
@Component
export struct PageHeader {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop actionText: string = '';
  @Prop showMenu: boolean = false;
  onBack: () => void = () => {
  };
  onAction: () => void = () => {
  };
  onMenu: () => void = () => {
  };

  build() {
    Row() {
      if (this.showMenu) {
        Text('☰')
          .fontSize(22)
          .fontColor($r('app.color.text_primary'))
          .width(44)
          .height(44)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.onMenu();
          })
      }
      Text('‹')
        .fontSize(28)
        .fontColor($r('app.color.text_primary'))
        .width(44)
        .height(44)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.onBack();
        })
      Column() {
        Text(this.title)
          .fontSize(FontSize.HEADER)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle) {
          Text(this.subtitle)
            .fontSize(FontSize.CAPTION)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.actionText) {
        Text(this.actionText)
          .fontSize(FontSize.ROW)
          .fontColor($r('app.color.accent'))
          .padding({ left: Space.M, right: Space.M })
          .height(44)
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .height(56)
    .padding({ left: Space.XS, right: Space.XS })
    .backgroundColor(Color.Transparent)
  }
}
