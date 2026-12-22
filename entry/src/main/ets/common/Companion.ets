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
  /**
   * 未安装时的细分（1.1.2，对齐安卓 1.1.8）：absent = 宿主回「端口没服务」页（值得唤醒重试）；
   * foreign = 端口上是别的服务；error = 其它 HTTP 错误；装好时为空。
   */
  reason: string;
}

/** 1.0.7：扩展包是否带某能力（features 数组或 modules.<name> 为 true）。 */
export function companionHas(s: CompanionStatus | null, feature: string): boolean {
  return s !== null && s.installed && s.features.indexOf(feature) >= 0;
}

function notInstalled(error: string, reason: string): CompanionStatus {
  const s: CompanionStatus = {
    installed: false, version: '', mode: '', claimed: false, credentials: false, connectors: false,
    terminalInstalled: false, terminalUp: false, terminalPort: TERM_PORT, browserCdp: false, browserMcp: false,
    pending: 0, features: [], error: error, reason: reason
  };
  return s;
}

export function parseCompanionStatus(j: Record<string, Object> | null): CompanionStatus {
  if (!j || jStr(j, 'service') !== 'dsh-mobile-companion') {
    return notInstalled(TF('port_is_not_dsh_mobile_companion', HUB_PORT), 'foreign');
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
    features: features, error: '', reason: ''
  };
  return s;
}

/** 扩展包 HTTP 错误（hub 回的 4xx/5xx）。 */
export class CompanionHttpError extends Error {
  status: number;
  body: Record<string, Object> | null;
  /** 宿主回的是「电脑上这个端口没有服务」页（1.1.2）。 */
  portDown: boolean = false;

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
      const down: CompanionHttpError = new CompanionHttpError(502, null, TF('nothing_is_listening_on_port_on_the', HUB_PORT));
      down.portDown = true;
      throw down;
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
      const down: boolean = e instanceof CompanionHttpError && (e as CompanionHttpError).portDown;
      return notInstalled((e as Error).message, down ? 'absent' : 'error');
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
 *
 * 1.1.2（对齐安卓 1.1.8 / 扩展包 companion 1.0.9）：8932 没回应（端口没服务 / 零字节关闭 / 半截关闭）时先别说「未安装」——
 * 调唤醒器（/api/dsh-companion/v1/wake，宿主装了 companion 的 DSH 插件才有）并按 WAKE_BACKOFF_MS 退避重读约 13 秒；
 * 「正在唤醒」文字、是否在唤醒、「不等了」、强制唤醒都经 AppStorage（KEY_WAKE_*）与 CompanionGate 交换，各页不用改签名。
 * 仍不行时：唤醒器确认没装 → not-installed；装过（手机有令牌 / 唤醒器看到安装配置或插件形态）→ companion-notrunning；
 * 其余 → companion-silent（可能未安装或未运行）。
 */
export async function connectCompanion(api: ApiClient, instanceId: string, deviceName: string,
  allowWake: boolean = true): Promise<CompanionConn> {
  const force: boolean = AppStorage.get<boolean>(KEY_WAKE_FORCE) === true;
  AppStorage.setOrCreate<boolean>(KEY_WAKE_FORCE, false);
  AppStorage.setOrCreate<number>(KEY_WAKE_RETRIES, 0);
  AppStorage.setOrCreate<string>(KEY_WAKE_DIAG, '');
  setWakeUi('', false);
  let saved: string | null = null;
  let wake: WakeResult | null = null;
  try {
    saved = await companionToken(instanceId);
    const c: CompanionClient = new CompanionClient(api, saved);
    let p: HubProbe = await probeHub(c);
    if (!probeOk(p) && allowWake && (force || probeRetryable(p))) {
      const w: WakeOutcome = await wakeAndRetryHub(api, c, p);
      p = w.probe;
      wake = w.wake;
      AppStorage.setOrCreate<number>(KEY_WAKE_RETRIES, w.retries);
      AppStorage.setOrCreate<string>(KEY_WAKE_DIAG, `retries=${w.retries} ` + wakeSummary(wake));
    }
    if (p.err !== null) {
      throw p.err;
    }
    let st: CompanionStatus = p.st as CompanionStatus;
    if (!st.installed) {
      if (st.reason === 'absent') {
        return absentConn(st, saved !== null, wake, st.error);
      }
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
      const verdict: SilentVerdict = await diagnoseSilentClose(api);
      if (verdict === 'absent') {
        return absentConn(null, saved !== null, wake, text);
      }
      return conn('failed', null, null, silentErrorText(verdict, text));
    }
    return conn('failed', null, null, text);
  } finally {
    setWakeUi('', false);
  }
}

/** 「没回应」的三种结论：唤醒器确认没装 / 装过但没在跑 / 判断不了。 */
function absentConn(st: CompanionStatus | null, hadToken: boolean, wake: WakeResult | null, original: string): CompanionConn {
  if (wakeConfirmsNotInstalled(wake)) {
    return conn('not-installed', st, null, original);
  }
  const seen: boolean = hadToken || (wake !== null && (wake.standaloneInstalled === 'yes' || wake.role === 'plugin'));
  return conn('failed', st, null, `${seen ? NOT_RUNNING_CODE : SILENT_ABSENT_CODE}: ${original}`);
}

export interface HubProbe {
  st: CompanionStatus | null;
  err: ApiError | null;
}

interface WakeOutcome {
  probe: HubProbe;
  wake: WakeResult | null;
  retries: number;
}

async function probeHub(c: CompanionClient): Promise<HubProbe> {
  try {
    const p: HubProbe = { st: await c.status(), err: null };
    return p;
  } catch (e) {
    if (e instanceof ApiError) {
      const p: HubProbe = { st: null, err: e as ApiError };
      return p;
    }
    throw e as Error;
  }
}

function probeOk(p: HubProbe): boolean {
  return p.st !== null && p.st.installed;
}

/** 值得唤醒并重试：宿主说端口没服务、零字节 / 半截关闭。端口被别的服务占、HTTP 错误、管道没建立都不重试。 */
export function probeRetryable(p: HubProbe): boolean {
  if (p.st !== null) {
    return !p.st.installed && p.st.reason === 'absent';
  }
  return p.err !== null && WAKE_RETRY_CODES.indexOf(p.err.code) >= 0;
}

async function wakeAndRetryHub(api: ApiClient, c: CompanionClient, first: HubProbe): Promise<WakeOutcome> {
  AppStorage.setOrCreate<boolean>(KEY_WAKE_SKIP, false);
  setWakeUi(T('cw_waking_companion'), true);
  const box: WakeBox = startWake(api);
  let last: HubProbe = first;
  let retries: number = 0;
  const ok: HubProbe | null = await wakeRetry<HubProbe>(async (i: number): Promise<HubProbe | null> => {
    if (i === 0) {
      return null;
    }
    const q: HubProbe = await probeHub(c);
    if (probeOk(q)) {
      return q;
    }
    last = q;
    return null;
  }, wakeSkipRequested, (n: number, ms: number) => {
    retries = n;
    setWakeUi(TF('cw_retrying_companion', n, wakeBudgetSeconds()), true);
  }, WAKE_BACKOFF_MS);
  if (ok !== null) {
    const o: WakeOutcome = { probe: ok, wake: box.result, retries: retries };
    return o;
  }
  // 唤醒器可能还在等 dsh-companion up（最多约 15 秒）：没点「不等了」就再等它一会儿，然后最后读一次
  if (!wakeSkipRequested()) {
    setWakeUi(T('cw_waiting_waker'), true);
    await waitWake(box, 12000);
  }
  if (box.result !== null && box.result.available && !wakeSkipRequested()) {
    setWakeUi(T('cw_wake_done_checking'), true);
    const q: HubProbe = await probeHub(c);
    if (probeOk(q)) {
      const o: WakeOutcome = { probe: q, wake: box.result, retries: retries };
      return o;
    }
    last = q;
  }
  const o: WakeOutcome = { probe: last, wake: box.result, retries: retries };
  return o;
}

/* ── 唤醒器（companion 1.0.9 的 DSH 插件：/api/dsh-companion/v1/wake） ── */

export const WAKE_SERVICE: string = 'dsh-mobile-companion';
export const WAKE_PATH: string = '/api/dsh-companion/v1/wake';
/** 首次失败后的重试间隔（毫秒），合计约 13 秒（与安卓 CompanionWake.BACKOFF_MS 相同）。 */
export const WAKE_BACKOFF_MS: number[] = [500, 1000, 1500, 2000, 2500, 2500, 3000];
/** 值得唤醒重试的管道错误码（零字节关闭 / 半截关闭）。 */
export const WAKE_RETRY_CODES: string[] = ['preview-empty', 'preview-eof', 'preview-incomplete'];
/** 装过但唤醒 + 重试后仍不回应。 */
export const NOT_RUNNING_CODE: string = 'companion-notrunning';

/** AppStorage 键：唤醒进度文字 / 是否在唤醒 / 用户点了「不等了」/ 下次连接强制唤醒（「尝试拉起」）/ 重试次数 / 诊断行。 */
export const KEY_WAKE_STEP: string = 'companion_wake_step';
export const KEY_WAKE_WAKING: string = 'companion_wake_waking';
export const KEY_WAKE_SKIP: string = 'companion_wake_skip';
export const KEY_WAKE_FORCE: string = 'companion_wake_force';
export const KEY_WAKE_RETRIES: string = 'companion_wake_retries';
export const KEY_WAKE_DIAG: string = 'companion_wake_diag';

// 服务器上的拉起命令（页面显示、可复制）
export const COMPANION_UP_COMMAND: string = 'dsh-companion up';
export const COMPANION_DOCTOR_COMMAND: string = 'dsh-companion doctor';
export const COMPANION_SYSTEMD_START: string = 'sudo systemctl start dsh-companion.socket dsh-companion.service';
export const BROWSER_SYSTEMD_START: string = 'sudo systemctl start dsh-browser-web.socket dsh-browser.target';

/** 升级到会自动拉起的扩展包：重新运行一键安装命令（保留已装模块、数据与手机配对）。 */
export function companionUpgradeCommand(): string {
  return companionInstallCommand([], false, true);
}

export function wakeBudgetSeconds(): number {
  let sum: number = 0;
  for (const d of WAKE_BACKOFF_MS) {
    sum += d;
  }
  return Math.round(sum / 1000);
}

export function setWakeUi(step: string, waking: boolean): void {
  AppStorage.setOrCreate<string>(KEY_WAKE_STEP, step);
  AppStorage.setOrCreate<boolean>(KEY_WAKE_WAKING, waking);
}

/** 「不等了」。 */
export function requestWakeSkip(): void {
  AppStorage.setOrCreate<boolean>(KEY_WAKE_SKIP, true);
}

export function wakeSkipRequested(): boolean {
  return AppStorage.get<boolean>(KEY_WAKE_SKIP) === true;
}

/** 「尝试拉起」：下一次 connectCompanion 不论失败原因都先唤醒 + 重试。 */
export function requestForceWake(): void {
  AppStorage.setOrCreate<boolean>(KEY_WAKE_FORCE, true);
}

export interface WakeResult {
  /** 宿主上有唤醒接口（装了 companion 的 DSH 插件，1.0.9+）。 */
  available: boolean;
  ok: boolean;
  code: string;
  /** plugin（插件形态在本进程跑 hub）/ standalone（一键安装包，跑了 dsh-companion up）。 */
  mode: string;
  /** plugin / waker / idle / starting。 */
  role: string;
  /** 一键安装包配置在不在：yes / no / unknown。 */
  standaloneInstalled: string;
  hubUp: boolean;
  /** 服务器浏览器装没装：yes / no / unknown。 */
  browserInstalled: string;
  output: string;
  error: string;
}

function wakeUnavailable(error: string): WakeResult {
  const r: WakeResult = {
    available: false, ok: false, code: '', mode: '', role: '', standaloneInstalled: 'unknown', hubUp: false,
    browserInstalled: 'unknown', output: '', error: error
  };
  return r;
}

/** 唤醒器回包 → WakeResult（纯函数）。 */
export function parseWake(j: Record<string, Object> | null): WakeResult {
  if (j === null) {
    return wakeUnavailable('empty');
  }
  const sa: Object | undefined = j['standalone'];
  const standalone: string = sa === undefined ? 'unknown' :
    (sa !== null && typeof sa === 'object' ? 'yes' : 'no');
  const bi: Object | undefined = j['browserInstalled'];
  const browser: string = bi === true ? 'yes' : (bi === false ? 'no' : 'unknown');
  const errObj: Record<string, Object> | null = jObj(j, 'error');
  const r: WakeResult = {
    available: true, ok: j['ok'] === true, code: jStr(j, 'code'), mode: jStr(j, 'mode'), role: jStr(j, 'role'),
    standaloneInstalled: standalone, hubUp: jBool(j, 'hubUp'), browserInstalled: browser, output: jStr(j, 'output'),
    error: errObj !== null ? jStr(errObj, 'code') : jStr(j, 'error')
  };
  return r;
}

/** 解 extension/data 外层 {ok,status,body}（纯函数）。外层 ok:false / 404 / 非 JSON → available=false。 */
export function unwrapWakeOuter(outer: Record<string, Object> | null): WakeResult {
  if (outer === null) {
    return wakeUnavailable('empty');
  }
  if (outer['ok'] === false) {
    const code: string = jStr(outer, 'code') || jStr(jObj(parseObj(jStr(outer, 'body')), 'error'), 'code');
    return wakeUnavailable(code || 'extension-data-failed');
  }
  const status: number = jNum(outer, 'status', 200);
  const inner: Record<string, Object> | null = parseObj(jStr(outer, 'body'));
  if (status === 404 || inner === null) {
    return wakeUnavailable(status === 404 ? 'not-found' : `non-json (HTTP ${status})`);
  }
  const r: WakeResult = parseWake(inner);
  if (status >= 400) {
    r.ok = false;
    r.error = r.error || `HTTP ${status}`;
  }
  return r;
}

/** 唤醒器确认「这台宿主确实没装扩展包」：没有一键安装包配置，插件形态也没在跑 hub。 */
export function wakeConfirmsNotInstalled(r: WakeResult | null): boolean {
  return r !== null && r.available && r.standaloneInstalled === 'no' && r.role !== 'plugin' && !r.hubUp;
}

/** 唤醒器确认服务器浏览器没装（没有 /etc/dsh-browser/config.env）。 */
export function wakeConfirmsBrowserNotInstalled(r: WakeResult | null): boolean {
  return r !== null && r.available && r.browserInstalled === 'no';
}

/** 给「复制诊断」的一行。 */
export function wakeSummary(r: WakeResult | null): string {
  if (r === null) {
    return 'wake=pending';
  }
  if (!r.available) {
    return 'wake=unavailable' + (r.error ? ` (${r.error})` : '');
  }
  const tail: string[] = r.output.trim().split('\n').filter((l: string) => l.trim().length > 0).slice(-6);
  return `wake=${r.code} ok=${r.ok} mode=${r.mode} role=${r.role} standalone=${r.standaloneInstalled} hubUp=${r.hubUp}` +
    (tail.length > 0 ? '\n' + tail.map((l: string) => '  | ' + l).join('\n') : '');
}

/** 调唤醒器（POST 唤醒 / GET 只读）。不抛错：service-unknown 等一律视为没有唤醒器。 */
export async function callWake(api: ApiClient, method: string): Promise<WakeResult> {
  try {
    const post: boolean = method !== 'GET';
    const outer: Record<string, Object> = await api.extensionData(WAKE_SERVICE, method, WAKE_PATH,
      post ? '{}' : null, post ? 'application/json' : null);
    return unwrapWakeOuter(outer);
  } catch (e) {
    if (e instanceof ApiError) {
      return wakeUnavailable((e as ApiError).code || (e as Error).message);
    }
    return wakeUnavailable((e as Error).message || 'error');
  }
}

/** 后台进行中的唤醒调用。 */
export class WakeBox {
  done: boolean = false;
  result: WakeResult | null = null;
}

export function startWake(api: ApiClient): WakeBox {
  const box: WakeBox = new WakeBox();
  callWake(api, 'POST').then((r: WakeResult) => {
    box.result = r;
    box.done = true;
  }).catch((e: Error) => {
    box.result = wakeUnavailable(e.message);
    box.done = true;
  });
  return box;
}

function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

/** 等后台唤醒结束，最多 maxMs；用户点「不等了」立即返回。 */
export async function waitWake(box: WakeBox, maxMs: number): Promise<void> {
  let waited: number = 0;
  while (!box.done && waited < maxMs && !wakeSkipRequested()) {
    await sleepMs(250);
    waited += 250;
  }
}

/**
 * 通用退避重试：先立即试一次（attempt 第 0 次），失败后按 delays 等待再试；attempt 返回非 null 即成功。
 * cancelled 为 true（用户点了「不等了」）时提前结束返回 null；onWait 在每次等待前回调（第几次重试、等多少毫秒）。
 */
export async function wakeRetry<R>(attempt: (i: number) => Promise<R | null>, cancelled: () => boolean,
  onWait: (n: number, ms: number) => void, delays: number[]): Promise<R | null> {
  const first: R | null = await attempt(0);
  if (first !== null) {
    return first;
  }
  for (let i = 0; i < delays.length; i++) {
    if (cancelled()) {
      return null;
    }
    onWait(i + 1, delays[i]);
    // 分段睡，让「不等了」及时生效
    let left: number = delays[i];
    while (left > 0) {
      if (cancelled()) {
        return null;
      }
      const s: number = Math.min(left, 250);
      await sleepMs(s);
      left -= s;
    }
    const r: R | null = await attempt(i + 1);
    if (r !== null) {
      return r;
    }
  }
  return null;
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
  /** 宿主回「电脑上这个端口没有服务」页（1.1.2，值得唤醒重试）。 */
  portDown: boolean;
}

function browserDown(error: string, portDown: boolean): BrowserStatus {
  const s: BrowserStatus = {
    reachable: false, ok: false, version: '', resolution: '', vnc: false, vncPassword: false, cdp: false, browser: '',
    tabs: 0, activeTitle: '', activeUrl: '', mcp: false, mcpUrl: '', proxy: false, proxyPort: 0, error: error,
    portDown: portDown
  };
  return s;
}

export function parseBrowserStatus(j: Record<string, Object> | null): BrowserStatus {
  if (!j || jStr(j, 'service') !== 'dsh-server-browser') {
    return browserDown(TF('port_is_not_the_dsh_server_browser', BROWSER_WEB_PORT), false);
  }
  const cdp: Record<string, Object> | null = jObj(j, 'cdp');
  const vnc: Record<string, Object> | null = jObj(j, 'vnc');
  const mcp: Record<string, Object> | null = jObj(j, 'mcp');
  const proxy: Record<string, Object> | null = jObj(j, 'proxy');
  const s: BrowserStatus = {
    reachable: true, ok: jBool(j, 'ok'), version: jStr(j, 'version'), resolution: jStr(j, 'resolution'),
    vnc: jBool(vnc, 'up'), vncPassword: jBool(vnc, 'password'), cdp: jBool(cdp, 'up'), browser: jStr(cdp, 'browser'),
    tabs: jNum(cdp, 'tabs', 0), activeTitle: jStr(cdp, 'activeTitle'), activeUrl: jStr(cdp, 'activeUrl'),
    mcp: jBool(mcp, 'up'), mcpUrl: jStr(mcp, 'url'), proxy: jBool(proxy, 'up'), proxyPort: jNum(proxy, 'port', 0), error: '',
    portDown: false
  };
  return s;
}

/** 经管道读服务器浏览器状态。管道本身失败抛 ApiError；端口没服务返回 reachable=false。 */
export async function fetchBrowserStatus(api: ApiClient): Promise<BrowserStatus> {
  const r: PipeResponse = await pipeHttpRetry(api, BROWSER_WEB_PORT, 'GET', '/api/status', {}, null, 20000);
  if (isPortDownPage(r)) {
    return browserDown(TF('nothing_is_listening_on_port_on_the_2', BROWSER_WEB_PORT), true);
  }
  if (r.status < 200 || r.status >= 300) {
    return browserDown(`HTTP ${r.status}: ${r.body.substring(0, 160)}`, false);
  }
  return parseBrowserStatus(parseObj(r.body));
}
