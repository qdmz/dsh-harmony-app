/**
 * 隐私政策同意状态（1.0.10）。
 *
 * 首次启动（或政策版本升级）时，Index 先展示隐私要点弹窗；同意前不进入
 * 配对/会话页、不申请相机/麦克风/生物识别等敏感权限，ApprovalHub 也不
 * 联网轮询、不生成设备身份。同意状态以「政策版本:时间戳」持久化在本机
 * preferences（Store 的 setting_ 前缀），政策大改时升 PRIVACY_POLICY_VERSION
 * 即可重新征求同意。完整政策见 docs/privacy-policy.md（中英，与安卓共用口径）。
 */
import common from '@ohos.app.ability.common';
import { getSetting, putSetting } from './Store';

export const PRIVACY_POLICY_VERSION: string = '2026-12-23';
export const PRIVACY_POLICY_URL: string =
  'https://github.com/qdmz/dsh-harmony-app/blob/main/docs/privacy-policy.md';

const SETTING_PRIVACY_CONSENT: string = 'privacy_consent';

export async function hasPrivacyConsent(context: common.Context): Promise<boolean> {
  const v: string = await getSetting(context, SETTING_PRIVACY_CONSENT, '');
  return v.startsWith(PRIVACY_POLICY_VERSION + ':');
}

export async function recordPrivacyConsent(context: common.Context): Promise<void> {
  await putSetting(context, SETTING_PRIVACY_CONSENT,
    PRIVACY_POLICY_VERSION + ':' + String(Date.now()));
}
