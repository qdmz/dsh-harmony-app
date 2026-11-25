/**
 * 字节 / 编码工具：base64、base64url、hex、UTF-8。
 *
 * 契约里编码用得很死，写错一个变体整条链路就解不开（见契约 §3「关键编码陷阱」）：
 *  - 票据 ticket、deviceKey、X-Dsh-Nonce、X-Dsh-Sig、响应信封的 n：base64url；
 *  - 配对 sealed、请求信封 c、X-Dsh-Params：标准 base64；
 *  - 签名规范串里的 body 摘要：小写 hex，不是 base64。
 * 这里把两套 base64 分开命名，调用处不许混用。
 */
import { util } from '@kit.ArkTS';

const B64_STD: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const B64_URL: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

function encodeWith(bytes: Uint8Array, alphabet: string, pad: boolean): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0: number = bytes[i];
    const has1: boolean = i + 1 < bytes.length;
    const has2: boolean = i + 2 < bytes.length;
    const b1: number = has1 ? bytes[i + 1] : 0;
    const b2: number = has2 ? bytes[i + 2] : 0;
    out += alphabet.charAt(b0 >> 2);
    out += alphabet.charAt(((b0 & 0x03) << 4) | (b1 >> 4));
    if (has1) {
      out += alphabet.charAt(((b1 & 0x0f) << 2) | (b2 >> 6));
    } else if (pad) {
      out += '=';
    }
    if (has2) {
      out += alphabet.charAt(b2 & 0x3f);
    } else if (pad) {
      out += '=';
    }
  }
  return out;
}

function decodeWith(text: string, alphabet: string): Uint8Array {
  // 与宿主 e2ee.js 同口径：先按字符集挡一道，畸形串直接抛错，
  // 不要静默解成一段字节、最后伪装成「认证标签不过」。
  const clean: string = text.replace(/=+$/, '');
  const rev: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < alphabet.length; i++) {
    rev.set(alphabet.charAt(i), i);
  }
  for (let i = 0; i < clean.length; i++) {
    if (!rev.has(clean.charAt(i))) {
      throw new Error('bad base64 input');
    }
  }
  const out: number[] = [];
  for (let i = 0; i < clean.length; i += 4) {
    const c0: number = rev.get(clean.charAt(i)) as number;
    const c1: number = i + 1 < clean.length ? (rev.get(clean.charAt(i + 1)) as number) : 0;
    const c2: number = i + 2 < clean.length ? (rev.get(clean.charAt(i + 2)) as number) : 0;
    const c3: number = i + 3 < clean.length ? (rev.get(clean.charAt(i + 3)) as number) : 0;
    out.push((c0 << 2) | (c1 >> 4));
    if (i + 2 < clean.length) {
      out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
    }
    if (i + 3 < clean.length) {
      out.push(((c2 & 0x03) << 6) | c3);
    }
  }
  return new Uint8Array(out);
}

/** 标准 base64（带 = 填充）：配对 sealed、请求信封 c、X-Dsh-Params 用。 */
export function b64Encode(bytes: Uint8Array): string {
  return encodeWith(bytes, B64_STD, true);
}

export function b64Decode(text: string): Uint8Array {
  return decodeWith(text, B64_STD);
}

/** base64url（不带填充）：ticket、deviceKey、nonce、sig、响应信封 n 用。 */
export function b64urlEncode(bytes: Uint8Array): string {
  return encodeWith(bytes, B64_URL, false);
}

export function b64urlDecode(text: string): Uint8Array {
  return decodeWith(text, B64_URL);
}

export function hexEncode(bytes: Uint8Array): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

export function hexDecode(text: string): Uint8Array {
  if (text.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(text)) {
    throw new Error('bad hex input');
  }
  const out: Uint8Array = new Uint8Array(text.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(text.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function utf8Encode(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

export function utf8Decode(bytes: Uint8Array): string {
  return new util.TextDecoder().decodeToString(bytes);
}

export function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

/** 恒定时间比较（凭据/签名校验本地侧用，避免顺手写出早退比较）。 */
export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) {
    return false;
  }
  let diff: number = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}
