/**
 * 桌面卡片的数据：App 刷新会话列表时把一份摘要写进 preferences，并推给已添加的卡片
 * （formProvider.updateForm）；卡片被新添加时由 EntryFormAbility 读同一份摘要立即显示。
 *
 * 卡片只显示 App 已经拿到的数据（不自己联网）：电脑名、进行中/待处理数量、最近三条会话。
 * App 进程不在时卡片停在最后一次的状态，并标出更新时间。
 */
import common from '@ohos.app.ability.common';
import preferences from '@ohos.data.preferences';
import formBindingData from '@ohos.app.form.formBindingData';
import formProvider from '@ohos.app.form.formProvider';
import { SessionSummary } from './Models';
import { T, TF } from './I18n';

const CARD_STORE: string = 'dsh_cards';
const KEY_SNAPSHOT: string = 'snapshot';
const KEY_FORM_IDS: string = 'form_ids';

/** 字段名与卡片页面 @LocalStorageProp 一一对应。 */
export interface CardSnapshot {
  host: string;
  summary: string;
  line1: string;
  line2: string;
  line3: string;
  updated: string;
}

export function emptySnapshot(): CardSnapshot {
  const s: CardSnapshot = {
    host: 'DSH',
    summary: T('open_the_app_to_show_sessions'),
    line1: '',
    line2: '',
    line3: '',
    updated: ''
  };
  return s;
}

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

function statusMark(s: SessionSummary): string {
  if (s.pendingInteraction) {
    return '⏳ ';
  }
  if (s.running) {
    return '● ';
  }
  if (s.lastTurnError) {
    return '✕ ';
  }
  if (s.completed) {
    return '✓ ';
  }
  return '· ';
}

export function buildSnapshot(hostName: string, sessions: SessionSummary[]): CardSnapshot {
  const visible: SessionSummary[] = sessions.filter((s: SessionSummary) => s.origin !== 'subagent' && (!s.blank || s.running))
    .sort((a: SessionSummary, b: SessionSummary) => b.updatedAt - a.updatedAt);
  let running: number = 0;
  let pending: number = 0;
  for (const s of visible) {
    if (s.running) {
      running++;
    }
    if (s.pendingInteraction) {
      pending++;
    }
  }
  const lines: string[] = [];
  for (let i = 0; i < 3; i++) {
    lines.push(i < visible.length ? statusMark(visible[i]) + (visible[i].title ? visible[i].title : T('untitled')) : '');
  }
  const now: Date = new Date();
  const snap: CardSnapshot = {
    host: hostName ? hostName : 'DSH',
    summary: pending > 0 ? TF('pending_running', pending, running) :
      (running > 0 ? TF('running_2', running) : TF('sessions_3', visible.length)),
    line1: lines[0],
    line2: lines[1],
    line3: lines[2],
    updated: TF('updated_3', pad2(now.getHours()), pad2(now.getMinutes()))
  };
  return snap;
}

async function store(context: common.Context): Promise<preferences.Preferences> {
  return await preferences.getPreferences(context, CARD_STORE);
}

export async function loadSnapshot(context: common.Context): Promise<CardSnapshot> {
  try {
    const p: preferences.Preferences = await store(context);
    const raw: preferences.ValueType = await p.get(KEY_SNAPSHOT, '');
    if (typeof raw === 'string' && raw) {
      return JSON.parse(raw) as CardSnapshot;
    }
  } catch (e) {
    // 读不到就给空态
  }
  return emptySnapshot();
}

async function loadFormIds(p: preferences.Preferences): Promise<string[]> {
  const raw: preferences.ValueType = await p.get(KEY_FORM_IDS, '[]');
  try {
    const v: string[] = JSON.parse(typeof raw === 'string' ? raw : '[]') as string[];
    return Array.isArray(v) ? v : [];
  } catch (e) {
    return [];
  }
}

export async function addFormId(context: common.Context, formId: string): Promise<void> {
  const p: preferences.Preferences = await store(context);
  const ids: string[] = await loadFormIds(p);
  if (ids.indexOf(formId) < 0) {
    ids.push(formId);
  }
  await p.put(KEY_FORM_IDS, JSON.stringify(ids));
  await p.flush();
}

export async function removeFormId(context: common.Context, formId: string): Promise<void> {
  const p: preferences.Preferences = await store(context);
  const ids: string[] = (await loadFormIds(p)).filter((id: string) => id !== formId);
  await p.put(KEY_FORM_IDS, JSON.stringify(ids));
  await p.flush();
}

export function bindingOf(snap: CardSnapshot): formBindingData.FormBindingData {
  return formBindingData.createFormBindingData(snap);
}

/** App 拿到新会话列表后调用：落盘摘要并刷新所有已添加的卡片（失败静默）。 */
export async function pushCards(context: common.Context, hostName: string, sessions: SessionSummary[]): Promise<void> {
  try {
    const snap: CardSnapshot = buildSnapshot(hostName, sessions);
    const p: preferences.Preferences = await store(context);
    await p.put(KEY_SNAPSHOT, JSON.stringify(snap));
    await p.flush();
    const ids: string[] = await loadFormIds(p);
    for (const id of ids) {
      try {
        await formProvider.updateForm(id, bindingOf(snap));
      } catch (e) {
        // 卡片已被移除：从清单里摘掉
        await removeFormId(context, id);
      }
    }
  } catch (e) {
    // 卡片刷新失败不影响 App
  }
}

export function updateCards(context: common.Context, hostName: string, sessions: SessionSummary[]): void {
  void pushCards(context, hostName, sessions);
}
