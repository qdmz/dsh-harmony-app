
import { T } from './I18n';/**
 * 数据模型。字段名与形状以契约为准，逐个标注出处：
 *  - PairInvite / PairResultPlain：契约 §1 + 宿主 lib/relay/pairing-payload.cjs、lib/mobile/pairing.js
 *  - SessionSummary：宿主 lib/mobile/sessions.js 的列表行构造
 *  - ChatMessage：宿主 lib/mobile/history-derive.js 的 deriveMessages 折叠结果
 *  - DirListing / DirEntry：宿主 lib/mobile/directory-listing.js
 */

/** 连接候选的种类：lan = 局域网/直连/服务商线路；relay = 中转。 */
export type CandidateKind = 'lan' | 'relay';

export interface ConnectCandidate {
  url: string;
  kind: CandidateKind;
}

/** 二维码里的服务商线路（routes 一栏）。 */
export interface PairRoute {
  url: string;
  transport: string; // 'http' | 'tcp'
  name: string;
}

/**
 * 配对二维码载荷。二维码原文是：
 *   dshpair://v1?data=<encodeURIComponent(JSON.stringify(payload))>
 * payload 字段见 pairing-payload.cjs 的 pairingPayload()。
 */
export interface PairInvite {
  type: string; // 恒为 'dsh-pair'
  version: number; // 恒为 1（这是二维码格式版本，不是协议版本）
  name?: string; // 宿主机器名
  instanceId: string;
  code?: string; // 六位配对码（v1 老形状用；v2 不实现手输码，见 Pairing.ets 说明）
  proto?: number; // 宿主写死 2
  ticket: string; // 43 字符 base64url，解码后 32 字节；只在二维码里，绝不经过中转
  ticketId?: string; // 同步券消费时带：宿主靠请求体 ticketId 从一次性券表取票据
  relayUrl?: string;
  relayUrls?: string[];
  lanUrls?: string[];
  directUrl?: string;
  tcpUrl?: string;
  ipv6Candidates?: string[];
  routes?: PairRoute[];
}

/** 配对回包解封后的明文（契约 §1.7 + pairing.js 的 payload 构造）。 */
export interface PairResultPlain {
  ok: boolean;
  proto: number; // v2 为 2，握手时定死、落盘
  instanceId: string;
  token: string; // T1 每设备凭据，与 cookie 值、deviceCredential 同一枚
  cookie: string; // 'dsh_lan=<token>'
  deviceId: string;
  deviceCredential: string;
  credentialExpiresAt: number; // 毫秒时间戳
  serverTime: number; // 毫秒，校准时钟用
  hostPlatform?: string;
  lanUrls?: string[];
  ipv6Candidates?: string[];
  directUrl?: string;
  tcpUrl?: string;
  cloudflareUrl?: string;
  historyKey?: string; // 历史 blob 实例密钥（宿主离线时解中转密文快照用），第一期只落盘不用
  permissions?: string[];
}

/** 本机设备身份：首次启动生成一次，之后固定（宿主凭据库按 keyId 认它）。 */
export interface DeviceIdentity {
  deviceKey: string; // 43 字符 base64url（32 字节设备主密钥）
  keyId: string; // 16 位小写十六进制
  deviceName: string;
}

/** 已配对的一台宿主（落盘的会话记录）。 */
export interface HostSession {
  instanceId: string;
  hostName: string;
  proto: number;
  credential: string; // T1
  deviceId: string;
  credentialExpiresAt: number;
  hostPlatform: string;
  /** 按优先级排好的连接候选（配对时的 lanUrls 在前、中转在后；配对后可由 /connection-info 刷新）。 */
  candidates: ConnectCandidate[];
  /** 当前选中的候选下标（最近一次成功的那个）。 */
  activeCandidate: number;
  /** 本机时钟偏移（serverTime - 本机时间），签名 ts 用本机时间 + 该偏移。 */
  clockOffsetMs: number;
  historyKey: string;
}

/** GET /api/mobile/v1/sessions 的一行（sessions.js 列表行）。 */
export interface SessionSummary {
  sessionId: string;
  title: string;
  running: boolean;
  completed: boolean;
  blank: boolean;
  cwd?: string | null;
  agentPreset?: string;
  pinned?: boolean;
  scheduled?: boolean;
  updatedAt: number;
  lastMessage?: ChatMessage | null;
  lastTurnError?: Record<string, Object> | null;
  origin?: string;
  parentSessionId?: string;
  /** 挂着等人处理的卡：'approval' | 'plan-review' | 'question'（宿主 session-flags.js）。 */
  pendingInteraction?: string;
}

export interface SessionListResult {
  items: SessionSummary[];
  revision: string;
  generatedAt: number;
  /** 带 rev 条件刷新且内容没变时，宿主只回 unchanged（无 items）。 */
  unchanged: boolean;
}

/** 消息正文块（history-derive 的 parseBlocks 输出的常见形状）。 */
export interface ContentBlock {
  type: string; // 'text' | 'image' | 'tool-call' | ...
  text?: string;
  name?: string;
  /** tool-call：调用身份（与 turnProcess.steps[].callId 对应）。 */
  callId?: string;
  /** tool-call：参数原文。宿主只为 exit_plan_mode / extension_present / schedule_create 保留。 */
  argsRaw?: string;
  /** tool-call：'running' | 'ok' | 'error' | 'stopped'。 */
  state?: string;
  /** tool-call：结果正文（宿主只为 schedule_create 保留）。 */
  output?: string;
  /** tool-call：todo_write 的进度投影。 */
  phase?: TodoPhase;
  /** image 块（发送时用）。 */
  mediaType?: string;
  data?: string;
}

/** todo_write 的瘦身进度：第 index / total 步，当前那一步叫 label。 */
export interface TodoPhase {
  index: number;
  total: number;
  label: string;
}

/**
 * 一轮里的一步「过程」（history-derive 的 turnProcess.steps[]，或 SSE session/live-steps 帧）：
 * 只有摘要与位置，详情要用户点开时再按位置去 /session/step 取。
 */
export interface TurnStep {
  kind: string; // 'tool' | 'think'
  callId?: string;
  name?: string;
  summary?: string;
  state?: string; // 'running' | 'ok' | 'error' | 'stopped'
  seq?: number;
  resultSeq?: number;
  index?: number;
}

export interface TurnProcess {
  count: number;
  steps: TurnStep[];
  startSeq?: number;
}

/** 工具结果里的单文件改动（meta.diffs[]）。 */
export interface FileDiff {
  path: string;
  oldText?: string | null;
  newText?: string | null;
}

/** GET /session/step 的 step。 */
export interface StepDetail {
  kind: string;
  name?: string;
  state?: string;
  argsRaw?: string;
  output?: string;
  diffs?: FileDiff[];
  text?: string;
  truncated?: boolean;
  live?: boolean;
}

/** 本轮模型声明交付的文件（presentedFiles[]）。 */
export interface PresentedFile {
  path: string;
  name?: string;
  size?: number;
  mtime?: number;
}

export interface MessageImage {
  mediaType?: string;
  name?: string;
  data?: string; // 内联 base64（引用模式下没有，改带 attachmentId）
  attachmentId?: string;
  width?: number;
  height?: number;
  bytes?: number;
}

/**
 * 一条会话消息。普通消息带 role（'user' | 'assistant'）与 text；
 * 特殊行带 kind（'command' | 'turn-error' | 'compaction' | 'retry' | 'wake' |
 * 'question-reply' 等），渲染层按 kind 画成系统行。
 */
export interface ChatMessage {
  id: string;
  role?: string;
  kind?: string;
  text?: string;
  blocks?: ContentBlock[];
  images?: MessageImage[];
  seq?: number;
  time?: number;
  turn?: number;
  clientMessageId?: string;
  name?: string; // kind=command 时的命令名
  status?: string;
  message?: string; // kind=turn-error 时的错误文案
  /** 开启这一轮的那条消息上挂着本轮过程清单。 */
  turnProcess?: TurnProcess;
  presentedFiles?: PresentedFile[];
  /** 本地乐观行的发送状态：'sending' | 'sent' | 'failed'（只在本机，不来自宿主）。 */
  localState?: string;
  /** 本地乐观行运行中发送的模式：'queue'（排队）| 'steer'（插话）；非运行中发送不设。 */
  localMode?: string;
  /** kind=question-reply：一次提问与回答（宿主 question-reply.js）。 */
  questionReply?: QuestionReply;
  /** 引用模式下暂时取不回的图片。 */
  unavailableImages?: MessageImage[];
  /** 这一轮改过的文件（轻量计数，宿主 turn-facts）。 */
  fileChanges?: TurnFileChange[];
  /** 这一轮产出的文件路径。 */
  producedFiles?: string[];
  /** 这一轮的生命周期（state / outcome）。 */
  turnLifecycle?: Record<string, Object>;
}

export interface QuestionReplyItem {
  id: string;
  question: string;
  header?: string;
}

export interface QuestionReply {
  callId: string;
  questions: QuestionReplyItem[];
  answers: QuestionAnswer[];
}

export interface MessagesResult {
  items: ChatMessage[];
  lastSeq: number;
  hasMore: boolean;
  /** 增量缺口超过宿主窗口时为 true：客户端应回落到全量快照重拉。 */
  resyncRequired: boolean;
}

/** GET /api/mobile/v1/directory/listing 的一行。 */
export interface DirEntry {
  name: string;
  path: string;
  hidden: boolean;
  kind: string; // 'folder' | 'file'
  size?: number; // 只对文件给
  modified?: number; // 只对文件给，毫秒时间戳
}

export interface DirCrumb {
  name: string;
  path: string;
  hidden: boolean;
}

export interface DirListing {
  path: string;
  home: string;
  crumbs: DirCrumb[];
  entries: DirEntry[];
  truncated: boolean;
}

/** GET /api/mobile/v1/host-web：宿主网页版入口。token 是一次性登录凭据，不落盘、不进日志。 */
export interface HostWebInfo {
  available: boolean;
  /** 宿主 web 服务真正在听的端口（available 时给）。 */
  port: number;
  /** 一次性登录令牌（available 时给，用完即弃）。 */
  token: string;
  /** 不可用原因：'no-port' | 'no-launch-token'（available=false 时给）。 */
  reason: string;
}

/** POST /api/mobile/v1/upload/finish 的回执。 */
export interface UploadResult {
  path: string;
  name: string;
  bytes: number;
}

/** 统一的 API 错误：HTTP 状态 + 宿主 code（明文错误响应才有）。 */
export class ApiError extends Error {
  httpStatus: number;
  code: string;

  constructor(httpStatus: number, code: string, message: string) {
    super(message);
    this.httpStatus = httpStatus;
    this.code = code;
  }

  /** 由错误码映射出用户可读文案，各页统一调用。 */
  userText(): string {
    const map: Record<string, string> = {
      'e2ee-clock-skew': T('clock_skew_too_large_calibrated'),
      'legacy-pairing-retired': T('this_qr_code_has_expired_scan_again'),
      'pair-not-sealed': T('host_reply_is_not_v2_ciphertext'),
      'pair-open-failed': T('couldn_t_open_the_pairing_reply_the'),
      'pair-bad-payload': T('the_pairing_reply_is_missing'),
      'bad-envelope': T('response_envelope_is_missing_the_n_c'),
      'compressed-unsupported': T('the_host_returned_a_compressed'),
      'bad-response': T('host_reply_has_an_unexpected_format'),
      'plugin_auto_unavailable': T('dsh_on_this_computer_has_no_self'),
      'network': T('network_unreachable_make_sure_the'),
      '': this.message
    };
    const text: string | undefined = map[this.code];
    return text !== undefined ? text : this.message;
  }
}

/* ── 审批 / 提问（SSE 帧 approval/requested、question/requested） ───────── */

/** approval/requested 帧（宿主 mobile/approvals.js cardFrame）。 */
export interface ApprovalRequest {
  sessionId: string;
  rpcId: string;
  approvalId: string;
  toolName?: string;
  reason?: string;
  fact?: string;
  factHighlight?: boolean;
  command?: string;
}

export interface QuestionOption {
  label: string;
  description: string;
}

export interface QuestionItem {
  id: string;
  question: string;
  header: string;
  detail: string;
  options: QuestionOption[];
  multiSelect: boolean;
  /** intent.kind：'plan-review' 时是计划评审，detail 为计划全文。 */
  intentKind: string;
  /** intent.approve：计划评审「同意」按钮要提交的那个选项文字。 */
  intentApprove: string;
}

/** question/requested 帧（宿主 mobile/questions.js cardFrame）。 */
export interface QuestionRequest {
  sessionId: string;
  rpcId: string;
  questions: QuestionItem[];
}

export interface QuestionAnswer {
  id: string;
  selected: string[];
  custom?: string;
}

/* ── 模型选择（GET /session/models） ───────────────────────────────────── */

export interface ModelEffort {
  id: string;
  name: string;
  description?: string;
}

export interface ModelReasoning {
  efforts: ModelEffort[];
  defaultEffort?: string;
}

export interface ModelEntry {
  id: string;
  name: string;
  description?: string;
  reasoning?: ModelReasoning;
}

export interface ModelGroup {
  id: string;
  name: string;
  models: ModelEntry[];
}

export interface ModelSelection {
  provider: string;
  model: string;
  reasoningEffort?: string;
}

export interface ModelsInfo {
  current?: ModelSelection;
  /** 全局默认（新会话会用的那个），宿主单独下发；没有就不给。 */
  defaultModel?: ModelSelection;
  groups: ModelGroup[];
  routable?: boolean;
}

/* ── 附件 ─────────────────────────────────────────────────────────────── */

/** 待发送的图片（内联 base64，宿主 /session/send 的 image 块）。 */
export interface OutgoingImage {
  id: string;
  mediaType: string;
  data: string;
  name: string;
  bytes: number;
}

/** /session/attachment 回包。 */
export interface AttachmentData {
  mediaType: string;
  data: string;
  name?: string;
}

/** /file/read 解开分块信封之后的结果。 */
export interface FileBytes {
  bytes: Uint8Array;
  /** 宿主给的真实类型（x-dsh-content-type）。 */
  mediaType: string;
  /** 文件总大小（x-dsh-file-size）；拿不到时为 -1。 */
  fileSize: number;
  /** 只取了前一段。 */
  truncated: boolean;
}

/* ── 子代理 / 定时任务 / 插件 ─────────────────────────────────────────── */

export interface SubagentEntry {
  kind: string; // 'child' | 'diagnostic'
  id: string;
  mode?: string; // 'continuable' | 'one-shot' | 'external' | 'unknown'
  activity?: string;
  name?: string;
  label?: string;
  description?: string;
  reason?: string;
  depth?: number;
  /** 直接父会话（嵌套子代理时不是聊天页的会话）。 */
  parentSessionId?: string;
  hasChildren?: boolean;
  /** 续话目标是否在线（仅 continuable；null/缺省 = 宿主没说）。 */
  targetAvailable?: boolean | null;
}

/** schedule/catalog 的一行（宿主 schedule.js normalizeScheduleEntry）。 */
export interface ScheduleRecord {
  id: string;
  sessionId?: string;
  kind: string; // 'at' | 'after' | 'every' | 'rrule' | 'daily' ...
  title: string;
  prompt?: string;
  state: string; // 'active' | 'inactive'
  status: string; // 'active' | 'paused' | 'ended' | 'inactive'
  scheduledAt?: string;
  afterSeconds?: number;
  everySeconds?: number;
  rrule?: string;
  time?: string;
  timeZone?: string;
  createdAt?: string;
  updatedAt?: string;
  executionActive?: boolean;
  /** cron 表达式（kind=cron）。 */
  expression?: string;
  /** ISO 周几 1–7（kind=weekly）。 */
  weekdays?: number[];
  /** 投递目标（v2 宿主）：session / new_once / new。 */
  target?: ScheduleTarget;
  targetSessionId?: string;
}

/** 定时任务新建会话时的参数（宿主 ScheduleSessionCreateSpec）。 */
export interface ScheduleCreateSpec {
  cwd?: string;
  agentPreset?: string;
}

/** 定时任务投递目标（宿主 schedule-edit.js normalizeTarget）。 */
export interface ScheduleTarget {
  kind: string; // 'session' | 'new_once' | 'new'
  sessionId?: string;
  create?: ScheduleCreateSpec;
}

/** GET /agent-presets 的一行。 */
export interface AgentPresetItem {
  id: string;
  name?: string;
  description?: string;
  trust?: string;
  isDefault?: boolean;
}

/** 工作区上挂的 Git 标记（workspaces.js attachGitMarkers）。 */
export interface WorkspaceGitMark {
  isRepo: boolean;
  root?: string | null;
  branch?: string | null;
}

/** GET /workspaces 的一行。 */
export interface WorkspaceItem {
  workspaceId: string;
  path?: string;
  title?: string;
  git?: WorkspaceGitMark;
}

/** GET /plugins 的一行。 */
export interface PluginItem {
  entryId: string;
  moduleName: string;
  enabled: boolean;
  fiberPhase?: string | null;
}

/** GET /connection-info。 */
export interface ConnectionInfo {
  name?: string | null;
  relayUrl?: string;
  relayUrls?: string[];
  lanUrls?: string[];
  directUrl?: string;
  cloudflareUrl?: string;
}

/* ── 插件管理（宿主 plugin-market.js / plugin-catalog.js） ─────────────── */

/** 一次插件管理动作的错误。 */
export interface PluginOpError {
  code: string;
  message?: string;
}

/** GET /plugin/market 的一行（normalizeBundle）。title / description 可能是字符串或多语言表。 */
export interface PluginBundle {
  name: string;
  version?: string | null;
  title?: Object | null;
  description?: Object | null;
  source?: string | null;
  enabled: boolean;
  installed: boolean;
  official?: boolean;
  optional?: boolean;
  removable?: boolean;
  protectedSelf?: boolean;
  availability?: string | null;
  error?: PluginOpError | null;
}

/** 管理动作结果（operationView）。application：applied / restart-required / failed / cancelled / … */
export interface PluginOperation {
  changed?: boolean;
  application: string;
  restartReason?: string | null;
  version?: string | null;
  enabled?: boolean;
  error?: PluginOpError | null;
}

/** /plugin/market/progress 里 done 时的 result。 */
export interface PluginTaskResult {
  ok: boolean;
  operation?: PluginOperation | null;
  error?: PluginOpError | null;
  spec?: string;
}

export interface PluginProgress {
  state: string; // running | done | unknown
  phase?: string;
  kind?: string;
  result?: PluginTaskResult;
}

/** GET /plugin/catalog 的一条（社区精选清单收窄后）。 */
export interface PluginCatalogItem {
  name: string;
  owner: string;
  repo: string;
  category?: string;
  title?: Object | null;
  description?: Object | null;
  npm?: string | null;
  version?: string | null;
  stars?: number;
  downloads?: number | null;
  installSpec: string;
}

export interface PluginCatalogPage {
  items: PluginCatalogItem[];
  total: number;
  hasMore: boolean;
}

/** POST /plugin/market/inspect。 */
export interface PluginInspect {
  accepted: boolean;
  name?: string | null;
  version?: string | null;
  description?: string | null;
  reason?: string;
  problem?: string;
}

/* ── 插件自更新（宿主 0.5.187：/plugin/self、/plugin/update/*） ────────── */

/** 最近一次自更新应用结果（plugin.lastApply / status.lastApply，字段按宿主回包宽容解析）。 */
export interface PluginLastApply {
  ok?: boolean;
  version?: string;
  fromVersion?: string;
  at?: number;
  message?: string;
  error?: string;
}

/**
 * GET /plugin/self 的 plugin 字段。无自更新外壳时 supported=false（仍回 200，只读展示）。
 * runningVersion = 正在跑的版本，installedVersion = 磁盘上已装的版本（更新后未重启时两者不同）。
 */
export interface PluginSelfInfo {
  supported: boolean;
  runningVersion: string;
  installedVersion: string;
  source?: string;
  appliedAt?: number;
  lastApply?: PluginLastApply | null;
  shellChanged?: boolean;
  autoUpdate: boolean;
  autoIntervalMs?: number;
  firstInstallPendingRestart?: boolean;
}

/** POST /plugin/update/check 的 update 字段。 */
export interface PluginUpdateInfo {
  installedVersion: string;
  latestVersion: string;
  updateAvailable: boolean;
  releaseNotes?: string;
  checkedAt?: number;
}

/**
 * GET /plugin/update/status（check / apply 回包里的 status 同形）。
 * state / phase 的取值由宿主定，客户端只认「忙 / 不忙」两类判断轮询是否结束。
 */
export interface PluginUpdateStatus {
  state?: string;
  phase?: string;
  applying?: boolean;
  pending?: boolean;
  updateAvailable?: boolean;
  latestVersion?: string;
  installedVersion?: string;
  checkedAt?: number;
  message?: string;
  error?: string;
  lastApply?: PluginLastApply | null;
}

/** POST /plugin/update/check 的完整回包投影。 */
export interface PluginUpdateCheckResult {
  update: PluginUpdateInfo;
  status: PluginUpdateStatus | null;
}

/** title / description 取一句可显示的话：字符串直接用，多语言表优先中文。 */
export function localizedText(v: Object | null | undefined): string {
  if (v === null || v === undefined) {
    return '';
  }
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'object') {
    const m: Record<string, Object> = v as Record<string, Object>;
    const keys: string[] = ['zh-CN', 'zh', 'zh-Hans', 'en', 'en-US'];
    for (const k of keys) {
      const t: Object | undefined = m[k];
      if (typeof t === 'string' && t) {
        return t as string;
      }
    }
    for (const k of Object.keys(m)) {
      const t: Object | undefined = m[k];
      if (typeof t === 'string' && t) {
        return t as string;
      }
    }
  }
  return '';
}

/* ── Git（宿主 lib/mobile/git.js + lib/git/read.js） ─────────────────────── */

export interface GitRepoRef {
  root: string;
  name?: string;
  relative?: string;
  branch?: string | null;
  main?: boolean;
}

/** GET /git/repo。 */
export interface GitRepoInfo {
  root: string;
  name?: string;
  branch?: string | null;
  detached?: boolean;
  head?: string | null;
  upstream?: string | null;
  ahead?: number | null;
  behind?: number | null;
  dirtyCount?: number;
  conflictedCount?: number;
  repos?: GitRepoRef[];
}

export interface GitFileChange {
  path: string;
  oldPath?: string;
  status: string;
  additions: number;
  deletions: number;
  binary: boolean;
  stage: string; // staged | unstaged | untracked
}

/** GET /git/status（写操作回包里的 status 同形）。 */
export interface GitStatus {
  staged: GitFileChange[];
  unstaged: GitFileChange[];
  untracked: GitFileChange[];
  conflicted: GitFileChange[];
}

export interface GitDiffLine {
  kind: string; // add | del | context
  text: string;
}

export interface GitDiffHunk {
  header: string;
  lines: GitDiffLine[];
}

/** GET /git/diff。 */
export interface GitDiff {
  path?: string;
  binary: boolean;
  truncated: boolean;
  additions?: number;
  deletions?: number;
  hunks: GitDiffHunk[];
}

export interface GitBranch {
  name: string;
  remote: boolean;
  current: boolean;
  upstream?: string | null;
  lastCommitShort?: string | null;
  lastCommitTime?: string | null;
  ahead?: number | null;
  behind?: number | null;
}

export interface GitBranches {
  current?: string | null;
  detached?: boolean;
  branches: GitBranch[];
}

export interface GitCommit {
  hash: string;
  shortHash: string;
  author: string;
  time: string;
  subject: string;
  message?: string;
  filesChanged?: number;
  additions?: number;
  deletions?: number;
  files?: GitFileChange[];
}

export interface GitLogPage {
  commits: GitCommit[];
  hasMore: boolean;
}

/** POST /git/push 回包。 */
export interface GitPushResult {
  branch?: string | null;
  ahead?: number;
  behind?: number;
}

/** POST /git/pull 回包（只做 fast-forward；before/after 为完整提交哈希）。 */
export interface GitPullResult {
  branch: string;
  before: string;
  after: string;
  changedFiles: number;
}

/* ── 工作区快照（宿主 lib/mobile/snapshots.js，影子 git 仓库） ───────────── */

/** 一个快照点（id 为影子库 commit 短哈希，createdAt 为 ISO 时间）。 */
export interface SnapshotItem {
  id: string;
  createdAt: string;
  label: string;
  auto: boolean;
  fileCount: number;
}

/** 快照配置：autoSnapshot 默认开、retention 默认 20（1–200，只删超限的 auto 快照）。 */
export interface SnapshotConfig {
  autoSnapshot: boolean;
  retention: number;
}

/** GET /snapshots/list 回包（snapshots 新→旧）。 */
export interface SnapshotList {
  snapshots: SnapshotItem[];
  config: SnapshotConfig;
}

/** GET /snapshots/diff 的一行：status = added / modified / deleted / renamed。 */
export interface SnapshotDiffFile {
  path: string;
  status: string;
  additions: number;
  deletions: number;
}

/** GET /snapshots/diff 回包；带 path 时另含行级 diff 文本（上限 256KB 截断）。 */
export interface SnapshotDiff {
  files: SnapshotDiffFile[];
  path: string;
  diff: string;
  truncated: boolean;
}

/** POST /snapshots/restore 回包：preRestore 是回滚前自动打的点。 */
export interface SnapshotRestoreResult {
  restored: SnapshotItem;
  preRestore: SnapshotItem;
}

/** 本机记住的「当前工作区」（新建会话默认在这里开）。 */
export interface WorkspaceRef {
  workspaceId: string;
  path: string;
  title: string;
}

/* ── 宿主设置（宿主 lib/mobile/host-settings.js） ────────────────────────── */

/** 一个字段该画的控件（describeField）：boolean / string / number / enum；map 是一层键值映射。 */
export interface HostSettingField {
  key: string;
  type: string;
  options?: Object[];
  min?: number;
  max?: number;
  step?: number;
  required?: boolean;
  fields?: HostSettingField[];
}

export interface HostSecretSlot {
  path: string;
  set: boolean;
}

/** 一个设置命名空间（normalizeNamespace）。value 是当前生效值（对象）。 */
export interface HostSettingsNamespace {
  ns: string;
  value?: Object | null;
  applies: string; // live | restart
  revision: number;
  secrets: HostSecretSlot[];
  fields?: HostSettingField[];
}

export interface HostSettingsInfo {
  writable: boolean;
  namespaces: HostSettingsNamespace[];
}

/* ── 模型渠道（宿主 lib/mobile/channels.js） ─────────────────────────────── */

/** 渠道下的一个模型；能力字段只在拉取清单 / 保存时出现，列表里只有 id 与 name。 */
export interface ChannelModel {
  id: string;
  name: string;
  contextWindow?: number;
  maxTokens?: number;
  vision?: boolean;
}

/**
 * 一条渠道。source='custom' 是本机自建（在 llm-pi-ai 的 providers 里），可编辑/删除；
 * source='external' 是别的插件 / 宿主提供的，只读。keySet 宿主查不到凭据状态时不给，
 * 按「未知」处理，别谎报未设置。
 */
export interface Channel {
  id: string;
  source: string;
  name: string;
  active?: boolean;
  protocol?: string;
  baseUrl?: string;
  models: ChannelModel[];
  importable?: boolean;
  keySet?: boolean;
}

export interface ChannelsInfo {
  channels: Channel[];
  revision: string;
  unchanged: boolean;
}

/** POST /channels/discover 的回包；baseUrl 是问通的那个（可能被补了 /v1），保存要写它。 */
export interface DiscoverResult {
  baseUrl: string;
  models: ChannelModel[];
}

/** 保存渠道的入参（不带 API Key：Key 在宿主凭据侧按 OFM_<ID>_KEY 另设）。 */
export interface ChannelSaveInput {
  id?: string;
  name: string;
  protocol: string;
  baseUrl: string;
  models: ChannelModel[];
  /** 新建必填；编辑留空省略该字段 = 沿用宿主已存的 Key（绝不发空串）。 */
  apiKey?: string;
}

/* ── LLM 目录（宿主 lib/mobile/host-settings.js 的 /llm/*） ──────────────── */

export interface LlmProvider {
  provider: string;
  displayName: string;
  active: boolean;
}

export interface LlmModelEntry {
  id: string;
  name: string;
  reasoningEfforts?: string[];
}

export interface LlmModelGroup {
  provider: string;
  displayName: string;
  models: LlmModelEntry[];
}

/* ── 1.0.6：排队消息 / 本轮摘要 / 语音 / 定时详情 / 全局审批 ─────────────── */

/** session/queue 帧里的一条（placement：'queued' 排队 | 'steering' 已收下的插话）。 */
export interface QueueItem {
  id: string;
  placement: string;
  text: string;
}

/** 停止 / 结束交代（GET /session/stop-summary 的 summary）。 */
export interface StopSummary {
  did: string[];
  saw: string[];
  unfinished: string[];
  outboundCount: number;
  closing: string;
}

/** 一轮改过的文件：消息上的轻量计数（added/removed）或 /session/changes 的前后文本。 */
export interface TurnFileChange {
  path: string;
  oldText?: string;
  newText?: string;
  added?: number;
  removed?: number;
}

/** POST /session/artifacts 的一行：status 'ok' | 'missing' | 'denied'。 */
export interface ArtifactState {
  path: string;
  status: string;
  size?: number;
  mtime?: number;
}

/** 本轮结束摘要卡的数据。 */
export interface RunSummary {
  turn: number;
  fileCounts: TurnFileChange[];
  outcome: string;
  loaded: boolean;
  stop: StopSummary | null;
  changes: TurnFileChange[];
  changesTruncated: boolean;
  changesError: string;
  artifacts: ArtifactState[];
}

/** GET /voice/capabilities 归一化：available=false 时 reason 说明原因。 */
export interface VoiceCaps {
  available: boolean;
  provider: string;
  maxSeconds: number;
  langs: string[];
  reason: string;
}

/** GET /schedule/history 的一次投递。 */
export interface ScheduleDelivery {
  messageId: string;
  scheduledAt?: string;
  deliveredAt?: string;
  prompt?: string;
  targetSessionId?: string;
}

export interface ScheduleHistoryPage {
  records: ScheduleDelivery[];
  nextBefore: string;
  earlierUnavailable: boolean;
  earlierPruned: boolean;
}

/** GET /monitor 的一行里与审批相关的部分。 */
export interface MonitorPending {
  sessionId: string;
  title: string;
  pendingInteraction: string;
  approval: ApprovalRequest | null;
}
