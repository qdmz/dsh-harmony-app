/**
 * AI 生成合成内容标识（1.1.1 合规补丁；依据《人工智能生成合成内容标识办法》与 GB 45438—2025）。
 *
 *  - 显式标识：界面上每条 AI 内容旁持续显示「AI 生成」小标签（components/Ui.ets AiTag）。
 *  - 复制 / 分享：AI 回复、整段对话、AI 摘要等被复制时，末尾自动附「（内容由 AI 生成）」/「(AI-generated)」，
 *    已带标识的不重复追加（withAiMark）。
 *  - 保存到文件：能写注释 / 声明行的文本格式，在文件开头加一行 AI 生成声明（stampTextFile，
 *    保留 BOM、脚本 shebang、XML 声明、HTML DOCTYPE 在最前）；JSON/CSV 等加行会破坏格式的、
 *    图片等二进制的，返回 null，由调用处在保存前弹提示（aiSaveNeedsNotice）。
 *
 * 纯函数（除 *Ui 便捷函数读当前界面语言），Node 单测直接覆盖（harmony-test：testai）。
 */
import { isEnglish } from './I18n';

export const AI_MARK_ZH: string = '（内容由 AI 生成）';
export const AI_MARK_EN: string = '(AI-generated)';
/** 文件声明行正文（不含注释符号）。 */
export const AI_FILE_NOTICE_ZH: string = '本文件内容由 AI 生成（经 DSH 移动端导出），请自行甄别，勿删除本标识。';
export const AI_FILE_NOTICE_EN: string = 'This file was AI-generated (exported from DSH Mobile). Please verify it and keep this label.';

export function aiMark(en: boolean): string {
  return en ? AI_MARK_EN : AI_MARK_ZH;
}

function trimEnd(text: string): string {
  let end: number = text.length;
  while (end > 0) {
    const c: string = text.charAt(end - 1);
    if (c !== ' ' && c !== '\n' && c !== '\r' && c !== '\t' && c !== '\u3000') {
      break;
    }
    end--;
  }
  return text.substring(0, end);
}

/** 末尾是否已带任一语言的复制标识（容忍末尾空白）。 */
export function hasAiMark(text: string): boolean {
  const t: string = trimEnd(text);
  return t.endsWith(AI_MARK_ZH) || t.endsWith(AI_MARK_EN);
}

/** 复制 / 分享 AI 内容：末尾空一行附标识；空文本原样返回；已带标识不重复。 */
export function withAiMark(text: string, en: boolean): string {
  if (!text || !text.trim()) {
    return text;
  }
  const t: string = trimEnd(text);
  if (hasAiMark(t)) {
    return t;
  }
  return t + '\n\n' + aiMark(en);
}

/** 按当前界面语言附标识。 */
export function withAiMarkUi(text: string): string {
  return withAiMark(text, isEnglish());
}

/* ── 保存到文件 ─────────────────────────────────────────── */

const HASH_EXT: string[] = ['py', 'sh', 'bash', 'zsh', 'fish', 'rb', 'pl', 'r', 'yaml', 'yml', 'toml', 'conf', 'cfg',
  'ini', 'env', 'properties', 'ps1', 'mk', 'cmake', 'tf', 'nix', 'gitignore', 'dockerignore'];
const HASH_NAMES: string[] = ['dockerfile', 'makefile', 'gemfile', 'rakefile', 'procfile', 'vagrantfile'];
const SLASH_EXT: string[] = ['js', 'mjs', 'cjs', 'ts', 'mts', 'cts', 'jsx', 'tsx', 'ets', 'java', 'kt', 'kts', 'c', 'h',
  'cc', 'cpp', 'cxx', 'hpp', 'hh', 'cs', 'go', 'rs', 'swift', 'scala', 'dart', 'groovy', 'gradle', 'proto', 'zig',
  'v', 'sol', 'json5', 'jsonc'];
const BLOCK_EXT: string[] = ['css', 'scss', 'less'];
const XML_EXT: string[] = ['html', 'htm', 'xhtml', 'xml', 'svg', 'vue', 'svelte', 'plist', 'xsl', 'xaml'];
const DASH_EXT: string[] = ['sql', 'lua', 'hs', 'elm', 'ada'];
const PERCENT_EXT: string[] = ['tex', 'sty', 'cls', 'm', 'erl'];
const SEMI_EXT: string[] = ['asm', 's', 'clj', 'cljs', 'el', 'lisp', 'scm'];
const PLAIN_EXT: string[] = ['txt', 'text', 'log', 'rst', 'adoc', 'org', ''];
const MD_EXT: string[] = ['md', 'markdown', 'mdx'];

/** 文件名小写扩展名（无扩展名返回 ''）。 */
export function extOf(name: string): string {
  const base: string = name.split('/').pop() as string;
  const i: number = base.lastIndexOf('.');
  if (i <= 0 || i === base.length - 1) {
    return '';
  }
  return base.substring(i + 1).toLowerCase();
}

/**
 * 这种文件能写什么样的声明行：返回整行（不含换行），不能写返回 null。
 * 不能写：JSON/CSV/TSV/JSONL/ipynb 等严格格式、PHP（<?php 必须在最前）、未知扩展名（可能是二进制）。
 */
export function aiHeaderLine(name: string, en: boolean): string | null {
  const notice: string = en ? AI_FILE_NOTICE_EN : AI_FILE_NOTICE_ZH;
  const tag: string = en ? '[AI-generated] ' : '【AI 生成】';
  const base: string = (name.split('/').pop() as string).toLowerCase();
  const ext: string = extOf(base);
  if (HASH_NAMES.indexOf(base) >= 0 || HASH_EXT.indexOf(ext) >= 0 || (base.startsWith('.') && HASH_EXT.indexOf(base.substring(1)) >= 0)) {
    return '# ' + tag + notice;
  }
  if (SLASH_EXT.indexOf(ext) >= 0) {
    return '// ' + tag + notice;
  }
  if (BLOCK_EXT.indexOf(ext) >= 0) {
    return '/* ' + tag + notice + ' */';
  }
  if (XML_EXT.indexOf(ext) >= 0) {
    return '<!-- ' + tag + notice + ' -->';
  }
  if (DASH_EXT.indexOf(ext) >= 0) {
    return '-- ' + tag + notice;
  }
  if (PERCENT_EXT.indexOf(ext) >= 0) {
    return '% ' + tag + notice;
  }
  if (SEMI_EXT.indexOf(ext) >= 0) {
    return '; ' + tag + notice;
  }
  if (MD_EXT.indexOf(ext) >= 0) {
    return '> ' + tag + notice;
  }
  if (PLAIN_EXT.indexOf(ext) >= 0) {
    return tag + notice;
  }
  return null;
}

/** 文本里是否已有声明行（重复保存不叠加）。 */
export function hasAiHeader(text: string): boolean {
  const head: string = text.substring(0, 600);
  return head.indexOf(AI_FILE_NOTICE_ZH) >= 0 || head.indexOf(AI_FILE_NOTICE_EN) >= 0;
}

/** 看起来像文本（无 NUL、解码后替换字符很少）。字节解码交给调用处。 */
export function looksLikeText(decoded: string): boolean {
  if (decoded.indexOf('\u0000') >= 0) {
    return false;
  }
  let bad: number = 0;
  for (let i = 0; i < decoded.length; i++) {
    if (decoded.charCodeAt(i) === 0xFFFD) {
      bad++;
    }
  }
  return bad === 0 || bad * 200 < decoded.length;
}

/**
 * 给文本文件加 AI 生成声明行。返回加好后的全文；不能加（格式不支持 / 不像文本）返回 null。
 * 保持在最前的行：BOM、#! shebang、<?xml …?> 声明、<!DOCTYPE …>；声明行放在它们之后。
 * 换行风格跟随原文（含 \r\n 则用 \r\n）。
 */
export function stampTextFile(name: string, text: string, en: boolean): string | null {
  const line: string | null = aiHeaderLine(name, en);
  if (line === null || !looksLikeText(text)) {
    return null;
  }
  if (hasAiHeader(text)) {
    return text;
  }
  const nl: string = text.indexOf('\r\n') >= 0 ? '\r\n' : '\n';
  let bom: string = '';
  let body: string = text;
  if (body.charCodeAt(0) === 0xFEFF) {
    bom = '\uFEFF';
    body = body.substring(1);
  }
  let keep: string = '';
  const lower: string = body.substring(0, 16).toLowerCase();
  if (body.startsWith('#!') || lower.startsWith('<?xml') || lower.startsWith('<!doctype')) {
    const end: number = body.indexOf('\n');
    if (end < 0) {
      return bom + body + nl + line + nl;
    }
    keep = body.substring(0, end + 1);
    body = body.substring(end + 1);
  }
  return bom + keep + line + nl + body;
}

/** 保存前是否要弹提示（不能写声明行的文件：二进制、严格格式）。 */
export function aiSaveNeedsNotice(name: string, decoded: string | null): boolean {
  if (decoded === null) {
    return true;
  }
  return stampTextFile(name, decoded, false) === null;
}
