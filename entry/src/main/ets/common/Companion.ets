/**
 * 服务器扩展包 DSH Mobile Companion 与服务器浏览器（1.0.6，对齐安卓 1.0.6 / 1.0.7）。
 *
 * 扩展包装在 DSH 所在服务器上（安卓仓库 host-tools/companion），全部只绑 127.0.0.1：
 *  - 8932：/api/*（App 管理，x-companion-token）+ /mcp/<credentials|github|gmail|gdrive|aliyundrive>（给 DSH agent）
 *  - 8933：/term/（终端，票据由 8932 签发）
 * 服务器浏览器（host-tools/server-browser，或扩展包 --browser）：6080 查看页（noVNC + /api/status），8931 Playwright MCP。
 * App 一律经加密预览管道访问（PreviewPipe）。只装了 DSH + 移动端插件时这些端口上没有服务，
 * 页面显示「需要安装扩展包」与安装命令，不报错。第一次连上时认领（claim）拿到管理令牌，按宿主存手机安全存储。
 */
import { ApiClient } from './ApiClient';
import { ApiError, HostSettingsInfo } from './Models';
import { PipeResponse, SilentVerdict, diagnoseSilentClose, isPortDownPage, pipeHttp, pipeHttpRetry } from './PreviewPipe';
import { companionToken, setCompanionToken } from './Vault';
import { T, TF } from './I18n';

export const HUB_PORT: number = 8932;
export const TERM_PORT: number = 8933;
export const BROWSER_WEB_PORT: number = 6080;
export const BROWSER_MCP_PORT: number = 8931;
export const MCP_NS: string = 'mcp-manager';

export const COMPANION_INSTALL_CDN: string =
  'https://cdn.jsdelivr.net/gh/qdmz/dsh-android-app@main/host-tools/companion/install.sh';
export const COMPANION_INSTALL_GITHUB: string =
  'https://raw.githubusercontent.com/qdmz/dsh-android-app/main/host-tools/companion/install.sh';
export const COMPANION_DOCS: string = 'https://github.com/qdmz/dsh-android-app/tree/main/host-tools/companion';
export const COMPANION_PLUGIN_SPEC: string = 'github:qdmz/dsh-android-app#path:/host-tools/companion/plugin';
/** 全部模块的一键安装命令（README / 关于页也引用）。 */
export const COMPANION_INSTALL_ALL: string = `curl -fsSL ${COMPANION_INSTALL_CDN} | sudo bash -s -- --all`;

export const BROWSER_INSTALL_CDN: string =
  'https://cdn.jsdelivr.net/gh/qdmz/dsh-android-app@main/host-tools/server-browser/install.sh';
export const BROWSER_INSTALL_GITHUB: string =
  'https://raw.githubusercontent.com/qdmz/dsh-android-app/main/host-tools/server-browser/install.sh';
export const BROWSER_DOCS: string = 'https://github.com/qdmz/dsh-android-app/tree/main/host-tools/server-browser';

/** 一键安装命令。modules 为空 = 默认（credentials + connectors）。 */
export function companionInstallCommand(modules: string[], github: boolean, sudo: boolean): string {
  const url: string = github ? COMPANION_INSTALL_GITHUB : COMPANION_INSTALL_CDN;
  const args: string = modules.map((m: string) => '--' + m).join(' ');
  return `curl -fsSL ${url} | ${sudo ? 'sudo ' : ''}bash` + (args ? ` -s -- ${args}` : '');
}

export function browserInstallCommand(github: boolean, withProxy: boolean): string {
  return `curl -fsSL ${github ? BROWSER_INSTALL_GITHUB : BROWSER_INSTALL_CDN} | sudo bash` +
    (withProxy ? ' -s -- --with-proxy' : '');
}

export function companionMcpUrl(name: string): string {
  return `http://127.0.0.1:${HUB_PORT}/mcp/${name}`;
}

export function browserMcpUrl(): string {
  return `http://127.0.0.1:${BROWSER_MCP_PORT}/mcp`;
}

/* ── JSON 小工具 ── */

export function jStr(o: Record<string, Object> | null | undefined, k: string): string {
  if (!o) {
    return '';
  }
  const v: Object | undefined = o[k];
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number' || typeof v === 'boolean') {
    return String(v);
  }
  return '';
}

export function jNum(o: Record<string, Object> | null | undefined, k: string, d: number): number {
  if (!o) {
    return d;
  }
  const v: Object | undefined = o[k];
  if (typeof v === 'number') {
    return v as number;
  }
  if (typeof v === 'string' && (v as string) !== '' && !isNaN(Number(v))) {
    return Number(v);
  }
  return d;
}

export function jBool(o: Record<string, Object> | null | undefined, k: string): boolean {
  return !!o && o[k] === true;
}

/** 取子对象；不是对象返回 null。 */
export function jObj(o: Record<string, Object> | null | undefined, k: string): Record<string, Object> | null {
  if (!o) {
    return null;
  }
  const v: Object | undefined = o[k];
  if (v !== undefined && v !== null && typeof v === 'object' && !Array.isArray(v)) {
    return v as Record<string, Object>;
  }
  return null;
}

/** 取对象数组（非对象元素丢掉）。 */
export function jObjs(o: Record<string, Object> | null | undefined, k: string): Record<string, Object>[] {
  if (!o) {
    return [];
  }
  const v: Object | undefined = o[k];
  if (!Array.isArray(v)) {
    return [];
  }
  const out: Record<string, Object>[] = [];
  for (const x of v as Object[]) {
    if (x !== null && typeof x === 'object' && !Array.isArray(x)) {
      out.push(x as Record<string, Object>);
    }
  }
  return out;
}

export function jStrs(o: Record<string, Object> | null | undefined, k: string): string[] {
  if (!o) {
    return [];
  }
  const v: Object | undefined = o[k];
  if (!Array.isArray(v)) {
    return [];
  }
  const out: string[] = [];
  for (const x of v as Object[]) {
    if (typeof x === 'string') {
      out.push(x as string);
    }
  }
  return out;
}

export function parseObj(text: string): Record<string, Object> | null {
  const t: string = text.trim();
  if (!t.startsWith('{')) {
    return null;
  }
  try {
    return JSON.parse(t) as Record<string, Object>;
  } catch (e) {
    return null;
  }
}

/* ── 扩展包状态 ── */

export interface CompanionStatus {
  installed: boolean;
  version: string;
  mode: string;
  claimed: boolean;
  credentials: boolean;
  connectors: boolean;
  terminalInstalled: boolean;
  terminalUp: boolean;
  terminalPort: number;
  browserCdp: boolean;
  browserMcp: boolean;
  pending: number;
  /** 1.0.7：能力探测里的 features（如 agents / groups）。 */
  features: string[];
  error: string;
}

/** 1.0.7：扩展包是否带某能力（features 数组或 modules.<name> 为 true）。 */
export function companionHas(s: CompanionStatus | null, feature: string): boolean {
  return s !== null && s.installed && s.features.indexOf(feature) >= 0;
}

function notInstalled(error: string): CompanionStatus {
  const s: CompanionStatus = {
    installed: false, version: '', mode: '', claimed: false, credentials: false, connectors: false,
    terminalInstalled: false, terminalUp: false, terminalPort: TERM_PORT, browserCdp: false, browserMcp: false,
    pending: 0, features: [], error: error
  };
  return s;
}

export function parseCompanionStatus(j: Record<string, Object> | null): CompanionStatus {
  if (!j || jStr(j, 'service') !== 'dsh-mobile-companion') {
    return notInstalled(TF('port_is_not_dsh_mobile_companion', HUB_PORT));
  }
  const m: Record<string, Object> | null = jObj(j, 'modules');
  const term: Record<string, Object> | null = jObj(m, 'terminal');
  const br: Record<string, Object> | null = jObj(m, 'browser');
  const features: string[] = jStrs(j, 'features');
  const fromModules: string[] = ['agents', 'groups'];
  for (const name of fromModules) {
    const mod: Object | undefined = m !== null ? m[name] : undefined;
    // 扩展包 0.5+：modules.agents = { installed, up, mode }；只有服务在跑才算可用
    const on: boolean = mod === true || (mod !== undefined && mod !== null && typeof mod === 'object' &&
      (mod as Record<string, Object>)['up'] === true);
    if (on && features.indexOf(name) < 0) {
      features.push(name);
    }
  }
  const s: CompanionStatus = {
    installed: true, version: jStr(j, 'version'), mode: jStr(j, 'mode'), claimed: jBool(j, 'claimed'),
    credentials: jBool(m, 'credentials'), connectors: jBool(m, 'connectors'),
    terminalInstalled: jBool(term, 'installed'), terminalUp: jBool(term, 'up'), terminalPort: jNum(term, 'port', TERM_PORT),
    browserCdp: jBool(br, 'cdp'), browserMcp: jBool(br, 'mcp'), pending: jNum(j, 'pendingRequests', 0),
    features: features, error: ''
  };
  return s;
}

/** 扩展包 HTTP 错误（hub 回的 4xx/5xx）。 */
export class CompanionHttpError extends Error {
  status: number;
  body: Record<string, Object> | null;

  constructor(status: number, body: Record<string, Object> | null, message: string) {
    super(message);
    this.status = status;
    this.body = body;
  }
}

/** 经预览管道访问 hub（每次一条短管道）。token 为空时不带令牌（只能 status / claim）。 */
export class CompanionClient {
  private api: ApiClient;
  token: string | null;

  constructor(api: ApiClient, token: string | null) {
    this.api = api;
    this.token = token;
  }

  async call(method: string, path: string, body: Record<string, Object> | null): Promise<Record<string, Object>> {
    const headers: Record<string, string> = {};
    if (this.token) {
      headers['x-companion-token'] = this.token;
    }
    let payload: string | null = null;
    if (method !== 'GET' && method !== 'DELETE') {
      headers['Content-Type'] = 'application/json; charset=utf-8';
      payload = JSON.stringify(body !== null ? body : {});
    }
    const r: PipeResponse = await pipeHttpRetry(this.api, HUB_PORT, method, path, headers, payload, 40000);
    if (isPortDownPage(r)) {
      throw new CompanionHttpError(502, null, TF('nothing_is_listening_on_port_on_the', HUB_PORT));
    }
    const j: Record<string, Object> | null = parseObj(r.body);
    if (r.status < 200 || r.status >= 300) {
      const msg: string = jStr(j, 'message') || jStr(j, 'error') || `HTTP ${r.status}`;
      throw new CompanionHttpError(r.status, j, msg);
    }
    return j !== null ? j : {};
  }

  async status(): Promise<CompanionStatus> {
    try {
      return parseCompanionStatus(await this.call('GET', '/api/status', null));
    } catch (e) {
      if (e instanceof ApiError) {
        throw e;
      }
      return notInstalled((e as Error).message);
    }
  }

  async claim(device: string): Promise<string> {
    const r: Record<string, Object> = await this.call('POST', '/api/claim', { 'device': device });
    return jStr(r, 'token');
  }

  async credentials(): Promise<Record<string, Object>[]> {
    return jObjs(await this.call('GET', '/api/credentials', null), 'items');
  }

  /** mode 为 phone 时不把密码 / TOTP 发上去（服务器只存元数据）。password / totp 为 null 表示不改。 */
  async saveCredential(id: string, site: string, username: string, password: string | null, totp: string | null,
    note: string, mode: string): Promise<Record<string, Object>> {
    const b: Record<string, Object> = { 'id': id, 'site': site, 'username': username, 'note': note, 'mode': mode };
    if (mode !== 'phone') {
      if (password !== null) {
        b['password'] = password;
      }
      if (totp !== null) {
        b['totp'] = totp;
      }
    }
    return await this.call('POST', '/api/credentials', b);
  }

  async deleteCredential(id: string): Promise<void> {
    try {
      await this.call('DELETE', '/api/credentials/' + encodeURIComponent(id), null);
    } catch (e) {
      if (!(e instanceof CompanionHttpError) || (e as CompanionHttpError).status !== 404) {
        throw e as Error;
      }
    }
  }

  async audit(limit: number): Promise<Record<string, Object>[]> {
    return jObjs(await this.call('GET', '/api/audit?limit=' + limit, null), 'items');
  }

  async requests(): Promise<Record<string, Object>[]> {
    return jObjs(await this.call('GET', '/api/requests', null), 'items');
  }

  async respond(id: string, approve: boolean, username: string | null, password: string | null,
    totpCode: string | null): Promise<void> {
    const b: Record<string, Object> = { 'approve': approve };
    if (username !== null) {
      b['username'] = username;
    }
    if (password !== null) {
      b['password'] = password;
    }
    if (totpCode !== null) {
      b['totpCode'] = totpCode;
    }
    await this.call('POST', '/api/requests/' + encodeURIComponent(id), b);
  }

  async connectors(): Promise<Record<string, Object>[]> {
    return jObjs(await this.call('GET', '/api/connectors', null), 'items');
  }

  async connector(id: string, action: string, body: Record<string, Object>): Promise<Record<string, Object>> {
    return await this.call('POST', `/api/connectors/${encodeURIComponent(id)}/${action}`, body);
  }

  async terminalTicket(): Promise<Record<string, Object>> {
    return await this.call('POST', '/api/terminal/ticket', {});
  }
}

/** 连接阶段：连接中 / 未安装 / 需在服务器上清除配对 / 失败 / 就绪。 */
export type CompanionPhase = 'connecting' | 'not-installed' | 'needs-pairing' | 'failed' | 'ready';

export interface CompanionConn {
  phase: CompanionPhase;
  status: CompanionStatus | null;
  client: CompanionClient | null;
  error: string;
}

function conn(phase: CompanionPhase, status: CompanionStatus | null, client: CompanionClient | null,
  error: string): CompanionConn {
  const c: CompanionConn = { phase: phase, status: status, client: client, error: error };
  return c;
}

/**
 * 能力探测 + 自动配对：读 /api/status；装了且没人认领就 claim，令牌存手机安全存储；
 * 已有令牌先验一次（另一台手机已配对 / 服务器 reset-pairing 后旧令牌 401），失效且未认领时重新认领。
 */
export async function connectCompanion(api: ApiClient, instanceId: string, deviceName: string): Promise<CompanionConn> {
  try {
    const saved: string | null = await companionToken(instanceId);
    const c: CompanionClient = new CompanionClient(api, saved);
    let st: CompanionStatus = await c.status();
    if (!st.installed) {
      return conn('not-installed', st, null, st.error);
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      if (!c.token) {
        if (st.claimed) {
          return conn('needs-pairing', st, null, '');
        }
        const t: string = await c.claim(deviceName);
        if (!t) {
          return conn('failed', st, null, T('the_extension_returned_no_pairing'));
        }
        await setCompanionToken(instanceId, t);
        c.token = t;
      }
      try {
        await c.call('GET', '/api/credentials', null);
        return conn('ready', st, c, '');
      } catch (e) {
        if (e instanceof CompanionHttpError && (e as CompanionHttpError).status === 401) {
          await setCompanionToken(instanceId, null);
          c.token = null;
          st = await c.status();
          continue;
        }
        throw e as Error;
      }
    }
    return conn('needs-pairing', st, null, '');
  } catch (e) {
    const err: Error = e as Error;
    const text: string = e instanceof ApiError ? `${(e as ApiError).code}: ${err.message}` : err.message;
    if (e instanceof ApiError && (e as ApiError).code === 'preview-empty') {
      // 零字节关闭：先对照判断是不是「没装 / 没运行」，再考虑线路（1.1.1）
      return conn('failed', null, null, silentErrorText(await diagnoseSilentClose(api), text));
    }
    return conn('failed', null, null, text);
  }
}

/** 零字节关闭的判定码：可能未安装或未运行 / 有进程但不回应。 */
export const SILENT_ABSENT_CODE: string = 'companion-silent';
export const SILENT_NOANSWER_CODE: string = 'companion-noanswer';

/** 按对照判定改写错误文字（保留原始错误供复制诊断）。pipe 时原样返回。 */
export function silentErrorText(verdict: SilentVerdict, original: string): string {
  if (verdict === 'absent') {
    return `${SILENT_ABSENT_CODE}: ${original}`;
  }
  if (verdict === 'noanswer') {
    return `${SILENT_NOANSWER_CODE}: ${original}`;
  }
  return original;
}

/* ── MCP 一键加到 DSH（写 mcp-manager servers.<name>，即时生效） ── */

export interface McpSlot {
  /** 当前 servers.<name>（没有为 null）。 */
  current: Record<string, Object> | null;
  revision: number;
}

/** 返回 null 表示宿主设置里没有 mcp-manager（MCP 管理器没加载）。 */
export function findMcp(settings: HostSettingsInfo | null, name: string): McpSlot | null {
  if (!settings) {
    return null;
  }
  for (const ns of settings.namespaces) {
    if (ns.ns === MCP_NS) {
      const value: Record<string, Object> | null = ns.value !== undefined && ns.value !== null &&
        typeof ns.value === 'object' ? ns.value as Record<string, Object> : null;
      const servers: Record<string, Object> | null = jObj(value, 'servers');
      const slot: McpSlot = { current: jObj(servers, name), revision: ns.revision };
      return slot;
    }
  }
  return null;
}

export function mcpAdded(settings: HostSettingsInfo | null, name: string, url: string): boolean {
  const slot: McpSlot | null = findMcp(settings, name);
  if (!slot || !slot.current) {
    return false;
  }
  return jStr(slot.current, 'url') === url && slot.current['enabled'] !== false;
}

/** 加到 DSH。返回 null 表示成功（或已存在），否则返回说明文字。 */
export async function addMcpToDsh(api: ApiClient, name: string, url: string, registerHint: string): Promise<string | null> {
  const settings: HostSettingsInfo = await api.getHostSettings();
  const slot: McpSlot | null = findMcp(settings, name);
  if (!slot) {
    return TF('this_hosts_settings_have_no_mcp', registerHint);
  }
  if (slot.current && jStr(slot.current, 'url') === url && slot.current['enabled'] !== false) {
    return null;
  }
  const entry: Record<string, Object> = {
    'transport': 'streamable-http', 'url': url, 'enabled': true, 'toolLoading': 'eager', 'startupTimeoutMs': 60000
  };
  await api.setHostSetting(MCP_NS, ['servers', name], entry, slot.revision);
  return null;
}

/* ── 服务器浏览器状态（6080 /api/status） ── */

export interface BrowserStatus {
  reachable: boolean;
  ok: boolean;
  version: string;
  resolution: string;
  vnc: boolean;
  vncPassword: boolean;
  cdp: boolean;
  browser: string;
  tabs: number;
  activeTitle: string;
  activeUrl: string;
  mcp: boolean;
  mcpUrl: string;
  proxy: boolean;
  proxyPort: number;
  error: string;
}

function browserDown(error: string): BrowserStatus {
  const s: BrowserStatus = {
    reachable: false, ok: false, version: '', resolution: '', vnc: false, vncPassword: false, cdp: false, browser: '',
    tabs: 0, activeTitle: '', activeUrl: '', mcp: false, mcpUrl: '', proxy: false, proxyPort: 0, error: error
  };
  return s;
}

export function parseBrowserStatus(j: Record<string, Object> | null): BrowserStatus {
  if (!j || jStr(j, 'service') !== 'dsh-server-browser') {
    return browserDown(TF('port_is_not_the_dsh_server_browser', BROWSER_WEB_PORT));
  }
  const cdp: Record<string, Object> | null = jObj(j, 'cdp');
  const vnc: Record<string, Object> | null = jObj(j, 'vnc');
  const mcp: Record<string, Object> | null = jObj(j, 'mcp');
  const proxy: Record<string, Object> | null = jObj(j, 'proxy');
  const s: BrowserStatus = {
    reachable: true, ok: jBool(j, 'ok'), version: jStr(j, 'version'), resolution: jStr(j, 'resolution'),
    vnc: jBool(vnc, 'up'), vncPassword: jBool(vnc, 'password'), cdp: jBool(cdp, 'up'), browser: jStr(cdp, 'browser'),
    tabs: jNum(cdp, 'tabs', 0), activeTitle: jStr(cdp, 'activeTitle'), activeUrl: jStr(cdp, 'activeUrl'),
    mcp: jBool(mcp, 'up'), mcpUrl: jStr(mcp, 'url'), proxy: jBool(proxy, 'up'), proxyPort: jNum(proxy, 'port', 0), error: ''
  };
  return s;
}

/** 经管道读服务器浏览器状态。管道本身失败抛 ApiError；端口没服务返回 reachable=false。 */
export async function fetchBrowserStatus(api: ApiClient): Promise<BrowserStatus> {
  const r: PipeResponse = await pipeHttpRetry(api, BROWSER_WEB_PORT, 'GET', '/api/status', {}, null, 20000);
  if (isPortDownPage(r)) {
    return browserDown(TF('nothing_is_listening_on_port_on_the_2', BROWSER_WEB_PORT));
  }
  if (r.status < 200 || r.status >= 300) {
    return browserDown(`HTTP ${r.status}: ${r.body.substring(0, 160)}`);
  }
  return parseBrowserStatus(parseObj(r.body));
}
