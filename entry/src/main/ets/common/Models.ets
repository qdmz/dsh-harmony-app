/**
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
      'e2ee-clock-skew': '时钟偏差过大，已自动校准并重试',
      'legacy-pairing-retired': '这张二维码已过期，请重新扫码',
      'pair-not-sealed': '宿主回包不是 v2 密文，已拒绝按明文读取凭据',
      'pair-open-failed': '配对回包解封失败（票据可能已过期），请重新扫码',
      'pair-bad-payload': '配对回包缺少凭据字段',
      'bad-envelope': '响应信封缺少 n/c 字段',
      'compressed-unsupported': '宿主返回了压缩信封，第一期未实现解压',
      'bad-response': '宿主回包格式异常',
      'network': '网络不通，请确认连接地址可用',
      '': this.message
    };
    const text: string | undefined = map[this.code];
    return text !== undefined ? text : this.message;
  }
}
