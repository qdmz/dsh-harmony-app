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
  AgentPresetItem, ApiError, AttachmentData, Channel, ChannelModel, ChannelSaveInput, ChannelsInfo, ChatMessage,
  ConnectCandidate, ConnectionInfo, ContentBlock, DeviceIdentity, DirListing, DiscoverResult,
  FileBytes, GitBranch, GitBranches, GitCommit, GitDiff, GitFileChange, GitLogPage, GitPullResult, GitPushResult,
  GitRepoInfo, GitStatus, HostSession, HostWebInfo, HostSettingsInfo, HostSettingsNamespace, LlmModelEntry, LlmModelGroup,
  LlmProvider, MessagesResult, ModelEffort, ModelEntry,
  ModelGroup, ModelReasoning, ModelSelection, ModelsInfo, OutgoingImage, PluginBundle, PluginCatalogItem,
  PluginCatalogPage, PluginInspect, PluginItem, PluginLastApply, PluginOperation, PluginProgress,
  PluginSelfInfo, PluginUpdateCheckResult, PluginUpdateInfo, PluginUpdateStatus, QuestionAnswer, ScheduleRecord,
  SessionListResult, SessionSummary, SnapshotConfig, SnapshotDiff, SnapshotDiffFile, SnapshotItem, SnapshotList,
  SnapshotRestoreResult, StepDetail, SubagentEntry, TurnStep, UploadResult, WorkspaceItem
} from './Models';
import { VoiceCaps } from './Models';
import { parseVoiceCaps, queueAction } from './Extras';
import {
  b64Decode, b64Encode, b64urlDecode, b64urlEncode, concatBytes, utf8Decode, utf8Encode
} from './Bytes';
import {
  SessionKeys, canonicalString, deriveSessionKeys, downAad, fileAad, open, paramsAad, randomBytes, seal,
  signRequest, sseAad, upAad, NONCE_BYTES, TAG_BYTES
} from './E2ee';
import { T, TF } from './I18n';

export const API_PREFIX: string = '/api/mobile/v1';
/** 随请求头 X-Dsh-App-Version 上报的 App 版本（与 AppScope/app.json5 的 versionName 一致）。 */

export const APP_VERSION: string = '1.1.3';
/** 与 AppScope/app.json5 versionCode 一致（关于页显示）。 */
export const APP_VERSION_CODE: number = 1000013;

export interface ApiRequestOptions {
  /** 留在 URL 上的查询参数（有序，签名按此顺序）。 */
  publicQuery?: Array<[string, string]>;
  /** 私密查询参数（path/query/refs），封进 X-Dsh-Params，不进 URL。 */
  privateParams?: Record<string, Object>;
  /** POST 明文 body（会被封进信封）。GET 不要传。 */
  body?: Record<string, Object>;
}

/** WebSocket 升级路由（/preview）的连接目标：地址已换成 ws/wss，头里是同一套签名。 */
export interface WsTarget {
  url: string;
  header: Record<string, string>;
  /** 诊断用：当前候选的种类与地址。 */
  route: string;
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
      'X-Dsh-Platform': 'HarmonyOS',
      'X-Dsh-App-Version': APP_VERSION,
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
      throw new ApiError(0, 'compressed-unsupported', T('the_host_returned_a_compressed'));
    }
    const n: string = typeof env['n'] === 'string' ? env['n'] as string : '';
    const c: string = typeof env['c'] === 'string' ? env['c'] as string : '';
    if (!n || !c) {
      throw new ApiError(0, 'bad-envelope', T('response_envelope_is_missing_the_n_c'));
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
        const message: string = typeof e['message'] === 'string' ? e['message'] as string : TF('request_failed_http', status);
        return new ApiError(status, code, message);
      }
      if (typeof json['code'] === 'string') {
        return new ApiError(status, json['code'] as string, TF('request_failed_http', status));
      }
    }
    return new ApiError(status, '', rawText ? rawText.substring(0, 200) : TF('request_failed_http', status));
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
          method: httpMethodOf(method),
          header: parts.header,
          extraData: parts.extraData === '' ? undefined : parts.extraData,
          connectTimeout: 10000,
          readTimeout: 30000
        });
        status = resp.responseCode;
        text = typeof resp.result === 'string' ? resp.result : '';
      } catch (e) {
        lastNetError = (e as Error).message || T('network_unreachable');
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
        throw new ApiError(status, 'bad-response', T('host_reply_is_not_valid_json'));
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
    throw new ApiError(0, 'network', TF('none_of_the_addresses_could_be', lastNetError));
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
      throw new ApiError(0, 'bad-response', T('directory_listing_response_is'));
    }
    return listing as DirListing;
  }

  /* ── 二期端点：过程详情、审批/提问、模型、附件、文件、会话管理、自动化、插件 ── */

  /**
   * 发一条请求、按「分块信封」读二进制回包（/file/read 等下载类端点，契约 §8.3(6)）。
   *
   * 块形状：[4 字节大端长度][12 字节 nonce][密文 + 16 字节 tag]，长度字段只算「密文 + tag」；
   * 每块 AAD = fileAad(<签名路径>, <本次请求 nonce>, <块序号>)，块序号从 1 起（本工程只从文件头读，
   * offset 恒为 0，所以首块序号恒为 1）。错误响应仍是明文 JSON，先按错误读。
   */
  async requestFileChunks(path: string, body: Record<string, Object>): Promise<FileBytes> {
    const total: number = this.session.candidates.length;
    let lastNetError: string = '';
    for (let step = 0; step < total; step++) {
      const idx: number = (this.session.activeCandidate + step) % total;
      const base: string = this.session.candidates[idx].url;
      const parts: EnvelopeParts = await this.buildRequest('POST', path, { body: body }, base);
      const req = http.createHttp();
      let status: number = 0;
      let raw: ArrayBuffer = new ArrayBuffer(0);
      let headers: Record<string, Object> = {};
      try {
        const resp: http.HttpResponse = await req.request(parts.url, {
          method: http.RequestMethod.POST,
          header: parts.header,
          extraData: parts.extraData,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 10000,
          readTimeout: 60000
        });
        status = resp.responseCode;
        if (resp.result instanceof ArrayBuffer) {
          raw = resp.result as ArrayBuffer;
        }
        headers = resp.header as Record<string, Object>;
      } catch (e) {
        lastNetError = (e as Error).message || T('network_unreachable');
        continue;
      } finally {
        req.destroy();
      }
      if (idx !== this.session.activeCandidate) {
        this.session.activeCandidate = idx;
        this.onSessionChanged(this.session);
      }
      const bytes: Uint8Array = new Uint8Array(raw);
      const contentType: string = headerValue(headers, 'content-type');
      if (status >= 400 || contentType.indexOf('application/x-dsh-e2ee-chunks') < 0) {
        // 明文错误（或意外的 JSON 信封）：按普通响应的口径报错。
        let json: Record<string, Object> | null = null;
        const text: string = utf8Decode(bytes);
        try {
          json = JSON.parse(text) as Record<string, Object>;
        } catch (e) {
          json = null;
        }
        if (status === 400 && json !== null) {
          const err: ApiError = this.toApiError(status, json, text);
          if (err.code === 'e2ee-clock-skew') {
            const st: number = this.serverTimeOf(json);
            if (st > 0) {
              this.session.clockOffsetMs = st - Date.now();
              this.onSessionChanged(this.session);
              return await this.requestFileChunks(path, body);
            }
          }
          throw err;
        }
        throw this.toApiError(status >= 400 ? status : 0, json, status >= 400 ? text : T('the_host_didn_t_reply_with_chunked'));
      }
      const keys: SessionKeys = await this.ensureKeys();
      const out: Uint8Array[] = [];
      let outLen: number = 0;
      let pos: number = 0;
      let seq: number = 0;
      while (pos + 4 <= bytes.length) {
        const len: number = ((bytes[pos] << 24) >>> 0) + (bytes[pos + 1] << 16) + (bytes[pos + 2] << 8) + bytes[pos + 3];
        const start: number = pos + 4;
        const end: number = start + NONCE_BYTES + len;
        if (len < TAG_BYTES || end > bytes.length) {
          throw new ApiError(0, 'bad-response', T('file_chunk_truncated'));
        }
        seq += 1;
        const plain: Uint8Array = await open(keys.down, bytes.subarray(start, end), fileAad(path, parts.nonce, seq));
        out.push(plain);
        outLen += plain.length;
        pos = end;
      }
      const merged: Uint8Array = new Uint8Array(outLen);
      let at: number = 0;
      for (const chunk of out) {
        merged.set(chunk, at);
        at += chunk.length;
      }
      const sizeText: string = headerValue(headers, 'x-dsh-file-size');
      const fileSize: number = sizeText ? Number(sizeText) : -1;
      const result: FileBytes = {
        bytes: merged,
        mediaType: headerValue(headers, 'x-dsh-content-type'),
        fileSize: isNaN(fileSize) ? -1 : fileSize,
        truncated: !isNaN(fileSize) && fileSize > merged.length
      };
      return result;
    }
    throw new ApiError(0, 'network', TF('none_of_the_addresses_could_be', lastNetError));
  }

  /**
   * 读宿主文件的前 maxBytes 字节（只读预览）。宿主每段最多 2MiB、非尾段须按 64KiB 对齐，
   * 这里按 2MiB 一段顺序取，直到读够或到文件尾。
   * 宿主只放行「已登记工作区 ∪ 当前会话项目目录」里的文件（403 outside-allowed）。
   */
  async readFile(filePath: string, sessionId: string, maxBytes: number): Promise<FileBytes> {
    const SEGMENT: number = 2 * 1024 * 1024;
    const parts: Uint8Array[] = [];
    let got: number = 0;
    let fileSize: number = -1;
    let mediaType: string = '';
    let offset: number = 0;
    while (got < maxBytes) {
      const body: Record<string, Object> = { 'path': filePath, 'length': SEGMENT };
      if (offset > 0) {
        body['offset'] = offset;
      }
      if (sessionId) {
        body['sessionId'] = sessionId;
      }
      const seg: FileBytes = await this.requestFileChunks(API_PREFIX + '/file/read', body);
      if (seg.fileSize >= 0) {
        fileSize = seg.fileSize;
      }
      if (seg.mediaType) {
        mediaType = seg.mediaType;
      }
      parts.push(seg.bytes);
      got += seg.bytes.length;
      offset += seg.bytes.length;
      if (seg.bytes.length < SEGMENT || (fileSize >= 0 && offset >= fileSize)) {
        break;
      }
    }
    const merged: Uint8Array = new Uint8Array(got);
    let at: number = 0;
    for (const p of parts) {
      merged.set(p, at);
      at += p.length;
    }
    const result: FileBytes = {
      bytes: merged.length > maxBytes ? merged.subarray(0, maxBytes) : merged,
      mediaType: mediaType,
      fileSize: fileSize,
      truncated: fileSize >= 0 ? fileSize > Math.min(merged.length, maxBytes) : merged.length > maxBytes
    };
    return result;
  }

  /** 一步过程的详情（/session/step）：清单只带摘要与位置，正文点开才取。 */
  async getStep(sessionId: string, step: TurnStep): Promise<StepDetail> {
    const query: Array<[string, string]> = [['sessionId', sessionId], ['kind', step.kind === 'think' ? 'think' : 'tool']];
    if (step.callId) {
      query.push(['callId', step.callId]);
    }
    if (step.index !== undefined) {
      query.push(['index', String(step.index)]);
    }
    if (step.seq !== undefined) {
      query.push(['seq', String(step.seq)]);
    }
    if (step.resultSeq !== undefined) {
      query.push(['resultSeq', String(step.resultSeq)]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/session/step', { publicQuery: query });
    const detail: Object | undefined = json['step'];
    if (detail === undefined || typeof detail !== 'object') {
      throw new ApiError(0, 'bad-response', T('process_detail_response_is_missing'));
    }
    return detail as StepDetail;
  }

  /** 审批作答：outcome = 'allowed-once' | 'rejected'（宿主 approvals.js ANSWER_OUTCOMES）。 */
  async respondApproval(rpcId: string, sessionId: string, approvalId: string, outcome: string,
    reason: string): Promise<void> {
    const body: Record<string, Object> = {
      'rpcId': rpcId,
      'sessionId': sessionId,
      'approvalId': approvalId,
      'outcome': outcome
    };
    if (reason) {
      body['reason'] = reason;
    }
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/approval/respond', { body: body });
  }

  /** 提问作答：每题恰好一条 { id, selected[], custom? }（宿主 questions.js normalizeAnswers）。 */
  async respondQuestion(rpcId: string, sessionId: string, answers: QuestionAnswer[]): Promise<void> {
    const list: Object[] = [];
    for (const a of answers) {
      const item: Record<string, Object> = { 'id': a.id, 'selected': a.selected as Object[] };
      if (a.custom !== undefined) {
        item['custom'] = a.custom;
      }
      list.push(item);
    }
    const answer: Record<string, Object> = { 'answers': list };
    const body: Record<string, Object> = { 'rpcId': rpcId, 'sessionId': sessionId, 'answer': answer };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/question/respond', { body: body });
  }

  /**
   * 发送（带图片与模型选择的完整形状）。图片走内联 base64（宿主 session-send.js 两种形状都认）；
   * modelSelection 随消息带上，由宿主在提交 prompt 前落到会话（不单独发切换请求）。
   * mode：'queue'（运行中排队）| 'steer'（运行中插话）。
   */
  async sendContent(sessionId: string, text: string, images: OutgoingImage[], clientMessageId: string,
    mode: string, selection: ModelSelection | null): Promise<void> {
    const content: Object[] = [];
    for (const img of images) {
      const block: Record<string, Object> = {
        'type': 'image',
        'mediaType': img.mediaType,
        'data': img.data,
        'name': img.name
      };
      content.push(block);
    }
    if (text.trim()) {
      const t: Record<string, Object> = { 'type': 'text', 'text': text };
      content.push(t);
    }
    const body: Record<string, Object> = {
      'sessionId': sessionId,
      'content': content,
      'clientMessageId': clientMessageId,
      'mode': mode
    };
    if (selection !== null) {
      const sel: Record<string, Object> = { 'provider': selection.provider, 'model': selection.model };
      if (selection.reasoningEffort) {
        sel['reasoningEffort'] = selection.reasoningEffort;
      }
      body['modelSelection'] = sel;
    }
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/send', { body: body });
  }

  /** 模型目录与当前选择（GET /session/models）。 */
  async getModels(sessionId: string): Promise<ModelsInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/session/models', { publicQuery: [['sessionId', sessionId]] });
    const groups: ModelGroup[] = [];
    const rawGroups: Object | undefined = json['groups'];
    if (Array.isArray(rawGroups)) {
      for (const g of rawGroups as Object[]) {
        const gr: Record<string, Object> = g as Record<string, Object>;
        const models: ModelEntry[] = [];
        const rawModels: Object | undefined = gr['models'];
        if (Array.isArray(rawModels)) {
          for (const m of rawModels as Object[]) {
            const mr: Record<string, Object> = m as Record<string, Object>;
            const entry: ModelEntry = { id: strOf(mr['id']), name: strOf(mr['name']) };
            if (typeof mr['description'] === 'string') {
              entry.description = mr['description'] as string;
            }
            const rs: Object | undefined = mr['reasoning'];
            if (rs !== undefined && typeof rs === 'object') {
              const rr: Record<string, Object> = rs as Record<string, Object>;
              const efforts: ModelEffort[] = [];
              const rawEfforts: Object | undefined = rr['efforts'];
              if (Array.isArray(rawEfforts)) {
                for (const ef of rawEfforts as Object[]) {
                  const er: Record<string, Object> = ef as Record<string, Object>;
                  const effort: ModelEffort = { id: strOf(er['id']), name: strOf(er['name']) };
                  efforts.push(effort);
                }
              }
              const reasoning: ModelReasoning = { efforts: efforts };
              if (typeof rr['defaultEffort'] === 'string') {
                reasoning.defaultEffort = rr['defaultEffort'] as string;
              }
              entry.reasoning = reasoning;
            }
            if (entry.id) {
              models.push(entry);
            }
          }
        }
        const group: ModelGroup = { id: strOf(gr['id']), name: strOf(gr['name']), models: models };
        groups.push(group);
      }
    }
    const info: ModelsInfo = { groups: groups };
    const cur: Object | undefined = json['current'];
    if (cur !== undefined && typeof cur === 'object') {
      const cr: Record<string, Object> = cur as Record<string, Object>;
      const sel: ModelSelection = { provider: strOf(cr['provider']), model: strOf(cr['model']) };
      if (typeof cr['reasoningEffort'] === 'string') {
        sel.reasoningEffort = cr['reasoningEffort'] as string;
      }
      info.current = sel;
    }
    const def: Object | undefined = json['defaultModel'];
    if (def !== undefined && def !== null && typeof def === 'object') {
      const dr: Record<string, Object> = def as Record<string, Object>;
      const sel: ModelSelection = { provider: strOf(dr['provider']), model: strOf(dr['model']) };
      if (sel.provider && sel.model) {
        if (typeof dr['reasoningEffort'] === 'string') {
          sel.reasoningEffort = dr['reasoningEffort'] as string;
        }
        info.defaultModel = sel;
      }
    }
    if (typeof json['routable'] === 'boolean') {
      info.routable = json['routable'] as boolean;
    }
    return info;
  }

  /** 单张附件图的字节（base64，宿主 /session/attachment 普通档）。 */
  async getAttachment(sessionId: string, attachmentId: string): Promise<AttachmentData> {
    const body: Record<string, Object> = { 'sessionId': sessionId, 'attachmentId': attachmentId };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/session/attachment', { body: body });
    const data: AttachmentData = { mediaType: strOf(json['mediaType']), data: strOf(json['data']) };
    if (typeof json['name'] === 'string') {
      data.name = json['name'] as string;
    }
    if (!data.data) {
      throw new ApiError(404, 'not-found', T('the_attachment_can_no_longer_be_read'));
    }
    return data;
  }

  /** 新建会话（可选指定工作目录）。返回新会话 id。 */
  async newSession(cwd: string): Promise<string> {
    const body: Record<string, Object> = {};
    if (cwd) {
      body['cwd'] = cwd;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/session/new', { body: body });
    const id: string = strOf(json['sessionId']);
    if (!id) {
      throw new ApiError(0, 'bad-response', T('creating_the_session_returned_no'));
    }
    return id;
  }

  async renameSession(sessionId: string, title: string): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId, 'title': title };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/rename', { body: body });
  }

  /** 置顶 / 取消置顶。 */
  async setPinned(sessionId: string, pinned: boolean): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId };
    await this.request<Record<string, Object>>('POST',
      API_PREFIX + (pinned ? '/workspace/pin-session' : '/workspace/unpin-session'), { body: body });
  }

  /** 归档 / 恢复。归档运行中的会话时宿主可能回 workspace/session-active，需要用户确认后带 stopActivity 重发。 */
  async setArchived(sessionId: string, archived: boolean, stopActivity: boolean): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId };
    if (archived && stopActivity) {
      body['stopActivity'] = true;
    }
    await this.request<Record<string, Object>>('POST',
      API_PREFIX + (archived ? '/workspace/archive-session' : '/workspace/unarchive-session'), { body: body });
  }

  /** 已归档会话（archived=1 子集）。 */
  async getArchivedSessions(): Promise<SessionSummary[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/sessions', { publicQuery: [['archived', '1']] });
    return Array.isArray(json['items']) ? json['items'] as SessionSummary[] : [];
  }

  /** 会话派出的子代理目录（只读）。 */
  async getSubagents(sessionId: string): Promise<SubagentEntry[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/subagents', { publicQuery: [['sessionId', sessionId]] });
    return Array.isArray(json['entries']) ? json['entries'] as SubagentEntry[] : [];
  }

  /**
   * 子代理会话的消息（/session/messages 带 durable 父地址 parentSessionId + mode，宿主 session-snapshot.js）。
   * mode 只能是 'one-shot' | 'continuable'；unknown / external 宿主不给读。
   */
  async getSubagentMessages(childSessionId: string, parentSessionId: string, mode: string,
    afterSeq: number, limit: number): Promise<MessagesResult> {
    const query: Array<[string, string]> = [
      ['sessionId', childSessionId], ['parentSessionId', parentSessionId], ['mode', mode]
    ];
    if (afterSeq > 0) {
      query.push(['afterSeq', String(afterSeq)]);
    }
    query.push(['limit', String(limit)]);
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/session/messages', { publicQuery: query });
    return {
      items: Array.isArray(json['items']) ? json['items'] as ChatMessage[] : [],
      lastSeq: typeof json['lastSeq'] === 'number' ? json['lastSeq'] as number : 0,
      hasMore: json['hasMore'] === true,
      resyncRequired: json['resyncRequired'] === true
    };
  }

  /**
   * 给可继续子代理续一条消息（POST /subagents/prompt）。宿主固定 mode=continuable；
   * clientMessageId 让宿主去重，超时重试不会让子代理说两遍。delivery 默认 queue。
   */
  async promptSubagent(parentSessionId: string, childSessionId: string, text: string,
    clientMessageId: string): Promise<void> {
    const block: Record<string, Object> = { 'type': 'text', 'text': text };
    const body: Record<string, Object> = {
      'parentSessionId': parentSessionId,
      'childSessionId': childSessionId,
      'content': [block] as Object[],
      'clientMessageId': clientMessageId,
      'delivery': 'queue'
    };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/subagents/prompt', { body: body });
  }

  /** 打断可继续子代理当前这一轮（POST /subagents/interrupt）。 */
  async interruptSubagent(parentSessionId: string, childSessionId: string): Promise<void> {
    const body: Record<string, Object> = { 'parentSessionId': parentSessionId, 'childSessionId': childSessionId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/subagents/interrupt', { body: body });
  }

  /** 全部定时任务（active + inactive）。宿主没有该能力时回 503。 */
  async getScheduleCatalog(): Promise<ScheduleRecord[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/schedule/catalog');
    return Array.isArray(json['records']) ? json['records'] as ScheduleRecord[] : [];
  }

  /** 定时任务操作：action = 'pause' | 'resume' | 'run'。 */
  async scheduleAction(action: string, id: string): Promise<void> {
    const body: Record<string, Object> = { 'id': id };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/schedule/' + action, { body: body });
  }

  async scheduleDelete(sessionId: string, id: string): Promise<void> {
    const body: Record<string, Object> = { 'id': id };
    if (sessionId) {
      body['sessionId'] = sessionId;
    }
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/schedule/delete', { body: body });
  }

  /**
   * 新建定时任务（POST /schedule/create，宿主 schedule-edit.js）。
   * timing 必须是宿主 wire 形状（snake_case）：
   *   { kind:'every', every_seconds } | { kind:'cron', cron:{ expression, time_zone } } …
   * target 缺省时宿主按 new_once 处理；create.cwd / create.agentPreset 决定新会话的工作目录与 Agent 预设。
   * 宿主新建接口没有 active 字段：要「建好即停用」由调用方随后调 /schedule/pause。
   */
  async createSchedule(title: string, prompt: string, timing: Record<string, Object>,
    target: Record<string, Object> | null): Promise<ScheduleRecord> {
    const body: Record<string, Object> = { 'title': title, 'prompt': prompt, 'timing': timing };
    if (target !== null) {
      body['target'] = target;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/schedule/create', { body: body });
    const rec: Object | undefined = json['record'];
    if (rec === undefined || typeof rec !== 'object') {
      throw new ApiError(0, 'bad-response', T('creating_the_schedule_returned_no'));
    }
    return rec as ScheduleRecord;
  }

  /**
   * 编辑定时任务（POST /schedule/update）。patch 是 { title, prompt, timing, target, active } 的任意子集；
   * expectedUpdatedAt 原样回传做 CAS，别处改过时宿主回 409 schedule_conflict。
   */
  async updateSchedule(id: string, patch: Record<string, Object>, expectedUpdatedAt: string): Promise<ScheduleRecord> {
    const body: Record<string, Object> = { 'id': id, 'patch': patch };
    if (expectedUpdatedAt) {
      body['expectedUpdatedAt'] = expectedUpdatedAt;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/schedule/update', { body: body });
    const rec: Object | undefined = json['record'];
    if (rec === undefined || typeof rec !== 'object') {
      throw new ApiError(0, 'bad-response', T('saving_the_schedule_returned_no_task'));
    }
    return rec as ScheduleRecord;
  }

  /** Agent 预设目录（GET /agent-presets）。 */
  async getAgentPresets(): Promise<AgentPresetItem[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>('GET', API_PREFIX + '/agent-presets');
    return Array.isArray(json['presets']) ? json['presets'] as AgentPresetItem[] : [];
  }

  /** 工作区清单（GET /workspaces；fresh=1 为写后刷新，跳过宿主仓库识别缓存）。 */
  async getWorkspaces(fresh: boolean): Promise<WorkspaceItem[]> {
    const query: Array<[string, string]> = [];
    if (fresh) {
      query.push(['fresh', '1']);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/workspaces', { publicQuery: query });
    return Array.isArray(json['items']) ? json['items'] as WorkspaceItem[] : [];
  }

  /** 宿主插件清单（只读）。 */
  async getPlugins(): Promise<PluginItem[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>('GET', API_PREFIX + '/plugins');
    return Array.isArray(json['items']) ? json['items'] as PluginItem[] : [];
  }

  /* ── 插件管理（/plugin/market/*、/plugin/catalog） ──────────────────── */

  /** 已装 / 可按需装的插件包（宿主插件管理器 listBundles）。老宿主回 503 plugin-market-unavailable。 */
  async getPluginBundles(): Promise<PluginBundle[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>('GET', API_PREFIX + '/plugin/market');
    return Array.isArray(json['bundles']) ? json['bundles'] as PluginBundle[] : [];
  }

  /**
   * 插件市场（社区精选清单，宿主读外网后收窄、缓存 10 分钟）。
   * 注意：宿主只从 URL 读 q（X-Dsh-Params 白名单只有 path/query/refs），所以搜索词留在 URL 上。
   */
  async getPluginCatalog(q: string, offset: number, limit: number): Promise<PluginCatalogPage> {
    const query: Array<[string, string]> = [];
    if (q.trim()) {
      query.push(['q', q.trim()]);
    }
    query.push(['offset', String(offset)]);
    query.push(['limit', String(limit)]);
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/plugin/catalog', { publicQuery: query });
    const page: PluginCatalogPage = {
      items: Array.isArray(json['items']) ? json['items'] as PluginCatalogItem[] : [],
      total: typeof json['total'] === 'number' ? json['total'] as number : 0,
      hasMore: json['hasMore'] === true
    };
    return page;
  }

  /** 装之前先问一句 spec 是什么。 */
  async inspectPlugin(spec: string): Promise<PluginInspect> {
    const body: Record<string, Object> = { 'spec': spec };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/market/inspect', { body: body });
    return json as Object as PluginInspect;
  }

  /** 开始安装（宿主立即回 202 + requestId，结果用 pluginProgress 轮询）。 */
  async installPlugin(spec: string, requestId: string): Promise<string> {
    const body: Record<string, Object> = { 'spec': spec, 'requestId': requestId };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/market/install', { body: body });
    return strOf(json['requestId']) || requestId;
  }

  /** 卸载（仅宿主标 removable 的包；本 App 依赖的 dsh-mobile-plugin 宿主一律拒绝）。 */
  async removePlugin(name: string, requestId: string): Promise<string> {
    const body: Record<string, Object> = { 'name': name, 'requestId': requestId };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/market/remove', { body: body });
    return strOf(json['requestId']) || requestId;
  }

  async pluginProgress(requestId: string): Promise<PluginProgress> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/plugin/market/progress', { publicQuery: [['requestId', requestId]] });
    return json as Object as PluginProgress;
  }

  async cancelPluginTask(requestId: string): Promise<void> {
    const body: Record<string, Object> = { 'requestId': requestId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/plugin/market/cancel', { body: body });
  }

  /** 启用 / 停用（依赖留着）。 */
  async setPluginEnabled(name: string, enabled: boolean): Promise<PluginOperation | null> {
    const body: Record<string, Object> = { 'name': name, 'enabled': enabled };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/market/enabled', { body: body });
    const op: Object | undefined = json['operation'];
    return op !== undefined && op !== null && typeof op === 'object' ? op as PluginOperation : null;
  }

  /* ── 插件自更新（/plugin/self、/plugin/update/*，宿主 0.5.187） ─────── */

  /**
   * 本 App 连接所靠的宿主插件自身状态。无自更新外壳时 supported=false 仍回 200，
   * 调用方只读展示、不要当错误。老宿主没有这个端点时会回 404，同样按只读降级。
   */
  async getPluginSelf(): Promise<PluginSelfInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/plugin/self');
    return parsePluginSelf(json['plugin']);
  }

  /** 开关自动更新。无外壳时宿主回 409 plugin_auto_unavailable，中文文案在 ApiError 里。 */
  async setPluginAutoUpdate(enabled: boolean): Promise<PluginSelfInfo> {
    const body: Record<string, Object> = { 'enabled': enabled };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/self/auto', { body: body });
    return parsePluginSelf(json['plugin']);
  }

  /** 自更新任务状态（apply 后轮询它直到不忙 / lastApply 变化）。 */
  async getPluginUpdateStatus(): Promise<PluginUpdateStatus | null> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/plugin/update/status');
    const st: PluginUpdateStatus | null = parsePluginUpdateStatus(json['status']);
    return st !== null ? st : parsePluginUpdateStatus(json as Object);
  }

  /** 立即查一次有没有新版。回 update（latest / 是否有更新 / 更新说明）与当前 status。 */
  async checkPluginUpdate(): Promise<PluginUpdateCheckResult> {
    const body: Record<string, Object> = {};
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/update/check', { body: body });
    const u: Record<string, Object> = json['update'] !== undefined && json['update'] !== null &&
      typeof json['update'] === 'object' ? json['update'] as Record<string, Object> : {};
    const update: PluginUpdateInfo = {
      installedVersion: strOf(u['installedVersion']),
      latestVersion: strOf(u['latestVersion']),
      updateAvailable: u['updateAvailable'] === true
    };
    if (strOf(u['releaseNotes'])) {
      update.releaseNotes = strOf(u['releaseNotes']);
    }
    const checkedAt: number | undefined = numOf(u['checkedAt']);
    if (checkedAt !== undefined) {
      update.checkedAt = checkedAt;
    }
    return { update: update, status: parsePluginUpdateStatus(json['status']) };
  }

  /**
   * 立即应用更新：宿主马上回包、后台跑，调用方轮询 getPluginUpdateStatus 看结果。
   * force=true 时即使宿主觉得已是最新也重装一遍（界面默认不带）。
   */
  async applyPluginUpdate(force: boolean): Promise<PluginUpdateStatus | null> {
    const body: Record<string, Object> = {};
    if (force) {
      body['force'] = true;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/update/apply', { body: body });
    return parsePluginUpdateStatus(json['status']);
  }

  /** 推迟自动更新提醒 / 应用（minutes 缺省由宿主定）。 */
  async deferPluginUpdate(minutes: number): Promise<PluginUpdateStatus | null> {
    const body: Record<string, Object> = {};
    if (minutes > 0) {
      body['minutes'] = Math.trunc(minutes);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/plugin/update/defer', { body: body });
    return parsePluginUpdateStatus(json['status']);
  }

  /* ── 工作区（/workspace/*、/directory/*） ─────────────────────────── */

  /** 目录浏览（/directory/list，path 走 X-Dsh-Params；缺省 = 宿主主目录）。 */
  async listDirs(path: string): Promise<DirListing> {
    const opts: ApiRequestOptions = {};
    if (path) {
      opts.privateParams = { 'path': path };
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/directory/list', opts);
    const listing: Object | undefined = json['listing'];
    if (listing === undefined || typeof listing !== 'object') {
      throw new ApiError(0, 'bad-response', T('directory_response_is_missing_the'));
    }
    return listing as DirListing;
  }

  /** 在宿主 path 下新建文件夹，返回新路径。 */
  async createDirectory(path: string, name: string): Promise<string> {
    const body: Record<string, Object> = { 'path': path, 'name': name };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/directory/create', { body: body });
    return strOf(json['path']);
  }

  /** 把宿主目录采纳为工作区（已存在则返回现有项）。 */
  async createWorkspace(path: string): Promise<WorkspaceItem | null> {
    const body: Record<string, Object> = { 'path': path };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/workspace/create', { body: body });
    const w: Object | undefined = json['workspace'];
    return w !== undefined && w !== null && typeof w === 'object' ? w as WorkspaceItem : null;
  }

  async renameWorkspace(workspaceId: string, title: string): Promise<void> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId, 'title': title };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/workspace/rename', { body: body });
  }

  /** 删除工作区登记（宿主保留目录与会话日志）。 */
  async deleteWorkspace(workspaceId: string): Promise<void> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/workspace/delete', { body: body });
  }

  /* ── Git（/git/*，封闭动词；workspaceId + repo 定位仓库） ───────────── */

  /** 读类 git 端点的公共查询串。repo（仓库根绝对路径）宿主只从 URL 读，不在 X-Dsh-Params 白名单里。 */
  private gitQuery(workspaceId: string, repo: string): Array<[string, string]> {
    const q: Array<[string, string]> = [['workspaceId', workspaceId]];
    if (repo) {
      q.push(['repo', repo]);
    }
    return q;
  }

  private gitBody(workspaceId: string, repo: string): Record<string, Object> {
    const b: Record<string, Object> = { 'workspaceId': workspaceId };
    if (repo) {
      b['repo'] = repo;
    }
    return b;
  }

  async gitRepo(workspaceId: string, repo: string): Promise<GitRepoInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/repo', { publicQuery: this.gitQuery(workspaceId, repo) });
    return json as Object as GitRepoInfo;
  }

  async gitStatus(workspaceId: string, repo: string): Promise<GitStatus> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/status', { publicQuery: this.gitQuery(workspaceId, repo) });
    return toGitStatus(json);
  }

  /** 单文件 diff：工作区（默认）/ 已暂存（staged）/ 某次提交（commit）。path 走 X-Dsh-Params。 */
  async gitDiff(workspaceId: string, repo: string, path: string, staged: boolean, commit: string): Promise<GitDiff> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    if (staged) {
      q.push(['staged', '1']);
    }
    if (commit) {
      q.push(['commit', commit]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/diff', { publicQuery: q, privateParams: { 'path': path } });
    return json as Object as GitDiff;
  }

  async gitLog(workspaceId: string, repo: string, skip: number, limit: number): Promise<GitLogPage> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    q.push(['limit', String(limit)]);
    q.push(['skip', String(skip)]);
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/log', { publicQuery: q });
    const page: GitLogPage = {
      commits: Array.isArray(json['commits']) ? json['commits'] as GitCommit[] : [],
      hasMore: json['hasMore'] === true
    };
    return page;
  }

  async gitShow(workspaceId: string, repo: string, hash: string): Promise<GitCommit> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    q.push(['hash', hash]);
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/show', { publicQuery: q });
    const c: Object | undefined = json['commit'];
    if (c === undefined || typeof c !== 'object') {
      throw new ApiError(0, 'bad-response', T('commit_details_are_missing_the'));
    }
    return c as GitCommit;
  }

  async gitBranches(workspaceId: string, repo: string): Promise<GitBranches> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/git/branches', { publicQuery: this.gitQuery(workspaceId, repo) });
    const b: GitBranches = {
      current: typeof json['current'] === 'string' ? json['current'] as string : null,
      detached: json['detached'] === true,
      branches: Array.isArray(json['branches']) ? json['branches'] as GitBranch[] : []
    };
    return b;
  }

  /** 暂存 / 取消暂存：paths 为空表示全部（all）。回包带新的变更清单。 */
  async gitStage(workspaceId: string, repo: string, paths: string[], unstage: boolean): Promise<GitStatus> {
    const body: Record<string, Object> = this.gitBody(workspaceId, repo);
    if (paths.length === 0) {
      body['all'] = true;
    } else {
      body['paths'] = paths as Object[];
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + (unstage ? '/git/unstage' : '/git/stage'), { body: body });
    const st: Object | undefined = json['status'];
    return toGitStatus(st !== undefined && typeof st === 'object' ? st as Record<string, Object> : {});
  }

  /** 提交已暂存的改动，返回短提交号。 */
  async gitCommit(workspaceId: string, repo: string, message: string): Promise<string> {
    const body: Record<string, Object> = this.gitBody(workspaceId, repo);
    body['message'] = message;
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/git/commit', { body: body });
    return strOf(json['shortHash']) || strOf(json['hash']);
  }

  /** 切到已有本地分支或新建一条（有未提交改动时宿主 409 DIRTY）。 */
  async gitCheckout(workspaceId: string, repo: string, branch: string, create: boolean): Promise<string> {
    const body: Record<string, Object> = this.gitBody(workspaceId, repo);
    body['branch'] = branch;
    if (create) {
      body['create'] = true;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/git/checkout', { body: body });
    return strOf(json['branch']);
  }

  /** 把当前分支推到已有上游（永不强制；没上游 / 落后远端宿主都拒）。 */
  async gitPush(workspaceId: string, repo: string): Promise<GitPushResult> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/git/push', { body: this.gitBody(workspaceId, repo) });
    return json as Object as GitPushResult;
  }

  /**
   * 拉取当前分支的上游（只做 fast-forward，绝不自动合并）。
   * 脏工作区 409 DIRTY、无上游 409 NO_UPSTREAM、分叉 409 DIVERGED、认证失败 AUTH_FAILED；
   * 老宿主无此端点回 404（无业务 code），页面降级提示宿主版本过旧。
   */
  async gitPull(workspaceId: string, repo: string): Promise<GitPullResult> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/git/pull', { body: this.gitBody(workspaceId, repo) });
    const r: GitPullResult = {
      branch: strOf(json['branch']),
      before: strOf(json['before']),
      after: strOf(json['after']),
      changedFiles: typeof json['changedFiles'] === 'number' ? json['changedFiles'] as number : 0
    };
    return r;
  }

  /* ── 工作区快照（/snapshots/*，影子 git 仓库，不碰工作区自己的 .git） ── */

  /** 快照列表（新→旧）+ 配置。老宿主无此端点回 404，页面降级提示宿主版本过旧。 */
  async snapshotList(workspaceId: string): Promise<SnapshotList> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/snapshots/list', { publicQuery: [['workspaceId', workspaceId]] });
    const list: SnapshotList = {
      snapshots: snapshotsOf(json['snapshots']),
      config: snapshotConfigOf(json['config'])
    };
    return list;
  }

  /** 手动打一个快照点（label 可空，宿主给默认名）。 */
  async snapshotCreate(workspaceId: string, label: string): Promise<SnapshotItem> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId };
    if (label.trim()) {
      body['label'] = label.trim();
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/snapshots/create', { body: body });
    return snapshotOf(json['snapshot']);
  }

  /**
   * 快照 → 当前工作区的差异：文件清单；path 非空时另含该文件行级 diff 文本。
   * path 走 X-Dsh-Params（与 /git/diff 同口径，宿主合并回查询串后读）。
   */
  async snapshotDiff(workspaceId: string, id: string, path: string): Promise<SnapshotDiff> {
    const opts: ApiRequestOptions = { publicQuery: [['workspaceId', workspaceId], ['id', id]] };
    if (path) {
      opts.privateParams = { 'path': path };
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/snapshots/diff', opts);
    const files: SnapshotDiffFile[] = [];
    const raw: Object | undefined = json['files'];
    if (Array.isArray(raw)) {
      for (const it of raw as Object[]) {
        if (it !== null && typeof it === 'object') {
          const o: Record<string, Object> = it as Record<string, Object>;
          const f: SnapshotDiffFile = {
            path: strOf(o['path']),
            status: strOf(o['status']),
            additions: typeof o['additions'] === 'number' ? o['additions'] as number : 0,
            deletions: typeof o['deletions'] === 'number' ? o['deletions'] as number : 0
          };
          files.push(f);
        }
      }
    }
    const d: SnapshotDiff = {
      files: files,
      path: strOf(json['path']),
      diff: strOf(json['diff']),
      truncated: json['truncated'] === true
    };
    return d;
  }

  /** 回滚到某个快照（宿主先自动打 preRestore 点；快照之后新增的文件会被删掉）。 */
  async snapshotRestore(workspaceId: string, id: string): Promise<SnapshotRestoreResult> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId, 'id': id };
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/snapshots/restore', { body: body });
    const r: SnapshotRestoreResult = {
      restored: snapshotOf(json['restored']),
      preRestore: snapshotOf(json['preRestore'])
    };
    return r;
  }

  /** 改快照配置（autoSnapshot / retention 任一可省；retention 1–200）。 */
  async snapshotConfig(workspaceId: string, autoSnapshot: boolean | null,
    retention: number | null): Promise<SnapshotConfig> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId };
    if (autoSnapshot !== null) {
      body['autoSnapshot'] = autoSnapshot;
    }
    if (retention !== null) {
      body['retention'] = retention;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/snapshots/config', { body: body });
    return snapshotConfigOf(json['config']);
  }

  /* ── Git PR（与安卓 Endpoints 同口径；宿主只对 GitHub 远端开放） ────── */

  /** PR 列表：state = open / closed / merged / all。回包 { notGithub?, prs:[...] }。 */
  async gitPrs(workspaceId: string, repo: string, state: string): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    q.push(['state', state]);
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/prs', { publicQuery: q });
  }

  /** 某个 PR 的检查：回包 { checks:[{ name, conclusion }] }。 */
  async gitPrChecks(workspaceId: string, repo: string, number: number): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    q.push(['number', String(number)]);
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/pr/checks', { publicQuery: q });
  }

  /** 某个 PR 的评论：回包 { comments:[{ author, createdAt, body }] }。 */
  async gitPrComments(workspaceId: string, repo: string, number: number): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    q.push(['number', String(number)]);
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/pr/comments', { publicQuery: q });
  }

  /** 草稿 PR 标为可评审。 */
  async gitPrReady(workspaceId: string, repo: string, number: number): Promise<Record<string, Object>> {
    const body: Record<string, Object> = this.gitBody(workspaceId, repo);
    body['number'] = number;
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/git/pr/ready', { body: body });
  }

  /** 合并 PR：method = squash / merge（与安卓一致，不提供 rebase）。 */
  async gitPrMerge(workspaceId: string, repo: string, number: number,
    method: string): Promise<Record<string, Object>> {
    const body: Record<string, Object> = this.gitBody(workspaceId, repo);
    body['number'] = number;
    body['method'] = method;
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/git/pr/merge', { body: body });
  }

  /* ── 扩展卡片（聊天内 extension_present 声明卡的状态回写） ─────────── */

  /**
   * 这条会话里被扩展回写过的卡状态：{ cards:[{ cardId, extension, title, detail, updatedAt }] }。
   * cardId 是声明那次 extension_present 工具调用的 callId；老宿主无此端点会抛错，调用方静默降级。
   */
  async extensionCards(sessionId: string): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/extension/cards',
      { publicQuery: [['sessionId', sessionId]] });
  }

  /* ── 宿主设置（/host-settings、/host-settings/mutate） ─────────────────── */

  /** 宿主设置命名空间（只读、已脱敏：密钥只给路径与是否已设置）。 */
  async getHostSettings(): Promise<HostSettingsInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>('GET', API_PREFIX + '/host-settings');
    const info: HostSettingsInfo = {
      writable: json['writable'] === true,
      namespaces: Array.isArray(json['namespaces']) ? json['namespaces'] as HostSettingsNamespace[] : []
    };
    return info;
  }

  /**
   * 改一个设置字段：按路径 set（宿主 settings.mutate，绝不整段 replace）。
   * expectedRevision 做乐观并发，别处改过时宿主回 settings-conflict。返回该命名空间的新视图。
   */
  async setHostSetting(ns: string, path: string[], value: Object, expectedRevision: number): Promise<HostSettingsNamespace> {
    const op: Record<string, Object> = { 'op': 'set', 'path': path as Object[], 'value': value };
    const body: Record<string, Object> = { 'ns': ns, 'ops': [op] as Object[] };
    if (expectedRevision > 0) {
      body['expectedRevision'] = expectedRevision;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/host-settings/mutate', { body: body });
    const v: Object | undefined = json['namespace'];
    if (v === undefined || typeof v !== 'object') {
      throw new ApiError(0, 'bad-response', T('the_host_didn_t_return_the_new_view'));
    }
    return v as HostSettingsNamespace;
  }

  /**
   * 一次改同一命名空间的多个字段（默认模型要 provider+model 一起落，不能分两发）。
   * ops 是 [{ path, value }]，宿主按 set 逐条应用；expectedRevision 做乐观并发。
   */
  async setHostSettings(ns: string, ops: Array<[string[], Object]>, expectedRevision: number):
    Promise<HostSettingsNamespace> {
    const list: Object[] = [];
    for (const kv of ops) {
      const op: Record<string, Object> = { 'op': 'set', 'path': kv[0] as Object[], 'value': kv[1] };
      list.push(op);
    }
    const body: Record<string, Object> = { 'ns': ns, 'ops': list };
    if (expectedRevision > 0) {
      body['expectedRevision'] = expectedRevision;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/host-settings/mutate', { body: body });
    const v: Object | undefined = json['namespace'];
    if (v === undefined || typeof v !== 'object') {
      throw new ApiError(0, 'bad-response', T('the_host_didn_t_return_the_new_view'));
    }
    return v as HostSettingsNamespace;
  }

  /* ── 模型渠道（/channels、/channels/discover|save|delete、/llm/*） ─────── */

  /** 渠道清单（自建 + 外部）。带上次 revision 时宿主可能只回 unchanged。 */
  async getChannels(revision?: string): Promise<ChannelsInfo> {
    const query: Array<[string, string]> = [];
    if (revision) {
      query.push(['rev', revision]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/channels', { publicQuery: query });
    const rev: string = typeof json['revision'] === 'string' ? json['revision'] as string :
      (revision ? revision : '');
    if (json['unchanged'] === true || !Array.isArray(json['channels'])) {
      return { channels: [], revision: rev, unchanged: true };
    }
    const channels: Channel[] = [];
    for (const c of json['channels'] as Object[]) {
      const ch: Channel | null = parseChannel(c);
      if (ch !== null) {
        channels.push(ch);
      }
    }
    return { channels: channels, revision: rev, unchanged: false };
  }

  /**
   * 让宿主代取模型清单（渠道端点常常只有电脑能直连）。
   * id 是编辑中的渠道：宿主按路由名取原来那把 Key；新建不带。
   * 回包 baseUrl 是问通的那个（OpenAI 系可能被补了 /v1），保存时要写它。
   * llm 服务缺失回 503 unsupported，取不到回 422 discover-failed（中文 message）。
   */
  async discoverChannel(id: string, protocol: string, baseUrl: string): Promise<DiscoverResult> {
    const body: Record<string, Object> = { 'protocol': protocol, 'baseUrl': baseUrl };
    if (id) {
      body['id'] = id;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/channels/discover', { body: body });
    const models: ChannelModel[] = [];
    if (Array.isArray(json['models'])) {
      for (const m of json['models'] as Object[]) {
        const model: ChannelModel | null = parseChannelModel(m);
        if (model !== null) {
          models.push(model);
        }
      }
    }
    return { baseUrl: strOf(json['baseUrl']) || baseUrl, models: models };
  }

  /**
   * 保存渠道：无 id 新建（id 由宿主按名称生成），有 id 编辑（不在自建清单回 404）。
   * 新建必须带 apiKey（缺失宿主恒 400「API Key 不能为空」）；编辑留空省略字段
   * = 沿用已存 Key，绝不发空串。Key 经加密信封写入宿主凭据库，不落手机。
   * 返回宿主落盘后的渠道（含生成的 id）。
   */
  async saveChannel(input: ChannelSaveInput): Promise<Channel> {
    const models: Object[] = [];
    for (const m of input.models) {
      const row: Record<string, Object> = { 'id': m.id };
      if (m.name && m.name !== m.id) {
        row['name'] = m.name;
      }
      if (m.contextWindow !== undefined && m.contextWindow > 0) {
        row['contextWindow'] = Math.trunc(m.contextWindow);
      }
      if (m.maxTokens !== undefined && m.maxTokens > 0) {
        row['maxTokens'] = Math.trunc(m.maxTokens);
      }
      if (m.vision === true) {
        row['vision'] = true;
      }
      models.push(row);
    }
    const body: Record<string, Object> = {
      'name': input.name, 'protocol': input.protocol, 'baseUrl': input.baseUrl, 'models': models
    };
    if (input.id) {
      body['id'] = input.id;
    }
    const apiKey: string = (input.apiKey ?? '').trim();
    if (apiKey) {
      body['apiKey'] = apiKey;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/channels/save', { body: body });
    const ch: Channel | null = parseChannel(json['channel']);
    if (ch === null) {
      throw new ApiError(0, 'bad-response', T('the_host_didn_t_return_the_saved'));
    }
    return ch;
  }

  /** 删除一条自建渠道（非自建回 404）。 */
  async deleteChannel(id: string): Promise<void> {
    await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/channels/delete', { body: { 'id': id } });
  }

  /** 宿主模型目录（与会话无关）：每个提供方下真正可请求的模型。 */
  async getLlmModels(): Promise<LlmModelGroup[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/llm/models');
    const groups: LlmModelGroup[] = [];
    if (Array.isArray(json['groups'])) {
      for (const g of json['groups'] as Object[]) {
        if (g === null || typeof g !== 'object') {
          continue;
        }
        const gr: Record<string, Object> = g as Record<string, Object>;
        const provider: string = strOf(gr['provider']);
        if (!provider) {
          continue;
        }
        const models: LlmModelEntry[] = [];
        if (Array.isArray(gr['models'])) {
          for (const m of gr['models'] as Object[]) {
            if (m === null || typeof m !== 'object') {
              continue;
            }
            const mr: Record<string, Object> = m as Record<string, Object>;
            const id: string = strOf(mr['id']);
            if (!id) {
              continue;
            }
            const entry: LlmModelEntry = { id: id, name: strOf(mr['name']) || id };
            if (Array.isArray(mr['reasoningEfforts'])) {
              const efforts: string[] = [];
              for (const e of mr['reasoningEfforts'] as Object[]) {
                if (typeof e === 'string' && e !== '') {
                  efforts.push(e as string);
                }
              }
              if (efforts.length > 0) {
                entry.reasoningEfforts = efforts;
              }
            }
            models.push(entry);
          }
        }
        groups.push({
          provider: provider,
          displayName: strOf(gr['displayName']) || provider,
          models: models
        });
      }
    }
    return groups;
  }

  /** 宿主模型提供方名单（只读）：哪些 provider 存在、哪个在生效。 */
  async getLlmProviders(): Promise<LlmProvider[]> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/llm/providers');
    const providers: LlmProvider[] = [];
    if (Array.isArray(json['providers'])) {
      for (const p of json['providers'] as Object[]) {
        if (p === null || typeof p !== 'object') {
          continue;
        }
        const pr: Record<string, Object> = p as Record<string, Object>;
        const provider: string = strOf(pr['provider']);
        if (!provider) {
          continue;
        }
        providers.push({
          provider: provider,
          displayName: strOf(pr['displayName']) || provider,
          active: pr['active'] === true
        });
      }
    }
    return providers;
  }

  /**
   * 全局默认模型（新会话会用的那个）。走 /session/models 的 defaultModel，
   * 不带 sessionId 时宿主只回全局目录与默认；读不到 / 没设默认回 null。
   */
  async getDefaultModel(): Promise<ModelSelection | null> {
    const info: ModelsInfo = await this.getModels('');
    return info.defaultModel ? info.defaultModel : null;
  }

  /** 宿主当前公布的连接候选（局域网 / 直连 / 中转）。 */
  async getConnectionInfo(): Promise<ConnectionInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/connection-info');
    return json as Object as ConnectionInfo;
  }

  /** 手机自解绑：吊销本机在宿主上的全部凭据（尽力而为，失败不挡本地清除）。 */
  async revokeCredential(): Promise<void> {
    const body: Record<string, Object> = {};
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/device-credential/revoke', { body: body });
  }

  /* ── 1.0.6：排队消息 / 本轮摘要 / 语音 / 旁问 / 团队 / 移动会话 / Git 概览 / 定时详情 / 监控 ── */

  /** 排队消息动作（POST /session/queue/update）：kind = 'edit'（带新正文）| 'remove' | 'steer'。 */
  async queueUpdate(sessionId: string, itemId: string, kind: string, text: string): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId, 'itemId': itemId, 'action': queueAction(kind, text) };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/queue/update', { body: body });
  }

  /** 停止 / 结束交代：{ summary:{ did[], saw[], unfinished?[], outboundCount?, closing? }, source }。 */
  async getStopSummary(sessionId: string, turn: number): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = [['sessionId', sessionId]];
    if (turn >= 0) {
      q.push(['turn', String(turn)]);
    }
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/session/stop-summary', { publicQuery: q });
  }

  /** 某一轮改过的文件（含前后文本，可能 truncated）。 */
  async getSessionChanges(sessionId: string, turn: number): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = [['sessionId', sessionId], ['turn', String(turn)]];
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/session/changes', { publicQuery: q });
  }

  /** 产出文件现状：{ items:[{ path, status, size?, mtime? }] }。 */
  async getArtifacts(sessionId: string, paths: string[]): Promise<Record<string, Object>> {
    const body: Record<string, Object> = { 'sessionId': sessionId, 'paths': paths as Object[] };
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/artifacts', { body: body });
  }

  /** 宿主语音识别能力表（归一化）。 */
  async getVoiceCaps(): Promise<VoiceCaps> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>('GET', API_PREFIX + '/voice/capabilities');
    return parseVoiceCaps(json);
  }

  /** 整段识别：16 kHz / 16-bit / 单声道 PCM WAV 的 base64。回 { text, lang?, provider, durationMs }。 */
  async voiceTranscribe(wavBase64: string, lang: string): Promise<Record<string, Object>> {
    const format: Record<string, Object> = { 'rate': 16000, 'bits': 16, 'channels': 1 };
    const body: Record<string, Object> = { 'audio': wavBase64, 'format': format, 'lang': lang };
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/voice/transcribe',
      { body: body, publicQuery: [['lang', lang]] });
  }

  /** 旁问（POST /session/side-question）。插件目前如实回 side-question-unsupported，调用方翻成人话。 */
  async sideQuestion(sessionId: string, question: string): Promise<Record<string, Object>> {
    const block: Record<string, Object> = { 'type': 'text', 'text': question };
    const body: Record<string, Object> = { 'sessionId': sessionId, 'question': question, 'content': [block] as Object[] };
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/side-question', { body: body });
  }

  /** 团队模式开关（只有根会话能改；宿主没装团队插件回 host-unavailable）。 */
  async setTeamMode(sessionId: string, enabled: boolean): Promise<void> {
    const body: Record<string, Object> = { 'sessionId': sessionId, 'enabled': enabled };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/session/team-mode', { body: body });
  }

  /** 会话投影（GET /session/stats）：团队模式当前值在 projections.agentTeam.enabled。 */
  async getSessionStats(sessionId: string): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/session/stats',
      { publicQuery: [['sessionId', sessionId]] });
  }

  /** 把会话移到另一个工作区（宿主 workspace.insertSessionBefore）。 */
  async moveSession(workspaceId: string, sessionId: string): Promise<void> {
    const body: Record<string, Object> = { 'workspaceId': workspaceId, 'sessionId': sessionId };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/workspace/move-session', { body: body });
  }

  /** 仓库概览（GET /git/overview）：远端、语言占比、提交 / 贡献者 / 近 12 周活动。 */
  async gitOverview(workspaceId: string, repo: string, fresh: boolean): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = this.gitQuery(workspaceId, repo);
    if (fresh) {
      q.push(['fresh', '1']);
    }
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/overview', { publicQuery: q });
  }

  /** 单条定时任务（GET /schedule/view）：{ record, serverNow }。 */
  async scheduleView(id: string, sessionId: string): Promise<ScheduleRecord | null> {
    const q: Array<[string, string]> = [['id', id]];
    if (sessionId) {
      q.push(['sessionId', sessionId]);
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/schedule/view', { publicQuery: q });
    const r: Object | undefined = json['record'];
    return r !== undefined && r !== null && typeof r === 'object' ? r as ScheduleRecord : null;
  }

  /** 定时任务运行记录（GET /schedule/history）。 */
  async scheduleHistory(id: string, sessionId: string, before: string, limit: number): Promise<Record<string, Object>> {
    const q: Array<[string, string]> = [['id', id], ['limit', String(limit)]];
    if (sessionId) {
      q.push(['sessionId', sessionId]);
    }
    if (before) {
      q.push(['before', before]);
    }
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/schedule/history', { publicQuery: q });
  }

  /** 全部会话的状态快照（GET /monitor）：待处理的那几条带 pendingCard（审批 / 提问帧原样）。 */
  async getMonitor(): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/monitor');
  }

  /** Forge 面板能力（只读）。 */
  async forgeCapabilities(): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/forge/capabilities');
  }

  /** 这条会话的官方工作树状态（只读）。宿主没挂 Forge 面板时回 host-unavailable。 */
  async worktreeState(sessionId: string): Promise<Record<string, Object>> {
    return await this.request<Record<string, Object>>('GET', API_PREFIX + '/git/worktree/state',
      { publicQuery: [['sessionId', sessionId]] });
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
    const query: Array<[string, string]> = [['sessionId', sessionId]];
    if (lastSeq > 0) {
      query.push(['lastSeq', String(lastSeq)]);
    }
    return await this.openStream(API_PREFIX + '/session/stream', query, handlers);
  }

  /**
   * 设备级事件流（GET /events/stream）：只是「有东西变了」的信号（device/list-changed、
   * device/session-activity、device/heartbeat），会话列表据此即时重拉，不必死等轮询。
   * 帧封装与会话流同一口径（逐帧信封，AAD 绑这条流请求的 ts/nonce 与帧序号）。
   */
  async openEventsStream(handlers: SseHandlers): Promise<SseConnection> {
    return await this.openStream(API_PREFIX + '/events/stream', [], handlers);
  }

  private async openStream(path: string, query: Array<[string, string]>,
    handlers: SseHandlers): Promise<SseConnection> {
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
            handlers.onError(T('failed_to_open_stream_frame') + (e as Error).message);
          }
        } else {
          handlers.onPayload(frame);
        }
      }
    };

    // TODO(DevEco 实测): requestInStream 的事件名与回调签名按 SDK 文档核对
    // （'dataReceive' 回调 ArrayBuffer、'dataEnd' 收尾）。若该 API 在目标版本上
    // 形状不同，聊天页会自动回落到 /session/messages 轮询（见 ChatPage），不至于断档。
    // 帧按到达顺序串行处理：解封是异步的，并发处理可能让后到的帧先交给页面。
    let queue: Promise<void> = Promise.resolve();
    req.on('dataReceive', (data: ArrayBuffer) => {
      buffer += decoder.decode(new Uint8Array(data));
      buffer = buffer.split('\r').join('');
      let at: number = buffer.indexOf('\n\n');
      while (at >= 0) {
        const record: string = buffer.substring(0, at);
        buffer = buffer.substring(at + 2);
        queue = queue.then(() => handleRecord(record)).catch(() => {
        });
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
        handlers.onError(TF('stream_connection_refused_http', status));
      }
    }).catch((e: Error) => {
      handlers.onError(T('stream_connection_failed') + e.message);
    });
    return conn;
  }

  /* ── 网页版 / 浏览器（/host-web）与工作区文件管理（/file/*、/upload/*） ── */

  /**
   * 宿主网页版入口（GET /host-web，guarded，只有已配对设备拿得到）。
   * 回 { available:true, port, token } 或 { available:false, reason }——取不到不是错误，
   * 调用方应提示「请在电脑上打开网页版」。token 是凭据：不落日志、不持久化、用完即弃。
   */
  async getHostWeb(): Promise<HostWebInfo> {
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'GET', API_PREFIX + '/host-web');
    const info: HostWebInfo = {
      available: json['available'] === true,
      port: typeof json['port'] === 'number' ? json['port'] as number : 0,
      token: strOf(json['token']),
      reason: strOf(json['reason'])
    };
    return info;
  }

  /**
   * 把 host-web 的 port+token 拼成手机能打开的网页版地址。
   * 宿主 web 只绑环回端口：局域网/直连候选把端口换成网页版端口即可直达；
   * 中转候选没有可换的端口，只能用中转源站拼（中转是否转发网页版未实测，
   * 打不开时页面会如实报错并给系统浏览器/电脑打开的退路）。
   * 返回空串表示拼不出（无候选或 token/port 缺失）。
   */
  hostWebUrl(info: HostWebInfo): string {
    if (!info.available || !info.token || info.port <= 0 || this.session.candidates.length === 0) {
      return '';
    }
    const cand: ConnectCandidate = this.session.candidates[this.session.activeCandidate];
    const base: string = cand.url.replace(/\/+$/, '');
    const sep: number = base.indexOf('://');
    if (sep <= 0) {
      return '';
    }
    const scheme: string = base.substring(0, sep);
    if (scheme !== 'http' && scheme !== 'https') {
      return '';
    }
    const rest: string = base.substring(sep + 3);
    const hostPort: string = rest.split('/')[0];
    const host: string = hostPort.split(':')[0];
    if (!host) {
      return '';
    }
    const origin: string = cand.kind === 'relay' ? `${scheme}://${host}` : `${scheme}://${host}:${info.port}`;
    return `${origin}/?token=${encodeURIComponent(info.token)}`;
  }

  /**
   * WebSocket 升级路由（契约 /api/mobile/v1/preview 等）的连接目标：与普通请求同一套签名头，
   * 查询参数（port/host/scheme/mode）留在 URL 上并参与签名；帧是裸字节，不另做信封。
   * 用当前候选（中转 / 局域网都一样走），没有候选时抛 network。
   */
  async wsTarget(path: string, query: Array<[string, string]>): Promise<WsTarget> {
    const total: number = this.session.candidates.length;
    if (total === 0) {
      throw new ApiError(0, 'network', T('no_usable_connection_address'));
    }
    const idx: number = this.session.activeCandidate >= 0 && this.session.activeCandidate < total ?
      this.session.activeCandidate : 0;
    const cand: ConnectCandidate = this.session.candidates[idx];
    const parts: EnvelopeParts = await this.buildRequest('GET', path, { publicQuery: query }, cand.url);
    let url: string = parts.url;
    if (url.startsWith('https://')) {
      url = 'wss://' + url.substring(8);
    } else if (url.startsWith('http://')) {
      url = 'ws://' + url.substring(7);
    }
    const target: WsTarget = { url: url, header: parts.header, route: `${cand.kind} ${cand.url}` };
    return target;
  }

  /**
   * 第三方插件服务的加密转发（POST /extension/data，移动端插件现成接口）。
   * 回 { ok:true, status, headers, body:<上游正文字符串> }；上游的 4xx/5xx 原样放在 status 里，
   * 转发本身失败（service-unknown / path-not-allowed / permission-denied …）是 HTTP 错误，抛 ApiError。
   * body 为 null 时不带正文（GET / DELETE）。
   */
  async extensionData(service: string, method: string, path: string, body: string | null,
    contentType: string | null): Promise<Record<string, Object>> {
    const req: Record<string, Object> = { 'service': service, 'method': method, 'path': path };
    if (body !== null) {
      req['body'] = body;
    }
    if (contentType !== null) {
      req['contentType'] = contentType;
    }
    return await this.request<Record<string, Object>>('POST', API_PREFIX + '/extension/data', { body: req });
  }

  /** 新建文本文件（POST /file/create）。path 绝对、只在允许区；已存在默认 409，overwrite 才覆盖。 */
  async createFile(path: string, content: string, overwrite: boolean): Promise<string> {
    const body: Record<string, Object> = { 'path': path, 'content': content };
    if (overwrite) {
      body['overwrite'] = true;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/file/create', { body: body });
    return strOf(json['path']) || path;
  }

  /** 删除文件（POST /file/delete）。宿主只删文件：目录/符号链接一律拒绝并回明文原因。 */
  async deleteFile(path: string): Promise<void> {
    const body: Record<string, Object> = { 'path': path };
    await this.request<Record<string, Object>>('POST', API_PREFIX + '/file/delete', { body: body });
  }

  /** 同目录重命名文件（POST /file/rename，name 是单个文件名）。目录不改名，目标已存在默认 409。 */
  async renameFile(path: string, name: string, overwrite: boolean): Promise<string> {
    const body: Record<string, Object> = { 'path': path, 'name': name };
    if (overwrite) {
      body['overwrite'] = true;
    }
    const json: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/file/rename', { body: body });
    return strOf(json['path']);
  }

  /**
   * 上传任意文件到宿主指定目录（/upload/begin|chunk|finish，v2 base64 分片）。
   * destPath 必须是允许区内已存在的目录；重名时宿主自动加后缀，不覆盖。
   * onProgress(sent, total) 每片后回调；失败时尽力 abort 清暂存，再把原错误抛出。
   */
  async uploadFileToDir(name: string, bytes: Uint8Array, destPath: string,
    onProgress: (sent: number, total: number) => void): Promise<UploadResult> {
    const beginBody: Record<string, Object> = { 'name': name, 'size': bytes.length, 'destPath': destPath };
    const begin: Record<string, Object> = await this.request<Record<string, Object>>(
      'POST', API_PREFIX + '/upload/begin', { body: beginBody });
    const uploadId: string = strOf(begin['uploadId']);
    if (!uploadId) {
      throw new ApiError(0, 'bad-response', T('upload_start_returned_no_uploadid'));
    }
    const chunkSize: number = typeof begin['chunkSize'] === 'number' && (begin['chunkSize'] as number) > 0 ?
      Math.min(begin['chunkSize'] as number, 256 * 1024) : 256 * 1024;
    try {
      let index: number = 0;
      let sent: number = 0;
      while (sent < bytes.length) {
        const end: number = Math.min(sent + chunkSize, bytes.length);
        const chunkBody: Record<string, Object> = {
          'uploadId': uploadId,
          'index': index,
          'data': b64Encode(bytes.subarray(sent, end))
        };
        await this.request<Record<string, Object>>('POST', API_PREFIX + '/upload/chunk', { body: chunkBody });
        sent = end;
        index += 1;
        onProgress(sent, bytes.length);
      }
      const finishBody: Record<string, Object> = { 'uploadId': uploadId };
      const fin: Record<string, Object> = await this.request<Record<string, Object>>(
        'POST', API_PREFIX + '/upload/finish', { body: finishBody });
      const result: UploadResult = {
        path: strOf(fin['path']),
        name: strOf(fin['name']) || name,
        bytes: typeof fin['bytes'] === 'number' ? fin['bytes'] as number : bytes.length
      };
      return result;
    } catch (e) {
      try {
        const abortBody: Record<string, Object> = { 'uploadId': uploadId };
        await this.request<Record<string, Object>>('POST', API_PREFIX + '/upload/abort', { body: abortBody });
      } catch (ignored) {
        // abort 失败不掩盖原错误，暂存残片宿主会按龄清理。
      }
      if (e instanceof ApiError) {
        throw e;
      }
      throw new Error(T('upload_failed'));
    }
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

/** 响应头取值（大小写不敏感；值可能是字符串或数组）。 */
function headerValue(headers: Record<string, Object>, name: string): string {
  const want: string = name.toLowerCase();
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === want) {
      const v: Object = headers[key];
      if (typeof v === 'string') {
        return v as string;
      }
      if (Array.isArray(v) && (v as Object[]).length > 0) {
        return String((v as Object[])[0]);
      }
      return String(v);
    }
  }
  return '';
}

function changesOf(v: Object | undefined): GitFileChange[] {
  return Array.isArray(v) ? v as GitFileChange[] : [];
}

function toGitStatus(json: Record<string, Object>): GitStatus {
  const st: GitStatus = {
    staged: changesOf(json['staged']),
    unstaged: changesOf(json['unstaged']),
    untracked: changesOf(json['untracked']),
    conflicted: changesOf(json['conflicted'])
  };
  return st;
}

function strOf(v: Object | undefined): string {
  return typeof v === 'string' ? v as string : '';
}

/** 快照对象解析（字段缺失给空值，不让页面崩）。 */
function snapshotOf(v: Object | undefined): SnapshotItem {
  const o: Record<string, Object> =
    v !== undefined && v !== null && typeof v === 'object' ? v as Record<string, Object> : {};
  const s: SnapshotItem = {
    id: strOf(o['id']),
    createdAt: strOf(o['createdAt']),
    label: strOf(o['label']),
    auto: o['auto'] === true,
    fileCount: typeof o['fileCount'] === 'number' ? o['fileCount'] as number : 0
  };
  return s;
}

function snapshotsOf(v: Object | undefined): SnapshotItem[] {
  const out: SnapshotItem[] = [];
  if (Array.isArray(v)) {
    for (const it of v as Object[]) {
      if (it !== null && typeof it === 'object') {
        out.push(snapshotOf(it));
      }
    }
  }
  return out;
}

/** 快照配置解析（缺失回宿主默认值：自动开、留 20）。 */
function snapshotConfigOf(v: Object | undefined): SnapshotConfig {
  const o: Record<string, Object> =
    v !== undefined && v !== null && typeof v === 'object' ? v as Record<string, Object> : {};
  const c: SnapshotConfig = {
    autoSnapshot: typeof o['autoSnapshot'] === 'boolean' ? o['autoSnapshot'] as boolean : true,
    retention: typeof o['retention'] === 'number' ? o['retention'] as number : 20
  };
  return c;
}

/**
 * 方法名 → http 枚举。业务端点只用 GET / POST；接口控制台的自定义请求可带
 * PUT / DELETE / HEAD / OPTIONS，原样发出（签名与 AAD 都按传入的方法名算），
 * 宿主认不认由它回错误码，不在这里把写操作悄悄降成 GET。
 */
function httpMethodOf(method: string): http.RequestMethod {
  if (method === 'POST') {
    return http.RequestMethod.POST;
  }
  if (method === 'PUT') {
    return http.RequestMethod.PUT;
  }
  if (method === 'DELETE') {
    return http.RequestMethod.DELETE;
  }
  if (method === 'HEAD') {
    return http.RequestMethod.HEAD;
  }
  if (method === 'OPTIONS') {
    return http.RequestMethod.OPTIONS;
  }
  return http.RequestMethod.GET;
}

function numOf(v: Object | undefined): number | undefined {
  return typeof v === 'number' ? v as number : undefined;
}

function parseLastApply(v: Object | undefined): PluginLastApply | null {
  if (v === undefined || v === null || typeof v !== 'object') {
    return null;
  }
  const r: Record<string, Object> = v as Record<string, Object>;
  const out: PluginLastApply = {};
  if (typeof r['ok'] === 'boolean') {
    out.ok = r['ok'] as boolean;
  } else if (typeof r['success'] === 'boolean') {
    out.ok = r['success'] as boolean;
  }
  const version: string = strOf(r['version']) || strOf(r['toVersion']) || strOf(r['installedVersion']);
  if (version) {
    out.version = version;
  }
  const fromVersion: string = strOf(r['fromVersion']) || strOf(r['previousVersion']);
  if (fromVersion) {
    out.fromVersion = fromVersion;
  }
  const at: number | undefined = numOf(r['at']) !== undefined ? numOf(r['at']) :
    (numOf(r['appliedAt']) !== undefined ? numOf(r['appliedAt']) : numOf(r['time']));
  if (at !== undefined) {
    out.at = at;
  }
  if (strOf(r['message'])) {
    out.message = strOf(r['message']);
  }
  const err: Object | undefined = r['error'];
  if (typeof err === 'string' && err !== '') {
    out.error = err as string;
  } else if (err !== undefined && err !== null && typeof err === 'object') {
    const er: Record<string, Object> = err as Record<string, Object>;
    const text: string = strOf(er['message']) || strOf(er['code']);
    if (text) {
      out.error = text;
    }
  }
  return out;
}

function parsePluginSelf(v: Object | undefined): PluginSelfInfo {
  const r: Record<string, Object> = v !== undefined && v !== null && typeof v === 'object' ?
    v as Record<string, Object> : {};
  const info: PluginSelfInfo = {
    supported: r['supported'] === true,
    runningVersion: strOf(r['runningVersion']),
    installedVersion: strOf(r['installedVersion']),
    autoUpdate: r['autoUpdate'] === true
  };
  if (strOf(r['source'])) {
    info.source = strOf(r['source']);
  }
  const appliedAt: number | undefined = numOf(r['appliedAt']);
  if (appliedAt !== undefined) {
    info.appliedAt = appliedAt;
  }
  info.lastApply = parseLastApply(r['lastApply']);
  if (r['shellChanged'] === true) {
    info.shellChanged = true;
  }
  const interval: number | undefined = numOf(r['autoIntervalMs']);
  if (interval !== undefined && interval > 0) {
    info.autoIntervalMs = interval;
  }
  if (r['firstInstallPendingRestart'] === true) {
    info.firstInstallPendingRestart = true;
  }
  return info;
}

function parsePluginUpdateStatus(v: Object | undefined): PluginUpdateStatus | null {
  if (v === undefined || v === null || typeof v !== 'object') {
    return null;
  }
  const r: Record<string, Object> = v as Record<string, Object>;
  const st: PluginUpdateStatus = {};
  if (strOf(r['state'])) {
    st.state = strOf(r['state']);
  }
  if (strOf(r['phase'])) {
    st.phase = strOf(r['phase']);
  }
  if (typeof r['applying'] === 'boolean') {
    st.applying = r['applying'] as boolean;
  }
  if (typeof r['pending'] === 'boolean') {
    st.pending = r['pending'] as boolean;
  }
  if (typeof r['updateAvailable'] === 'boolean') {
    st.updateAvailable = r['updateAvailable'] as boolean;
  }
  if (strOf(r['latestVersion'])) {
    st.latestVersion = strOf(r['latestVersion']);
  }
  if (strOf(r['installedVersion'])) {
    st.installedVersion = strOf(r['installedVersion']);
  }
  const checkedAt: number | undefined = numOf(r['checkedAt']);
  if (checkedAt !== undefined) {
    st.checkedAt = checkedAt;
  }
  if (strOf(r['message'])) {
    st.message = strOf(r['message']);
  }
  const err: Object | undefined = r['error'];
  if (typeof err === 'string' && err !== '') {
    st.error = err as string;
  } else if (err !== undefined && err !== null && typeof err === 'object') {
    const er: Record<string, Object> = err as Record<string, Object>;
    const text: string = strOf(er['message']) || strOf(er['code']);
    if (text) {
      st.error = text;
    }
  }
  st.lastApply = parseLastApply(r['lastApply']);
  return st;
}

function parseChannelModel(v: Object | undefined): ChannelModel | null {
  if (v === undefined || v === null || typeof v !== 'object') {
    return null;
  }
  const r: Record<string, Object> = v as Record<string, Object>;
  const id: string = strOf(r['id']);
  if (!id) {
    return null;
  }
  const model: ChannelModel = { id: id, name: strOf(r['name']) || id };
  if (typeof r['contextWindow'] === 'number' && (r['contextWindow'] as number) > 0) {
    model.contextWindow = Math.trunc(r['contextWindow'] as number);
  }
  if (typeof r['maxTokens'] === 'number' && (r['maxTokens'] as number) > 0) {
    model.maxTokens = Math.trunc(r['maxTokens'] as number);
  }
  if (r['vision'] === true) {
    model.vision = true;
  }
  return model;
}

function parseChannel(v: Object | undefined): Channel | null {
  if (v === undefined || v === null || typeof v !== 'object') {
    return null;
  }
  const r: Record<string, Object> = v as Record<string, Object>;
  const id: string = strOf(r['id']);
  if (!id) {
    return null;
  }
  const models: ChannelModel[] = [];
  if (Array.isArray(r['models'])) {
    for (const m of r['models'] as Object[]) {
      const model: ChannelModel | null = parseChannelModel(m);
      if (model !== null) {
        models.push(model);
      }
    }
  }
  const ch: Channel = {
    id: id,
    source: strOf(r['source']) || 'external',
    name: strOf(r['name']) || id,
    models: models
  };
  if (typeof r['active'] === 'boolean') {
    ch.active = r['active'] as boolean;
  }
  if (typeof r['protocol'] === 'string' && r['protocol'] !== '') {
    ch.protocol = r['protocol'] as string;
  }
  if (typeof r['baseUrl'] === 'string' && r['baseUrl'] !== '') {
    ch.baseUrl = r['baseUrl'] as string;
  }
  if (r['importable'] === true) {
    ch.importable = true;
  }
  if (typeof r['keySet'] === 'boolean') {
    ch.keySet = r['keySet'] as boolean;
  }
  return ch;
}
