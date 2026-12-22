/**
 * Markdown 正文渲染：标题、段落、列表（含任务项与缩进）、引用、代码块（高亮）、表格、分隔线；
 * 行内粗体/斜体/删除线/行内代码/链接。http(s) 链接交给系统打开，其他链接复制。
 * 正文可长按选择复制（CopyOptions.LocalDevice）。aiMark=true（AI 回复 / 摘要 / 结论）时，选择复制完成后
 * 把剪贴板改写为带「（内容由 AI 生成）」标识的文本（1.1.1 合规）；代码块的「复制」不加，免得粘进终端多一行。
 */
import common from '@ohos.app.ability.common';
import { BLOCK_CODE, BLOCK_HEADING, BLOCK_LIST_ITEM, BLOCK_QUOTE, BLOCK_RULE, BLOCK_TABLE, InlineSpan, MdBlock,
  parseMarkdown, SPAN_BOLD, SPAN_BOLD_ITALIC, SPAN_CODE, SPAN_ITALIC, SPAN_LINK, SPAN_STRIKE } from '../common/Markdown';
import { FontSize, MONO_FONT, SANS_FONT, Space } from '../common/Design';
import { openLinkOrCopy, remarkCopiedAiText } from '../common/Util';
import { CodeBlock } from './CodeBlock';
import { MdTable } from './MdTable';

@Component
export struct MarkdownView {
  @Prop text: string = '';
  /** 正文字号（用户气泡与助手正文相同；工具详情里可以小一号）。 */
  @Prop baseSize: number = FontSize.BODY;
  /** 这段正文是 AI 生成的：选择复制时附标识。 */
  @Prop aiMark: boolean = false;

  private blocks(): MdBlock[] {
    return parseMarkdown(this.text);
  }

  private headingSize(level: number): number {
    if (level <= 1) {
      return FontSize.H1;
    }
    if (level === 2) {
      return FontSize.H2;
    }
    if (level === 3) {
      return FontSize.H3;
    }
    return this.baseSize;
  }

  private openLink(href: string): void {
    openLinkOrCopy(getContext(this) as common.UIAbilityContext, href);
  }

  private spanWeight(s: InlineSpan, bold: boolean): FontWeight {
    if (bold || s.kind === SPAN_BOLD || s.kind === SPAN_BOLD_ITALIC) {
      return FontWeight.Medium;
    }
    return FontWeight.Normal;
  }

  private spanDecoration(s: InlineSpan): TextDecorationType {
    if (s.kind === SPAN_STRIKE) {
      return TextDecorationType.LineThrough;
    }
    if (s.kind === SPAN_LINK) {
      return TextDecorationType.Underline;
    }
    return TextDecorationType.None;
  }

  private spanColor(s: InlineSpan, muted: boolean): ResourceColor {
    if (s.kind === SPAN_LINK) {
      return $r('app.color.accent');
    }
    if (muted) {
      return $r('app.color.text_secondary');
    }
    return $r('app.color.text_primary');
  }

  @Builder
  inlineText(spans: InlineSpan[], size: number, bold: boolean, muted: boolean) {
    Text() {
      ForEach(spans, (s: InlineSpan, i: number) => {
        Span(s.text)
          .fontSize(s.kind === SPAN_CODE ? size - 1 : size)
          .fontWeight(this.spanWeight(s, bold))
          .fontStyle(s.kind === SPAN_ITALIC || s.kind === SPAN_BOLD_ITALIC ? FontStyle.Italic : FontStyle.Normal)
          .fontFamily(s.kind === SPAN_CODE ? MONO_FONT : SANS_FONT)
          .fontColor(this.spanColor(s, muted))
          .decoration({ type: this.spanDecoration(s), color: this.spanColor(s, muted) })
          .textBackgroundStyle({
            color: s.kind === SPAN_CODE ? $r('app.color.inline_code_bg') : Color.Transparent,
            radius: 4
          })
          .onClick(() => {
            if (s.kind === SPAN_LINK && s.href) {
              this.openLink(s.href);
            }
          })
      }, (s: InlineSpan, i: number) => `${i}:${s.kind}:${s.text}`)
    }
    .fontSize(size)
    .lineHeight(Math.round(size * 1.55))
    .fontColor(muted ? $r('app.color.text_secondary') : $r('app.color.text_primary'))
    .copyOption(CopyOptions.LocalDevice)
    .onCopy((value: string) => {
      if (this.aiMark) {
        remarkCopiedAiText(value);
      }
    })
    .width('100%')
  }

  @Builder
  blockView(b: MdBlock) {
    if (b.kind === BLOCK_HEADING) {
      Column() {
        this.inlineText(b.spans, this.headingSize(b.level), true, false)
      }
      .width('100%')
      .margin({ top: Space.S, bottom: Space.XS })
    } else if (b.kind === BLOCK_CODE) {
      CodeBlock({ code: b.text, lang: b.lang, collapsible: true })
    } else if (b.kind === BLOCK_TABLE) {
      MdTable({ source: b.text })
    } else if (b.kind === BLOCK_RULE) {
      Divider()
        .color($r('app.color.divider'))
        .margin({ top: Space.S, bottom: Space.S })
    } else if (b.kind === BLOCK_QUOTE) {
      Column() {
        this.inlineText(b.spans, this.baseSize, false, true)
      }
      .width('100%')
      .padding({ left: Space.M })
      .border({ width: { left: 3 }, color: $r('app.color.quote_bar') })
      .margin({ top: Space.XS, bottom: Space.XS })
    } else if (b.kind === BLOCK_LIST_ITEM) {
      Row() {
        if (b.checked >= 0) {
          Text(b.checked === 1 ? '☑' : '☐')
            .fontSize(this.baseSize)
            .fontColor(b.checked === 1 ? $r('app.color.success') : $r('app.color.text_tertiary'))
            .width(22)
        } else {
          Text(b.marker)
            .fontSize(this.baseSize)
            .fontColor($r('app.color.text_secondary'))
            .constraintSize({ minWidth: 18 })
            .padding({ right: Space.XS })
        }
        Column() {
          this.inlineText(b.spans, this.baseSize, false, false)
        }
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .padding({ left: b.level * 16 })
      .margin({ top: 2, bottom: 2 })
    } else {
      Column() {
        this.inlineText(b.spans, this.baseSize, false, false)
      }
      .width('100%')
      .margin({ top: Space.XS, bottom: Space.XS })
    }
  }

  build() {
    Column() {
      ForEach(this.blocks(), (b: MdBlock) => {
        this.blockView(b)
      }, (b: MdBlock) => `${b.key}:${b.text.length}:${b.text.substring(0, 24)}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
