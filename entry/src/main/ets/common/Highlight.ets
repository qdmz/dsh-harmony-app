/**
 * 代码高亮（纯计算）：按语言族把代码切成 token，渲染层逐 token 上色。
 *
 * 只做「够看」的词法级高亮：关键字、字符串、注释、数字、类型名（首字母大写的标识符）。
 * 超长代码只高亮前 HIGHLIGHT_MAX_CHARS 个字符，余下按普通文本，避免大文件预览卡顿。
 */

export const TOKEN_PLAIN: number = 0;
export const TOKEN_KEYWORD: number = 1;
export const TOKEN_STRING: number = 2;
export const TOKEN_COMMENT: number = 3;
export const TOKEN_NUMBER: number = 4;
export const TOKEN_TYPE: number = 5;
export const TOKEN_DIFF_ADD: number = 6;
export const TOKEN_DIFF_DEL: number = 7;
export const TOKEN_DIFF_HUNK: number = 8;

export interface CodeToken {
  kind: number;
  text: string;
}

export const HIGHLIGHT_MAX_CHARS: number = 30000;

const C_LIKE_KEYWORDS: string[] = [
  'abstract', 'as', 'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue', 'default',
  'defer', 'delete', 'do', 'else', 'enum', 'export', 'extends', 'false', 'final', 'finally', 'fn', 'for',
  'func', 'function', 'go', 'if', 'impl', 'implements', 'import', 'in', 'instanceof', 'interface', 'let',
  'match', 'mod', 'mut', 'namespace', 'new', 'nil', 'null', 'override', 'package', 'private', 'protected',
  'pub', 'public', 'readonly', 'return', 'self', 'static', 'struct', 'super', 'switch', 'this', 'throw',
  'throws', 'trait', 'true', 'try', 'type', 'typeof', 'undefined', 'use', 'var', 'void', 'while', 'yield',
  'int', 'long', 'char', 'float', 'double', 'bool', 'boolean', 'string', 'number', 'unsigned', 'sizeof',
  'struct', 'typedef', 'include', 'define', 'auto', 'where', 'loop', 'chan', 'range', 'select', 'map'
];

const HASH_KEYWORDS: string[] = [
  'and', 'as', 'assert', 'async', 'await', 'break', 'class', 'continue', 'def', 'del', 'elif', 'else',
  'except', 'False', 'finally', 'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'None',
  'nonlocal', 'not', 'or', 'pass', 'raise', 'return', 'True', 'try', 'while', 'with', 'yield', 'self',
  'then', 'fi', 'do', 'done', 'esac', 'case', 'function', 'local', 'export', 'echo', 'end', 'begin',
  'module', 'require', 'unless', 'until', 'elsif', 'true', 'false', 'null', 'nil'
];

const SQL_KEYWORDS: string[] = [
  'select', 'from', 'where', 'insert', 'into', 'values', 'update', 'set', 'delete', 'create', 'table',
  'drop', 'alter', 'index', 'join', 'left', 'right', 'inner', 'outer', 'on', 'group', 'by', 'order',
  'having', 'limit', 'offset', 'and', 'or', 'not', 'null', 'as', 'distinct', 'union', 'primary', 'key'
];

/** 语言名 → 注释风格：'c'（// 与 /* *\/）、'hash'（#）、'sql'（--）、'none'。 */
function commentStyleOf(lang: string): string {
  const hash: string[] = ['py', 'python', 'sh', 'bash', 'zsh', 'shell', 'yaml', 'yml', 'toml', 'rb', 'ruby',
    'r', 'perl', 'pl', 'ini', 'conf', 'dockerfile', 'makefile', 'cmake', 'ps1', 'powershell', 'pwsh'];
  if (hash.indexOf(lang) >= 0) {
    return 'hash';
  }
  if (lang === 'sql') {
    return 'sql';
  }
  if (lang === 'json' || lang === 'md' || lang === 'markdown' || lang === 'text' || lang === 'txt' ||
    lang === 'csv' || lang === 'log') {
    return 'none';
  }
  return 'c';
}

function keywordsOf(lang: string): string[] {
  const style: string = commentStyleOf(lang);
  if (style === 'hash') {
    return HASH_KEYWORDS;
  }
  if (style === 'sql') {
    return SQL_KEYWORDS;
  }
  if (lang === 'json') {
    return ['true', 'false', 'null'];
  }
  return C_LIKE_KEYWORDS;
}

function isIdentStart(ch: string): boolean {
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_' || ch === '$';
}

function isIdentPart(ch: string): boolean {
  return isIdentStart(ch) || (ch >= '0' && ch <= '9');
}

function isDigitChar(ch: string): boolean {
  return ch >= '0' && ch <= '9';
}

/** 文件名 → 高亮语言（扩展名）。 */
export function langOfPath(path: string): string {
  const slash: number = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
  const name: string = path.substring(slash + 1).toLowerCase();
  if (name === 'dockerfile' || name === 'makefile') {
    return name;
  }
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return '';
  }
  const ext: string = name.substring(dot + 1);
  if (ext === 'ets') {
    return 'ts';
  }
  return ext;
}

/** diff/patch：按行着色，不做词法。 */
function tokenizeDiff(code: string): CodeToken[] {
  const out: CodeToken[] = [];
  const lines: string[] = code.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    let kind: number = TOKEN_PLAIN;
    if (line.startsWith('+++') || line.startsWith('---')) {
      kind = TOKEN_DIFF_HUNK;
    } else if (line.startsWith('@@')) {
      kind = TOKEN_DIFF_HUNK;
    } else if (line.startsWith('+')) {
      kind = TOKEN_DIFF_ADD;
    } else if (line.startsWith('-')) {
      kind = TOKEN_DIFF_DEL;
    }
    const t: CodeToken = { kind: kind, text: i < lines.length - 1 ? line + '\n' : line };
    out.push(t);
  }
  return out;
}

/** 把代码切成 token。相邻同类 token 会合并，减少渲染节点数。 */
export function tokenize(code: string, langRaw: string): CodeToken[] {
  const lang: string = langRaw.toLowerCase();
  if (lang === 'diff' || lang === 'patch') {
    return tokenizeDiff(code);
  }
  const head: string = code.length > HIGHLIGHT_MAX_CHARS ? code.substring(0, HIGHLIGHT_MAX_CHARS) : code;
  const tail: string = code.length > HIGHLIGHT_MAX_CHARS ? code.substring(HIGHLIGHT_MAX_CHARS) : '';
  const style: string = commentStyleOf(lang);
  const keywords: Set<string> = new Set<string>(keywordsOf(lang));
  const caseInsensitive: boolean = style === 'sql';
  const out: CodeToken[] = [];
  const push = (kind: number, text: string): void => {
    if (text.length === 0) {
      return;
    }
    const last: CodeToken | undefined = out.length > 0 ? out[out.length - 1] : undefined;
    if (last !== undefined && last.kind === kind) {
      last.text += text;
    } else {
      const t: CodeToken = { kind: kind, text: text };
      out.push(t);
    }
  };
  let i: number = 0;
  const n: number = head.length;
  while (i < n) {
    const ch: string = head.charAt(i);
    // 注释
    if (style === 'c' && ch === '/' && i + 1 < n && head.charAt(i + 1) === '/') {
      let end: number = head.indexOf('\n', i);
      end = end < 0 ? n : end;
      push(TOKEN_COMMENT, head.substring(i, end));
      i = end;
      continue;
    }
    if (style === 'c' && ch === '/' && i + 1 < n && head.charAt(i + 1) === '*') {
      let end: number = head.indexOf('*/', i + 2);
      end = end < 0 ? n : end + 2;
      push(TOKEN_COMMENT, head.substring(i, end));
      i = end;
      continue;
    }
    if (style === 'hash' && ch === '#') {
      let end: number = head.indexOf('\n', i);
      end = end < 0 ? n : end;
      push(TOKEN_COMMENT, head.substring(i, end));
      i = end;
      continue;
    }
    if (style === 'sql' && ch === '-' && i + 1 < n && head.charAt(i + 1) === '-') {
      let end: number = head.indexOf('\n', i);
      end = end < 0 ? n : end;
      push(TOKEN_COMMENT, head.substring(i, end));
      i = end;
      continue;
    }
    // 字符串
    if (ch === '"' || ch === '\'' || ch === '`') {
      let j: number = i + 1;
      while (j < n) {
        const c: string = head.charAt(j);
        if (c === '\\') {
          j += 2;
          continue;
        }
        if (c === ch) {
          j++;
          break;
        }
        if (c === '\n' && ch !== '`') {
          break;
        }
        j++;
      }
      const end: number = Math.min(j, n);
      push(TOKEN_STRING, head.substring(i, end));
      i = end;
      continue;
    }
    // 数字
    if (isDigitChar(ch) && (i === 0 || !isIdentPart(head.charAt(i - 1)))) {
      let j: number = i + 1;
      while (j < n && (isIdentPart(head.charAt(j)) || head.charAt(j) === '.')) {
        j++;
      }
      push(TOKEN_NUMBER, head.substring(i, j));
      i = j;
      continue;
    }
    // 标识符 / 关键字
    if (isIdentStart(ch)) {
      let j: number = i + 1;
      while (j < n && isIdentPart(head.charAt(j))) {
        j++;
      }
      const word: string = head.substring(i, j);
      const probe: string = caseInsensitive ? word.toLowerCase() : word;
      if (keywords.has(probe)) {
        push(TOKEN_KEYWORD, word);
      } else if (ch >= 'A' && ch <= 'Z' && word.length > 1 && style !== 'none') {
        push(TOKEN_TYPE, word);
      } else {
        push(TOKEN_PLAIN, word);
      }
      i = j;
      continue;
    }
    push(TOKEN_PLAIN, ch);
    i++;
  }
  push(TOKEN_PLAIN, tail);
  return out;
}
