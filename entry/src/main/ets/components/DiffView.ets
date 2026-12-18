/**
 * 统一 diff 视图：文件头（路径 + 增删行数）+ 带行号的逐行着色。
 * 输入两种：oldText/newText（工具结果的 meta.diffs）或现成的统一 diff 文本（unified）。
 */
import { computeDiff, DIFF_ADD, DIFF_DEL, DIFF_HUNK, DiffLine, DiffResult, parseUnifiedDiff } from '../common/Diff';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { T, TF } from '../common/I18n';

/** 单个文件最多渲染的行数，超出给一句提示（完整内容可在文件预览里看）。 */
const MAX_RENDER_LINES: number = 400;

@Component
export struct DiffView {
  @Prop path: string = '';
  @Prop @Watch('recompute') oldText: string = '';
  @Prop @Watch('recompute') newText: string = '';
  @Prop @Watch('recompute') unified: string = '';
  @State expanded: boolean = true;
  @State diff: DiffResult = { lines: [], added: 0, removed: 0, coarse: false };

  aboutToAppear(): void {
    this.recompute();
  }

  recompute(): void {
    this.diff = this.compute();
  }

  private compute(): DiffResult {
    if (this.unified) {
      const lines: DiffLine[] = parseUnifiedDiff(this.unified);
      let added: number = 0;
      let removed: number = 0;
      for (const l of lines) {
        if (l.kind === DIFF_ADD) {
          added++;
        } else if (l.kind === DIFF_DEL) {
          removed++;
        }
      }
      const r: DiffResult = { lines: lines, added: added, removed: removed, coarse: false };
      return r;
    }
    return computeDiff(this.oldText, this.newText, 3);
  }

  private visible(lines: DiffLine[]): DiffLine[] {
    return lines.length > MAX_RENDER_LINES ? lines.slice(0, MAX_RENDER_LINES) : lines;
  }

  private bgOf(kind: string): ResourceColor {
    if (kind === DIFF_ADD) {
      return $r('app.color.diff_add_bg');
    }
    if (kind === DIFF_DEL) {
      return $r('app.color.diff_del_bg');
    }
    if (kind === DIFF_HUNK) {
      return $r('app.color.bg_subtle');
    }
    return Color.Transparent;
  }

  private fgOf(kind: string): ResourceColor {
    if (kind === DIFF_ADD) {
      return $r('app.color.diff_add_text');
    }
    if (kind === DIFF_DEL) {
      return $r('app.color.diff_del_text');
    }
    if (kind === DIFF_HUNK) {
      return $r('app.color.diff_hunk_text');
    }
    return $r('app.color.text_primary');
  }

  private prefixOf(kind: string): string {
    if (kind === DIFF_ADD) {
      return '+';
    }
    if (kind === DIFF_DEL) {
      return '-';
    }
    return ' ';
  }

  @Builder
  lineView(l: DiffLine) {
    Row() {
      if (l.kind === DIFF_HUNK) {
        Text(l.text)
          .fontFamily(MONO_FONT)
          .fontSize(FontSize.CAPTION)
          .fontColor(this.fgOf(l.kind))
          .padding({ left: Space.S, top: 2, bottom: 2 })
      } else {
        Text(l.oldNo > 0 ? String(l.oldNo) : '')
          .fontFamily(MONO_FONT)
          .fontSize(FontSize.MICRO)
          .fontColor($r('app.color.text_tertiary'))
          .width(34)
          .textAlign(TextAlign.End)
        Text(l.newNo > 0 ? String(l.newNo) : '')
          .fontFamily(MONO_FONT)
          .fontSize(FontSize.MICRO)
          .fontColor($r('app.color.text_tertiary'))
          .width(34)
          .textAlign(TextAlign.End)
        Text(this.prefixOf(l.kind) + ' ' + l.text)
          .fontFamily(MONO_FONT)
          .fontSize(FontSize.SECTION)
          .fontColor(this.fgOf(l.kind))
          .layoutWeight(1)
          .padding({ left: Space.XS, right: Space.S })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .backgroundColor(this.bgOf(l.kind))
  }

  build() {
    Column() {
      Row() {
        Text(this.path ? this.path : T('changes_2'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.text_primary'))
          .fontFamily(MONO_FONT)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .ellipsisMode(EllipsisMode.CENTER)
          .layoutWeight(1)
        Text(`+${this.diff.added}`)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.diff_add_text'))
          .margin({ left: Space.S })
        Text(`-${this.diff.removed}`)
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.diff_del_text'))
          .margin({ left: Space.XS })
        Text(this.expanded ? T('collapse') : T('expand'))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .margin({ left: Space.S })
      }
      .width('100%')
      .padding({ left: Space.M, right: Space.M, top: Space.S, bottom: Space.S })
      .backgroundColor($r('app.color.bg_subtle'))
      .onClick(() => {
        this.expanded = !this.expanded;
      })

      if (this.expanded) {
        Column() {
          ForEach(this.visible(this.diff.lines), (l: DiffLine) => {
            this.lineView(l)
          }, (l: DiffLine) => l.key)
          if (this.diff.lines.length > MAX_RENDER_LINES) {
            Text(TF('more_lines_not_shown', this.diff.lines.length - MAX_RENDER_LINES))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.S)
          }
          if (this.diff.coarse) {
            Text(T('large_change_shown_as_a_whole'))
              .fontSize(FontSize.CAPTION)
              .fontColor($r('app.color.text_tertiary'))
              .padding(Space.S)
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .border({ width: 0.5, color: $r('app.color.code_border'), radius: Radius.COMPACT })
    .clip(true)
    .margin({ top: Space.XS, bottom: Space.XS })
  }
}
