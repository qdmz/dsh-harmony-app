/**
 * Markdown 表格：表头加粗、斑马底色，整表横向滚动，单元格宽度在 72–240vp 之间。
 */
import { BLOCK_TABLE, InlineSpan, MdBlock, parseInline, parseMarkdown, SPAN_BOLD, SPAN_BOLD_ITALIC, SPAN_CODE,
  SPAN_ITALIC, SPAN_LINK, SPAN_STRIKE } from '../common/Markdown';
import { FontSize, MONO_FONT, Radius, SANS_FONT, Space } from '../common/Design';

interface TableRow {
  cells: string[];
  header: boolean;
  key: string;
}

interface TableCell {
  text: string;
  key: string;
}

@Component
export struct MdTable {
  @Prop source: string = '';

  private rows(): TableRow[] {
    const blocks: MdBlock[] = parseMarkdown(this.source);
    const out: TableRow[] = [];
    if (blocks.length === 0 || blocks[0].kind !== BLOCK_TABLE) {
      return out;
    }
    const raw: string[][] = blocks[0].rows;
    let width: number = 0;
    for (const r of raw) {
      width = Math.max(width, r.length);
    }
    for (let i = 0; i < raw.length; i++) {
      const cells: string[] = raw[i].slice(0);
      while (cells.length < width) {
        cells.push('');
      }
      const row: TableRow = { cells: cells, header: i === 0, key: `${i}:${cells.join('|')}` };
      out.push(row);
    }
    return out;
  }

  private cellsOf(row: TableRow): TableCell[] {
    const out: TableCell[] = [];
    for (let i = 0; i < row.cells.length; i++) {
      const c: TableCell = { text: row.cells[i], key: `${i}:${row.cells[i]}` };
      out.push(c);
    }
    return out;
  }

  build() {
    Scroll() {
      Column() {
        ForEach(this.rows(), (row: TableRow, rowIndex: number) => {
          Row() {
            ForEach(this.cellsOf(row), (cell: TableCell) => {
              Text() {
                ForEach(parseInline(cell.text), (s: InlineSpan, si: number) => {
                  Span(s.text)
                    .fontWeight(row.header || s.kind === SPAN_BOLD || s.kind === SPAN_BOLD_ITALIC ?
                      FontWeight.Medium : FontWeight.Normal)
                    .fontStyle(s.kind === SPAN_ITALIC || s.kind === SPAN_BOLD_ITALIC ? FontStyle.Italic : FontStyle.Normal)
                    .fontFamily(s.kind === SPAN_CODE ? MONO_FONT : SANS_FONT)
                    .fontColor(s.kind === SPAN_LINK ? $r('app.color.accent') : $r('app.color.text_primary'))
                    .decoration({
                      type: s.kind === SPAN_STRIKE ? TextDecorationType.LineThrough : TextDecorationType.None
                    })
                }, (s: InlineSpan, si: number) => `${si}:${s.kind}:${s.text}`)
              }
              .fontSize(FontSize.COMPACT)
              .constraintSize({ minWidth: 72, maxWidth: 240 })
              .padding({ left: Space.S, right: Space.S, top: 6, bottom: 6 })
              .border({ width: { right: 0.5 }, color: $r('app.color.divider') })
            }, (cell: TableCell) => cell.key)
          }
          .alignItems(VerticalAlign.Top)
          .backgroundColor(row.header ? $r('app.color.bg_subtle') :
            (rowIndex % 2 === 0 ? $r('app.color.surface') : $r('app.color.bg_subtle')))
          .border({ width: { bottom: 0.5 }, color: $r('app.color.divider') })
        }, (row: TableRow) => row.key)
      }
      .alignItems(HorizontalAlign.Start)
      .border({ width: 0.5, color: $r('app.color.border'), radius: Radius.COMPACT })
      .clip(true)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .align(Alignment.TopStart)
    .margin({ top: Space.XS, bottom: Space.XS })
  }
}
