/**
 * 手机端安全存储与身份验证（1.0.6，凭据安全卡 / 扩展包配对令牌用）。
 *
 *  - 秘密（密码、TOTP 密钥、扩展包管理令牌）存系统关键资产存储（@ohos.security.asset，
 *    系统加密、只在设备解锁后可读、卸载即清）。每条一个别名，明文不落普通文件。
 *  - 凭据的非秘密元数据（站点、用户名、备注、保存位置）存 preferences，便于列表展示。
 *  - 进入凭据页、查看/编辑、批准下发前用系统统一身份认证（userAuth：人脸 / 指纹 / 锁屏密码）。
 *    手机没设锁屏或不支持时放行并提示（与安卓 1.0.8 的回落一致）。
 *  - TOTP（RFC 6238）在手机本地现算，「只存手机」的凭据只把 6 位码下发给服务器，不下发密钥。
 */
import common from '@ohos.app.ability.common';
import asset from '@ohos.security.asset';
import userAuth from '@ohos.userIAM.userAuth';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { getSetting, putSetting } from './Store';
import { utf8Decode, utf8Encode } from './Bytes';
import { randomBytes } from './E2ee';
import { T } from './I18n';

/* ── 关键资产存储 ── */

function aliasMap(alias: string): asset.AssetMap {
  const m: asset.AssetMap = new Map<asset.Tag, asset.Value>();
  m.set(asset.Tag.ALIAS, utf8Encode(alias));
  return m;
}

export async function putSecret(alias: string, value: string): Promise<void> {
  try {
    await asset.remove(aliasMap(alias));
  } catch (e) {
    // 不存在
  }
  if (!value) {
    return;
  }
  const attr: asset.AssetMap = aliasMap(alias);
  attr.set(asset.Tag.SECRET, utf8Encode(value));
  attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
  await asset.add(attr);
}

export async function getSecret(alias: string): Promise<string | null> {
  try {
    const q: asset.AssetMap = aliasMap(alias);
    q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const res: Array<asset.AssetMap> = await asset.query(q);
    if (res.length === 0) {
      return null;
    }
    const v: asset.Value | undefined = res[0].get(asset.Tag.SECRET);
    return v instanceof Uint8Array ? utf8Decode(v) : null;
  } catch (e) {
    return null;
  }
}

export async function removeSecret(alias: string): Promise<void> {
  try {
    await asset.remove(aliasMap(alias));
  } catch (e) {
    // 不存在
  }
}

/* ── 扩展包管理令牌（按宿主 instanceId） ── */

export async function companionToken(instanceId: string): Promise<string | null> {
  return await getSecret('dsh.companion.' + instanceId);
}

export async function setCompanionToken(instanceId: string, token: string | null): Promise<void> {
  if (token) {
    await putSecret('dsh.companion.' + instanceId, token);
  } else {
    await removeSecret('dsh.companion.' + instanceId);
  }
}

/* ── 手机端凭据 ── */

/** 凭据元数据（不含秘密）。mode：phone 只存手机 / server 服务器自用 / both 两者并存。 */
export interface LocalCred {
  id: string;
  site: string;
  username: string;
  note: string;
  mode: string;
}

/** 凭据秘密（密码 + TOTP 密钥）。server 模式手机上不留。 */
export interface CredSecret {
  password: string;
  totp: string;
}

export interface LocalAudit {
  at: number;
  site: string;
  purpose: string;
  result: string;
}

const KEY_CREDS: string = 'vault_creds';
const KEY_AUDIT: string = 'vault_audit';

export async function listLocalCreds(ctx: common.Context): Promise<LocalCred[]> {
  const raw: string = await getSetting(ctx, KEY_CREDS, '[]');
  try {
    const arr: Object = JSON.parse(raw) as Object;
    return Array.isArray(arr) ? arr as LocalCred[] : [];
  } catch (e) {
    return [];
  }
}

export async function upsertLocalCred(ctx: common.Context, c: LocalCred, secret: CredSecret | null): Promise<void> {
  const list: LocalCred[] = (await listLocalCreds(ctx)).filter((x: LocalCred) => x.id !== c.id);
  list.push(c);
  await putSetting(ctx, KEY_CREDS, JSON.stringify(list));
  if (secret === null || c.mode === 'server') {
    await removeSecret('dsh.cred.' + c.id);
  } else {
    await putSecret('dsh.cred.' + c.id, JSON.stringify(secret));
  }
}

export async function removeLocalCred(ctx: common.Context, id: string): Promise<void> {
  const list: LocalCred[] = (await listLocalCreds(ctx)).filter((x: LocalCred) => x.id !== id);
  await putSetting(ctx, KEY_CREDS, JSON.stringify(list));
  await removeSecret('dsh.cred.' + id);
}

export async function localCredSecret(id: string): Promise<CredSecret | null> {
  const raw: string | null = await getSecret('dsh.cred.' + id);
  if (!raw) {
    return null;
  }
  try {
    const o: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const s: CredSecret = {
      password: typeof o['password'] === 'string' ? o['password'] as string : '',
      totp: typeof o['totp'] === 'string' ? o['totp'] as string : ''
    };
    return s;
  } catch (e) {
    return null;
  }
}

/** 按站点（及用户名）找手机上能下发的凭据（phone / both）。 */
export async function findLocalCredFor(ctx: common.Context, site: string, username: string): Promise<LocalCred | null> {
  const s: string = normSite(site);
  const list: LocalCred[] = (await listLocalCreds(ctx)).filter((c: LocalCred) => c.site === s && c.mode !== 'server');
  if (username) {
    const exact: LocalCred[] = list.filter((c: LocalCred) => c.username === username);
    if (exact.length > 0) {
      return exact[0];
    }
  }
  return list.length > 0 ? list[0] : null;
}

export async function localAudit(ctx: common.Context): Promise<LocalAudit[]> {
  const raw: string = await getSetting(ctx, KEY_AUDIT, '[]');
  try {
    const arr: Object = JSON.parse(raw) as Object;
    return Array.isArray(arr) ? arr as LocalAudit[] : [];
  } catch (e) {
    return [];
  }
}

export async function addLocalAudit(ctx: common.Context, a: LocalAudit): Promise<void> {
  const list: LocalAudit[] = await localAudit(ctx);
  list.unshift(a);
  await putSetting(ctx, KEY_AUDIT, JSON.stringify(list.slice(0, 200)));
}

/** 站点归一化（与服务器 vault.cjs 的 normSite 一致）：小写、去协议 / www. / 路径 / 端口。 */
export function normSite(s: string): string {
  let x: string = s.trim().toLowerCase();
  const scheme: number = x.indexOf('://');
  if (scheme > 0) {
    x = x.substring(scheme + 3);
    const sl: number = x.indexOf('/');
    const hostPart: string = sl >= 0 ? x.substring(0, sl) : x;
    const at: number = hostPart.lastIndexOf('@');
    if (at >= 0) {
      x = x.substring(at + 1);
    }
  }
  if (x.startsWith('www.')) {
    x = x.substring(4);
  }
  let cut: number = x.length;
  const slash: number = x.indexOf('/');
  const colon: number = x.indexOf(':');
  if (slash >= 0 && slash < cut) {
    cut = slash;
  }
  if (colon >= 0 && colon < cut) {
    cut = colon;
  }
  return x.substring(0, cut);
}

/* ── 身份验证 ── */

export interface AuthOutcome {
  ok: boolean;
  /** 放行但需要提示的原因（没设锁屏等），或失败原因。 */
  note: string;
}

/** 系统身份认证（人脸 / 指纹 / 锁屏密码任选）。没有可用的认证方式时放行并给出提示。 */
export function requireDeviceAuth(title: string): Promise<AuthOutcome> {
  return new Promise<AuthOutcome>((resolve) => {
    try {
      const param: userAuth.AuthParam = {
        challenge: randomBytes(16),
        authType: [userAuth.UserAuthType.PIN, userAuth.UserAuthType.FACE, userAuth.UserAuthType.FINGERPRINT],
        authTrustLevel: userAuth.AuthTrustLevel.ATL1
      };
      const widget: userAuth.WidgetParam = { title: title };
      const inst: userAuth.UserAuthInstance = userAuth.getUserAuthInstance(param, widget);
      const cb: userAuth.IAuthCallback = {
        onResult: (r: userAuth.UserAuthResult) => {
          if (r.result === userAuth.UserAuthResultCode.SUCCESS) {
            resolve({ ok: true, note: '' });
          } else if (r.result === userAuth.UserAuthResultCode.NOT_ENROLLED ||
            r.result === userAuth.UserAuthResultCode.TYPE_NOT_SUPPORT ||
            r.result === userAuth.UserAuthResultCode.TRUST_LEVEL_NOT_SUPPORT) {
            resolve({ ok: true, note: T('no_lock_screen_password_fingerprint') });
          } else if (r.result === userAuth.UserAuthResultCode.LOCKED) {
            resolve({ ok: false, note: T('too_many_failed_attempts_temporarily') });
          } else {
            resolve({ ok: false, note: T('verification_cancelled') });
          }
        }
      };
      inst.on('result', cb);
      inst.start();
    } catch (e) {
      resolve({ ok: true, note: T('system_authentication_unavailable') });
    }
  });
}

/* ── TOTP（RFC 6238） ── */

const B32: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

export function base32Decode(s: string): Uint8Array | null {
  const out: number[] = [];
  let bits: number = 0;
  let v: number = 0;
  const clean: string = s.toUpperCase().split(' ').join('').split('-').join('').split('=').join('');
  for (let i = 0; i < clean.length; i++) {
    const idx: number = B32.indexOf(clean.charAt(i));
    if (idx < 0) {
      return null;
    }
    v = ((v << 5) | idx) & 0xffff;
    bits += 5;
    if (bits >= 8) {
      out.push((v >>> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return out.length > 0 ? new Uint8Array(out) : null;
}

interface TotpSpec {
  key: Uint8Array;
  digits: number;
  period: number;
  algo: string;
}

function parseTotp(secretOrUri: string): TotpSpec | null {
  let secret: string = secretOrUri.trim();
  let digits: number = 6;
  let period: number = 30;
  let algo: string = 'SHA1';
  if (secret.toLowerCase().startsWith('otpauth://')) {
    const q: number = secret.indexOf('?');
    const params: string[] = q >= 0 ? secret.substring(q + 1).split('&') : [];
    secret = '';
    for (const p of params) {
      const eq: number = p.indexOf('=');
      const k: string = eq >= 0 ? p.substring(0, eq).toLowerCase() : p;
      const val: string = eq >= 0 ? decodeURIComponent(p.substring(eq + 1)) : '';
      if (k === 'secret') {
        secret = val;
      } else if (k === 'digits' && Number(val) > 0) {
        digits = Number(val);
      } else if (k === 'period' && Number(val) > 0) {
        period = Number(val);
      } else if (k === 'algorithm') {
        const a: string = val.toUpperCase();
        algo = a === 'SHA256' || a === 'SHA512' ? a : 'SHA1';
      }
    }
  }
  const key: Uint8Array | null = base32Decode(secret);
  if (!key) {
    return null;
  }
  const spec: TotpSpec = { key: key, digits: digits, period: period, algo: algo };
  return spec;
}

export function totpValid(secretOrUri: string): boolean {
  return parseTotp(secretOrUri) !== null;
}

/** 现算当前验证码；密钥无效时返回空串。 */
export async function totpCode(secretOrUri: string): Promise<string> {
  const spec: TotpSpec | null = parseTotp(secretOrUri);
  if (!spec) {
    return '';
  }
  try {
    const counter: number = Math.floor(Date.now() / 1000 / spec.period);
    const msg: Uint8Array = new Uint8Array(8);
    let c: number = counter;
    for (let i = 7; i >= 0; i--) {
      msg[i] = c % 256;
      c = Math.floor(c / 256);
    }
    const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
    const key: cryptoFramework.SymKey = await gen.convertKey({ data: spec.key });
    const mac: cryptoFramework.Mac = cryptoFramework.createMac(spec.algo);
    await mac.init(key);
    await mac.update({ data: msg });
    const out: cryptoFramework.DataBlob = await mac.doFinal();
    const h: Uint8Array = out.data;
    const off: number = h[h.length - 1] & 0x0f;
    const bin: number = ((h[off] & 0x7f) * 16777216) + ((h[off + 1] & 0xff) << 16) + ((h[off + 2] & 0xff) << 8) +
      (h[off + 3] & 0xff);
    let p: number = 1;
    for (let i = 0; i < spec.digits; i++) {
      p *= 10;
    }
    let code: string = String(bin % p);
    while (code.length < spec.digits) {
      code = '0' + code;
    }
    return code;
  } catch (e) {
    return '';
  }
}

/** 随机 16 位十六进制 id（凭据主键）。 */
export function newCredId(): string {
  const b: Uint8Array = randomBytes(8);
  let s: string = '';
  for (let i = 0; i < b.length; i++) {
    s += (b[i] < 16 ? '0' : '') + b[i].toString(16);
  }
  return s;
}
