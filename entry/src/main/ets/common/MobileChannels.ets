/**
 * 消息通道插件 dsh-mobile-channels（github.com/qdmz/dsh-mobile-channels）的管理 API v1（1.0.6，对齐安卓 1.0.10–1.0.12）。
 *
 * App 不直连插件：经移动端插件现成的加密转发接口
 *   POST /api/mobile/v1/extension/data  { service, method, path, body: <JSON 字符串> }
 *   → { ok, status, headers, body: <上游 JSON 字符串> }
 * 插件没装（或装了没重启 DSH）时外层 code = service-unknown → 探测结果 not-installed，界面显示安装命令而不是报错。
 * service-unknown 的真实含义是「移动端插件在它自己所在 profile 的 node_modules 里没找到声明这个服务的包」：
 * 可能根本没装，也可能装进了别的 profile。探测时再查一次宿主运行中的插件清单（/plugins）区分这几种，
 * 并尽量从移动端插件的模块路径里认出 profile 名。
 *
 * 通道类型（kind）全部来自 GET /info 的 kinds[]，新类型自动出现；已知类型只额外带配置字段表。
 */
import { ApiClient } from './ApiClient';
import { ApiError, PluginItem } from './Models';
import { jBool, jNum, jObj, jObjs, jStr, jStrs, parseObj } from './Companion';
import { T, TF } from './I18n';

export const MC_SERVICE: string = 'dsh-mobile-channels';
export const MC_PREFIX: string = '/api/dsh-channels/v1';
/** App 支持的最高管理 API 版本；宿主更高时只读。 */
export const MC_API_VERSION: number = 1;
export const MC_REPO_URL: string = 'https://github.com/qdmz/dsh-mobile-channels';
export const MC_PLUGIN_VERSION: string = '0.2.3';
/** QQ 官方插件配置接口（/v1/integrations/qqbot/*）从这个版本起才有。 */
export const MC_QQ_MIN_VERSION: string = '0.2.2';
export const MC_TGZ_URL: string =
  `https://github.com/qdmz/dsh-mobile-channels/releases/download/v${MC_PLUGIN_VERSION}/dsh-mobile-channels-${MC_PLUGIN_VERSION}.tgz`;
export const MC_INSTALL_SCRIPT_URL: string = 'https://github.com/qdmz/dsh-mobile-channels/releases/latest/download/install.sh';
/** 一键安装 / 升级：脚本幂等，自动找出装了移动端插件的 profile 和正在运行的 profile。 */
export const MC_INSTALL_COMMAND: string = `curl -fsSL ${MC_INSTALL_SCRIPT_URL} | bash`;
export const MC_FIND_PROFILE_COMMAND: string = 'ls -d ~/.dsh/profiles/*/node_modules/dsh-mobile-plugin';

const PROFILE_RE: RegExp = new RegExp('^[A-Za-z0-9._-]{1,64}$');
const PROFILE_IN_PATH: RegExp = new RegExp('[/\\\\]profiles[/\\\\]([A-Za-z0-9._-]{1,64})[/\\\\]node_modules[/\\\\]');

export function mcManualCommand(profile: string): string {
  const p: string = profile && PROFILE_RE.test(profile) ? profile : '<profile>';
  return `dsh plugin --profile ${p} add ${MC_TGZ_URL} --config.strict-dep-builds=false`;
}

/** 比较 x.y.z（忽略 -rc 等后缀；解析不了当作 0）。 */
export function versionAtLeast(v: string, min: string): boolean {
  if (!v || !v.trim()) {
    return false;
  }
  const parts = (x: string): number[] => {
    let t: string = x.trim();
    if (t.startsWith('v')) {
      t = t.substring(1);
    }
    t = t.split('-')[0];
    return t.split('.').map((s: string) => {
      const n: number = parseInt(s, 10);
      return isNaN(n) ? 0 : n;
    });
  };
  const a: number[] = parts(v);
  const b: number[] = parts(min);
  const n: number = Math.max(a.length, b.length);
  for (let i = 0; i < n; i++) {
    const d: number = (i < a.length ? a[i] : 0) - (i < b.length ? b[i] : 0);
    if (d !== 0) {
      return d > 0;
    }
  }
  return true;
}

/** 本插件在宿主运行中插件清单里的状态：unknown 清单拿不到；absent 没加载；loaded 已加载但没登记；failed 加载失败。 */
export type PluginPresence = 'unknown' | 'absent' | 'loaded' | 'failed';

export interface PresenceResult {
  presence: PluginPresence;
  profile: string;
}

export function inspectPlugins(items: PluginItem[]): PresenceResult {
  const mine: PluginItem[] = items.filter((it: PluginItem) => it.entryId === MC_SERVICE || it.moduleName === MC_SERVICE ||
    (it.moduleName || '').indexOf('/' + MC_SERVICE + '/') >= 0 || (it.moduleName || '').indexOf('\\' + MC_SERVICE + '\\') >= 0);
  let presence: PluginPresence = 'loaded';
  if (mine.length === 0) {
    presence = 'absent';
  } else if (mine.some((it: PluginItem) => it.fiberPhase === 'failed') && !mine.some((it: PluginItem) => it.fiberPhase === 'active')) {
    presence = 'failed';
  }
  // 只认移动端插件那一行：本插件要装进的正是它所在的 profile。
  let profile: string = '';
  for (const it of items) {
    if ((it.moduleName || '').indexOf('dsh-mobile-plugin') >= 0) {
      const m: RegExpMatchArray | null = (it.moduleName || '').match(PROFILE_IN_PATH);
      if (m && m.length > 1) {
        profile = m[1];
      }
      break;
    }
  }
  const r: PresenceResult = { presence: presence, profile: profile };
  return r;
}

/* ── 数据 ── */

/** 配置表单里的一个字段。secret = 只写（宿主只回 hasSecrets 字段名，不回明文）。 */
export interface ChannelField {
  key: string;
  label: string;
  secret: boolean;
  hint: string;
  options: string[];
  required: boolean;
}

export interface ChannelKind {
  kind: string;
  label: string;
  maturity: string;
  login: string;
  capabilities: Record<string, string>;
  externalPackage: string;
  externalIntegration: string;
  declaredFields: ChannelField[];
}

export function kindExternal(k: ChannelKind): boolean {
  return k.externalPackage !== '' || k.login === 'external';
}

export function kindSupportsQr(k: ChannelKind): boolean {
  return k.login === 'qr' || k.login === 'both';
}

export function kindSupportsCredentials(k: ChannelKind): boolean {
  return k.login === 'credentials' || k.login === 'both';
}

export function kindCap(k: ChannelKind, name: string): boolean {
  const v: string | undefined = k.capabilities[name];
  return v !== undefined && v !== 'false' && v !== 'null';
}

export interface ChannelsInfo {
  version: string;
  apiVersion: number;
  mode: string;
  kinds: ChannelKind[];
  features: string[];
  pendingApprovals: number;
  raw: Record<string, Object>;
}

export function infoReadOnly(i: ChannelsInfo): boolean {
  return i.apiVersion > MC_API_VERSION;
}

/** 插件 0.2.1+：另一个 DSH 进程持有通道（本进程只读能力，其余接口 503 standby）。 */
export function infoStandby(i: ChannelsInfo): boolean {
  return jStr(jObj(i.raw, 'instance'), 'state') === 'standby';
}

export function infoStandbyHolder(i: ChannelsInfo): string {
  const h: Record<string, Object> | null = jObj(jObj(i.raw, 'instance'), 'holder');
  const pid: string = jStr(h, 'pid');
  const profile: string = jStr(h, 'profile');
  return `pid ${pid || '?'}` + (profile ? `，profile ${profile}` : '');
}

export function infoKind(i: ChannelsInfo, k: string): ChannelKind | null {
  for (const x of i.kinds) {
    if (x.kind === k) {
      return x;
    }
  }
  return null;
}

/** 宿主插件有 QQ 官方插件配置接口（0.2.3 起 features 里带 qqbot-config；0.2.2 只能按版本号判断）。 */
export function infoQqApi(i: ChannelsInfo): boolean {
  return i.features.indexOf('qqbot-config') >= 0 || versionAtLeast(i.version, MC_QQ_MIN_VERSION);
}

export interface ChannelSummary {
  id: string;
  kind: string;
  label: string;
  enabled: boolean;
  state: string;
  hint: string;
  error: string;
  /** 'open' | 'closed' | ''（未知） */
  window: string;
  accessMode: string;
  owners: number;
  allowed: number;
  countIn: number;
  countOut: number;
  countErr: number;
  sessions: number;
  pendingApprovals: number;
  raw: Record<string, Object>;
}

export interface ChannelApproval {
  id: string;
  channelId: string;
  sessionId: string;
  toolName: string;
  reason: string;
  createdAt: number;
  expiresAt: number;
  outcome: string;
  decidedBy: string;
}

export interface ChannelLogin {
  state: string;
  qrContent: string;
  expiresAt: number;
  refreshes: number;
  hint: string;
  error: string;
}

export function loginTerminal(l: ChannelLogin): boolean {
  return ['confirmed', 'expired', 'already_bound', 'error', 'cancelled'].indexOf(l.state) >= 0;
}

export interface ChannelLog {
  seq: number;
  ts: number;
  level: string;
  channel: string;
  event: string;
  detail: string;
}

/* ── 已知类型的配置字段 ── */

function sf(k: string, label: string, hint: string): ChannelField {
  const f: ChannelField = { key: k, label: label, secret: true, hint: hint, options: [], required: true };
  return f;
}

function cf(k: string, label: string, hint: string, opts: string[]): ChannelField {
  const f: ChannelField = { key: k, label: label, secret: false, hint: hint, options: opts, required: false };
  return f;
}

export function normalizeKind(kind: string): string {
  if (kind === 'wechat-clawbot' || kind === 'wechat-ilink' || kind === 'clawbot') {
    return 'wechat';
  }
  return kind;
}

function builtinFields(kind: string): ChannelField[] {
  const k: string = normalizeKind(kind);
  if (k === 'wecom') {
    return [sf('botId', 'Bot ID', T('botid_of_the_wecom_smart_bot_long')), sf('secret', 'Secret', ''),
      cf('welcome', T('welcome_message_when_entering_a'), T('optional'), [])];
  }
  if (k === 'feishu') {
    return [sf('appId', 'App ID', T('app_credentials_of_a_feishu_open')), sf('appSecret', 'App Secret', ''),
      cf('domain', T('region'), T('feishu_feishu_mainland_china_lark'), ['feishu', 'lark'])];
  }
  if (k === 'wechat') {
    return [cf('routeTag', T('route_tag_optional'), T('usually_leave_empty'), [])];
  }
  if (k === 'dingtalk') {
    return [sf('appKey', 'AppKey（Client ID）', T('stream_mode_bot_of_a_dingtalk_open')),
      sf('appSecret', 'AppSecret（Client Secret）', ''), cf('robotCode', T('robotcode_optional'), T('defaults_to_appkey'), [])];
  }
  if (k === 'telegram') {
    return [sf('botToken', 'Bot Token', T('create_a_bot_with_botfather_to_get')),
      cf('proxy', T('proxy_optional'), T('http_https_socks5_socks5h_may') +
        T('needed_for_servers_in_mainland_china'), []),
      cf('parseMode', T('message_format'), T('html_render_markdown_default_plain'), ['html', 'plain'])];
  }
  if (k === 'yuanbao') {
    return [sf('appKey', 'AppID', T('copy_it_in_yuanbao_app_bot')), sf('appSecret', 'AppSecret', '')];
  }
  return [];
}

/** 宿主声明的优先；否则内置表；都没有返回空（界面改用通用键值编辑）。 */
export function fieldsForKind(k: ChannelKind | null, kind: string): ChannelField[] {
  if (k && k.declaredFields.length > 0) {
    return k.declaredFields;
  }
  return builtinFields(kind);
}

/** 测试推送的接收人字段（第一个为默认）。 */
export function targetKeys(kind: string): string[] {
  const k: string = normalizeKind(kind);
  if (k === 'telegram') {
    return ['chatId', 'userId'];
  }
  if (k === 'feishu') {
    return ['chatId', 'openId'];
  }
  if (k === 'dingtalk' || k === 'wecom') {
    return ['userId', 'chatId'];
  }
  if (k === 'wechat') {
    return ['userId'];
  }
  return ['userId', 'chatId', 'openId'];
}

/* ── 外观：名称 / 品牌色 / 状态词 ── */

export function kindLabel(kind: string, hostLabel: string): string {
  if (hostLabel && hostLabel !== kind) {
    return hostLabel;
  }
  const k: string = normalizeKind(kind);
  const map: Record<string, string> = {
    'wechat': T('wechat_clawbot'), 'wecom': T('wecom'), 'feishu': T('feishu'), 'qq': T('qq_bot'), 'dingtalk': T('dingtalk'),
    'telegram': 'Telegram', 'yuanbao': T('yuanbao_bot')
  };
  const v: string | undefined = map[k];
  return v !== undefined ? v : kind;
}

export function kindColor(kind: string): string {
  const k: string = normalizeKind(kind);
  const map: Record<string, string> = {
    'wechat': '#07C160', 'wecom': '#2F7CF6', 'feishu': '#00B8A9', 'qq': '#12B7F5', 'dingtalk': '#1677FF',
    'telegram': '#229ED9', 'yuanbao': '#7B61FF'
  };
  const v: string | undefined = map[k];
  return v !== undefined ? v : '#6B7280';
}

/** 类型徽标里的短字。 */
export function kindGlyph(kind: string): string {
  const k: string = normalizeKind(kind);
  const map: Record<string, string> = {
    'wechat': T('w'), 'wecom': T('wc'), 'feishu': T('f'), 'qq': 'Q', 'dingtalk': T('d'), 'telegram': 'T', 'yuanbao': T('y')
  };
  const v: string | undefined = map[k];
  return v !== undefined ? v : (kind ? kind.substring(0, 1).toUpperCase() : '?');
}

/** 状态药丸：text + tone（ok / bad / neutral）。 */
export interface StateChip {
  text: string;
  tone: string;
}

function chip(text: string, tone: string): StateChip {
  const c: StateChip = { text: text, tone: tone };
  return c;
}

export function channelStateChip(s: string): StateChip {
  const map: Record<string, StateChip> = {
    'online': chip(T('online'), 'ok'), 'connecting': chip(T('connecting'), 'neutral'), 'reconnecting': chip(T('reconnecting'), 'neutral'),
    'paused': chip(T('paused'), 'neutral'), 'stopped': chip(T('disabled_2'), 'neutral'), 'needs_login': chip(T('sign_in_required'), 'bad'),
    'kicked': chip(T('signed_out_by_another_login'), 'bad'), 'error': chip(T('error_2'), 'bad'), 'external': chip(T('official_plugin'), 'neutral')
  };
  const v: StateChip | undefined = map[s];
  return v !== undefined ? v : chip(s || T('unknown'), 'neutral');
}

export function maturityLabel(m: string): string {
  if (m === 'beta') {
    return 'Beta';
  }
  if (m === 'skeleton') {
    return T('preview');
  }
  if (m === 'external') {
    return T('official_plugin');
  }
  return '';
}

/** QQ 官方插件状态词 → 中文（未知的原样显示）。 */
export function qqStateChip(state: string): StateChip {
  const map: Record<string, StateChip> = {
    'needs-config': chip(T('needs_setup'), 'neutral'), 'active': chip(T('running'), 'ok'), 'not-installed': chip(T('not_installed'), 'neutral'),
    'installed-not-loaded': chip(T('not_loaded'), 'neutral'), 'failed': chip(T('failed_to_load'), 'bad'), 'disabled': chip(T('disabled'), 'neutral'),
    'pending': chip(T('loading'), 'neutral'), 'loading': chip(T('loading'), 'neutral'), 'unloading': chip(T('uninstalling'), 'neutral'),
    '': chip(T('unknown'), 'neutral'), 'unknown': chip(T('unknown'), 'neutral')
  };
  const v: StateChip | undefined = map[state];
  return v !== undefined ? v : chip(state, 'neutral');
}

/** 错误转人话：认得出的通道 / 权限错误给中文，其余用宿主原文。 */
export function mcErrText(e: Object): string {
  if (!(e instanceof ApiError)) {
    return (e as Error).message || String(e);
  }
  const a: ApiError = e as ApiError;
  const map: Record<string, string> = {
    'permission-denied': T('this_phone_has_no_write_permission'),
    'window-expired': T('wechat_24_hour_window_expired_send'),
    'channel-offline': T('channel_offline'),
    'no-approval': T('this_approval_has_timed_out_or_was'),
    'use-official-plugin': T('for_qq_use_tencents_official_plugin'),
    'sdk-missing': T('the_host_is_missing_an_optional'),
    'bad-proxy': T('invalid_proxy_format_supports_http'),
    'bad-pin': T('invalid_number_format_4_8_digits'),
    'qqbot/not-loaded': T('the_current_dsh_hasn_t_loaded_the'),
    'config/conflict': T('the_configuration_was_changed'),
    'config/account-changed': T('the_configuration_was_changed'),
    'bind/invalid-credentials': T('both_appid_and_appsecret_are')
  };
  const v: string | undefined = map[a.code];
  if (v !== undefined) {
    return v;
  }
  const tag: string = a.httpStatus > 0 ? `HTTP ${a.httpStatus}` + (a.code ? ` · ${a.code}` : '') : a.code;
  return [a.message, tag].filter((x: string) => !!x).join(' · ');
}

/* ── 解析 ── */

function parseKind(k: Record<string, Object>): ChannelKind {
  const caps: Record<string, string> = {};
  const capObj: Record<string, Object> | null = jObj(k, 'capabilities');
  if (capObj) {
    for (const key of Object.keys(capObj)) {
      const v: Object = capObj[key];
      caps[key] = v === null ? 'null' : (typeof v === 'object' ? JSON.stringify(v) : String(v));
    }
  }
  const fields: ChannelField[] = [];
  for (const f of jObjs(k, 'fields')) {
    const key: string = jStr(f, 'key') || jStr(f, 'name');
    if (!key) {
      continue;
    }
    const field: ChannelField = {
      key: key, label: jStr(f, 'labelZh') || jStr(f, 'label') || key, secret: jBool(f, 'secret'),
      hint: jStr(f, 'hint'), options: jStrs(f, 'options'), required: jBool(f, 'required')
    };
    fields.push(field);
  }
  const ext: Record<string, Object> | null = jObj(k, 'external');
  const kind: ChannelKind = {
    kind: jStr(k, 'kind'), label: jStr(k, 'label') || jStr(k, 'kind'), maturity: jStr(k, 'maturity'),
    login: jStr(k, 'login'), capabilities: caps, externalPackage: jStr(ext, 'package'),
    externalIntegration: jStr(ext, 'integration'), declaredFields: fields
  };
  return kind;
}

export function parseInfo(j: Record<string, Object>): ChannelsInfo {
  const all: ChannelKind[] = jObjs(j, 'kinds').map((k: Record<string, Object>) => parseKind(k));
  const kinds: ChannelKind[] = all.filter((k: ChannelKind) => k.kind !== '' && k.kind !== 'mock' && k.kind !== 'base');
  const info: ChannelsInfo = {
    version: jStr(j, 'version'), apiVersion: jNum(j, 'apiVersion', 1), mode: jStr(j, 'mode'), kinds: kinds,
    features: jStrs(j, 'features'), pendingApprovals: jNum(jObj(j, 'approvals'), 'pending', 0), raw: j
  };
  return info;
}

export function parseChannel(c: Record<string, Object>): ChannelSummary {
  const st: Record<string, Object> | null = jObj(c, 'status');
  const w: Record<string, Object> | null = jObj(st, 'window');
  const ac: Record<string, Object> | null = jObj(c, 'access');
  const cn: Record<string, Object> | null = jObj(c, 'counters');
  let win: string = '';
  if (w && w['open'] === true) {
    win = 'open';
  } else if (w && w['open'] === false) {
    win = 'closed';
  }
  const s: ChannelSummary = {
    id: jStr(c, 'id'), kind: jStr(c, 'kind'), label: jStr(c, 'label') || jStr(c, 'id'), enabled: jBool(c, 'enabled'),
    state: jStr(st, 'state') || 'stopped', hint: jStr(st, 'hint'), error: jStr(st, 'error'), window: win,
    accessMode: jStr(ac, 'mode'), owners: jNum(ac, 'owners', 0), allowed: jNum(ac, 'allowed', 0),
    countIn: jNum(cn, 'in', 0), countOut: jNum(cn, 'out', 0), countErr: jNum(cn, 'err', 0),
    sessions: jNum(c, 'sessions', 0), pendingApprovals: jNum(c, 'pendingApprovals', 0), raw: c
  };
  return s;
}

function parseApproval(a: Record<string, Object>): ChannelApproval {
  const r: ChannelApproval = {
    id: jStr(a, 'id'), channelId: jStr(a, 'channelId'), sessionId: jStr(a, 'sessionId'), toolName: jStr(a, 'toolName'),
    reason: jStr(a, 'reason'), createdAt: jNum(a, 'createdAt', 0), expiresAt: jNum(a, 'expiresAt', 0),
    outcome: jStr(a, 'outcome'), decidedBy: jStr(a, 'decidedBy')
  };
  return r;
}

function parseLogin(j: Record<string, Object>): ChannelLogin | null {
  const l: Record<string, Object> | null = jObj(j, 'login');
  if (!l) {
    return null;
  }
  const r: ChannelLogin = {
    state: jStr(l, 'state'), qrContent: jStr(l, 'qrContent') || jStr(l, 'url'), expiresAt: jNum(l, 'expiresAt', 0),
    refreshes: jNum(l, 'refreshes', 0), hint: jStr(l, 'hint'), error: jStr(l, 'error')
  };
  return r;
}

function displayValue(v: Object): string {
  if (v === null) {
    return 'null';
  }
  if (typeof v === 'object') {
    return JSON.stringify(v);
  }
  return String(v);
}

function parseLog(l: Record<string, Object>): ChannelLog {
  const skip: string[] = ['seq', 'ts', 'level', 'channel', 'event'];
  const parts: string[] = [];
  for (const k of Object.keys(l)) {
    if (skip.indexOf(k) < 0) {
      parts.push(`${k}=${displayValue(l[k])}`);
    }
  }
  const r: ChannelLog = {
    seq: jNum(l, 'seq', 0), ts: jNum(l, 'ts', 0), level: jStr(l, 'level'), channel: jStr(l, 'channel'),
    event: jStr(l, 'event'), detail: parts.join('  ')
  };
  return r;
}

/** 解外层 {ok,status,body} 与上游 {ok:false,error}。 */
export function unwrapOuter(outer: Record<string, Object>, path: string): Record<string, Object> {
  const status: number = jNum(outer, 'status', 200);
  const text: string = jStr(outer, 'body').trim();
  const inner: Record<string, Object> | null = parseObj(text);
  if (status >= 400 || status === 0 || inner === null || inner['ok'] === false) {
    const eo: Record<string, Object> | null = jObj(inner, 'error');
    let code: string = jStr(eo, 'code') || jStr(inner, 'code');
    if (!code) {
      code = status === 404 ? 'not-found' : (status === 0 ? 'upstream-unreachable' : '');
    }
    let msg: string = jStr(eo, 'message') || jStr(inner, 'message');
    if (!msg) {
      msg = inner === null && text ? text.substring(0, 160) : TF('request_failed_http', status);
    }
    throw new ApiError(status, code, `${msg}（channels ${path}）`);
  }
  return inner;
}

/* ── 探测结果 ── */

export type ProbeKind = 'not-installed' | 'not-running' | 'ready';

export interface ChannelsProbe {
  kind: ProbeKind;
  detail: string;
  presence: PluginPresence;
  profile: string;
  info: ChannelsInfo | null;
}

/* ── QQ ── */

export interface QqStatus {
  state: string;
  installed: boolean;
  loaded: boolean;
  version: string;
  profile: string;
  hint: string;
  restartHint: string;
  installCommands: string[];
  installThen: string;
  docs: string;
  configurable: boolean;
  /** starting / waiting / saving / failed / bound */
  bindPhase: string;
  appId: string;
  qrUrl: string;
  bindReason: string;
  connState: string;
  connReason: string;
  config: Record<string, Object> | null;
  error: string;
  setupDocs: string;
  platform: string;
}

export function qqBound(s: QqStatus): boolean {
  return s.bindPhase === 'bound';
}

export function parseQq(j: Record<string, Object>): QqStatus {
  const i: Record<string, Object> | null = jObj(j, 'integration');
  const b: Record<string, Object> | null = jObj(j, 'bind');
  const c: Record<string, Object> | null = jObj(b, 'connection');
  const ins: Record<string, Object> | null = jObj(i, 'install');
  const errList: string[] = [jStr(jObj(j, 'bindError'), 'message'), jStr(jObj(j, 'configError'), 'message')];
  const errs: string[] = errList.filter((x: string) => !!x);
  const s: QqStatus = {
    state: jStr(i, 'state'), installed: jBool(i, 'installed'), loaded: jBool(i, 'loaded'), version: jStr(i, 'version'),
    profile: jStr(i, 'profile'), hint: jStr(i, 'hint'), restartHint: jStr(j, 'restartHint'),
    installCommands: [jStr(ins, 'command'), jStr(ins, 'commandMirror')].filter((x: string) => !!x),
    installThen: jStr(ins, 'then'), docs: jStr(ins, 'docs'), configurable: jBool(j, 'configurable'),
    bindPhase: jStr(b, 'phase'), appId: jStr(b, 'appId'), qrUrl: jStr(b, 'url'), bindReason: jStr(b, 'reason'),
    connState: jStr(c, 'state'), connReason: jStr(c, 'reason'), config: jObj(j, 'config'), error: errs.join('；'),
    setupDocs: jStr(j, 'setupDocs') || 'https://bot.q.qq.com/wiki/', platform: jStr(j, 'platform') || 'https://q.qq.com'
  };
  return s;
}

/** QQ 页的数据：ready（插件够新）或 too-old（消息通道插件早于 0.2.2，需要升级 + 重启）。 */
export interface QqView {
  ready: boolean;
  pluginVersion: string;
  status: QqStatus | null;
}

export function qqHeadChip(s: QqStatus): StateChip {
  if (qqBound(s) && s.connState === 'online') {
    return chip(T('online'), 'ok');
  }
  if (qqBound(s) && s.connState) {
    const bad: boolean = s.connState === 'failed' || s.connState === 'error';
    return chip(bad ? T('connection_failed') : T('connecting'), bad ? 'bad' : 'neutral');
  }
  if (qqBound(s)) {
    return chip(T('bound'), 'ok');
  }
  if (s.loaded && s.bindPhase === 'waiting') {
    return chip(T('awaiting_scan'), 'neutral');
  }
  if (s.loaded && s.bindPhase === 'saving') {
    return chip(T('saving'), 'neutral');
  }
  if (s.loaded && s.bindPhase === 'failed') {
    return chip(T('binding_failed'), 'bad');
  }
  return qqStateChip(s.state);
}

/* ── 客户端 ── */

export class MobileChannelsApi {
  private api: ApiClient;

  constructor(api: ApiClient) {
    this.api = api;
  }

  /** 发一条请求，返回上游 JSON；失败抛 ApiError。 */
  async call(method: string, path: string, body: Record<string, Object> | null): Promise<Record<string, Object>> {
    const full: string = path.startsWith('/api/') ? path : MC_PREFIX + path;
    const noBody: boolean = method === 'GET' || (method === 'DELETE' && body === null);
    const payload: string | null = noBody ? null : JSON.stringify(body !== null ? body : {});
    const outer: Record<string, Object> = await this.api.extensionData(MC_SERVICE, method, full, payload,
      method === 'GET' ? null : 'application/json');
    return unwrapOuter(outer, path);
  }

  async probe(): Promise<ChannelsProbe> {
    try {
      const info: ChannelsInfo = parseInfo(await this.call('GET', '/info', null));
      const p: ChannelsProbe = { kind: 'ready', detail: '', presence: 'loaded', profile: '', info: info };
      return p;
    } catch (e) {
      if (!(e instanceof ApiError)) {
        throw e as Error;
      }
      const a: ApiError = e as ApiError;
      const detail: string = `HTTP ${a.httpStatus} · ${a.code} ${a.message}`;
      if (a.code === 'service-unknown') {
        let pr: PresenceResult = { presence: 'unknown', profile: '' };
        try {
          pr = inspectPlugins(await this.api.getPlugins());
        } catch (e2) {
          pr = { presence: 'unknown', profile: '' };
        }
        const p: ChannelsProbe = { kind: 'not-installed', detail: detail, presence: pr.presence, profile: pr.profile, info: null };
        return p;
      }
      if (a.httpStatus === 404 || a.code === 'not-found' || a.code === 'upstream-unreachable') {
        const p: ChannelsProbe = { kind: 'not-running', detail: detail, presence: 'unknown', profile: '', info: null };
        return p;
      }
      throw a;
    }
  }

  async channels(): Promise<ChannelSummary[]> {
    return jObjs(await this.call('GET', '/channels', null), 'channels').map((c: Record<string, Object>) => parseChannel(c));
  }

  async channel(id: string): Promise<Record<string, Object>> {
    return await this.call('GET', '/channels/' + encodeURIComponent(id), null);
  }

  async create(kind: string, label: string, enable: boolean): Promise<Record<string, Object>> {
    const b: Record<string, Object> = { 'kind': kind, 'enable': enable };
    if (label.trim()) {
      b['label'] = label.trim();
    }
    return await this.call('POST', '/channels', b);
  }

  async update(id: string, label: string | null, config: Record<string, string>, secrets: Record<string, string>):
    Promise<Record<string, Object>> {
    const b: Record<string, Object> = {};
    if (label !== null) {
      b['label'] = label;
    }
    if (Object.keys(config).length > 0) {
      b['config'] = config;
    }
    if (Object.keys(secrets).length > 0) {
      b['secrets'] = secrets;
    }
    return await this.call('PATCH', '/channels/' + encodeURIComponent(id), b);
  }

  async remove(id: string): Promise<void> {
    await this.call('DELETE', '/channels/' + encodeURIComponent(id), null);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.call('POST', `/channels/${encodeURIComponent(id)}/${enabled ? 'enable' : 'disable'}`, {});
  }

  /** targetKey：userId / chatId / openId；target 空 = 省略（微信 = 主人）。 */
  async test(id: string, targetKey: string, target: string, text: string): Promise<void> {
    const b: Record<string, Object> = { 'text': text };
    if (target.trim()) {
      const t: Record<string, Object> = {};
      t[targetKey] = target.trim();
      b['target'] = t;
    }
    await this.call('POST', `/channels/${encodeURIComponent(id)}/test`, b);
  }

  async loginStart(id: string): Promise<ChannelLogin | null> {
    return parseLogin(await this.call('POST', `/channels/${encodeURIComponent(id)}/login`, {}));
  }

  async loginPoll(id: string): Promise<ChannelLogin | null> {
    return parseLogin(await this.call('GET', `/channels/${encodeURIComponent(id)}/login`, null));
  }

  async loginPin(id: string, pin: string): Promise<ChannelLogin | null> {
    return parseLogin(await this.call('POST', `/channels/${encodeURIComponent(id)}/login/pin`, { 'pin': pin }));
  }

  async loginCancel(id: string): Promise<void> {
    await this.call('DELETE', `/channels/${encodeURIComponent(id)}/login`, null);
  }

  async pairCode(id: string): Promise<Record<string, Object>> {
    const r: Record<string, Object> = await this.call('POST', `/channels/${encodeURIComponent(id)}/pair-code`, {});
    const p: Record<string, Object> | null = jObj(r, 'pair');
    return p !== null ? p : {};
  }

  /** 回 {mode, groupMode, allow[], ownerIds[], names{}}（宿主外包一层 access）。 */
  async access(id: string): Promise<Record<string, Object>> {
    const r: Record<string, Object> = await this.call('GET', `/channels/${encodeURIComponent(id)}/access`, null);
    const a: Record<string, Object> | null = jObj(r, 'access');
    return a !== null ? a : r;
  }

  async setAccess(id: string, access: Record<string, Object>): Promise<void> {
    await this.call('PUT', `/channels/${encodeURIComponent(id)}/access`, access);
  }

  async approvals(): Promise<ChannelApproval[][]> {
    const j: Record<string, Object> = await this.call('GET', '/approvals', null);
    return [jObjs(j, 'approvals').map((a: Record<string, Object>) => parseApproval(a)),
      jObjs(j, 'recent').map((a: Record<string, Object>) => parseApproval(a))];
  }

  async decide(approvalId: string, approve: boolean): Promise<void> {
    await this.call('POST', '/approvals/' + encodeURIComponent(approvalId), { 'decision': approve ? 'approve' : 'reject' });
  }

  async sessions(channel: string): Promise<Record<string, Object>[]> {
    return jObjs(await this.call('GET', '/sessions?channel=' + encodeURIComponent(channel), null), 'sessions');
  }

  async logs(channel: string, limit: number): Promise<ChannelLog[]> {
    const q: string = (channel ? 'channel=' + encodeURIComponent(channel) + '&' : '') + 'limit=' + limit;
    const rows: Record<string, Object>[] = jObjs(await this.call('GET', '/logs?' + q, null), 'logs');
    const list: ChannelLog[] = rows.map((l: Record<string, Object>) => parseLog(l));
    list.sort((a: ChannelLog, b: ChannelLog) => b.seq - a.seq);
    return list;
  }

  async integration(id: string): Promise<Record<string, Object>> {
    const r: Record<string, Object> = await this.call('GET', '/integrations/' + encodeURIComponent(id), null);
    const i: Record<string, Object> | null = jObj(r, 'integration');
    return i !== null ? i : {};
  }

  /**
   * QQ 页：先读 /info 拿宿主插件版本，再读状态。早于 0.2.2 的插件没有 QQ 配置接口——
   * 旧版对 /integrations/qqbot/status 会落到通用的 /integrations/:id（回 {integration}，没有 configurable），
   * 更旧的回 404；两种都归为 too-old，界面显示升级命令，而不是只剩一句提示。
   */
  async qqView(): Promise<QqView> {
    let info: ChannelsInfo | null = null;
    try {
      info = parseInfo(await this.call('GET', '/info', null));
    } catch (e) {
      if (e instanceof ApiError && (e as ApiError).code === 'service-unknown') {
        throw e as Error;
      }
      info = null;
    }
    const ver: string = info ? info.version : '';
    if (info && !infoQqApi(info)) {
      let st: QqStatus | null = null;
      try {
        const integ: Record<string, Object> | null = jObj(await this.call('GET', '/integrations/qqbot', null), 'integration');
        if (integ) {
          st = parseQq({ 'integration': integ });
        }
      } catch (e) {
        st = null;
      }
      const v: QqView = { ready: false, pluginVersion: ver, status: st };
      return v;
    }
    try {
      const j: Record<string, Object> = await this.call('GET', '/integrations/qqbot/status', null);
      const v: QqView = { ready: j['configurable'] !== undefined, pluginVersion: ver, status: parseQq(j) };
      return v;
    } catch (e) {
      if (e instanceof ApiError && ((e as ApiError).httpStatus === 404 || (e as ApiError).code === 'not-found')) {
        const v: QqView = { ready: false, pluginVersion: ver, status: null };
        return v;
      }
      throw e as Error;
    }
  }

  async qqCredentials(appId: string, appSecret: string): Promise<void> {
    await this.call('POST', '/integrations/qqbot/credentials', { 'appId': appId.trim(), 'appSecret': appSecret.trim() });
  }

  async qqRefreshQr(): Promise<void> {
    await this.call('POST', '/integrations/qqbot/qr', {});
  }

  async qqUnbind(): Promise<void> {
    await this.call('POST', '/integrations/qqbot/unbind', {});
  }

  async qqConfig(patch: Record<string, Object>): Promise<void> {
    await this.call('PATCH', '/integrations/qqbot/config', patch);
  }

  /** purpose：owner / allow-c2c / allow-group。 */
  async qqPairIssue(purpose: string): Promise<Record<string, Object>> {
    const r: Record<string, Object> = await this.call('POST', '/integrations/qqbot/pair', { 'action': 'issue', 'purpose': purpose });
    const x: Record<string, Object> | null = jObj(r, 'result');
    return x !== null ? x : {};
  }
}
