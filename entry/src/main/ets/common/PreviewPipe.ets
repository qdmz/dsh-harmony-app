/**
 * 预览字节管道（契约 /api/mobile/v1/preview）：一条 WebSocket = 宿主上一条到 localhost:<port> 的 TCP 连接，
 * 帧里是原始字节，宿主不解析内容（lib/relay/preview.js）。签名头与普通请求同一套（ApiClient.wsTarget）。
 *
 * 1.0.6 起用于访问宿主上只绑 127.0.0.1 的服务器侧组件（扩展包 hub 8932、终端 8933、服务器浏览器 6080）：
 *  - pipeHttp：一次性 HTTP/1.1 请求（Connection: close），扩展包管理接口、服务器浏览器状态都走它；
 *  - LocalPipeProxy：在手机 127.0.0.1 上开一个监听口，ArkWeb 每建一条 TCP 连接就对应开一条管道，
 *    两头原样对拷（终端的 xterm.js 与服务器浏览器的 noVNC 都要 WebSocket，所以必须是字节级转发）。
 * 目标端口没有服务时宿主会借管道写一张 502 页面（「电脑上这个端口没有服务」），调用方据此判断「未安装」。
 *
 * 1.1.0 根因修复（真机 1.0.9 各扩展包页满屏 preview-eof）：鸿蒙 @ohos.net.webSocket 的事件
 * （open / message / close / error）由 netstack 各自 uv_queue_work 投递到 JS 线程，**互相之间不保证顺序**
 * （communication_netstack EventManager::EmitByUvWithoutCheckShared → CreateUvQueueWork）。宿主在端口
 * 没服务时「发 502 页 → 立刻关 WS」，响应也常是「发完即关」（Connection: close），于是 close 经常比最后一条
 * message 先到：旧实现一见 close 就定案，丢掉随后到达的字节——表现为「宿主没有回完整的 HTTP 响应就关闭了管道」，
 * 甚至 close 先于 open 到达而被当成「管道没有建立就被关闭」；回环代理同理把浏览器的 TCP 先关了 → 白屏。
 * 现在 close / error 只记下来，静置 SETTLE_MS（期间再有 message 就顺延）后才定案；收到任何 message 即视为已打开。
 *
 * 失败码（对齐安卓 PreviewProxy.probe）：
 *  - preview-http-<码>：握手被宿主 / 中转以 HTTP 码拒绝（err.data 是 netstack 拿到的响应码）；
 *  - preview-eof：握手没拿到任何 HTTP 响应就断了（中转不放行 WebSocket 升级的典型表现）；
 *  - preview-network：连接都发不出去；preview-timeout：握手 / 响应超时；
 *  - preview-empty：管道建立了但一个字节都没回就关了；preview-incomplete：回了半截。
 * 其中 preview-empty 例外（1.1.1）：目标是宿主本机端口时，零字节关闭多半是「端口没服务」而失败页被中转吞了，
 * 调用方应先用 diagnoseSilentClose 做对照，再决定显示「可能未安装或未运行」还是线路故障。
 */
import webSocket from '@ohos.net.webSocket';
import socket from '@ohos.net.socket';
import { BusinessError } from '@ohos.base';
import { API_PREFIX, ApiClient, WsTarget } from './ApiClient';
import { ApiError } from './Models';
import { utf8Decode, utf8Encode } from './Bytes';
import { T, TF } from './I18n';

export const PREVIEW_PATH: string = API_PREFIX + '/preview';

/** 管道上一次 HTTP 往返的结果。body 按 UTF-8 解码（管理接口都是 JSON / 文本）。 */
export interface PipeResponse {
  status: number;
  headers: Record<string, string>;
  body: string;
}

function previewQuery(port: number, webapp: boolean): Array<[string, string]> {
  const q: Array<[string, string]> = [['port', String(port)], ['host', 'localhost'], ['scheme', 'http']];
  if (webapp) {
    q.push(['mode', 'webapp']);
  }
  return q;
}

function toArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const copy: Uint8Array = new Uint8Array(bytes.length);
  copy.set(bytes);
  return copy.buffer as ArrayBuffer;
}

function concatAll(chunks: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (const c of chunks) {
    total += c.length;
  }
  const out: Uint8Array = new Uint8Array(total);
  let at: number = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.length;
  }
  return out;
}

/** 在字节里找 \r\n\r\n，返回头部结束位置（不含分隔符），没有返回 -1。 */
function headerEnd(buf: Uint8Array): number {
  for (let i = 0; i + 3 < buf.length; i++) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

interface ParsedHead {
  status: number;
  headers: Record<string, string>;
  bodyStart: number;
}

function parseHead(buf: Uint8Array): ParsedHead | null {
  const end: number = headerEnd(buf);
  if (end < 0) {
    return null;
  }
  const text: string = utf8Decode(buf.subarray(0, end));
  const lines: string[] = text.split('\r\n');
  const first: string[] = lines[0].split(' ');
  const status: number = first.length > 1 ? Number(first[1]) : 0;
  const headers: Record<string, string> = {};
  for (let i = 1; i < lines.length; i++) {
    const at: number = lines[i].indexOf(':');
    if (at > 0) {
      headers[lines[i].substring(0, at).trim().toLowerCase()] = lines[i].substring(at + 1).trim();
    }
  }
  const head: ParsedHead = { status: isNaN(status) ? 0 : status, headers: headers, bodyStart: end + 4 };
  return head;
}

/** 解 chunked 正文；数据不完整时返回 null。 */
export function dechunk(buf: Uint8Array): Uint8Array | null {
  const parts: Uint8Array[] = [];
  let at: number = 0;
  while (at < buf.length) {
    let lineEnd: number = -1;
    for (let i = at; i + 1 < buf.length; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10) {
        lineEnd = i;
        break;
      }
    }
    if (lineEnd < 0) {
      return null;
    }
    const sizeText: string = utf8Decode(buf.subarray(at, lineEnd)).split(';')[0].trim();
    const size: number = parseInt(sizeText, 16);
    if (isNaN(size)) {
      return null;
    }
    if (size === 0) {
      return concatAll(parts);
    }
    const start: number = lineEnd + 2;
    if (start + size + 2 > buf.length) {
      return null;
    }
    parts.push(buf.subarray(start, start + size));
    at = start + size + 2;
  }
  return null;
}

/** 判断已收到的字节是否已是一个完整响应；完整则返回解析结果。 */
export function tryComplete(buf: Uint8Array, closed: boolean): PipeResponse | null {
  const head: ParsedHead | null = parseHead(buf);
  if (!head) {
    return null;
  }
  const rest: Uint8Array = buf.subarray(head.bodyStart);
  let body: Uint8Array | null = null;
  const te: string = head.headers['transfer-encoding'] ? head.headers['transfer-encoding'] : '';
  const cl: string = head.headers['content-length'] ? head.headers['content-length'] : '';
  if (te.toLowerCase().indexOf('chunked') >= 0) {
    body = dechunk(rest);
    if (body === null && closed) {
      body = rest;
    }
  } else if (cl !== '') {
    const n: number = Number(cl);
    if (!isNaN(n) && rest.length >= n) {
      body = rest.subarray(0, n);
    } else if (closed) {
      body = rest;
    }
  } else if (closed || head.status === 204 || head.status === 304) {
    body = rest;
  }
  if (body === null) {
    return null;
  }
  const r: PipeResponse = { status: head.status, headers: head.headers, body: utf8Decode(body) };
  return r;
}

/** close / error 之后再等多久才定案（期间到达的 message 仍然收下）。 */
export const SETTLE_MS: number = 700;
/** 管道握手超时（对齐安卓 PreviewProxy.HANDSHAKE_TIMEOUT_SEC）。 */
export const HANDSHAKE_MS: number = 15000;

function describeWsError(err: BusinessError | null | undefined): string {
  if (!err) {
    return '';
  }
  const code: string = err.code !== undefined ? String(err.code) : '';
  return (err.message ? err.message : '') + (code ? `（${code}）` : '');
}

/** netstack 的 error 事件把握手拿到的 HTTP 响应码放在 err.data（字符串）；没有返回 0。 */
export function wsErrorHttpStatus(err: BusinessError | null | undefined): number {
  if (!err) {
    return 0;
  }
  const raw: Object | undefined = (err as Object as Record<string, Object>)['data'];
  const n: number = typeof raw === 'number' ? raw as number : (typeof raw === 'string' ? Number(raw as string) : 0);
  return !isNaN(n) && n >= 100 && n <= 599 ? n : 0;
}

/** 宿主 502 失败页（目标端口没有服务）。 */
export function isPortDownPage(r: PipeResponse): boolean {
  return r.status === 502 && r.body.toLowerCase().indexOf('<html') >= 0 && r.headers['x-dsh-preview-error'] === undefined;
}

/** 管道 / 中转故障（不是「端口没服务」）。 */
export function isPipeFault(code: string): boolean {
  return code.startsWith('preview-');
}

/** 握手没成时给人看的原因（按 HTTP 码分类，文字对齐安卓 PreviewProxy.errorResponse）。 */
export function handshakeHint(status: number, code: string): string {
  if (status === 401) {
    return T('pp_hint_401');
  }
  if (status === 403) {
    return T('pp_hint_403');
  }
  if (status === 404 || status === 400 || status === 426) {
    return T('pp_hint_404');
  }
  if (status === 503) {
    return T('pp_hint_503');
  }
  if (status >= 500) {
    return T('pp_hint_5xx');
  }
  if (code === 'preview-timeout' || code === 'preview-eof' || code === 'preview-network') {
    return T('pp_hint_ws_upgrade');
  }
  return '';
}

/** 握手失败 → ApiError（code 见文件头）。networkFail：connect() 本身就失败（请求都没发出去）。 */
function handshakeError(route: string, status: number, networkFail: boolean, detail: string): ApiError {
  if (status > 0) {
    return new ApiError(status, `preview-http-${status}`, TF('pp_handshake_http', route, status) + ' ' +
      handshakeHint(status, ''));
  }
  const code: string = networkFail ? 'preview-network' : 'preview-eof';
  return new ApiError(0, code, TF('pp_handshake_no_response', route) + (detail ? '：' + detail : ''));
}

/**
 * 一条短管道的事件状态机：把乱序到达的 open / message / close / error 整理成确定的结局。
 * 纯逻辑，不碰 netstack，便于在 Node 里按任意顺序喂事件做单测。
 */
export class PipeEvents {
  opened: boolean = false;
  ended: boolean = false;
  errored: boolean = false;
  errStatus: number = 0;
  errDetail: string = '';
  /** connect() 的 Promise 被拒（请求没发出去）。 */
  connectFailed: boolean = false;
  chunks: Uint8Array[] = [];
  bytes: number = 0;

  onOpen(): void {
    this.opened = true;
  }

  onMessage(data: string | ArrayBuffer | null | undefined): void {
    // 收到数据就说明握手早已成功（open 事件可能还在路上）
    this.opened = true;
    if (typeof data === 'string') {
      const b: Uint8Array = utf8Encode(data as string);
      this.chunks.push(b);
      this.bytes += b.length;
    } else if (data) {
      // netstack 每次给新 ArrayBuffer；仍拷一份，防宿主环境复用底层内存
      const b: Uint8Array = new Uint8Array((data as ArrayBuffer).slice(0));
      this.chunks.push(b);
      this.bytes += b.length;
    }
  }

  onClose(): void {
    this.ended = true;
  }

  onError(err: BusinessError | null | undefined): void {
    this.ended = true;
    this.errored = true;
    const s: number = wsErrorHttpStatus(err);
    if (s > 0) {
      this.errStatus = s;
    }
    const d: string = describeWsError(err);
    if (d) {
      this.errDetail = d;
    }
  }

  onConnectFailed(err: BusinessError | null | undefined): void {
    this.connectFailed = true;
    this.onError(err);
  }

  data(): Uint8Array {
    return concatAll(this.chunks);
  }
}

/** 已结束（close/error 且静置完）的短管道 → 结果或错误。 */
export function settlePipe(ev: PipeEvents, port: number, route: string): PipeResponse | ApiError {
  const r: PipeResponse | null = tryComplete(ev.data(), true);
  if (r !== null && ev.bytes > 0) {
    const cl: string = r.headers['content-length'] !== undefined ? r.headers['content-length'] : '';
    if (cl === '' || utf8Encode(r.body).length >= Number(cl)) {
      return r;
    }
  }
  if (!ev.opened) {
    return handshakeError(route, ev.errStatus, ev.connectFailed, ev.errDetail);
  }
  if (ev.bytes === 0) {
    return new ApiError(0, 'preview-empty', TF('pp_empty', port, route));
  }
  return new ApiError(0, 'preview-incomplete', TF('host_localhost_closed_the_pipe', port) + TF('pp_bytes_suffix', ev.bytes));
}

/**
 * 经管道发一条 HTTP/1.1 请求到宿主 localhost:<port>。
 * headers 不用带 Host / Connection / Content-Length（这里补）。body 为 null 时不带正文。
 */
export async function pipeHttp(client: ApiClient, port: number, method: string, path: string,
  headers: Record<string, string>, body: string | null, timeoutMs: number): Promise<PipeResponse> {
  const target: WsTarget = await client.wsTarget(PREVIEW_PATH, previewQuery(port, false));
  const bodyBytes: Uint8Array = body !== null ? utf8Encode(body) : new Uint8Array(0);
  let head: string = `${method} ${path} HTTP/1.1\r\nHost: localhost:${port}\r\nConnection: close\r\n` +
    'Accept: application/json\r\nUser-Agent: DSH-Harmony\r\n';
  for (const k of Object.keys(headers)) {
    head += `${k}: ${headers[k]}\r\n`;
  }
  if (body !== null) {
    head += `Content-Length: ${bodyBytes.length}\r\n`;
  }
  head += '\r\n';
  const headBytes: Uint8Array = utf8Encode(head);
  const req: Uint8Array = new Uint8Array(headBytes.length + bodyBytes.length);
  req.set(headBytes, 0);
  req.set(bodyBytes, headBytes.length);

  return new Promise<PipeResponse>((resolve, reject) => {
    const ws: webSocket.WebSocket = webSocket.createWebSocket();
    const ev: PipeEvents = new PipeEvents();
    let sent: boolean = false;
    let done: boolean = false;
    let timer: number = -1;
    let settleTimer: number = -1;
    let handshakeTimer: number = -1;
    const cleanup = (): void => {
      done = true;
      clearTimeout(timer);
      clearTimeout(settleTimer);
      clearTimeout(handshakeTimer);
      try {
        ws.close().catch(() => {
          // 已断
        });
      } catch (e) {
        // 已断
      }
    };
    const fail = (err: ApiError): void => {
      if (done) {
        return;
      }
      cleanup();
      reject(err);
    };
    const settle = (): void => {
      if (done) {
        return;
      }
      const out: PipeResponse | ApiError = settlePipe(ev, port, target.route);
      cleanup();
      if (out instanceof ApiError) {
        reject(out);
      } else {
        resolve(out as PipeResponse);
      }
    };
    const scheduleSettle = (): void => {
      clearTimeout(settleTimer);
      settleTimer = setTimeout(settle, SETTLE_MS);
    };
    const sendRequest = (): void => {
      if (sent || done) {
        return;
      }
      sent = true;
      clearTimeout(handshakeTimer);
      ws.send(toArrayBuffer(req)).catch((e: BusinessError) => {
        // 宿主可能已经回完失败页并关了管道（close 事件还在路上）：不在这里定案，交给静置后统一判断
        if (!ev.errDetail) {
          ev.errDetail = T('pipe_send_failed') + describeWsError(e);
        }
        scheduleSettle();
      });
    };
    const checkComplete = (): void => {
      if (done) {
        return;
      }
      const r: PipeResponse | null = tryComplete(ev.data(), false);
      if (r !== null) {
        cleanup();
        resolve(r);
      } else if (ev.ended) {
        scheduleSettle();
      }
    };
    timer = setTimeout(() => {
      fail(new ApiError(0, 'preview-timeout', ev.opened ?
        TF('host_localhost_didn_t_respond_within', port, Math.round(timeoutMs / 1000)) :
        TF('preview_pipe_handshake_timed_out', target.route)));
    }, timeoutMs);
    handshakeTimer = setTimeout(() => {
      if (!ev.opened && !ev.ended) {
        fail(new ApiError(0, 'preview-timeout', TF('preview_pipe_handshake_timed_out', target.route) + ' ' +
          T('pp_hint_ws_upgrade')));
      }
    }, Math.min(HANDSHAKE_MS, timeoutMs));
    ws.on('open', () => {
      ev.onOpen();
      sendRequest();
    });
    ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      ev.onMessage(data);
      // 宿主不等请求就回的只有失败页；正常情况下 open 先到。message 先到时也补发请求（幂等）。
      sendRequest();
      checkComplete();
    });
    ws.on('close', () => {
      ev.onClose();
      scheduleSettle();
    });
    ws.on('error', (err: BusinessError) => {
      ev.onError(err);
      scheduleSettle();
    });
    const opts: webSocket.WebSocketRequestOptions = { header: target.header };
    ws.connect(target.url, opts).catch((e: BusinessError) => {
      ev.onConnectFailed(e);
      scheduleSettle();
    });
  });
}

/** 幂等请求遇到管道抖动（空回 / 半截 / 握手 EOF）时再试一次。 */
export async function pipeHttpRetry(client: ApiClient, port: number, method: string, path: string,
  headers: Record<string, string>, body: string | null, timeoutMs: number): Promise<PipeResponse> {
  try {
    return await pipeHttp(client, port, method, path, headers, body, timeoutMs);
  } catch (e) {
    const code: string = e instanceof ApiError ? (e as ApiError).code : '';
    const idempotent: boolean = method === 'GET' || method === 'HEAD';
    if (idempotent && (code === 'preview-empty' || code === 'preview-incomplete' || code === 'preview-eof')) {
      return await pipeHttp(client, port, method, path, headers, body, timeoutMs);
    }
    throw e as Error;
  }
}

/**
 * 「零字节关闭」的判定（1.1.1，用户真机：凭据/连接器/终端/Agent/服务器浏览器各页同时 preview-empty）。
 *
 * 宿主插件在目标端口拒绝连接时，本应借管道发一张 502「电脑上这个端口没有服务」再关；但有的中转
 * （新的 Rust relay 等）会在 close 前丢掉这最后一帧，于是「端口没服务」在手机上就成了「管道建立、零字节就关」。
 * 所以目标是宿主本机端口时，零字节关闭应首先理解为「那个服务没装 / 没在运行」，而不是通道故障。
 *
 * 低成本区分：同一线路再开一条到宿主 localhost:1（几乎不可能有服务）的对照管道——
 *  - 对照收到宿主的 502 失败页 → 这条线路能把失败页送回来 → 目标端口上「有进程接了连接却没回数据」→ noanswer；
 *  - 对照同样零字节 / 半截 / 超时 → 线路会吞掉失败页，无法再区分 → absent（按「可能未安装或未运行」展示）；
 *  - 对照握手失败（无 101 / HTTP 码 / 网络）→ 线路此刻确实不通 → pipe。
 */
export type SilentVerdict = 'absent' | 'noanswer' | 'pipe';

/** 对照端口：宿主上几乎不可能有服务。 */
export const SILENT_CONTROL_PORT: number = 1;

/** 把对照管道的结果分类（纯函数，单测覆盖）。control 为 null 表示没做对照。 */
export function classifySilentClose(control: PipeResponse | ApiError | null): SilentVerdict {
  if (control === null) {
    return 'absent';
  }
  if (control instanceof ApiError) {
    const c: string = (control as ApiError).code;
    if (c === 'preview-eof' || c === 'preview-network' || c === 'preview-no-route' || c.startsWith('preview-http-')) {
      return 'pipe';
    }
    return 'absent';
  }
  return isPortDownPage(control as PipeResponse) ? 'noanswer' : 'absent';
}

/** 目标端口零字节关闭后做一次对照（8 秒），返回判定。 */
export async function diagnoseSilentClose(client: ApiClient): Promise<SilentVerdict> {
  let control: PipeResponse | ApiError | null = null;
  try {
    control = await pipeHttp(client, SILENT_CONTROL_PORT, 'GET', '/', {}, null, 8000);
  } catch (e) {
    control = e instanceof ApiError ? e as ApiError : null;
  }
  return classifySilentClose(control);
}

/**
 * 试握一条管道（不发数据），确认 /preview 升级能建立。成功返回 null，失败返回 ApiError（码见文件头）。
 * 对齐安卓 PreviewProxy.probe：内置浏览器 / 网页版 / 服务器浏览器在把地址交给 ArkWeb 之前先试握，
 * 失败给错误卡与修法，而不是白屏。
 */
export async function probePipe(client: ApiClient, port: number, webapp: boolean, timeoutMs: number): Promise<ApiError | null> {
  let target: WsTarget;
  try {
    target = await client.wsTarget(PREVIEW_PATH, previewQuery(port, webapp));
  } catch (e) {
    return e instanceof ApiError ? e as ApiError : new ApiError(0, 'preview-no-route', (e as Error).message);
  }
  return new Promise<ApiError | null>((resolve) => {
    const ws: webSocket.WebSocket = webSocket.createWebSocket();
    const ev: PipeEvents = new PipeEvents();
    let done: boolean = false;
    let settleTimer: number = -1;
    let timer: number = -1;
    const end = (out: ApiError | null): void => {
      if (done) {
        return;
      }
      done = true;
      clearTimeout(timer);
      clearTimeout(settleTimer);
      try {
        ws.close().catch(() => {
          // 已断
        });
      } catch (e) {
        // 已断
      }
      resolve(out);
    };
    timer = setTimeout(() => {
      end(ev.opened ? null : new ApiError(0, 'preview-timeout', TF('preview_pipe_handshake_timed_out', target.route) +
        ' ' + T('pp_hint_ws_upgrade')));
    }, timeoutMs);
    const settled = (): void => {
      clearTimeout(settleTimer);
      settleTimer = setTimeout(() => {
        end(ev.opened ? null : handshakeError(target.route, ev.errStatus, ev.connectFailed, ev.errDetail));
      }, SETTLE_MS);
    };
    ws.on('open', () => {
      ev.onOpen();
      end(null);
    });
    ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      ev.onMessage(data);
      end(null);
    });
    ws.on('close', () => {
      ev.onClose();
      settled();
    });
    ws.on('error', (err: BusinessError) => {
      ev.onError(err);
      settled();
    });
    const opts: webSocket.WebSocketRequestOptions = { header: target.header };
    ws.connect(target.url, opts).catch((e: BusinessError) => {
      ev.onConnectFailed(e);
      settled();
    });
  });
}

/** 管道建不起来时写给浏览器的 502 诊断页（标题含 DSH-PREVIEW-ERROR，页面据此识别）。 */
export function previewErrorPage(port: number, status: number, code: string, detail: string, route: string): Uint8Array {
  const esc = (s: string): string => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  const hint: string = handshakeHint(status, code);
  const html: string = '<!doctype html><html><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1"><title>DSH-PREVIEW-ERROR</title>' +
    '<style>body{margin:0;padding:24px 18px;font:15px/1.65 sans-serif;background:#14161a;color:#e6e8ec}' +
    'h1{font-size:18px;margin:0 0 12px}p{color:#b8bec8}pre{font-family:monospace;color:#f0b849;' +
    'white-space:pre-wrap;word-break:break-all;background:#1d2026;padding:12px;border-radius:8px;font-size:12.5px}' +
    '</style></head><body><h1>' + esc(T('pp_page_title')) + '</h1><p>' + esc(hint) + '</p><pre>' +
    esc(`HTTP: ${status > 0 ? String(status) : '—'}\ncode: ${code}\n${detail}\nlocalhost:${port}\n${route}`) +
    '</pre></body></html>';
  const bodyBytes: Uint8Array = utf8Encode(html);
  const head: Uint8Array = utf8Encode('HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html; charset=utf-8\r\n' +
    `Content-Length: ${bodyBytes.length}\r\nCache-Control: no-store\r\nX-Dsh-Preview-Error: ${status}\r\n` +
    'Connection: close\r\n\r\n');
  return concatAll([head, bodyBytes]);
}

/** 回环代理的运行统计（诊断用）。 */
export class PipeStats {
  opened: number = 0;
  failed: number = 0;
  bytesUp: number = 0;
  bytesDown: number = 0;
  lastError: string = '';
  lastCode: string = '';
  lastStatus: number = 0;
}

/** 一条本机 TCP ⇄ 一条管道。 */
class PipeConn {
  private conn: socket.TCPSocketConnection;
  private ws: webSocket.WebSocket;
  private ev: PipeEvents = new PipeEvents();
  private pending: ArrayBuffer[] = [];
  private flushed: boolean = false;
  private finished: boolean = false;
  private wroteDown: boolean = false;
  private settleTimer: number = -1;
  private handshakeTimer: number = -1;
  private chain: Promise<void> = Promise.resolve();
  private onGone: (c: PipeConn) => void;
  private stats: PipeStats;
  private port: number;
  private route: string = '';

  constructor(client: ApiClient, port: number, webapp: boolean, conn: socket.TCPSocketConnection,
    stats: PipeStats, onGone: (c: PipeConn) => void) {
    this.conn = conn;
    this.port = port;
    this.stats = stats;
    this.onGone = onGone;
    this.ws = webSocket.createWebSocket();
    conn.on('message', (info: socket.SocketMessageInfo) => {
      if (this.finished) {
        return;
      }
      this.stats.bytesUp += info.message.byteLength;
      if (this.flushed) {
        this.ws.send(info.message).catch(() => {
          // 宿主可能刚回完就关了管道：已收到的字节照样写完，静置后再关
          this.scheduleSettle();
        });
      } else {
        this.pending.push(info.message);
      }
    });
    conn.on('close', () => {
      this.shutdown();
    });
    conn.on('error', () => {
      this.shutdown();
    });
    this.ws.on('open', () => {
      this.markOpen();
    });
    this.ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      if (this.finished) {
        return;
      }
      this.markOpen();
      const buf: ArrayBuffer = typeof data === 'string' ? toArrayBuffer(utf8Encode(data)) :
        (data ? (data as ArrayBuffer).slice(0) : new ArrayBuffer(0));
      if (buf.byteLength > 0) {
        this.ev.bytes += buf.byteLength;
        this.stats.bytesDown += buf.byteLength;
        this.write(buf);
      }
      if (this.ev.ended) {
        this.scheduleSettle();
      }
    });
    this.ws.on('close', () => {
      // 不立刻关 TCP：close 可能比最后几条 message 先到（netstack 事件乱序），静置后再排空关闭
      this.ev.onClose();
      this.scheduleSettle();
    });
    this.ws.on('error', (err: BusinessError) => {
      this.ev.onError(err);
      this.scheduleSettle();
    });
    this.handshakeTimer = setTimeout(() => {
      if (!this.ev.opened && !this.finished) {
        this.failPage(0, 'preview-timeout', TF('preview_pipe_handshake_timed_out', this.route));
      }
    }, HANDSHAKE_MS);
    client.wsTarget(PREVIEW_PATH, previewQuery(port, webapp)).then((t: WsTarget) => {
      this.route = t.route;
      if (this.finished) {
        return;
      }
      const opts: webSocket.WebSocketRequestOptions = { header: t.header };
      this.ws.connect(t.url, opts).catch((e: BusinessError) => {
        this.ev.onConnectFailed(e);
        this.scheduleSettle();
      });
    }).catch((e: Error) => {
      this.failPage(0, 'preview-no-route', e.message ? e.message : T('no_usable_connection_address'));
    });
  }

  private markOpen(): void {
    if (this.flushed) {
      return;
    }
    this.ev.onOpen();
    this.flushed = true;
    clearTimeout(this.handshakeTimer);
    this.stats.opened++;
    const queued: ArrayBuffer[] = this.pending;
    this.pending = [];
    for (const b of queued) {
      this.ws.send(b).catch(() => {
        this.scheduleSettle();
      });
    }
  }

  private scheduleSettle(): void {
    if (this.finished) {
      return;
    }
    clearTimeout(this.settleTimer);
    this.settleTimer = setTimeout(() => {
      this.settle();
    }, SETTLE_MS);
  }

  /** 管道已结束且静置完：没握上就写诊断页，然后排空写队列再关浏览器那头。 */
  private settle(): void {
    if (this.finished) {
      return;
    }
    if (!this.ev.opened && !this.wroteDown) {
      const err: ApiError = handshakeError(this.route, this.ev.errStatus, this.ev.connectFailed, this.ev.errDetail);
      this.failPage(this.ev.errStatus, err.code, err.message);
      return;
    }
    this.drainAndClose();
  }

  private failPage(status: number, code: string, detail: string): void {
    if (this.finished) {
      return;
    }
    this.stats.failed++;
    this.stats.lastError = detail;
    this.stats.lastCode = code;
    this.stats.lastStatus = status;
    this.write(toArrayBuffer(previewErrorPage(this.port, status, code, detail, this.route)));
    try {
      this.ws.close().catch(() => {
        // 已断
      });
    } catch (e) {
      // 已断
    }
    this.drainAndClose();
  }

  private write(buf: ArrayBuffer): void {
    this.wroteDown = true;
    const opts: socket.TCPSendOptions = { data: buf };
    this.chain = this.chain.then(() => this.conn.send(opts)).catch(() => {
      // 浏览器那头已关
    });
  }

  private drainAndClose(): void {
    if (this.finished) {
      return;
    }
    this.finished = true;
    clearTimeout(this.settleTimer);
    clearTimeout(this.handshakeTimer);
    this.chain.then(() => {
      this.conn.close().catch(() => {
        // 已关
      });
    });
    this.onGone(this);
  }

  shutdown(): void {
    if (this.finished) {
      return;
    }
    this.finished = true;
    clearTimeout(this.settleTimer);
    clearTimeout(this.handshakeTimer);
    try {
      this.ws.close().catch(() => {
        // 已断
      });
    } catch (e) {
      // 已断
    }
    this.conn.close().catch(() => {
      // 已关
    });
    this.onGone(this);
  }
}

/**
 * 本机回环代理：127.0.0.1:<localPort> → 管道 → 宿主 localhost:<targetPort>。
 * ArkWeb 打开 http://127.0.0.1:<localPort>/… 即可（页面里的 WebSocket 同源，也走这里）。
 */
export class LocalPipeProxy {
  private client: ApiClient;
  readonly targetPort: number;
  /** mode=webapp：目标是宿主自己的 web 端口（网页版），宿主按 localhost:<web 端口> 固定 Host。 */
  readonly webapp: boolean;
  /** >0 时本机端口必须等于它（网页版用 Origin 比对 localhost:<web 端口>，端口不同号主脚本 403 → 白屏）。 */
  private strictLocalPort: number;
  localPort: number = 0;
  private server: socket.TCPSocketServer | null = null;
  /** Chromium 解析 localhost 可能先试 ::1：同号再挂一个 ::1 监听（尽力而为，失败不影响）。 */
  private server6: socket.TCPSocketServer | null = null;
  private conns: PipeConn[] = [];
  readonly stats: PipeStats = new PipeStats();

  constructor(client: ApiClient, targetPort: number, webapp?: boolean, strictLocalPort?: number) {
    this.client = client;
    this.targetPort = targetPort;
    this.webapp = webapp === true;
    this.strictLocalPort = strictLocalPort !== undefined ? strictLocalPort : 0;
  }

  /** 开监听口，返回本机端口。先让系统分配（port 0），不支持时在高位端口里挑。 */
  private accept(conn: socket.TCPSocketConnection): void {
    const pc: PipeConn = new PipeConn(this.client, this.targetPort, this.webapp, conn, this.stats, (gone: PipeConn) => {
      this.conns = this.conns.filter((x: PipeConn) => x !== gone);
    });
    this.conns.push(pc);
  }

  private async bindV6(port: number): Promise<void> {
    try {
      const s6: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
      s6.on('connect', (conn: socket.TCPSocketConnection) => {
        this.accept(conn);
      });
      const a6: socket.NetAddress = { address: '::1', port: port, family: 2 };
      await s6.listen(a6);
      this.server6 = s6;
    } catch (e) {
      this.server6 = null;
    }
  }

  async start(): Promise<number> {
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    server.on('connect', (conn: socket.TCPSocketConnection) => {
      this.accept(conn);
    });
    let port: number = 0;
    if (this.strictLocalPort > 0) {
      // 刚关掉的上一条代理可能还没完全释放：短暂重试几次；绑不上就报错，不悄悄换端口
      for (let i = 0; i < 10 && port <= 0; i++) {
        try {
          const fixed: socket.NetAddress = { address: '127.0.0.1', port: this.strictLocalPort, family: 1 };
          await server.listen(fixed);
          port = this.strictLocalPort;
        } catch (e) {
          await new Promise<void>((r: () => void) => {
            setTimeout(r, 100);
          });
        }
      }
      if (port <= 0) {
        throw new ApiError(0, 'preview-local-port-busy',
          TF('local_port_on_the_phone_is_in_use_so', this.strictLocalPort));
      }
      this.server = server;
      this.localPort = port;
      await this.bindV6(port);
      return port;
    }
    try {
      const anyAddr: socket.NetAddress = { address: '127.0.0.1', port: 0, family: 1 };
      await server.listen(anyAddr);
      const addr: socket.NetAddress = await server.getLocalAddress();
      port = addr.port !== undefined ? addr.port : 0;
    } catch (e) {
      port = 0;
    }
    if (port <= 0) {
      const base: number = 38000 + Math.floor(Math.random() * 2000);
      for (let i = 0; i < 20 && port <= 0; i++) {
        const tryPort: number = base + i * 7;
        try {
          const at: socket.NetAddress = { address: '127.0.0.1', port: tryPort, family: 1 };
          await server.listen(at);
          port = tryPort;
        } catch (e) {
          port = 0;
        }
      }
    }
    if (port <= 0) {
      throw new ApiError(0, 'preview-bind-failed', T('can_t_open_a_preview_port_on_the'));
    }
    this.server = server;
    this.localPort = port;
    await this.bindV6(port);
    return port;
  }

  url(path: string): string {
    return `http://127.0.0.1:${this.localPort}${path}`;
  }

  /** 「复制诊断」用的一段纯文本（对齐安卓 PreviewProxy.diagnostics）。 */
  diagnostics(): string {
    const st: PipeStats = this.stats;
    let out: string = `preview → localhost:${this.targetPort}${this.webapp ? ' (webapp)' : ''}\n` +
      `local: 127.0.0.1:${this.localPort}${this.server6 ? ' + [::1]' : ''}\n` +
      `pipes: ok ${st.opened} / failed ${st.failed}, up ${st.bytesUp} B, down ${st.bytesDown} B\n`;
    if (st.lastError) {
      out += `last error: ${st.lastCode} · HTTP ${st.lastStatus > 0 ? String(st.lastStatus) : '—'} · ${st.lastError}\n`;
    }
    return out;
  }

  async stop(): Promise<void> {
    const list: PipeConn[] = this.conns;
    this.conns = [];
    for (const c of list) {
      c.shutdown();
    }
    const list2: Array<socket.TCPSocketServer | null> = [this.server, this.server6];
    this.server = null;
    this.server6 = null;
    for (const s of list2) {
      if (s) {
        try {
          await s.close();
        } catch (e) {
          // 老系统没有 close：随页面销毁回收
        }
      }
    }
  }
}
