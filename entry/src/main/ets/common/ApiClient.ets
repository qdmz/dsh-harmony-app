/**
 * 协议 v2 业务请求客户端（契约 §2）。
 *
 * 每条请求：
 *  1. 明文 JSON 用 up 密钥封成信封 { v:2, c:<base64> }（AAD = 'v2|up|<METHOD>|<PATH>'）；
 *     GET 无 body，签名对空字节算。
 *  2. 私密查询参数（path / query / refs）不进 URL，封进 X-Dsh-Params
 *     （AAD = 'v2|params|<ts>|<nonce>'）；其余参数（sessionId、limit、rev…）留在 URL。
 *  3. 签名 = HMAC-SHA256(sig 密钥, 规范串)，规范串签的是**线上密文字节**
 *     （见 E2ee.canonicalString），结果放 X-Dsh-Sig。
 *  4. 回包信封 { v:2, n, c } 用 down 密钥解（AAD 绑本次请求的 ts/nonce）；
 *     列表类响应是「外层明文 ok/revision/generatedAt + 内层 env 信封」，两边都读。
 *  5. 错误响应永远明文：401/403/503 与带 code 的错误直接解析，不尝试解封。
 *
 * 通道：候选地址按顺序试（局域网优先、中转兜底），最近成功的记为 activeCandidate。
 * 本类不直接落盘，状态变更通过 onSessionChanged 回调交给页面/Store。
 */
import http from '@ohos.net.http';
import common from '@ohos.app.ability.common';
import {
  ApiError, ChatMessage, ContentBlock, DeviceIdentity, DirListing, HostSession, MessagesResult, SessionListResult, SessionSummary
} from './Models';
import {
  b64Decode, b64Encode, b64urlDecode, b64urlEncode, concatBytes, utf8Decode, utf8Encode
} from './Bytes';
import {
  SessionKeys, canonicalString, deriveSessionKeys, downAad, open, paramsAad, randomBytes, seal,
  signRequest, sseAad, upAad
} from './E2ee';

export const API_PREFIX: string = '/api/mobile/v1';

export interface ApiRequestOptions {
  /** 留在 URL 上的查询参数（有序，签名按此顺序）。 */
  publicQuery?: Array<[string, string]>;
  /** 私密查询参数（path/query/refs），封进 X-Dsh-Params，不进 URL。 */
  privateParams?: Record<string, Object>;
  /** POST 明文 body（会被封进信封）。GET 不要传。 */
  body?: Record<string, Object>;
}

interface EnvelopeParts {
  url: string;
  header: Record<string, string>;
  extraData: string;
  ts: number;
  nonce: string;
  path: string;
  method: string;
}

export interface GetMessagesOpts {
  afterSeq?: number;
  beforeSeq?: number;
  limit?: number;
}

export class ApiClient {
  private context: common.Context;
  private session: HostSession;
  private identity: DeviceIdentity;
  private keys: SessionKeys | null = null;
  private onSessionChanged: (s: HostSession) => void;

  constructor(context: common.Context, session: HostSession, identity: DeviceIdentity,
    onSessionChanged: (s: HostSession) => void) {
    this.context = context;
    this.session = session;
    this.identity = identity;
    this.onSessionChanged = onSessionChanged;
  }

  get host(): HostSession {
    return this.session;
  }

  private async ensureKeys(): Promise<SessionKeys> {
    if (!this.keys) {
      this.keys = await deriveSessionKeys(b64urlDecode(this.identity.deviceKey));
    }
    return this.keys;
  }

  private now(): number {
    return Date.now() + (this.session.clockOffsetMs || 0);
  }

  /** 组装一条已签名、可直接发出的请求（普通请求与 SSE 共用，保证口径一致）。 */
  private async buildRequest(method: string, path: string, opts: ApiRequestOptions,
    baseUrl: string): Promise<EnvelopeParts> {
    const keys: SessionKeys = await this.ensureKeys();
    let query: string = '';
    if (opts.publicQuery && opts.publicQuery.length > 0) {
      const parts: string[] = opts.publicQuery.map(
        (kv: [string, string]) => `${encodeURIComponent(kv[0])}=${encodeURIComponent(kv[1])}`);
      query = '?' + parts.join('&');
    }
    const ts: number = this.now();
    const nonce: string = b64urlEncode(randomBytes(16));
    let extraData: string = '';
    let bodyBytes: Uint8Array = new Uint8Array(0);
    if (opts.body !== undefined) {
      const sealedBody: Uint8Array = await seal(keys.up, utf8Encode(JSON.stringify(opts.body)), upAad(method, path));
      extraData = JSON.stringify({ 'v': 2, 'c': b64Encode(sealedBody) });
      bodyBytes = utf8Encode(extraData);
    }
    const canonical: string = await canonicalString(method, path, query, ts, nonce, bodyBytes);
    const sig: string = await signRequest(keys.sig, canonical);
    const header: Record<string, string> = {
      'X-Dsh-Proto': '2',
      'X-Dsh-Instance': this.session.instanceId,
      'X-Dsh-Device-Credential': this.session.credential,
      'X-Dsh-Device': this.session.deviceId,
      'X-Dsh-Device-Name': this.identity.deviceName,
      'X-Dsh-Platform': 'HarmonyOS',
      'X-Dsh-App-Version': '1.0.0',
      'X-Dsh-Key-Id': this.identity.keyId,
      'X-Dsh-Ts': String(ts),
      'X-Dsh-Nonce': nonce,
      'X-Dsh-Sig': sig
    };
    if (opts.body !== undefined) {
      header['Content-Type'] = 'application/json';
    }
    if (opts.privateParams !== undefined) {
      const sealedParams: Uint8Array = await seal(keys.up,
        utf8Encode(JSON.stringify(opts.privateParams)), paramsAad(ts, nonce));
      header['X-Dsh-Params'] = b64Encode(sealedParams);
    }
    return {
      url: baseUrl + path + query,
      header: header,
      extraData: extraData,
      ts: ts,
      nonce: nonce,
      path: path,
      method: method
    };
  }

  /** 解一条响应信封（{v,n,c} 整包，或列表响应的内层 env）。z 字段（压缩）第一期不协商、出现即报错。 */
  private async openEnvelope(env: Record<string, Object>, method: string, path: string,
    ts: number, nonce: string): Promise<Record<string, Object>> {
    if (env['z'] !== undefined) {
      // 我们从不发 X-Dsh-Accept-Enc: g，正常不会走到这里；真出现说明对面开了压缩，
      // 第一期不解压（契约 §5 压缩流程待补），宁可报错不要假装读懂。
      throw new ApiError(0, 'compressed-unsupported', '宿主返回了压缩信封，第一期未实现解压');
    }
    const n: string = typeof env['n'] === 'string' ? env['n'] as string : '';
    const c: string = typeof env['c'] === 'string' ? env['c'] as string : '';
    if (!n || !c) {
      throw new ApiError(0, 'bad-envelope', '响应信封缺少 n/c 字段');
    }
    const keys: SessionKeys = await this.ensureKeys();
    const sealed: Uint8Array = concatBytes(b64urlDecode(n), b64Decode(c));
    const plain: Uint8Array = await open(keys.down, sealed, downAad(method, path, ts, nonce));
    return JSON.parse(utf8Decode(plain)) as Record<string, Object>;
  }

  /** 明文错误响应 → ApiError。error 可能是字符串，也可能是 { code, message }。 */
  private toApiError(status: number, json: Record<string, Object> | null, rawText: string): ApiError {
    if (json) {
      const errVal: Object | undefined = json['error'];
      if (typeof errVal === 'string') {
        const code: string = typeof json['code'] === 'string' ? json['code'] as string : '';
        return new ApiError(status, code, errVal as string);
      }
      if (errVal !== undefined && typeof errVal === 'object') {
        const e: Record<string, Object> = errVal as Record<string, Object>;
        const code: string = typeof e['code'] === 'string' ? e['code'] as string : '';
        const message: string = typeof e['message'] === 'string' ? e['message'] as string : `请求失败（HTTP ${status}）`;
        return new ApiError(status, code, message);
      }
      if (typeof json['code'] === 'string') {
        return new ApiError(status, json['code'] as string, `请求失败（HTTP ${status}）`);
      }
    }
    return new ApiError(status, '', rawText ? rawText.substring(0, 200) : `请求失败（HTTP ${status}）`);
  }

  /** 从错误响应里找 serverTime（顶层或 error 内层都看），用于时钟校准。 */
  private serverTimeOf(json: Record<string, Object> | null): number {
    if (!json) {
      return 0;
    }
    if (typeof json['serverTime'] === 'number') {
      return json['serverTime'] as number;
    }
    const e: Object | undefined = json['error'];
    if (e !== undefined && typeof e === 'object') {
      const st: Object | undefined = (e as Record<string, Object>)['serverTime'];
      if (typeof st === 'number') {
        return st as number;
      }
    }
    return 0;
  }

  /**
   * 发一条业务请求，返回解封后的明文对象。
   * 通道拨不通时按候选顺序换下一条；HTTP 错误不换通道（对面已经应答了）。
   */
  async request<T extends Object>(method: string, path: string, opts: ApiRequestOptions = {}): Promise<T> {
    const total: number = this.session.candidates.length;
    let lastNetError: string = '';
    for (let step = 0; step < total; step++) {
      const idx: number = (this.session.activeCandidate + step) % total;
      const base: string = this.session.candidates[idx].url;
      const parts: EnvelopeParts = await this.buildRequest(method, path, opts, base);
      const req = http.createHttp();
      let status: number = 0;
      let text: string = '';
      try {
        const resp: http.HttpResponse = await req.request(parts.url, {
          method: method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
          header: parts.header,
          extraData: parts.extraData === '' ? undefined : parts.extraData,
          connectTimeout: 10000,
          readTimeout: 30000
        });
        status = resp.responseCode;
        text = typeof resp.result === 'string' ? resp.result : '';
      } catch (e) {
        lastNetError = (e as Error).message || '网络不通';
        continue;
      } finally {
        req.destroy();
      }
      if (idx !== this.session.activeCandidate) {
        this.session.activeCandidate = idx;
        this.onSessionChanged(this.session);
      }
      let json: Record<string, Object> | null = null;
      try {
        json = JSON.parse(text) as Record<string, Object>;
      } catch (e) {
        json = null;
      }
      // 错误响应永远明文（契约 §2.3）：先按错误处理，不要尝试解封。
      if (status === 401 || status === 403 || status === 503 || status >= 400) {
        const err: ApiError = this.toApiError(status, json, text);
        // 时钟偏差：宿主回 serverTime，校准偏移后原样重发一次（契约 §2.3 时钟与重放）。
        if (err.code === 'e2ee-clock-skew') {
          const st: number = this.serverTimeOf(json);
          if (st > 0) {
            this.session.clockOffsetMs = st - Date.now();
            this.onSessionChanged(this.session);
            return await this.request<T>(method, path, opts);
          }
        }
        throw err;
      }
      if (!json) {
        throw new ApiError(status, 'bad-response', '宿主回包不是合法 JSON');
      }
      if (json['ok'] === false) {
        throw this.toApiError(status, json, text);
      }
      // 列表类：外层明文 + 内层 env 信封 → 合并（内层正文为准）。
      const envVal: Object | undefined = json['env'];
      if (envVal !== undefined && typeof envVal === 'object') {
        const inner: Record<string, Object> = await this.openEnvelope(
          envVal as Record<string, Object>, method, path, parts.ts, parts.nonce);
        const merged: Record<string, Object> = {};
        for (const key of Object.keys(json)) {
          if (key !== 'env') {
            merged[key] = json[key];
          }
        }
        for (const key of Object.keys(inner)) {
          merged[key] = inner[key];
        }
        return merged as Object as T;
      }
      // 整包信封。
      if (json['v'] === 2 && typeof json['c'] === 'string') {
        return await this.openEnvelope(json, method, path, parts.ts, parts.nonce) as Object as T;
      }
      // 明文业务响应（个别只读端点的正常形状）。
      return json as Object as T;
    }
    throw new ApiError(0, 'network', `所有连接地址都拨不通（最后错误：${lastNetError}）`);
  }

  /* ── 业务端点（路径全表见契约 §4，这里只接第一期四页用到的） ──────── */

  /** 健康探活（公开端点，明文）。配对完成后的「开始使用」验证走 getStatus，不走这条。 */
  async getHealth(baseUrl: string): Promise<Record<string, Object>> {
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(baseUrl + API_PREFIX + '/health', {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 10000
      });
      const text: string = typeof resp.result === 'string' ? resp.result : '';
      return JSON.parse(text) as Record<string, Object>;
    } finally {
      req.destroy();
    }
  }

  /** 状态快照（guarded）：验证凭据可用 + 拿中转/p2p 状态。 */
  async getStatus(): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/status');
  }

  /** 会话列表。带上次 revision 时宿主可能只回 unchanged。 */
  async getSessions(revision?: string): Promise<SessionListResult> {
    const query: Array<[string, string]> = [];
    if (revision) {
      query.push(['rev', revision]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/sessions', { publicQuery: query });
    if (json['unchanged'] === true || !Array.isArray(json['items'])) {
      return {
        items: [],
        revision: typeof json['revision'] === 'string' ? json['revision'] as string : (revision ? revision : ''),
        generatedAt: typeof json['generatedAt'] === 'number' ? json['generatedAt'] as number : Date.now(),
        unchanged: true
      };
    }
    return {
      items: json['items'] as SessionSummary[],
      revision: typeof json['revision'] === 'string' ? json['revision'] as string : '',
      generatedAt: typeof json['generatedAt'] === 'number' ? json['generatedAt'] as number : Date.now(),
      unchanged: false
    };
  }

  /** 会话消息：首拉用 limit；增量用 afterSeq；往前翻用 beforeSeq。 */
  async getMessages(sessionId: string, opts?: GetMessagesOpts): Promise<MessagesResult> {
    const afterSeq: number | undefined = opts ? opts.afterSeq : undefined;
    const beforeSeq: number | undefined = opts ? opts.beforeSeq : undefined;
    const limit: number | undefined = opts ? opts.limit : undefined;
    const query: Array<[string, string]> = [['sessionId', sessionId]];
    if (afterSeq !== undefined) {
      query.push(['afterSeq', String(afterSeq)]);
    }
    if (beforeSeq !== undefined) {
      query.push(['beforeSeq', String(beforeSeq)]);
    }
    if (limit !== undefined) {
      query.push(['limit', String(limit)]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/session/messages', { publicQuery: query });
    return {
      items: Array.isArray(json['items']) ? json['items'] as ChatMessage[] : [],
      lastSeq: typeof json['lastSeq'] === 'number' ? json['lastSeq'] as number : 0,
      hasMore: json['hasMore'] === true,
      resyncRequired: json['resyncRequired'] === true
    };
  }

  /** 发送一条文本消息。clientMessageId 必带：宿主按它去重，网络重试不会让模型跑两遍。 */
  async sendMessage(sessionId: string, text: string, clientMessageId: string): Promise<void> {
    const block: ContentBlock = { type: 'text', text: text };
    const body: Record<string, Object> = {
      'sessionId': sessionId,
      'content': [block] as Object[],
      'clientMessageId': clientMessageId,
      'mode': 'queue'
    };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/send', { body: body });
  }

  /** 标记已读（清掉完成提醒）。 */
  async markRead(sessionId: string): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/read', { body: body });
  }

  /** 停止当前轮。 */
  async stopSession(sessionId: string): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/stop', { body: body });
  }

  /** 目录列表。path 是私密参数（暴露「在哪个目录干活」），按契约封进 X-Dsh-Params，不进 URL。 */
  async listDirectory(path?: string): Promise<DirListing> {
    const opts: ApiRequestOptions = {};
    if (path) {
      opts.privateParams = { 'path': path };
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/directory/listing', opts);
    const listing: Object | undefined = json['listing'];
    if (listing === undefined || typeof listing !== 'object') {
      throw new ApiError(0, 'bad-response', '目录列表响应缺少 listing 字段');
    }
    return listing as DirListing;
  }

  /* ── SSE 流式（GET /session/stream） ─────────────────────────────── */

  /**
   * 打开会话流。帧形状与普通响应一致（data: 一行 JSON），v2 时每帧是信封：
   * 用 down 密钥解，AAD = 'v2|down|sse|<path>|<流请求ts>|<流请求nonce>|<帧序号>'，
   * 帧序号从 1 起、按到达顺序数（宿主 sse-write/createFrameSealer 口径）。
   * 明文帧（无信封时）直接透传。payload 的 type 常见值：
   *   'assistant/chunk'（data.chunk.text 是文本增量）、'assistant/message'（整条定稿）、
   *   'session/heartbeat'、'session/live-steps'、'session/resync-required'、会话事件原样帧。
   */
  async openSessionStream(sessionId: string, lastSeq: number,
    handlers: SseHandlers): Promise<SseConnection> {
    const path: string = API_PREFIX + '/session/stream';
    const query: Array<[string, string]> = [['sessionId', sessionId]];
    if (lastSeq > 0) {
      query.push(['lastSeq', String(lastSeq)]);
    }
    const base: string = this.session.candidates[this.session.activeCandidate].url;
    const parts: EnvelopeParts = await this.buildRequest('GET', path, { publicQuery: query }, base);
    const keys: SessionKeys = await this.ensureKeys();
    const req = http.createHttp();
    const conn: SseConnection = new SseConnection(req);
    let buffer: string = '';
    let frameSeq: number = 0;
    const decoder = new TextDecoderShim();

    const handleRecord = async (record: string): Promise<void> => {
      const lines: string[] = record.split('\n');
      for (const line of lines) {
        if (!line.startsWith('data:')) {
          continue; // retry:/id:/注释填充行都忽略，id 续传第一期靠 lastSeq 参数
        }
        const dataText: string = line.substring(5).trim();
        if (!dataText) {
          continue;
        }
        let frame: Record<string, Object>;
        try {
          frame = JSON.parse(dataText) as Record<string, Object>;
        } catch (e) {
          continue;
        }
        if (frame['v'] === 2 && typeof frame['c'] === 'string') {
          frameSeq += 1;
          try {
            const sealedBytes: Uint8Array = concatBytes(
              b64urlDecode(frame['n'] as string), b64Decode(frame['c'] as string));
            const plain: Uint8Array = await open(keys.down, sealedBytes,
              sseAad(path, parts.ts, parts.nonce, frameSeq));
            handlers.onPayload(JSON.parse(utf8Decode(plain)) as Record<string, Object>);
          } catch (e) {
            handlers.onError('流帧解封失败：' + (e as Error).message);
          }
        } else {
          handlers.onPayload(frame);
        }
      }
    };

    // TODO(DevEco 实测): requestInStream 的事件名与回调签名按 SDK 文档核对
    // （'dataReceive' 回调 ArrayBuffer、'dataEnd' 收尾）。若该 API 在目标版本上
    // 形状不同，聊天页会自动回落到 /session/messages 轮询（见 ChatPage），不至于断档。
    req.on('dataReceive', (data: ArrayBuffer) => {
      buffer += decoder.decode(new Uint8Array(data));
      let at: number = buffer.indexOf('\n\n');
      while (at >= 0) {
        const record: string = buffer.substring(0, at);
        buffer = buffer.substring(at + 2);
        void handleRecord(record.replace(/\r/g, ''));
        at = buffer.indexOf('\n\n');
      }
    });
    req.on('dataEnd', () => {
      handlers.onClose();
    });
    req.requestInStream(parts.url, {
      method: http.RequestMethod.GET,
      header: parts.header,
      readTimeout: 0 // 长连接不设读超时，靠宿主 15 秒注释心跳保活
    }).then((status: number) => {
      if (status !== 200) {
        handlers.onError(`流连接被拒绝（HTTP ${status}）`);
      }
    }).catch((e: Error) => {
      handlers.onError('流连接失败：' + e.message);
    });
    return conn;
  }
}

export interface SseHandlers {
  onPayload: (payload: Record<string, Object>) => void;
  onError: (message: string) => void;
  onClose: () => void;
}

export class SseConnection {
  private req: http.HttpRequest;

  constructor(req: http.HttpRequest) {
    this.req = req;
  }

  close(): void {
    try {
      this.req.destroy();
    } catch (e) {
      // 已断开时 destroy 抛错无所谓
    }
  }
}

/** 流式解码小垫片：分片到达时按 UTF-8 边界宽容处理（多字节字符跨片时等下一片）。 */
class TextDecoderShim {
  private pending: Uint8Array = new Uint8Array(0);

  decode(chunk: Uint8Array): string {
    const merged: Uint8Array = concatBytes(this.pending, chunk);
    // 找到最后一个完整 UTF-8 边界：从尾部回退未完结的多字节序列。
    let end: number = merged.length;
    let i: number = end - 1;
    let cont: number = 0;
    while (i >= 0 && cont < 3 && (merged[i] & 0xc0) === 0x80) {
      i--;
      cont++;
    }
    if (i >= 0 && (merged[i] & 0xc0) === 0xc0) {
      const lead: number = merged[i];
      const need: number = (lead & 0xe0) === 0xc0 ? 1 : (lead & 0xf0) === 0xe0 ? 2 : 3;
      if (cont < need) {
        end = i;
      }
    }
    this.pending = merged.subarray(end);
    return utf8Decode(merged.subarray(0, end));
  }
}
