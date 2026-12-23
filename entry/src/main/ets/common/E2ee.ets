/**
 * 协议 v2 链路加密的字节级原语，与宿主 lib/shared/e2ee.js 逐字节等价。
 *
 * 只用三样算法（契约 §1.4 / e2ee.js 文件头）：AES-256-GCM、HKDF-SHA256、HMAC-SHA256。
 * 密文形状恒为 nonce(12) || 密文 || tag(16)；解封失败必须整条抛错，绝不返回半截明文。
 *
 * 正确性裁判是宿主仓库的 test/e2ee-vectors.json；本文件配套 E2eeSelfTest.ets，
 * 先在真机/模拟器上把自检跑绿，再谈联调（见 README）。
 *
 * 2026-12-14 合并 parity 时本体切到 Kit 引用 '@kit.CryptoArchitectureKit'：
 * 2026-11-30 真机定位老模块 '@ohos.security.cryptoFramework' 创建 Mac/Cipher
 * 原生对象失败（create C obj failed），1.0.3 只改了自检探针，本版把配对/会话
 * 加密本体一并切过去，调用形状与算法串不变，待真机自检向量复验。
 *
 * ⚠️ DevEco 里要核对的 SDK 细节（本机无工具链，以下按 OpenHarmony cryptoFramework
 * 公开文档写，个别点必须实测确认，已在 TODO 处标出）：
 *  1. 算法名字符串：KDF createKdf 用 'HKDF|SHA256|EXTRACT_AND_EXPAND'（三段式，
 *     缺模式段会报 build context fail，2026-11-27 真机实证）、HKDFSpec.algName 只写
 *     'HKDF'；Cipher 'AES256|GCM|NoPadding'、Mac 'SHA256'、Md 'SHA256'、
 *     SymKeyGenerator 'AES256' / 'HMAC'。
 *  2. GCM 加密时 authTag 的取法（见 gcmEncrypt 的 TODO）。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { b64urlEncode, concatBytes, hexEncode, utf8Encode } from './Bytes';

export const NONCE_BYTES: number = 12;
export const TAG_BYTES: number = 16;
export const KEY_BYTES: number = 32;

const KDF_ALG: string = 'HKDF|SHA256|EXTRACT_AND_EXPAND';
const KDF_SPEC_NAME: string = 'HKDF';
const CIPHER_ALG: string = 'AES256|GCM|NoPadding';
// HarmonyOS createMac 的字符串形式只接受摘要名（'SHA256'），'HMAC|SHA256' 会报 create C obj failed。
const MAC_ALG: string = 'SHA256';
const MD_ALG: string = 'SHA256';
const AES_KEYGEN_ALG: string = 'AES256';
const HMAC_KEYGEN_ALG: string = 'HMAC';

export interface SessionKeys {
  up: Uint8Array;
  down: Uint8Array;
  sig: Uint8Array;
}

function blob(data: Uint8Array): cryptoFramework.DataBlob {
  return { data: data };
}

async function symKeyFromRaw(keyGenAlg: string, raw: Uint8Array): Promise<cryptoFramework.SymKey> {
  const generator = cryptoFramework.createSymKeyGenerator(keyGenAlg);
  return await generator.convertKey(blob(raw));
}

/** 密码学随机字节（设备主密钥、nonce、keyId 都从这里出）。 */
export function randomBytes(len: number): Uint8Array {
  const rnd = cryptoFramework.createRandom();
  return rnd.generateRandomSync(len).data;
}

async function hkdf32(ikm: Uint8Array, salt: Uint8Array, info: string): Promise<Uint8Array> {
  const kdf = cryptoFramework.createKdf(KDF_ALG);
  const spec: cryptoFramework.HKDFSpec = {
    algName: KDF_SPEC_NAME,
    key: ikm,
    salt: salt,
    info: utf8Encode(info),
    keySize: KEY_BYTES
  };
  const derived: cryptoFramework.DataBlob = await kdf.generateSecret(spec);
  return derived.data;
}

/** 票据 → 配对密钥：HKDF(ikm=ticket, salt=instanceId 的 UTF-8, info='dsh-pair-v2')。契约 §1.3。 */
export async function derivePairKey(ticket: Uint8Array, instanceId: string): Promise<Uint8Array> {
  return await hkdf32(ticket, utf8Encode(instanceId), 'dsh-pair-v2');
}

/** 设备主密钥 → up/down/sig 三把（salt 为空）。契约 §2.3。 */
export async function deriveSessionKeys(deviceKey: Uint8Array): Promise<SessionKeys> {
  const up: Uint8Array = await hkdf32(deviceKey, new Uint8Array(0), 'dsh-v2|up');
  const down: Uint8Array = await hkdf32(deviceKey, new Uint8Array(0), 'dsh-v2|down');
  const sig: Uint8Array = await hkdf32(deviceKey, new Uint8Array(0), 'dsh-v2|sig');
  return { up: up, down: down, sig: sig };
}

function blobBytes(b: cryptoFramework.DataBlob | null): Uint8Array {
  return b && b.data ? b.data : new Uint8Array(0);
}

/**
 * GCM 加密，按官方分段流程：update(明文) 得密文，doFinal(null) 得 authTag。
 * 加密时 params.authTag 也要给 16 字节占位，否则 init 失败。
 * 输出 nonce || 密文 || tag（与宿主 e2ee.js 同口径）。
 */
async function gcmEncrypt(key: Uint8Array, nonce: Uint8Array, plain: Uint8Array, aad: string): Promise<Uint8Array> {
  const symKey = await symKeyFromRaw(AES_KEYGEN_ALG, key);
  const cipher = cryptoFramework.createCipher(CIPHER_ALG);
  const params: cryptoFramework.GcmParamsSpec = {
    algName: 'GcmParamsSpec',
    iv: blob(nonce),
    aad: blob(utf8Encode(aad)),
    authTag: blob(new Uint8Array(TAG_BYTES))
  };
  await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
  let ct: Uint8Array = new Uint8Array(0);
  if (plain.length > 0) {
    ct = blobBytes(await cipher.update(blob(plain)));
  }
  const fin: Uint8Array = blobBytes(await cipher.doFinal(null));
  // 正常情况：update 回全部密文，doFinal 只回 16 字节 tag。
  // 兼容：若 doFinal 还带了剩余密文，则 tag 取其末 16 字节。
  const all: Uint8Array = concatBytes(ct, fin);
  if (all.length !== plain.length + TAG_BYTES) {
    throw new Error(`gcm: output length ${all.length} (update ${ct.length} + doFinal ${fin.length}), expected ${plain.length + TAG_BYTES}`);
  }
  return concatBytes(nonce, all);
}

/** GCM 解密：tag 放进 params.authTag，update(密文) 得明文，doFinal(null) 做认证（失败即抛错，不返回半截明文）。 */
async function gcmDecrypt(key: Uint8Array, sealed: Uint8Array, aad: string): Promise<Uint8Array> {
  if (sealed.length < NONCE_BYTES + TAG_BYTES) {
    throw new Error('ciphertext too short');
  }
  const nonce: Uint8Array = sealed.subarray(0, NONCE_BYTES);
  const body: Uint8Array = sealed.subarray(NONCE_BYTES, sealed.length - TAG_BYTES);
  const tag: Uint8Array = sealed.subarray(sealed.length - TAG_BYTES);
  const symKey = await symKeyFromRaw(AES_KEYGEN_ALG, key);
  const cipher = cryptoFramework.createCipher(CIPHER_ALG);
  const params: cryptoFramework.GcmParamsSpec = {
    algName: 'GcmParamsSpec',
    iv: blob(nonce),
    aad: blob(utf8Encode(aad)),
    authTag: blob(tag)
  };
  await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
  let pt: Uint8Array = new Uint8Array(0);
  if (body.length > 0) {
    pt = blobBytes(await cipher.update(blob(body)));
  }
  const fin: Uint8Array = blobBytes(await cipher.doFinal(null));
  return concatBytes(pt, fin);
}

/** 封（自己产 nonce）：输出 nonce || 密文 || tag。 */
export async function seal(key: Uint8Array, plain: Uint8Array, aad: string): Promise<Uint8Array> {
  return await gcmEncrypt(key, randomBytes(NONCE_BYTES), plain, aad);
}

/** 封（指定 nonce）：只给测试向量复现用，业务代码不要调。 */
export async function sealWithNonce(key: Uint8Array, nonce: Uint8Array, plain: Uint8Array, aad: string): Promise<Uint8Array> {
  return await gcmEncrypt(key, nonce, plain, aad);
}

/** 解：入参是 nonce || 密文 || tag 整段。 */
export async function open(key: Uint8Array, sealed: Uint8Array, aad: string): Promise<Uint8Array> {
  return await gcmDecrypt(key, sealed, aad);
}

export async function sha256Hex(data: Uint8Array): Promise<string> {
  const md = cryptoFramework.createMd(MD_ALG);
  // 鸿蒙 cryptoFramework 对空 DataBlob 的 update 直接抛 "update failed"（GET 请求体为空时必现），
  // 空输入就不调 update，直接 digest 得空串摘要。
  if (data.length > 0) {
    await md.update(blob(data));
  }
  const digest: cryptoFramework.DataBlob = await md.digest();
  return hexEncode(digest.data); // 小写 hex 64 字符，不是 base64（契约 §2.3）
}

export async function hmacSha256(key: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
  const symKey = await symKeyFromRaw(HMAC_KEYGEN_ALG, key);
  const mac = cryptoFramework.createMac(MAC_ALG);
  await mac.init(symKey);
  if (data.length > 0) {
    await mac.update(blob(data));
  }
  const out: cryptoFramework.DataBlob = await mac.doFinal();
  return out.data;
}

/* ── AAD / 签名口径（与宿主 e2ee.js 的同名函数逐字对应） ─────────────── */

export function pairAad(instanceId: string): string {
  return `pair|v2|${instanceId}`;
}

export function upAad(method: string, path: string): string {
  return `v2|up|${method}|${path}`;
}

export function downAad(method: string, path: string, ts: number, nonce: string): string {
  return `v2|down|${method}|${path}|${ts}|${nonce}`;
}

export function sseAad(path: string, ts: number, nonce: string, seq: number): string {
  return `v2|down|sse|${path}|${ts}|${nonce}|${seq}`;
}

/** 分块信封（/file/read、/session/file 等二进制下载）每块的 AAD：v2|down|file|<path>|<请求nonce>|<块序号>。 */
export function fileAad(path: string, nonce: string, seq: number): string {
  return `v2|down|file|${path}|${nonce}|${seq}`;
}

export function paramsAad(ts: number, nonce: string): string {
  return `v2|params|${ts}|${nonce}`;
}

/**
 * 签名规范串，全部按线上原样、不做规范化（契约 §2.3）：
 *   v2 \n METHOD \n PATH \n QUERY \n TS \n NONCE \n HEX(sha256(body))
 * QUERY 带 '?'、按实际发出顺序；PATH 从 /api/mobile/v1/ 起算。
 */
export async function canonicalString(method: string, path: string, query: string, ts: number,
  nonce: string, bodyBytes: Uint8Array): Promise<string> {
  const digest: string = await sha256Hex(bodyBytes);
  return ['v2', method.toUpperCase(), path, query, String(ts), nonce, digest].join('\n');
}

/** X-Dsh-Sig 的值：HMAC-SHA256(sig 密钥, 规范串) 后 base64url。 */
export async function signRequest(sigKey: Uint8Array, canonical: string): Promise<string> {
  const mac: Uint8Array = await hmacSha256(sigKey, utf8Encode(canonical));
  return b64urlEncode(mac);
}
