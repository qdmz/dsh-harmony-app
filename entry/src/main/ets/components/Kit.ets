/**
 * 1.0.7 新视觉组件（对齐安卓 1.0.13）：
 *  - AgentIcon：圆角方块品牌色图标
 *  - MemberChip：胶囊 chip（左侧圆形图标，选中加深 / 靛蓝字）
 *  - PillSelect：行尾胶囊下拉（图标 + 文字 + 上下箭头，点开菜单）
 *  - OptionCard：二选一大卡（六边形插画 + 粗体标题 + 灰色副标题，选中浅靛蓝底 + 靛蓝描边）
 *  - PrimaryButton：全宽大胶囊主按钮（高 56，禁用灰）
 *  - SheetTitle：底部弹层标题
 *  - FootNote：页底小号灰字居中
 * 颜色全部取资源（base / dark 两套）。成员名避开 CommonMethod 内置属性（size / id / enabled / key…）。
 */
import { FontSize, Radius, Size, Space } from '../common/Design';
import { agentColor, agentGlyph } from '../common/Agents';

/** Agent 图标。 */
@Component
export struct AgentIcon {
  @Prop agentKey: string = '';
  @Prop boxSide: number = 28;

  build() {
    Stack() {
      Rect({ width: this.boxSide, height: this.boxSide })
        .radius(this.boxSide * 0.32)
        .fill(agentColor(this.agentKey))
        .fillOpacity(0.14)
      Text(agentGlyph(this.agentKey))
        .fontSize(this.boxSide * 0.42)
        .fontWeight(FontWeight.Bold)
        .fontColor(agentColor(this.agentKey))
        .maxLines(1)
    }
    .width(this.boxSide)
    .height(this.boxSide)
  }
}

/** 成员 chip（多选）。 */
@Component
export struct MemberChip {
  @Prop label: string = '';
  @Prop agentKey: string = '';
  @Prop picked: boolean = false;
  @Prop dimmed: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Row() {
      Stack() {
        Circle({ width: 30, height: 30 }).fill($r('app.color.surface')).fillOpacity(this.picked ? 1 : 0.7)
        Text(agentGlyph(this.agentKey))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(agentColor(this.agentKey))
          .maxLines(1)
      }
      .width(30)
      .height(30)
      Text(this.label)
        .fontSize(FontSize.BODY)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.picked ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .maxLines(1)
        .margin({ left: Space.S })
    }
    .height(44)
    .padding({ left: Space.S, right: Space.L })
    .borderRadius(Radius.PILL)
    .backgroundColor(this.picked ? $r('app.color.accent_surface') : $r('app.color.chip_bg'))
    .border({ width: this.picked ? 1.5 : 0, color: $r('app.color.accent_border') })
    .opacity(this.dimmed ? 0.5 : 1)
    .margin({ right: Space.S, bottom: Space.S })
    .onClick(() => {
      this.onTap();
    })
  }
}

/** 行尾胶囊下拉：values / labels 一一对应，选中回调 onPick(value)。 */
@Component
export struct PillSelect {
  @Prop value: string = '';
  @Prop values: string[] = [];
  @Prop labels: string[] = [];
  @Prop glyph: string = '';
  /** 当前值是否用强调色（如「自动编辑」）。 */
  @Prop strong: boolean = false;
  onPick: (v: string) => void = (v: string) => {
  };

  private labelOf(v: string): string {
    const i: number = this.values.indexOf(v);
    return i >= 0 && i < this.labels.length ? this.labels[i] : v;
  }

  @Builder
  menu() {
    Menu() {
      ForEach(this.values, (v: string, i: number) => {
        MenuItem({ content: i < this.labels.length ? this.labels[i] : v })
          .onClick(() => {
            this.onPick(v);
          })
      }, (v: string) => v)
    }
  }

  build() {
    Row() {
      if (this.glyph) {
        Text(this.glyph)
          .fontSize(FontSize.CAPTION)
          .fontColor(this.strong ? $r('app.color.accent') : $r('app.color.text_secondary'))
          .margin({ right: Space.XS })
      }
      Text(this.labelOf(this.value))
        .fontSize(FontSize.COMPACT)
        .fontColor(this.strong ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .maxLines(1)
      Text('⌃⌄')
        .fontSize(9)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: Space.XS })
    }
    .height(36)
    .padding({ left: Space.M, right: Space.M })
    .borderRadius(Radius.PILL)
    .backgroundColor(this.strong ? $r('app.color.accent_surface') : $r('app.color.field'))
    .bindMenu(this.menu())
  }
}

/** 六边形（尖顶）。filled=false 画白底灰边；strong 用琥珀色，否则浅琥珀。 */
@Component
struct Hexagon {
  @Prop side: number = 24;
  @Prop filled: boolean = true;
  @Prop strong: boolean = true;

  private tint(): ResourceColor {
    if (!this.filled) {
      return $r('app.color.surface');
    }
    return this.strong ? $r('app.color.amber') : $r('app.color.amber_soft');
  }

  build() {
    Polygon({ width: this.side, height: this.side })
      .points([
        [this.side * 0.5, 1], [this.side - 2, this.side * 0.26], [this.side - 2, this.side * 0.74],
        [this.side * 0.5, this.side - 1], [2, this.side * 0.74], [2, this.side * 0.26]
      ])
      .fill(this.tint())
      .stroke(this.filled ? this.tint() : $r('app.color.border'))
      .strokeWidth(1.2)
  }
}

/** 二选一大卡。art = split（一拆三）/ parallel（三合一）。 */
@Component
export struct OptionCard {
  @Prop art: string = 'split';
  @Prop heading: string = '';
  @Prop caption: string = '';
  @Prop picked: boolean = false;
  onTap: () => void = () => {
  };

  @Builder
  link(x: number, y: number, rise: number, bold: boolean) {
    Line({ width: 48, height: 12 })
      .startPoint([0, rise < 0 ? 12 : (rise > 0 ? 0 : 6)])
      .endPoint([48, rise < 0 ? 0 : (rise > 0 ? 12 : 6)])
      .stroke(bold ? $r('app.color.amber') : $r('app.color.border'))
      .strokeWidth(bold ? 1.6 : 1.2)
      .position({ x: x, y: y })
  }

  @Builder
  splitArt() {
    Stack({ alignContent: Alignment.TopStart }) {
      Hexagon({ side: 44, filled: true, strong: this.picked }).position({ x: 0, y: 15 })
      this.link(50, 18, -1, false)
      this.link(50, 31, 0, false)
      this.link(50, 44, 1, false)
      Hexagon({ side: 28, filled: this.picked, strong: true }).position({ x: 104, y: 0 })
      Hexagon({ side: 28, filled: this.picked, strong: true }).position({ x: 124, y: 23 })
      Hexagon({ side: 28, filled: this.picked, strong: true }).position({ x: 104, y: 46 })
    }
    .width(156)
    .height(74)
  }

  @Builder
  parallelArt() {
    Stack({ alignContent: Alignment.TopStart }) {
      Hexagon({ side: 28, filled: true, strong: this.picked }).position({ x: 0, y: 0 })
      Hexagon({ side: 28, filled: true, strong: this.picked }).position({ x: 22, y: 23 })
      Hexagon({ side: 28, filled: true, strong: this.picked }).position({ x: 0, y: 46 })
      this.link(44, 18, 1, this.picked)
      this.link(50, 31, 0, this.picked)
      this.link(44, 44, -1, this.picked)
      Hexagon({ side: 44, filled: true, strong: this.picked }).position({ x: 100, y: 15 })
    }
    .width(156)
    .height(74)
  }

  build() {
    Column() {
      if (this.art === 'split') {
        this.splitArt()
      } else {
        this.parallelArt()
      }
      Text(this.heading)
        .fontSize(FontSize.H3)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.picked ? $r('app.color.accent') : $r('app.color.text_primary'))
        .margin({ top: Space.M })
      Text(this.caption)
        .fontSize(FontSize.COMPACT)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: Space.XS })
        .maxLines(2)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(Space.L)
    .borderRadius(Radius.GROUP)
    .backgroundColor(this.picked ? $r('app.color.accent_surface') : $r('app.color.surface'))
    .border({ width: this.picked ? 1.5 : 0, color: $r('app.color.accent_border') })
    .onClick(() => {
      this.onTap();
    })
  }
}

/** 全宽大胶囊主按钮。 */
@Component
export struct PrimaryButton {
  @Prop label: string = '';
  @Prop disallowed: boolean = false;
  @Prop busy: boolean = false;
  /** danger = 红色（取消 / 删除）。 */
  @Prop tone: string = '';
  onTap: () => void = () => {
  };

  private bgc(): ResourceColor {
    if (this.disallowed || this.busy) {
      return $r('app.color.disabled');
    }
    if (this.tone === 'danger') {
      return $r('app.color.danger');
    }
    if (this.tone === 'soft') {
      return $r('app.color.accent_surface');
    }
    return $r('app.color.accent');
  }

  private fg(): ResourceColor {
    if (this.disallowed || this.busy) {
      return $r('app.color.disabled_text');
    }
    if (this.tone === 'soft') {
      return $r('app.color.accent');
    }
    return this.tone === 'danger' ? Color.White : $r('app.color.text_on_accent');
  }

  build() {
    Row() {
      if (this.busy) {
        LoadingProgress().width(22).height(22).color(this.fg()).margin({ right: Space.S })
      }
      Text(this.label)
        .fontSize(FontSize.H3)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height(Size.BUTTON)
    .borderRadius(Radius.PILL)
    .backgroundColor(this.bgc())
    .onClick(() => {
      if (!this.disallowed && !this.busy) {
        this.onTap();
      }
    })
  }
}

/** 底部弹层标题（拖动条由 bindSheet 的 dragBar 画）。 */
@Component
export struct SheetTitle {
  @Prop text: string = '';

  build() {
    Text(this.text)
      .fontSize(FontSize.PAGE_TITLE + 2)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_primary'))
      .width('100%')
      .padding({ left: Space.XL, right: Space.XL, top: Space.S, bottom: Space.L })
  }
}

/** 页底说明：小号灰字居中。 */
@Component
export struct FootNote {
  @Prop text: string = '';

  build() {
    Text(this.text)
      .fontSize(FontSize.COMPACT)
      .fontColor($r('app.color.text_tertiary'))
      .textAlign(TextAlign.Center)
      .width('100%')
      .padding({ left: Space.XL, right: Space.XL, top: Space.M, bottom: Space.L })
  }
}
