/**
 * 代码块：语言标签 + 复制 + 横向滚动的高亮正文；超过 COLLAPSED_LINES 行默认折叠。
 * diff / patch 语言按行着色（新增绿、删除红、hunk 灰）。
 */
import { CodeToken, TOKEN_COMMENT, TOKEN_DIFF_ADD, TOKEN_DIFF_DEL, TOKEN_DIFF_HUNK, TOKEN_KEYWORD, TOKEN_NUMBER,
  TOKEN_STRING, TOKEN_TYPE, tokenize } from '../common/Highlight';
import { FontSize, MONO_FONT, Radius, Space } from '../common/Design';
import { copyText } from '../common/Util';
import { T, TF } from '../common/I18n';

const COLLAPSED_LINES: number = 24;

interface KeyedToken {
  token: CodeToken;
  key: string;
}

@Component
export struct CodeBlock {
  @Prop code: string = '';
  @Prop lang: string = '';
  /** 文件预览里不折叠（整页就是这段代码）。 */
  @Prop collapsible: boolean = true;
  @State expanded: boolean = false;

  private lineCount(): number {
    let n: number = 1;
    for (let i = 0; i < this.code.length; i++) {
      if (this.code.charCodeAt(i) === 10) {
        n++;
      }
    }
    return n;
  }

  private visibleCode(): string {
    if (!this.collapsible || this.expanded || this.lineCount() <= COLLAPSED_LINES) {
      return this.code;
    }
    return this.code.split('\n').slice(0, COLLAPSED_LINES).join('\n');
  }

  private tokens(): KeyedToken[] {
    const list: CodeToken[] = tokenize(this.visibleCode(), this.lang);
    const out: KeyedToken[] = [];
    for (let i = 0; i < list.length; i++) {
      const k: KeyedToken = { token: list[i], key: `${i}:${list[i].kind}:${list[i].text.length}` };
      out.push(k);
    }
    return out;
  }

  private colorOf(kind: number): ResourceColor {
    if (kind === TOKEN_KEYWORD) {
      return $r('app.color.code_keyword');
    }
    if (kind === TOKEN_STRING) {
      return $r('app.color.code_string');
    }
    if (kind === TOKEN_COMMENT) {
      return $r('app.color.code_comment');
    }
    if (kind === TOKEN_NUMBER) {
      return $r('app.color.code_number');
    }
    if (kind === TOKEN_TYPE) {
      return $r('app.color.code_type');
    }
    if (kind === TOKEN_DIFF_ADD) {
      return $r('app.color.diff_add_text');
    }
    if (kind === TOKEN_DIFF_DEL) {
      return $r('app.color.diff_del_text');
    }
    if (kind === TOKEN_DIFF_HUNK) {
      return $r('app.color.diff_hunk_text');
    }
    return $r('app.color.text_primary');
  }

  build() {
    Column() {
      Row() {
        Text(this.lang ? this.lang : 'code')
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
        Text(T('copy'))
          .fontSize(FontSize.CAPTION)
          .fontColor($r('app.color.accent'))
          .padding({ left: Space.S, right: Space.S, top: Space.XS, bottom: Space.XS })
          .onClick(() => {
            copyText(this.code, T('code_copied'));
          })
      }
      .width('100%')
      .padding({ left: Space.M, right: Space.XS, top: Space.XS })

      Scroll() {
        Text() {
          ForEach(this.tokens(), (t: KeyedToken) => {
            Span(t.token.text)
              .fontColor(this.colorOf(t.token.kind))
              .fontStyle(t.token.kind === TOKEN_COMMENT ? FontStyle.Italic : FontStyle.Normal)
          }, (t: KeyedToken) => t.key)
        }
        .fontFamily(MONO_FONT)
        .fontSize(FontSize.CODE)
        .lineHeight(19)
        .copyOption(CopyOptions.LocalDevice)
        .padding({ left: Space.M, right: Space.M, top: Space.XS, bottom: Space.S })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .align(Alignment.TopStart)

      if (this.collapsible && this.lineCount() > COLLAPSED_LINES) {
        Text(this.expanded ? T('collapse') : TF('expand_all_lines', this.lineCount()))
          .fontSize(FontSize.SECTION)
          .fontColor($r('app.color.accent'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: Space.S, bottom: Space.S })
          .onClick(() => {
            this.expanded = !this.expanded;
          })
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.code_bg'))
    .border({ width: 0.5, color: $r('app.color.code_border'), radius: Radius.COMPACT })
    .clip(true)
    .margin({ top: Space.XS, bottom: Space.XS })
  }
}
