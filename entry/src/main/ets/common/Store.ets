/**
 * 本地持久化（preferences）：设备身份 + 已配对宿主的会话记录（多宿主）。
 *
 * 存的东西都是长期凭据（deviceKey、T1 凭据），与官方 App 的口径一致存本机应用
 * 沙箱内的 preferences，不落明文文件、不进日志。
 * TODO(二期): 有条件时迁到 HUKS 托管的密钥库；当前先与官方 App 对齐（本机存储）。
 *
 * 多宿主（1.0.5）：
 *  - `host_sessions`：HostSession 数组（配对顺序即列表顺序）；
 *  - `current_host_id`：当前宿主的 instanceId 指针；
 *  - 旧版单条 `host_session` 在首次读取时自动迁移为数组首条并设为当前，
 *    已配对不丢；迁移后删旧键。旧键若在迁移后又出现（旧版本回写），
 *    按 instanceId 并入数组（不重复、不抢当前指针）。
 *  - loadHostSession() 语义不变：返回当前宿主，调用面不用改。
 *  - 所有宿主读写串行化（模块内 promise 链）：ApiClient 回调、切换、删除
 *    并发时不互相覆盖，也不会把刚删掉的宿主写回来。
 */
import preferences from '@ohos.data.preferences';
import common from '@ohos.app.ability.common';
import { DeviceIdentity, HostSession, WorkspaceRef } from './Models';
import { b64urlEncode, hexEncode } from './Bytes';
import { randomBytes } from './E2ee';

const STORE_NAME: string = 'dsh_store';
const KEY_DEVICE_IDENTITY: string = 'device_identity';
/** 旧版单宿主键，仅迁移时读，迁移后删除。 */
const KEY_HOST_SESSION_LEGACY: string = 'host_session';
const KEY_HOST_SESSIONS: string = 'host_sessions';
const KEY_CURRENT_HOST_ID: string = 'current_host_id';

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

async function deleteKey(context: common.Context, key: string): Promise<void> {
  const p: preferences.Preferences = await prefs(context);
  await p.delete(key);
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

/* ── 多宿主会话 ─────────────────────────────────────────────────────────── */

interface HostStoreState {
  sessions: HostSession[];
  /** 当前宿主 instanceId；无宿主时为空串。恒指向 sessions 里的一条（有宿主时）。 */
  currentId: string;
}

/** 宿主存储的串行队列：读-改-写不交错。 */
let hostQueue: Promise<void> = Promise.resolve();

function serialize<T>(fn: () => Promise<T>): Promise<T> {
  const run: Promise<T> = hostQueue.then(fn, fn);
  hostQueue = run.then((): void => {
  }, (): void => {
  });
  return run;
}

function validSession(s: HostSession | null): boolean {
  return s !== null && typeof s.instanceId === 'string' && s.instanceId !== '' &&
    typeof s.credential === 'string' && s.credential !== '';
}

async function writeHosts(context: common.Context, state: HostStoreState): Promise<void> {
  await putJson(context, KEY_HOST_SESSIONS, state.sessions);
  if (state.currentId) {
    const p: preferences.Preferences = await prefs(context);
    await p.put(KEY_CURRENT_HOST_ID, state.currentId);
    await p.flush();
  } else {
    await deleteKey(context, KEY_CURRENT_HOST_ID);
  }
}

/**
 * 读全部宿主 + 当前指针，顺带完成旧版迁移。调用方必须已在 serialize 内。
 * 迁移规则：host_sessions 不存在且旧 host_session 在 → 旧条成为首条且为当前；
 * host_sessions 已存在但旧键还在（迁移中断/旧版本回写）→ 旧条不在数组里才并入，
 * 当前指针不动。两种情况都删旧键。指针失效（指向已删/不存在的条）时回落首条并回写。
 */
async function readHosts(context: common.Context): Promise<HostStoreState> {
  const stored: HostSession[] | null = await getJson<HostSession[]>(context, KEY_HOST_SESSIONS);
  const legacy: HostSession | null = await getJson<HostSession>(context, KEY_HOST_SESSION_LEGACY);
  const p: preferences.Preferences = await prefs(context);
  const rawCurrent: preferences.ValueType = await p.get(KEY_CURRENT_HOST_ID, '');
  let currentId: string = typeof rawCurrent === 'string' ? rawCurrent : '';

  const sessions: HostSession[] = [];
  if (Array.isArray(stored)) {
    for (const s of stored) {
      if (validSession(s) && sessions.findIndex((x: HostSession) => x.instanceId === s.instanceId) < 0) {
        sessions.push(s);
      }
    }
  }
  let dirty: boolean = false;
  if (validSession(legacy)) {
    const legacySession: HostSession = legacy as HostSession;
    if (sessions.findIndex((x: HostSession) => x.instanceId === legacySession.instanceId) < 0) {
      sessions.push(legacySession);
      if (!currentId) {
        currentId = legacySession.instanceId;
      }
    }
    dirty = true; // 旧键要删，数组/指针要落盘
  }
  if (sessions.length === 0) {
    currentId = '';
  } else if (sessions.findIndex((x: HostSession) => x.instanceId === currentId) < 0) {
    currentId = sessions[0].instanceId;
    dirty = true;
  }
  const state: HostStoreState = { sessions: sessions, currentId: currentId };
  if (dirty) {
    await writeHosts(context, state);
    await deleteKey(context, KEY_HOST_SESSION_LEGACY);
  }
  return state;
}

function currentOf(state: HostStoreState): HostSession | null {
  for (const s of state.sessions) {
    if (s.instanceId === state.currentId) {
      return s;
    }
  }
  return state.sessions.length > 0 ? state.sessions[0] : null;
}

/** 全部已配对宿主（配对顺序）。 */
export async function listHostSessions(context: common.Context): Promise<HostSession[]> {
  return serialize(async (): Promise<HostSession[]> => {
    const state: HostStoreState = await readHosts(context);
    return state.sessions;
  });
}

/** 当前宿主（没配对任何宿主时 null）。旧调用面语义不变。 */
export async function loadHostSession(context: common.Context): Promise<HostSession | null> {
  return serialize(async (): Promise<HostSession | null> => {
    const state: HostStoreState = await readHosts(context);
    return currentOf(state);
  });
}

/**
 * 按 instanceId upsert 一条宿主记录。
 *  - makeCurrent=true（配对成功时）：新条加入列表（已有同 instanceId 则原地更新，
 *    不产生重复条），并设为当前；其它宿主原样保留。
 *  - makeCurrent=false（ApiClient 回调更新候选/时钟、设置页改首选地址）：
 *    只更新已存在的条，当前指针不动；条已不存在（刚被删除）时直接忽略，
 *    防止后台页面的迟到回调把删掉的宿主写回来。
 */
export async function saveHostSession(context: common.Context, session: HostSession,
  makeCurrent: boolean = false): Promise<void> {
  if (!validSession(session)) {
    return;
  }
  await serialize(async (): Promise<void> => {
    const state: HostStoreState = await readHosts(context);
    const idx: number = state.sessions.findIndex((x: HostSession) => x.instanceId === session.instanceId);
    if (idx >= 0) {
      state.sessions[idx] = session;
    } else if (makeCurrent) {
      state.sessions.push(session);
    } else {
      return;
    }
    if (makeCurrent || !state.currentId) {
      state.currentId = session.instanceId;
    }
    await writeHosts(context, state);
  });
}

/** 切换当前宿主；instanceId 不在列表里时返回 false、什么都不改。 */
export async function setCurrentHost(context: common.Context, instanceId: string): Promise<boolean> {
  return serialize(async (): Promise<boolean> => {
    const state: HostStoreState = await readHosts(context);
    if (state.sessions.findIndex((x: HostSession) => x.instanceId === instanceId) < 0) {
      return false;
    }
    state.currentId = instanceId;
    await writeHosts(context, state);
    return true;
  });
}

/**
 * 只删指定一条宿主凭据。删的是当前条时，当前指针切到剩余第一条；
 * 一条不剩时指针清空。返回删除后的当前宿主（无则 null）。
 */
export async function removeHostSession(context: common.Context,
  instanceId: string): Promise<HostSession | null> {
  return serialize(async (): Promise<HostSession | null> => {
    const state: HostStoreState = await readHosts(context);
    state.sessions = state.sessions.filter((x: HostSession) => x.instanceId !== instanceId);
    if (state.currentId === instanceId) {
      state.currentId = state.sessions.length > 0 ? state.sessions[0].instanceId : '';
    }
    await writeHosts(context, state);
    return currentOf(state);
  });
}

/**
 * 清掉当前宿主一条（重新配对用；设备身份保留，重扫码还是同一台设备）。
 * 多宿主下只影响当前条，其它已配对宿主不动；当前指针按 removeHostSession 规则走。
 */
export async function clearHostSession(context: common.Context): Promise<void> {
  await serialize(async (): Promise<void> => {
    const state: HostStoreState = await readHosts(context);
    if (!state.currentId) {
      return;
    }
    state.sessions = state.sessions.filter((x: HostSession) => x.instanceId !== state.currentId);
    state.currentId = state.sessions.length > 0 ? state.sessions[0].instanceId : '';
    await writeHosts(context, state);
  });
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

/* ── 当前工作区（按宿主隔离：每台电脑记住自己的；新建会话/Git 页默认打开它） ── */

/** 旧版不分宿主的键，仅迁移时读，迁移后删除。 */
const KEY_CURRENT_WORKSPACE_LEGACY: string = 'current_workspace';
const KEY_CURRENT_WORKSPACE_PREFIX: string = 'current_workspace_';

export async function getCurrentWorkspace(context: common.Context): Promise<WorkspaceRef | null> {
  return serialize(async (): Promise<WorkspaceRef | null> => {
    const state: HostStoreState = await readHosts(context);
    if (!state.currentId) {
      return null;
    }
    const key: string = KEY_CURRENT_WORKSPACE_PREFIX + state.currentId;
    const own: WorkspaceRef | null = await getJson<WorkspaceRef>(context, key);
    // 旧版单宿主时记的工作区属于迁移过来的那台，即列表首条（配对另一台是追加在后）：
    // 归到首条名下并删旧键。哪怕首次读工作区时当前已切到别的宿主，也不会串过去。
    const legacy: WorkspaceRef | null = await getJson<WorkspaceRef>(context, KEY_CURRENT_WORKSPACE_LEGACY);
    if (legacy && state.sessions.length > 0) {
      const ownerId: string = state.sessions[0].instanceId;
      const ownerKey: string = KEY_CURRENT_WORKSPACE_PREFIX + ownerId;
      const ownerOwn: WorkspaceRef | null = await getJson<WorkspaceRef>(context, ownerKey);
      if (!ownerOwn) {
        await putJson(context, ownerKey, legacy);
      }
      await deleteKey(context, KEY_CURRENT_WORKSPACE_LEGACY);
      if (ownerId === state.currentId && !own) {
        return legacy;
      }
    }
    return own;
  });
}

export async function setCurrentWorkspace(context: common.Context, ref: WorkspaceRef | null): Promise<void> {
  await serialize(async (): Promise<void> => {
    const state: HostStoreState = await readHosts(context);
    if (!state.currentId) {
      return;
    }
    const key: string = KEY_CURRENT_WORKSPACE_PREFIX + state.currentId;
    if (ref === null) {
      await deleteKey(context, key);
      return;
    }
    await putJson(context, key, ref);
  });
}
