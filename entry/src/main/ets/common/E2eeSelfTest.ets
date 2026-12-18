/**
 * 协议自检：逐原语分步 + 宿主测试向量（test/e2ee-vectors.json）全量校验。
 *
 * 2026-11-27 真机教训：旧版自检第一步抛错就只剩一句原生错误信息，看不出死在
 * 哪个原语、哪种调用形状。这版分两层、每步独立 try/catch、永不整场抛错：
 *  1. raw 探针：直接用与 E2ee.ets 完全相同的算法串创建各对象（Cipher/Mac/Md/
 *     Kdf/SymKeyGenerator/Random），专抓 "create … obj failed" 这类创建期错误。
 *  2. 向量校验：HKDF 派生、SHA256、HMAC 签名、AES-GCM 封/解（pair/up/down/
 *     params 四条密封全部与宿主向量逐字节比对），专抓字节口径错误。
 *
 * 任一步失败，detail 里带错误 message 原文与实际值，先修再联调。
 *
 * 2026-11-30 真机自检定位：HKDF 全通，失败从 raw.createMac 起，实际值
 * "create C obj failed"——老模块 '@ohos.security.cryptoFramework' 在该机
 * 创建 Mac/Cipher 原生对象失败。本版按 Wu 批准把 createMac/createCipher
 * 两颗 raw 探针改走 Kit 引用 '@kit.CryptoArchitectureKit'，并加两步 Kit
 * 功能校验（HMAC 签名、GCM 封 pair，均比对宿主向量）。2026-12-14 合并
 * parity 后 E2ee.ets 本体已切 Kit，本自检全部探针与向量校验统一走 Kit，
 * 不再保留老模块引用；真机跑绿即证明配对加密路径可用。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import {
  canonicalString, derivePairKey, deriveSessionKeys, downAad, open, pairAad, paramsAad,
  sealWithNonce, sha256Hex, signRequest, upAad
} from './E2ee';
import { b64Encode, b64urlEncode, concatBytes, hexDecode, hexEncode, utf8Decode, utf8Encode } from './Bytes';
import { T, TF } from './I18n';

function blobOf(data: Uint8Array): cryptoFramework.DataBlob {
  const b: cryptoFramework.DataBlob = { data: data };
  return b;
}

/** GCM 加密模式的 authTag 占位：鸿蒙要求 16 字节，0 字节会让 init 报 build context for init failed。 */
function tagPlaceholder(): cryptoFramework.DataBlob {
  return blobOf(new Uint8Array(16));
}

export interface SelfTestStep {
  name: string;
  ok: boolean;
  detail: string;
}

function filled(byte: number, len: number): Uint8Array {
  const out: Uint8Array = new Uint8Array(len);
  out.fill(byte);
  return out;
}

function errDetail(e: Object): string {
  return T('error_3') + (e as Error).message;
}

async function step(name: string, run: () => Promise<string>): Promise<SelfTestStep> {
  try {
    const detail: string = await run();
    return { name: name, ok: true, detail: detail };
  } catch (e) {
    return { name: name, ok: false, detail: errDetail(e as Object) };
  }
}

export async function runE2eeSelfTest(): Promise<SelfTestStep[]> {
  const steps: SelfTestStep[] = [];
  const instanceId: string = 'a1b2c3d4';
  const ticket: Uint8Array = filled(0x11, 32);
  const deviceKey: Uint8Array = filled(0x22, 32);
  const pairNonce: Uint8Array = filled(0x33, 12);
  const bodyNonce: Uint8Array = filled(0x44, 12);
  const downNonce: Uint8Array = filled(0x55, 12);
  const paramsNonce: Uint8Array = filled(0x66, 12);
  const bodyNonceB64url: string = b64urlEncode(bodyNonce);
  const path: string = '/api/mobile/v1/session/send';
  const ts: number = 1761292800123;

  /* ── 第 1 层：raw 对象创建探针（与 E2ee.ets 相同的算法串） ── */

  steps.push(await step('raw.createRandom', async () => {
    const rnd = cryptoFramework.createRandom();
    const out = rnd.generateRandomSync(16);
    if (out.data.length !== 16) {
      throw new Error('random length ' + out.data.length);
    }
    return 'ok';
  }));

  steps.push(await step('raw.createSymKeyGenerator AES256 convertKey', async () => {
    const gen = cryptoFramework.createSymKeyGenerator('AES256');
    await gen.convertKey({ data: deviceKey });
    return 'ok';
  }));

  steps.push(await step('raw.createSymKeyGenerator HMAC convertKey', async () => {
    const gen = cryptoFramework.createSymKeyGenerator('HMAC');
    await gen.convertKey({ data: deviceKey });
    return 'ok';
  }));

  steps.push(await step('raw.createCipher AES256|GCM|NoPadding (Kit)', async () => {
    cryptoFramework.createCipher('AES256|GCM|NoPadding');
    return 'ok';
  }));

  steps.push(await step('raw.createMac SHA256 (Kit)', async () => {
    cryptoFramework.createMac('SHA256');
    return 'ok';
  }));

  steps.push(await step('raw.createMd SHA256', async () => {
    cryptoFramework.createMd('SHA256');
    return 'ok';
  }));

  steps.push(await step('raw.createKdf HKDF|SHA256|EXTRACT_AND_EXPAND', async () => {
    cryptoFramework.createKdf('HKDF|SHA256|EXTRACT_AND_EXPAND');
    return 'ok';
  }));

  /* ── 第 2 层：向量校验 ── */

  let pairKey: Uint8Array = new Uint8Array(0);
  steps.push(await step('hkdf.derivePairKey', async () => {
    pairKey = await derivePairKey(ticket, instanceId);
    const hex: string = hexEncode(pairKey);
    const expected: string = 'e1d2ef23fffd21bb8662bfa22b9952e251588a96eb2ff6e85254a4a1edf62e59';
    if (hex !== expected) {
      throw new Error(TF('expected_got', expected, hex));
    }
    return hex;
  }));

  let up: Uint8Array = new Uint8Array(0);
  let down: Uint8Array = new Uint8Array(0);
  let sig: Uint8Array = new Uint8Array(0);
  steps.push(await step('hkdf.deriveSessionKeys', async () => {
    const keys = await deriveSessionKeys(deviceKey);
    up = keys.up;
    down = keys.down;
    sig = keys.sig;
    const bad: string[] = [];
    if (hexEncode(up) !== '066a168ca46a1d7698d4448b78f9b56900d472e7fd22fd851ce6cdc1410a86dc') {
      bad.push('up=' + hexEncode(up));
    }
    if (hexEncode(down) !== '20ac0b940cb5f7ce9b36e58f85a2a1c8418ccbb1c40256e1447187e0ae015ea0') {
      bad.push('down=' + hexEncode(down));
    }
    if (hexEncode(sig) !== '3329b0136c54d7f6bf1844998a96f010c52bf775e2ff670cf084bddee7a93903') {
      bad.push('sig=' + hexEncode(sig));
    }
    if (bad.length > 0) {
      throw new Error(T('mismatch') + bad.join(' '));
    }
    return T('up_down_sig_all_correct');
  }));

  steps.push(await step('md.sha256(abc)', async () => {
    const hex: string = await sha256Hex(utf8Encode('abc'));
    const expected: string = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    if (hex !== expected) {
      throw new Error(TF('expected_got', expected, hex));
    }
    return hex;
  }));

  const expectedCanonical: string =
    'v2\nPOST\n/api/mobile/v1/session/send\n?fresh=1\n1761292800123\nRERERERERERERERE\n' +
    '39abbda0fa1406570963b69ea850f349b6c3e340ad106a8865478b9b011ab1b3';

  steps.push(await step('mac.signRequest', async () => {
    const s: string = await signRequest(sig, expectedCanonical);
    const expected: string = '62h639TTDANOTHuxyQ90rys19u8U_Vcu2NPNzEuXJaY';
    if (s !== expected) {
      throw new Error(TF('expected_got', expected, s));
    }
    return s;
  }));

  /* 功能校验：与 E2ee.ets 的 hmacSha256 完全相同的调用形状。 */
  steps.push(await step('kit.mac.signRequest', async () => {
    const gen = cryptoFramework.createSymKeyGenerator('HMAC');
    const symKey = await gen.convertKey({ data: sig });
    const mac = cryptoFramework.createMac('SHA256');
    await mac.init(symKey);
    await mac.update({ data: utf8Encode(expectedCanonical) });
    const out = await mac.doFinal();
    const s: string = b64urlEncode(out.data);
    const expected: string = '62h639TTDANOTHuxyQ90rys19u8U_Vcu2NPNzEuXJaY';
    if (s !== expected) {
      throw new Error(TF('expected_got', expected, s));
    }
    return s;
  }));

  const pairPlain: string =
    `{"deviceKey":"${b64urlEncode(deviceKey)}","keyId":"0011223344556677",` +
    '"device":{"name":"iPhone","platform":"ios"}}';
  const pairSealedHex: string =
    '3333333333333333333333332e5df2fd321e26a782502236d93f117f235ceb9c51546018e7290c8d96fa5e9edafb1eaf5d562b2c43b96ba02b04cd8a0f65ee423391a9f90c41af83684fc646aed4b35a70bbdcc038b275d8e94d88c1dbe55d4c7ad60e5d37f6cff7b3933de2efb166d6d75a74c4d5ad6e8d3ab68c6f1dce3375d5bf0b28da49d33436e964424de9facef1a2576b46677bf1e55e7fc0d84f';

  steps.push(await step('gcm.seal pair', async () => {
    const sealed: Uint8Array = await sealWithNonce(pairKey, pairNonce, utf8Encode(pairPlain), pairAad(instanceId));
    const hex: string = hexEncode(sealed);
    if (hex !== pairSealedHex) {
      throw new Error(TF('expected_got', pairSealedHex, hex));
    }
    return hex;
  }));

  /*
   * 功能校验：与 E2ee.ets 的 gcmEncrypt 逐行相同的调用形状。
   * 1.0.6 修复：1.0.4 合并时这一步留着旧写法（algName 'GCM' + 0 字节 authTag + doFinal(明文)），
   * 鸿蒙 GCM 加密模式 init 要求 authTag 给 16 字节占位，于是真机报
   * 「build context for init failed!」。业务代码（gcmEncrypt）早已是正确写法，不受影响。
   */
  const gcmIv: cryptoFramework.DataBlob = blobOf(pairNonce);
  const gcmAad: cryptoFramework.DataBlob = blobOf(utf8Encode(pairAad(instanceId)));
  const emptyTag: cryptoFramework.DataBlob = blobOf(new Uint8Array(0));

  steps.push(await step('kit.gcm.seal pair', async () => {
    const gen = cryptoFramework.createSymKeyGenerator('AES256');
    const symKey = await gen.convertKey({ data: pairKey });
    const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const params: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: gcmIv,
      aad: gcmAad,
      authTag: tagPlaceholder()
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
    const plain: Uint8Array = utf8Encode(pairPlain);
    const ct = await cipher.update({ data: plain });
    const fin = await cipher.doFinal(null);
    const ctBytes: Uint8Array = ct && ct.data ? ct.data : new Uint8Array(0);
    const finBytes: Uint8Array = fin && fin.data ? fin.data : new Uint8Array(0);
    const sealed: Uint8Array = concatBytes(pairNonce, concatBytes(ctBytes, finBytes));
    const hex: string = hexEncode(sealed);
    if (hex !== pairSealedHex) {
      throw new Error(TF('expected_got_update_dofinal', pairSealedHex, hex, ctBytes.length, finBytes.length));
    }
    return hex;
  }));

  /*
   * 1.0.6 新增：专测 GCM 加密 init 的参数形状（真机 1.0.5 的那条失败）。
   * 正确形状（GcmParamsSpec + 12 字节 iv + 16 字节 authTag 占位）必须 init 成功；
   * 旧形状（0 字节 authTag）在鸿蒙上应当 init 失败——若该机也接受，只作说明不算失败。
   */
  steps.push(await step('kit.gcm.init encrypt params', async () => {
    const gen = cryptoFramework.createSymKeyGenerator('AES256');
    const symKey = await gen.convertKey({ data: pairKey });
    const good = cryptoFramework.createCipher('AES256|GCM|NoPadding');
    const goodParams: cryptoFramework.GcmParamsSpec = {
      algName: 'GcmParamsSpec',
      iv: gcmIv,
      aad: gcmAad,
      authTag: tagPlaceholder()
    };
    await good.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, goodParams);
    let legacy: string = '';
    try {
      const bad = cryptoFramework.createCipher('AES256|GCM|NoPadding');
      const badParams: cryptoFramework.GcmParamsSpec = {
        algName: 'GCM',
        iv: gcmIv,
        aad: gcmAad,
        authTag: emptyTag
      };
      await bad.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, badParams);
      legacy = T('this_device_also_accepts_a_0_byte');
    } catch (e) {
      legacy = T('n_0_byte_authtag_rejected_as_expected') + ((e as Error).message || String(e));
    }
    return T('n_16_byte_authtag_placeholder_init') + legacy;
  }));

  /* 1.0.6 新增：空明文（不调 update，只 doFinal(null)）封 / 解往返，覆盖「空数据不 update」分支。 */
  steps.push(await step('gcm.seal/open empty', async () => {
    const sealed: Uint8Array = await sealWithNonce(up, bodyNonce, new Uint8Array(0), upAad('GET', path));
    if (sealed.length !== 12 + 16) {
      throw new Error(TF('empty_plaintext_ciphertext_length', sealed.length));
    }
    const back: Uint8Array = await open(up, sealed, upAad('GET', path));
    if (back.length !== 0) {
      throw new Error(TF('decrypted_bytes_expected_0', back.length));
    }
    return hexEncode(sealed);
  }));

  steps.push(await step('gcm.open pair', async () => {
    const plain: Uint8Array = await open(pairKey, hexDecode(pairSealedHex), pairAad(instanceId));
    const text: string = utf8Decode(plain);
    if (text !== pairPlain) {
      throw new Error(T('decrypted_plaintext_mismatch') + text);
    }
    return text;
  }));

  steps.push(await step('gcm.seal up', async () => {
    const bodyPlain: string = T('sessionid_abc_text_hello_world');
    const sealed: Uint8Array = await sealWithNonce(up, bodyNonce, utf8Encode(bodyPlain), upAad('POST', path));
    const hex: string = hexEncode(sealed);
    const expected: string =
      '4444444444444444444444442c60dda80d79ab35be54e3fce408c2d2f188551547c7da64f3b6b065a6767706dc085a1f84b256933efad1bc56c19364301dd52991b3294acddc46b5';
    if (hex !== expected) {
      throw new Error(TF('expected_got', expected, hex));
    }
    return hex;
  }));

  steps.push(await step('gcm.seal down', async () => {
    const respPlain: string = '{"ok":true,"data":{"received":1}}';
    const sealed: Uint8Array =
      await sealWithNonce(down, downNonce, utf8Encode(respPlain), downAad('POST', path, ts, bodyNonceB64url));
    const hex: string = hexEncode(sealed);
    const expected: string =
      '5555555555555555555555557e046fddeef74bc5bd046454412b5e4a406d3e12c816c01f7b5154d2cba62e8396a590364a4e1837782605a624252d5243';
    if (hex !== expected) {
      throw new Error(TF('expected_got', expected, hex));
    }
    return hex;
  }));

  steps.push(await step('gcm.seal params', async () => {
    const paramsPlain: string = T('path_users_x_project_query_log');
    const sealed: Uint8Array =
      await sealWithNonce(up, paramsNonce, utf8Encode(paramsPlain), paramsAad(ts, bodyNonceB64url));
    const hex: string = hexEncode(sealed);
    const expected: string =
      '666666666666666666666666ee1c241b9c9ce7ed8279fdf2087dbce391c5fe4b71e04a02147c44a8b39523c2ec1afacf194036bf275400d71a9c0b27775854611268fa524b000be5';
    if (hex !== expected) {
      throw new Error(TF('expected_got', expected, hex));
    }
    return hex;
  }));

  steps.push(await step('canonicalString', async () => {
    const upSealedBytes: Uint8Array = hexDecode(
      '4444444444444444444444442c60dda80d79ab35be54e3fce408c2d2f188551547c7da64f3b6b065a6767706dc085a1f84b256933efad1bc56c19364301dd52991b3294acddc46b5');
    const body: string = `{"v":2,"c":"${b64Encode(upSealedBytes)}"}`;
    const assembled: string =
      await canonicalString('POST', path, '?fresh=1', ts, bodyNonceB64url, utf8Encode(body));
    if (assembled !== expectedCanonical) {
      throw new Error(T('expected') + expectedCanonical + T('got') + assembled);
    }
    return assembled;
  }));

  return steps;
}
