/**
 * 页面共用：从本地存储取出配对记录与设备身份，组一个 ApiClient。
 * 没配对时返回 null，由调用页决定跳回配对页。
 */
import common from '@ohos.app.ability.common';
import i18n from '@ohos.i18n';
import { ApiClient } from './ApiClient';
import { DeviceIdentity, HostSession } from './Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from './Store';

export async function openClient(ctx: common.UIAbilityContext): Promise<ApiClient | null> {
  const session: HostSession | null = await loadHostSession(ctx);
  if (!session) {
    return null;
  }
  const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, 'HarmonyOS 手机');
  return new ApiClient(ctx, session, identity, (s: HostSession) => {
    void saveHostSession(ctx, s);
  });
}

/** 本机时区 IANA 名（定时任务 cron / daily 需要）；取不到回落 Asia/Shanghai。 */
export function localTimeZone(): string {
  try {
    const id: string = i18n.getTimeZone().getID();
    return id ? id : 'Asia/Shanghai';
  } catch (e) {
    return 'Asia/Shanghai';
  }
}
