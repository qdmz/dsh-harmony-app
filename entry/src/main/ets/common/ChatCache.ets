/**
 * 本地缓存（应用 cacheDir 下的 JSON 文件；系统空间紧张时可被清理，丢了只是少一次秒开）：
 *  - 每个会话最近 MAX_CACHED_MESSAGES 条消息 + lastSeq：进聊天先画缓存，再按 afterSeq 增量补齐；
 *  - 会话列表最近一次快照：冷启动/断网时列表不空白；
 *  - 每个会话的阅读位置（第一条可见消息的下标 + 是否停在底部）：返回聊天时恢复滚动。
 *
 * 多宿主隔离（1.0.5）：每台宿主一个子目录 `dsh/<instanceId>/`，会话列表快照与
 * 消息缓存都落在各自目录里，切换宿主不会串话；阅读位置的内存键也带 instanceId。
 * 旧版不分宿主的 `dsh/sessions.json`、`dsh/chat_<sessionId>.json` 在首次被读到时
 * 归入当时当前宿主的目录并删除旧文件——升级后首次打开必然是迁移过来的那台宿主
 * （配对另一台要先经过会话列表/设置），归属不会错。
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

function ensureDir(dir: string): string {
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    // 建目录失败时后续读写各自失败、静默跳过
  }
  return dir;
}

function cacheDir(context: common.Context): string {
  return ensureDir(context.cacheDir + '/dsh');
}

/** 某台宿主自己的缓存目录。 */
function hostDir(context: common.Context, instanceId: string): string {
  return ensureDir(`${cacheDir(context)}/${safeName(instanceId)}`);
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

/**
 * 读文件，带旧版归属迁移：宿主目录里没有、旧版平铺文件在时，
 * 把旧文件内容搬进宿主目录、删旧文件，再返回内容。
 */
function readWithLegacyAdopt(ownPath: string, legacyPath: string): string {
  const own: string = readText(ownPath);
  if (own) {
    return own;
  }
  const legacy: string = readText(legacyPath);
  if (!legacy) {
    return '';
  }
  try {
    writeText(ownPath, legacy);
    fs.unlinkSync(legacyPath);
  } catch (e) {
    // 搬失败就直接用读到的内容，下次再试
  }
  return legacy;
}

/** 读一个会话的消息缓存；没有或损坏时返回 null。 */
export function loadChat(context: common.Context, instanceId: string, sessionId: string): CachedChat | null {
  try {
    const name: string = `chat_${safeName(sessionId)}.json`;
    const text: string = readWithLegacyAdopt(`${hostDir(context, instanceId)}/${name}`,
      `${cacheDir(context)}/${name}`);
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
export function saveChat(context: common.Context, instanceId: string, sessionId: string,
  items: ChatMessage[], lastSeq: number): void {
  try {
    const kept: ChatMessage[] = [];
    for (const m of items) {
      if (!m.localState) {
        kept.push(m);
      }
    }
    const tail: ChatMessage[] = kept.length > MAX_CACHED_MESSAGES ? kept.slice(kept.length - MAX_CACHED_MESSAGES) : kept;
    const v: CachedChat = { lastSeq: lastSeq, items: tail, savedAt: Date.now() };
    writeText(`${hostDir(context, instanceId)}/chat_${safeName(sessionId)}.json`, JSON.stringify(v));
  } catch (e) {
    // 缓存写失败不影响使用
  }
}

export function loadSessions(context: common.Context, instanceId: string): SessionSummary[] {
  try {
    const text: string = readWithLegacyAdopt(`${hostDir(context, instanceId)}/sessions.json`,
      `${cacheDir(context)}/sessions.json`);
    if (!text) {
      return [];
    }
    const v: CachedSessions = JSON.parse(text) as CachedSessions;
    return Array.isArray(v.items) ? v.items : [];
  } catch (e) {
    return [];
  }
}

export function saveSessions(context: common.Context, instanceId: string, items: SessionSummary[]): void {
  try {
    const v: CachedSessions = { items: items, savedAt: Date.now() };
    writeText(`${hostDir(context, instanceId)}/sessions.json`, JSON.stringify(v));
  } catch (e) {
    // 忽略
  }
}

/**
 * 清掉一台宿主的全部本地缓存（删除/重新配对该宿主时调用）。
 * 只动这台宿主的目录与阅读位置，其它宿主的缓存原样保留。
 */
export function clearHostCache(context: common.Context, instanceId: string): void {
  const prefix: string = instanceId + ':';
  const keys: string[] = [];
  scrollMemos.forEach((_memo: ScrollMemo, key: string) => {
    if (key.startsWith(prefix)) {
      keys.push(key);
    }
  });
  for (const k of keys) {
    scrollMemos.delete(k);
  }
  try {
    const dir: string = `${cacheDir(context)}/${safeName(instanceId)}`;
    if (!fs.accessSync(dir)) {
      return;
    }
    const names: string[] = fs.listFileSync(dir);
    for (const n of names) {
      try {
        fs.unlinkSync(`${dir}/${n}`);
      } catch (e) {
        // 单个文件删不掉继续删别的
      }
    }
    try {
      fs.rmdirSync(dir);
    } catch (e) {
      // 目录删不掉（还有残留文件）不影响隔离，文件已清
    }
  } catch (e) {
    // 忽略
  }
}

export function getScrollMemo(instanceId: string, sessionId: string): ScrollMemo | null {
  const m: ScrollMemo | undefined = scrollMemos.get(instanceId + ':' + sessionId);
  return m !== undefined ? m : null;
}

export function setScrollMemo(instanceId: string, sessionId: string, memo: ScrollMemo): void {
  scrollMemos.set(instanceId + ':' + sessionId, memo);
}
