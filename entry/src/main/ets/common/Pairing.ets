/**
 * 配对（协议 v2），按契约 §1 实现：
 *
 *  1. 扫码（或粘贴）拿到二维码原文 dshpair://v1?data=<urlencoded JSON>，解析出
 *     instanceId 与一次性票据 ticket（43 字符 base64url，只在二维码里、绝不经过中转）。
 *  2. pairKey = HKDF-SHA256(ticket, salt=instanceId, info='dsh-pair-v2')。
 *  3. 把 { deviceKey, keyId, device } 用 pairKey + AAD 'pair|v2|<instanceId>' 封成
 *     sealed（标准 base64），POST /api/mobile/v1/pair（无鉴权）到候选地址。
 *  4. 回包 { ok, proto:2, sealed } 用同一把 pairKey 解封，得到 T1 凭据等并落盘。
 *     **必须当密文读，不允许回退明文**（契约 §1.7：明文里全是长期凭据）。
 *
 * 手动入口的说明：v1 的六位手输码契约明确说「新客户端不应再实现」（§0/§1.2），
 * 且新二维码的码走 sealed 形状、带 proto 字段的手输会被宿主以
 * legacy-pairing-retired 拒绝。所以本客户端的手动入口是「粘贴邀请原文」
 * （电脑面板/终端能复制出同一串 dshpair:// 文本），与扫码共用同一条解析路径。
 */
import http from '@ohos.net.http';
import { ApiError, CandidateKind, ConnectCandidate, HostSession, PairInvite, PairResultPlain } from './Models';
import { b64Decode, b64Encode, b64urlDecode, utf8Decode, utf8Encode } from './Bytes';
import { derivePairKey, open, pairAad, seal } from './E2ee';
import { T, TF } from './I18n';

const PAIR_PATH: string = '/api/mobile/v1/pair';

/** 解析二维码原文（扫码结果或粘贴文本）→ PairInvite。解析失败抛 Error（stage: parse）。 */
export function parseInvite(raw: string): PairInvite {
  const text: string = raw.trim();
  const marker: string = 'data=';
  const at: number = text.indexOf(marker);
  if (!text.startsWith('dshpair://') || at < 0) {
    throw new Error(T('this_isn_t_a_dsh_pairing_qr_code'));
  }
  let jsonText: string = '';
  try {
    jsonText = decodeURIComponent(text.substring(at + marker.length));
  } catch (e) {
    throw new Error(T('qr_content_corrupted_uri_decode'));
  }
  let parsed: PairInvite;
  try {
    parsed = JSON.parse(jsonText) as PairInvite;
  } catch (e) {
    throw new Error(T('qr_content_corrupted_json_parse'));
  }
  if (!parsed || parsed.type !== 'dsh-pair' || typeof parsed.instanceId !== 'string' || !parsed.instanceId) {
    throw new Error(T('the_qr_code_has_no_instance_id_its'));
  }
  if (typeof parsed.ticket !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(parsed.ticket)) {
    throw new Error(T('the_qr_code_has_no_valid_pairing'));
  }
  if (parsed.proto !== undefined && parsed.proto !== 2) {
    throw new Error(T('this_qr_codes_protocol_version_isn_t'));
  }
  return parsed;
}

/**
 * 解析换机同步券文本（{type:'dsh-sync-ticket',host,ticket,ticketId}）→ PairInvite。
 * 不是同步券返回 null（调用方再按配对码解析）；是同步券但字段不全抛 Error。
 */
export function parseSyncTicket(raw: string): PairInvite | null {
  let o: Record<string, Object>;
  try {
    o = JSON.parse(raw.trim()) as Record<string, Object>;
  } catch (e) {
    return null;
  }
  if (!o || o['type'] !== 'dsh-sync-ticket') {
    return null;
  }
  const host: Record<string, Object> =
    (o['host'] && typeof o['host'] === 'object') ? o['host'] as Record<string, Object> : {};
  const strOf = (v: Object | undefined): string => typeof v === 'string' ? v : '';
  const strArrOf = (v: Object | undefined): string[] =>
    Array.isArray(v) ? (v as Object[]).filter((x: Object) => typeof x === 'string') as string[] : [];
  const invite: PairInvite = {
    type: 'dsh-pair',
    version: 1,
    name: strOf(host['name']),
    instanceId: strOf(host['instanceId']),
    proto: 2,
    ticket: strOf(o['ticket']),
    relayUrl: strOf(host['relayUrl']),
    lanUrls: strArrOf(host['lanUrls']),
    ipv6Candidates: strArrOf(host['ipv6Candidates']),
    ticketId: strOf(o['ticketId'])
  };
  if (!invite.instanceId || !/^[A-Za-z0-9_-]{43}$/.test(invite.ticket) || !invite.ticketId) {
    throw new Error(T('dsync_ticket_incomplete'));
  }
  return invite;
}

/**
 * 从邀请里排连接候选：局域网/直连在前（同 Wi-Fi 时最快），中转在后，
 * 服务商 http 线路（routes）插在中转之前。IPv6 候选只做配对后的数据通道
 * （宿主拒公网 IPv6 来源的配对，见 pairing-payload.cjs 注释），不进配对候选。
 */
export function candidatesOf(invite: PairInvite): ConnectCandidate[] {
  const out: ConnectCandidate[] = [];
  const seen: Set<string> = new Set<string>();
  const push = (url: string | undefined, kind: CandidateKind): void => {
    if (typeof url !== 'string') {
      return;
    }
    const u: string = url.trim().replace(/\/+$/, '');
    if (!u || seen.has(u)) {
      return;
    }
    seen.add(u);
    out.push({ url: u, kind: kind });
  };
  if (Array.isArray(invite.lanUrls)) {
    for (const u of invite.lanUrls) {
      push(u, 'lan');
    }
  }
  push(invite.directUrl, 'lan');
  if (Array.isArray(invite.routes)) {
    for (const r of invite.routes) {
      if (r && r.transport === 'http') {
        push(r.url, 'lan');
      }
    }
  }
  if (Array.isArray(invite.relayUrls)) {
    for (const u of invite.relayUrls) {
      push(u, 'relay');
    }
  }
  push(invite.relayUrl, 'relay');
  return out;
}

interface PairHttpResult {
  status: number;
  bodyText: string;
}

/** 配对专用的一发 POST（还没凭据，不走 ApiClient 的信封层）。连不通时抛错，调用方换下一个候选。 */
async function postPair(baseUrl: string, payload: Record<string, Object>,
  instanceId: string): Promise<PairHttpResult> {
  const req = http.createHttp();
  try {
    // 走中转时 X-Dsh-Instance 必填（契约 §头部表），中转靠它路由到目标宿主；局域网直连带上也无害。
    const resp: http.HttpResponse = await req.request(baseUrl + PAIR_PATH, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'X-Dsh-Instance': instanceId,
        'X-Dsh-Proto': '2'
      } as Record<string, string>,
      extraData: JSON.stringify(payload),
      connectTimeout: 8000,
      readTimeout: 15000
    });
    return {
      status: resp.responseCode,
      bodyText: typeof resp.result === 'string' ? resp.result : ''
    };
  } finally {
    req.destroy();
  }
}

/**
 * 执行配对。成功返回可直接落盘的 HostSession；失败抛 ApiError 或 Error，
 * 文案口径与宿主知识库的 stage 分档对齐（parse / auth 两段在本函数内区分）。
 */
export async function pairWithInvite(invite: PairInvite, deviceKey: string, keyId: string,
  deviceName: string): Promise<HostSession> {
  const candidates: ConnectCandidate[] = candidatesOf(invite);
  if (candidates.length === 0) {
    // 不是码坏了，是电脑那侧没配好可连地址 —— 提示去电脑插件页配中转/局域网后重新生成二维码。
    throw new Error(T('the_qr_code_has_no_usable_address'));
  }
  const ticketBytes: Uint8Array = b64urlDecode(invite.ticket);
  if (ticketBytes.length !== 32) {
    throw new Error(T('wrong_qr_ticket_length_scan_again'));
  }
  const pairKey: Uint8Array = await derivePairKey(ticketBytes, invite.instanceId);

  const plainObj: Record<string, Object> = {
    'deviceKey': deviceKey,
    'keyId': keyId,
    'device': {
      'name': deviceName,
      'platform': 'HarmonyOS'
    } as Record<string, Object>
  };
  const sealedBytes: Uint8Array = await seal(pairKey, utf8Encode(JSON.stringify(plainObj)), pairAad(invite.instanceId));
  const payload: Record<string, Object> = {
    'instanceId': invite.instanceId,
    'sealed': b64Encode(sealedBytes)
  };
  if (invite.ticketId) {
    payload['ticketId'] = invite.ticketId;
  }

  let lastNetworkError: string = '';
  let lastBadResponse: ApiError | null = null;
  for (let i = 0; i < candidates.length; i++) {
    const base: string = candidates[i].url;
    let result: PairHttpResult;
    try {
      result = await postPair(base, payload, invite.instanceId);
    } catch (e) {
      lastNetworkError = (e as Error).message || T('network_unreachable');
      continue; // 换下一个候选
    }
    let body: Record<string, Object> = {};
    try {
      body = JSON.parse(result.bodyText) as Record<string, Object>;
    } catch (e) {
      // 回包不是 JSON：多半是这条线路本身不通（如 trycloudflare 隧道已失效回 502 HTML 页、
      // 反代 404 页），不是宿主的应答。记下后换下一个候选，别让一条死线路挡住中转。
      lastNetworkError = TF('reply_is_not_json_http', base, result.status);
      lastBadResponse = new ApiError(result.status, 'bad-response', T('host_reply_is_not_valid_json'));
      continue;
    }
    if (result.status >= 500 && typeof body['ok'] !== 'boolean') {
      // 网关类 5xx（非宿主 JSON 契约）同样视为线路故障，继续试下一条。
      lastNetworkError = `${base} HTTP ${result.status}`;
      continue;
    }
    if (result.status !== 200) {
      const code: string = typeof body['code'] === 'string' ? body['code'] as string : '';
      const message: string = typeof body['error'] === 'string' ? body['error'] as string : TF('pairing_failed_http', result.status);
      if (code === 'legacy-pairing-retired') {
        throw new ApiError(result.status, code, T('this_qr_code_has_expired_scan_the'));
      }
      // 401 统一是「配对码错误」口径：宿主刻意不区分码错与策略拒绝，不要在这里猜。
      throw new ApiError(result.status, code, message);
    }
    const sealedText: string = typeof body['sealed'] === 'string' ? body['sealed'] as string : '';
    if (!sealedText) {
      // v2 回包必须是密文。没有 sealed 说明对面不是按 v2 应答——绝不回退明文读凭据。
      throw new ApiError(result.status, 'pair-not-sealed', T('host_reply_is_not_v2_ciphertext'));
    }
    let plainText: string = '';
    try {
      const opened: Uint8Array = await open(pairKey, b64Decode(sealedText), pairAad(invite.instanceId));
      plainText = utf8Decode(opened);
    } catch (e) {
      throw new ApiError(result.status, 'pair-open-failed', T('couldn_t_open_the_pairing_reply_the'));
    }
    const plain: PairResultPlain = JSON.parse(plainText) as PairResultPlain;
    if (!plain.ok || typeof plain.token !== 'string' || !plain.token) {
      throw new ApiError(result.status, 'pair-bad-payload', T('the_pairing_reply_is_missing'));
    }
    const merged: ConnectCandidate[] = candidates.slice();
    // 回包带的 lanUrls/ipv6Candidates 是配对后的数据通道候选，补进候选表尾部备用。
    if (Array.isArray(plain.lanUrls)) {
      for (const u of plain.lanUrls) {
        const url: string = u.replace(/\/+$/, '');
        if (!merged.some((c: ConnectCandidate) => c.url === url)) {
          merged.push({ url: url, kind: 'lan' });
        }
      }
    }
    const session: HostSession = {
      instanceId: plain.instanceId || invite.instanceId,
      hostName: invite.name ? invite.name : '',
      proto: typeof plain.proto === 'number' ? plain.proto : 2,
      credential: plain.token,
      deviceId: typeof plain.deviceId === 'string' ? plain.deviceId : '',
      credentialExpiresAt: typeof plain.credentialExpiresAt === 'number' ? plain.credentialExpiresAt : 0,
      hostPlatform: typeof plain.hostPlatform === 'string' ? plain.hostPlatform : '',
      candidates: merged,
      activeCandidate: i,
      clockOffsetMs: typeof plain.serverTime === 'number' ? plain.serverTime - Date.now() : 0,
      historyKey: typeof plain.historyKey === 'string' ? plain.historyKey : ''
    };
    return session;
  }
  if (lastBadResponse !== null && candidates.length === 1) {
    throw lastBadResponse;
  }
  throw new Error(TF('none_of_the_addresses_could_be_2', lastNetworkError));
}
