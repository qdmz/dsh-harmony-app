/**
 * 1.0.6 新增功能的纯解析 / 纯计算部分（不碰系统 API，Node 单测直接跑）：
 *  - 排队消息（session/queue 帧）；
 *  - 本轮摘要（stop-summary / changes / artifacts，消息上的轮号与改动计数）；
 *  - 宿主语音能力表与 16 kHz / 16-bit / 单声道 PCM → WAV；
 *  - 定时任务运行记录、全局审批用的 /monitor 解析、Git 概览字段。
 */
import {
  ApprovalRequest, ArtifactState, ChatMessage, MonitorPending, QueueItem, ScheduleDelivery, ScheduleHistoryPage,
  StopSummary, TurnFileChange, VoiceCaps
} from './Models';
import { parseApproval } from './Frames';

function rec(v: Object | undefined | null): Record<string, Object> | null {
  if (v === undefined || v === null || typeof v !== 'object' || Array.isArray(v)) {
    return null;
  }
  return v as Record<string, Object>;
}

function str(v: Object | undefined | null): string {
  return typeof v === 'string' ? v as string : '';
}

function num(v: Object | undefined | null): number | undefined {
  return typeof v === 'number' ? v as number : undefined;
}

function strList(v: Object | undefined | null): string[] {
  const out: string[] = [];
  if (!Array.isArray(v)) {
    return out;
  }
  for (const x of v as Object[]) {
    if (typeof x === 'string' && (x as string).trim()) {
      out.push(x as string);
    }
  }
  return out;
}

function recList(v: Object | undefined | null): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  if (!Array.isArray(v)) {
    return out;
  }
  for (const x of v as Object[]) {
    const r: Record<string, Object> | null = rec(x);
    if (r !== null) {
      out.push(r);
    }
  }
  return out;
}

/* ── 排队消息 ─────────────────────────────────────────────────────── */

/** 一条排队项的正文：message.content 里的 text 块拼起来，没有再看 message.text。 */
export function queueItemText(item: Record<string, Object>): string {
  const msg: Record<string, Object> | null = rec(item['message']);
  if (msg === null) {
    return '';
  }
  const parts: string[] = [];
  for (const b of recList(msg['content'])) {
    if (str(b['type']) === 'text') {
      parts.push(str(b['text']));
    }
  }
  const t: string = parts.join('\n');
  return t ? t : str(msg['text']);
}

/** session/queue 帧 → 全部条目（queued 与 steering 都在，调用方按 placement 分）。 */
export function parseQueueFrame(payload: Record<string, Object>): QueueItem[] {
  let items: Object | undefined = payload['items'];
  if (!Array.isArray(items)) {
    const data: Record<string, Object> | null = rec(payload['data']);
    items = data !== null ? data['items'] : undefined;
  }
  const out: QueueItem[] = [];
  for (const r of recList(items)) {
    const id: string = str(r['id']);
    if (!id) {
      continue;
    }
    const q: QueueItem = { id: id, placement: str(r['placement']), text: queueItemText(r) };
    out.push(q);
  }
  return out;
}

/** POST /session/queue/update 的 action 体。kind：'edit' | 'remove' | 'steer'。 */
export function queueAction(kind: string, text: string): Record<string, Object> {
  const action: Record<string, Object> = { 'kind': kind };
  if (kind === 'edit') {
    const block: Record<string, Object> = { 'type': 'text', 'text': text };
    action['content'] = [block] as Object[];
  }
  return action;
}

/* ── 本轮摘要 ─────────────────────────────────────────────────────── */

export function parseStopSummary(json: Record<string, Object>): StopSummary | null {
  const s: Record<string, Object> | null = rec(json['summary']);
  if (s === null) {
    return null;
  }
  const oc: number | undefined = num(s['outboundCount']);
  return {
    did: strList(s['did']),
    saw: strList(s['saw']),
    unfinished: strList(s['unfinished']),
    outboundCount: oc !== undefined ? oc : 0,
    closing: str(s['closing'])
  };
}

export function stopSummaryEmpty(s: StopSummary | null): boolean {
  return s === null || (s.did.length === 0 && s.saw.length === 0 && s.unfinished.length === 0 && !s.closing);
}

function toFileChange(r: Record<string, Object>): TurnFileChange | null {
  const path: string = str(r['path']);
  if (!path) {
    return null;
  }
  const f: TurnFileChange = { path: path };
  if (typeof r['oldText'] === 'string') {
    f.oldText = r['oldText'] as string;
  }
  if (typeof r['newText'] === 'string') {
    f.newText = r['newText'] as string;
  }
  const a: number | undefined = num(r['added']);
  if (a !== undefined) {
    f.added = a;
  }
  const d: number | undefined = num(r['removed']);
  if (d !== undefined) {
    f.removed = d;
  }
  return f;
}

/** GET /session/changes → files。 */
export function parseChanges(json: Record<string, Object>): TurnFileChange[] {
  const out: TurnFileChange[] = [];
  for (const r of recList(json['files'])) {
    const f: TurnFileChange | null = toFileChange(r);
    if (f !== null) {
      out.push(f);
    }
  }
  return out;
}

/** POST /session/artifacts → items。 */
export function parseArtifacts(json: Record<string, Object>): ArtifactState[] {
  const out: ArtifactState[] = [];
  for (const r of recList(json['items'])) {
    const path: string = str(r['path']);
    if (!path) {
      continue;
    }
    const a: ArtifactState = { path: path, status: str(r['status']) };
    const size: number | undefined = num(r['size']);
    if (size !== undefined) {
      a.size = size;
    }
    const mtime: number | undefined = num(r['mtime']);
    if (mtime !== undefined) {
      a.mtime = mtime;
    }
    out.push(a);
  }
  return out;
}

/** 最后一轮：轮号、消息上带的改动计数（没有就用产出文件路径）、生命周期结果。 */
export interface LastTurn {
  turn: number;
  fileCounts: TurnFileChange[];
  outcome: string;
}

export function lastTurnOf(messages: ChatMessage[]): LastTurn | null {
  for (let i = messages.length - 1; i >= 0; i--) {
    const m: ChatMessage = messages[i];
    if (typeof m.turn !== 'number') {
      continue;
    }
    const files: TurnFileChange[] = [];
    if (Array.isArray(m.fileChanges)) {
      for (const x of m.fileChanges as Object[]) {
        const r: Record<string, Object> | null = rec(x);
        const f: TurnFileChange | null = r !== null ? toFileChange(r) : null;
        if (f !== null) {
          files.push(f);
        }
      }
    }
    if (files.length === 0 && Array.isArray(m.producedFiles)) {
      for (const p of strList(m.producedFiles as Object)) {
        const f: TurnFileChange = { path: p };
        files.push(f);
      }
    }
    let outcome: string = '';
    const lc: Record<string, Object> | null = rec(m.turnLifecycle);
    if (lc !== null) {
      outcome = str(lc['outcome']) ? str(lc['outcome']) : str(lc['state']);
    }
    return { turn: m.turn as number, fileCounts: files, outcome: outcome };
  }
  return null;
}

/** 摘要用到的全部路径（去重，最多 200 条）。 */
export function summaryPaths(changes: TurnFileChange[], counts: TurnFileChange[]): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  for (const f of changes.concat(counts)) {
    if (f.path && !seen.has(f.path) && out.length < 200) {
      seen.add(f.path);
      out.push(f.path);
    }
  }
  return out;
}

/** 生命周期结果归一：'completed' | 'stopped' | 'error' | 'max-tokens' | 'running' | 原值。 */
export function normalizeOutcome(s: string): string {
  if (s === 'completed' || s === 'done' || s === 'ok') {
    return 'completed';
  }
  if (s === 'aborted' || s === 'stopped' || s === 'cancelled') {
    return 'stopped';
  }
  if (s === 'error' || s === 'failed') {
    return 'error';
  }
  return s;
}

/* ── 宿主语音 ─────────────────────────────────────────────────────── */

/** /voice/capabilities：enabled 且 default 非空才算宿主能识别；单次时长夹在 5–60 秒。 */
export function parseVoiceCaps(json: Record<string, Object>): VoiceCaps {
  const def: Object | undefined = json['default'];
  let provider: string = '';
  if (typeof def === 'string') {
    provider = def as string;
  } else {
    const d: Record<string, Object> | null = rec(def);
    if (d !== null) {
      provider = str(d['id']) ? str(d['id']) : str(d['name']);
    }
  }
  const limits: Record<string, Object> | null = rec(json['limits']);
  const rawMax: number | undefined = limits !== null ? num(limits['maxSeconds']) : undefined;
  const max: number = Math.max(5, Math.min(60, Math.floor(rawMax !== undefined ? rawMax : 60)));
  const lang: Record<string, Object> | null = rec(json['lang']);
  const langs: string[] = lang !== null ? strList(lang['available']) : [];
  const enabled: boolean = json['enabled'] === true;
  const available: boolean = enabled && provider.length > 0;
  return {
    available: available,
    provider: provider,
    maxSeconds: max,
    langs: langs,
    reason: available ? '' : (enabled ? 'no-default-provider' : 'disabled')
  };
}

/** 识别语言提示：宿主支持就按界面语言给 zh / en，否则 auto。 */
export function voiceLangHint(caps: VoiceCaps, english: boolean): string {
  const want: string = english ? 'en' : 'zh';
  return caps.langs.indexOf(want) >= 0 ? want : 'auto';
}

function le32(out: Uint8Array, at: number, v: number): void {
  out[at] = v & 0xff;
  out[at + 1] = (v >>> 8) & 0xff;
  out[at + 2] = (v >>> 16) & 0xff;
  out[at + 3] = (v >>> 24) & 0xff;
}

function le16(out: Uint8Array, at: number, v: number): void {
  out[at] = v & 0xff;
  out[at + 1] = (v >>> 8) & 0xff;
}

function ascii(out: Uint8Array, at: number, s: string): void {
  for (let i = 0; i < s.length; i++) {
    out[at + i] = s.charCodeAt(i);
  }
}

/** 16 kHz / 16-bit / 单声道 PCM（小端）→ 标准 44 字节头 WAV。 */
export function pcmToWav(pcm: Uint8Array): Uint8Array {
  const rate: number = 16000;
  const bits: number = 16;
  const ch: number = 1;
  const out: Uint8Array = new Uint8Array(44 + pcm.length);
  ascii(out, 0, 'RIFF');
  le32(out, 4, 36 + pcm.length);
  ascii(out, 8, 'WAVE');
  ascii(out, 12, 'fmt ');
  le32(out, 16, 16);
  le16(out, 20, 1);
  le16(out, 22, ch);
  le32(out, 24, rate);
  le32(out, 28, rate * ch * bits / 8);
  le16(out, 32, ch * bits / 8);
  le16(out, 34, bits);
  ascii(out, 36, 'data');
  le32(out, 40, pcm.length);
  out.set(pcm, 44);
  return out;
}

/** /voice/transcribe 回包里的文字（text / result.text 两种形状）。 */
export function transcribeText(json: Record<string, Object>): string {
  const t: string = str(json['text']);
  if (t) {
    return t.trim();
  }
  const r: Record<string, Object> | null = rec(json['result']);
  return r !== null ? str(r['text']).trim() : '';
}

/* ── 定时任务运行记录 ─────────────────────────────────────────────── */

export function parseScheduleHistory(json: Record<string, Object>): ScheduleHistoryPage {
  const records: ScheduleDelivery[] = [];
  for (const r of recList(json['records'])) {
    const id: string = str(r['messageId']);
    if (!id) {
      continue;
    }
    const d: ScheduleDelivery = { messageId: id };
    if (str(r['scheduledAt'])) {
      d.scheduledAt = str(r['scheduledAt']);
    }
    if (str(r['deliveredAt'])) {
      d.deliveredAt = str(r['deliveredAt']);
    }
    if (str(r['prompt'])) {
      d.prompt = str(r['prompt']);
    }
    if (str(r['targetSessionId'])) {
      d.targetSessionId = str(r['targetSessionId']);
    }
    records.push(d);
  }
  return {
    records: records,
    nextBefore: str(json['nextBefore']),
    earlierUnavailable: json['earlierRecordsUnavailable'] === true,
    earlierPruned: json['earlierRecordsPruned'] === true
  };
}

/* ── 全局审批：/monitor ───────────────────────────────────────────── */

/** 只挑出挂着审批的会话；pendingCard 是审批帧原样（带 rpcId 才答得动）。 */
export function parseMonitorPending(json: Record<string, Object>): MonitorPending[] {
  const out: MonitorPending[] = [];
  for (const r of recList(json['items'])) {
    const pi: string = str(r['pendingInteraction']);
    if (!pi) {
      continue;
    }
    const card: Record<string, Object> | null = rec(r['pendingCard']);
    let approval: ApprovalRequest | null = null;
    if (card !== null && str(card['type']) === 'approval/requested') {
      approval = parseApproval(card);
      if (approval !== null && !approval.sessionId) {
        approval.sessionId = str(r['sessionId']);
      }
    }
    const p: MonitorPending = {
      sessionId: str(r['sessionId']),
      title: str(r['title']),
      pendingInteraction: pi,
      approval: approval
    };
    out.push(p);
  }
  return out;
}

/* ── Git 概览 ─────────────────────────────────────────────────────── */

export interface OverviewLang {
  name: string;
  lines: number;
  files: number;
  share: number;
}

export interface GitOverviewView {
  remote: string;
  githubRepo: string;
  githubError: string;
  stars: number;
  forks: number;
  watchers: number;
  files: number;
  lines: number;
  commits: number;
  contributors: number;
  firstCommit: string;
  lastCommit: string;
  tags: number;
  additions30d: number;
  deletions30d: number;
  truncated: boolean;
  weekly: number[];
  languages: OverviewLang[];
}

function numOr0(v: Object | undefined): number {
  return typeof v === 'number' ? v as number : 0;
}

function timeText(v: Object | undefined): string {
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number') {
    return new Date(v as number).toISOString();
  }
  const r: Record<string, Object> | null = rec(v);
  if (r !== null) {
    return timeText(r['date'] !== undefined ? r['date'] : r['time']);
  }
  return '';
}

export function parseGitOverview(json: Record<string, Object>): GitOverviewView {
  const code: Record<string, Object> | null = rec(json['code']);
  const c: Record<string, Object> = code !== null ? code : {};
  const gh: Record<string, Object> | null = rec(json['github']);
  const remoteRec: Record<string, Object> | null = rec(json['remote']);
  const remote: string = typeof json['remote'] === 'string' ? json['remote'] as string :
    (remoteRec !== null ? (str(remoteRec['url']) ? str(remoteRec['url']) : str(remoteRec['name'])) : '');
  const weekly: number[] = [];
  if (Array.isArray(c['weeklyCommits'])) {
    for (const w of c['weeklyCommits'] as Object[]) {
      if (typeof w === 'number') {
        weekly.push(w as number);
      } else {
        const wr: Record<string, Object> | null = rec(w);
        weekly.push(wr !== null ? numOr0(wr['count'] !== undefined ? wr['count'] : wr['commits']) : 0);
      }
    }
  }
  const langs: OverviewLang[] = [];
  let total: number = 0;
  for (const l of recList(json['languages'])) {
    total += numOr0(l['lines']);
  }
  for (const l of recList(json['languages'])) {
    const lines: number = numOr0(l['lines']);
    const share: number = typeof l['share'] === 'number' ? l['share'] as number :
      (typeof l['percent'] === 'number' ? (l['percent'] as number) / 100 : (total > 0 ? lines / total : 0));
    const o: OverviewLang = {
      name: str(l['name']) ? str(l['name']) : str(l['language']),
      lines: lines,
      files: numOr0(l['files']),
      share: share
    };
    langs.push(o);
  }
  const ghRepo: string = typeof json['githubRepo'] === 'string' ? json['githubRepo'] as string :
    (rec(json['githubRepo']) !== null ? str((json['githubRepo'] as Record<string, Object>)['fullName']) : '');
  const ghErr: string = typeof json['githubError'] === 'string' ? json['githubError'] as string :
    (rec(json['githubError']) !== null ? str((json['githubError'] as Record<string, Object>)['message']) : '');
  const tagsVal: Object | undefined = c['tags'];
  return {
    remote: remote,
    githubRepo: ghRepo,
    githubError: ghErr,
    stars: gh !== null ? numOr0(gh['stars'] !== undefined ? gh['stars'] : gh['stargazers']) : 0,
    forks: gh !== null ? numOr0(gh['forks']) : 0,
    watchers: gh !== null ? numOr0(gh['watchers']) : 0,
    files: numOr0(c['files']),
    lines: numOr0(c['lines']),
    commits: numOr0(c['commits']),
    contributors: Array.isArray(c['contributors']) ? (c['contributors'] as Object[]).length : numOr0(c['contributors']),
    firstCommit: timeText(c['firstCommit']),
    lastCommit: timeText(c['lastCommit']),
    tags: Array.isArray(tagsVal) ? (tagsVal as Object[]).length : numOr0(tagsVal),
    additions30d: numOr0(c['additions30d']),
    deletions30d: numOr0(c['deletions30d']),
    truncated: c['truncated'] === true,
    weekly: weekly,
    languages: langs
  };
}
