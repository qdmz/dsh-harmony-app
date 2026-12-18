/**
 * 1.0.7：Agent 管理 + 多 Agent 协作群（服务器扩展包 dsh-mobile-companion 的 agents / groups 模块）。
 *
 * 走既有扩展包通道（PreviewPipe → 127.0.0.1:8932，x-companion-token），与凭据 / 连接器 / 终端相同。
 * 能力探测：/api/status 的 features 含 "agents" / "groups"（或 modules.agents / modules.groups）。
 * 路由前缀默认 /api（hub 只放行 /api/*）；扩展包在状态里给了 agentsBase 时用它，/api 下 404 时回落 /v1 再试一次。
 *
 *  GET    {base}/agents                 列表（含扫描结果）
 *  POST   {base}/agents/scan            重新扫描 PATH
 *  POST   {base}/agents                 增 / 改自定义 Agent，或改内置 Agent 的 enabled / defaultPermission
 *  DELETE {base}/agents/:id             删除自定义 Agent
 *  POST   {base}/agents/:id/test        跑一句 hello，返回耗时与输出片段
 *  POST   {base}/groups                 { goal, mode, members:[{agentId, permission}], cwd, leadAgentId }
 *  GET    {base}/groups / {base}/groups/:id
 *  POST   {base}/groups/:id/cancel
 *  POST   {base}/groups/:id/approve     { itemId, allow }
 */
import { ApiClient } from './ApiClient';
import {
  CompanionClient, CompanionConn, CompanionHttpError, companionHas, connectCompanion, jBool, jNum, jObj, jObjs, jStr
} from './Companion';
import { T, TF } from './I18n';

export const FEATURE_AGENTS: string = 'agents';
export const FEATURE_GROUPS: string = 'groups';

export const PERM_ASK: string = 'ask';
export const PERM_AUTO: string = 'auto';
export const PERM_READONLY: string = 'readonly';

export const MODE_SPLIT: string = 'split';
export const MODE_PARALLEL: string = 'parallel';

export const AGENT_DSH: string = 'dsh';

/** 扩展包升级命令（已装旧版时重新跑安装脚本即升级到带 agents / groups 的版本）。 */
export const AGENTS_INSTALL_MODULES: string[] = ['all', 'agents'];

export class AgentInfo {
  id: string = '';
  name: string = '';
  /** builtin / custom */
  kind: string = 'builtin';
  /** cli / openai / dsh */
  type: string = 'cli';
  version: string = '';
  available: boolean = false;
  enabled: boolean = false;
  defaultPermission: string = PERM_ASK;
  /** 命令名（内置为 bin，自定义为模板的第一个词）。 */
  command: string = '';
  /** 自定义 cli 的命令模板（如 mycli -p {prompt}）。 */
  template: string = '';
  /** 命令在服务器上的完整路径（扫描结果）。 */
  path: string = '';
  cwd: string = '';
  timeoutSec: number = 0;
  baseUrl: string = '';
  model: string = '';
  hasApiKey: boolean = false;
  /** 自定义 cli 的环境变量（秘密只回 key + hasValue，不回值）。 */
  env: AgentEnvVar[] = [];
  icon: string = '';
  /** local（本机命令）/ remote（OpenAI 兼容服务）。 */
  location: string = '';
  error: string = '';
}

export class AgentEnvVar {
  key: string = '';
  value: string = '';
  secret: boolean = true;
  hasValue: boolean = false;
}

export class AgentTestResult {
  ok: boolean = false;
  ms: number = 0;
  output: string = '';
  error: string = '';
}

export class GroupApproval {
  itemId: string = '';
  agentId: string = '';
  kind: string = '';
  title: string = '';
  detail: string = '';
  status: string = 'pending';
}

export class GroupMember {
  agentId: string = '';
  name: string = '';
  permission: string = PERM_ASK;
  status: string = 'queued';
  task: string = '';
  output: string = '';
  error: string = '';
  startedAt: number = 0;
  endedAt: number = 0;
  /** 已用时（毫秒）。 */
  ms: number = 0;
  /** 每次询问：plan（只读出方案）→ 审批 → apply（执行）；其余 run。 */
  phase: string = '';
  approvals: GroupApproval[] = [];
}

export class GroupInfo {
  id: string = '';
  goal: string = '';
  mode: string = MODE_PARALLEL;
  cwd: string = '';
  leadAgentId: string = '';
  status: string = 'running';
  conclusion: string = '';
  conclusionStatus: string = '';
  /** 分工做：汇总者拆分的方案输出。 */
  planOutput: string = '';
  planStatus: string = '';
  phase: string = '';
  error: string = '';
  createdAt: number = 0;
  updatedAt: number = 0;
  members: GroupMember[] = [];
}

/** 新建群的成员。 */
export class GroupMemberSpec {
  agentId: string = '';
  permission: string = PERM_ASK;

  constructor(agentId: string, permission: string) {
    this.agentId = agentId;
    this.permission = permission;
  }
}

/** 自定义 Agent 表单（POST /agents）。秘密值只上传到服务器加密库，App 不留存。 */
export class AgentDraft {
  id: string = '';
  name: string = '';
  type: string = 'cli';
  /** 命令模板（扩展包字段 template）。 */
  command: string = '';
  cwd: string = '';
  /** 多行 KEY=VALUE；值留空 = 保留服务器上的原值（秘密）。 */
  envText: string = '';
  timeoutSec: number = 600;
  baseUrl: string = '';
  model: string = '';
  /** 空串 = 不修改已存的 Key。 */
  apiKey: string = '';
  defaultPermission: string = PERM_ASK;
  enabled: boolean = true;
}

function numOrDate(o: Record<string, Object>, k: string): number {
  const n: number = jNum(o, k, 0);
  if (n > 0) {
    return n;
  }
  const s: string = jStr(o, k);
  if (s) {
    const t: number = Date.parse(s);
    return isNaN(t) ? 0 : t;
  }
  return 0;
}

export function parseAgent(o: Record<string, Object>): AgentInfo {
  const a: AgentInfo = new AgentInfo();
  a.id = jStr(o, 'id');
  a.name = jStr(o, 'name') || a.id;
  a.kind = jStr(o, 'kind') || 'builtin';
  a.type = jStr(o, 'type') || 'cli';
  a.version = jStr(o, 'version');
  a.available = jBool(o, 'available');
  a.enabled = o['enabled'] === undefined ? a.available : jBool(o, 'enabled');
  const p: string = jStr(o, 'defaultPermission');
  a.defaultPermission = p === PERM_AUTO || p === PERM_READONLY ? p : PERM_ASK;
  a.command = jStr(o, 'command');
  a.template = jStr(o, 'template');
  a.path = jStr(o, 'path');
  a.cwd = jStr(o, 'cwd');
  a.timeoutSec = jNum(o, 'timeoutSec', jNum(o, 'timeout', 0));
  a.baseUrl = jStr(o, 'baseUrl');
  a.model = jStr(o, 'model');
  a.hasApiKey = jBool(o, 'hasApiKey');
  a.env = jObjs(o, 'env').map((e: Record<string, Object>) => {
    const v: AgentEnvVar = new AgentEnvVar();
    v.key = jStr(e, 'key');
    v.secret = e['secret'] !== false;
    v.value = v.secret ? '' : jStr(e, 'value');
    v.hasValue = v.secret ? jBool(e, 'hasValue') : true;
    return v;
  });
  a.icon = jStr(o, 'icon');
  a.location = jStr(o, 'location');
  const err: string = jStr(o, 'error');
  a.error = err === 'not-found' || err === 'not-scanned' ? '' : err;
  return a;
}

function parseApproval(o: Record<string, Object>, agentId: string): GroupApproval {
  const ap: GroupApproval = new GroupApproval();
  ap.itemId = jStr(o, 'itemId') || jStr(o, 'id');
  ap.agentId = jStr(o, 'agentId') || agentId;
  ap.kind = jStr(o, 'kind') || jStr(o, 'type');
  ap.title = jStr(o, 'title');
  ap.detail = jStr(o, 'detail') || jStr(o, 'summary') || jStr(o, 'command') || jStr(o, 'path');
  ap.status = jStr(o, 'status') || 'pending';
  return ap;
}

function parseMember(o: Record<string, Object>): GroupMember {
  const m: GroupMember = new GroupMember();
  m.agentId = jStr(o, 'agentId') || jStr(o, 'id');
  m.name = jStr(o, 'name') || m.agentId;
  m.permission = jStr(o, 'permission') || PERM_ASK;
  m.status = jStr(o, 'status') || 'queued';
  m.task = jStr(o, 'task');
  m.output = jStr(o, 'output');
  m.error = jStr(o, 'error');
  m.startedAt = numOrDate(o, 'startedAt');
  m.endedAt = numOrDate(o, 'endedAt') || numOrDate(o, 'finishedAt');
  m.ms = jNum(o, 'ms', 0);
  m.phase = jStr(o, 'phase');
  const aps: Record<string, Object>[] = jObjs(o, 'approvals');
  m.approvals = aps.map((x: Record<string, Object>) => parseApproval(x, m.agentId));
  return m;
}

export function parseGroup(raw: Record<string, Object>): GroupInfo {
  const wrapped: Record<string, Object> | null = jObj(raw, 'group');
  const o: Record<string, Object> = wrapped !== null ? wrapped : raw;
  const g: GroupInfo = new GroupInfo();
  g.id = jStr(o, 'id') || jStr(o, 'groupId');
  g.goal = jStr(o, 'goal');
  g.mode = jStr(o, 'mode') === MODE_SPLIT ? MODE_SPLIT : MODE_PARALLEL;
  g.cwd = jStr(o, 'cwd');
  g.leadAgentId = jStr(o, 'leadAgentId');
  g.status = jStr(o, 'status') || 'queued';
  const conc: Record<string, Object> | null = jObj(o, 'conclusion');
  if (conc !== null) {
    g.conclusion = jStr(conc, 'output');
    g.conclusionStatus = jStr(conc, 'status');
  } else {
    g.conclusion = jStr(o, 'conclusion');
  }
  const plan: Record<string, Object> | null = jObj(o, 'plan');
  if (plan !== null) {
    g.planOutput = jStr(plan, 'output');
    g.planStatus = jStr(plan, 'status');
  }
  g.phase = jStr(o, 'phase');
  g.error = jStr(o, 'error') || (conc !== null ? jStr(conc, 'error') : '');
  g.createdAt = numOrDate(o, 'createdAt');
  g.updatedAt = numOrDate(o, 'updatedAt');
  g.members = jObjs(o, 'members').map((x: Record<string, Object>) => parseMember(x));
  // 群级审批列表（扩展包放在 group.approvals，带 agentId）按 agentId 归到成员下（去重）
  const top: Record<string, Object>[] = jObjs(o, 'approvals');
  for (const x of top) {
    const ap: GroupApproval = parseApproval(x, '');
    for (const m of g.members) {
      if (m.agentId === ap.agentId && !m.approvals.some((y: GroupApproval) => y.itemId === ap.itemId)) {
        m.approvals.push(ap);
      }
    }
  }
  return g;
}

/** 群是否已结束（不再轮询）。 */
export function groupFinished(status: string): boolean {
  return status === 'done' || status === 'failed' || status === 'cancelled';
}

export function pendingApprovals(m: GroupMember): GroupApproval[] {
  return m.approvals.filter((a: GroupApproval) => a.status === 'pending');
}

/** 成员 / 群状态的显示文字。 */
export function statusLabel(status: string): string {
  if (status === 'queued') {
    return T('ag_status_queued');
  }
  if (status === 'running') {
    return T('ag_status_running');
  }
  if (status === 'planning') {
    return T('ag_status_planning');
  }
  if (status === 'synthesizing') {
    return T('ag_status_synthesizing');
  }
  if (status === 'waiting-approval') {
    return T('ag_status_waiting_approval');
  }
  if (status === 'done') {
    return T('ag_status_done');
  }
  if (status === 'failed') {
    return T('ag_status_failed');
  }
  if (status === 'cancelled') {
    return T('ag_status_cancelled');
  }
  return status;
}

/** 状态药丸色调：ok / bad / neutral。 */
export function statusTone(status: string): string {
  if (status === 'done') {
    return 'ok';
  }
  if (status === 'failed') {
    return 'bad';
  }
  return 'neutral';
}

export function permissionLabel(p: string): string {
  if (p === PERM_AUTO) {
    return T('ag_perm_auto');
  }
  if (p === PERM_READONLY) {
    return T('ag_perm_readonly');
  }
  return T('ag_perm_ask');
}

export function permissionGlyph(p: string): string {
  if (p === PERM_AUTO) {
    return '✓✓';
  }
  if (p === PERM_READONLY) {
    return '◉';
  }
  return '⛉';
}

export function permissionValues(): string[] {
  return [PERM_ASK, PERM_AUTO, PERM_READONLY];
}

export function permissionLabels(): string[] {
  return [T('ag_perm_ask'), T('ag_perm_auto'), T('ag_perm_readonly')];
}

/** 页底说明（随模式变），lead 为汇总者名称。 */
export function groupFootnote(mode: string, lead: string): string {
  const who: string = lead ? lead : T('ag_the_lead');
  return mode === MODE_SPLIT ? TF('ag_foot_split', who) : TF('ag_foot_parallel', who);
}

/** 图标：按 id / 名称挑一个短字与品牌色（不打包第三方商标图）。 */
export function agentGlyph(idOrName: string): string {
  const k: string = idOrName.toLowerCase();
  if (k.indexOf('claude') >= 0) {
    return '✱';
  }
  if (k.indexOf('codex') >= 0) {
    return '>_';
  }
  if (k.indexOf('gemini') >= 0) {
    return '✦';
  }
  if (k.indexOf('qwen') >= 0) {
    return 'Q';
  }
  if (k.indexOf('opencode') >= 0) {
    return '▣';
  }
  if (k === 'pi' || k.startsWith('pi-')) {
    return 'π';
  }
  if (k === AGENT_DSH || k.indexOf('dsh') >= 0 || k.indexOf('deepseek') >= 0) {
    return 'D';
  }
  const first: string = idOrName.trim().substring(0, 1).toUpperCase();
  return first ? first : '·';
}

export function agentColor(idOrName: string): string {
  const k: string = idOrName.toLowerCase();
  if (k.indexOf('claude') >= 0) {
    return '#D97757';
  }
  if (k.indexOf('codex') >= 0) {
    return '#4A5BD4';
  }
  if (k.indexOf('gemini') >= 0) {
    return '#3B82F6';
  }
  if (k.indexOf('qwen') >= 0) {
    return '#615CED';
  }
  if (k.indexOf('opencode') >= 0) {
    return '#5A6070';
  }
  if (k === 'pi' || k.startsWith('pi-')) {
    return '#5A6070';
  }
  if (k === AGENT_DSH || k.indexOf('dsh') >= 0 || k.indexOf('deepseek') >= 0) {
    return '#4D6BFE';
  }
  return '#7C8292';
}

/** 行副标题：版本 x · 本机 · 命令可用（OpenAI 兼容：模型 · 远程服务 · 已配置）。 */
export function agentSubtitle(a: AgentInfo): string {
  const parts: string[] = [];
  if (a.type === 'openai') {
    parts.push(a.model ? TF('ag_model_x', a.model) : 'OpenAI');
    parts.push(T('ag_remote'));
    parts.push(a.available ? T('ag_configured') : T('ag_not_configured'));
  } else {
    if (a.version) {
      parts.push(TF('ag_version_x', a.version));
    }
    parts.push(T('ag_local'));
    parts.push(a.available ? T('ag_cmd_available') : T('ag_cmd_unavailable'));
  }
  if (a.kind === 'custom') {
    parts.push(T('ag_custom'));
  }
  return parts.join(' · ');
}

/** 编辑表单用：env → 多行文字（秘密只回显 KEY=，留空保留原值）。 */
export function envToText(env: AgentEnvVar[]): string {
  return env.map((e: AgentEnvVar) => e.key + '=' + (e.secret ? '' : e.value)).join('\n');
}

/** 多行 KEY=VALUE → 扩展包 env 数组（一律按秘密存服务器加密库；值留空 = 保留原值）。 */
export function parseEnvText(text: string): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  text.split('\n').forEach((line: string) => {
    const l: string = line.trim();
    if (!l || l.startsWith('#')) {
      return;
    }
    const i: number = l.indexOf('=');
    const key: string = (i > 0 ? l.substring(0, i) : l).trim();
    if (!key) {
      return;
    }
    const e: Record<string, Object> = { 'key': key, 'secret': true, 'value': i > 0 ? l.substring(i + 1) : '' };
    out.push(e);
  });
  return out;
}

/** 扩展包 agents / groups 接口。 */
export class AgentsClient {
  private hub: CompanionClient;
  private base: string;
  private probed: boolean = false;

  constructor(hub: CompanionClient, base: string) {
    this.hub = hub;
    this.base = base ? base : '/api';
  }

  private async call(method: string, path: string, body: Record<string, Object> | null): Promise<Record<string, Object>> {
    try {
      const r: Record<string, Object> = await this.hub.call(method, this.base + path, body);
      this.probed = true;
      return r;
    } catch (e) {
      if (!this.probed && e instanceof CompanionHttpError && (e as CompanionHttpError).status === 404 &&
        this.base === '/api') {
        this.base = '/v1';
        this.probed = true;
        return await this.hub.call(method, this.base + path, body);
      }
      throw e as Error;
    }
  }

  async agents(): Promise<AgentInfo[]> {
    const r: Record<string, Object> = await this.call('GET', '/agents', null);
    const items: Record<string, Object>[] = jObjs(r, 'items').length > 0 ? jObjs(r, 'items') : jObjs(r, 'agents');
    return items.map((o: Record<string, Object>) => parseAgent(o));
  }

  async scan(): Promise<AgentInfo[]> {
    const r: Record<string, Object> = await this.call('POST', '/agents/scan', {});
    const items: Record<string, Object>[] = jObjs(r, 'items').length > 0 ? jObjs(r, 'items') : jObjs(r, 'agents');
    if (items.length === 0) {
      return await this.agents();
    }
    return items.map((o: Record<string, Object>) => parseAgent(o));
  }

  /** 改内置 Agent 的启用 / 默认权限（只发这两个字段）。 */
  async setFlags(a: AgentInfo, enabled: boolean, perm: string): Promise<void> {
    const b: Record<string, Object> = { 'enabled': enabled, 'defaultPermission': perm };
    await this.call('POST', '/agents/' + encodeURIComponent(a.id), b);
  }

  async save(d: AgentDraft): Promise<AgentInfo> {
    const b: Record<string, Object> = { 'type': d.type, 'name': d.name, 'enabled': d.enabled };
    if (d.id) {
      b['id'] = d.id;
    }
    if (d.type === 'openai') {
      b['baseUrl'] = d.baseUrl;
      b['model'] = d.model;
      if (d.apiKey) {
        b['apiKey'] = d.apiKey;
      }
    } else {
      b['template'] = d.command;
      b['cwd'] = d.cwd;
      b['timeoutSec'] = d.timeoutSec;
      b['env'] = parseEnvText(d.envText);
      b['defaultPermission'] = d.defaultPermission;
    }
    const r: Record<string, Object> = await this.call('POST', '/agents', b);
    const one: Record<string, Object> | null = jObj(r, 'agent') !== null ? jObj(r, 'agent') : jObj(r, 'item');
    return parseAgent(one !== null ? one : r);
  }

  async remove(id: string): Promise<void> {
    await this.call('DELETE', '/agents/' + encodeURIComponent(id), null);
  }

  async test(id: string): Promise<AgentTestResult> {
    const res: AgentTestResult = new AgentTestResult();
    try {
      const r: Record<string, Object> = await this.call('POST', '/agents/' + encodeURIComponent(id) + '/test', {});
      res.ok = r['ok'] === undefined ? !jStr(r, 'error') : jBool(r, 'ok');
      res.ms = jNum(r, 'ms', jNum(r, 'elapsedMs', jNum(r, 'durationMs', 0)));
      res.output = jStr(r, 'output') || jStr(r, 'snippet') || jStr(r, 'stdout');
      res.error = jStr(r, 'error');
    } catch (e) {
      res.ok = false;
      res.error = (e as Error).message;
    }
    return res;
  }

  async createGroup(goal: string, mode: string, members: GroupMemberSpec[], cwd: string, leadAgentId: string): Promise<GroupInfo> {
    const ms: Record<string, Object>[] = members.map((m: GroupMemberSpec) => {
      const o: Record<string, Object> = { 'agentId': m.agentId, 'permission': m.permission };
      return o;
    });
    const b: Record<string, Object> = {
      'goal': goal, 'mode': mode, 'members': ms, 'cwd': cwd, 'leadAgentId': leadAgentId
    };
    return parseGroup(await this.call('POST', '/groups', b));
  }

  async groups(): Promise<GroupInfo[]> {
    const r: Record<string, Object> = await this.call('GET', '/groups', null);
    const items: Record<string, Object>[] = jObjs(r, 'items').length > 0 ? jObjs(r, 'items') : jObjs(r, 'groups');
    return items.map((o: Record<string, Object>) => parseGroup(o));
  }

  async group(id: string): Promise<GroupInfo> {
    return parseGroup(await this.call('GET', '/groups/' + encodeURIComponent(id), null));
  }

  async cancel(id: string): Promise<void> {
    await this.call('POST', '/groups/' + encodeURIComponent(id) + '/cancel', {});
  }

  async approve(id: string, itemId: string, allow: boolean): Promise<void> {
    const b: Record<string, Object> = { 'itemId': itemId, 'allow': allow };
    await this.call('POST', '/groups/' + encodeURIComponent(id) + '/approve', b);
  }
}

/** 连接结果：phase 同 CompanionGate（connecting / not-installed / needs-pairing / failed / ready）。 */
export interface AgentsConn {
  phase: string;
  error: string;
  version: string;
  hasAgents: boolean;
  hasGroups: boolean;
  client: AgentsClient | null;
}

/** 能力探测 + 认领（复用扩展包连接），再看 features 里有没有 agents / groups。 */
export async function connectAgents(api: ApiClient, instanceId: string, deviceName: string): Promise<AgentsConn> {
  const c: CompanionConn = await connectCompanion(api, instanceId, deviceName);
  const hasAgents: boolean = companionHas(c.status, FEATURE_AGENTS);
  const hasGroups: boolean = companionHas(c.status, FEATURE_GROUPS);
  const r: AgentsConn = {
    phase: c.phase, error: c.error, version: c.status !== null ? c.status.version : '',
    hasAgents: hasAgents, hasGroups: hasGroups,
    client: c.client !== null ? new AgentsClient(c.client, '/api') : null
  };
  return r;
}
