/**
 * 本地持久化（preferences）：设备身份 + 已配对宿主的会话记录。
 *
 * 存的东西都是长期凭据（deviceKey、T1 凭据），与官方 App 的口径一致存本机应用
 * 沙箱内的 preferences，不落明文文件、不进日志。
 * TODO(二期): 有条件时迁到 HUKS 托管的密钥库；当前先与官方 App 对齐（本机存储）。
 */
import preferences from '@ohos.data.preferences';
import common from '@ohos.app.ability.common';
import { DeviceIdentity, HostSession, WorkspaceRef } from './Models';
import { b64urlEncode, hexEncode } from './Bytes';
import { randomBytes } from './E2ee';

const STORE_NAME: string = 'dsh_store';
const KEY_DEVICE_IDENTITY: string = 'device_identity';
const KEY_HOST_SESSION: string = 'host_session';

async function prefs(context: common.Context): Promise<preferences.Preferences> {
  return await preferences.getPreferences(context, STORE_NAME);
}

async function getJson<T>(context: common.Context, key: string): Promise<T | null> {
  const p: preferences.Preferences = await prefs(context);
  const raw: preferences.ValueType = await p.get(key, '');
  if (typeof raw !== 'string' || raw === '') {
    return null;
  }
  try {
    return JSON.parse(raw) as T;
  } catch (e) {
    return null;
  }
}

async function putJson(context: common.Context, key: string, value: Object): Promise<void> {
  const p: preferences.Preferences = await prefs(context);
  await p.put(key, JSON.stringify(value));
  await p.flush();
}

/**
 * 设备身份：首次调用时生成并落盘，之后恒定。
 *  - deviceKey：32 字节随机数 → 43 字符 base64url（契约 §1.6 的形状约束）。
 *  - keyId：8 字节随机数 → 16 位小写 hex。
 *    契约只规定形状与「宿主按 keyId 找 deviceKey」，没规定 keyId 必须由 deviceKey
 *    派生（测试向量里的 keyId 是独立给定值），故这里独立随机生成、成对落盘。
 */
export async function loadOrCreateDeviceIdentity(context: common.Context,
  deviceName: string): Promise<DeviceIdentity> {
  const existing: DeviceIdentity | null = await getJson<DeviceIdentity>(context, KEY_DEVICE_IDENTITY);
  if (existing && /^[A-Za-z0-9_-]{43}$/.test(existing.deviceKey) && /^[0-9a-f]{16}$/.test(existing.keyId)) {
    return existing;
  }
  const identity: DeviceIdentity = {
    deviceKey: b64urlEncode(randomBytes(32)),
    keyId: hexEncode(randomBytes(8)),
    deviceName: deviceName
  };
  await putJson(context, KEY_DEVICE_IDENTITY, identity);
  return identity;
}

export async function loadHostSession(context: common.Context): Promise<HostSession | null> {
  return await getJson<HostSession>(context, KEY_HOST_SESSION);
}

export async function saveHostSession(context: common.Context, session: HostSession): Promise<void> {
  await putJson(context, KEY_HOST_SESSION, session);
}

/** 解绑/凭据被吊销时清掉宿主会话（设备身份保留，重扫码时还是同一台设备）。 */
export async function clearHostSession(context: common.Context): Promise<void> {
  const p: preferences.Preferences = await prefs(context);
  await p.delete(KEY_HOST_SESSION);
  await p.flush();
}

/* ── 应用本地设置（外观、通知等，与宿主无关的 App 偏好） ───────────────── */

const KEY_SETTING_PREFIX: string = 'setting_';

/** 读一项本地设置（字符串）；没有时回默认值。 */
export async function getSetting(context: common.Context, key: string, fallback: string): Promise<string> {
  const p: preferences.Preferences = await prefs(context);
  const raw: preferences.ValueType = await p.get(KEY_SETTING_PREFIX + key, fallback);
  return typeof raw === 'string' ? raw : fallback;
}

/** 写一项本地设置（字符串）。 */
export async function putSetting(context: common.Context, key: string, value: string): Promise<void> {
  const p: preferences.Preferences = await prefs(context);
  await p.put(KEY_SETTING_PREFIX + key, value);
  await p.flush();
}

/* ── 当前工作区（本机偏好：新建会话默认在这里开；Git 页默认打开它） ─────── */

const KEY_CURRENT_WORKSPACE: string = 'current_workspace';

export async function getCurrentWorkspace(context: common.Context): Promise<WorkspaceRef | null> {
  return await getJson<WorkspaceRef>(context, KEY_CURRENT_WORKSPACE);
}

export async function setCurrentWorkspace(context: common.Context, ref: WorkspaceRef | null): Promise<void> {
  if (ref === null) {
    const p: preferences.Preferences = await prefs(context);
    await p.delete(KEY_CURRENT_WORKSPACE);
    await p.flush();
    return;
  }
  await putJson(context, KEY_CURRENT_WORKSPACE, ref);
}
