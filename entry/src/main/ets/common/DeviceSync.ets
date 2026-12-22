/**
 * 换机同步文本（type = dsh-device-sync）的生成与解析（1.1.1 抽成纯函数，便于单测）。
 *
 * 只迁移偏好：主题、通知开关、语言、宿主名称（及实例号，仅用于显示「需要重新配对哪台」），收藏只带条数。
 * 不迁移配对与凭据——新手机仍需扫电脑上的配对码。
 *
 * 格式 v2（与安卓 1.1.6 一致，去掉 1.1.0 起与 prefs 重复的顶层字段）：
 *   { type: 'dsh-device-sync', v: 2, prefs: { theme, notify: boolean, lang }, hosts: [{ name, instanceId }], favorites: n }
 * 解析兼容旧格式：v1 的顶层 theme / notify('1'|'0') / hostName / instanceId / favoritesCount、
 * 安卓旧版嵌套 prefs，以及只有扁平字段的鸿蒙早期版本。
 */

export const DEVICE_SYNC_TYPE: string = 'dsh-device-sync';
export const DEVICE_SYNC_VERSION: number = 2;

export interface SyncHost {
  name: string;
  instanceId: string;
}

export interface SyncPrefs {
  /** system | light | dark；空 = 文本里没有或不认识。 */
  theme: string;
  /** '1' | '0'；空 = 没有。 */
  notify: string;
  /** 原样的语言值（zh / en / system / zh-CN 等）；空 = 没有。 */
  lang: string;
  hosts: SyncHost[];
  favorites: number;
}

function str(v: Object | undefined | null): string {
  return typeof v === 'string' ? v as string : '';
}

function num(v: Object | undefined | null): number {
  return typeof v === 'number' ? v as number : -1;
}

export function buildDeviceSync(theme: string, notifyOn: boolean, lang: string, hosts: SyncHost[],
  favorites: number): Record<string, Object> {
  const prefs: Record<string, Object> = { 'theme': theme, 'notify': notifyOn, 'lang': lang };
  const rows: Record<string, Object>[] = [];
  for (const h of hosts) {
    if (h.name || h.instanceId) {
      const row: Record<string, Object> = { 'name': h.name, 'instanceId': h.instanceId };
      rows.push(row);
    }
  }
  const o: Record<string, Object> = {
    'type': DEVICE_SYNC_TYPE, 'v': DEVICE_SYNC_VERSION, 'prefs': prefs, 'hosts': rows, 'favorites': favorites
  };
  return o;
}

/** 文本是不是换机同步码（JSON 且 type = dsh-device-sync）。 */
export function isDeviceSyncText(raw: string): boolean {
  const t: string = raw.trim();
  if (!t.startsWith('{')) {
    return false;
  }
  try {
    const o: Record<string, Object> = JSON.parse(t) as Record<string, Object>;
    return o !== null && typeof o === 'object' && o['type'] === DEVICE_SYNC_TYPE;
  } catch (e) {
    return false;
  }
}

/** 解析（新旧格式都认）。 */
export function parseDeviceSync(o: Record<string, Object>): SyncPrefs {
  const p: Record<string, Object> =
    (o['prefs'] !== undefined && o['prefs'] !== null && typeof o['prefs'] === 'object') ?
      o['prefs'] as Record<string, Object> : {};
  let theme: string = str(p['theme']) ? str(p['theme']) : str(o['theme']);
  if (theme === 'dynamic') {
    theme = 'system';
  }
  if (theme !== 'system' && theme !== 'light' && theme !== 'dark') {
    theme = '';
  }
  const nr: Object | undefined = p['notify'] !== undefined ? p['notify'] : o['notify'];
  let notify: string = '';
  if (typeof nr === 'boolean') {
    notify = (nr as boolean) ? '1' : '0';
  } else if (typeof nr === 'string' && ((nr as string) === '1' || (nr as string) === '0')) {
    notify = nr as string;
  }
  const lang: string = str(p['lang']) ? str(p['lang']) : str(o['lang']);
  const hosts: SyncHost[] = [];
  if (Array.isArray(o['hosts'])) {
    for (const h of o['hosts'] as Object[]) {
      if (h !== null && typeof h === 'object') {
        const row: Record<string, Object> = h as Record<string, Object>;
        const sh: SyncHost = { name: str(row['name']), instanceId: str(row['instanceId']) };
        if (sh.name || sh.instanceId) {
          hosts.push(sh);
        }
      }
    }
  }
  if (hosts.length === 0 && (str(o['hostName']) || str(o['instanceId']))) {
    const sh: SyncHost = { name: str(o['hostName']), instanceId: str(o['instanceId']) };
    hosts.push(sh);
  }
  let favorites: number = num(o['favorites']);
  if (favorites < 0) {
    favorites = num(o['favoritesCount']);
  }
  const r: SyncPrefs = { theme: theme, notify: notify, lang: lang, hosts: hosts, favorites: favorites < 0 ? 0 : favorites };
  return r;
}

/** 导入结果里给人看的宿主名（没有名字时用实例号前 12 位）。 */
export function syncHostLabels(p: SyncPrefs): string[] {
  return p.hosts.map((h: SyncHost) => h.name ? h.name : h.instanceId.substring(0, 12)).filter((s: string) => s !== '');
}
