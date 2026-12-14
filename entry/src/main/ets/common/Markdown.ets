/**
 * 轻量 Markdown 解析（纯计算，无 UI 依赖），供消息渲染与文件预览共用。
 *
 * 覆盖：ATX 标题、段落、围栏代码块（``` / ~~~，带语言）、引用、无序/有序/任务列表
 * （按缩进分层）、表格（GFM 管道表）、分隔线；行内：粗体、斜体、粗斜体、删除线、
 * 行内代码、链接 [文字](地址)、裸 http(s) 链接。
 *
 * 流式输出时文本可能停在半截：未闭合的围栏代码块按「代码块直到文末」处理，
 * 未闭合的行内标记按普通文本处理，不会吞字。
 *
 * ArkTS 严格模式：不用正则字面量、不用解构、对象一律落到已声明的接口上。
 */

export const SPAN_TEXT: number = 0;
export const SPAN_BOLD: number = 1;
export const SPAN_ITALIC: number = 2;
export const SPAN_BOLD_ITALIC: number = 3;
export const SPAN_CODE: number = 4;
export const SPAN_LINK: number = 5;
export const SPAN_STRIKE: number = 6;

export interface InlineSpan {
  kind: number;
  text: string;
  href: string;
}

export const BLOCK_PARAGRAPH: string = 'p';
export const BLOCK_HEADING: string = 'h';
export const BLOCK_CODE: string = 'code';
export const BLOCK_QUOTE: string = 'quote';
export const BLOCK_LIST_ITEM: string = 'li';
export const BLOCK_TABLE: string = 'table';
export const BLOCK_RULE: string = 'hr';

export interface MdBlock {
  kind: string;
  /** 标题级别（1-6）；列表项的缩进层级（0 起）。 */
  level: number;
  /** 原文（代码块正文、段落原文）。 */
  text: string;
  /** 代码块语言。 */
  lang: string;
  /** 段落/标题/引用/列表项的行内片段。 */
  spans: InlineSpan[];
  /** 表格：第一行是表头。 */
  rows: string[][];
  /** 列表项的符号：'•'、'1.'；任务项为空串。 */
  marker: string;
  /** 任务项：-1 不是任务；0 未完成；1 已完成。 */
  checked: number;
  /** ForEach 的稳定键。 */
  key: string;
}

function makeBlock(kind: string, index: number): MdBlock {
  const b: MdBlock = {
    kind: kind,
    level: 0,
    text: '',
    lang: '',
    spans: [],
    rows: [],
    marker: '',
    checked: -1,
    key: ''
  };
  b.key = `${index}-${kind}`;
  return b;
}

function makeSpan(kind: number, text: string, href: string): InlineSpan {
  const s: InlineSpan = { kind: kind, text: text, href: href };
  return s;
}

function isSpace(ch: string): boolean {
  return ch === ' ' || ch === '\t';
}

function leadingSpaces(line: string): number {
  let n: number = 0;
  for (let i = 0; i < line.length; i++) {
    const ch: string = line.charAt(i);
    if (ch === ' ') {
      n += 1;
    } else if (ch === '\t') {
      n += 4;
    } else {
      break;
    }
  }
  return n;
}

function isDigit(ch: string): boolean {
  return ch >= '0' && ch <= '9';
}

function fenceOf(line: string): string {
  const t: string = line.trim();
  if (t.startsWith('```')) {
    return '```';
  }
  if (t.startsWith('~~~')) {
    return '~~~';
  }
  return '';
}

function isRule(line: string): boolean {
  const t: string = line.trim();
  if (t.length < 3) {
    return false;
  }
  const c: string = t.charAt(0);
  if (c !== '-' && c !== '*' && c !== '_') {
    return false;
  }
  for (let i = 0; i < t.length; i++) {
    const ch: string = t.charAt(i);
    if (ch !== c && !isSpace(ch)) {
      return false;
    }
  }
  return true;
}

function headingLevel(line: string): number {
  let n: number = 0;
  while (n < line.length && n < 7 && line.charAt(n) === '#') {
    n++;
  }
  if (n === 0 || n > 6) {
    return 0;
  }
  if (line.length === n || isSpace(line.charAt(n))) {
    return n;
  }
  return 0;
}

/** 列表项识别：返回 [标记, 正文起点]；不是列表项时标记为空串。 */
interface ListMatch {
  marker: string;
  start: number;
}

function listItemOf(line: string): ListMatch {
  const indent: number = line.length - line.trimStart().length;
  const t: string = line.substring(indent);
  const none: ListMatch = { marker: '', start: 0 };
  if (t.length >= 2 && (t.charAt(0) === '-' || t.charAt(0) === '*' || t.charAt(0) === '+') && isSpace(t.charAt(1))) {
    const m: ListMatch = { marker: '•', start: indent + 2 };
    return m;
  }
  let i: number = 0;
  while (i < t.length && i < 9 && isDigit(t.charAt(i))) {
    i++;
  }
  if (i > 0 && i + 1 < t.length && (t.charAt(i) === '.' || t.charAt(i) === ')') && isSpace(t.charAt(i + 1))) {
    const m: ListMatch = { marker: t.substring(0, i) + '.', start: indent + i + 2 };
    return m;
  }
  return none;
}

function splitTableRow(line: string): string[] {
  let t: string = line.trim();
  if (t.startsWith('|')) {
    t = t.substring(1);
  }
  if (t.endsWith('|') && !t.endsWith('\\|')) {
    t = t.substring(0, t.length - 1);
  }
  const cells: string[] = [];
  let cur: string = '';
  for (let i = 0; i < t.length; i++) {
    const ch: string = t.charAt(i);
    if (ch === '\\' && i + 1 < t.length && t.charAt(i + 1) === '|') {
      cur += '|';
      i++;
    } else if (ch === '|') {
      cells.push(cur.trim());
      cur = '';
    } else {
      cur += ch;
    }
  }
  cells.push(cur.trim());
  return cells;
}

function isTableSeparator(line: string): boolean {
  const t: string = line.trim();
  if (t.indexOf('-') < 0 || t.indexOf('|') < 0) {
    return false;
  }
  const cells: string[] = splitTableRow(t);
  if (cells.length === 0) {
    return false;
  }
  for (const c of cells) {
    if (c.length === 0) {
      return false;
    }
    for (let i = 0; i < c.length; i++) {
      const ch: string = c.charAt(i);
      if (ch !== '-' && ch !== ':' && !isSpace(ch)) {
        return false;
      }
    }
  }
  return true;
}

function isBlockStart(line: string): boolean {
  if (line.trim().length === 0) {
    return true;
  }
  if (fenceOf(line) !== '' || headingLevel(line.trimStart()) > 0 || isRule(line)) {
    return true;
  }
  if (line.trimStart().startsWith('>')) {
    return true;
  }
  return listItemOf(line).marker !== '';
}

/** 解析整段 Markdown 为块列表。 */
export function parseMarkdown(src: string): MdBlock[] {
  const blocks: MdBlock[] = [];
  if (!src) {
    return blocks;
  }
  const lines: string[] = src.split('\r\n').join('\n').split('\n');
  let i: number = 0;
  while (i < lines.length) {
    const line: string = lines[i];
    if (line.trim().length === 0) {
      i++;
      continue;
    }
    // 围栏代码块
    const fence: string = fenceOf(line);
    if (fence !== '') {
      const b: MdBlock = makeBlock(BLOCK_CODE, blocks.length);
      b.lang = line.trim().substring(3).trim().split(' ')[0].toLowerCase();
      const body: string[] = [];
      i++;
      while (i < lines.length && !lines[i].trim().startsWith(fence)) {
        body.push(lines[i]);
        i++;
      }
      i++; // 跳过收尾围栏（流式半截时越界也无妨）
      b.text = body.join('\n');
      blocks.push(b);
      continue;
    }
    const trimmedStart: string = line.trimStart();
    // 标题
    const hl: number = headingLevel(trimmedStart);
    if (hl > 0) {
      const b: MdBlock = makeBlock(BLOCK_HEADING, blocks.length);
      b.level = hl;
      b.text = trimmedStart.substring(hl).trim();
      b.spans = parseInline(b.text);
      blocks.push(b);
      i++;
      continue;
    }
    // 分隔线
    if (isRule(line)) {
      blocks.push(makeBlock(BLOCK_RULE, blocks.length));
      i++;
      continue;
    }
    // 引用：连续以 > 开头的行合并
    if (trimmedStart.startsWith('>')) {
      const body: string[] = [];
      while (i < lines.length && lines[i].trimStart().startsWith('>')) {
        let t: string = lines[i].trimStart().substring(1);
        if (t.startsWith(' ')) {
          t = t.substring(1);
        }
        body.push(t);
        i++;
      }
      const b: MdBlock = makeBlock(BLOCK_QUOTE, blocks.length);
      b.text = body.join('\n');
      b.spans = parseInline(b.text);
      blocks.push(b);
      continue;
    }
    // 表格：当前行含 |，下一行是分隔行
    if (line.indexOf('|') >= 0 && i + 1 < lines.length && isTableSeparator(lines[i + 1])) {
      const b: MdBlock = makeBlock(BLOCK_TABLE, blocks.length);
      const raw: string[] = [line, lines[i + 1]];
      b.rows.push(splitTableRow(line));
      i += 2;
      while (i < lines.length && lines[i].indexOf('|') >= 0 && lines[i].trim().length > 0) {
        b.rows.push(splitTableRow(lines[i]));
        raw.push(lines[i]);
        i++;
      }
      b.text = raw.join('\n');
      blocks.push(b);
      continue;
    }
    // 列表项（每项一块，缩进决定层级；续行并进当前项）
    const lm: ListMatch = listItemOf(line);
    if (lm.marker !== '') {
      const b: MdBlock = makeBlock(BLOCK_LIST_ITEM, blocks.length);
      b.level = Math.min(4, Math.floor(leadingSpaces(line) / 2));
      b.marker = lm.marker;
      let body: string = line.substring(lm.start);
      if (body.startsWith('[ ] ')) {
        b.checked = 0;
        b.marker = '';
        body = body.substring(4);
      } else if (body.startsWith('[x] ') || body.startsWith('[X] ')) {
        b.checked = 1;
        b.marker = '';
        body = body.substring(4);
      }
      i++;
      while (i < lines.length && lines[i].trim().length > 0 && !isBlockStart(lines[i]) &&
        leadingSpaces(lines[i]) > 0) {
        body += '\n' + lines[i].trim();
        i++;
      }
      b.text = body;
      b.spans = parseInline(body);
      blocks.push(b);
      continue;
    }
    // 段落：连续非空、非块起点的行
    const para: string[] = [line];
    i++;
    while (i < lines.length && !isBlockStart(lines[i]) &&
      !(lines[i].indexOf('|') >= 0 && i + 1 < lines.length && isTableSeparator(lines[i + 1]))) {
      para.push(lines[i]);
      i++;
    }
    const b: MdBlock = makeBlock(BLOCK_PARAGRAPH, blocks.length);
    b.text = para.join('\n');
    b.spans = parseInline(b.text);
    blocks.push(b);
  }
  return blocks;
}

function findClose(text: string, marker: string, from: number): number {
  const at: number = text.indexOf(marker, from);
  if (at < 0) {
    return -1;
  }
  // 收尾标记前不能是空白（避免把「a * b * c」当斜体）
  if (at > from && isSpace(text.charAt(at - 1))) {
    return -1;
  }
  return at;
}

function isUrlChar(ch: string): boolean {
  if (ch.length === 0) {
    return false;
  }
  if (isSpace(ch) || ch === '\n' || ch === '<' || ch === '>' || ch === '"' || ch === '）' || ch === '，' ||
    ch === '。' || ch === '】' || ch === '、') {
    return false;
  }
  return ch.charCodeAt(0) < 0x2e80;
}

/** 行内解析：线性扫描，一层标记（标记内部按纯文本，不做嵌套）。 */
export function parseInline(text: string): InlineSpan[] {
  const out: InlineSpan[] = [];
  let buf: string = '';
  const flush = (): void => {
    if (buf.length > 0) {
      out.push(makeSpan(SPAN_TEXT, buf, ''));
      buf = '';
    }
  };
  let i: number = 0;
  while (i < text.length) {
    const ch: string = text.charAt(i);
    // 转义
    if (ch === '\\' && i + 1 < text.length && '\\`*_~[]()#|'.indexOf(text.charAt(i + 1)) >= 0) {
      buf += text.charAt(i + 1);
      i += 2;
      continue;
    }
    // 行内代码
    if (ch === '`') {
      let ticks: number = 1;
      while (i + ticks < text.length && text.charAt(i + ticks) === '`') {
        ticks++;
      }
      const marker: string = '`'.repeat(ticks);
      const end: number = text.indexOf(marker, i + ticks);
      if (end > i + ticks - 1) {
        flush();
        out.push(makeSpan(SPAN_CODE, text.substring(i + ticks, end).trim(), ''));
        i = end + ticks;
        continue;
      }
    }
    // 粗斜体 / 粗体 / 斜体
    if (ch === '*' || ch === '_') {
      const triple: string = ch + ch + ch;
      const double: string = ch + ch;
      const prev: string = i > 0 ? text.charAt(i - 1) : ' ';
      // 下划线只在词边界生效（snake_case 不能被当斜体）
      const boundaryOk: boolean = ch === '*' || isSpace(prev) || prev === '\n' || '(（[“"'.indexOf(prev) >= 0;
      if (boundaryOk && text.startsWith(triple, i) && i + 3 < text.length && !isSpace(text.charAt(i + 3))) {
        const end: number = findClose(text, triple, i + 3);
        if (end > i + 3) {
          flush();
          out.push(makeSpan(SPAN_BOLD_ITALIC, text.substring(i + 3, end), ''));
          i = end + 3;
          continue;
        }
      }
      if (boundaryOk && text.startsWith(double, i) && i + 2 < text.length && !isSpace(text.charAt(i + 2))) {
        const end: number = findClose(text, double, i + 2);
        if (end > i + 2) {
          flush();
          out.push(makeSpan(SPAN_BOLD, text.substring(i + 2, end), ''));
          i = end + 2;
          continue;
        }
      }
      if (boundaryOk && i + 1 < text.length && !isSpace(text.charAt(i + 1)) && text.charAt(i + 1) !== ch) {
        const end: number = findClose(text, ch, i + 1);
        const nl: number = text.indexOf('\n', i + 1);
        if (end > i + 1 && (nl < 0 || end < nl)) {
          flush();
          out.push(makeSpan(SPAN_ITALIC, text.substring(i + 1, end), ''));
          i = end + 1;
          continue;
        }
      }
    }
    // 删除线
    if (ch === '~' && text.startsWith('~~', i)) {
      const end: number = text.indexOf('~~', i + 2);
      if (end > i + 2) {
        flush();
        out.push(makeSpan(SPAN_STRIKE, text.substring(i + 2, end), ''));
        i = end + 2;
        continue;
      }
    }
    // 链接 [文字](地址)
    if (ch === '[') {
      const close: number = text.indexOf('](', i + 1);
      const nl: number = text.indexOf('\n', i + 1);
      if (close > i && (nl < 0 || close < nl)) {
        const end: number = text.indexOf(')', close + 2);
        if (end > close + 2) {
          flush();
          const label: string = text.substring(i + 1, close);
          let href: string = text.substring(close + 2, end).trim();
          const sp: number = href.indexOf(' ');
          if (sp > 0) {
            href = href.substring(0, sp);
          }
          out.push(makeSpan(SPAN_LINK, label.length > 0 ? label : href, href));
          i = end + 1;
          continue;
        }
      }
    }
    // 裸链接
    if (ch === 'h' && (text.startsWith('http://', i) || text.startsWith('https://', i))) {
      let end: number = i;
      while (end < text.length && isUrlChar(text.charAt(end))) {
        end++;
      }
      // 句尾标点不算进链接
      while (end > i && '.,;:!?)'.indexOf(text.charAt(end - 1)) >= 0) {
        end--;
      }
      if (end > i + 8) {
        flush();
        const url: string = text.substring(i, end);
        out.push(makeSpan(SPAN_LINK, url, url));
        i = end;
        continue;
      }
    }
    buf += ch;
    i++;
  }
  flush();
  return out;
}

/** 纯文本预览（列表摘要用）：去掉常见 Markdown 标记。 */
export function markdownToPlain(src: string): string {
  const blocks: MdBlock[] = parseMarkdown(src);
  const parts: string[] = [];
  for (const b of blocks) {
    if (b.kind === BLOCK_CODE) {
      parts.push(b.text);
    } else if (b.kind === BLOCK_TABLE) {
      for (const r of b.rows) {
        parts.push(r.join(' '));
      }
    } else if (b.kind !== BLOCK_RULE) {
      const t: string[] = [];
      for (const s of b.spans) {
        t.push(s.text);
      }
      parts.push(t.join(''));
    }
  }
  return parts.join('\n');
}
