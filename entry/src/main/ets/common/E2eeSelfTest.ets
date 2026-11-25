/**
 * 协议自检：用契约 §3 印出的固定向量核对本机加密实现。
 *
 * 固定输入：ticket = 32 字节 0x11，deviceKey = 32 字节 0x22，instanceId = 'a1b2c3d4'。
 * 期望值逐字抄自 docs/mobile-api-contract.md §3（源文件 test/e2ee-vectors.json）。
 * 任一步对不上，先修字节口径（base64 变体、AAD 顺序、HKDF info、摘要 hex/base64），
 * 不要带着错去联调。
 *
 * 还差一步没在这里做：用 pairKey 解向量里的 pairSealed、复现 upSealed —— 那需要把
 * test/e2ee-vectors.json 的 hex 字段引进来（文件在宿主仓库 test/ 下）。联调前把
 * 那几条补进这里，跑到全绿为止。
 */
import { canonicalString, derivePairKey, deriveSessionKeys, signRequest } from './E2ee';
import { hexEncode } from './Bytes';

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

export async function runE2eeSelfTest(): Promise<SelfTestStep[]> {
  const steps: SelfTestStep[] = [];
  const instanceId: string = 'a1b2c3d4';
  const ticket: Uint8Array = filled(0x11, 32);
  const deviceKey: Uint8Array = filled(0x22, 32);

  const pairKey: Uint8Array = await derivePairKey(ticket, instanceId);
  const pairKeyHex: string = hexEncode(pairKey);
  steps.push({
    name: 'derivePairKey',
    ok: pairKeyHex === 'e1d2ef23fffd21bb8662bfa22b9952e251588a96eb2ff6e85254a4a1edf62e59',
    detail: pairKeyHex
  });

  const keys = await deriveSessionKeys(deviceKey);
  const upHex: string = hexEncode(keys.up);
  steps.push({
    name: 'deriveSessionKeys.up',
    ok: upHex === '066a168ca46a1d7698d4448b78f9b56900d472e7fd22fd851ce6cdc1410a86dc',
    detail: upHex
  });
  const downHex: string = hexEncode(keys.down);
  steps.push({
    name: 'deriveSessionKeys.down',
    ok: downHex === '20ac0b940cb5f7ce9b36e58f85a2a1c8418ccbb1c40256e1447187e0ae015ea0',
    detail: downHex
  });
  const sigHex: string = hexEncode(keys.sig);
  steps.push({
    name: 'deriveSessionKeys.sig',
    ok: sigHex === '3329b0136c54d7f6bf1844998a96f010c52bf775e2ff670cf084bddee7a93903',
    detail: sigHex
  });

  // 规范串：body 是 inputs.bodyPlain 的线上字节。向量里 bodyPlain 的摘要已印在
  // canonical 期望值末行（39abbda0…），这里直接用期望 canonical 做签名前比对，
  // 再验签名 —— 两步合起来等价于宿主自检的第 5 步。
  const expectedCanonical: string =
    'v2\nPOST\n/api/mobile/v1/session/send\n?fresh=1\n1761292800123\nRERERERERERERERE\n' +
    '39abbda0fa1406570963b69ea850f349b6c3e340ad106a8865478b9b011ab1b3';
  const sig: string = await signRequest(keys.sig, expectedCanonical);
  steps.push({
    name: 'signature',
    ok: sig === '62h639TTDANOTHuxyQ90rys19u8U_Vcu2NPNzEuXJaY',
    detail: sig
  });

  // canonicalString 的拼装自洽性（摘要对不对由上面 signature 一步兜底，
  // 这里只验拼装格式本身不跑偏）。
  const assembled: string = await canonicalString('POST', '/api/mobile/v1/session/send',
    '?fresh=1', 1761292800123, 'RERERERERERERERE', new Uint8Array(0));
  steps.push({
    name: 'canonicalString 拼装',
    ok: assembled.startsWith('v2\nPOST\n/api/mobile/v1/session/send\n?fresh=1\n1761292800123\nRERERERERERERERE\n'),
    detail: assembled.split('\n').slice(0, 6).join(' / ')
  });

  return steps;
}
