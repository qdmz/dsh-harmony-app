/**
 * 页面共用：从本地存储取出当前宿主的配对记录与设备身份，组一个 ApiClient。
 * 多宿主下 loadHostSession 返回当前宿主，所以经这里打开的页面天然跟随切换；
 * 没配对任何宿主时返回 null，由调用页决定跳回配对页。
 * client 回调 saveHostSession 只 upsert 该条、不动当前指针，
 * 后台旧 client 的迟到回调不会把当前宿主切回去，也不会复活已删除的宿主。
 */
import common from '@ohos.app.ability.common';
import { T } from './I18n';
import i18n from '@ohos.i18n';
import { ApiClient } from './ApiClient';
import { DeviceIdentity, HostSession } from './Models';
import { loadHostSession, loadOrCreateDeviceIdentity, saveHostSession } from './Store';

export async function openClient(ctx: common.UIAbilityContext): Promise<ApiClient | null> {
  const session: HostSession | null = await loadHostSession(ctx);
  if (!session) {
    return null;
  }
  const identity: DeviceIdentity = await loadOrCreateDeviceIdentity(ctx, T('device_name_harmonyos_phone'));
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
