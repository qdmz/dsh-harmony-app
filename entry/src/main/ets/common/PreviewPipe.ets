/**
 * 预览字节管道（契约 /api/mobile/v1/preview）：一条 WebSocket = 宿主上一条到 localhost:<port> 的 TCP 连接，
 * 帧里是原始字节，宿主不解析内容（lib/relay/preview.js）。签名头与普通请求同一套（ApiClient.wsTarget）。
 *
 * 1.0.6 起用于访问宿主上只绑 127.0.0.1 的服务器侧组件（扩展包 hub 8932、终端 8933、服务器浏览器 6080）：
 *  - pipeHttp：一次性 HTTP/1.1 请求（Connection: close），扩展包管理接口、服务器浏览器状态都走它；
 *  - LocalPipeProxy：在手机 127.0.0.1 上开一个监听口，ArkWeb 每建一条 TCP 连接就对应开一条管道，
 *    两头原样对拷（终端的 xterm.js 与服务器浏览器的 noVNC 都要 WebSocket，所以必须是字节级转发）。
 * 目标端口没有服务时宿主会借管道写一张 502 页面（「电脑上这个端口没有服务」），调用方据此判断「未安装」。
 * 管道握手失败（中转不放行 WebSocket 升级、宿主插件太旧）时抛 ApiError('preview-failed')，带上线路信息。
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

function describeWsError(err: BusinessError | null | undefined): string {
  if (!err) {
    return '';
  }
  const code: string = err.code !== undefined ? String(err.code) : '';
  return (err.message ? err.message : '') + (code ? `（${code}）` : '');
}

/** 宿主 502 失败页（目标端口没有服务）。 */
export function isPortDownPage(r: PipeResponse): boolean {
  return r.status === 502 && r.body.toLowerCase().indexOf('<html') >= 0;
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
    const chunks: Uint8Array[] = [];
    let opened: boolean = false;
    let done: boolean = false;
    let timer: number = -1;
    const finish = (err: ApiError | null, closed: boolean): void => {
      if (done) {
        return;
      }
      if (err === null) {
        const r: PipeResponse | null = tryComplete(concatAll(chunks), closed);
        if (r === null) {
          if (!closed) {
            return;
          }
          err = new ApiError(0, 'preview-eof', opened ?
            TF('host_localhost_closed_the_pipe', port) :
            TF('preview_pipe_closed_before_it_was', target.route));
        } else {
          done = true;
          clearTimeout(timer);
          try {
            ws.close();
          } catch (e) {
            // 已断
          }
          resolve(r);
          return;
        }
      }
      done = true;
      clearTimeout(timer);
      try {
        ws.close();
      } catch (e) {
        // 已断
      }
      reject(err);
    };
    timer = setTimeout(() => {
      finish(new ApiError(0, 'preview-timeout', opened ?
        TF('host_localhost_didn_t_respond_within', port, Math.round(timeoutMs / 1000)) :
        TF('preview_pipe_handshake_timed_out', target.route)), false);
    }, timeoutMs);
    ws.on('open', () => {
      opened = true;
      ws.send(toArrayBuffer(req)).catch((e: BusinessError) => {
        finish(new ApiError(0, 'preview-failed', T('pipe_send_failed') + describeWsError(e)), false);
      });
    });
    ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      if (typeof data === 'string') {
        chunks.push(utf8Encode(data));
      } else if (data) {
        chunks.push(new Uint8Array(data));
      }
      finish(null, false);
    });
    ws.on('close', () => {
      finish(null, true);
    });
    ws.on('error', (err: BusinessError) => {
      if (opened) {
        finish(null, true);
      } else {
        finish(new ApiError(0, 'preview-failed',
          TF('preview_pipe_handshake_failed_route', target.route, describeWsError(err))), false);
      }
    });
    const opts: webSocket.WebSocketRequestOptions = { header: target.header };
    ws.connect(target.url, opts).catch((e: BusinessError) => {
      finish(new ApiError(0, 'preview-failed', TF('can_t_connect_the_preview_pipe_route', target.route, describeWsError(e))), false);
    });
  });
}

/** 一条本机 TCP ⇄ 一条管道。 */
class PipeConn {
  private conn: socket.TCPSocketConnection;
  private ws: webSocket.WebSocket;
  private pending: ArrayBuffer[] = [];
  private open: boolean = false;
  private closed: boolean = false;
  private chain: Promise<void> = Promise.resolve();
  private onGone: (c: PipeConn) => void;

  constructor(client: ApiClient, port: number, webapp: boolean, conn: socket.TCPSocketConnection,
    onGone: (c: PipeConn) => void) {
    this.conn = conn;
    this.onGone = onGone;
    this.ws = webSocket.createWebSocket();
    conn.on('message', (info: socket.SocketMessageInfo) => {
      if (this.closed) {
        return;
      }
      if (this.open) {
        this.ws.send(info.message).catch(() => {
          this.shutdown();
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
      this.open = true;
      const queued: ArrayBuffer[] = this.pending;
      this.pending = [];
      for (const b of queued) {
        this.ws.send(b).catch(() => {
          this.shutdown();
        });
      }
    });
    this.ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      const buf: ArrayBuffer = typeof data === 'string' ? toArrayBuffer(utf8Encode(data)) : data;
      this.write(buf);
    });
    this.ws.on('close', () => {
      // 先排空写队列再关 TCP，否则宿主紧跟响应关管道时浏览器会丢掉最后一段（安卓 1.0.4 白屏的根因）
      this.drainAndClose();
    });
    this.ws.on('error', (err: BusinessError) => {
      if (!this.open) {
        const msg: string = T('preview_pipe_handshake_failed') + describeWsError(err);
        const html: string = TF('html_body_style_font_family_sans', msg) +
          TF('p_host_localhost_when_going_through', port);
        const bodyBytes: Uint8Array = utf8Encode(html);
        const head: string = 'HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html; charset=utf-8\r\n' +
          `Content-Length: ${bodyBytes.length}\r\nConnection: close\r\n\r\n`;
        this.write(toArrayBuffer(utf8Encode(head)));
        this.write(toArrayBuffer(bodyBytes));
      }
      this.drainAndClose();
    });
    client.wsTarget(PREVIEW_PATH, previewQuery(port, webapp)).then((t: WsTarget) => {
      if (this.closed) {
        return;
      }
      const opts: webSocket.WebSocketRequestOptions = { header: t.header };
      this.ws.connect(t.url, opts).catch(() => {
        this.drainAndClose();
      });
    }).catch(() => {
      this.drainAndClose();
    });
  }

  private write(buf: ArrayBuffer): void {
    const opts: socket.TCPSendOptions = { data: buf };
    this.chain = this.chain.then(() => this.conn.send(opts)).catch(() => {
      // 浏览器那头已关
    });
  }

  private drainAndClose(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.chain.then(() => {
      this.conn.close().catch(() => {
        // 已关
      });
    });
    this.onGone(this);
  }

  shutdown(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    try {
      this.ws.close();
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
  private conns: PipeConn[] = [];

  constructor(client: ApiClient, targetPort: number, webapp?: boolean, strictLocalPort?: number) {
    this.client = client;
    this.targetPort = targetPort;
    this.webapp = webapp === true;
    this.strictLocalPort = strictLocalPort !== undefined ? strictLocalPort : 0;
  }

  /** 开监听口，返回本机端口。先让系统分配（port 0），不支持时在高位端口里挑。 */
  async start(): Promise<number> {
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    server.on('connect', (conn: socket.TCPSocketConnection) => {
      const pc: PipeConn = new PipeConn(this.client, this.targetPort, this.webapp, conn, (gone: PipeConn) => {
        this.conns = this.conns.filter((x: PipeConn) => x !== gone);
      });
      this.conns.push(pc);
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
    return port;
  }

  url(path: string): string {
    return `http://127.0.0.1:${this.localPort}${path}`;
  }

  async stop(): Promise<void> {
    const list: PipeConn[] = this.conns;
    this.conns = [];
    for (const c of list) {
      c.shutdown();
    }
    const s: socket.TCPSocketServer | null = this.server;
    this.server = null;
    if (s) {
      try {
        await s.close();
      } catch (e) {
        // 老系统没有 close：随页面销毁回收
      }
    }
  }
}
