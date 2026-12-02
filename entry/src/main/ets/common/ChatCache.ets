/**
 * 本地缓存（应用 cacheDir 下的 JSON 文件；系统空间紧张时可被清理，丢了只是少一次秒开）：
 *  - 每个会话最近 MAX_CACHED_MESSAGES 条消息 + lastSeq：进聊天先画缓存，再按 afterSeq 增量补齐；
 *  - 会话列表最近一次快照：冷启动/断网时列表不空白；
 *  - 每个会话的阅读位置（第一条可见消息的下标 + 是否停在底部）：返回聊天时恢复滚动。
 *
 * 只存宿主已经下发给手机的明文消息（与官方 App 的本机缓存口径一致），不存凭据。
 * 内存里同时留一份阅读位置，页面来回切换不必读盘。
 */
import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs';
import { ChatMessage, SessionSummary } from './Models';

export const MAX_CACHED_MESSAGES: number = 150;

export interface CachedChat {
  lastSeq: number;
  items: ChatMessage[];
  savedAt: number;
}

export interface ScrollMemo {
  /** 第一条可见消息的下标。 */
  index: number;
  /** 离开时是否停在底部（是则回来直接到底，跟随新输出）。 */
  atBottom: boolean;
  /** 离开时第一条可见消息的 id（列表变化时按 id 找回位置）。 */
  anchorId: string;
}

interface CachedSessions {
  items: SessionSummary[];
  savedAt: number;
}

const scrollMemos: Map<string, ScrollMemo> = new Map<string, ScrollMemo>();

function safeName(id: string): string {
  let out: string = '';
  for (let i = 0; i < id.length && i < 96; i++) {
    const ch: string = id.charAt(i);
    const ok: boolean = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
      ch === '-' || ch === '_';
    out += ok ? ch : '_';
  }
  return out;
}

function cacheDir(context: common.Context): string {
  const dir: string = context.cacheDir + '/dsh';
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    // 建目录失败时后续读写各自失败、静默跳过
  }
  return dir;
}

function writeText(path: string, text: string): void {
  const file: fs.File = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, text);
  } finally {
    fs.closeSync(file);
  }
}

function readText(path: string): string {
  if (!fs.accessSync(path)) {
    return '';
  }
  return fs.readTextSync(path);
}

/** 读一个会话的消息缓存；没有或损坏时返回 null。 */
export function loadChat(context: common.Context, sessionId: string): CachedChat | null {
  try {
    const text: string = readText(`${cacheDir(context)}/chat_${safeName(sessionId)}.json`);
    if (!text) {
      return null;
    }
    const v: CachedChat = JSON.parse(text) as CachedChat;
    if (!Array.isArray(v.items) || typeof v.lastSeq !== 'number') {
      return null;
    }
    return v;
  } catch (e) {
    return null;
  }
}

/** 写一个会话的消息缓存（只留最后 MAX_CACHED_MESSAGES 条，本机乐观行不入缓存）。 */
export function saveChat(context: common.Context, sessionId: string, items: ChatMessage[], lastSeq: number): void {
  try {
    const kept: ChatMessage[] = [];
    for (const m of items) {
      if (!m.localState) {
        kept.push(m);
      }
    }
    const tail: ChatMessage[] = kept.length > MAX_CACHED_MESSAGES ? kept.slice(kept.length - MAX_CACHED_MESSAGES) : kept;
    const v: CachedChat = { lastSeq: lastSeq, items: tail, savedAt: Date.now() };
    writeText(`${cacheDir(context)}/chat_${safeName(sessionId)}.json`, JSON.stringify(v));
  } catch (e) {
    // 缓存写失败不影响使用
  }
}

export function loadSessions(context: common.Context): SessionSummary[] {
  try {
    const text: string = readText(`${cacheDir(context)}/sessions.json`);
    if (!text) {
      return [];
    }
    const v: CachedSessions = JSON.parse(text) as CachedSessions;
    return Array.isArray(v.items) ? v.items : [];
  } catch (e) {
    return [];
  }
}

export function saveSessions(context: common.Context, items: SessionSummary[]): void {
  try {
    const v: CachedSessions = { items: items, savedAt: Date.now() };
    writeText(`${cacheDir(context)}/sessions.json`, JSON.stringify(v));
  } catch (e) {
    // 忽略
  }
}

/** 清掉全部本地缓存（重新配对 / 解绑时调用，换了电脑不能再显示旧电脑的会话）。 */
export function clearAllCache(context: common.Context): void {
  scrollMemos.clear();
  try {
    const dir: string = cacheDir(context);
    const names: string[] = fs.listFileSync(dir);
    for (const n of names) {
      try {
        fs.unlinkSync(`${dir}/${n}`);
      } catch (e) {
        // 单个文件删不掉继续删别的
      }
    }
  } catch (e) {
    // 忽略
  }
}

export function getScrollMemo(sessionId: string): ScrollMemo | null {
  const m: ScrollMemo | undefined = scrollMemos.get(sessionId);
  return m !== undefined ? m : null;
}

export function setScrollMemo(sessionId: string, memo: ScrollMemo): void {
  scrollMemos.set(sessionId, memo);
}
